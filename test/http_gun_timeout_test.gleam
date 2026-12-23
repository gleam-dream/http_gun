//// Named timeouts: connect including DNS, and the view's request timeout.

import gleam/erlang/process
import gleam/http/request
import gleam/int
import gleam/list
import gleam/time/duration
import gleeunit/should
import http_gun
import http_gun/config
import http_gun/destination
import http_gun/error
import http_gun_support.{persistent}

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
