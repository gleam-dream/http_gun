<a id="adr-0031"></a>

# 0031: A passed deadline is not a timeout

Date: 2026-12-31
Status: Accepted

## Decision

- A request ended by the view's timeout, or by the default one, fails with
  `RequestTimeout`. A request ended by an absolute deadline, set with
  `http_gun.with_deadline`, fails with `DeadlineExceeded`.
- When both end a request at the same instant, the reason is
  `DeadlineExceeded`.
- `error.is_retryable` never advises another attempt after `DeadlineExceeded`.
- Both reasons keep the kind `TimedOut` and the lifecycle outcome
  `DeadlineExpired`.

This supersedes the failure reason that ADR 0021 gives to a request timeout.

## Rationale and alternatives

- A timeout is measured from each call, so another call has the whole time
  again. A deadline is one instant shared by all calls: after it, every
  attempt through the view is refused before it is sent. One reason named
  both, and `is_retryable` advised a retry that could not succeed. Libraries
  above HTTP Gun could not correct the advice, because the failure did not say
  which bound had ended the request.
- Keeping one reason and asking the caller to compare its deadline with the
  clock was rejected. A library that receives a view cannot read the deadline
  the application set on it.
- A new `Kind` was rejected. Callers use `TimedOut` to report that time ran
  out, which is true of both, and `is_retryable` is the function that answers
  whether to try again.
- Keeping `DeadlineExceeded` for the timeout and adding a new name for a
  passed deadline was rejected. The existing name would then describe the
  setting it does not belong to.

## Consequences

- Code that matches `DeadlineExceeded` to recognise a timeout must match
  `RequestTimeout`. The compiler does not name these places, because matches
  on `Reason` have a `_` arm.
- A stored failure or cassette that an earlier version wrote as
  `deadline_exceeded` reads back as `DeadlineExceeded`, whichever bound had
  ended the request. It is not retried.

## Evidence

- `test/http_gun_options_test.gleam` sets both bounds on one view and checks
  the reason and the retry advice for each.
- `test/http_gun_caller_deadline_test.gleam` checks both reasons when the
  pool or the body owner is alive but does not answer.
- `test/http_gun_error_test.gleam` checks the retry advice for every reason.
