import gleam/bit_array
import gleam/erlang/process
import gleam/http/request
import gleam/http/response
import gleam/list
import gleam/option.{None, Some}
import gleam/otp/static_supervisor
import gleam/result
import gleam/time/duration
import gleeunit/should
import http_gun
import http_gun/body
import http_gun/config
import http_gun/error
import http_gun/testing
import http_gun_support.{
  await_closed as closed, controlled, local_config, req, send_control as emit,
}

@external(erlang, "http_gun_measure_ffi", "now")
fn now_us() -> Int

fn reason_and_evidence(
  outcome: Result(a, error.Failure),
) -> Result(a, #(error.Reason, error.Evidence)) {
  result.map_error(outcome, fn(failure) {
    #(error.reason(failure), error.evidence(failure))
  })
}

pub fn local_timeout_preserves_stream_and_copies_share_cursor_test() {
  let #(port, server) = controlled()
  let assert Ok(client) = http_gun.start(local_config())
  let assert Ok(response) = http_gun.open(client, req(port))
  let copy = response.body
  // A local wait that passes is not a failure: the stream stays intact.
  body.next_within(copy, duration.milliseconds(0)) |> should.equal(Ok(None))
  emit(server, <<"3\r\nabc\r\n":utf8>>)
  body.next_within(response.body, duration.milliseconds(1000))
  |> should.equal(Ok(Some(body.Chunk(<<"abc":utf8>>))))
  body.close(copy)
  body.close(response.body)
  closed(server) |> should.be_true
  http_gun.stop(client)
}

pub fn next_within_returns_none_and_stream_continues_test() {
  let #(port, server) = controlled()
  let assert Ok(client) = http_gun.start(local_config())
  let assert Ok(response) = http_gun.open(client, req(port))
  let started = now_us()
  body.next_within(response.body, duration.milliseconds(50))
  |> should.equal(Ok(None))
  { now_us() - started >= 50_000 } |> should.be_true
  body.next_within(response.body, duration.milliseconds(50))
  |> should.equal(Ok(None))
  emit(server, <<"3\r\nabc\r\n":utf8>>)
  body.next_within(response.body, duration.milliseconds(1000))
  |> should.equal(Ok(Some(body.Chunk(<<"abc":utf8>>))))
  body.next_within(response.body, duration.milliseconds(50))
  |> should.equal(Ok(None))
  emit(server, <<"2\r\nde\r\n0\r\n\r\n":utf8>>)
  body.next(response.body) |> should.equal(Ok(body.Chunk(<<"de":utf8>>)))
  body.next(response.body) |> should.equal(Ok(body.End([])))
  body.close(response.body)
  http_gun.stop(client)
}

pub fn idle_timeout_fails_stalled_read_test() {
  let #(port, server) = controlled()
  let assert Ok(client) =
    http_gun.start(
      local_config()
      |> config.with_idle_timeout(config.After(duration.milliseconds(100))),
    )
  let assert Ok(response) = http_gun.open(client, req(port))
  let started = now_us()
  let assert Error(failure) = body.next(response.body)
  let waited = now_us() - started
  error.reason(failure) |> should.equal(error.IdleTimeout)
  error.evidence(failure) |> should.equal(error.MaybeSent)
  error.kind(failure) |> should.equal(error.TimedOut)
  error.status(failure) |> should.equal(Some(200))
  { waited >= 90_000 && waited < 2_000_000 } |> should.be_true
  closed(server) |> should.be_true
  body.close(response.body)
  http_gun.stop(client)
}

pub fn view_idle_timeout_replaces_client_idle_timeout_test() {
  let #(port, server) = controlled()
  // The client's own idle timeout is the 30 s default.
  let assert Ok(client) = http_gun.start(local_config())
  let impatient =
    client
    |> http_gun.with_idle_timeout(config.After(duration.milliseconds(100)))
  let assert Ok(response) = http_gun.open(impatient, req(port))
  let assert Error(failure) = body.next(response.body)
  error.reason(failure) |> should.equal(error.IdleTimeout)
  closed(server) |> should.be_true
  body.close(response.body)
  http_gun.stop(client)
}

pub fn paused_reader_is_not_failed_by_idle_timeout_test() {
  let #(port, server) = controlled()
  let assert Ok(client) =
    http_gun.start(
      local_config()
      |> config.with_idle_timeout(config.After(duration.milliseconds(100))),
    )
  let assert Ok(response) = http_gun.open(client, req(port))
  // Not reading for three idle periods is a pause, not idleness.
  process.sleep(300)
  // The idle period counts from the start of this wait, so a shorter wait
  // passes without failure.
  body.next_within(response.body, duration.milliseconds(30))
  |> should.equal(Ok(None))
  process.sleep(300)
  emit(server, <<"3\r\nabc\r\n":utf8>>)
  body.next_within(response.body, duration.milliseconds(1000))
  |> should.equal(Ok(Some(body.Chunk(<<"abc":utf8>>))))
  emit(server, <<"0\r\n\r\n":utf8>>)
  body.next_within(response.body, duration.milliseconds(1000))
  |> should.equal(Ok(Some(body.End([]))))
  body.close(response.body)
  http_gun.stop(client)
}

pub fn overall_deadline_is_terminal_test() {
  let #(port, server) = controlled()
  let assert Ok(client) = http_gun.start(local_config())
  let client = http_gun.with_timeout(client, duration.milliseconds(100))
  let assert Ok(response) = http_gun.open(client, req(port))
  let assert Error(failure) =
    body.next_within(response.body, duration.milliseconds(1000))
  #(error.reason(failure), error.evidence(failure))
  |> should.equal(#(error.DeadlineExceeded, error.MaybeSent))
  error.status(failure) |> should.equal(Some(200))
  body.next_within(response.body, duration.milliseconds(1000))
  |> reason_and_evidence
  |> should.equal(Error(#(error.DeadlineExceeded, error.MaybeSent)))
  closed(server) |> should.be_true
  body.close(response.body)
  http_gun.stop(client)
}

pub fn owner_death_closes_socket_test() {
  let #(port, server) = controlled()
  let assert Ok(client) = http_gun.start(local_config())
  let ready = process.new_subject()
  let owner =
    process.spawn_unlinked(fn() {
      let assert Ok(response) = http_gun.open(client, req(port))
      process.send(ready, response.body)
      process.sleep_forever()
    })
  let assert Ok(stream) = process.receive(ready, 1000)
  body.next_within(stream, duration.milliseconds(1))
  |> reason_and_evidence
  |> should.equal(Error(#(error.WrongOwner, error.MaybeSent)))
  process.kill(owner)
  closed(server) |> should.be_true
  http_gun.stop(client)
}

pub fn buffered_limit_closes_socket_test() {
  let #(port, server) = controlled()
  let assert Ok(client) = http_gun.start(local_config())
  let response = http_gun.open(client, req(port))
  emit(server, <<"3\r\nabc\r\n":utf8>>)
  let assert Ok(response) = response
  let assert Error(failure) = body.collect(response.body, 2)
  error.reason(failure)
  |> should.equal(error.LimitExceeded(error.ResponseBodyBytes, 2, 3))
  error.evidence(failure) |> should.equal(error.MaybeSent)
  // The oversized body's failure carries the response status.
  error.status(failure) |> should.equal(Some(200))
  closed(server) |> should.be_true
  http_gun.stop(client)
}

@external(erlang, "http_gun_scope_test_ffi", "raised")
fn raised(run: fn() -> a) -> Bool

@external(erlang, "erlang", "error")
fn raise(reason: ScopeProbe) -> Nil

type ScopeProbe {
  ScopeProbe
}

pub fn conflicting_reader_test() {
  let #(port, server) = controlled()
  let assert Ok(client) = http_gun.start(local_config())
  let ready = process.new_subject()
  let reading = process.new_subject()
  let finished = process.new_subject()
  let _ =
    process.spawn_unlinked(fn() {
      let command = process.new_subject()
      let assert Ok(response) = http_gun.open(client, req(port))
      process.send(ready, #(response.body, command))
      let assert Ok(Nil) = process.receive(command, 1000)
      process.send(reading, Nil)
      process.send(
        finished,
        body.next_within(response.body, duration.milliseconds(2000)),
      )
    })
  let assert Ok(#(stream, command)) = process.receive(ready, 1000)
  process.send(command, Nil)
  let assert Ok(Nil) = process.receive(reading, 1000)
  await_conflict(stream, 1000) |> should.be_true
  body.close(stream)
  let assert Ok(_) = process.receive(finished, 1000)
  closed(server) |> should.be_true
  http_gun.stop(client)
}

fn await_conflict(stream: body.Body, remaining: Int) -> Bool {
  case remaining {
    0 -> False
    _ ->
      case body.next_within(stream, duration.milliseconds(0)) {
        Error(failure) ->
          case error.reason(failure) {
            error.ReadConflict -> True
            error.WrongOwner -> await_conflict(stream, remaining - 1)
            _ -> False
          }
        _ -> False
      }
  }
}

type ConsumerError {
  Http(error.Failure)
  ApplicationStopped
}

pub fn fallible_scope_preserves_application_error_and_cleanup_test() {
  let #(port, server) = controlled()
  let assert Ok(client) = http_gun.start(local_config())
  http_gun.with_response(client, req(port), Http, fn(_) {
    Error(ApplicationStopped)
  })
  |> should.equal(Error(ApplicationStopped))
  closed(server) |> should.be_true
  http_gun.stop(client)
}

// A read failure maps through the callback's own error type; an opening
// failure maps through `on_failure`.
pub fn fallible_scope_maps_open_and_read_failures_test() {
  let #(port, server) = controlled()
  let assert Ok(client) = http_gun.start(local_config())
  let impatient =
    client
    |> http_gun.with_idle_timeout(config.After(duration.milliseconds(50)))
  let assert Error(Http(failure)) =
    http_gun.with_response(impatient, req(port), Http, fn(response) {
      body.next(response.body) |> result.map_error(Http)
    })
  error.reason(failure) |> should.equal(error.IdleTimeout)
  error.evidence(failure) |> should.equal(error.MaybeSent)
  closed(server) |> should.be_true
  http_gun.stop(client)
  let assert Error(Http(closed_failure)) =
    http_gun.with_response(client, req(port), Http, fn(_) { Ok(Nil) })
  error.reason(closed_failure) |> should.equal(error.ClientClosed)
}

pub fn fallible_scope_success_and_exception_cleanup_test() {
  let #(port, server) = controlled()
  let assert Ok(client) = http_gun.start(local_config())
  http_gun.with_response(client, req(port), Http, fn(_) { Ok("value") })
  |> should.equal(Ok("value"))
  closed(server) |> should.be_true
  let #(port, server) = controlled()
  raised(fn() {
    http_gun.with_response(client, req(port), Http, fn(_) {
      raise(ScopeProbe)
      Ok(Nil)
    })
  })
  |> should.be_true
  closed(server) |> should.be_true
  http_gun.stop(client)
}

@external(erlang, "http_gun_test_server", "closing_stream")
fn closing_stream(chunks: Int, interval_ms: Int) -> Int

// Gun's own closing timer (15 s) once cut a response that announced
// `connection: close`. Only the caller's deadline may end a call.
pub fn connection_close_response_streams_past_fifteen_seconds_test() {
  let port = closing_stream(17, 1000)
  // The default 30 s request timeout is the only deadline.
  let assert Ok(client) = http_gun.start(local_config())
  let assert Ok(received) = http_gun.send(client, req(port))
  received.response.status |> should.equal(200)
  received.response.body |> should.equal(<<"12345678901234567":utf8>>)
  http_gun.stop(client)
}

// A connection must not outlive its client: with no closing timer of Gun's
// own, nothing else would end a stream whose client stopped under it.
pub fn supervisor_shutdown_closes_connection_with_open_stream_test() {
  let #(port, server) = controlled()
  let name = process.new_name("http_gun_stream_test_shutdown")
  let assert Ok(supervisor) =
    static_supervisor.new(static_supervisor.OneForOne)
    |> static_supervisor.add(http_gun.supervised(local_config(), name))
    |> static_supervisor.start
  let assert Ok(response) = http_gun.open(http_gun.named(name), req(port))
  emit(server, <<"3\r\nabc\r\n":utf8>>)
  process.unlink(supervisor.pid)
  process.send_exit(supervisor.pid)
  closed(server) |> should.be_true
  body.close(response.body)
}

fn read_all(
  stream: body.Body,
  chunks: List(BitArray),
) -> #(List(BitArray), Result(List(#(String, String)), error.Failure)) {
  case body.next(stream) {
    Ok(body.Chunk(bytes)) -> read_all(stream, [bytes, ..chunks])
    Ok(body.End(trailers)) -> #(list.reverse(chunks), Ok(trailers))
    Error(failure) -> #(list.reverse(chunks), Error(failure))
  }
}

fn too_large(limit: Int, observed: Int) -> error.Failure {
  error.new(
    error.LimitExceeded(error.ResponseBodyBytes, limit, observed),
    error.MaybeSent,
  )
  |> error.with_status(200)
}

fn two_chunks() -> #(request.Request(BitArray), testing.Exchange) {
  let req = request.new() |> request.set_body(<<>>)
  let reply =
    response.new(200) |> response.set_body([<<"abc":utf8>>, <<"def":utf8>>])
  #(
    req,
    testing.exchange(
      req,
      testing.Respond(reply, testing.Finished([#("x", "1")])),
    ),
  )
}

pub fn view_body_limit_ends_a_streamed_body_and_closes_socket_test() {
  let #(port, server) = controlled()
  let assert Ok(client) = http_gun.start(local_config())
  let limited = client |> http_gun.with_body_limit(4)
  let assert Ok(response) = http_gun.open(limited, req(port))
  emit(server, <<"3\r\nabc\r\n":utf8>>)
  body.next(response.body) |> should.equal(Ok(body.Chunk(<<"abc":utf8>>)))
  emit(server, <<"3\r\ndef\r\n":utf8>>)
  body.next_within(response.body, duration.seconds(2))
  |> should.equal(Error(too_large(4, 6)))
  closed(server) |> should.be_true
  // The body stays failed for every later read.
  body.next(response.body) |> should.equal(Error(too_large(4, 6)))
  body.close(response.body)
  http_gun.stop(client)
}

fn read_scoped(
  client: http_gun.Client,
  req: request.Request(BitArray),
  read: fn(body.Body) -> a,
) -> Result(a, error.Failure) {
  http_gun.with_response(client, req, fn(failure) { failure }, fn(response) {
    Ok(read(response.body))
  })
}

pub fn view_body_limit_bounds_every_way_of_reading_test() {
  let #(req, exchange) = two_chunks()
  let assert Ok(client) =
    testing.playback(
      testing.repeating(testing.script([exchange])),
      config.default(),
    )
  let limited = client |> http_gun.with_body_limit(4)
  read_scoped(limited, req, read_all(_, []))
  |> should.equal(Ok(#([<<"abc":utf8>>], Error(too_large(4, 6)))))
  read_scoped(limited, req, body.collect(_, 100))
  |> should.equal(Ok(Error(too_large(4, 6))))
  // The reader's own smaller bound still applies.
  read_scoped(limited, req, body.collect(_, 2))
  |> should.equal(Ok(Error(too_large(2, 3))))
  let assert Error(failure) = http_gun.send(limited, req)
  failure |> should.equal(too_large(4, 6))
  http_gun.batch(limited, [req], 1)
  |> should.equal(Ok([Error(too_large(4, 6))]))
  // A body of exactly the limit is read to its end.
  read_scoped(client |> http_gun.with_body_limit(6), req, read_all(_, []))
  |> should.equal(Ok(#([<<"abc":utf8>>, <<"def":utf8>>], Ok([#("x", "1")]))))
  http_gun.stop(client)
}

pub fn smaller_view_body_limit_wins_test() {
  let #(req, exchange) = two_chunks()
  let assert Ok(client) =
    testing.playback(
      testing.repeating(testing.script([exchange])),
      config.default(),
    )
  let application = client |> http_gun.with_body_limit(4)
  let library = application |> http_gun.with_body_limit(100)
  http_gun.send(library, req) |> should.equal(Error(too_large(4, 6)))
  let library =
    client
    |> http_gun.with_body_limit(100)
    |> http_gun.with_body_limit(5)
  http_gun.send(library, req) |> should.equal(Error(too_large(5, 6)))
  http_gun.stop(client)
}

// Without a view limit `send` stops at 8 MiB and a streamed body has no size
// limit; a view limit takes the place of the 8 MiB, larger too.
pub fn default_collection_limit_leaves_streams_unbounded_test() {
  let default = 8_388_608
  let req = request.new() |> request.set_body(<<>>)
  let chunk = <<0:size(1_048_576)>>
  let reply =
    response.new(200)
    |> response.set_body(list.append(list.repeat(chunk, 64), [<<"x":utf8>>]))
  let exchange =
    testing.exchange(req, testing.Respond(reply, testing.Finished([])))
  let assert Ok(client) =
    testing.playback(
      testing.repeating(testing.script([exchange])),
      config.default(),
    )
  http_gun.send(client, req)
  |> should.equal(Error(too_large(default, default + 1)))
  let assert Ok(response) = http_gun.open(client, req)
  let #(chunks, end) = read_all(response.body, [])
  bit_array.byte_size(bit_array.concat(chunks)) |> should.equal(default + 1)
  end |> should.equal(Ok([]))
  body.close(response.body)
  let assert Ok(whole) =
    http_gun.send(client |> http_gun.with_body_limit(default + 1), req)
  bit_array.byte_size(whole.response.body) |> should.equal(default + 1)
  http_gun.stop(client)
}

pub fn zero_view_body_limit_permits_only_an_empty_body_test() {
  let #(req, exchange) = two_chunks()
  let empty =
    testing.exchange(
      req,
      testing.Respond(
        response.new(204) |> response.set_body([]),
        testing.Finished([]),
      ),
    )
  let assert Ok(client) =
    testing.playback(testing.script([empty, exchange]), config.default())
  let limited = client |> http_gun.with_body_limit(0)
  let assert Ok(response) = http_gun.open(limited, req)
  read_all(response.body, []) |> should.equal(#([], Ok([])))
  body.close(response.body)
  let assert Ok(response) = http_gun.open(limited, req)
  read_all(response.body, []) |> should.equal(#([], Error(too_large(0, 3))))
  body.close(response.body)
  http_gun.stop(client)
}
