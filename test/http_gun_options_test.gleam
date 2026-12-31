import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/json
import gleam/list
import gleam/option.{Some}
import gleam/time/duration
import gleeunit/should
import http_gun
import http_gun/body
import http_gun/cancellation
import http_gun/config
import http_gun/deadline
import http_gun/error
import http_gun/redaction
import http_gun/testing
import http_gun_support.{
  await_closed as closed, await_request, controlled, gated, local_config,
  send_control,
}

pub fn expired_deadline_refuses_before_submission_test() {
  let assert Ok(client) = http_gun.start(local_config())
  let budget = deadline.after(duration.milliseconds(0))
  let req =
    request.new() |> request.set_host("localhost") |> request.set_body(<<>>)
  let assert Error(failure) =
    http_gun.send(client |> http_gun.with_deadline(budget), req)
  failure |> should.equal(error.new(error.DeadlineExceeded, error.NotSent))
  let assert Ok(stats) = http_gun.stats(client)
  stats.connections |> should.equal(0)
  http_gun.stop(client)
}

// A view can hold a timeout, which each call starts anew, and a deadline,
// which every call shares. The failure names the one that ended the request,
// because only a call the timeout ended can succeed when it is sent again.
pub fn the_failure_names_the_bound_that_ended_the_request_test() {
  let assert Ok(client) = http_gun.start(local_config())
  let bounded = fn(timeout, budget) {
    let #(port, server) = gated()
    let assert Error(failure) =
      client
      |> http_gun.with_timeout(duration.milliseconds(timeout))
      |> http_gun.with_deadline(deadline.after(duration.milliseconds(budget)))
      |> http_gun.send(req(port))
    closed(server) |> should.be_true
    failure
  }
  let timed_out = bounded(200, 20_000)
  timed_out |> should.equal(error.new(error.RequestTimeout, error.MaybeSent))
  error.is_retryable(timed_out, idempotent: True) |> should.be_true
  let expired = bounded(20_000, 200)
  expired |> should.equal(error.new(error.DeadlineExceeded, error.MaybeSent))
  error.is_retryable(expired, idempotent: True) |> should.be_false
  http_gun.stop(client)
}

// A library that receives an application's view adds its own deadline: the
// earlier one ends the request, whichever was set first.
pub fn earliest_view_deadline_ends_the_request_test() {
  let #(port, server) = gated()
  let assert Ok(client) = http_gun.start(local_config())
  let soon = deadline.after(duration.milliseconds(200))
  let late = deadline.after(duration.seconds(20))
  let expired = error.new(error.DeadlineExceeded, error.MaybeSent)
  let started = now()
  client
  |> http_gun.with_deadline(soon)
  |> http_gun.with_deadline(late)
  |> http_gun.send(req(port))
  |> should.equal(Error(expired))
  { now() - started < 5000 } |> should.be_true
  closed(server) |> should.be_true
  let #(port, server) = gated()
  let started = now()
  client
  |> http_gun.with_deadline(late)
  |> http_gun.with_deadline(deadline.after(duration.milliseconds(200)))
  |> http_gun.send(req(port))
  |> should.equal(Error(expired))
  { now() - started < 5000 } |> should.be_true
  closed(server) |> should.be_true
  http_gun.stop(client)
}

// Either token of a view ends its request; the other stays usable.
pub fn view_keeps_the_tokens_it_already_has_test() {
  let assert Ok(client) = http_gun.start(local_config())
  let cancelled_by = fn(choose) {
    use application <- cancellation.with_token
    use library <- cancellation.with_token
    let #(port, server) = gated()
    let view =
      client
      |> http_gun.with_cancellation(application)
      |> http_gun.with_cancellation(library)
      |> http_gun.with_cancellation(library)
    let result = process.new_subject()
    let _ =
      process.spawn_unlinked(fn() {
        process.send(result, http_gun.send(view, req(port)))
      })
    await_request(server)
    let #(chosen, other) = choose(application, library)
    cancellation.cancel(chosen)
    process.receive(result, 1000)
    |> should.equal(Ok(Error(error.new(error.Cancelled, error.MaybeSent))))
    cancellation.is_cancelled(other) |> should.be_false
    closed(server) |> should.be_true
  }
  cancelled_by(fn(application, library) { #(application, library) })
  cancelled_by(fn(application, library) { #(library, application) })
  http_gun.stop(client)
}

fn oversized_script() -> #(request.Request(BitArray), testing.Exchange) {
  let req = request.new() |> request.set_body(<<>>)
  let reply =
    response.new(200)
    |> response.set_header("x-receipt", "accepted")
    |> response.set_body([<<"abc":utf8>>, <<"def":utf8>>])
  #(req, testing.exchange(req, testing.Respond(reply, testing.Finished([]))))
}

// A 429 whose body exceeds the limit keeps the headers a caller decides on,
// after the client's redaction.
pub fn fail_overflow_keeps_status_and_redacted_headers_test() {
  let req = request.new() |> request.set_body(<<>>)
  let reply =
    response.Response(
      429,
      [
        #("retry-after", "30"),
        #("set-cookie", "session=secret"),
        #("x-signature", "secret"),
        #("link", "<a>"),
        #("link", "<b>"),
      ],
      [<<"abc":utf8>>, <<"def":utf8>>],
    )
  let exchange =
    testing.exchange(req, testing.Respond(reply, testing.Finished([])))
  let settings =
    config.default()
    |> config.with_redaction(
      redaction.default() |> redaction.with_headers(["X-Signature"]),
    )
  let assert Ok(client) = playback([exchange, exchange], settings)
  let assert Error(failure) =
    http_gun.send(client |> http_gun.with_body_limit(4), req)
  error.reason(failure)
  |> should.equal(error.LimitExceeded(error.ResponseBodyBytes, 4, 6))
  error.status(failure) |> should.equal(Some(429))
  error.headers(failure)
  |> should.equal([
    #("retry-after", "30"),
    #("link", "<a>"),
    #("link", "<b>"),
  ])
  list.key_find(error.headers(failure), "retry-after")
  |> should.equal(Ok("30"))
  // The stored record keeps them too.
  json.to_string(error.to_json(failure))
  |> json.parse(error.decoder())
  |> should.equal(Ok(failure))
  // A batch failure keeps them the same way.
  let assert Ok([Error(batched)]) =
    http_gun.batch(client |> http_gun.with_body_limit(4), [req], 1)
  error.headers(batched) |> should.equal(error.headers(failure))
  http_gun.stop(client)
}

pub fn collected_body_fails_only_past_the_view_limit_test() {
  let #(req, exchange) = oversized_script()
  let assert Ok(client) = playback([exchange, exchange], config.default())
  // An oversized collected body fails with the response status.
  http_gun.send(client |> http_gun.with_body_limit(5), req)
  |> should.equal(Error(
    error.new(
      error.LimitExceeded(error.ResponseBodyBytes, 5, 6),
      error.MaybeSent,
    )
    |> error.with_status(200)
    |> error.with_headers([#("x-receipt", "accepted")]),
  ))
  let assert Ok(buffered) =
    http_gun.send(client |> http_gun.with_body_limit(6), req)
  buffered.response.body |> should.equal(<<"abcdef":utf8>>)
  http_gun.stop(client)
}

pub fn negative_collect_limit_is_rejected_before_submission_test() {
  let #(req, exchange) = oversized_script()
  let assert Ok(client) = playback([exchange], config.default())
  http_gun.send(client |> http_gun.with_body_limit(-1), req)
  |> should.equal(
    Error(error.new(error.InvalidRequest(error.InvalidBodyLimit), error.NotSent)),
  )
  let assert Error(streamed) =
    http_gun.open(client |> http_gun.with_body_limit(-1), req)
  error.reason(streamed)
  |> should.equal(error.InvalidRequest(error.InvalidBodyLimit))
  let assert Ok(buffered) = http_gun.send(client, req)
  buffered.response.body |> should.equal(<<"abcdef":utf8>>)
  http_gun.stop(client)
}

fn req(port: Int) -> request.Request(BitArray) {
  request.new()
  |> request.set_scheme(http.Http)
  |> request.set_host("localhost")
  |> request.set_port(port)
  |> request.set_body(<<>>)
}

pub fn token_cancels_before_headers_without_killing_caller_test() {
  let #(port, server) = gated()
  let assert Ok(client) = http_gun.start(local_config())
  let result = process.new_subject()
  let alive = process.new_subject()
  cancellation.with_token(fn(token) {
    let view = client |> http_gun.with_cancellation(token)
    let _ =
      process.spawn_unlinked(fn() {
        process.send(result, http_gun.open(view, req(port)))
        process.send(alive, Nil)
      })
    await_request(server)
    cancellation.cancel(token)
    let assert Ok(Error(failure)) = process.receive(result, 1000)
    failure |> should.equal(error.new(error.Cancelled, error.MaybeSent))
    process.receive(alive, 1000) |> should.equal(Ok(Nil))
    closed(server) |> should.be_true
  })
  http_gun.stop(client)
}

pub fn queued_cancellation_removes_waiter_without_submission_test() {
  let #(port, server) = controlled()
  let assert Ok(client) =
    http_gun.start(local_config() |> config.with_max_open_bodies(1))
  let assert Ok(held) = http_gun.open(client, req(port))
  let result = process.new_subject()
  cancellation.with_token(fn(token) {
    let view = client |> http_gun.with_cancellation(token)
    let _ =
      process.spawn_unlinked(fn() {
        process.send(result, http_gun.send(view, req(port)))
      })
    wait_for_queue(client, 1, 1000) |> should.be_true
    cancellation.cancel(token)
    let assert Ok(Error(failure)) = process.receive(result, 1000)
    failure |> should.equal(error.new(error.Cancelled, error.NotSent))
    wait_for_queue(client, 0, 1000) |> should.be_true
  })
  body.close(held.body)
  closed(server) |> should.be_true
  http_gun.stop(client)
}

fn wait_for_connections(
  client: http_gun.Client,
  count: Int,
  tries: Int,
) -> Bool {
  let assert Ok(stats) = http_gun.stats(client)
  case stats.connections == count, tries {
    True, _ -> True
    False, 0 -> False
    False, _ -> wait_for_connections(client, count, tries - 1)
  }
}

fn wait_for_queue(client: http_gun.Client, size: Int, tries: Int) -> Bool {
  let assert Ok(stats) = http_gun.stats(client)
  case stats.queued_requests == size, tries {
    True, _ -> True
    False, 0 -> False
    False, _ -> wait_for_queue(client, size, tries - 1)
  }
}

pub fn cancellation_during_tls_setup_releases_connection_reservation_test() {
  let #(port, server) = gated()
  let assert Ok(client) =
    http_gun.start(
      local_config() |> config.with_connect_timeout(duration.milliseconds(500)),
    )
  let result = process.new_subject()
  cancellation.with_token(fn(token) {
    let view = client |> http_gun.with_cancellation(token)
    let _ =
      process.spawn_unlinked(fn() {
        process.send(
          result,
          http_gun.send(view, req(port) |> request.set_scheme(http.Https)),
        )
      })
    await_request(server)
    cancellation.cancel(token)
    let assert Ok(Error(failure)) = process.receive(result, 1000)
    failure |> should.equal(error.new(error.Cancelled, error.NotSent))
    let assert Ok(stats) = http_gun.stats(client)
    stats.connections |> should.equal(0)
  })
  http_gun.stop(client)
}

@external(erlang, "http_gun_ffi", "now")
fn now() -> Int

pub fn supplied_deadline_covers_body_test() {
  let #(port, server) = controlled()
  let assert Ok(client) = http_gun.start(local_config())
  let budget = deadline.after(duration.milliseconds(100))
  let assert Ok(response) =
    http_gun.open(client |> http_gun.with_deadline(budget), req(port))
  body.next_within(response.body, duration.milliseconds(1000))
  |> should.equal(Error(
    error.new(error.DeadlineExceeded, error.MaybeSent)
    |> error.with_status(200),
  ))
  duration.to_milliseconds(deadline.remaining(budget)) |> should.equal(0)
  closed(server) |> should.be_true
  body.close(response.body)
  http_gun.stop(client)
}

pub fn long_view_timeout_does_not_lift_the_idle_timeout_test() {
  let assert Ok(client) =
    http_gun.start(
      local_config()
      |> config.with_idle_timeout(config.After(duration.milliseconds(300))),
    )
  let stream = client |> http_gun.with_timeout(duration.hours(1))
  // A body that keeps flowing for longer than the idle timeout.
  let #(port, server) = controlled()
  let before = now()
  let assert Ok(response) = http_gun.open(stream, req(port))
  list.each(list.repeat(Nil, 6), fn(_) {
    process.sleep(100)
    send_control(server, <<"1\r\na\r\n":utf8>>)
    body.next(response.body) |> should.equal(Ok(body.Chunk(<<"a":utf8>>)))
  })
  send_control(server, <<"0\r\n\r\n":utf8>>)
  body.next(response.body) |> should.equal(Ok(body.End([])))
  { now() - before >= 600 } |> should.be_true
  body.close(response.body)
  // A stalled stream still fails with the idle timeout.
  let #(port, server) = controlled()
  let assert Ok(response) = http_gun.open(stream, req(port))
  let before = now()
  body.next(response.body)
  |> should.equal(Error(
    error.new(error.IdleTimeout, error.MaybeSent) |> error.with_status(200),
  ))
  let waited = now() - before
  { waited >= 250 && waited < 2000 } |> should.be_true
  closed(server) |> should.be_true
  body.close(response.body)
  http_gun.stop(client)
}

pub fn cancellation_creator_death_unblocks_independent_consumer_test() {
  let #(port, server) = gated()
  let assert Ok(client) = http_gun.start(local_config())
  let ready = process.new_subject()
  let result = process.new_subject()
  let creator =
    process.spawn_unlinked(fn() {
      cancellation.with_token(fn(token) {
        process.send(ready, token)
        process.sleep_forever()
      })
    })
  let assert Ok(token) = process.receive(ready, 1000)
  let view = client |> http_gun.with_cancellation(token)
  let _ =
    process.spawn_unlinked(fn() {
      process.send(result, http_gun.send(view, req(port)))
    })
  await_request(server)
  process.kill(creator)
  let assert Ok(Error(failure)) = process.receive(result, 1000)
  failure |> should.equal(error.new(error.Cancelled, error.MaybeSent))
  closed(server) |> should.be_true
  http_gun.stop(client)
}

pub fn completed_http_survives_later_cancellation_test() {
  let req = req(80)
  let exchange =
    testing.exchange(
      req,
      testing.Respond(
        response.new(204) |> response.set_body([]),
        testing.Finished([#("x-end", "yes")]),
      ),
    )
  let assert Ok(client) = playback([exchange], local_config())
  cancellation.with_token(fn(token) {
    let assert Ok(response) =
      http_gun.open(client |> http_gun.with_cancellation(token), req)
    body.next_within(response.body, duration.milliseconds(1000))
    |> should.equal(Ok(Some(body.End([#("x-end", "yes")]))))
    cancellation.cancel(token)
    body.next_within(response.body, duration.milliseconds(1000))
    |> should.equal(Ok(Some(body.End([#("x-end", "yes")]))))
    body.close(response.body)
  })
  http_gun.stop(client)
}

// Each waiter prepares its own connection. Cancelling one keeps every
// preparation while a waiter remains; cancelling the last releases them all.
pub fn last_queued_cancellation_releases_every_preparing_socket_test() {
  let #(port, server) = gated()
  let assert Ok(client) =
    http_gun.start(
      local_config() |> config.with_connect_timeout(duration.milliseconds(5000)),
    )
  let results = process.new_subject()
  let request = req(port) |> request.set_scheme(http.Https)
  cancellation.with_token(fn(first) {
    cancellation.with_token(fn(second) {
      let first_view = client |> http_gun.with_cancellation(first)
      let second_view = client |> http_gun.with_cancellation(second)
      let _ =
        process.spawn_unlinked(fn() {
          process.send(results, http_gun.send(first_view, request))
        })
      await_request(server)
      let _ =
        process.spawn_unlinked(fn() {
          process.send(results, http_gun.send(second_view, request))
        })
      wait_for_connections(client, 2, 1000) |> should.be_true
      cancellation.cancel(first)
      let assert Ok(Error(failure)) = process.receive(results, 1000)
      failure |> should.equal(error.new(error.Cancelled, error.NotSent))
      let assert Ok(stats) = http_gun.stats(client)
      stats.connections |> should.equal(2)
      cancellation.cancel(second)
      let assert Ok(Error(failure)) = process.receive(results, 1000)
      failure |> should.equal(error.new(error.Cancelled, error.NotSent))
      let assert Ok(stats) = http_gun.stats(client)
      stats.connections |> should.equal(0)
    })
  })
  http_gun.stop(client)
}

fn playback(
  exchanges: List(testing.Exchange),
  settings: config.Config,
) -> Result(http_gun.Client, http_gun.StartError) {
  testing.playback(testing.script(exchanges), settings)
}
