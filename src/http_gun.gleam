//// Starts HTTP clients on Gun and sends requests through them.
////
//// ```gleam
//// import gleam/http/request
//// import http_gun
//// import http_gun/config
////
//// pub fn main() {
////   let assert Ok(client) = http_gun.start(config.default())
////   let assert Ok(req) = request.to("https://example.com/data")
////   let result = http_gun.send(client, request.set_body(req, <<>>))
////   http_gun.stop(client)
////   result
//// }
//// ```
////
//// There is one function per operation: `send` collects a response into
//// `Buffered`, `open` and `with_response` stream an owned `body.Body`, and
//// `batch` runs many requests with bounded concurrency. Non-2xx statuses are
//// response data. The client performs no retries, redirects or
//// decompression.
////
//// ## Client views
////
//// Per-call settings live on the client handle. Each `with_*` view returns a
//// new handle over the same pool, and every operation honours it:
////
//// ```gleam
//// let stream =
////   client
////   |> http_gun.with_timeout(duration.hours(1))   // a long-lived SSE stream
////   |> http_gun.with_correlation(order)
//// ```
////
//// Every request has a deadline: 30 seconds from the call, or what
//// `with_timeout` and `with_deadline` set. The calling process enforces it:
//// it stops waiting shortly after the deadline even when the client cannot
//// answer, and drops any later answer. The connect, pool and idle timeouts
//// still apply within it.
////
//// An application can pass a view to a library and keep the bounds it set.
//// `with_deadline`, `with_cancellation`, `with_body_limit` and
//// `with_destination` only add: the earliest deadline ends a request, any
//// token cancels it, the smallest body limit applies and every destination
//// policy must admit it. `with_timeout`, `with_idle_timeout` and
//// `with_correlation` set one value, and the latest call wins.
////
//// `with_destination` can only narrow the destinations the client admits.
//// A client that serves several tenants admits the union of their
//// destinations, which any call holding the handle without a view reaches;
//// `config.require_view_destination` makes such a call fail closed with
//// `ViewDestinationRequired`. Only a view policy that narrows the client's
//// destinations satisfies it; a policy that only tightens the plaintext rule
//// does not, so a library tightening the scheme keeps the requirement.
////
//// A library that receives a view reads the caller's correlation with
//// `correlation(client)` and copies it into its own events, so one
//// `with_correlation` by the caller tags both packages' events.
////
//// ## Lifecycle
////
//// `start` links a client to the caller. Under a supervisor, use
//// `supervised(config, name)`; `named(name)` returns a handle that keeps
//// working across restarts. During a restart, calls fail with `ClientClosed`
//// and `NotSent`. `stop` refuses new work, lets open responses finish within
//// the shutdown timeout, then cancels them.
////
//// `http_gun/testing` and `http_gun/cassette` start offline and recording
//// clients of the same `Client` type.

import gleam/erlang/process
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import gleam/time/duration.{type Duration}
import http_gun/body
import http_gun/cancellation
import http_gun/config
import http_gun/deadline
import http_gun/destination
import http_gun/error
import http_gun/internal/batch
import http_gun/internal/bridge
import http_gun/internal/owner
import http_gun/internal/pool
import http_gun/internal/settings
import http_gun/redaction
import sinal/correlation.{type Correlation}

/// A shared client handle: the pool it sends through and the view settings
/// of this handle. Copy it freely.
pub type Client =
  pool.Client

/// The messages a supervised client's process receives; name it with
/// `process.new_name` for `supervised` and `named`.
pub type Message =
  pool.Message

pub type Failure =
  error.Failure

/// A collected response. Read fields by label; it may gain fields.
pub type Buffered {
  Buffered(
    response: Response(BitArray),
    trailers: List(#(String, String)),
    protocol: config.Negotiated,
  )
}

/// Current pool counters. Read fields by label; it may gain fields.
pub type Stats {
  Stats(connections: Int, open_bodies: Int, queued_requests: Int)
}

/// Why a client did not start.
pub type StartError {
  InvalidConfig(config.ConfigError)
  /// The scripted exchange at this position has a status outside 200..599 or
  /// a body that is not whole bytes.
  InvalidScript(position: Int)
  /// The script exceeds its 16 MiB budget.
  ScriptTooLarge(limit: Int, observed: Int)
  /// The Gun application or the client process failed to start.
  StartFailed
}

pub fn describe_start_error(problem: StartError) -> String {
  case problem {
    InvalidConfig(config_error) ->
      "invalid configuration: " <> config.describe_error(config_error)
    InvalidScript(position) ->
      "invalid scripted exchange at position " <> int.to_string(position)
    ScriptTooLarge(limit, observed) ->
      "script of "
      <> int.to_string(observed)
      <> " bytes exceeds its limit of "
      <> int.to_string(limit)
    StartFailed -> "the client process failed to start"
  }
}

/// Validate the configuration, then start a client with its own connection
/// pool, linked to the caller.
pub fn start(settings: config.Config) -> Result(Client, StartError) {
  use settings <- result.try(
    config.validate(settings) |> result.map_error(InvalidConfig),
  )
  pool.start(settings, pool.Live)
  |> result.map(fn(started) { started.data })
  |> result.replace_error(StartFailed)
}

/// A child specification for a supervisor. The client registers under
/// `name`, so `named(name)` reaches it across restarts. An invalid
/// configuration fails the child's start.
///
/// ```gleam
/// let name = process.new_name("http_client")
/// let assert Ok(_) =
///   static_supervisor.new(static_supervisor.OneForOne)
///   |> static_supervisor.add(http_gun.supervised(config.default(), name))
///   |> static_supervisor.start
/// let client = http_gun.named(name)
/// ```
pub fn supervised(
  settings: config.Config,
  name: process.Name(Message),
) -> supervision.ChildSpecification(Client) {
  supervision.worker(fn() {
    case config.validate(settings) {
      Error(problem) -> Error(actor.InitFailed(config.describe_error(problem)))
      Ok(settings) -> pool.start_named(settings, name)
    }
  })
}

/// The handle of the client registered under `name` by `supervised`. Pure:
/// it does not check that the client is running.
pub fn named(name: process.Name(Message)) -> Client {
  pool.named(name)
}

/// Refuse new requests, fail queued ones with `ClientClosed` and `NotSent`,
/// let active HTTP exchanges finish within the shutdown timeout, then cancel
/// them and close every connection. Stopping ends access to retained response
/// bodies, including unread bytes after HTTP EOF. Callers needing old application
/// results must await and consume them before stopping the client.
///
/// Returns when the client has stopped; stopping a stopped client returns at
/// once. Meant for clients from `start`: a supervisor restarts a supervised
/// client that stops.
pub fn stop(client: Client) -> Nil {
  pool.stop(client)
}

/// Send a request and collect its response, up to the view's body limit
/// (`with_body_limit`) or, without one, 8 MiB. An oversized body fails with
/// `LimitExceeded(ResponseBodyBytes, ..)`. Every failure after the head
/// arrived keeps the status (`error.status`) and the headers after the
/// client's redaction (`error.headers`). The body is closed on every path.
pub fn send(
  client: Client,
  req: Request(BitArray),
) -> Result(Buffered, Failure) {
  collect(client, req, fn(_) { Ok(Nil) })
}

fn collect(
  client: Client,
  req: Request(BitArray),
  charge: fn(Int) -> Result(Nil, Failure),
) -> Result(Buffered, Failure) {
  use pool.Opened(response, limit, redact) <- result.try(pool.open(client, req))
  bridge.scoped(
    fn() {
      use #(bytes, trailers) <- result.try(
        owner.collect(response.body, limit, charge)
        |> result.map_error(fn(failure) {
          // The head had arrived: keep the headers a caller decides on.
          case error.status(failure) {
            Some(_) ->
              error.with_headers(
                failure,
                redaction.headers(redact, response.headers),
              )
            None -> failure
          }
        }),
      )
      Ok(Buffered(
        response.set_body(response, bytes),
        trailers,
        body.protocol(response.body),
      ))
    },
    fn() { owner.close(response.body) },
  )
}

/// Open a response whose body the calling process reads. Close the body when
/// done, even after reading it to the end; prefer `with_response` when the
/// response fits inside one callback.
pub fn open(
  client: Client,
  req: Request(BitArray),
) -> Result(Response(body.Body), Failure) {
  pool.open(client, req) |> result.map(fn(opened) { opened.response })
}

/// Open a response, run `run` with it and close the body when `run` returns
/// or raises. `on_failure` maps an opening failure into the callback's error
/// type:
///
/// ```gleam
/// use response <- http_gun.with_response(client, req, AppHttpError)
/// read_events(response.body)
/// ```
pub fn with_response(
  client: Client,
  req: Request(BitArray),
  on_failure: fn(Failure) -> e,
  run: fn(Response(body.Body)) -> Result(a, e),
) -> Result(a, e) {
  case open(client, req) {
    Error(failure) -> Error(on_failure(failure))
    Ok(response) ->
      bridge.scoped(fn() { run(response) }, fn() { body.close(response.body) })
  }
}

/// Run at most `concurrency` requests at once, 1 to 1,024, over at most
/// 10,000 requests. Results keep input order, and a failure occupies only its
/// own position. Bodies retained across results are bounded by
/// `config.with_max_batch_bytes`: once reached, the response being collected
/// fails and requests not yet sent fail with `LimitExceeded(BatchBytes, ..)`
/// and `NotSent`. The batch reads that limit from the client first; when the
/// client does not answer by the view's deadline, no request runs and every
/// position fails with `NotSent` and `RequestTimeout` or `DeadlineExceeded`.
pub fn batch(
  client: Client,
  requests: List(Request(BitArray)),
  concurrency: Int,
) -> Result(List(Result(Buffered, Failure)), Failure) {
  // Without the limit no request runs: each position carries the failure
  // that withheld it, `ClientClosed` from a stopped client or
  // `RequestTimeout` or `DeadlineExceeded` from one that did not answer in
  // time.
  let limit =
    pool.settings(client)
    |> result.map(fn(current) { current.limits.batch_bytes })
  let counter = bridge.counter_new()
  batch.run(requests, concurrency, fn(req) {
    use limit <- result.try(limit)
    case bridge.counter_add(counter, 0) {
      total if total > limit ->
        Error(error.new(
          error.LimitExceeded(error.BatchBytes, limit, total),
          error.NotSent,
        ))
      _ ->
        collect(client, req, fn(bytes) {
          case bridge.counter_add(counter, bytes) {
            total if total > limit ->
              Error(error.new(
                error.LimitExceeded(error.BatchBytes, limit, total),
                error.MaybeSent,
              ))
            _ -> Ok(Nil)
          }
        })
    }
  })
}

/// Read the pool's counters. Holds no request history or credentials.
pub fn stats(client: Client) -> Result(Stats, Failure) {
  pool.stats(client)
  |> result.map(fn(counts) { Stats(counts.0, counts.1, counts.2) })
}

/// Bound each request made through this view from the call to its last
/// byte, replacing the default of 30 seconds, shorter or longer. A long-lived
/// stream chooses a long timeout and opens a new request when it ends; no
/// request waits without a bound. Zero or a negative timeout fails the call
/// at once with `NotSent`. The connect, pool and idle timeouts still apply. A
/// request it ends fails with `RequestTimeout`, which `error.is_retryable` may
/// call worth another attempt. When a deadline of the view is as early or
/// earlier, the reason is `DeadlineExceeded` instead.
pub fn with_timeout(client: Client, timeout: Duration) -> Client {
  use view <- change_view(client)
  pool.View(..view, timeout: Some(settings.milliseconds(timeout)))
}

/// End every request made through this view by an absolute deadline shared
/// across calls, instead of the default 30 seconds. Of several deadlines on
/// one view the earliest applies, so a library that adds its own never extends
/// the application's. Combined with `with_timeout`, the earlier of the two
/// ends the request. A request the deadline ends fails with
/// `DeadlineExceeded`, which is never retryable.
pub fn with_deadline(client: Client, deadline: deadline.Deadline) -> Client {
  use view <- change_view(client)
  let until = bridge.now() + settings.milliseconds(deadline.remaining(deadline))
  pool.View(..view, deadline: Some(smallest(view.deadline, until)))
}

/// Replace the client's idle timeout for this view: the longest gap without
/// bytes while the response's owner waits for its head or reads its body.
/// Use it for a model that thinks before its first token, or a stream with
/// sparse keepalives.
pub fn with_idle_timeout(client: Client, timeout: config.Timeout) -> Client {
  use view <- change_view(client)
  pool.View(..view, idle: Some(config.bound(timeout)))
}

/// Cancel unfinished requests made through this view when `token` is
/// cancelled. The view keeps the tokens it already has and any of them ends a
/// request, so a library that adds its own never detaches the application's.
/// Adding a token twice has no further effect. Other views and tokens remain
/// unchanged. Cancellation never enters cassette matching.
pub fn with_cancellation(client: Client, token: cancellation.Token) -> Client {
  use view <- change_view(client)
  case list.contains(view.tokens, token) {
    True -> view
    False -> pool.View(..view, tokens: [token, ..view.tokens])
  }
}

/// Accept at most `bytes` of each response body through this view, however
/// the body is read: `send`, `batch`, `open` and `with_response`. A larger
/// body is closed and fails with `LimitExceeded(ResponseBodyBytes, ..)` and
/// the response status. A streaming reader first receives the chunks that
/// fit.
///
/// Of several limits on one view the smallest applies, so a library that
/// adds its own limit never lifts the application's. Without a limit, `send`
/// and `batch` accept 8 MiB and a streamed body has no size limit; a limit
/// takes the place of those 8 MiB, larger or smaller.
/// Set a limit on the view that needs it, not on a client that also carries
/// long streams:
///
/// ```gleam
/// let files = client |> http_gun.with_body_limit(1_048_576)
/// ```
///
/// Zero accepts only an empty body. A negative limit fails each request with
/// `InvalidRequest(InvalidBodyLimit)` before it is sent.
pub fn with_body_limit(client: Client, bytes: Int) -> Client {
  use view <- change_view(client)
  pool.View(..view, body_limit: Some(smallest(view.body_limit, bytes)))
}

/// Narrow the destinations of this view: a request must satisfy the client's
/// policy and every policy added this way, including the addresses of a
/// pooled connection it would reuse. A view can never widen what the client
/// admits; host name resolution stays the client's.
///
/// A client configured with `config.require_view_destination` refuses
/// requests through a view unless one of its policies chooses a destination:
/// it sets `destination.only_hosts`, or it refuses an address class the
/// client admits. A policy that admits everything the client admits and only
/// tightens `destination.with_plaintext` chooses none, so a library that
/// tightens the scheme on a caller's view never lifts the application's
/// requirement:
///
/// ```gleam
/// // A library: tightens the scheme, chooses no destination.
/// let scheme =
///   destination.default()
///   |> destination.allow_loopback
///   |> destination.allow_private
///   |> destination.with_plaintext(destination.PlaintextToLoopbackOnly)
/// client |> http_gun.with_destination(scheme)
/// ```
pub fn with_destination(client: Client, policy: destination.Policy) -> Client {
  use view <- change_view(client)
  pool.View(..view, policies: list.append(view.policies, [policy]))
}

/// Tag the lifecycle events of requests made through this view with the
/// caller's correlation, under the `correlation` metadata key, so they join
/// the events of other packages working on the same unit. Every request
/// still gets its own `request_id`. A later call replaces the correlation.
pub fn with_correlation(client: Client, correlation: Correlation) -> Client {
  use view <- change_view(client)
  pool.View(..view, correlation: Some(correlation))
}

/// The correlation this view tags its events with, set by
/// `with_correlation`, or `None`. A library that receives a caller's view
/// reads the caller's correlation here and copies it into its own
/// telemetry, instead of asking the caller to pass it twice:
///
/// ```gleam
/// let correlation = http_gun.correlation(client)
/// ```
pub fn correlation(client: Client) -> Option(Correlation) {
  pool.view(client).correlation
}

fn change_view(client: Client, change: fn(pool.View) -> pool.View) -> Client {
  pool.with_view(client, change(pool.view(client)))
}

fn smallest(current: Option(Int), added: Int) -> Int {
  case current {
    Some(current) -> int.min(current, added)
    None -> added
  }
}
