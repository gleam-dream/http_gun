<a id="adr-0030"></a>

# 0030: A view only narrows its bounds

Date: 2026-12-30
Status: Accepted

## Decision

- Of several deadlines set on one view with `http_gun.with_deadline` the
  earliest ends the request.
- `http_gun.with_cancellation` adds a token to the view. Any of its tokens
  ends an unfinished request. `with_additional_cancellation` is removed.
- `config.with_max_response_body_bytes` is removed. `with_body_limit` is the
  only limit on the size of a response body. Without one, `send` and `batch`
  collect up to a fixed limit that no setting changes, and a stream has no size
  limit.
- `with_timeout`, `with_idle_timeout` and `with_correlation` still hold one
  value that the latest call replaces.

This supersedes the replacement semantics of `with_cancellation` in ADR 0012
and the place of the configured limit in ADR 0029.

## Rationale and alternatives

- An application hands its client to a library as a view. Destination policies
  and body limits already only narrowed there (ADR 0029). Deadlines and tokens
  were replaced, so a library that attached its own ended the application's
  control without an error. An LLM client that attached its own token to the
  application's view kept a generation running for 3 seconds after the
  application had cancelled it at 0.3 seconds.
- ADR 0012 added `with_additional_cancellation` for libraries that knew about
  the problem and kept the replacement for the others. The shorter name did
  the harmful thing. No caller needs the replacement: a handle is a value, so
  code that wants a view without a token starts from the handle it had before
  attaching it.
- A timeout differs from a deadline. It says how long one request may take
  and is measured from each call. It has a default, and a long-lived stream
  must be able to lengthen it. An application that bounds the
  work of a library uses a deadline. Making timeouts narrow was rejected: a
  library that knows its requests are slow could not raise a general timeout,
  and nothing would report why.
- The configured body limit bounded `send` and `batch` and said nothing about
  streams, and a view could raise it. An application that set it as a bound
  got none from a library that streamed. Applying it to streams was rejected
  as in ADR 0029: a default that suits a collected body would end long streams. Keeping it as a
  configurable default was rejected: it is a second way to say what
  `with_body_limit` on the shared handle says, with weaker effect.

## Consequences

- A view cannot be loosened. Code that needs a later deadline or fewer tokens
  derives the view from an earlier handle.
- An application that wants a smaller limit on collected bodies, and none on
  streams, uses two views.
- A supervised client keeps no view. The application applies its bounds to the
  handle from `http_gun.named`.
- The compiler names each use of the two removed functions. It does not name a
  call that relied on replacing a deadline or a token.

## Evidence

- `test/http_gun_options_test.gleam` ends a request at the earlier of two
  deadlines in both orders, and by either of two tokens while the other stays
  usable. `examples/ordinary/src/cancellation_checks.gleam` covers two tokens
  before submission, in the queue and while a body streams.
- `test/http_gun_stream_test.gleam` covers the fixed limit, its absence for
  streams and a larger view limit.
