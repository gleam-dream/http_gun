<a id="adr-0028"></a>

# 0028: Match playback by request on request

Status: Accepted

## Decision

- `testing.in_any_order(script)` is a playback setting, like
  `testing.repeating` and `testing.ignoring_headers`. Under it each request
  takes the first unused exchange, in script order, that matches it, under
  the same normalisation, redaction and ignored headers as in order. By
  default an exchange matches when its match key equals the request's; with
  `testing.matching`, the custom matcher replaces that equality, and the
  request takes the first unused exchange the matcher accepts. Cassettes do
  not store the setting.
- A used exchange is never matched again within a pass. Identical requests
  therefore take their exchanges in script order, and the reply each
  request receives does not depend on how requests were ordered.
- A request that matches no unused exchange fails with
  `PlaybackMismatch(position)`, where `position` is the first unused
  exchange's, and consumes nothing. For `testing.verify` the session keeps
  it as one `Mismatch` against each of the first three unused exchanges, in
  script order: adjacent entries sharing `actual`, each with that
  exchange's position and request. It counts as one refused request toward
  the 64 kept. With no unused exchange, the request fails with
  `PlaybackExhausted`, as in order.
- With `testing.repeating`, a pass ends once every exchange was used, and the
  next starts with every exchange unused. In order this is the existing rule
  (the last exchange is used last); in any order a request matching only
  exchanges used in the current pass is refused, as in order.
- The default stays in order: a request is compared with the next exchange
  only.

## Rationale and alternatives

- In order, one cursor follows admission. Code whose requests are reordered,
  by concurrency or by a test that changes the order of its calls, cannot
  replay a script recorded in another order: the first out-of-order request
  fails with `PlaybackMismatch`, and a custom matcher that accepts more only
  swaps the replies. The workaround, a one-exchange script and a new client
  per call, gives up `verify` and replay across calls.
- ADR 0005 rejected first-match lookup because it loses ordered
  repeated-request behavior. That holds for a lookup that may return an
  exchange already used, as a fixture-per-request store does. Here an
  exchange answers once per pass and ties go to script order, so a request
  repeated with different answers, such as polling a status, still receives
  them in recorded order. The default keeps ADR 0005's order for scripts
  that rely on it.
- Matching the best rather than the first exchange was rejected: a custom
  matcher returns only a `Bool`, and a ranking would make the outcome depend
  on more than script order.
- Keeping a refusal against the first unused exchange alone said only which
  exchange came first, not what the request was meant to match. Listing it
  against the nearest unused exchanges shows the request that matched
  nothing beside each expected request, so a test sees why each was not
  taken, and it keeps the verdict types closed (ADR 0018): the entries are
  ordinary `Mismatch` values, and no field or variant is added.
  `PlaybackMismatch` keeps its single position, the first unused exchange's,
  which the default order would also have compared.
- Listing every unused exchange was rejected: one refusal against a large
  script would hold a copy of most of it, and the nearest exchanges in
  script order are the ones a reordered request most likely meant. Three
  is enough to tell a request with a wrong field from one with no
  counterpart; `Verdict.unused` gives the rest.
- A new failure reason or a new verdict field naming the candidates was
  rejected: either changes a closed public type.
- Forbidding the combination with `repeating` was considered. A pass that
  ends when every exchange was used is the in-order rule restated, so the
  combination has one meaning and needs no new type.

## Consequences

- A script played in any order also accepts the recorded order, so a test
  that must prove the order of requests keeps the default.
- With a loose custom matcher, any order takes the first unused exchange,
  which is what in order takes; a matcher that accepts every request makes
  the two orders equal.
- Matching in any order compares a request with up to every unused
  exchange; the cost grows with the script, which the 16 MiB budget bounds.
- In any order, `Verdict.mismatched` can hold up to three entries for one
  refused request, so its length is not the number of refused requests.
  Grouping adjacent entries by `actual` does not recover that number either:
  two identical refused requests in a row produce adjacent entries with the
  same `actual`. A test that needs the count counts the requests that failed
  with `PlaybackMismatch`.

## Evidence

- `test/http_gun_cassette_test.gleam`
  (`in_any_order_answers_requests_out_of_script_order_test`,
  `in_any_order_gives_identical_requests_their_exchanges_in_order_test`,
  `in_any_order_refuses_a_request_matching_no_unused_exchange_test`,
  `in_any_order_explains_a_refusal_against_the_nearest_unused_exchanges_test`,
  `in_any_order_keeps_64_explained_refusals_test`,
  `in_any_order_repeats_after_every_exchange_was_used_test`). The first
  replays a script round-tripped through `cassette.encode` and
  `cassette.parse` in the reverse order; each failed in order before the
  setting existed.
- `examples/ordinary/src/usage_offline.gleam` (`any_order`).
