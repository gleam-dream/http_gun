//// Named timeouts: connect including DNS, and the view's request timeout.

import gleam/erlang/process
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/list
import gleam/option.{Some}
import gleam/time/duration
import gleeunit/should
import http_gun
import http_gun/body
import http_gun/cassette
import http_gun/config
import http_gun/destination
import http_gun/error
import http_gun_support.{
  controlled, local_config, persistent, remove_fixture, req, send_control,
  temp_path,
}

@external(erlang, "http_gun_ffi", "now")
fn now() -> Int

fn named(port: Int) -> request.Request(BitArray) {
  let assert Ok(req) =
    request.to("http://slow.test:" <> int.to_string(port) <> "/")
  request.set_body(req, <<>>)
}

fn slow_resolver(delay: Int) -> config.Resolver {
  fn(_host, _remaining) {
    process.sleep(delay)
    Ok([destination.Ipv4(127, 0, 0, 1)])
  }
}

pub fn dns_counts_against_the_connect_timeout_test() {
  let port = persistent()
  let assert Ok(client) =
    http_gun.start(
      config.default()
      |> config.allow_loopback
      |> config.with_resolver(slow_resolver(1000))
      |> config.with_connect_timeout(duration.milliseconds(150)),
    )
  let started = now()
  let assert Error(failure) = http_gun.send(client, named(port))
  let elapsed = now() - started
  error.reason(failure) |> should.equal(error.ConnectTimeout)
  error.evidence(failure) |> should.equal(error.NotSent)
  error.kind(failure) |> should.equal(error.TimedOut)
  error.is_retryable(failure, idempotent: False) |> should.be_true
  { elapsed >= 140 && elapsed < 900 } |> should.be_true
  http_gun.stop(client)
}

pub fn resolution_within_the_connect_timeout_succeeds_test() {
  let port = persistent()
  let assert Ok(client) =
    http_gun.start(
      config.default()
      |> config.allow_loopback
      |> config.with_resolver(slow_resolver(50))
      |> config.with_connect_timeout(duration.milliseconds(2000)),
    )
  let assert Ok(buffered) = http_gun.send(client, named(port))
  buffered.response.body |> should.equal(<<"abc">>)
  http_gun.stop(client)
}

pub fn a_shorter_view_timeout_bounds_dns_too_test() {
  let port = persistent()
  let assert Ok(client) =
    http_gun.start(
      config.default()
      |> config.allow_loopback
      |> config.with_resolver(slow_resolver(1000)),
    )
  let assert Error(failure) =
    client
    |> http_gun.with_timeout(duration.milliseconds(100))
    |> http_gun.send(named(port))
  error.reason(failure) |> should.equal(error.DeadlineExceeded)
  error.evidence(failure) |> should.equal(error.NotSent)
  http_gun.stop(client)
}

pub fn infinite_idle_timeout_is_explicit_and_valid_test() {
  config.default()
  |> config.with_idle_timeout(config.Infinity)
  |> config.validate
  |> should.be_ok
  config.default()
  |> config.with_idle_timeout(config.After(duration.milliseconds(0)))
  |> config.validate
  |> should.equal(
    Error(config.TimeoutOutOfRange(config.IdleTimeout, duration.milliseconds(0))),
  )
  // Whole milliseconds, rounded away from zero: a positive sub-millisecond
  // timeout stays positive and a negative one stays negative.
  config.default()
  |> config.with_connect_timeout(duration.nanoseconds(1))
  |> config.validate
  |> should.be_ok
  config.default()
  |> config.with_shutdown_timeout(duration.nanoseconds(-1))
  |> config.validate
  |> should.equal(
    Error(config.TimeoutOutOfRange(
      config.ShutdownTimeout,
      duration.milliseconds(-1),
    )),
  )
  config.default()
  |> config.with_pool_timeout(duration.milliseconds(-1))
  |> http_gun.start
  |> should.equal(
    Error(
      http_gun.InvalidConfig(config.TimeoutOutOfRange(
        config.PoolTimeout,
        duration.milliseconds(-1),
      )),
    ),
  )
}

// The first deadline lies past the 2^32 - 1 ms that `receive ... after`
// accepts, the second (a thousand years) past what an Erlang timer accepts.
pub fn timeouts_beyond_the_runtime_limits_complete_test() {
  let assert Ok(client) =
    http_gun.start(
      config.default()
      |> config.allow_loopback
      |> config.with_resolver(slow_resolver(0)),
    )
  let port = persistent()
  list.each([5_000_000_000, 31_557_600_000_000], fn(timeout) {
    let assert Ok(reply) =
      client
      |> http_gun.with_timeout(duration.milliseconds(timeout))
      |> http_gun.send(named(port))
    reply.response.body |> should.equal(<<"abc":utf8>>)
  })
  http_gun.stop(client)
}

// The longest wait `receive` accepts, about 49 days.
const longest = 4_294_967_295

// Past what an Erlang timer accepts.
const thousand_years = 31_557_600_000_000

type Setter =
  fn(config.Config, Int) -> config.Config

/// Every timeout setting from `setting` on. A new setting does not compile
/// until it has a place here.
fn timeouts(from setting: config.Setting) -> List(#(config.Setting, Setter)) {
  let with = fn(set) {
    fn(settings, ms) { set(settings, duration.milliseconds(ms)) }
  }
  case setting {
    config.ConnectTimeout -> [
      #(setting, with(config.with_connect_timeout)),
      ..timeouts(from: config.PoolTimeout)
    ]
    config.PoolTimeout -> [
      #(setting, with(config.with_pool_timeout)),
      ..timeouts(from: config.IdleTimeout)
    ]
    config.IdleTimeout -> [
      #(
        setting,
        with(fn(settings, timeout) {
          config.with_idle_timeout(settings, config.After(timeout))
        }),
      ),
      ..timeouts(from: config.ConnectionIdleTimeout)
    ]
    config.ConnectionIdleTimeout -> [
      #(setting, with(config.with_connection_idle_timeout)),
      ..timeouts(from: config.ShutdownTimeout)
    ]
    config.ShutdownTimeout -> [#(setting, with(config.with_shutdown_timeout))]
    config.MaxConnections
    | config.MaxConnectionsPerOrigin
    | config.MaxStreamsPerConnection
    | config.MaxOpenBodies
    | config.MaxQueuedRequests
    | config.MaxRequestBodyBytes
    | config.MaxHeaderBytes
    | config.MaxHeaderCount
    | config.MaxBufferedBytes
    | config.MaxResponseBodyBytes
    | config.MaxBatchBytes -> []
  }
}

pub fn every_timeout_has_the_same_maximum_test() {
  let outcomes = fn(ms) {
    list.map(timeouts(from: config.ConnectTimeout), fn(timeout) {
      let settings = timeout.1(config.default(), ms)
      #(timeout.0, config.validate(settings) == Ok(settings))
    })
  }
  let all = fn(accepted) {
    list.map(timeouts(from: config.ConnectTimeout), fn(timeout) {
      #(timeout.0, accepted)
    })
  }
  outcomes(longest) |> should.equal(all(True))
  outcomes(longest + 1) |> should.equal(all(False))
}

pub fn a_timeout_above_the_maximum_is_described_test() {
  let describe = fn(setting) {
    config.describe_error(config.TimeoutOutOfRange(
      setting,
      duration.milliseconds(longest + 1),
    ))
  }
  describe(config.PoolTimeout)
  |> should.equal(
    "pool timeout is out of range: 4294967296 ms (must be positive and at most 4294967295 ms)",
  )
  describe(config.ShutdownTimeout)
  |> should.equal(
    "shutdown timeout is out of range: 4294967296 ms (must not be negative and at most 4294967295 ms)",
  )
}

/// Whether `run` returns, in a process whose loss with a failed client does
/// not end the test. The process says so itself: it may be gone before it is
/// monitored, and its exit reason is then unknown.
fn survives(run: fn() -> Nil) -> Bool {
  let returned = process.new_subject()
  let pid =
    process.spawn_unlinked(fn() {
      run()
      process.send(returned, True)
    })
  let assert Ok(outcome) =
    process.new_selector()
    |> process.select(returned)
    |> process.select_specific_monitor(process.monitor(pid), fn(_) { False })
    |> process.selector_receive(5000)
  outcome
}

@external(erlang, "http_gun_reuse_test_server", "start")
fn numbering_server(tls: Bool, close_header: Bool) -> #(Int, process.Pid)

@external(erlang, "http_gun_reuse_test_server", "stop")
fn stop_server(server: process.Pid) -> Nil

// Arms every timer and wait that a setting feeds: connecting over TLS,
// queueing, the check before a connection is reused, waiting for a head, an
// unused connection and draining.
fn exercise(client: http_gun.Client) -> Nil {
  let #(port, server) = numbering_server(True, False)
  let assert Ok(secure) =
    request.to("https://localhost:" <> int.to_string(port))
  let secure = request.set_body(secure, <<>>)
  let assert Ok(_) = http_gun.send(client, secure)
  let assert Ok(second) = http_gun.send(client, secure)
  let assert Ok("1") = response.get_header(second.response, "x-connection")
  stop_server(server)
  let #(port, _) = controlled()
  let assert Ok(held) = http_gun.open(client, req(port))
  let stopped = process.new_subject()
  process.spawn_unlinked(fn() {
    http_gun.stop(client)
    process.send(stopped, Nil)
  })
  let assert Error(Nil) = process.receive(stopped, 100)
  body.close(held.body)
  let assert Ok(Nil) = process.receive(stopped, 1000)
  Nil
}

pub fn no_accepted_timeout_breaks_a_client_test() {
  let local =
    local_config()
    |> config.with_trust(config.CustomCa("test/fixtures/ca.crt"))
  let broken =
    list.flat_map(timeouts(from: config.ConnectTimeout), fn(timeout) {
      [longest, longest + 1, thousand_years]
      |> list.filter(fn(ms) {
        !survives(fn() {
          case http_gun.start(timeout.1(local, ms)) {
            Ok(client) -> exercise(client)
            Error(_) -> Nil
          }
        })
      })
      |> list.map(fn(ms) { #(timeout.0, ms) })
    })
  broken |> should.equal([])
}

// A view, a read and a recording cannot refuse a value, so any must work.
pub fn waits_outside_the_configuration_have_no_maximum_test() {
  let wait = duration.milliseconds(thousand_years)
  let idle_view = fn() {
    let assert Ok(client) = http_gun.start(local_config())
    let assert Ok(_) =
      client
      |> http_gun.with_idle_timeout(config.After(wait))
      |> http_gun.send(req(persistent()))
    http_gun.stop(client)
  }
  let read = fn() {
    let assert Ok(client) = http_gun.start(local_config())
    let #(port, server) = controlled()
    let assert Ok(open) =
      client |> http_gun.with_timeout(wait) |> http_gun.open(req(port))
    process.spawn(fn() {
      process.sleep(50)
      send_control(server, <<"3\r\nabc\r\n":utf8>>)
    })
    let assert Ok(Some(body.Chunk(<<"abc":utf8>>))) =
      body.next_within(open.body, wait)
    body.close(open.body)
    http_gun.stop(client)
  }
  let recording = fn() {
    let path = temp_path()
    let assert Ok(recorded) =
      cassette.record(local_config(), path, cassette.options())
    let assert Ok(_) = http_gun.send(recorded.client, req(persistent()))
    let assert Ok(_) = cassette.finish(recorded.recording, wait)
    http_gun.stop(recorded.client)
    remove_fixture(path)
  }
  [#("idle view", idle_view), #("read", read), #("recording", recording)]
  |> list.filter(fn(wait) { !survives(wait.1) })
  |> list.map(fn(wait) { wait.0 })
  |> should.equal([])
}
