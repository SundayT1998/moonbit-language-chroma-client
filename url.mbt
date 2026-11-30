///|
/// Joins a base URL and a path with exactly one separating slash, so
/// `join_url("http://localhost:8000/", "/api/v2")` is
/// `http://localhost:8000/api/v2`.
pub fn join_url(base : String, path : String) -> String {
  let trimmed = base.trim_end(chars="/").to_owned()
  let suffix = path.trim_start(chars="/").to_owned()
  if suffix.length() == 0 {
    trimmed
  } else {
    trimmed + "/" + suffix
  }
}

///|
/// Percent-encodes a single path segment.
///
/// Collection names may contain spaces and other characters that are not
/// legal in a URL path, so every dynamic segment goes through here.
pub fn encode_path_segment(segment : String) -> String {
  // A bare dot-segment is a path instruction to every normalizing proxy and
  // server, not a literal name. Encode it so a tenant/database/collection
  // named `..` cannot escape its scope. Longer names such as `v1.0` keep their
  // dots: only the whole-segment spellings are dangerous.
  if segment == "." {
    return "%2E"
  }
  if segment == ".." {
    return "%2E%2E"
  }
  percent_encode(segment, space_as_plus=false)
}

///|
/// Percent-encodes a query component. Unlike a path segment a space may be
/// written as `+` here.
pub fn encode_query_component(value : String) -> String {
  percent_encode(value, space_as_plus=true)
}

///|
/// Appends `key=value` pairs to a URL, percent-encoding both sides.
pub fn append_query(url : String, params : Array[(String, String)]) -> String {
  if params.length() == 0 {
    return url
  }
  // A fragment is not part of the query: appending after `#` would put the
  // parameters inside the fragment, where no server ever reads them.
  let (base, fragment) = match url.split_once("#") {
    Some((head, tail)) => (head.to_owned(), tail.to_owned())
    None => (url, "")
  }
  let out = StringBuilder()
  out.write_string(base)
  out.write_string(if base.contains("?") { "&" } else { "?" })
  let mut first = true
  for param in params {
    let (key, value) = param
    if !first {
      out.write_string("&")
    }
    first = false
    out.write_string(encode_query_component(key))
    out.write_string("=")
    out.write_string(encode_query_component(value))
  }
  if fragment != "" {
    out.write_string("#")
    out.write_string(fragment)
  }
  out.to_string()
}

///|
/// Removes userinfo and query from a URL before it is put in a log message.
/// Credentials in either place must not leak through a transport error.
pub fn sanitize_url(url : String) -> String {
  let no_fragment = match url.split_once("#") {
    Some((head, _)) => head.to_owned()
    None => url
  }
  let base = match no_fragment.split_once("?") {
    Some((head, _)) => head.to_owned()
    None => no_fragment
  }
  match base.split_once("://") {
    Some((scheme, rest)) =>
      match rest.split_once("/") {
        Some((authority, path)) =>
          scheme.to_owned() +
          "://" +
          strip_userinfo(authority) +
          "/" +
          path.to_owned()
        None => scheme.to_owned() + "://" + strip_userinfo(rest)
      }
    None => base
  }
}

///|
/// The host part of an authority, i.e. what follows the last `@`.
fn strip_userinfo(authority : StringView) -> String {
  let chars = authority.to_array()
  let mut at = -1
  for i, c in chars {
    if c == '@' {
      at = i
    }
  }
  if at < 0 {
    authority.to_owned()
  } else {
    authority[at + 1:].to_owned()
  }
}

///|
/// Whether `c` is in RFC 3986's `unreserved` set, i.e. may appear literally
/// in a percent-encoded component.
///
/// Spelled with comparisons rather than a `match` on `'a'..<='z'`: the
/// `moon coverage analyze` step of CI parses this file with a parser that
/// rejects character range patterns, and the ranges are not worth failing
/// the build over.
fn is_unreserved(c : Char) -> Bool {
  let code = c.to_int()
  (code >= 0x61 && code <= 0x7A) ||
  (code >= 0x41 && code <= 0x5A) ||
  (code >= 0x30 && code <= 0x39) ||
  code == 0x2D ||
  code == 0x5F ||
  code == 0x2E ||
  code == 0x7E
}

///|
fn percent_encode(value : String, space_as_plus~ : Bool) -> String {
  let out = StringBuilder()
  for c in value {
    if is_unreserved(c) {
      out.write_char(c)
    } else if c == ' ' && space_as_plus {
      out.write_char('+')
    } else {
      write_percent_encoded(out, c)
    }
  }
  out.to_string()
}

///|
/// Writes the UTF-8 bytes of a character as `%XX` escapes.
fn write_percent_encoded(out : StringBuilder, c : Char) -> Unit {
  let code = c.to_int()
  if code < 0x80 {
    write_hex_byte(out, code)
  } else if code < 0x800 {
    write_hex_byte(out, 0xC0 | (code >> 6))
    write_hex_byte(out, 0x80 | (code & 0x3F))
  } else if code < 0x10000 {
    write_hex_byte(out, 0xE0 | (code >> 12))
    write_hex_byte(out, 0x80 | ((code >> 6) & 0x3F))
    write_hex_byte(out, 0x80 | (code & 0x3F))
  } else {
    write_hex_byte(out, 0xF0 | (code >> 18))
    write_hex_byte(out, 0x80 | ((code >> 12) & 0x3F))
    write_hex_byte(out, 0x80 | ((code >> 6) & 0x3F))
    write_hex_byte(out, 0x80 | (code & 0x3F))
  }
}

///|
/// Writes one byte as `%XX`.
fn write_hex_byte(out : StringBuilder, value : Int32) -> Unit {
  let digits : Array[String] = [
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C", "D", "E", "F",
  ]
  out.write_string("%")
  out.write_string(digits[(value >> 4) & 0xF])
  out.write_string(digits[value & 0xF])
}
