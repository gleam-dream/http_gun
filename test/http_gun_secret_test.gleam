//// Values HTTP Gun stores and returns (failures, observations, scripts,
//// cassettes, recordings and pool state) must not carry credential header
//// values, configured redacted headers or redacted query values, so that
//// `string.inspect`, crash reports and logs cannot print them.

import gleam/dynamic.{type Dynamic}
import gleam/erlang/process
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/list
import gleam/option.{Some}
import gleam/string
import gleam/time/duration
import gleeunit/should
import http_gun
import http_gun/body
import http_gun/cassette
import http_gun/config
import http_gun/error
import http_gun/redaction
import http_gun/telemetry
import http_gun/testing
import simplifile
import sinal
import sinal/forwarder

const secrets = [
  "secret-authorization", "secret-proxy", "secret-cookie", "secret-set-cookie",
  "secret-signature", "secret-token",
]

fn redacting() -> redaction.Redaction {
  redaction.default()
  |> redaction.with_headers(["x-signature"])
  |> redaction.with_query_parameters(["token"])
}

fn with_credentials(
  req: request.Request(BitArray),
) -> request.Request(BitArray) {
  req
  |> request.set_header("authorization", "Bearer secret-authorization")
  |> request.set_header("proxy-authorization", "Basic secret-proxy")
  |> request.set_header("cookie", "session=secret-cookie")
  |> request.set_header("x-signature", "secret-signature")
}

fn assert_no_secret(value: a) -> Nil {
  let text = string.inspect(value)
  list.each(secrets, fn(secret) {
    string.contains(text, secret) |> should.be_false
  })
}

fn offline_request() -> request.Request(BitArray) {
  let assert Ok(req) =
    request.to("http://offline.invalid/resource?q=1&token=secret-token")
  request.set_body(req, <<"payload":utf8>>) |> with_credentials
}

pub fn failures_do_not_carry_request_credentials_test() {
  // Refused before submission: a private literal under the default policy.
  let assert Ok(private) =
    request.to("http://10.0.0.1/resource?token=secret-token")
  let private = request.set_body(private, <<>>) |> with_credentials
  let assert Ok(client) =
    http_gun.start(config.default() |> config.with_redaction(redacting()))
  let assert Error(rejected) = http_gun.send(client, private)
  let assert error.DestinationRejected(_) = error.reason(rejected)
  assert_no_secret(rejected)
  assert_no_secret(error.describe(rejected))

  // Invalid header beside credential headers.
  let invalid = private |> request.set_header("x-bad", "a\r\nb")
  let assert Error(invalid_failure) = http_gun.send(client, invalid)
  assert_no_secret(invalid_failure)
  http_gun.stop(client)

  // Playback mismatch and exhaustion.
  let exchange =
    testing.exchange(
      offline_request(),
      testing.Respond(response.Response(200, [], [<<>>]), testing.Finished([])),
    )
  let assert Ok(script) =
    testing.playback(
      testing.script([exchange]),
      config.default() |> config.with_redaction(redacting()),
    )
  let assert Error(mismatch) =
    http_gun.send(script, request.set_path(offline_request(), "/other"))
  error.reason(mismatch) |> should.equal(error.PlaybackMismatch(0))
  assert_no_secret(mismatch)
  let assert Ok(_) = http_gun.send(script, offline_request())
  let assert Error(exhausted) = http_gun.send(script, offline_request())
  error.reason(exhausted) |> should.equal(error.PlaybackExhausted)
  assert_no_secret(exhausted)
  http_gun.stop(script)
}

pub fn observations_do_not_carry_request_credentials_test() {
  let fwd =
    forwarder.new(process.new_name("http-gun-secret-observations"))
    |> forwarder.with_capacity(32)
  let assert Ok(started) = forwarder.supervised(fwd).start()
  let events = process.new_subject()
  let attachment =
    sinal.observe(telemetry.event(), fn(time, metadata) {
      process.send(events, #(time, metadata))
    })
  let exchange =
    testing.exchange(
      offline_request(),
      testing.Respond(
        response.Response(200, [#("set-cookie", "secret-set-cookie")], [<<>>]),
        testing.Finished([]),
      ),
    )
  let settings =
    config.default()
    |> config.with_observations(fwd)
    |> config.with_redaction(redacting())
  let assert Ok(client) = testing.playback(testing.script([exchange]), settings)
  let assert Ok(_) = http_gun.send(client, offline_request())
  let seen = receive_events(events, 4)
  list.length(seen) |> should.equal(4)
  assert_no_secret(seen)
  http_gun.stop(client)
  let assert Ok(Nil) = sinal.detach(attachment)
  process.unlink(started.pid)
  process.kill(started.pid)
}

pub fn scripted_exchange_drops_credential_headers_test() {
  let exchange =
    testing.exchange(
      offline_request(),
      testing.Respond(response.Response(200, [], [<<1>>]), testing.Finished([])),
    )
  let script = testing.script([exchange])
  // Credential headers are gone from the in-memory value.
  let text = string.inspect(script)
  list.each(
    ["secret-authorization", "secret-proxy", "secret-cookie"],
    fn(secret) { string.contains(text, secret) |> should.be_false },
  )
  list.map(testing.request(exchange).headers, fn(header) { header.0 })
  |> should.equal(["x-signature"])
  // The script still answers the credential-bearing request.
  let assert Ok(client) = testing.playback(script, config.default())
  let assert Ok(reply) = http_gun.send(client, offline_request())
  reply.response.body |> should.equal(<<1>>)
  http_gun.stop(client)
}

fn tool_call(source: String) -> request.Request(BitArray) {
  let assert Ok(req) = request.to("http://offline.invalid/call?key=secret-key")
  req
  |> request.set_header("content-type", "application/json")
  |> request.set_header("authorization", "secret-authorization")
  |> request.set_body(<<"{\"code\":\"":utf8, source:utf8, "\"}":utf8>>)
}

pub fn a_script_under_a_keeping_redaction_expects_the_kept_field_test() {
  let keeping =
    redaction.default() |> redaction.keeping_request_body_fields(["code"])
  let reply =
    testing.Respond(response.Response(200, [], [<<1>>]), testing.Finished([]))
  let exchange = testing.exchange_under(keeping, tool_call("print(1)"), reply)
  // The kept field is stored as written; credentials are still removed.
  let stored = testing.request(exchange)
  stored.body |> should.equal(<<"{\"code\":\"print(1)\"}":utf8>>)
  stored.query |> should.equal(Some("key=REDACTED"))
  string.contains(string.inspect(exchange), "secret-authorization")
  |> should.be_false
  let client = config.default() |> config.with_redaction(keeping)
  let assert Ok(playback) = testing.playback(testing.script([exchange]), client)
  let assert Ok(_) = http_gun.send(playback, tool_call("print(1)"))
  http_gun.stop(playback)
  let assert Ok(playback) = testing.playback(testing.script([exchange]), client)
  let assert Error(refused) = http_gun.send(playback, tool_call("print(2)"))
  let assert error.PlaybackMismatch(0) = error.reason(refused)
  http_gun.stop(playback)
  // `exchange` keeps the default, so the same script cannot expect it.
  testing.request(testing.exchange(tool_call("print(1)"), reply)).body
  |> should.equal(<<"{\"code\":\"REDACTED\"}":utf8>>)
}

pub fn redaction_headers_drops_a_configured_header_list_test() {
  let headers = [
    #("Authorization", "a"),
    #("X-Signature", "b"),
    #("x-request-signature", "c"),
    #("accept", "d"),
    #("Set-Cookie", "e"),
    #("X-Trace", "f"),
  ]
  redaction.headers(redaction.default(), headers)
  |> should.equal([
    #("X-Signature", "b"),
    #("x-request-signature", "c"),
    #("accept", "d"),
    #("X-Trace", "f"),
  ])
  redaction.default()
  |> redaction.with_headers(["x-signature", "X-TRACE"])
  |> redaction.headers(headers)
  |> should.equal([#("x-request-signature", "c"), #("accept", "d")])
}

@external(erlang, "http_gun_test_server", "persistent")
fn persistent() -> Int

@external(erlang, "erlang", "element")
fn client_subject(index: Int, client: http_gun.Client) -> process.Subject(a)

@external(erlang, "sys", "get_state")
fn get_state(pid: process.Pid) -> Dynamic

fn queued(client: http_gun.Client, expected: Int, tries: Int) -> Bool {
  case tries {
    0 -> False
    _ -> {
      let assert Ok(stats) = http_gun.stats(client)
      case stats.queued_requests == expected {
        True -> True
        False -> {
          process.sleep(1)
          queued(client, expected, tries - 1)
        }
      }
    }
  }
}

pub fn queued_request_headers_stay_out_of_pool_state_test() {
  let port = persistent()
  let assert Ok(base) =
    request.to("http://localhost:" <> int.to_string(port) <> "/held")
  let base = request.set_body(base, <<>>)
  let assert Ok(client) =
    http_gun.start(
      config.default()
      |> config.allow_loopback
      |> config.with_max_open_bodies(1),
    )
  let assert Ok(held) = http_gun.open(client, base)
  let assert Ok(secret) =
    request.to(
      "http://localhost:" <> int.to_string(port) <> "/queued?token=secret-token",
    )
  let secret =
    secret
    |> request.set_body(<<>>)
    |> request.set_header("authorization", "Bearer secret-authorization")
  let done = process.new_subject()
  let _ =
    process.spawn_unlinked(fn() {
      process.send(done, http_gun.send(client, secret))
    })
  queued(client, 1, 2000) |> should.be_true
  // The pool's state, as `sys:get_state` and crash reports would print it.
  let assert Ok(pool) = process.subject_owner(client_subject(2, client))
  let state = get_state(pool)
  let text = string.inspect(state)
  // The state is the real pool state: it holds the waiting entry and its
  // origin, but not the request's headers or query.
  string.contains(text, "Pending(") |> should.be_true
  string.contains(text, "localhost") |> should.be_true
  assert_no_secret(state)
  body.close(held.body)
  let assert Ok(Ok(reply)) = process.receive(done, 2000)
  reply.response.status |> should.equal(200)
  http_gun.stop(client)
}

pub fn encoded_and_parsed_cassettes_omit_credentials_test() {
  let exchange =
    testing.exchange(
      offline_request(),
      testing.Respond(
        response.Response(200, [#("set-cookie", "secret-set-cookie")], [<<1>>]),
        testing.Finished([#("set-cookie", "secret-set-cookie")]),
      ),
    )
  // Keeping credentials out of a hand-built script is `redact`'s job;
  // encoding only lays it out.
  let text =
    cassette.encode(cassette.redact(
      testing.script([exchange]),
      redaction.default(),
    ))
  list.each(
    [
      "secret-authorization",
      "secret-proxy",
      "secret-cookie",
      "secret-set-cookie",
    ],
    fn(secret) { string.contains(text, secret) |> should.be_false },
  )
  let assert Ok(parsed) = cassette.parse(text, 1_000_000)
  // The parsed cassette still replays the credential-bearing request.
  let assert Ok(client) = testing.playback(parsed, config.default())
  let assert Ok(reply) = http_gun.send(client, offline_request())
  reply.response.body |> should.equal(<<1>>)
  http_gun.stop(client)
}

@external(erlang, "http_gun_test_server", "serve")
fn serve(response: BitArray) -> Int

@external(erlang, "http_gun_test_server", "temp_path")
fn temp_path() -> String

@external(erlang, "http_gun_test_server", "remove_fixture")
fn remove(path: String) -> Nil

pub fn live_recording_omits_credentials_and_configured_secrets_test() {
  let port =
    serve(<<
      "HTTP/1.1 200 OK\r\nSet-Cookie: id=secret-set-cookie\r\nX-Signature: secret-signature\r\nContent-Length: 2\r\n\r\nok":utf8,
    >>)
  let destination = temp_path()
  let settings =
    config.default()
    |> config.allow_loopback
    |> config.with_redaction(redacting())
  let assert Ok(recorded) =
    cassette.record(settings, destination, cassette.options())
  let assert Ok(req) =
    request.to(
      "http://localhost:"
      <> int.to_string(port)
      <> "/resource?token=secret-token&q=1",
    )
  let req = request.set_body(req, <<>>) |> with_credentials
  let assert Ok(live) = http_gun.send(recorded.client, req)
  live.response.status |> should.equal(200)
  cassette.finish(recorded.recording, duration.milliseconds(5000))
  |> should.equal(Ok(destination))
  http_gun.stop(recorded.client)
  let assert Ok(text) = simplifile.read(destination)
  assert_no_secret(text)
  string.contains(text, "token=REDACTED&q=1") |> should.be_true
  let assert Ok(loaded) = cassette.load(destination, 1_000_000)
  assert_no_secret(loaded)
  remove(destination)
}

fn receive_events(
  subject: process.Subject(#(telemetry.Timing, telemetry.Metadata)),
  remaining: Int,
) -> List(#(telemetry.Timing, telemetry.Metadata)) {
  case remaining {
    0 -> []
    _ ->
      case process.receive(subject, 1000) {
        Ok(event) -> [event, ..receive_events(subject, remaining - 1)]
        Error(Nil) -> []
      }
  }
}

pub fn default_redaction_scrubs_json_request_body_fields_test() {
  let assert Ok(req) = request.to("https://example.com/login?sig=abc&q=1")
  let req =
    req
    |> request.set_header("content-type", "application/vnd.api+json")
    |> request.set_header("x-amz-security-token", "amz-secret")
    |> request.set_body(<<
      "{\"user\":\"ana\", \"password\" : \"pw\\\"secret\", \"list\":[{\"secret\":{\"deep\":[1,2]}}],\"token\":null,\"n\":1.5e3}":utf8,
    >>)
  let redacted = redaction.request(redaction.default(), req)
  redacted.query |> should.equal(Some("sig=REDACTED&q=1"))
  list.key_find(redacted.headers, "x-amz-security-token")
  |> should.equal(Error(Nil))
  redacted.body
  |> should.equal(<<
    "{\"user\":\"ana\", \"password\" : \"REDACTED\", \"list\":[{\"secret\":\"REDACTED\"}],\"token\":\"REDACTED\",\"n\":1.5e3}":utf8,
  >>)
  // Applying it twice changes nothing more, so playback keys stay stable.
  redaction.request(redaction.default(), redacted) |> should.equal(redacted)
}

pub fn default_redaction_keeps_other_content_types_test() {
  let assert Ok(req) = request.to("https://example.com/")
  let form = <<"client_secret=kept":utf8>>
  // No form content type: the body is not interpreted.
  redaction.request(redaction.default(), request.set_body(req, form)).body
  |> should.equal(form)
}

fn with_type(
  content_type: String,
  body: BitArray,
) -> request.Request(BitArray) {
  let assert Ok(req) = request.to("https://example.com/")
  req
  |> request.set_header("content-type", content_type)
  |> request.set_body(body)
}

pub fn default_redaction_replaces_bodies_that_do_not_scan_test() {
  let marker = <<"REDACTED-UNPARSABLE":utf8>>
  list.each(
    [
      with_type("application/json", <<
        "{\"access_token\":\"S3CR3T\",\"refresh_token\":\"S3CR":utf8,
      >>),
      with_type("application/json", <<"{\"access_token\":":utf8>>),
      with_type("application/x-www-form-urlencoded", <<
        "client_secret=S3CR3T&x=":utf8, 255,
      >>),
    ],
    fn(req) {
      let redacted = redaction.request(redaction.default(), req).body
      redacted |> should.equal(marker)
      // Stable under repeated redaction, so playback keys still match.
      redaction.request(redaction.default(), request.set_body(req, redacted)).body
      |> should.equal(marker)
    },
  )
}

pub fn encoded_aborted_json_response_keeps_no_secret_test() {
  let assert Ok(req) = request.to("https://example.com/token")
  let script =
    testing.script([
      testing.exchange(
        request.set_body(req, <<>>),
        testing.Respond(
          response.new(200)
            |> response.set_header("content-type", "application/json")
            |> response.set_body([
              <<"{\"access_token\":\"S3CR3T\",\"refresh_token\":\"S3CR":utf8>>,
            ]),
          testing.Aborted(error.new(error.Closed, error.NotSent)),
        ),
      ),
    ])
  // Keeping credentials out of a hand-built script is `redact`'s job;
  // encoding only lays it out.
  let text = cassette.encode(cassette.redact(script, redaction.default()))
  string.contains(text, "S3CR") |> should.be_false
  string.contains(text, "REDACTED-UNPARSABLE") |> should.be_true
}

pub fn default_redaction_normalises_names_test() {
  let assert Ok(req) =
    request.to(
      "https://example.com/?CLIENT_SECRET=q1&Token=q2&apiKey=q3&API-KEY=q4&password=q5&tokens=keep",
    )
  redaction.request(redaction.default(), request.set_body(req, <<>>)).query
  |> should.equal(Some(
    "CLIENT_SECRET=REDACTED&Token=REDACTED&apiKey=REDACTED&API-KEY=REDACTED&password=REDACTED&tokens=keep",
  ))
  redaction.request(
    redaction.default(),
    with_type("application/x-www-form-urlencoded", <<
      "Access_Token=f1;Password=f2&grant_type=authorization_code;code=f3":utf8,
    >>),
  ).body
  |> should.equal(<<
    "Access_Token=REDACTED;Password=REDACTED&grant_type=authorization_code;code=REDACTED":utf8,
  >>)
  redaction.request(
    redaction.default(),
    with_type("application/json", <<
      "{\"accessToken\":\"j1\",\"code\":\"j2\",\"key\":\"j3\",\"Api-Key\":\"j4\",\"tokenType\":\"Bearer\"}":utf8,
    >>),
  ).body
  |> should.equal(<<
    "{\"accessToken\":\"REDACTED\",\"code\":\"REDACTED\",\"key\":\"REDACTED\",\"Api-Key\":\"REDACTED\",\"tokenType\":\"Bearer\"}":utf8,
  >>)
}

pub fn default_redaction_redacts_values_of_escaped_json_keys_test() {
  // Escaped keys are not decoded: any key with a backslash escape is treated
  // as a credential, so `\u0070assword` and an escaped non-credential key
  // both lose their value rather than risk a leak.
  redaction.request(
    redaction.default(),
    with_type("application/json", <<
      "{\"\\u0070assword\":\"S3CR3T\",\"access\\u005ftoken\":\"S3CR3T2\",\"na\\u006de\":\"ana\",\"plain\":\"kept\"}":utf8,
    >>),
  ).body
  |> should.equal(<<
    "{\"\\u0070assword\":\"REDACTED\",\"access\\u005ftoken\":\"REDACTED\",\"na\\u006de\":\"REDACTED\",\"plain\":\"kept\"}":utf8,
  >>)
}

pub fn keeping_request_body_fields_keeps_json_fields_test() {
  let json =
    with_type("application/json", <<
      "{\"Code\":\"j1\",\"clientSecret\":\"j2\",\"password\":\"j3\"}":utf8,
    >>)
  // Names compare without case and ignoring `-` and `_`; repeated calls add.
  let keeping =
    redaction.default()
    |> redaction.keeping_request_body_fields(["code"])
    |> redaction.keeping_request_body_fields(["CLIENT_SECRET"])
  redaction.request(keeping, json).body
  |> should.equal(<<
    "{\"Code\":\"j1\",\"clientSecret\":\"j2\",\"password\":\"REDACTED\"}":utf8,
  >>)
  // Applying it twice changes nothing more, so playback keys stay stable.
  let once = redaction.request(keeping, json)
  redaction.request(keeping, once) |> should.equal(once)

  // Keeping a name the redaction does not list changes nothing.
  let unlisted =
    redaction.default() |> redaction.keeping_request_body_fields(["tool"])
  redaction.request(unlisted, json)
  |> should.equal(redaction.request(redaction.default(), json))
}

// An OAuth authorization `code` travels in a form body, so form bodies keep
// the full redaction, percent-encoded names included.
pub fn keeping_request_body_fields_never_keeps_form_fields_test() {
  let form =
    with_type("application/x-www-form-urlencoded", <<
      "grant_type=authorization_code&code=f1;client-secret=f2&%63ode=f3":utf8,
    >>)
  let keeping =
    redaction.default()
    |> redaction.keeping_request_body_fields(["code", "client_secret"])
  redaction.request(keeping, form).body
  |> should.equal(<<
    "grant_type=authorization_code&code=REDACTED;client-secret=REDACTED&%63ode=REDACTED":utf8,
  >>)
  redaction.request(keeping, form)
  |> should.equal(redaction.request(redaction.default(), form))
}

// Keeping a field keeps its value's bytes, not the credentials inside it.
pub fn keeping_request_body_fields_redacts_credentials_nested_in_a_kept_value_test() {
  let json =
    with_type("application/json", <<
      "{\"code\":{\"source\":\"print(1)\",\"token\":\"t1\",\"args\":[{\"password\":\"p1\"}]}}":utf8,
    >>)
  let keeping =
    redaction.default() |> redaction.keeping_request_body_fields(["code"])
  redaction.request(keeping, json).body
  |> should.equal(<<
    "{\"code\":{\"source\":\"print(1)\",\"token\":\"REDACTED\",\"args\":[{\"password\":\"REDACTED\"}]}}":utf8,
  >>)
}

// A JSON key with an escape is not decoded, so a kept name written with an
// escape is still replaced.
pub fn keeping_request_body_fields_redacts_an_escaped_kept_name_test() {
  let json =
    with_type("application/json", <<
      "{\"\\u0063ode\":\"e1\",\"code\":\"k1\"}":utf8,
    >>)
  let keeping =
    redaction.default() |> redaction.keeping_request_body_fields(["code"])
  redaction.request(keeping, json).body
  |> should.equal(<<
    "{\"\\u0063ode\":\"REDACTED\",\"code\":\"k1\"}":utf8,
  >>)
}

pub fn keeping_request_body_fields_never_keeps_the_query_or_headers_test() {
  let assert Ok(req) = request.to("https://example.com/?code=q1&key=q2")
  let req =
    req
    |> request.set_header("content-type", "application/json")
    |> request.set_header("authorization", "Bearer secret-bearer")
    |> request.set_body(<<"{\"code\":\"kept\"}":utf8>>)
  let keeping =
    redaction.default()
    |> redaction.keeping_request_body_fields(["code", "authorization", "key"])
  let redacted = redaction.request(keeping, req)
  redacted.body |> should.equal(<<"{\"code\":\"kept\"}":utf8>>)
  redacted.query |> should.equal(Some("code=REDACTED&key=REDACTED"))
  list.key_find(redacted.headers, "authorization") |> should.equal(Error(Nil))
}
