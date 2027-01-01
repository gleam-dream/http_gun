# Migrating HTTP Gun

| From | To  | Read                                                                    |
| ---- | --- | ----------------------------------------------------------------------- |
| 0.5  | 0.6 | [Migrating from HTTP Gun 0.5 to 0.6](#migrating-from-http-gun-05-to-06) |
| 0.3  | 0.4 | [Migrating from HTTP Gun 0.3 to 0.4](#migrating-from-http-gun-03-to-04) |

The [changelog](https://github.com/gleam-dream/http_gun/blob/main/CHANGELOG.md) lists the changes of every other version.

# Migrating from HTTP Gun 0.5 to 0.6

Change the dependency to `http_gun >= 0.6.0 and < 0.7.0` in `gleam.toml`. The compiler finds the first two changes. **It does not find the last three**, so search for the functions they name.

| Change                                                                                | Who must act                                                              |
| ------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| [A body over the limit always fails](#a-body-over-the-limit-always-fails)             | Everyone who calls `http_gun.with_body_limit` or reads `truncated`        |
| [The body limit is set on a view only](#the-body-limit-is-set-on-a-view-only)         | Code that calls `config.with_max_response_body_bytes`                     |
| [A body limit bounds streams too](#a-body-limit-bounds-streams-too)                   | Code that sets a body limit and calls `open` or `with_response`           |
| [A view keeps the limits it already has](#a-view-keeps-the-limits-it-already-has)     | Code that sets a deadline, a token or a body limit on a view that has one |
| [A timeout is no longer `DeadlineExceeded`](#a-timeout-is-no-longer-deadlineexceeded) | Code that matches `DeadlineExceeded`, or stores failures or cassettes     |

## A body over the limit always fails

**What changed.** `http_gun.with_body_limit` takes two arguments. The type `http_gun.Overflow`, with `Fail` and `Truncate`, and the field `Buffered.truncated` are removed. A body over the limit fails with `LimitExceeded(ResponseBodyBytes, ..)`.

**What to do.** Remove `Fail`:

```gleam
// 0.5
let client = http_gun.with_body_limit(client, 1_048_576, http_gun.Fail)

// 0.6
let client = http_gun.with_body_limit(client, 1_048_576)
```

If you used `Truncate` to read only the start of a body, open the response, read the chunks that you need and close it. Open it on a client without a body limit. In 0.5 the limit of the preview replaced an earlier one. In 0.6 the earlier limit still applies, and a body over it can end the read with `LimitExceeded`.

```gleam
// 0.5
let preview = http_gun.with_body_limit(client, 1024, http_gun.Truncate)
use reply <- result.map(http_gun.send(preview, request))
#(reply.response.body, reply.truncated)

// 0.6
use response <- result.try(http_gun.open(client, request))
let start = first_bytes(response.body, 1024, <<>>)
body.close(response.body)
start

/// The first `wanted` bytes, and whether the body has more.
fn first_bytes(
  from: body.Body,
  wanted: Int,
  read: BitArray,
) -> Result(#(BitArray, Bool), error.Failure) {
  case bit_array.byte_size(read) > wanted {
    True -> {
      let start = bit_array.slice(read, 0, wanted) |> result.unwrap(read)
      Ok(#(start, True))
    }
    False ->
      case body.next(from) {
        Ok(body.Chunk(chunk)) ->
          first_bytes(from, wanted, bit_array.append(read, chunk))
        Ok(body.End(..)) -> Ok(#(read, False))
        Error(failure) -> Error(failure)
      }
  }
}
```

The function reads until it has more than `wanted` bytes or the body ends. It can therefore tell a body of exactly 1,024 bytes from a longer one, as `truncated` did. A read that fails before that point returns the failure, as `send` did, but `error.headers` is empty for it. If you read a header such as `retry-after` from the failure, take it from `response.headers` instead. Those headers are not redacted, so do not log or store them whole.

## The body limit is set on a view only

**What changed.** `config.with_max_response_body_bytes` and the setting `config.MaxResponseBodyBytes` are removed.

**Why.** The setting bounded `send` and `batch` but not streams, and a view could raise it.

**What to do.** Set the limit on the client handle that the application shares. Without a limit, `send` and `batch` still accept 8 MiB:

```gleam
// 0.5
let settings =
  config.default() |> config.with_max_response_body_bytes(1_048_576)
use client <- result.map(http_gun.start(settings))
client

// 0.6
use client <- result.map(http_gun.start(config.default()))
http_gun.with_body_limit(client, 1_048_576)
```

For a supervised client, apply the limit to the handle from `http_gun.named`, because views are not stored in the pool.

## A body limit bounds streams too

**What changed.** The body limit of a view bounds every response read through it. It applied to `send` and `batch`, and `open` and `with_response` ignored it without an error. A reader now receives the chunks that fit, and then the failure `LimitExceeded(ResponseBodyBytes, ..)` with the status of the response. Lifecycle events report such a body as `Failed`, where they reported `LocallyCancelled`.

**What to do.** Look for views with a body limit that also carry long streams, such as server-sent events. Set the limit only on the view for the other calls:

```gleam
// 0.5: the stream ignored the limit
let client = http_gun.with_body_limit(client, 1_048_576, http_gun.Fail)
http_gun.open(client, events)

// 0.6
let downloads = http_gun.with_body_limit(client, 1_048_576)
http_gun.open(client, events)
```

Libraries that you give a client to read through it too. Give them a client without the limit, unless they should obey it.

## A view keeps the limits it already has

**What changed.** A call on a view can only make it stricter:

| Function            | 0.5                                   | 0.6                                 |
| ------------------- | ------------------------------------- | ----------------------------------- |
| `with_deadline`     | the last deadline replaced the others | the earliest deadline applies       |
| `with_cancellation` | the last token replaced the others    | every token can cancel the requests |
| `with_body_limit`   | the last limit replaced the others    | the smallest limit applies          |

`http_gun.with_additional_cancellation` is removed, because `with_cancellation` now does the same.

**Why.** A library that set its own deadline or token on the client of an application removed the application's, and nothing reported it.

**What to do.** Replace `with_additional_cancellation` with `with_cancellation`. Then look for code that gives a view more time, another token or a larger limit. Start from the client without the limit instead:

```gleam
// 0.5: the second deadline replaced the first
let brief = http_gun.with_deadline(client, soon)
let long = http_gun.with_deadline(brief, late)

// 0.6
let brief = http_gun.with_deadline(client, soon)
let long = http_gun.with_deadline(client, late)
```

`with_timeout` and `with_idle_timeout` still replace the earlier value.

## A timeout is no longer `DeadlineExceeded`

**What changed.** A request that runs out of time has one of two reasons:

| Reason             | What ended the request                                              | `error.is_retryable`                                     |
| ------------------ | ------------------------------------------------------------------- | -------------------------------------------------------- |
| `RequestTimeout`   | the time of `with_timeout`, or the default of 30 seconds            | `True` if nothing was sent, or for an idempotent request |
| `DeadlineExceeded` | the deadline that the application set with `http_gun.with_deadline` | `False`                                                  |

Both were `DeadlineExceeded`, and both keep the kind `TimedOut`.

**Why.** After a timeout, the next request has the whole time again. After a passed deadline, every later request through that view fails. A retry loop that followed `is_retryable` repeated requests that could not be sent.

**What to do.** Code that asks `error.kind` or `error.is_retryable` needs no change. If you match `DeadlineExceeded`, decide which of the two you mean:

```gleam
// 0.5
case error.reason(failure) {
  error.DeadlineExceeded -> too_slow()
  _ -> failed(failure)
}

// 0.6
case error.reason(failure) {
  error.RequestTimeout -> too_slow()
  error.DeadlineExceeded -> out_of_time()
  _ -> failed(failure)
}
```

A failure or a cassette that an earlier version stored as `deadline_exceeded` reads back as `DeadlineExceeded`. Rename it to `request_timeout` where a timeout was meant. Search dashboards and alerts for the old name too.

# Migrating from HTTP Gun 0.3 to 0.4

HTTP Gun 0.4.0 is a breaking release. Change the dependency to `http_gun >= 0.4.0 and < 0.5.0` in `gleam.toml`, and `sinal` to `>= 0.2.0 and < 0.3.0` if the application depends on Sinal directly. Then work through the sections below in order. The first one affects most applications.

| Change                                                                                          | Who must act                                                                                                            |
| ----------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| [Every call has a deadline its caller enforces](#every-call-has-a-deadline-its-caller-enforces) | Code that calls `config.with_request_timeout`, or passes `config.Infinity` or `config.After` to `http_gun.with_timeout` |
| [Sinal 0.2 binds handlers to their process](#sinal-02-binds-handlers-to-their-process)          | Applications that attach HTTP Gun lifecycle handlers                                                                    |
| [A refusal on a closing connection is not sent](#a-refusal-on-a-closing-connection-is-not-sent) | Retry code that matches `PeerDraining` or `MaybeSent`                                                                   |
| [Gun's closing timer is off](#guns-closing-timer-is-off)                                        | Code that relied on a response being cut 15 seconds after `connection: close`                                           |
| [A verify call can end with `NotAnswered`](#a-verify-call-can-end-with-notanswered)             | Code that matches `testing.VerifyError` exhaustively                                                                    |
| [Header names and values are always text](#header-names-and-values-are-always-text)             | Code that reads raw bytes from response header or trailer values                                                        |
| [Other behaviour changes](#other-behaviour-changes)                                             | Code that depends on 0.3 read, batch, GOAWAY or queue behaviour                                                         |

## Every call has a deadline its caller enforces

**What changed.** Every request now has a finite deadline, fixed when the call is made. The deadline is the view's `with_deadline`, the view's `with_timeout` measured from the call, the earlier of the two when both are set, or 30 seconds from the call when neither is. The calling process enforces it: it waits for the pool and then for the body owner until the deadline plus 500 ms, and then returns `DeadlineExceeded` with `MaybeSent`. Body reads, body closes and pool queries such as `http_gun.stats` are bounded the same way. A reply that arrives after the caller stopped waiting never reaches its mailbox.

The request timeout is no longer part of the client configuration:

- `config.with_request_timeout` is removed.
- The `config.RequestTimeout` setting, which `config.validate` could name in a `ConfigError`, is removed.
- `http_gun.with_timeout` takes a `gleam/time/duration.Duration` instead of a `config.Timeout`. `config.Infinity` can no longer lift the request bound.
- A timeout of zero or less fails the call at once with `DeadlineExceeded` and `NotSent`.

The connect, pool and idle timeouts are unchanged, and `config.with_idle_timeout` still accepts `config.Infinity`.

**Why.** In 0.3 the pool and the body owner enforced the deadline, and the caller waited for them without a bound. A pool that was alive but stuck, for example behind a synchronous telemetry handler, held every caller past every timeout. A handle from `http_gun.named(name)` carries no configuration, so only the call can carry a deadline its caller knows.

**What to do.** Move the request timeout from the configuration to the client handle. Apply it once to the handle the application shares, or per call on a view:

```gleam
// 0.3
let settings =
  config.default()
  |> config.with_request_timeout(config.After(duration.seconds(10)))
let assert Ok(client) = http_gun.start(settings)

// 0.4
let assert Ok(client) = http_gun.start(config.default())
let client = http_gun.with_timeout(client, duration.seconds(10))
```

For a supervised client, apply the view to the handle from `named`, because views are not stored in the pool:

```gleam
let client = http_gun.named(name) |> http_gun.with_timeout(duration.seconds(10))
```

Replace `config.After(d)` with `d` in every `http_gun.with_timeout` call. Code that relied on the 30-second default needs no change.

A long-lived stream such as server-sent events chooses a long timeout and opens a new request when the response ends, as SSE clients already do after a disconnect:

```gleam
// 0.3
let stream = client |> http_gun.with_timeout(config.Infinity)

// 0.4
let stream = client |> http_gun.with_timeout(duration.hours(1))
```

A caller that retries on `DeadlineExceeded` must treat the new `MaybeSent` answer as it treats any other `MaybeSent` failure: send a non-idempotent request again only when the application can prove the server did not act on it. `error.is_retryable(failure, idempotent:)` already makes that distinction.

## Sinal 0.2 binds handlers to their process

**What changed.** HTTP Gun 0.4 depends on Sinal 0.2. In Sinal 0.2, a handler attached with `sinal.observe` or `sinal.attach` belongs to the process that attached it and is removed when that process exits. HTTP Gun's own events are unchanged.

**What to do.** Attach handlers for HTTP Gun lifecycle events (`telemetry.event()`) from a long-lived process, such as one the application supervises, never from a request or a setup function that returns. If the application depends on Sinal directly, move its range to `sinal >= 0.2.0 and < 0.3.0`. The [Sinal migration guide](https://github.com/gleam-dream/sinal/blob/main/docs/MIGRATION.md) lists the rest of Sinal's changes.

## A refusal on a closing connection is not sent

**What changed.** After an HTTP/2 peer sends GOAWAY, Gun refuses new requests on that connection without writing them. HTTP Gun now reports that refusal as `RequestFailed(PeerDraining)` with `NotSent`; in 0.3 it was `MaybeSent`. `PeerDraining` is a network failure, so `error.is_retryable(failure, idempotent: False)` is now true for it. The pool also stops admitting requests to a connection whose peer is going away, so at most the first request after a GOAWAY is refused on each connection.

**Why.** Gun answers a request made in its closing state before any byte reaches the socket. ADR 0023 records the evidence.

**What to do.** Retry code that already follows `error.is_retryable` needs no change; it now sends such a POST again. Code that matched `#(RequestFailed(PeerDraining), MaybeSent)` must match `NotSent` instead.

## Gun's closing timer is off

**What changed.** HTTP Gun sets Gun's `closing_timeout` to `infinity` for HTTP/1.1 and HTTP/2. In 0.3 a streamed response that announced `connection: close`, or that was in flight when an HTTP/2 peer sent GOAWAY, was cut 15 seconds after Gun entered its closing state and failed with `RequestFailed(PeerClosed)` and `MaybeSent`. In 0.4 only the call's deadline, the idle timeout, cancellation, `body.close`, the end of the response or a transport failure ends such a response.

**What to do.** Nothing, unless the application relied on the 15-second cut. Such an application sets the bound it wants with `http_gun.with_timeout` or `config.with_idle_timeout`.

## A verify call can end with `NotAnswered`

**What changed.** `testing.verify` is bounded by the view's deadline. When the client does not answer in time it returns `Error(testing.NotAnswered)`, a new `VerifyError` variant. The client may still be running, and a later `verify` may answer. `ClientStopped` now means only that the client has stopped; in 0.3 a call to a client that did not answer waited without a bound.

**What to do.** Add the variant to every `case` over `VerifyError`, or the code no longer compiles:

```gleam
case testing.verify(client) {
  Ok(verdict) -> verdict
  Error(testing.NotPlayback) -> panic as "not a playback client"
  Error(testing.ClientStopped) -> panic as "client stopped"
  Error(testing.NotAnswered) -> panic as "client did not answer in time"
}
```

## Header names and values are always text

**What changed.** Response, informational and trailer header names and values are `String`s, and a Gleam `String` must be UTF-8. In 0.3 HTTP Gun passed on the bytes the peer sent, so a value such as an ISO-8859-1 filename reached the caller as a `String` that was not text, and `string.lowercase` on it raised. In 0.4 a name or value that is valid UTF-8 is kept as sent, and any other is read as ISO-8859-1, which maps every byte to one code point. A header name with such a byte still fails the token check, and the request ends with `RequestFailed(ProtocolError)`.

**What to do.** Nothing for code that treats header values as text. Code that needs the original bytes of a converted value encodes the string back to ISO-8859-1. Header byte limits now count the converted text, so a converted value counts up to twice its size on the wire.

## Other behaviour changes

- `body.next_within` ends within its wait plus half a second even when the body owner cannot answer, and returns `None`. A chunk the owner sent to a read that had already given up is delivered to the next read, so no chunk is skipped.
- A read from the process that owns the body replaces a read it gave up on, instead of failing with `ReadConflict`. A read from another process still fails with `ReadConflict` while a read is pending.
- When `http_gun.batch` cannot read its byte limit from the client before the view's deadline, it runs no request and every position fails with `DeadlineExceeded` and `NotSent`.
- A body owner that exits before it sends the response head no longer leaves the caller waiting. The call fails with `RequestFailed(UnknownTransport)` and `MaybeSent`.
- With a per-origin connection limit of 1, a request that finds the only connection going away waits in the queue for a new connection, and fails with the pool timeout and `NotSent` if none becomes free. In 0.3 it failed at once with `PeerDraining` and `MaybeSent`.
- A burst of requests to an origin with no connection now prepares up to the per-origin limit of connections at once, within the total limit, instead of one at a time. `stats.queued_requests` counts only requests that hold no preparation, so it falls sooner during such a burst. A preparation that fails still fails every request waiting in its lane. A preparation's connect timeout is its own; a request near its deadline at the head of the lane no longer shortens or discards a connection that a later request could use. An HTTP/2 connection waiting for the peer's first SETTINGS counts as a preparation, so a single request no longer opens a second connection meanwhile.
