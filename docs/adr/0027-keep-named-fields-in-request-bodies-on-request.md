<a id="adr-0027"></a>

# 0027: Keep named fields in request bodies on request

Date: 2026-12-09
Status: Accepted

## Decision

- `redaction.keeping_request_body_fields(redaction, names)` keeps the value
  after the named object keys, at any depth, in JSON request bodies, even
  when the credential list holds the name, whichever call added it. Names
  compare as other names do: without case and ignoring `-` and `_`. A kept
  key written with an escape is still replaced, as every escaped key is, and
  credential keys inside a kept value are still replaced.
- Form request bodies keep the full redaction, percent-encoded names
  included. OAuth's authorization `code` travels in a form body, and the
  motivating case, LLM tool arguments, is JSON.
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
  so a script built from a real request never holds a credential under one
  of the default names, and `cassette.encode`, which applies no redaction,
  cannot write those.
  `testing.exchange_under(redaction, request, reply)` stores the request under
  a given redaction, so a hand-built script expects a kept field's value when
  it is given the playback client's redaction. Storing scripted requests as
  written and redacting only when compared was rejected: it would let a
  script built from a real prepared request, as LLM Wire's fixtures are,
  carry its API key into an encoded cassette.
- ADR 0018 rejected narrowing the default credential list for response
  bodies, the scope `request_fields_only` decided. This decision does not
  supersede that rejection: it applies to a different scope, named fields of
  JSON request bodies, and response bodies keep ADR 0018's rule. ADR 0018's
  rejection of letting a named credential header survive also stands.

## Rationale and alternatives

- One credential list serves the query, form pairs and JSON keys, and it
  holds generic names such as `code`, `key`, `token` and `secret`. An
  application whose own request uses such a name for data (an LLM tool whose
  argument is `code`) recorded `"code": "REDACTED"`, and playback, which
  redacts both sides, then matched any value. A replay could not show that
  the code under test sent the request it recorded.
- ADR 0018 rejected narrowing the default for responses because it silently
  weakens a published security default. This exemption is not silent:
  nothing changes unless a caller names the field, and only JSON request
  bodies are affected. The name is not scoped to the request that uses it: it sits on
  the client's redaction, so it applies to every JSON request body that
  client records or compares, at any depth. A request body is written by the
  application, so the application knows which of its fields hold data; the
  query and headers carry credentials by convention, and response bodies are
  written by someone else, so neither is exempted.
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
- Keeping form fields too was rejected: OAuth sends the authorization `code`,
  a credential, as a form field, so keeping `code` for JSON tool arguments
  would store it from the same client's token exchange.

## Consequences

- A cassette recorded with a kept field holds that field's value; the
  consumer inspects it before sharing, as it does for unlisted fields.
- A cassette recorded with the opt-in and replayed by a client without it
  matches any value of the field: the client redacts both sides to
  `REDACTED`, so comparison silently weakens to what it was before and
  nothing refuses. `cassette.redact` with the default removes the stored
  value but does not restore exact comparison.
- A cassette recorded without the opt-in and replayed by a client with it
  refuses every request carrying the field, even an identical one: the file
  holds `REDACTED` and the incoming request keeps its value. `cassette.redact`
  cannot help, because the recorded value is gone; only re-recording works.
  A script built with `testing.exchange` behaves the same way, which is why
  `testing.exchange_under` exists.
- `redaction.body_for` keeps using the whole credential list, as for a
  response body; `redaction.request` and `cassette.redact` show what a
  recording stores.

## Evidence

- `test/http_gun_recording_test.gleam`
  (`keeping_request_body_fields_stores_and_compares_the_field_test`) records
  a JSON request with `code`, then replays it: an identical request is
  answered and a differing `code` is refused.
- `test/http_gun_secret_test.gleam`
  (`keeping_request_body_fields_keeps_json_fields_test`,
  `keeping_request_body_fields_never_keeps_form_fields_test`,
  `keeping_request_body_fields_redacts_credentials_nested_in_a_kept_value_test`,
  `keeping_request_body_fields_redacts_an_escaped_kept_name_test`,
  `keeping_request_body_fields_never_keeps_the_query_or_headers_test`,
  `a_script_under_a_keeping_redaction_expects_the_kept_field_test`).
- `test/http_gun_cassette_test.gleam`
  (`redact_with_kept_request_body_fields_test`): `cassette.redact` under the
  opt-in with `request_fields_only` keeps the JSON field, replaces the form
  field and leaves the answer as received; under the default it replaces the
  kept field.
- `examples/ordinary/src/usage_offline.gleam` (`kept_tool_arguments`).
