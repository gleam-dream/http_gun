<a id="adr-0029"></a>

# 0029: A view's body limit bounds every read

Date: 2026-12-28
Status: Accepted

## Decision

- `http_gun.with_body_limit(client, bytes)` bounds each response body through
  that view, however the recipient reads it.
- The body owner counts bytes as they arrive and ends the exchange at the
  chunk that passes the limit. The reader still receives the chunks that fit,
  then `LimitExceeded(ResponseBodyBytes, limit, observed)` with `MaybeSent`
  and the response status. Every later read returns the same failure.
- Of several limits set on one view the smallest applies.
- A body over the limit always fails. The `Overflow` type (`Fail`,
  `Truncate`) and `Buffered.truncated` are removed.
- For `send` and `batch` a view's limit takes the place of
  `config.with_max_response_body_bytes`, larger or smaller. That setting
  still bounds only collected bodies, so a stream has no size limit unless a
  view sets one.

## Rationale and alternatives

- The limit used to apply only to `send` and `batch`. `open` and
  `with_response` accepted the same view and ignored its limit without an
  error. An application that passed a limited client to a library could not
  know whether the library collected or streamed, so it could not know
  whether its limit held. Timeouts, cancellation and destination policies
  already applied to both ways of reading.
- The latest limit used to replace an earlier one, so a library that set its
  own limit lifted the application's. `with_destination` already narrows for
  the same reason.
- Moving the limit to an argument of `send` was rejected: the application
  could then not bound the replies a library reads through its client.
- Keeping the behavior and documenting it was rejected: the call still
  reads as a limit on every body.
- Truncation was rejected for streams and removed from `send`. A prefix
  returned as a success can be decoded as a complete document. A reader that
  wants the first bytes opens the response, keeps the chunks it reads and
  closes the body.
- Applying the 8 MiB default to streams was rejected: it would end long
  streams, such as server-sent events, that no one asked to limit.
- Counting where the caller reads was rejected: the owner is the only place
  every way of reading passes through, and it can stop the transfer before
  the reader asks for the chunk that does not fit.

## Consequences

- A client that carries both limited downloads and long streams needs the
  limit on the view used for the downloads only. A limit on the shared
  handle ends the streams too.
- The limit counts body bytes as received, after transfer framing and before
  any decompression by the application. It does not bound memory used by Gun,
  Cowlib or the VM.
- A recording keeps the chunks that fit and the `LimitExceeded` failure, so
  playback returns that failure even through a view without a limit. A
  collected body over the default limit is still recorded as abandoned when
  the collection closes an unfinished response, and as complete when the
  whole body had already arrived.
- Lifecycle events report `Failed` for a body a view's limit ended. They
  reported `LocallyCancelled` when `send` closed such a body.

## Evidence

- `test/http_gun_stream_test.gleam` covers the end of a live stream at the
  limit and its closed socket, every way of reading, the smallest of several
  limits, a limit of exactly the body and of zero, and the default that leaves
  streams unbounded.
- `test/http_gun_recording_test.gleam` records a body over a view's limit and
  plays it back. `test/http_gun_options_test.gleam` covers the headers kept on
  a failure and the refusal of a negative limit.
