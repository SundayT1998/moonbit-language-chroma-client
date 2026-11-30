///|
/// A Chroma client bound to one transport and one server configuration.
///
/// The client is generic over its transport so applications can plug in any
/// HTTP implementation, and tests can use
/// `MemoryTransport`. It is otherwise stateless: every call is a plain
/// HTTP request.
pub(all) struct ChromaClient[T] {
  transport : T
  config : Config
}

///|
/// Binds a transport and configuration into a client.
pub fn[T] ChromaClient::new(
  transport : T,
  config~ : Config = Config::new(),
) -> ChromaClient[T] {
  { transport, config, }
}

///|
/// Builds the URL for a versioned API path, e.g. `/collections`.
fn[T] ChromaClient::api_url(self : ChromaClient[T], path : String) -> String {
  join_url(self.config.endpoint, "/api/v2/" + path)
}

///|
/// The `/tenants/{tenant}/databases/{database}` prefix shared by every
/// resource endpoint, with dynamic segments percent-encoded.
fn[T] ChromaClient::database_prefix(self : ChromaClient[T]) -> String {
  let tenant = encode_path_segment(self.config.tenant)
  let database = encode_path_segment(self.config.database)
  "tenants/" + tenant + "/databases/" + database
}

///|
/// The headers every request starts from: the JSON content type, the
/// configured headers, and the deadline from `Config::timeout_ms`.
///
/// The deadline is a header because the client owns no socket: it is the
/// contract `TimeoutTransport` and `AsyncHttpTransport` read (see
/// `request_timeout_ms`). Stamping it here rather than only in the wrapper is
/// what makes `Config::timeout_ms` mean something for a plain client — a
/// configured deadline used to be silently dropped, because nothing on the
/// default path set the header.
///
/// A caller that put the header in `Config::headers` by hand keeps their
/// value: `timeout_ms <= 0` stamps nothing at all.
fn[T] ChromaClient::request_headers(
  self : ChromaClient[T],
) -> Map[String, String] raise ChromaError {
  let headers : Map[String, String] = { "content-type": "application/json" }
  for entry in self.config.headers {
    let (key, value) = entry
    // Header names go into the transport's map unchanged, so CR/LF/NUL in a
    // name can inject a second header just as easily as in a value.
    if has_forbidden_header_char(key) || has_forbidden_header_char(value) {
      // Do not echo the offending name: a CRLF-bearing name would turn this
      // diagnostic into a forged second line in the caller's logs.
      raise ChromaError::InvalidArgument(
        "header name or value contains CR, LF or NUL",
      )
    }
    // `x-chroma-*` headers carry instructions to the transport, not to the
    // server; a caller that sets one in `Config::headers` can make the
    // bundled transport sleep for days or ignore a deadline entirely.
    if !is_internal_header(key) {
      headers[key] = value
    }
  }
  // A token or basic-auth password over plaintext HTTP would be visible to
  // every hop on the way to a remote server. Loopback is fine for local dev
  // and tests; anything else needs HTTPS. Schemes are case-insensitive, so
  // `HTTP://` must not slip past the guard.
  let endpoint = self.config.endpoint.to_lower()
  let plaintext = endpoint.has_prefix("http://")
  // `user:pass@host` in the endpoint is a credential too: the previous guard
  // only looked at headers, so URL credentials went over plaintext HTTP.
  let credentials_in_url = if plaintext {
    let rest = endpoint["http://".length():].to_owned()
    let authority = authority_of(rest)
    authority_hostport(authority) != authority
  } else {
    false
  }
  if plaintext &&
    (has_credential_header(headers) || credentials_in_url) &&
    !is_loopback_endpoint(endpoint) {
    raise ChromaError::InvalidArgument(
      "refusing to send credentials over plaintext HTTP; use an https:// endpoint",
    )
  }
  if self.config.timeout_ms > 0 && !headers.contains(TIMEOUT_HEADER) {
    headers[TIMEOUT_HEADER] = self.config.timeout_ms.to_string()
  }
  headers
}

///|
/// Whether a header name or value carries CR, LF or NUL.
fn has_forbidden_header_char(text : String) -> Bool {
  for c in text.to_array() {
    if c == '\r' || c == '\n' || c == '\u{00}' {
      return true
    }
  }
  false
}

///|
/// Whether the request carries a credential header.
///
/// HTTP header names are case-insensitive, and `@ah.Headers` uses a
/// case-insensitive key type, so `Authorization`, `AUTHORIZATION` and any
/// other spelling all identify the same credential. Checking one exact
/// spelling let a caller bypass the plaintext-HTTP guard by setting the
/// header with different casing (or by constructing `Config` directly).
/// API keys and custom token headers are credentials too: matching the
/// common name fragments is deliberately conservative — an extra refusal
/// is a local error, while a missed one leaks a secret to every hop.
fn has_credential_header(headers : Map[String, String]) -> Bool {
  for entry in headers {
    let (name, _) = entry
    if is_credential_header_name(name) {
      return true
    }
  }
  false
}

///|
/// The same conservative test for one header name, reused when collecting the
/// values an error body must not echo back.
fn is_credential_header_name(name : String) -> Bool {
  let lower = name.to_lower()
  lower == "authorization" ||
  lower == "proxy-authorization" ||
  lower == "cookie" ||
  lower.contains("key") ||
  lower.contains("token") ||
  lower.contains("secret")
}

///|
/// Credential values this client sends, so a server echoing one verbatim can
/// be stripped from the error the caller sees.
fn[T] ChromaClient::credential_values(self : ChromaClient[T]) -> Array[String] {
  let values : Array[String] = []
  for entry in self.config.headers {
    let (name, value) = entry
    if is_credential_header_name(name) {
      values.push(value)
    }
  }
  // `user:pass@host` carries a credential in the endpoint itself.
  let endpoint = self.config.endpoint.to_lower()
  if endpoint.has_prefix("http://") || endpoint.has_prefix("https://") {
    let scheme_length = if endpoint.has_prefix("https://") { 8 } else { 7 }
    let rest = endpoint[scheme_length:].to_owned()
    let authority = authority_of(rest)
    let hostport = authority_hostport(authority)
    if hostport != authority {
      let userinfo = authority[:authority.length() - hostport.length() - 1]
      match userinfo.split_once(":") {
        Some((_, password)) => values.push(password.to_owned())
        None => ()
      }
    }
  }
  values
}

///|
/// Whether a header name belongs to the client's internal transport contract.
/// Callers cannot set these through `Config::headers`, so a misconfigured or
/// hostile configuration cannot make a request sleep for days or drop its
/// deadline.
fn is_internal_header(name : String) -> Bool {
  name.to_lower().has_prefix("x-chroma-")
}

///|
/// Whether an endpoint points at the local machine, where plaintext HTTP
/// credentials do not leave the host.
///
/// The authority is parsed properly: `http://localhost:8000@evil.example`
/// names `evil.example` as the host (`localhost:8000` is userinfo), and
/// `http://[::1]:8000` uses a bracketed IPv6 literal. Splitting on the first
/// `:` got both wrong — the first let a remote host borrow a loopback name,
/// the second made IPv6 loopback unreachable.
fn is_loopback_endpoint(endpoint : String) -> Bool {
  let lower = endpoint.to_lower()
  if !lower.has_prefix("http://") {
    return false
  }
  let rest = lower["http://".length():].to_owned()
  let authority = authority_of(rest)
  // RFC 3986: everything before the last `@` is userinfo, not host.
  let hostport = authority_hostport(authority)
  if hostport.has_prefix("[") {
    return match hostport.split_once("]") {
      Some((bracketed, _)) => bracketed.to_owned() + "]" == "[::1]"
      None => false
    }
  }
  let host = match hostport.split_once(":") {
    Some((prefix, _)) => prefix.to_owned()
    None => hostport
  }
  match host {
    "localhost" => true
    "127.0.0.1" => true
    _ => false
  }
}

///|
/// The authority part of a relative URL: up to the first `/`, `?` or `#`.
fn authority_of(rest : String) -> String {
  for i, c in rest.to_array() {
    if c == '/' || c == '?' || c == '#' {
      return rest[:i].to_owned()
    }
  }
  rest
}

///|
/// Strips the userinfo prefix of an authority (`user:pass@host:port`).
fn authority_hostport(authority : String) -> String {
  let chars = authority.to_array()
  let mut at = -1
  for i, c in chars {
    if c == '@' {
      at = i
    }
  }
  if at < 0 {
    authority
  } else {
    authority[at + 1:].to_owned()
  }
}

///|
/// The largest response body the client will decode.
///
/// The client reads a whole body into one `String`, and MoonBit strings are
/// UTF-8, so the limit is stated in bytes: 32 MiB is far above any realistic
/// result set (a full `Include::all()` page of 1024-dimension vectors is a
/// few megabytes) yet small enough that a runaway response cannot exhaust
/// memory before the caller sees an error.
///
/// Truncating is not an option, because a half-parsed result set would look
/// like data loss. A response past the limit fails loudly instead, and the
/// caller can narrow `include`, lower `n_results` or page with `limit`.
pub const MAX_RESPONSE_BYTES : Int32 = 32 * 1024 * 1024

///|
/// Sends a request through the transport, mapping non-2xx responses to
/// `ChromaError::Api` / `ChromaError::Status` and transport failures to
/// `ChromaError::Transport`.
fn[T : Transport] ChromaClient::send(
  self : ChromaClient[T],
  verb : Method,
  path : String,
  body~ : Json = Json::null(),
) -> Response raise ChromaError {
  let headers = self.request_headers()
  let payload = match verb {
    Get | Delete => None
    _ => Some(body.stringify())
  }
  let request : Request = {
    verb,
    url: self.api_url(path),
    headers,
    body: payload,
  }
  let response = self.transport.send(request) catch {
    // Transports may be composed (timeout, retry), and an inner transport
    // can raise an error this client already understands: re-raise those
    // unchanged rather than flattening them into `Transport`, which would
    // hide the status and the parsed message from the caller.
    ChromaError::Api(_) as error =>
      raise error.redact_secrets(self.credential_values())
    ChromaError::Status(_, _) as error =>
      raise error.redact_secrets(self.credential_values())
    ChromaError::Decode(_) as error => raise error
    ChromaError::InvalidArgument(_) as error => raise error
    ChromaError::Transport(_) as error => raise error
    // A chunk that failed after earlier chunks were stored can wrap an
    // Api/Status error from a retry wrapper; redact inside it too.
    ChromaError::PartialFailure(failure) => {
      let cause = failure.cause.redact_secrets(self.credential_values())
      raise ChromaError::PartialFailure({ ..failure, cause, })
    }
    error => raise ChromaError::Transport(error.to_string())
  }
  // Guard before reading the body of an error: a hostile server or proxy can
  // send gigabytes of HTML with a 500, and there is no reason to materialize
  // more than a short diagnostic prefix of it.
  guard_response_body(response)
  if response.status < 200 || response.status >= 300 {
    raise api_error(response.status, response.body).redact_secrets(
      self.credential_values(),
    )
  }
  response
}

///|
/// The largest error body kept for diagnostics. Error bodies are untrusted:
/// a proxy may echo request headers (including credentials) into an error
/// page, so the client keeps only a short prefix and never prints the rest.
pub const MAX_ERROR_BODY_BYTES : Int32 = 4096

///|
/// Rejects a body the client refuses to materialize as JSON.
///
/// Every response — success or error — goes through this guard with the same
/// ceiling, before any status handling or JSON parsing. The *stored* error
/// body is capped much lower (`MAX_ERROR_BODY_BYTES`) by `ApiError::from_json`,
/// so a large proxy error page cannot flood a caller's logs even though its
/// status still reaches the caller.
fn guard_response_body(response : Response) -> Unit raise ChromaError {
  let bytes = utf8_byte_length(response.body)
  if bytes > MAX_RESPONSE_BYTES {
    raise ChromaError::Decode(
      "response body is " +
      bytes.to_string() +
      " bytes, above the " +
      MAX_RESPONSE_BYTES.to_string() +
      " byte limit; narrow `include` or page with `limit`",
    )
  }
}

///|
/// Counts UTF-8 bytes without allocating a second copy of the body.
/// `String::length()` counts characters, so a multi-byte response could pass
/// the guard while already over the byte ceiling.
fn utf8_byte_length(text : String) -> Int32 {
  let mut bytes = 0
  for c in text {
    bytes = bytes + utf8_char_bytes(c)
  }
  bytes
}

///|
/// The number of UTF-8 bytes one character occupies.
fn utf8_char_bytes(c : Char) -> Int32 {
  let code = c.to_int()
  if code < 0x80 {
    1
  } else if code < 0x800 {
    2
  } else if code < 0x10000 {
    3
  } else {
    4
  }
}

///|
/// Sends a request and parses the response body as JSON.
fn[T : Transport] ChromaClient::send_json(
  self : ChromaClient[T],
  verb : Method,
  path : String,
  body~ : Json = Json::null(),
) -> Json raise ChromaError {
  self.response_json_or_null(self.send(verb, path, body~))
}

///|
/// Parses an already-fetched response body, applying the size guard first.
///
/// Callers that hand the body to a hand-written decoder rather than to the
/// generic one use this so the limit is enforced in exactly one place.
fn[T] ChromaClient::response_json_or_null(
  self : ChromaClient[T],
  response : Response,
) -> Json raise ChromaError {
  ignore(self)
  guard_response_body(response)
  if response.body.trim().length() == 0 {
    return Json::null()
  }
  @json.parse(response.body) catch {
    error =>
      raise ChromaError::Decode("invalid JSON response: " + error.to_string())
  }
}

///|
/// Reads a required object field, reporting a decode error when it is
/// missing or not an object.
fn required_object(json : Json, key : String) -> Json raise ChromaError {
  match json {
    Json::Object(fields) =>
      match fields.get(key) {
        Some(value) => value
        None =>
          raise ChromaError::Decode("response is missing field \"" + key + "\"")
      }
    _ => raise ChromaError::Decode("expected a JSON object")
  }
}

///|
/// Reads a required string field.
fn required_string(json : Json, key : String) -> String raise ChromaError {
  let value = required_object(json, key)
  match value {
    Json::String(s) => s
    _ => raise ChromaError::Decode("field \"" + key + "\" is not a string")
  }
}

///|
/// Reads a count response.
///
/// Chroma's count endpoints answer with a bare integer
/// (`GET /collections/{id}/count` returns `3`, not `{"count": 3}`). A
/// `{"count": n}` envelope is accepted too, so a server that wraps the value
/// still decodes.
fn decode_count(json : Json, endpoint : String) -> Int32 raise ChromaError {
  match json {
    Json::Number(n, ..) => checked_int(n, endpoint + " count")
    Json::Object(fields) =>
      match fields.get("count") {
        Some(Json::Number(n, ..)) => checked_int(n, endpoint + " count")
        Some(Json::String(s)) =>
          @string.parse_int(s) catch {
            _ =>
              raise ChromaError::Decode(
                endpoint + " returned a non-numeric count",
              )
          }
        _ =>
          raise ChromaError::Decode(
            endpoint + " response has no \"count\" field",
          )
      }
    _ => raise ChromaError::Decode(endpoint + " did not return a count")
  }
}

///|
/// Reads a required array field, reporting a decode error when it is
/// missing or not an array.
fn required_array(json : Json, key : String) -> Array[Json] raise ChromaError {
  match required_object(json, key) {
    Json::Array(items) => items
    _ => raise ChromaError::Decode("field \"" + key + "\" is not an array")
  }
}

///|
/// Reads an optional array field, defaulting to an empty array.
fn optional_array(json : Json, key : String) -> Array[Json] {
  match json {
    Json::Object(fields) =>
      match fields.get(key) {
        Some(Json::Array(items)) => items
        _ => []
      }
    _ => []
  }
}

///|
/// Reads an optional `Map`, defaulting to `Map([])`.
fn optional_object(json : Json, key : String) -> Json {
  match json {
    Json::Object(fields) =>
      match fields.get(key) {
        Some(value) => value
        None => Json::empty_object()
      }
    _ => Json::empty_object()
  }
}

///|
/// Builds the URL path for a collection-scoped endpoint.
///
/// Chroma v2 addresses a collection by its id, which is a UUID and may
/// therefore be treated as a plain path segment.
fn[T] ChromaClient::collection_path(
  self : ChromaClient[T],
  collection_id : String,
) -> String {
  self.database_prefix() + "/collections/" + encode_path_segment(collection_id)
}

///|
/// Checks that the server is reachable and returns its heartbeat timestamp.
///
/// Chroma answers `{"nanosecond heartbeat": <ns since the epoch>}`. The
/// nanoseconds do not fit an `Int32`, so the value is returned as an `Int64`;
/// a server that answers with a bare number (or with an unexpected shape) is
/// accepted too, since the point of the call is reachability rather than the
/// timestamp itself.
pub fn[T : Transport] ChromaClient::heartbeat(
  self : ChromaClient[T],
) -> Int64 raise ChromaError {
  self.heartbeat_value(self.send_json(Get, "heartbeat"))
}

///|
/// Reads a heartbeat response, tolerating both the documented envelope and a
/// bare number.
fn[T] ChromaClient::heartbeat_value(
  self : ChromaClient[T],
  response : Json,
) -> Int64 raise ChromaError {
  ignore(self)
  let value = match response {
    Json::Object(fields) =>
      match fields.get("nanosecond heartbeat") {
        Some(value) => value
        // An object with no documented field is not a heartbeat, even if one
        // of its values happens to be numeric: accepting the first field made
        // `{"elapsed": 5}` look like a valid timestamp.
        None =>
          raise ChromaError::Decode(
            "heartbeat response has no \"nanosecond heartbeat\" field",
          )
      }
    other => other
  }
  match value {
    Json::Number(n, ..) => {
      // Reject non-finite values and anything that cannot round-trip through
      // an Int64, instead of letting `to_int64` saturate or truncate.
      if !n.is_finite() || n.to_int64().to_double() != n {
        raise ChromaError::Decode("heartbeat is not a finite integer timestamp")
      }
      n.to_int64()
    }
    Json::String(s) =>
      @string.parse_int64(s) catch {
        _ => raise ChromaError::Decode("heartbeat is not an integer")
      }
    _ =>
      raise ChromaError::Decode(
        "heartbeat response is not an object with a nanosecond timestamp",
      )
  }
}

///|
/// Returns the server version string.
pub fn[T : Transport] ChromaClient::version(
  self : ChromaClient[T],
) -> String raise ChromaError {
  let response = self.send_json(Get, "version")
  match response {
    Json::String(s) => s
    _ => ""
  }
}

///|
/// Returns the configuration this client was built with.
pub fn[T] ChromaClient::config(self : ChromaClient[T]) -> Config {
  self.config
}
