///|
/// The asynchronous counterpart of `RetryTransport`.
///
/// `AsyncHttpTransport` implements `AsyncTransport`, and every `*_async`
/// client method requires that trait; wrapping it in the synchronous
/// `RetryTransport` therefore produces a client that cannot call any async
/// method. This wrapper fills that gap: it re-sends transient (429 / 5xx)
/// responses under the same `RetryPolicy`, stamps `x-chroma-retry-delay-ms`
/// on each retried request, and reports each attempt through `on_retry`.
///
/// Like the synchronous half, it never sleeps itself. A real async transport
/// (the bundled `AsyncHttpTransport`) reads the delay header and waits; a
/// scripted double that ignores the header simply re-sends back to back.
pub(all) struct AsyncRetryTransport[T] {
  inner : T
  policy : RetryPolicy
  on_retry : ((Int32, Int32, ChromaError) -> Unit)?
  retry_non_idempotent : Bool
}

///|
/// Wraps `inner` with `policy`. Retries are opt-in, as with `RetryTransport`.
pub fn[T] AsyncRetryTransport::new(
  inner : T,
  policy~ : RetryPolicy = RetryPolicy::new(),
) -> AsyncRetryTransport[T] {
  { inner, policy, on_retry: None, retry_non_idempotent: false, }
}

///|
/// Returns a copy that reports every retry before it is attempted.
pub fn[T] AsyncRetryTransport::on_retry(
  self : AsyncRetryTransport[T],
  handler : (Int32, Int32, ChromaError) -> Unit,
) -> AsyncRetryTransport[T] {
  { ..self, on_retry: Some(handler), }
}

///|
/// Returns a copy that also retries non-idempotent writes such as `add`.
pub fn[T] AsyncRetryTransport::with_non_idempotent_retry(
  self : AsyncRetryTransport[T],
) -> AsyncRetryTransport[T] {
  { ..self, retry_non_idempotent: true, }
}

///|
/// Returns a copy with a different policy.
pub fn[T] AsyncRetryTransport::with_policy(
  self : AsyncRetryTransport[T],
  policy : RetryPolicy,
) -> AsyncRetryTransport[T] {
  { ..self, policy, }
}

///|
/// Returns the policy this transport uses.
pub fn[T] AsyncRetryTransport::policy(
  self : AsyncRetryTransport[T],
) -> RetryPolicy {
  self.policy
}

///|
pub impl[T : AsyncTransport] AsyncTransport for AsyncRetryTransport[T] with fn send_async(
  self,
  request,
) {
  if !self.policy.enabled || !may_retry(request, self.retry_non_idempotent) {
    return self.inner.send_async(request)
  }
  // `RetryPolicy` has public fields, so enforce the ceiling at the use site
  // even when a caller bypassed `RetryPolicy::new`.
  let max_attempts = if self.policy.max_attempts > MAX_RETRY_ATTEMPTS {
    MAX_RETRY_ATTEMPTS
  } else {
    self.policy.max_attempts
  }
  let mut attempt = 0
  let mut next = request
  while attempt < max_attempts {
    let response = self.inner.send_async(next)
    if !is_transient(response) {
      return response
    }
    attempt = attempt + 1
    if attempt >= max_attempts {
      raise api_error(response.status, response.body)
    }
    let delay = self.policy.delay_ms(attempt - 1)
    match self.on_retry {
      Some(handler) =>
        handler(attempt, delay, api_error(response.status, response.body))
      None => ()
    }
    let headers = next.headers.copy()
    headers[RETRY_DELAY_HEADER] = delay.to_string()
    next = { ..next, headers, }
  }
  abort("retry loop never ran")
}

///|
pub extend AsyncRetryTransport with AsyncTransport::{send_async}
