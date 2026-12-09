# HTTP Gun

> **HTTP Gun 0.4.0 is a breaking release.** Read the [migration guide](https://github.com/gleam-dream/http_gun/blob/main/docs/MIGRATION.md) before you upgrade from 0.3.
>
> - Every call has a finite deadline, 30 seconds by default, and the calling process enforces it.
> - `config.with_request_timeout` is removed, and `http_gun.with_timeout` takes a `Duration`; `config.Infinity` no longer lifts the request bound.
> - Gun's own 15-second closing timer is off, so a response after `connection: close` or an HTTP/2 GOAWAY is no longer cut at 15 seconds; the call's deadline, idle timeout and cancellation still bound it.
> - A request refused on a closing connection is `NotSent`, so it may be sent again whatever its method.
> - `testing.VerifyError` has a new variant, `NotAnswered`, so a `case` over it must handle it.
> - HTTP Gun depends on `sinal >= 0.2.0 and < 0.4.0`, which removes a handler when the process that attached it exits.

[![CI](https://github.com/gleam-dream/http_gun/actions/workflows/check.yml/badge.svg?branch=main)](https://github.com/gleam-dream/http_gun/actions/workflows/check.yml)
[![http_gun on Hex](https://img.shields.io/hexpm/v/http_gun?label=Hex%3A%20http_gun)](https://hex.pm/packages/http_gun)
[![Gleam](https://img.shields.io/badge/Gleam-FFAFF3?logo=gleam&logoColor=000000)](https://gleam.run/)

HTTP Gun is a Gleam HTTP client for Erlang/OTP applications. One client gives
you a reusable connection pool, collected or streamed byte responses, explicit
resource limits, and offline playback. Your application decides what a status
or response body means.

## Capabilities

- A client that can be linked to its caller or started under an OTP supervisor;
  per-call views share the same pool.
- Reused HTTP/1.1 connections, optional HTTP/2, verified server TLS, and
  optional client certificate identities, with the private key in memory or
  kept by an application signer.
- Destination policies that check resolved addresses and can narrow a client's
  access by host and address class.
- Collected responses with per-response and batch limits, plus streamed bodies
  with explicit ownership, trailers, and close behavior.
- Ordered batches with a caller-selected concurrency bound.
- A finite deadline on every call (30 seconds unless the call sets one),
  enforced by the calling process, plus idle timeouts and cancellation tokens.
- Typed failures with submission evidence (`NotSent` or `MaybeSent`) and any
  response status and headers already received.
- Ordered offline scripts and local cassette recording, loading, playback, and
  configurable redaction.
- Sinal lifecycle events with request IDs, optional correlation, and client
  labels.

## When to use it

Use HTTP Gun for API calls in supervised Erlang applications, streamed reads of
large responses, or tests with deterministic offline responses and recorded
exchanges. It is a transport client: provider
adapters still own authentication, status and content interpretation, retries,
protocol framing such as SSE, and reconciliation of external effects.

## Install

HTTP Gun requires Gleam 1.18 or newer on the Erlang target. Add it from Hex:

```sh
gleam add http_gun
```

Commit the application's `gleam.toml` and `manifest.toml` to retain the resolved versions.

## Send a request

This excerpt uses `server`, `local_request`, and `local_config` from the
[complete ordinary consumer](examples/ordinary/src/http_gun_consumer.gleam).
That consumer starts a local fixture and explicitly permits loopback access.

<!-- prettier-ignore-start -->

<!-- snips: examples/ordinary/src/http_gun_consumer.gleam#send-request -->
```gleam
let req = local_request(server())
// The common path: start a client, send, read the collected response, stop.
let assert Ok(client) = http_gun.start(local_config())
let assert Ok(reply) = http_gun.send(client, req)
let assert 200 = reply.response.status
let assert <<"abc":utf8>> = reply.response.body
http_gun.stop(client)
```

<!-- prettier-ignore-end -->

`send` collects the response body up to its configured limit. Statuses such as
404 and 500 are still response data. For a streaming response, scope body cleanup
with `with_response` and read chunks using `body.next`:

<!-- prettier-ignore-start -->

<!-- snips: examples/ordinary/src/usage_views.gleam#stream-body -->
```gleam
let assert Ok(3) = {
  use response <- http_gun.with_response(stream, req, fn(failure) { failure })
  count(response.body, 0)
}
```

<!-- prettier-ignore-end -->

The [consumer source](examples/ordinary/src/usage_views.gleam) includes the
`count` helper and runs this example against a local server.

## Test with playback

A playback client answers from a script or a loaded cassette and never opens a
connection. A request that does not match fails with `PlaybackMismatch`, and
one after the last exchange with `PlaybackExhausted`. When the code under test
handles those failures itself, ask the client before stopping it. This excerpt
comes from the [offline usage example](examples/ordinary/src/usage_offline.gleam).

<!-- prettier-ignore-start -->

<!-- snips: examples/ordinary/src/usage_offline.gleam#verify-playback -->
```gleam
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
```

<!-- prettier-ignore-end -->

A test that normalises volatile request values (a time, an id) can rewrite
request bodies only, so a recorded answer is never edited, and can store only
the request headers it names, plus `content-type`. `cassette.redact` applies a
grown policy to a loaded cassette without recording again; the caller encodes
the result and writes the file.

<!-- prettier-ignore-start -->

<!-- snips: examples/ordinary/src/usage_offline.gleam#masked-requests -->
```gleam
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
```

<!-- prettier-ignore-end -->

## Runtime ownership

Each client has a pool process that admits requests and assigns connection
capacity. Each response has a body owner that coordinates the HTTP exchange;
only the process that opened a body may read it. Gun handles HTTP wire
protocols. An optional recorder captures exchanges, and lifecycle events go to
Sinal handlers.

```mermaid
flowchart LR
  caller[Calling process] -->|send / open / batch| pool[Client pool process]
  pool -->|admit and lease| body[Body owner]
  body -->|requests and cancellation| gun[Gun connections]
  gun -->|response events| body
  caller -->|next / close| body
  pool -. lifecycle events .-> sinal[Sinal handlers]
  body -. lifecycle events .-> sinal
  body -. optional capture .-> recorder[Recorder]
```

## Operational limits

- The default destination policy admits public addresses and permits plaintext
  HTTP. Local tests must opt into loopback; set the policy to
  `destination.RequireTls` with `destination.with_plaintext` when plaintext
  must be refused.
- The collection limit applies to `send` and `batch`; streaming has separate
  buffering and open-body limits. These limits do not bound all memory used by
  Gun, Cowlib, or the Erlang VM.
- HTTP Gun does not retry automatically. Use failure evidence and request
  idempotency when deciding whether an application retry is safe.
- Cassettes remove common credential headers by default, and replace common
  credential names (such as `client_secret`, `access_token`, `refresh_token`,
  `password`, compared without case, `-` or `_`) in query parameters and in
  form and JSON bodies with `REDACTED`. A form or JSON body that cannot be
  scanned is stored as `REDACTED-UNPARSABLE`. Unlisted headers, parameters
  and fields, and bodies of other content types, are still stored. Add
  redaction for application secrets and inspect fixtures before sharing them.
  `redaction.request_fields_only` and `redaction.keeping_request_body_fields`
  store more (answers as received; named fields of JSON request bodies), and
  the caller then owns keeping secrets out of what they keep.
  Cassette files are created with mode `0600`. Publication is atomic, but
  crash durability is not promised.
- Cassettes use schema 3: laid out over many lines, with a text body containing a
  newline stored as its lines, so a re-recorded answer diffs line by line and
  reads back byte for byte. Cassettes written by HTTP Gun 0.1.x (schema 2)
  are no longer read; convert them on the commit the
  [changelog](CHANGELOG.md#upgrading-cassettes) names before upgrading.
  Files are larger than in schema 2 (about a quarter for a streamed answer),
  so raise `max_bytes` on `load` where it was tight.
- Sinal events are best effort. Without a forwarder route, handlers run inside
  client processes and a slow handler can delay requests.
- Streamed uploads, redirect following, decompression, proxies, cookie/cache
  adapters, and generic SSE framing are not implemented.

## Examples and reference

The [ordinary consumer](examples/ordinary/README.md) runs the public API
examples. See the [async feed recipe](examples/async/README.md) for application
owned jobs and sinks, and the [mTLS consumer](examples/mtls/README.md) for
client identity setup, rotation and signers that keep the private key outside
the client. The [public API](src/http_gun.gleam),
[design](docs/design/design-layer.pdf), and [coverage map](docs/COVERAGE.md) describe
the package contracts. [Benchmark notes](docs/BENCHMARKS.md) report retained local
workload measurements; they predate this checkout and make no performance
promise.

The [changelog](https://github.com/gleam-dream/http_gun/blob/main/CHANGELOG.md)
records releases and additions to public error variants.
