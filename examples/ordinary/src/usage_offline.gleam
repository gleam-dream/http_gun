//// Offline use: scripted playback, mismatch and exhaustion, verification,
//// playback in any order, a repeating failure, a failure that keeps its response head, cassette
//// redaction, and masking for requests a consumer normalises.

import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/list
import gleam/option.{Some}
import gleam/string
import gleam/time/duration
import http_gun
import http_gun/cassette
import http_gun/config
import http_gun/error
import http_gun/redaction
import http_gun/testing

@external(erlang, "http_gun_test_server", "persistent")
fn server() -> Int

@external(erlang, "http_gun_test_server", "temp_path")
fn temp_path() -> String

@external(erlang, "http_gun_test_server", "remove_fixture")
fn remove_fixture(path: String) -> Nil

pub fn main() -> Nil {
  scripted()
  verified()
  any_order()
  always_failing()
  retry_after()
  redacted_cassette()
  masked_requests()
  exact_answers()
  kept_tool_arguments()
}

// A script answers requests in order; playback never opens a connection.
fn scripted() -> Nil {
  let assert Ok(expected) = request.to("https://api.example.test/orders")
  let expected = request.set_body(expected, <<>>)
  let script =
    testing.script([
      testing.exchange(
        expected,
        testing.Respond(
          response.new(200) |> response.set_body([<<"{\"ok\":true}":utf8>>]),
          testing.Finished([]),
        ),
      ),
    ])
  let assert Ok(client) = testing.playback(script, config.default())

  // A different request fails with its position and keeps the exchange.
  let assert Ok(other) = request.to("https://api.example.test/customers")
  let assert Error(mismatch) =
    http_gun.send(client, request.set_body(other, <<>>))
  let assert error.PlaybackMismatch(0) = error.reason(mismatch)

  let assert Ok(buffered) = http_gun.send(client, expected)
  let assert <<"{\"ok\":true}":utf8>> = buffered.response.body

  // A request after the last exchange fails as exhausted.
  let assert Error(exhausted) = http_gun.send(client, expected)
  let assert error.PlaybackExhausted = error.reason(exhausted)
  http_gun.stop(client)
}

// Code under test may handle a playback failure as one more provider error.
// `verify` reports every request that missed and every exchange left, so the
// test fails on a stale or half-used script anyway.
fn verified() -> Nil {
  let assert Ok(expected) = request.to("https://api.example.test/orders")
  let expected = request.set_body(expected, <<>>)
  let reply =
    testing.Respond(
      response.new(204) |> response.set_body([]),
      testing.Finished([]),
    )
  let first = testing.exchange(expected, reply)
  let second = testing.exchange(expected, reply)
  let assert Ok(client) =
    testing.playback(testing.script([first, second]), config.default())
  let stale = request.set_path(expected, "/v2/orders")

  // snips-start: verify-playback
  // The code under test swallows the mismatch.
  let _ = http_gun.send(client, stale)
  let _ = http_gun.send(client, expected)

  let assert Ok(testing.Verdict(
    mismatched: [testing.Mismatch(position: 0, expected: _, actual: missed)],
    exhausted: [],
    unused: [_second],
    dropped: 0,
  )) = testing.verify(client)
  let assert "/v2/orders" = missed.path
  http_gun.stop(client)
  // snips-end: verify-playback
}

// A failure after the head arrived keeps the status and the headers, so a
// rate-limit reply still says when to retry. Credential headers are redacted.
fn retry_after() -> Nil {
  let req = request.new() |> request.set_body(<<>>)
  let reply =
    response.new(429)
    |> response.set_header("retry-after", "30")
    |> response.set_body([<<"too large":utf8>>])
  let script =
    testing.script([
      testing.exchange(req, testing.Respond(reply, testing.Finished([]))),
    ])
  let assert Ok(client) = testing.playback(script, config.default())
  let assert Error(failure) =
    http_gun.send(client |> http_gun.with_body_limit(4, http_gun.Fail), req)
  let assert Some(429) = error.status(failure)
  let assert Ok("30") = list.key_find(error.headers(failure), "retry-after")
  http_gun.stop(client)
}

// Recording stores the redacted form; playback applies the same redaction to
// both sides before matching, so the cassette still matches its recorder.
fn redacted_cassette() -> Nil {
  let port = server()
  let path = temp_path()
  let scrub =
    redaction.default()
    |> redaction.with_headers(["x-signature"])
    |> redaction.with_query_parameters(["token"])
  let settings =
    config.default() |> config.allow_loopback |> config.with_redaction(scrub)
  let assert Ok(req) = request.to("http://127.0.0.1:" <> int.to_string(port))
  let req =
    req
    |> request.set_body(<<>>)
    |> request.set_query([#("token", "secret-value"), #("page", "2")])
    |> request.set_header("x-signature", "secret-signature")

  // snips-start: record-and-load
  let assert Ok(cassette.Recorded(client:, recording:)) =
    cassette.record(settings, path, cassette.options())
  let assert Ok(_) = http_gun.send(client, req)
  let assert Ok(_) = cassette.finish(recording, duration.seconds(5))
  http_gun.stop(client)

  let assert Ok(script) = cassette.load(path, 1_048_576)
  let encoded = cassette.encode(script)
  remove_fixture(path)
  let assert False = string.contains(encoded, "secret")
  let assert True = string.contains(encoded, "token=REDACTED&page=2")
  let assert Ok(replay) = testing.playback(script, settings)
  let assert Ok(buffered) = http_gun.send(replay, req)
  let assert <<"abc":utf8>> = buffered.response.body
  http_gun.stop(replay)
  // snips-end: record-and-load
}

// Code that sends its requests in another order than the script was
// recorded in, for example concurrently, replays it in any order: each
// request takes the first unused exchange it matches, so identical requests
// still take their exchanges in script order.
fn any_order() -> Nil {
  let assert Ok(base) = request.to("https://api.example.test/")
  let at = fn(path) { base |> request.set_path(path) |> request.set_body(<<>>) }
  let answer = fn(text) {
    testing.Respond(
      response.new(200) |> response.set_body([<<text:utf8>>]),
      testing.Finished([]),
    )
  }
  let script =
    testing.script([
      testing.exchange(at("/user"), answer("ada")),
      testing.exchange(at("/status"), answer("pending")),
      testing.exchange(at("/status"), answer("done")),
    ])
    |> testing.in_any_order
  let assert Ok(client) = testing.playback(script, config.default())
  let assert Ok(first) = http_gun.send(client, at("/status"))
  let assert <<"pending":utf8>> = first.response.body
  let assert Ok(second) = http_gun.send(client, at("/status"))
  let assert <<"done":utf8>> = second.response.body
  let assert Ok(user) = http_gun.send(client, at("/user"))
  let assert <<"ada":utf8>> = user.response.body
  let assert Ok(testing.Verdict([], [], [], 0)) = testing.verify(client)
  // Once every exchange was used, playback is exhausted as before.
  let assert Error(used) = http_gun.send(client, at("/status"))
  let assert error.PlaybackExhausted = error.reason(used)
  http_gun.stop(client)
}

// One built failure answers every request, however many the code under
// test sends, for example through its retries.
fn always_failing() -> Nil {
  let failure =
    error.new(error.RequestFailed(error.ConnectionReset), error.MaybeSent)
  let script =
    testing.script([
      testing.exchange(
        request.new() |> request.set_body(<<>>),
        testing.Reject(failure),
      ),
    ])
    |> testing.matching(fn(_expected, _actual) { True })
    |> testing.repeating
  let assert Ok(client) = testing.playback(script, config.default())
  let assert Ok(req) = request.to("https://api.example.test/any")
  list.each([1, 2, 3], fn(_) {
    let assert Error(again) = http_gun.send(client, request.set_body(req, <<>>))
    let assert error.RequestFailed(error.ConnectionReset) = error.reason(again)
  })
  let assert Ok(testing.Verdict([], [], [], 0)) = testing.verify(client)
  http_gun.stop(client)
}

// Masking for a consumer that normalises its requests: keep only named
// request headers, rewrite request bodies only, and apply a grown policy to
// a cassette already on disk without recording again.
fn masked_requests() -> Nil {
  let assert Ok(req) = request.to("https://api.example.test/ask")
  let req =
    req
    |> request.set_header("accept", "application/json")
    |> request.set_header("x-trace", "run-7")
    |> request.set_body(<<"asked at 20/11 14:30":utf8>>)
  let old =
    testing.script([
      testing.exchange(
        req,
        testing.Respond(
          response.new(200) |> response.set_body([<<"due 20/11 14:30":utf8>>]),
          testing.Finished([]),
        ),
      ),
    ])

  // snips-start: masked-requests
  let policy =
    redaction.default()
    |> redaction.keeping_request_headers(["accept"])
    |> redaction.with_request_body(fn(body) {
      case body {
        <<"asked at ":utf8, _:bytes>> -> <<"asked at <time>":utf8>>
        other -> other
      }
    })
  // The stored form a recording under `policy` writes. Encode it to clean
  // an old cassette without recording again.
  let assert [stored] = testing.exchanges(cassette.redact(old, policy))
  let assert [#("accept", "application/json")] = testing.request(stored).headers
  let assert <<"asked at <time>":utf8>> = testing.request(stored).body
  // The answer is never rewritten.
  let assert testing.Respond(reply, _) = testing.reply(stored)
  let assert [<<"due 20/11 14:30":utf8>>] = reply.body
  let cleaned = cassette.encode(cassette.redact(old, policy))
  // snips-end: masked-requests
  let assert False = string.contains(cleaned, "run-7")
  Nil
}

// By default a JSON answer's credential-named fields are replaced, so an
// error body `{"error":{"code":429}}` would be stored with `"code"` as
// `"REDACTED"`. `request_fields_only` keeps answers as received and replaces
// credential fields in requests only; whoever opts in keeps secrets, such as
// an OAuth token answer, out of their cassettes.
fn exact_answers() -> Nil {
  let assert Ok(req) = request.to("https://api.example.test/ask")
  let answer = <<"{\"error\":{\"code\":429}}":utf8>>
  let script =
    testing.script([
      testing.exchange(
        request.set_body(req, <<>>),
        testing.Respond(
          response.new(429)
            |> response.set_header("content-type", "application/json")
            |> response.set_body([answer]),
          testing.Finished([]),
        ),
      ),
    ])
  let exact = redaction.default() |> redaction.request_fields_only
  let assert [kept] = testing.exchanges(cassette.redact(script, exact))
  let assert testing.Respond(reply, _) = testing.reply(kept)
  let assert [<<"{\"error\":{\"code\":429}}":utf8>>] = reply.body
  let assert [scrubbed] =
    testing.exchanges(cassette.redact(script, redaction.default()))
  let assert testing.Respond(reply, _) = testing.reply(scrubbed)
  let assert [<<"{\"error\":{\"code\":\"REDACTED\"}}":utf8>>] = reply.body
  Nil
}

// A request that uses a credential name for its own data, such as a tool
// argument called `code`, can keep that field in request bodies, so playback
// compares it exactly. The query, the headers and every answer are redacted
// as before; whoever keeps a field keeps secrets out of it.
fn kept_tool_arguments() -> Nil {
  let assert Ok(req) = request.to("https://api.example.test/run?key=k-1")
  let req =
    req
    |> request.set_header("content-type", "application/json")
    |> request.set_body(<<"{\"code\":\"print(1)\",\"token\":\"t-1\"}":utf8>>)
  let policy =
    redaction.default() |> redaction.keeping_request_body_fields(["code"])
  let stored = redaction.request(policy, req)
  let assert <<"{\"code\":\"print(1)\",\"token\":\"REDACTED\"}":utf8>> =
    stored.body
  let assert Some("key=REDACTED") = stored.query
  // A hand-built script expects the kept field when it is stored under the
  // playback client's redaction.
  let exchange =
    testing.exchange_under(
      policy,
      req,
      testing.Respond(
        response.new(200) |> response.set_body([]),
        testing.Finished([]),
      ),
    )
  let assert Ok(client) =
    testing.playback(
      testing.script([exchange]),
      config.default() |> config.with_redaction(policy),
    )
  let assert Ok(_) = http_gun.send(client, req)
  http_gun.stop(client)
  Nil
}
