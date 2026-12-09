<a id="adr-0027"></a>

# 0027: Keep named fields in request bodies on request

Date: 2026-12-09
Status: Accepted

## Decision

- `redaction.keeping_request_body_fields(redaction, names)` keeps the value
  of the named fields in form and JSON request bodies, even when the
  credential list holds the name, whichever call added it. Names compare as
  other names do: without case and ignoring `-` and `_`.
- Query parameters, headers and response bodies are redacted as before. The
  query keeps `REDACTED` for a kept name, a credential header is never kept,
  and response bodies stay governed by the default or by
  `request_fields_only`.
- Repeated calls add names. The call cannot be undone on a redaction, like
  `request_fields_only`. Keeping a name the credential list does not hold
  changes nothing.
- Matching applies the same redaction to both sides, so a kept field is
  compared exactly.
- It is the second call, after `request_fields_only`, that stores more. The
  caller then owns keeping secrets out of the fields it names.
- `testing.exchange` keeps storing its request under `redaction.default()`,
  so a script built from a real request never holds its credentials, and
  `cassette.encode`, which applies no redaction, cannot write them.
  `testing.exchange_under(redaction, request, reply)` stores the request under
  a given redaction, so a hand-built script expects a kept field's value when
  it is given the playback client's redaction. Storing scripted requests as
  written and redacting only when compared was rejected: it would let a
  script built from a real prepared request, as LLM Wire's fixtures are,
  carry its API key into an encoded cassette.
- This supersedes, for named request-body fields only, ADR 0018's rejection
  of narrowing the default credential list. ADR 0018's rejection of letting a
  named credential header survive stands.

## Rationale and alternatives

- One credential list serves the query, form pairs and JSON keys, and it
  holds generic names such as `code`, `key`, `token` and `secret`. An
  application whose own request uses such a name for data (an LLM tool whose
  argument is `code`) recorded `"code": "REDACTED"`, and playback, which
  redacts both sides, then matched any value. A replay could not show that
  the code under test sent the request it recorded.
- ADR 0018 rejected narrowing the default because it silently weakens a
  published security default. This exemption is not silent: nothing changes
  unless a caller names the field, the name is in the caller's code beside
  the request that uses it, and only request bodies are affected. A request
  body is written by the application, so the application knows which of its
  fields hold data; the query and headers carry credentials by convention,
  and response bodies are written by someone else, so neither is exempted.
- Renaming the field in the application was rejected: the name is often
  fixed by a provider's or a model's schema, and the library should not
  dictate an application's wire format.
- A custom matcher (`testing.matching`) was rejected: it restores exact
  comparison only where the stored value survives, and the stored value is
  already `REDACTED`, so no matcher can compare it. It also makes every
  consumer rebuild the comparison.
- A `with_request_body` rewrite cannot undo field redaction, which runs
  before it.
- Exempting a name everywhere (query and responses too) was rejected: it
  widens the exemption past the request bodies the application owns.

## Consequences

- A cassette recorded with a kept field holds that field's value; the
  consumer inspects it before sharing, as it does for unlisted fields.
- A cassette recorded under the opt-in does not match a client configured
  without it, and the reverse, unless re-recorded or cleaned with
  `cassette.redact`, because the two sides differ in the kept field.
- `redaction.body_for` keeps using the whole credential list, as for a
  response body; `redaction.request` and `cassette.redact` show what a
  recording stores.

## Evidence

- `test/http_gun_recording_test.gleam`
  (`keeping_request_body_fields_stores_and_compares_the_field_test`) records
  a JSON request with `code`, then replays it: an identical request is
  answered and a differing `code` is refused.
- `test/http_gun_secret_test.gleam`
  (`keeping_request_body_fields_keeps_form_and_json_fields_test`,
  `keeping_request_body_fields_never_keeps_the_query_or_headers_test`).
- `examples/ordinary/src/usage_offline.gleam` (`kept_tool_arguments`).
