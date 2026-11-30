///|
/// Retry policy for `RetryTransport`.
///
/// Retrying is never implicit: nothing is retried until a `RetryTransport`
/// is built with `enabled: true`, so a plain client keeps the "one call, one
/// request" behaviour.
#derive(Eq, Debug)
pub(all) struct RetryPolicy {
  /// Whether to retry at all. `false` makes the transport a pass-through.
  enabled : Bool
  /// Total attempts per request, including the first one. Minimum 1.
  max_attempts : Int32
  /// Delay before the first retry, in milliseconds.
  initial_delay_ms : Int32
  /// Ceiling for the delay, in milliseconds.
  max_delay_ms : Int32
  /// Multiplier applied to the delay after each attempt.
  backoff_factor : Double
}

///|
/// Builds a retry policy. `enabled` defaults to `false`, so the caller has
/// to opt in to the retry behaviour.
pub fn RetryPolicy::new(
  enabled~ : Bool = false,
  max_attempts~ : Int32 = 3,
  initial_delay_ms~ : Int32 = 200,
  max_delay_ms~ : Int32 = 5000,
  backoff_factor~ : Double = 2.0,
) -> RetryPolicy {
  {
    enabled,
    max_attempts: clamp_attempts(max_attempts),
    initial_delay_ms: clamp_delay(initial_delay_ms),
    max_delay_ms: clamp_delay(max_delay_ms),
    backoff_factor: clamp_backoff(backoff_factor),
  }
}

///|
fn clamp_delay(ms : Int32) -> Int32 {
  if ms < 0 {
    0
  } else if ms > MAX_RETRY_DELAY_MS {
    MAX_RETRY_DELAY_MS
  } else {
    ms
  }
}

///|
/// Clamps the total attempt count to 1..=MAX_RETRY_ATTEMPTS, including when a
/// caller builds `RetryPolicy` directly instead of using `RetryPolicy::new`.
fn clamp_attempts(attempts : Int32) -> Int32 {
  if attempts < 1 {
    1
  } else if attempts > MAX_RETRY_ATTEMPTS {
    MAX_RETRY_ATTEMPTS
  } else {
    attempts
  }
}

///|
/// Keeps a directly built policy's multiplier finite and at least 1.
fn clamp_backoff(factor : Double) -> Double {
  if !factor.is_finite() || factor < 1.0 {
    1.0
  } else {
    factor
  }
}

///|
/// The delay to wait before attempt `attempt` (0-based) of the backoff
/// sequence, capped at `max_delay_ms`.
pub fn RetryPolicy::delay_ms(self : RetryPolicy, attempt : Int32) -> Int32 {
  let mut delay = clamp_delay(self.initial_delay_ms).to_double()
  let mut index = 0
  while index < attempt {
    delay = delay * clamp_backoff(self.backoff_factor)
    index = index + 1
  }
  let ceiling = if self.max_delay_ms > MAX_RETRY_DELAY_MS {
    MAX_RETRY_DELAY_MS.to_double()
  } else if self.max_delay_ms < 0 {
    0.0
  } else {
    self.max_delay_ms.to_double()
  }
  let capped = if delay > ceiling { ceiling } else { delay }
  if capped.is_finite() {
    capped.to_int()
  } else {
    MAX_RETRY_DELAY_MS
  }
}

///|
/// The largest number of attempts a policy may request. A caller that builds
/// `RetryPolicy` directly with `max_attempts = Int32::MAX_VALUE` would
/// otherwise tie up the client in a near-infinite retry loop.
pub const MAX_RETRY_ATTEMPTS : Int32 = 10

///|
/// The largest backoff delay a policy may request, in milliseconds (60 s).
pub const MAX_RETRY_DELAY_MS : Int32 = 60000

///|
/// A transport that re-sends requests the server answered with 429 or 5xx.
///
/// It waits between attempts only on the caller's behalf: the library never
/// sleeps, because blocking inside a transport is exactly the implicit
/// behaviour the retry policy is meant to avoid. Instead each retry is
/// announced as `on_retry(attempt, delay_ms, error)` and the delay is
/// stamped on the request as `x-chroma-retry-delay-ms`, the same contract
/// `TimeoutTransport` uses for deadlines. A transport that cannot wait and
/// has no hook still sees the retried requests; it just sends them back to
/// back.
///
/// Each attempt's header is a snapshot: the loop stamps a copy of the request
/// rather than the caller's own, so the delay a transport reads is the wait
/// before *its* attempt (100, 200, 400 ...) and not the value a later retry
/// wrote back over it.
pub(all) struct RetryTransport[T] {
  inner : T
  policy : RetryPolicy
  on_retry : ((Int32, Int32, ChromaError) -> Unit)?
  /// Whether to retry non-idempotent writes (`add`). Off by default: a server
  /// that committed an `add` but answered 5xx would see the same ids again on
  /// retry and answer duplicate-id 400, hiding any partial-write progress.
  retry_non_idempotent : Bool
}

///|
/// The header carrying the delay a real transport should wait before
/// re-sending.
pub const RETRY_DELAY_HEADER : String = "x-chroma-retry-delay-ms"

///|
/// Wraps `inner` with `policy`.
pub fn[T] RetryTransport::new(
  inner : T,
  policy~ : RetryPolicy = RetryPolicy::new(),
) -> RetryTransport[T] {
  { inner, policy, on_retry: None, retry_non_idempotent: false, }
}

///|
/// Returns a copy that reports every retry before it is attempted.
///
/// The callback is where a real transport blocks, logs or reports metrics;
/// a browser build could sleep with `setTimeout` there.
pub fn[T] RetryTransport::on_retry(
  self : RetryTransport[T],
  handler : (Int32, Int32, ChromaError) -> Unit,
) -> RetryTransport[T] {
  { ..self, on_retry: Some(handler), }
}

///|
/// Returns a copy that also retries non-idempotent writes such as `add`.
///
/// This is an explicit opt-in because a retry of `add` can collide with ids
/// the first attempt already committed. The caller is responsible for using
/// `upsert` to replay any tail recorded by `on_chunk`.
pub fn[T] RetryTransport::with_non_idempotent_retry(
  self : RetryTransport[T],
) -> RetryTransport[T] {
  { ..self, retry_non_idempotent: true, }
}

///|
/// Returns a copy with a different policy.
pub fn[T] RetryTransport::with_policy(
  self : RetryTransport[T],
  policy : RetryPolicy,
) -> RetryTransport[T] {
  { ..self, policy, }
}

///|
/// Sends the request, retrying while the server reports a transient
/// failure and attempts remain.
pub impl[T : Transport] Transport for RetryTransport[T] with fn send(
  self,
  request,
) {
  if !self.policy.enabled || !may_retry(request, self.retry_non_idempotent) {
    return self.inner.send(request)
  }
  // A caller can construct `RetryPolicy` directly (`pub(all)` fields) and
  // bypass the constructor's clamps. Enforce the same bounds here: a zero or
  // negative count still makes one request, and a huge one cannot turn into
  // an unbounded request stream.
  let max_attempts = clamp_attempts(self.policy.max_attempts)
  let mut attempt = 0
  let mut last : Response? = None
  // The request that goes out next: the caller's, then one copy with the
  // next attempt's delay stamped on it. `Request` is a struct whose `headers`
  // field is shared by reference (a `Map` is), so writing the header on
  // `request` would edit the caller's object *and* leave the value that was
  // already handed to a transport reading as the delay of the last retry —
  // every attempt then waited the ceiling instead of the backoff sequence.
  // Stamping a copy keeps each request's header a snapshot of its own wait.
  let mut next = request
  while attempt < max_attempts {
    let response = self.inner.send(next)
    // `last` keeps the final response so the loop can report it on the
    // last attempt without duplicating the error-building code.
    last = Some(response)
    if !is_transient(response) {
      return response
    }
    attempt = attempt + 1
    if attempt >= max_attempts {
      break
    }
    let delay = self.policy.delay_ms(attempt - 1)
    match self.on_retry {
      Some(handler) =>
        handler(attempt, delay, api_error(response.status, response.body))
      None => ()
    }
    // Recomputed per attempt rather than accumulated, so a transport always
    // sees the delay of the retry it is about to make — on its own copy, so
    // the delay of an earlier attempt cannot be overwritten under it.
    let headers = next.headers.copy()
    headers[RETRY_DELAY_HEADER] = delay.to_string()
    next = { ..next, headers, }
  }
  match last {
    Some(response) => raise api_error(response.status, response.body)
    // `clamp_attempts` guarantees at least one iteration.
    None => abort("retry loop never ran")
  }
}

///|
/// Whether a request may be re-sent at all.
///
/// Replaying `POST /add` collides with ids the first attempt may have stored,
/// and `POST /delete` may remove a second page, so neither is retried by
/// default. `POST /collections` and `/databases` create resources and would
/// report a misleading 409 on replay. The read-only POSTs (`/get`, `/query`)
/// and the idempotent writes (`/upsert`, `/update`) are safe. `GET` and `PUT`
/// are always safe; `DELETE` and `PATCH` are not.
pub fn may_retry(request : Request, retry_non_idempotent : Bool) -> Bool {
  if retry_non_idempotent {
    return true
  }
  match request.verb {
    Get | Put => true
    Delete | Patch => false
    Post => {
      let path = request_path(request.url)
      path.has_suffix("/upsert") ||
      path.has_suffix("/update") ||
      path.has_suffix("/get") ||
      path.has_suffix("/query")
    }
  }
}

///|
/// The path portion of an absolute URL, without query or fragment.
fn request_path(url : String) -> String {
  let no_fragment = match url.split_once("#") {
    Some((head, _)) => head.to_owned()
    None => url
  }
  let no_query = match no_fragment.split_once("?") {
    Some((head, _)) => head.to_owned()
    None => no_fragment
  }
  match no_query.split_once("://") {
    Some((_, rest)) =>
      match rest.split_once("/") {
        Some((_, path)) => path.to_owned()
        None => ""
      }
    None => no_query
  }
}

///|
/// Whether a response is worth re-sending.
///
/// The rule lives in `is_retryable_status`, the same one `ChromaError`'s
/// `is_retryable` uses: a caller that inspects the error and the transport
/// that produced it must not disagree about what "worth retrying" means.
fn is_transient(response : Response) -> Bool {
  is_retryable_status(response.status)
}

///|
/// Errors raised by `ChromaClient::send` keep their original shape, so the
/// retry loop only has to decide on HTTP statuses. A failure to send at all
/// is not retried: under a transport that raises instead of returning a
/// status there is no way to tell a dropped connection from a bad URL.
pub fn[T] RetryTransport::policy(self : RetryTransport[T]) -> RetryPolicy {
  self.policy
}

///|
pub extend RetryPolicy with Eq::{not_equal, equal}

///|
pub extend RetryPolicy with @debug.Debug::{to_repr}

///|
pub extend RetryTransport with Transport::{send}
