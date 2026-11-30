///|
/// Errors surfaced by the client.
pub(all) suberror ChromaError {
  /// The request could not be produced or sent (bad URL, transport failure).
  Transport(String)
  /// The server answered with a non-2xx status and a non-JSON body, or one
  /// that does not follow Chroma's error envelope.
  ///
  /// Prefer `Api` when the body is JSON: it carries the same information in
  /// parsed form. This variant stays for responses the client cannot parse.
  Status(Int32, String)
  /// The server answered with a non-2xx status and a documented error body.
  Api(ApiError)
  /// The response body was not the JSON shape this client expects.
  Decode(String)
  /// The arguments would be rejected by Chroma; nothing was sent.
  InvalidArgument(String)
  /// A chunked write stopped partway: `sent` records were accepted and the
  /// rest of the batch was not sent. Wraps the error that stopped it.
  PartialFailure(PartialFailure)
}

///|
/// A non-2xx response, split into the fields Chroma documents.
///
/// Callers get the message without writing a parser or a regular expression:
/// `error` is the short machine-readable label, `message` the human sentence,
/// and `details` whatever extra structure the server attached.
#derive(Eq, Debug)
pub(all) struct ApiError {
  /// HTTP status code.
  status : Int32
  /// The `error` field, e.g. `"NotFound"` or `"InternalError"`. Empty when
  /// the server omitted it.
  error_code : String
  /// The `message` field, falling back to `error` when the server sent only
  /// a label.
  message : String
  /// The unparsed body, kept so a caller can still see exactly what arrived.
  body : String
  /// Extra `details` attached to the error body.
  details : Json
}

///|
/// Decodes a non-2xx body into an `ApiError`.
///
/// Chroma answers with `{"error": "...", "message": "..."}` on most paths.
/// Both fields are optional in practice: a proxy or an older server may send
/// only one, or neither, so nothing here is treated as a hard decode failure
/// and the raw body is always preserved.
pub fn ApiError::from_json(status : Int32, body : String) -> ApiError {
  // An error body is untrusted input. Keep a bounded prefix for diagnostics,
  // and never keep one that appears to echo credentials back from the request.
  let body = sanitize_log_text(redact_credentials(truncate_error_body(body)))
  let parsed = @json.parse(body.trim()) catch { _ => Json::null() }
  let fields = match parsed {
    Json::Object(fields) => Some(fields)
    _ => None
  }
  let error_code = match fields {
    Some(fields) =>
      match fields.get("error") {
        Some(Json::String(s)) => sanitize_log_text(s)
        _ => ""
      }
    None => ""
  }
  let message = match fields {
    Some(fields) =>
      match fields.get("message") {
        Some(Json::String(s)) => sanitize_log_text(s)
        _ =>
          // Some endpoints put the sentence in `error` and skip `message`.
          match fields.get("error") {
            Some(Json::String(s)) => sanitize_log_text(s)
            _ => ""
          }
      }
    None => ""
  }
  let details = match fields {
    Some(fields) =>
      match fields.get("details") {
        Some(value) => value
        None => Json::null()
      }
    None => Json::null()
  }
  { status, error_code, message, body, details, }
}

///|
/// Keeps a bounded prefix of an untrusted error body for diagnostics.
fn truncate_error_body(body : String) -> String {
  if utf8_byte_length(body) <= MAX_ERROR_BODY_BYTES {
    return body
  }
  // Keep whole characters: slicing a UTF-8 string by a byte count could cut a
  // multi-byte character in half and produce an invalid string.
  let out = StringBuilder()
  let mut bytes = 0
  for c in body {
    let size = utf8_char_bytes(c)
    if bytes + size > MAX_ERROR_BODY_BYTES {
      break
    }
    out.write_char(c)
    bytes = bytes + size
  }
  out.to_string()
}

///|
/// Drops a body that looks like it echoes request credentials.
///
/// Error pages are untrusted: a proxy can repeat the `Authorization` header
/// (or an API key from the URL) in its response. Keeping a short prefix is not
/// enough when the prefix is exactly where the token appears, so such a body
/// is replaced with a marker both in `ApiError.body` and in `Status`.
fn redact_credentials(body : String) -> String {
  let lower = body.to_lower()
  if lower.contains("authorization") ||
    lower.contains("bearer ") ||
    lower.contains("basic ") ||
    lower.contains("token=") ||
    lower.contains("api_key") ||
    lower.contains("apikey") ||
    lower.contains("password") {
    return REDACTED_BODY
  }
  body
}

///|
/// The marker used when an untrusted body may carry credentials.
const REDACTED_BODY : String = "[error body redacted: it may contain credentials]"

///|
/// Drops an error whose body echoes one of the caller's configured secrets.
///
/// Keyword matching in `ApiError::from_json` catches the usual `Authorization`
/// / API-key spellings, but a server that replies with the bare token has no
/// marker to match. Client requests therefore re-check the error against the
/// credential values they actually sent, including values a retry wrapper
/// saw before the client did. The whole body is replaced rather than patched:
/// an error page that quotes a secret is not trustworthy diagnostics.
pub fn ChromaError::redact_secrets(
  self : ChromaError,
  secrets : Array[String],
) -> ChromaError {
  if secrets.is_empty() {
    return self
  }
  match self {
    Api(error) =>
      if contains_secret(error.body, secrets) {
        api_error(error.status, REDACTED_BODY)
      } else {
        self
      }
    Status(code, body) =>
      if contains_secret(body, secrets) {
        ChromaError::Status(code, REDACTED_BODY)
      } else {
        self
      }
    _ => self
  }
}

///|
/// Whether an untrusted body contains any configured secret verbatim.
fn contains_secret(body : String, secrets : Array[String]) -> Bool {
  for secret in secrets {
    // Short strings occur in ordinary prose; matching them would discard
    // useful errors without protecting anything.
    if secret.length() >= 4 && body.contains(secret) {
      return true
    }
  }
  false
}

///|
/// Builds the error to raise for a non-2xx response.
///
/// The body is probed for the Chroma error envelope; only when it carries
/// neither `error` nor `message` does the error stay a raw `Status`.
pub fn api_error(status : Int32, body : String) -> ChromaError {
  let parsed = ApiError::from_json(status, body)
  if parsed.error_code == "" && parsed.message == "" {
    ChromaError::Status(
      status,
      sanitize_log_text(redact_credentials(truncate_error_body(body))),
    )
  } else {
    ChromaError::Api(parsed)
  }
}

///|
impl Eq for ChromaError with fn equal(self, other) {
  match (self, other) {
    (Transport(a), Transport(b)) => a == b
    (Status(a_code, a_body), Status(b_code, b_body)) =>
      a_code == b_code && a_body == b_body
    (Api(a), Api(b)) => a == b
    (Decode(a), Decode(b)) => a == b
    (InvalidArgument(a), InvalidArgument(b)) => a == b
    (PartialFailure(a), PartialFailure(b)) => a == b
    _ => false
  }
}

///|
impl Show for ChromaError with fn output(self, logger) {
  match self {
    Transport(message) =>
      logger.write_string("transport error: " + sanitize_log_text(message))
    Status(code, body) =>
      logger.write_string(
        "server returned status " +
        code.to_string() +
        ": " +
        sanitize_log_text(body),
      )
    Api(error) => logger.write_string(error.to_string())
    Decode(message) =>
      logger.write_string("decode error: " + sanitize_log_text(message))
    InvalidArgument(message) =>
      logger.write_string("invalid argument: " + sanitize_log_text(message))
    PartialFailure(failure) =>
      logger.write_string(
        "partial write: " +
        failure.sent.to_string() +
        " records were stored, the rest were not: " +
        failure.cause.to_string(),
      )
  }
}

///|
impl Show for ApiError with fn output(self, logger) {
  logger.write_string("server returned status " + self.status.to_string())
  if self.error_code != "" {
    logger.write_string(" (" + self.error_code + ")")
  }
  if self.message != "" {
    logger.write_string(": " + self.message)
  } else if self.body.trim() != "" {
    logger.write_string(": " + self.body)
  }
}

///|
/// Replaces control characters in untrusted text before it is logged.
///
/// Server error fields and caller-supplied ids, keys and names all end up in
/// `ChromaError` strings that applications routinely print. A newline in one
/// of those strings can forge a whole extra log line, so the shared formatter
/// folds CR, LF, tab, NUL and ESC into plain spaces. The bytes are only
/// diagnostics: nothing that drives a request is changed.
pub fn sanitize_log_text(text : String) -> String {
  let out = StringBuilder()
  for c in text {
    if c == '\r' || c == '\n' || c == '\t' || c == '\u{00}' || c == '\u{1B}' {
      out.write_char(' ')
    } else {
      out.write_char(c)
    }
  }
  out.to_string()
}

///|
/// Extracts the numeric status of any server-side response error.
///
/// `None` means the error never reached the server, so retrying it is the
/// caller's decision rather than a given.
pub fn ChromaError::status_code(self : ChromaError) -> Int32? {
  match self {
    Status(code, _) => Some(code)
    Api(error) => Some(error.status)
    // A partial write is still an answer from the server when the chunk that
    // failed was; asking the wrapped error keeps "429 mid-batch is retryable"
    // true for the caller that inspects the outer error.
    PartialFailure(failure) => failure.cause.status_code()
    _ => None
  }
}

///|
/// Whether the status `code` is worth retrying: 429 and 5xx, i.e. the server
/// was reachable but too busy or broken.
///
/// This is the single spelling of the rule. `Api` and `Status` both answer
/// through it, and `RetryTransport` uses it to decide whether to re-send, so
/// the error a caller inspects and the decision the transport takes cannot
/// drift apart.
pub fn is_retryable_status(code : Int32) -> Bool {
  code == 429 || (code >= 500 && code < 600)
}

///|
/// Whether the error is worth retrying: 429 and 5xx, i.e. the server was
/// reachable but too busy or broken. Client errors (4xx except 429) are
/// deterministic and repeating them only wastes a round-trip.
///
/// The verdict comes from `status_code()` for every variant that carries a
/// numeric status, so a `Status` (an unparsed body, a proxy page) keeps the
/// retry semantics its code implies instead of degrading to "not retryable"
/// just because the body was not Chroma's. Only `Transport`, `Decode` and
/// `InvalidArgument` have no status and answer `false`.
pub fn ChromaError::is_retryable(self : ChromaError) -> Bool {
  match self.status_code() {
    Some(code) => is_retryable_status(code)
    None => false
  }
}

///|
/// The message a caller can show a user, without the transport wrapper.
pub fn ChromaError::message(self : ChromaError) -> String {
  match self {
    Transport(text) => sanitize_log_text(text)
    Status(_, body) => sanitize_log_text(body)
    Api(error) =>
      sanitize_log_text(
        if error.message != "" {
          error.message
        } else {
          error.error_code
        },
      )
    Decode(text) => sanitize_log_text(text)
    InvalidArgument(text) => sanitize_log_text(text)
    PartialFailure(failure) =>
      failure.sent.to_string() +
      " records were stored before the write stopped: " +
      failure.cause.message()
  }
}

///|
/// Validates a pagination window on a `get`.
///
/// Only the signs are checked, which is what chroma-go does (`limit must be
/// greater than or equal to 0`, `offset must be greater than or equal to 0`).
/// `limit` and `offset` are independent: `limit=100, offset=200` is a legal
/// page. An earlier version of this client also required `offset < limit`,
/// which rejected the very paging pattern chroma-go documents.
pub fn validate_limit_offset(
  limit : Int32?,
  offset : Int32?,
) -> Unit raise ChromaError {
  match limit {
    Some(value) =>
      if value < 0 {
        raise ChromaError::InvalidArgument("limit must not be negative")
      }
    None => ()
  }
  match offset {
    Some(value) =>
      if value < 0 {
        raise ChromaError::InvalidArgument("offset must not be negative")
      }
    None => ()
  }
}

///|
/// The `get` spelling of `validate_limit_offset`, kept as its own name so the
/// call site reads as "this is paging a result set".
pub fn validate_paging(
  limit : Int32?,
  offset : Int32?,
) -> Unit raise ChromaError {
  validate_limit_offset(limit, offset)
}

///|
pub extend ChromaError with Eq::{not_equal, equal}

///|
pub extend ChromaError with Show::{to_string, output}

///|
pub extend ApiError with Eq::{not_equal, equal}

///|
pub extend ApiError with @debug.Debug::{to_repr}

///|
pub extend ApiError with Show::{to_string, output}
