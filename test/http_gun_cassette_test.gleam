import gleam/bit_array
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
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
import http_gun/testing

fn req() -> request.Request(BitArray) {
  let assert Ok(req) = request.to("http://offline.invalid/test?q=one")
  request.set_body(req, <<0, 255>>)
}

fn respond(
  status: Int,
  headers: List(#(String, String)),
  chunks: List(BitArray),
  trailers: List(#(String, String)),
) -> testing.Reply {
  testing.Respond(
    response.Response(status, headers, chunks),
    testing.Finished(trailers),
  )
}

pub fn strict_order_and_non_consuming_mismatch_test() {
  let first = testing.exchange(req(), respond(201, [], [<<1>>], []))
  let second =
    testing.exchange(req(), respond(429, [], [<<2>>], [#("x-end", "yes")]))
  let assert Ok(client) =
    testing.playback(testing.script([first, second]), config.default())
  let assert Error(failure) =
    http_gun.send(client, request.set_path(req(), "/wrong"))
  error.reason(failure) |> should.equal(error.PlaybackMismatch(0))
  let assert Ok(a) = http_gun.send(client, req())
  let assert Ok(b) = http_gun.send(client, req())
  a.response.status |> should.equal(201)
  b.response.body |> should.equal(<<2>>)
  b.trailers |> should.equal([#("x-end", "yes")])
  b.protocol |> should.equal(config.Offline)
  let assert Error(exhausted) = http_gun.send(client, req())
  error.reason(exhausted) |> should.equal(error.PlaybackExhausted)
  http_gun.stop(client)
}

pub fn binary_codec_roundtrip_and_strict_errors_test() {
  let exchange =
    testing.exchange(
      req(),
      respond(503, [#("x-two", "a"), #("x-two", "b")], [<<0, 255, 128>>], [
        #("x-end", "yes"),
      ]),
    )
  let text = cassette.encode(testing.script([exchange]))
  let assert Ok(decoded) = cassette.parse(text, 10_000)
  cassette.encode(decoded) |> should.equal(text)
  testing.exchanges(decoded) |> should.equal([exchange])
  cassette.parse("{\"http_gun\":42,\"exchanges\":[]}", 10_000)
  |> should.equal(Error(cassette.UnsupportedVersion(42)))
  cassette.parse("{}", 10_000) |> should.equal(Error(cassette.Corrupt))
  cassette.load("/no/http-gun-fixture-here", 10_000)
  |> should.equal(Error(cassette.Missing))
}

// A stored body or chunk as its kind and its strings.
fn stored_decoder() -> decode.Decoder(#(String, List(String))) {
  decode.one_of(
    decode.field("text", decode.string, fn(text) {
      decode.success(#("text", [text]))
    }),
    [
      decode.field("base64", decode.string, fn(encoded) {
        decode.success(#("base64", [encoded]))
      }),
      decode.field("lines", decode.list(decode.string), fn(lines) {
        decode.success(#("lines", lines))
      }),
    ],
  )
}

fn chunks_decoder() -> decode.Decoder(List(#(String, List(String)))) {
  decode.at(["reply", "chunks"], decode.list(stored_decoder()))
}

pub fn stored_schema_keeps_text_lines_and_base64_chunks_test() {
  let text_chunk = <<"héllo, wörld\n":utf8>>
  let control_chunk = <<0, 1, 2>>
  let binary_chunk = <<0, 255, 128>>
  let invalid_utf8_chunk = <<"ab":utf8, 0xC3>>
  let text_request =
    req() |> request.set_body(<<"{\"name\":\"ünïcode\"}":utf8>>)
  let binary_request = req() |> request.set_body(<<0xFF, 0xFE>>)
  let exchanges = [
    testing.exchange(
      text_request,
      respond(
        200,
        [],
        [text_chunk, binary_chunk, control_chunk, invalid_utf8_chunk],
        [],
      ),
    ),
    testing.exchange(binary_request, respond(204, [], [], [])),
  ]
  let text = cassette.encode(testing.script(exchanges))

  // The stored schema: version 3, readable text where the bytes are UTF-8,
  // and text with a newline as its lines.
  json.parse(text, decode.at(["http_gun"], decode.int)) |> should.equal(Ok(3))
  let assert Ok(stored_chunks) =
    json.parse(text, decode.at(["exchanges"], decode.list(chunks_decoder())))
  stored_chunks
  |> should.equal([
    [
      #("lines", ["héllo, wörld", ""]),
      #("base64", [bit_array.base64_encode(binary_chunk, True)]),
      #("text", ["\u{0000}\u{0001}\u{0002}"]),
      #("base64", [bit_array.base64_encode(invalid_utf8_chunk, True)]),
    ],
    [],
  ])
  let assert Ok(bodies) =
    json.parse(
      text,
      decode.at(
        ["exchanges"],
        decode.list(decode.at(["request", "body"], stored_decoder())),
      ),
    )
  bodies
  |> should.equal([
    #("text", ["{\"name\":\"ünïcode\"}"]),
    #("base64", [bit_array.base64_encode(<<0xFF, 0xFE>>, True)]),
  ])
  // Text stays readable in the file itself.
  string.contains(text, "wörld") |> should.be_true

  // Exact bytes round trip through the file and through playback.
  let assert Ok(parsed) = cassette.parse(text, 100_000)
  testing.exchanges(parsed) |> should.equal(exchanges)
  let assert Ok(client) = testing.playback(parsed, config.default())
  let assert Ok(response) = http_gun.open(client, text_request)
  body.next_within(response.body, duration.milliseconds(1000))
  |> should.equal(Ok(Some(body.Chunk(text_chunk))))
  body.next_within(response.body, duration.milliseconds(1000))
  |> should.equal(Ok(Some(body.Chunk(binary_chunk))))
  body.next_within(response.body, duration.milliseconds(1000))
  |> should.equal(Ok(Some(body.Chunk(control_chunk))))
  body.next_within(response.body, duration.milliseconds(1000))
  |> should.equal(Ok(Some(body.Chunk(invalid_utf8_chunk))))
  body.next_within(response.body, duration.milliseconds(1000))
  |> should.equal(Ok(Some(body.End([]))))
  body.close(response.body)
  let assert Ok(empty) = http_gun.send(client, binary_request)
  empty.response.status |> should.equal(204)
  empty.response.body |> should.equal(<<>>)
  http_gun.stop(client)
}

pub fn version_one_cassette_is_unsupported_test() {
  let version_one =
    "{\"http_gun\":1,\"exchanges\":[{\"request\":{\"method\":\"GET\",\"url\":\"http://offline.invalid/\",\"headers\":[],\"body\":\"\"},\"reply\":{\"kind\":\"response\",\"status\":200,\"headers\":[],\"chunks\":[\"AP8=\"],\"ending\":{\"kind\":\"complete\",\"trailers\":[]}}}]}"
  cassette.parse(version_one, 10_000)
  |> should.equal(Error(cassette.UnsupportedVersion(1)))
  let path = store(version_one)
  cassette.load(path, 10_000)
  |> should.equal(Error(cassette.UnsupportedVersion(1)))
  remove(path)
}

pub fn corrupt_and_too_large_cassettes_are_rejected_test() {
  let valid =
    cassette.encode(
      testing.script([
        testing.exchange(req(), respond(200, [], [<<"ok":utf8>>], [])),
      ]),
    )
  let corrupt = [
    "not JSON",
    "",
    "[]",
    "{}",
    "{\"http_gun\":\"3\",\"exchanges\":[]}",
    "{\"http_gun\":3}",
    "{\"http_gun\":3,\"exchanges\":{}}",
    // A chunk that is neither text nor base64.
    string.replace(valid, "{\"text\": \"ok\"}", "{\"hex\": \"6f6b\"}"),
    // Invalid base64.
    string.replace(valid, "{\"text\": \"ok\"}", "{\"base64\": \"!!\"}"),
    // A chunk stored as a bare base64 string, as schema 1 did.
    string.replace(valid, "{\"text\": \"ok\"}", "\"b2s=\""),
    // A status outside 200..599.
    string.replace(valid, "\"status\": 200", "\"status\": 101"),
    // An unknown ending.
    string.replace(valid, "\"finished\"", "\"complete\""),
    // A truncated file.
    string.drop_end(valid, 3),
  ]
  // Every replacement above changed the cassette.
  list.count(corrupt, fn(text) { text == valid }) |> should.equal(0)
  list.each(corrupt, fn(text) {
    cassette.parse(text, 100_000) |> should.equal(Error(cassette.Corrupt))
  })
  cassette.parse(valid, 100_000) |> should.be_ok

  let size = bit_array.byte_size(bit_array.from_string(valid))
  cassette.parse(valid, size) |> should.be_ok
  cassette.parse(valid, size - 1)
  |> should.equal(Error(cassette.TooLarge(size - 1, size)))
  let path = store(valid)
  cassette.load(path, size) |> should.be_ok
  cassette.load(path, size - 1)
  |> should.equal(Error(cassette.TooLarge(size - 1, size)))
  remove(path)
  // A file that is not UTF-8 is corrupt.
  let binary = store_bytes(<<0xFF, 0xFE, 0xFD>>)
  cassette.load(binary, 100) |> should.equal(Error(cassette.Corrupt))
  remove(binary)
}

pub fn failure_before_headers_releases_admission_test() {
  let rejection =
    testing.exchange(
      req(),
      testing.Reject(error.new(
        error.ConnectionFailed(error.UnknownTransport),
        error.NotSent,
      )),
    )
  let assert Ok(client) =
    testing.playback(
      testing.script([rejection, rejection]),
      config.default()
        |> config.with_max_open_bodies(1),
    )
  let assert Error(first) = http_gun.send(client, req())
  let assert Error(second) = http_gun.send(client, req())
  error.reason(first)
  |> should.equal(error.ConnectionFailed(error.UnknownTransport))
  error.reason(second)
  |> should.equal(error.ConnectionFailed(error.UnknownTransport))
  http_gun.stop(client)
}

@external(erlang, "http_gun_scope_test_ffi", "fixture")
fn store(contents: String) -> String

@external(erlang, "http_gun_scope_test_ffi", "fixture")
fn store_bytes(contents: BitArray) -> String

@external(erlang, "http_gun_scope_test_ffi", "remove")
fn remove(path: String) -> Nil

pub fn real_disk_offline_and_header_matching_test() {
  let expected =
    req()
    |> request.set_header("authorization", "secret-one")
    |> request.set_header("x-api-key", "secret-three")
    |> request.set_header("api-key", "secret-four")
    |> request.set_header("x-goog-api-key", "secret-five")
    |> request.set_header("accept", "application/octet-stream")
  let item =
    testing.exchange(
      expected,
      respond(200, [#("set-cookie", "secret-two")], [<<0, 255>>], []),
    )
  // Keeping credentials out of a hand-built script is `redact`'s job;
  // encoding only lays it out.
  let text =
    cassette.encode(cassette.redact(testing.script([item]), redaction.default()))
  string.contains(text, "secret-one") |> should.be_false
  string.contains(text, "secret-two") |> should.be_false
  string.contains(text, "secret-three") |> should.be_false
  string.contains(text, "secret-four") |> should.be_false
  string.contains(text, "secret-five") |> should.be_false
  let path = store(text)
  let assert Ok(value) = cassette.load(path, 10_000)
  let assert Ok(client) = testing.playback(value, config.default())
  let assert Error(mismatch) = http_gun.send(client, req())
  error.reason(mismatch) |> should.equal(error.PlaybackMismatch(0))
  let actual = expected |> request.set_header("authorization", "new-secret")
  let assert Ok(reply) = http_gun.send(client, actual)
  reply.response.body |> should.equal(<<0, 255>>)
  http_gun.stop(client)
  remove(path)
}

pub fn partial_byte_fixture_is_rejected_test() {
  let item = testing.exchange(req(), respond(200, [], [<<1:size(1)>>], []))
  testing.playback(testing.script([item]), config.default())
  |> should.equal(Error(http_gun.InvalidScript(0)))
  let valid = testing.exchange(req(), respond(200, [], [<<1>>], []))
  testing.playback(testing.script([valid, item]), config.default())
  |> should.equal(Error(http_gun.InvalidScript(1)))
}

pub fn disk_read_limit_is_exact_test() {
  let encoded = cassette.encode(testing.script([]))
  let size = bit_array.byte_size(bit_array.from_string(encoded))
  let path = store(encoded)
  cassette.load(path, size) |> should.be_ok
  cassette.load(path, size - 1)
  |> should.equal(Error(cassette.TooLarge(size - 1, size)))
  // A negative limit admits nothing.
  cassette.load(path, -1) |> should.equal(Error(cassette.TooLarge(0, 1)))
  remove(path)
  cassette.load(path, 10_000) |> should.equal(Error(cassette.Missing))
  cassette.parse("not JSON", -1)
  |> should.equal(Error(cassette.TooLarge(0, 8)))
  let empty = store("")
  cassette.load(empty, 0) |> should.equal(Error(cassette.Corrupt))
  remove(empty)
}

fn queued(client: http_gun.Client, expected: Int, tries: Int) -> Bool {
  case tries {
    0 -> False
    _ -> {
      let assert Ok(stats) = http_gun.stats(client)
      case stats.queued_requests == expected {
        True -> True
        False -> queued(client, expected, tries - 1)
      }
    }
  }
}

pub fn queued_playback_preserves_session_order_across_origins_test() {
  let requests = [
    request.set_host(req(), "z.invalid"),
    request.set_host(req(), "a.invalid"),
    request.set_host(req(), "z.invalid"),
  ]
  let exchanges =
    list.map([req(), ..requests], fn(r) {
      testing.exchange(r, respond(200, [], [<<0, 255>>], []))
    })
  let assert Ok(client) =
    testing.playback(
      testing.script(exchanges),
      config.default() |> config.with_max_open_bodies(1),
    )
  let assert Ok(held) = http_gun.open(client, req())
  let done = process.new_subject()
  let _ =
    list.fold(requests, 0, fn(count, r) {
      let _ =
        process.spawn_unlinked(fn() {
          process.send(done, http_gun.send(client, r))
        })
      queued(client, count + 1, 1000) |> should.be_true
      count + 1
    })
  body.close(held.body)
  list.each(requests, fn(_) {
    let assert Ok(Ok(reply)) = process.receive(done, 1000)
    reply.response.body |> should.equal(<<0, 255>>)
  })
  let assert Error(exhausted) = http_gun.send(client, req())
  error.reason(exhausted) |> should.equal(error.PlaybackExhausted)
  http_gun.stop(client)
}

pub fn ignoring_headers_skips_named_headers_on_both_sides_test() {
  let expected =
    req()
    |> request.set_header("x-date", "2026-01-01")
    |> request.set_header("x-signature", "recorded")
    |> request.set_header("accept", "text/plain")
  let actual =
    req()
    |> request.set_header("X-Date", "2026-10-02")
    |> request.set_header("accept", "text/plain")
  let exchanges = [
    testing.exchange(expected, respond(200, [], [<<"one":utf8>>], [])),
    testing.exchange(expected, respond(200, [], [<<"two":utf8>>], [])),
  ]

  // Exact matching sees the changed headers.
  let assert Ok(exact) =
    testing.playback(testing.script(exchanges), config.default())
  let assert Error(mismatch) = http_gun.send(exact, actual)
  error.reason(mismatch) |> should.equal(error.PlaybackMismatch(0))
  http_gun.stop(exact)

  let script =
    testing.script(exchanges)
    |> testing.ignoring_headers(["X-Date"])
    |> testing.ignoring_headers(["x-signature"])
  let assert Ok(client) = testing.playback(script, config.default())
  let assert Ok(one) = http_gun.send(client, actual)
  one.response.body |> should.equal(<<"one":utf8>>)
  // Other headers still take part in matching, and a mismatch keeps the
  // exchange in place.
  let assert Error(other) =
    http_gun.send(client, request.set_header(actual, "accept", "text/html"))
  error.reason(other) |> should.equal(error.PlaybackMismatch(1))
  let assert Ok(two) =
    http_gun.send(client, request.set_header(actual, "x-date", "later"))
  two.response.body |> should.equal(<<"two":utf8>>)
  let assert Error(exhausted) = http_gun.send(client, actual)
  error.reason(exhausted) |> should.equal(error.PlaybackExhausted)
  http_gun.stop(client)
}

pub fn custom_matcher_replaces_the_comparison_test() {
  let seen = process.new_subject()
  let expected =
    req()
    |> request.set_header("Accept", "text/plain")
    |> request.set_header("authorization", "Bearer recorded")
  let script =
    testing.script([
      testing.exchange(expected, respond(200, [], [<<"first":utf8>>], [])),
      testing.exchange(expected, respond(201, [], [<<"second":utf8>>], [])),
    ])
    |> testing.ignoring_headers(["x-trace"])
    |> testing.matching(fn(expected, actual) {
      process.send(seen, #(expected, actual))
      expected.method == actual.method && expected.path == actual.path
    })
  let assert Ok(client) = testing.playback(script, config.default())

  // The matcher decides: a different query, body and headers still match.
  let actual =
    req()
    |> request.set_query([#("q", "two")])
    |> request.set_body(<<"other":utf8>>)
    |> request.set_header("X-Trace", "abc")
    |> request.set_header("Authorization", "Bearer live")
    |> request.set_header("x-extra", "yes")
  let assert Ok(first) = http_gun.send(client, actual)
  first.response.body |> should.equal(<<"first":utf8>>)
  // It receives the match_key forms: credentials removed, names lowercased,
  // ignored headers dropped.
  let assert Ok(#(given_expected, given_actual)) = process.receive(seen, 1000)
  given_expected.headers |> should.equal([#("accept", "text/plain")])
  given_actual.headers |> should.equal([#("x-extra", "yes")])
  given_expected.path |> should.equal("/test")

  // A refusal is a mismatch at the current position; the exchange stays.
  let assert Error(mismatch) =
    http_gun.send(client, request.set_path(actual, "/elsewhere"))
  error.reason(mismatch) |> should.equal(error.PlaybackMismatch(1))
  let assert Ok(second) = http_gun.send(client, actual)
  second.response.status |> should.equal(201)
  let assert Error(exhausted) = http_gun.send(client, actual)
  error.reason(exhausted) |> should.equal(error.PlaybackExhausted)
  http_gun.stop(client)
}

// ReqCassette sequence scenarios + Mint-style deterministic fragmentation.
pub fn generated_binary_sequences_preserve_every_exchange_test() {
  let bytes = int.range(0, 256, <<>>, fn(acc, byte) { <<acc:bits, byte>> })
  let exchanges =
    int.range(0, 65, [], fn(acc, at) {
      let split = at * 4
      let assert Ok(first) = bit_array.slice(bytes, 0, split)
      let assert Ok(last) = bit_array.slice(bytes, split, 256 - split)
      [
        testing.exchange(
          req(),
          respond(
            200 + at,
            [#("x-repeat", "a"), #("x-repeat", "b")],
            [first, last],
            [#("x-index", int.to_string(at))],
          ),
        ),
        ..acc
      ]
    })
    |> list.reverse
  let assert Ok(tape) =
    cassette.parse(cassette.encode(testing.script(exchanges)), 100_000)
  testing.exchanges(tape) |> should.equal(exchanges)
  let assert Ok(client) = testing.playback(tape, config.default())
  list.index_map(exchanges, fn(_, at) {
    let assert Error(mismatch) =
      http_gun.send(client, request.set_path(req(), "/mismatch"))
    error.reason(mismatch) |> should.equal(error.PlaybackMismatch(at))
    let assert Ok(reply) = http_gun.send(client, req())
    reply.response.status |> should.equal(200 + at)
    reply.response.body |> should.equal(bytes)
    reply.trailers |> should.equal([#("x-index", int.to_string(at))])
  })
  let assert Error(exhausted) = http_gun.send(client, req())
  error.reason(exhausted) |> should.equal(error.PlaybackExhausted)
  http_gun.stop(client)
}

pub fn verify_reports_mismatches_exhaustion_and_unused_exchanges_test() {
  let first = testing.exchange(req(), respond(200, [], [<<1>>], []))
  let second = testing.exchange(req(), respond(201, [], [<<2>>], []))
  let script =
    testing.script([first, second]) |> testing.ignoring_headers(["x-trace"])
  let assert Ok(client) = testing.playback(script, config.default())

  // A fresh client has nothing to report.
  testing.verify(client)
  |> should.equal(Ok(testing.Verdict([], [], [first, second], 0)))

  // The caller's code swallows these failures; verify still sees them.
  let wrong =
    req()
    |> request.set_path("/wrong")
    |> request.set_header("X-Trace", "abc")
    |> request.set_header("Authorization", "Bearer live")
  let assert Error(_) = http_gun.send(client, wrong)
  let assert Ok(_) = http_gun.send(client, req())
  let assert Ok(_) = http_gun.send(client, req())
  let assert Error(_) = http_gun.send(client, request.set_path(req(), "/late"))

  // Both sides are reported as match_key forms them: credentials removed,
  // ignored headers dropped. Views share the client's report.
  let view = http_gun.with_timeout(client, duration.seconds(5))
  testing.verify(view)
  |> should.equal(
    Ok(testing.Verdict(
      mismatched: [
        testing.Mismatch(
          position: 0,
          expected: testing.match_key(redaction.default(), req()),
          actual: testing.match_key(
            redaction.default(),
            request.set_path(req(), "/wrong"),
          ),
        ),
      ],
      exhausted: [
        testing.match_key(redaction.default(), request.set_path(req(), "/late")),
      ],
      unused: [],
      dropped: 0,
    )),
  )
  http_gun.stop(client)
  testing.verify(client) |> should.equal(Error(testing.ClientStopped))
}

pub fn verify_reports_exchanges_never_used_test() {
  let first = testing.exchange(req(), respond(200, [], [<<1>>], []))
  let second = testing.exchange(req(), respond(201, [], [<<2>>], []))
  let assert Ok(client) =
    testing.playback(testing.script([first, second]), config.default())
  let assert Ok(_) = http_gun.send(client, req())
  testing.verify(client)
  |> should.equal(Ok(testing.Verdict([], [], [second], 0)))
  http_gun.stop(client)
}

pub fn verify_refuses_a_client_that_does_not_play_back_test() {
  let assert Ok(client) = http_gun.start(config.default())
  testing.verify(client) |> should.equal(Error(testing.NotPlayback))
  http_gun.stop(client)
}

pub fn redact_applies_a_grown_policy_to_stored_exchanges_test() {
  let assert Ok(base) = request.to("http://offline.invalid/ask")
  let stored_request =
    base
    |> request.set_header("x-session", "s-1")
    |> request.set_header("accept", "text/plain")
    |> request.set_body(<<>>)
  let stored =
    testing.exchange(
      stored_request,
      respond(
        200,
        [#("content-type", "application/json"), #("x-session", "s-1")],
        [<<"{\"session\":":utf8>>, <<"\"s-1\",\"ok\":true}":utf8>>],
        [#("x-session", "s-1"), #("x-end", "yes")],
      ),
    )
  let script = testing.script([stored])
  let grown =
    redaction.default()
    |> redaction.with_headers(["x-session"])
    |> redaction.with_body_fields(["session"])

  // The stored form a recording under the grown policy would have written.
  let assert [cleaned] = testing.exchanges(cassette.redact(script, grown))
  testing.request(cleaned).headers |> should.equal([#("accept", "text/plain")])
  testing.reply(cleaned)
  |> should.equal(
    respond(
      200,
      [#("content-type", "application/json")],
      [<<"{\"session\":\"REDACTED\",\"ok\":true}":utf8>>],
      [#("x-end", "yes")],
    ),
  )

  // Applying it again changes nothing. Under the default policy the only
  // change is the one a recording makes: the JSON body held as one chunk.
  testing.exchanges(cassette.redact(cassette.redact(script, grown), grown))
  |> should.equal([cleaned])
  testing.exchanges(cassette.redact(script, redaction.default()))
  |> should.equal([
    testing.exchange(
      stored_request,
      respond(
        200,
        [#("content-type", "application/json"), #("x-session", "s-1")],
        [<<"{\"session\":\"s-1\",\"ok\":true}":utf8>>],
        [#("x-session", "s-1"), #("x-end", "yes")],
      ),
    ),
  ])

  // Encoding the result gives the cleaned cassette, which still replays.
  let assert Ok(reloaded) =
    cassette.parse(cassette.encode(cassette.redact(script, grown)), 100_000)
  testing.exchanges(reloaded) |> should.equal([cleaned])
  let assert Ok(client) =
    testing.playback(reloaded, config.default() |> config.with_redaction(grown))
  let assert Ok(replayed) = http_gun.send(client, stored_request)
  replayed.response.body
  |> should.equal(<<"{\"session\":\"REDACTED\",\"ok\":true}":utf8>>)
  http_gun.stop(client)
}

pub fn verify_reports_refusals_oldest_first_at_the_cursor_test() {
  let first = testing.exchange(req(), respond(200, [], [<<1>>], []))
  let second =
    testing.exchange(
      request.set_path(req(), "/second"),
      respond(201, [], [<<2>>], []),
    )
  let assert Ok(client) =
    testing.playback(testing.script([first, second]), config.default())
  let key = testing.match_key(redaction.default(), _)
  let assert Error(_) = http_gun.send(client, request.set_path(req(), "/a"))
  let assert Ok(_) = http_gun.send(client, req())
  let assert Error(_) = http_gun.send(client, request.set_path(req(), "/b"))
  let assert Ok(_) = http_gun.send(client, request.set_path(req(), "/second"))
  let assert Error(_) = http_gun.send(client, request.set_path(req(), "/c"))
  let assert Error(_) = http_gun.send(client, request.set_path(req(), "/d"))
  testing.verify(client)
  |> should.equal(
    Ok(testing.Verdict(
      mismatched: [
        testing.Mismatch(0, key(req()), key(request.set_path(req(), "/a"))),
        testing.Mismatch(
          1,
          key(request.set_path(req(), "/second")),
          key(request.set_path(req(), "/b")),
        ),
      ],
      exhausted: [
        key(request.set_path(req(), "/c")),
        key(request.set_path(req(), "/d")),
      ],
      unused: [],
      dropped: 0,
    )),
  )
  http_gun.stop(client)
}

pub fn request_header_allow_list_leaves_failures_and_empty_lists_test() {
  // An empty allow-list keeps only the content type.
  let assert Ok(base) = request.to("http://offline.invalid/ask")
  let asked =
    base
    |> request.set_header("accept", "text/plain")
    |> request.set_header("content-type", "text/plain")
    |> request.set_body(<<>>)
  let only_type = redaction.default() |> redaction.keeping_request_headers([])
  let script =
    testing.script([
      testing.exchange(
        asked,
        respond(429, [#("retry-after", "30")], [<<"too large":utf8>>], []),
      ),
    ])
  let assert [stored] = testing.exchanges(cassette.redact(script, only_type))
  testing.request(stored).headers
  |> should.equal([#("content-type", "text/plain")])

  // A failure that kept its response head keeps its headers.
  let assert Ok(client) =
    testing.playback(
      script,
      config.default() |> config.with_redaction(only_type),
    )
  let assert Error(failure) =
    http_gun.send(client |> http_gun.with_body_limit(4, http_gun.Fail), asked)
  list.key_find(error.headers(failure), "retry-after") |> should.equal(Ok("30"))
  http_gun.stop(client)
}

pub fn verify_keeps_the_first_refusals_and_counts_the_rest_test() {
  let only = testing.exchange(req(), respond(200, [], [<<1>>], []))
  let assert Ok(client) =
    testing.playback(testing.script([only]), config.default())
  let at = fn(n) { request.set_path(req(), "/" <> int.to_string(n)) }
  int.range(0, 70, Nil, fn(_, n) {
    let assert Error(_) = http_gun.send(client, at(n))
    Nil
  })
  let assert Ok(_) = http_gun.send(client, req())
  int.range(100, 166, Nil, fn(_, n) {
    let assert Error(_) = http_gun.send(client, at(n))
    Nil
  })
  let assert Ok(verdict) = testing.verify(client)
  let key = testing.match_key(redaction.default(), _)
  list.map(verdict.mismatched, fn(miss) { miss.actual })
  |> should.equal(
    int.range(0, 64, [], fn(acc, n) { [key(at(n)), ..acc] })
    |> list.reverse,
  )
  verdict.exhausted
  |> should.equal(
    int.range(100, 164, [], fn(acc, n) { [key(at(n)), ..acc] })
    |> list.reverse,
  )
  verdict.dropped |> should.equal(8)
  http_gun.stop(client)
}

pub fn stored_failures_keep_no_redacted_header_test() {
  let failure =
    error.new(error.RequestFailed(error.UnknownTransport), error.MaybeSent)
    |> error.with_headers([
      #("authorization", "Bearer failure-secret"),
      #("x-session", "s-1"),
      #("retry-after", "30"),
    ])
  let script =
    testing.script([
      testing.exchange(req(), testing.Reject(failure)),
      testing.exchange(
        req(),
        testing.Respond(
          response.new(200) |> response.set_body([]),
          testing.Aborted(failure),
        ),
      ),
    ])

  // Redacting then encoding writes no credential header, wherever it is held.
  // Keeping credentials out of a hand-built script is `redact`'s job;
  // encoding only lays it out.
  let text = cassette.encode(cassette.redact(script, redaction.default()))
  string.contains(text, "failure-secret") |> should.be_false
  string.contains(text, "retry-after") |> should.be_true

  // A grown policy removes its headers from stored failures too.
  let grown = redaction.default() |> redaction.with_headers(["x-session"])
  let kept = error.with_headers(failure, [#("retry-after", "30")])
  testing.exchanges(cassette.redact(script, grown))
  |> list.map(testing.reply)
  |> should.equal([
    testing.Reject(kept),
    testing.Respond(
      response.new(200) |> response.set_body([]),
      testing.Aborted(kept),
    ),
  ])
}

pub fn repeating_script_answers_past_its_end_test() {
  let failure =
    error.new(error.RequestFailed(error.PeerClosed), error.MaybeSent)
  let first = testing.exchange(req(), respond(200, [], [<<1>>], []))
  let second = testing.exchange(req(), testing.Reject(failure))
  let script = testing.script([first, second]) |> testing.repeating
  let assert Ok(client) = testing.playback(script, config.default())

  // Before a pass completes, unused exchanges are reported as usual.
  let assert Ok(one) = http_gun.send(client, req())
  one.response.body |> should.equal(<<1>>)
  testing.verify(client)
  |> should.equal(Ok(testing.Verdict([], [], [second], 0)))

  // Past the end the cursor returns to the first exchange.
  let assert Error(rejected) = http_gun.send(client, req())
  error.reason(rejected)
  |> should.equal(error.RequestFailed(error.PeerClosed))
  let assert Ok(again) = http_gun.send(client, req())
  again.response.body |> should.equal(<<1>>)
  let assert Error(mismatch) =
    http_gun.send(client, request.set_path(req(), "/other"))
  error.reason(mismatch) |> should.equal(error.PlaybackMismatch(1))
  let assert Error(_) = http_gun.send(client, req())
  let assert Ok(_) = http_gun.send(client, req())

  // Nothing is exhausted, and after a full pass nothing is unused.
  let assert Ok(verdict) = testing.verify(client)
  verdict.exhausted |> should.equal([])
  verdict.unused |> should.equal([])
  list.map(verdict.mismatched, fn(miss) { miss.position }) |> should.equal([1])
  http_gun.stop(client)

  // An empty repeating script is still exhausted.
  let assert Ok(empty) =
    testing.playback(testing.script([]) |> testing.repeating, config.default())
  let assert Error(exhausted) = http_gun.send(empty, req())
  error.reason(exhausted) |> should.equal(error.PlaybackExhausted)
  http_gun.stop(empty)
}

fn at(path: String) -> request.Request(BitArray) {
  request.set_path(req(), path)
}

// A script played in any order answers a request with the first unused
// exchange it matches, so a program that reorders its calls still replays a
// cassette recorded in another order.
pub fn in_any_order_answers_requests_out_of_script_order_test() {
  let recorded =
    testing.script([
      testing.exchange(at("/a"), respond(200, [], [<<"reply-a">>], [])),
      testing.exchange(at("/b"), respond(201, [], [<<"reply-b">>], [])),
    ])
  let assert Ok(script) = cassette.parse(cassette.encode(recorded), 1_048_576)
  let assert Ok(client) =
    testing.playback(script |> testing.in_any_order, config.default())
  let assert Ok(b) = http_gun.send(client, at("/b"))
  b.response.body |> should.equal(<<"reply-b">>)
  let assert Ok(a) = http_gun.send(client, at("/a"))
  a.response.body |> should.equal(<<"reply-a">>)
  testing.verify(client) |> should.equal(Ok(testing.Verdict([], [], [], 0)))
  let assert Error(exhausted) = http_gun.send(client, at("/a"))
  error.reason(exhausted) |> should.equal(error.PlaybackExhausted)
  http_gun.stop(client)
}

// Identical requests take their exchanges in script order, so the replies
// they get do not depend on the order of the other requests.
pub fn in_any_order_gives_identical_requests_their_exchanges_in_order_test() {
  let script =
    testing.script([
      testing.exchange(at("/poll"), respond(202, [], [<<1>>], [])),
      testing.exchange(at("/other"), respond(200, [], [<<9>>], [])),
      testing.exchange(at("/poll"), respond(200, [], [<<2>>], [])),
    ])
    |> testing.in_any_order
  let assert Ok(client) = testing.playback(script, config.default())
  let assert Ok(first) = http_gun.send(client, at("/poll"))
  let assert Ok(second) = http_gun.send(client, at("/poll"))
  let assert Ok(other) = http_gun.send(client, at("/other"))
  #(first.response.body, second.response.body, other.response.body)
  |> should.equal(#(<<1>>, <<2>>, <<9>>))
  http_gun.stop(client)
}

// A request that matches no unused exchange fails at the first unused
// position, consumes nothing, and is kept for `verify` against each unused
// exchange it was compared with.
pub fn in_any_order_refuses_a_request_matching_no_unused_exchange_test() {
  let a = testing.exchange(at("/a"), respond(200, [], [<<1>>], []))
  let b = testing.exchange(at("/b"), respond(200, [], [<<2>>], []))
  let c = testing.exchange(at("/c"), respond(200, [], [<<3>>], []))
  let assert Ok(client) =
    testing.playback(
      testing.script([a, b, c]) |> testing.in_any_order,
      config.default(),
    )
  let assert Ok(_) = http_gun.send(client, at("/a"))
  // `/a` was used: the refusal names `/b`, the first unused exchange.
  let assert Error(used) = http_gun.send(client, at("/a"))
  error.reason(used) |> should.equal(error.PlaybackMismatch(1))
  let assert Error(unknown) = http_gun.send(client, at("/z"))
  error.reason(unknown) |> should.equal(error.PlaybackMismatch(1))
  let assert Ok(three) = http_gun.send(client, at("/c"))
  three.response.body |> should.equal(<<3>>)
  let assert Ok(verdict) = testing.verify(client)
  list.map(verdict.mismatched, fn(miss) { #(miss.position, miss.actual.path) })
  |> should.equal([#(1, "/a"), #(2, "/a"), #(1, "/z"), #(2, "/z")])
  list.map(verdict.mismatched, fn(miss) { miss.expected.path })
  |> should.equal(["/b", "/c", "/b", "/c"])
  verdict.unused |> should.equal([b])
  verdict.exhausted |> should.equal([])
  http_gun.stop(client)
}

// In any order a refused request is kept against each of the nearest unused
// exchanges, up to three in script order, so the verdict shows the request
// that matched nothing and why each of those exchanges did not take it.
pub fn in_any_order_explains_a_refusal_against_the_nearest_unused_exchanges_test() {
  let exchanges =
    list.map(["/a", "/b", "/c", "/d", "/e"], fn(path) {
      testing.exchange(at(path), respond(200, [], [<<>>], []))
    })
  let assert Ok(client) =
    testing.playback(
      testing.script(exchanges) |> testing.in_any_order,
      config.default(),
    )
  let assert Ok(_) = http_gun.send(client, at("/b"))
  let assert Error(unknown) = http_gun.send(client, at("/z"))
  error.reason(unknown) |> should.equal(error.PlaybackMismatch(0))
  let assert Ok(verdict) = testing.verify(client)
  list.map(verdict.mismatched, fn(miss) {
    #(miss.position, miss.expected.path, miss.actual.path)
  })
  |> should.equal([#(0, "/a", "/z"), #(2, "/c", "/z"), #(3, "/d", "/z")])
  list.length(verdict.unused) |> should.equal(4)
  http_gun.stop(client)
}

// The verdict keeps the first 64 refused requests, each with its whole
// explanation, and counts the rest in `dropped`.
pub fn in_any_order_keeps_64_explained_refusals_test() {
  let exchanges =
    list.map(["/a", "/b"], fn(path) {
      testing.exchange(at(path), respond(200, [], [<<>>], []))
    })
  let assert Ok(client) =
    testing.playback(
      testing.script(exchanges) |> testing.in_any_order,
      config.default(),
    )
  list.each(list.repeat(Nil, 65), fn(_) {
    let assert Error(_) = http_gun.send(client, at("/z"))
  })
  let assert Ok(verdict) = testing.verify(client)
  list.length(verdict.mismatched) |> should.equal(128)
  verdict.dropped |> should.equal(1)
  http_gun.stop(client)
}

// Repeating in any order starts a new pass once every exchange was used;
// within a pass, a request whose exchanges were all used is refused.
pub fn in_any_order_repeats_after_every_exchange_was_used_test() {
  let a = testing.exchange(at("/a"), respond(200, [], [<<1>>], []))
  let b = testing.exchange(at("/b"), respond(200, [], [<<2>>], []))
  let script =
    testing.script([a, b]) |> testing.in_any_order |> testing.repeating
  let assert Ok(client) = testing.playback(script, config.default())
  let assert Ok(_) = http_gun.send(client, at("/b"))
  let assert Error(used) = http_gun.send(client, at("/b"))
  error.reason(used) |> should.equal(error.PlaybackMismatch(0))
  let assert Ok(_) = http_gun.send(client, at("/a"))
  let assert Ok(again) = http_gun.send(client, at("/b"))
  again.response.body |> should.equal(<<2>>)
  let assert Ok(verdict) = testing.verify(client)
  verdict.unused |> should.equal([])
  verdict.exhausted |> should.equal([])
  http_gun.stop(client)
}

// `cassette.redact` stores what a recording under a keeping redaction would:
// the kept JSON field survives, a form field of that name does not, and
// `request_fields_only` still leaves the answer as received. Cleaning with
// the default replaces the kept field, so a cassette can be shared without
// it.
pub fn redact_with_kept_request_body_fields_test() {
  let assert Ok(base) = request.to("http://offline.invalid/run?code=q1")
  let json_request =
    base
    |> request.set_header("content-type", "application/json")
    |> request.set_body(<<"{\"code\":\"print(1)\",\"token\":\"t1\"}":utf8>>)
  let form_request =
    base
    |> request.set_header("content-type", "application/x-www-form-urlencoded")
    |> request.set_body(<<"code=c1&state=s1":utf8>>)
  let answer =
    respond(
      200,
      [#("content-type", "application/json")],
      [
        <<"{\"code\":\"a1\"}":utf8>>,
      ],
      [],
    )
  let keeping =
    redaction.default()
    |> redaction.request_fields_only
    |> redaction.keeping_request_body_fields(["code"])
  let script =
    testing.script([
      testing.exchange_under(keeping, json_request, answer),
      testing.exchange_under(keeping, form_request, answer),
    ])
  let assert [json, form] = testing.exchanges(cassette.redact(script, keeping))
  testing.request(json).body
  |> should.equal(<<"{\"code\":\"print(1)\",\"token\":\"REDACTED\"}":utf8>>)
  testing.request(json).query |> should.equal(Some("code=REDACTED"))
  testing.request(form).body
  |> should.equal(<<"code=REDACTED&state=s1":utf8>>)
  testing.reply(json) |> should.equal(answer)
  // Applying it again changes nothing.
  testing.exchanges(cassette.redact(cassette.redact(script, keeping), keeping))
  |> should.equal([json, form])

  // Cleaning with the default replaces the kept field and the answer's.
  let assert [shared, _] =
    testing.exchanges(cassette.redact(script, redaction.default()))
  testing.request(shared).body
  |> should.equal(<<"{\"code\":\"REDACTED\",\"token\":\"REDACTED\"}":utf8>>)
  testing.reply(shared)
  |> should.equal(
    respond(
      200,
      [#("content-type", "application/json")],
      [
        <<"{\"code\":\"REDACTED\"}":utf8>>,
      ],
      [],
    ),
  )
}
