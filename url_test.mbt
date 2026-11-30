///|
test "join_url normalizes slashes" {
  assert_eq(
    @chroma-client.join_url("http://localhost:8000", "collections"),
    "http://localhost:8000/collections",
  )
  assert_eq(
    @chroma-client.join_url("http://localhost:8000/", "/collections"),
    "http://localhost:8000/collections",
  )
  assert_eq(
    @chroma-client.join_url("http://localhost:8000", ""),
    "http://localhost:8000",
  )
}

///|
test "encode_path_segment escapes reserved characters" {
  assert_eq(
    @chroma-client.encode_path_segment("plain-name_1.0~"),
    "plain-name_1.0~",
  )
  assert_eq(
    @chroma-client.encode_path_segment("my collection"),
    "my%20collection",
  )
  assert_eq(@chroma-client.encode_path_segment("a/b"), "a%2Fb")
}

///|
test "encode_query_component uses plus for spaces" {
  assert_eq(@chroma-client.encode_query_component("hello world"), "hello+world")
  assert_eq(@chroma-client.encode_query_component("a&b=c"), "a%26b%3Dc")
}

///|
test "append_query keeps the first separator" {
  assert_eq(
    @chroma-client.append_query("http://host/x", [("a", "1"), ("b", "2")]),
    "http://host/x?a=1&b=2",
  )
  assert_eq(
    @chroma-client.append_query("http://host/x?y=0", [("a", "1")]),
    "http://host/x?y=0&a=1",
  )
  assert_eq(@chroma-client.append_query("http://host/x", []), "http://host/x")
}

///|
test "append_query inserts parameters before a fragment" {
  assert_eq(
    @chroma-client.append_query("http://host/x#section", [("a", "1")]),
    "http://host/x?a=1#section",
  )
  assert_eq(
    @chroma-client.append_query("http://host/x?y=0#section", [("a", "1")]),
    "http://host/x?y=0&a=1#section",
  )
}

///|
test "sanitize_url removes userinfo and query credentials for logs" {
  assert_eq(
    @chroma-client.sanitize_url("http://user:pass@host:8000/path?token=secret"),
    "http://host:8000/path",
  )
  assert_eq(
    @chroma-client.sanitize_url("https://host/x#frag"),
    "https://host/x",
  )
}

///|
test "encode_path_segment encodes non-ascii as utf8" {
  assert_eq(@chroma-client.encode_path_segment("中文"), "%E4%B8%AD%E6%96%87")
}

///|
test "encode_path_segment encodes bare dot segments" {
  // A literal `..` would be normalized away by proxies and servers, letting
  // a name escape its path scope. Longer names keep their dots.
  assert_eq(@chroma-client.encode_path_segment(".."), "%2E%2E")
  assert_eq(@chroma-client.encode_path_segment("."), "%2E")
  assert_eq(@chroma-client.encode_path_segment("v1.0"), "v1.0")
}
