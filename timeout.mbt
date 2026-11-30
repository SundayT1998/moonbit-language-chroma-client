///|
/// Wraps a transport so that every request carries a deadline.
///
/// The library never performs I/O itself, so it cannot enforce a timeout on
/// its own: cancelling a socket read is a property of the HTTP stack, not of
/// the request. This wrapper makes the promise explicit instead. It stamps
/// `x-chroma-timeout-ms` on each request and hands it to the inner transport,
/// so a real transport can honour the value; a transport that ignores the
/// header still works, it just loses the guarantee. The bundled async
/// transport does honour it (see `AsyncHttpTransport`).
///
/// ```text
/// let client = ChromaClient::new(TimeoutTransport::new(http_stack, 5000))
/// ```
pub(all) struct TimeoutTransport[T] {
  inner : T
  timeout_ms : Int32
}

///|
/// Wraps `inner`, limiting each request to `timeout_ms` milliseconds.
///
/// A non-positive value means "no deadline", in which case only the header
/// stamping is skipped and requests pass through untouched.
pub fn[T] TimeoutTransport::new(
  inner : T,
  timeout_ms : Int32,
) -> TimeoutTransport[T] {
  { inner, timeout_ms, }
}

///|
/// Builds a timeout transport from a client's own configuration, so
/// `Config::timeout_ms` gets a consumer.
pub fn[T] TimeoutTransport::from_config(
  inner : T,
  config : Config,
) -> TimeoutTransport[T] {
  { inner, timeout_ms: config.timeout_ms, }
}

///|
/// The header a transport reads to learn its deadline.
pub const TIMEOUT_HEADER : String = "x-chroma-timeout-ms"

///|
pub impl[T : Transport] Transport for TimeoutTransport[T] with fn send(
  self,
  request,
) {
  if self.timeout_ms <= 0 {
    return self.inner.send(request)
  }
  let headers = request.headers.copy()
  headers[TIMEOUT_HEADER] = self.timeout_ms.to_string()
  self.inner.send({ ..request, headers, })
}

///|
pub extend TimeoutTransport with Transport::{send}

///|
/// The deadline a request asks for, if it carries one.
///
/// Both the header and an explicit value are read by `AsyncTransport`, so the
/// parsing lives here next to the header's definition rather than in every
/// transport. A malformed value is treated as "no deadline": the header is an
/// internal contract, and a garbage one means the wrapper was misused rather
/// than that the caller wants a zero deadline. Unlike retry backoff, a
/// deadline has no upper bound: `MAX_RETRY_DELAY_MS` is a backoff ceiling,
/// not a limit on how long a request may run.
pub fn request_timeout_ms(request : Request) -> Int32? {
  match internal_header(request.headers, TIMEOUT_HEADER) {
    Some(value) => parse_timeout_ms(value)
    None => None
  }
}

///|
/// Reads an internal header regardless of casing.
///
/// HTTP headers are case-insensitive and `Request` is public: a caller that
/// spells `X-Chroma-Timeout-Ms` canonically was neither honoured nor stripped,
/// so its request ran without a deadline and leaked the instruction to the
/// server. The client's own headers are lowercase; this helper covers the
/// hand-built ones too.
fn internal_header(headers : Map[String, String], name : String) -> String? {
  for entry in headers {
    let (key, value) = entry
    if key.to_lower() == name {
      return Some(value)
    }
  }
  None
}

///|
/// Reads a positive request deadline in milliseconds.
///
/// The 60 s ceiling on `parse_delay_ms` belongs to retry *backoff*, not to a
/// request deadline: a caller configuring a two-minute timeout must get a
/// two-minute timeout, not a request that silently never times out. Only a
/// non-positive or unparsable value is treated as "no deadline".
fn parse_timeout_ms(value : String) -> Int32? {
  let ms = @string.parse_int(value) catch { _ => return None }
  if ms > 0 {
    Some(ms)
  } else {
    None
  }
}

///|
/// The wait a `RetryTransport` asks for before a re-send, if any. Same rules
/// as `request_timeout_ms` for malformed values, but capped at the backoff
/// ceiling.
pub fn request_retry_delay_ms(request : Request) -> Int32? {
  match internal_header(request.headers, RETRY_DELAY_HEADER) {
    Some(value) => parse_delay_ms(value)
    None => None
  }
}

///|
/// Reads a non-negative millisecond count; `None` when the value is not one.
fn parse_delay_ms(value : String) -> Int32? {
  let ms = @string.parse_int(value) catch { _ => return None }
  // A hostile or corrupt internal header must not ask for a 24-day wait;
  // the same 60 s ceiling RetryPolicy uses applies here.
  if ms > 0 && ms <= MAX_RETRY_DELAY_MS {
    Some(ms)
  } else {
    None
  }
}

///|
/// Strips the two client-internal headers from a request.
///
/// They are addressed to the transport, not to Chroma, and a server is free to
/// reject an unknown header (some proxies answer 400). Every real transport
/// sends the stripped copy.
pub fn without_internal_headers(request : Request) -> Request {
  let headers = request.headers.copy()
  let keys : Array[String] = []
  for entry in headers {
    let (key, _) = entry
    let lower = key.to_lower()
    if lower == TIMEOUT_HEADER || lower == RETRY_DELAY_HEADER {
      keys.push(key)
    }
  }
  for key in keys {
    ignore(headers.remove(key))
  }
  { ..request, headers, }
}
