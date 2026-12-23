//// Cancels in-flight requests from another part of the program.
////
//// `with_token` runs a callback with a `Token`; attach it to a client view
//// with `http_gun.with_cancellation`, which replaces existing tokens, or
//// `http_gun.with_additional_cancellation`, which preserves them.
//// `cancel` stops every request made
//// through such a view that has not finished, before its headers or while
//// its body is read, and the token stays cancelled. Returning from the
//// callback, an exception and the creator's exit also cancel.
////
//// ```gleam
//// use token <- cancellation.with_token
//// let client = client |> http_gun.with_cancellation(token)
//// spawn_watchdog(fn() { cancellation.cancel(token) })
//// http_gun.send(client, req)
//// ```
////
//// Cancellation is local: it says nothing about whether the server processed
//// the request, and the failure's evidence says whether it may have been
//// sent.

import gleam/erlang/process
import http_gun/internal/bridge

/// A cancellation capability. Copies share one state.
pub opaque type Token {
  // This process lives until the token is cancelled or its creator exits.
  Token(pid: process.Pid)
}

/// Run `run` with a new token, and cancel the token when `run` returns or
/// raises.
pub fn with_token(run: fn(Token) -> value) -> value {
  let token = new()
  bridge.scoped(fn() { run(token) }, fn() { cancel(token) })
}

/// Cancel this token. Repeated cancellation is harmless and returns at once;
/// attached requests release their resources asynchronously. A request started
/// afterwards through a view with this token fails with `Cancelled` and `NotSent`.
pub fn cancel(token: Token) -> Nil {
  // Asynchronous, yet `is_cancelled` called next from this process sees it:
  // signals between two processes are ordered.
  process.kill(token.pid)
}

/// Whether the token has been cancelled.
pub fn is_cancelled(token: Token) -> Bool {
  !process.is_alive(token.pid)
}

@internal
pub fn monitor(token: Token) -> process.Monitor {
  process.monitor(token.pid)
}

fn new() -> Token {
  let owner = process.self()
  Token(
    process.spawn_unlinked(fn() {
      let monitor = process.monitor(owner)
      let _ =
        process.new_selector()
        |> process.select_specific_monitor(monitor, fn(_) { Nil })
        |> process.selector_receive_forever
      Nil
    }),
  )
}
