///|
test "add rejects an empty batch without sending anything" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => client.add("c1", []))
  match result {
    InvalidArgument(message) => assert_true(message.contains("empty"))
    _ => fail("expected an InvalidArgument error")
  }
  assert_eq(transport.observed().length(), 0)
}

///|
test "upsert rejects an empty batch" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => client.upsert("c1", []))
  assert_true(result is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
}

///|
test "update rejects an empty batch" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => client.update("c1", []))
  assert_true(result is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
}

///|
test "update rejects a record with no patch field instead of a silent no-op" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let bare : @chroma-client.Record = {
    id: "r1",
    document: None,
    embedding: None,
    metadata: [],
  }
  let result = try_catch(() => client.update("c1", [bare]))
  match result {
    InvalidArgument(message) => assert_true(message.contains("no patch field"))
    _ => fail("expected InvalidArgument for a patchless update")
  }
  assert_eq(transport.observed().length(), 0)
}

///|
test "caller ids with newlines are sanitized in validation errors" {
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.MemoryTransport::new(),
  )
  let bare : @chroma-client.Record = {
    id: "r1\n2030-01-01 FORGED 500 down",
    document: None,
    embedding: None,
    metadata: [],
  }
  match try_catch(() => client.update("c1", [bare])) {
    InvalidArgument(message) => {
      assert_true(!message.contains("\n"))
      assert_true(message.contains("FORGED 500 down"))
    }
    _ => fail("expected InvalidArgument for a patchless update")
  }
}

///|
test "a record with neither document nor embedding is rejected locally" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let bare : @chroma-client.Record = {
    id: "r1",
    document: None,
    embedding: None,
    metadata: [],
  }
  let result = try_catch(() => client.add("c1", [bare]))
  match result {
    InvalidArgument(message) =>
      // the message names the offending record
      assert_true(message.contains("r1"))
    _ => fail("expected an InvalidArgument error")
  }
  assert_eq(transport.observed().length(), 0)
}

///|
test "an empty or whitespace-only record id is rejected locally" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  for id in ["", "   ", "\t\n"] {
    let record = @chroma-client.Record::of_document(id, "hello")
    let result = try_catch(() => client.add("c1", [record]))
    match result {
      InvalidArgument(message) => {
        assert_true(message.contains("index 0"))
        assert_true(message.contains("empty id"))
      }
      _ => fail("expected InvalidArgument for a blank id")
    }
  }
  assert_eq(transport.observed().length(), 0)
}

///|
test "validate_records accepts a well-formed batch" {
  @chroma-client.validate_records([
    @chroma-client.Record::of_embedding("r1", [0.1]),
    @chroma-client.Record::of_embedding("r2", [0.2]),
  ]) catch {
    _ => fail("unexpected error")
  }
}

///|
test "validate_records rejects a document without an embedding" {
  let result = try_catch(() => {
    @chroma-client.validate_records([
      @chroma-client.Record::of_document("r1", "hello"),
    ])
  })
  match result {
    InvalidArgument(message) => {
      assert_true(message.contains("r1"))
      assert_true(message.contains("embedding"))
    }
    _ => fail("expected an InvalidArgument error")
  }
}

///|
test "validate_records allows a missing embedding for update" {
  // update patches by id, so a record with no vector is still meaningful:
  // it only changes the metadata of the records it names.
  @chroma-client.validate_records(
    [
      {
        id: "r1",
        document: None,
        embedding: None,
        metadata: [("tag", MString("x"))],
      },
    ],
    require_embedding=false,
  ) catch {
    error => fail("unexpected error: " + error.to_string())
  }
}

///|
test "query_embeddings rejects an empty vector list" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.query_embeddings("c1", [])))
  match result {
    InvalidArgument(message) =>
      assert_true(message.contains("query_embeddings"))
    _ => fail("expected an InvalidArgument error")
  }
  assert_eq(transport.observed().length(), 0)
}

///|
test "query_embeddings rejects multiple vectors instead of dropping rows" {
  // The response carries one row per query embedding, but QueryResult models
  // one row: accepting two vectors would quietly return only the first.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[[\"r1\"],[\"r2\"]]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => {
    ignore(client.query_embeddings("c1", [[1.0], [2.0]]))
  })
  match result {
    InvalidArgument(message) => assert_true(message.contains("one input"))
    _ => fail("expected InvalidArgument for a multi-vector query")
  }
  assert_eq(transport.observed().length(), 0)
}

///|
test "a response above the size limit is reported, not truncated" {
  // one byte past the limit, built without allocating it twice
  let body = "[" + " ".repeat(@chroma-client.MAX_RESPONSE_BYTES) + "]"
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, body),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.get("c1")))
  match result {
    Decode(message) => assert_true(message.contains("byte limit"))
    _ => fail("expected a Decode error")
  }
}

///|
test "a response far below the limit still decodes" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[\"r1\"]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_eq(client.get("c1").ids, ["r1"])
}

///|
test "a large error body still surfaces its message" {
  // error bodies are read before any size guard, so a long one still parses
  let padding = "x".repeat(1024)
  let body = "{\"error\":\"InternalError\",\"message\":\"" + padding + "\"}"
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, body),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.count_collections()))
  match result {
    Api(error) => {
      assert_eq(error.error_code, "InternalError")
      assert_eq(error.message.length(), 1024)
    }
    _ => fail("expected an Api error")
  }
}

///|
test "a derived filter does not mutate the original clause" {
  let base = @chroma-client.Filter::new(
    where_clause=Some(@chroma-client.where_eq("a", MString("1"))),
  )
  let derived = base.with_metadata("b", MString("2"))
  // The original is a single equality; the derived filter has two conjuncts.
  // A shared-array bug would mutate the original into the derived shape.
  assert_eq(base.where_clause, Some(@chroma-client.where_eq("a", MString("1"))))
  match derived.where_clause {
    Some(Json::Object(fields)) => assert_true(fields.contains("$and"))
    _ => fail("expected a conjunction in the derived filter")
  }
}

///|
test "an integer that does not fit Int32 becomes a float metadata value" {
  let value = @json.parse("5000000000")
  match @chroma-client.MetadataValue::from_json(value) {
    Some(MFloat(f)) => assert_eq(f, 5000000000.0)
    _ => fail("expected MFloat")
  }
  let boundary = @json.parse("2147483648")
  match @chroma-client.MetadataValue::from_json(boundary) {
    Some(MFloat(f)) => assert_eq(f, 2147483648.0)
    _ => fail("expected MFloat at the 2^31 boundary")
  }
  let in_range = @json.parse("2147483647")
  assert_eq(
    @chroma-client.MetadataValue::from_json(in_range),
    Some(MInt(2147483647)),
  )
}

///|
test "an out-of-range count is a decode error" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "1e30"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is Decode(_))
}

///|
test "an out-of-range preflight batch size is a decode error" {
  let json = @json.parse("{\"max_batch_size\":1e30}")
  let result = try_catch(() => {
    ignore(@chroma-client.PreflightChecks::from_json(json))
  })
  assert_true(result is Decode(_))
}

///|
test "an oversized error body is truncated to the diagnostic cap" {
  let body = "x".repeat(@chroma-client.MAX_ERROR_BODY_BYTES + 100)
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, body),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.count_collections()))
  match result {
    Status(code, text) => {
      assert_eq(code, 500)
      assert_eq(text.length(), @chroma-client.MAX_ERROR_BODY_BYTES)
    }
    _ => fail("expected a Status error with a truncated body")
  }
}

///|
test "an error body echoing a configured API key is redacted" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      400, "{\"error\":\"BadRequest\",\"message\":\"s3cr3t\"}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new().with_header("X-Api-Key", "s3cr3t"),
  )
  match try_catch(() => ignore(client.count_collections())) {
    Status(_, text) => assert_true(!text.contains("s3cr3t"))
    Api(error) => assert_true(!error.message.contains("s3cr3t"))
    _ => fail("expected a server error")
  }
}

///|
test "header values with CR or LF are rejected before sending" {
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.MemoryTransport::new(),
    config=@chroma-client.Config::new().with_header("x-test", "a\r\nb"),
  )
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is InvalidArgument(_))
}

///|
test "credentials over plaintext HTTP to a remote host are refused" {
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.MemoryTransport::new(),
    config=@chroma-client.Config::new(endpoint="http://example.com:8000").with_token(
      "secret",
    ),
  )
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is InvalidArgument(_))
}

///|
test "credentials with any header casing over plaintext HTTP are refused" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new(endpoint="http://example.com:8000").with_header(
      "Authorization", "Bearer secret",
    ),
  )
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
}

///|
test "API-key headers over plaintext HTTP to a remote host are refused" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new(endpoint="http://example.com:8000").with_header(
      "X-Api-Key", "s3cr3t",
    ),
  )
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
}

///|
test "URL userinfo credentials over plaintext HTTP to a remote host are refused" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new(
      endpoint="http://user:secret@example.com:8000",
    ),
  )
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
}

///|
test "credentials in a directly built Config over plaintext HTTP are refused" {
  let transport = @chroma-client.MemoryTransport::new()
  let config : @chroma-client.Config = {
    endpoint: "http://example.com:8000",
    tenant: "default_tenant",
    database: "default_database",
    headers: { "AUTHORIZATION": "Bearer secret" },
    timeout_ms: 30000,
  }
  let client = @chroma-client.ChromaClient::new(transport, config~)
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
}

///|
test "list_collections rejects a negative page" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.list_collections(limit=-1)))
  assert_true(result is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
}

///|
test "query rejects filter limit and offset instead of silently dropping them" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  for
    filter in [
      @chroma-client.Filter::new().with_limit(2),
      @chroma-client.Filter::new(offset=Some(3)),
    ] {
    let result = try_catch(() => {
      ignore(client.query_embeddings("c1", [[1.0]], filter~))
    })
    match result {
      InvalidArgument(message) => assert_true(message.contains("limit/offset"))
      _ => fail("expected InvalidArgument for a paged query")
    }
  }
  assert_eq(transport.observed().length(), 0)
}

///|
test "header names with CR or LF are rejected before sending" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new().with_header("x-evil\r\nx-injected", "1"),
  )
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
}

///|
test "credentials over an uppercase plaintext scheme are refused" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new(endpoint="HTTP://example.com:8000").with_token(
      "secret",
    ),
  )
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
  // Loopback stays usable with the same uppercase spelling.
  let loopback = @chroma-client.ChromaClient::new(
    @chroma-client.MemoryTransport::new(responses=[
      @chroma-client.Response::json(200, "2"),
    ]),
    config=@chroma-client.Config::new(endpoint="HTTP://localhost:8000").with_token(
      "secret",
    ),
  )
  assert_eq(loopback.count_collections(), 2)
}

///|
test "credentials over HTTP are refused when a loopback name is userinfo" {
  for
    endpoint in [
      "http://localhost:8000@evil.example", "http://127.0.0.1:1234@evil.example",
      "http://localhost:8000@evil.example/",
    ] {
    let transport = @chroma-client.MemoryTransport::new()
    let client = @chroma-client.ChromaClient::new(
      transport,
      config=@chroma-client.Config::new(endpoint~).with_token("secret"),
    )
    assert_true(
      try_catch(() => ignore(client.count_collections())) is InvalidArgument(_),
    )
    assert_eq(transport.observed().length(), 0)
  }
}

///|
test "IPv6 loopback and userinfo on loopback keep plaintext credentials" {
  for endpoint in ["http://[::1]:8000", "http://user:pass@localhost:8000"] {
    let transport = @chroma-client.MemoryTransport::new(responses=[
      @chroma-client.Response::json(200, "2"),
    ])
    let client = @chroma-client.ChromaClient::new(
      transport,
      config=@chroma-client.Config::new(endpoint~).with_token("secret"),
    )
    assert_eq(client.count_collections(), 2)
  }
}

///|
test "a multibyte body is measured in bytes, not characters" {
  // Below the limit as characters, above it as UTF-8 bytes. The old guard
  // counted characters, so a four-byte-per-character body slipped through.
  let body = "[" +
    "😀".repeat(@chroma-client.MAX_RESPONSE_BYTES / 4 + 1) +
    "]"
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, body),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.get("c1")))
  match result {
    Decode(message) => assert_true(message.contains("byte limit"))
    _ => fail("expected a Decode error for an oversized byte body")
  }
}

///|
test "a UUID-shaped name with the wrong variant is looked up as a name" {
  // `00000000-0000-4000-0000-000000000001` has version 4 but no v4 variant
  // nibble: it is a name and must go through GET, not straight to PUT.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      200, "{\"id\":\"real-id\",\"name\":\"00000000-0000-4000-0000-000000000001\"}",
    ),
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  client.modify_collection("00000000-0000-4000-0000-000000000001")
  let observed = transport.observed()
  assert_eq(observed.length(), 2)
  assert_eq(observed[0].verb, Get)
  assert_eq(observed[1].verb, Put)
  assert_true(observed[1].url.has_suffix("/collections/real-id"))
}

///|
test "non-finite embeddings and metadata are refused locally" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let nan = 0.0 / 0.0
  let positive_infinity = 1.0 / 0.0
  for value in [nan, positive_infinity, -positive_infinity] {
    let record = @chroma-client.Record::of_embedding("r1", [value])
    assert_true(
      try_catch(() => client.add("c1", [record])) is InvalidArgument(_),
    )
    assert_true(
      try_catch(() => ignore(client.query_embeddings("c1", [[value]])))
      is InvalidArgument(_),
    )
  }
  let bad = @chroma-client.Record::of_embedding("r1", [1.0], metadata=[
    ("score", MFloat(nan)),
  ])
  assert_true(try_catch(() => client.add("c1", [bad])) is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
}

///|
test "an error body that echoes credentials is redacted" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      502, "<html>Authorization: Bearer supersecret</html>",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let error = try_catch(() => ignore(client.count_collections()))
  match error {
    Status(_, body) => {
      assert_true(!body.contains("supersecret"))
      assert_true(body.contains("redacted"))
    }
    other => fail("expected a Status error, got " + other.to_string())
  }
}

///|
test "the error-body cap counts UTF-8 bytes" {
  let body = "😀".repeat(@chroma-client.MAX_ERROR_BODY_BYTES / 4 + 10)
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, body),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let error = try_catch(() => ignore(client.count_collections()))
  match error {
    Status(_, text) => {
      // Four bytes per character: the old character-based cap kept ~16 KiB.
      assert_true(text.length() > 0)
      assert_true(
        @utf8.encode(text).length() <= @chroma-client.MAX_ERROR_BODY_BYTES,
      )
    }
    other => fail("expected a Status error, got " + other.to_string())
  }
}

///|
test "a fractional count is a decode error, not a truncation" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "3.9"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_true(try_catch(() => ignore(client.count_collections())) is Decode(_))
}

///|
test "delete refuses an empty clause even when ids are present" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let bad = @chroma-client.Filter::new(
    where_clause=Some(@json.parse("{\"$or\":[]}")),
    ids=["r1"],
  )
  assert_true(
    try_catch(() => client.delete("c1", filter=bad)) is InvalidArgument(_),
  )
  // A conjunction with one real key survives normalization and is allowed.
  let good = @chroma-client.Filter::new(
    where_clause=Some(@json.parse("{\"$and\":[],\"b\":{\"$eq\":2}}")),
    ids=["r1"],
  )
  client.delete("c1", filter=good)
  assert_eq(transport.observed().length(), 1)
}

///|
test "delete refuses an empty $or hidden by normalization" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let bad = @chroma-client.Filter::new(
    where_clause=Some(@json.parse("{\"$or\":[],\"b\":{\"$eq\":1}}")),
    ids=["r1"],
  )
  assert_true(
    try_catch(() => client.delete("c1", filter=bad)) is InvalidArgument(_),
  )
  assert_eq(transport.observed().length(), 0)
}

///|
test "a malformed query row is a decode error, not an empty result" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[\"r1\"]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_true(
    try_catch(() => ignore(client.query_embeddings("c1", [[1.0]]))) is Decode(_),
  )
}

///|
test "wrong-typed optional cells are decode errors" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[\"r1\"],\"documents\":[42]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_true(try_catch(() => ignore(client.get("c1"))) is Decode(_))
}

///|
test "a wrong-typed top-level query column is a decode error" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":\"oops\"}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_true(
    try_catch(() => ignore(client.query_embeddings("c1", [[1.0]]))) is Decode(_),
  )
}

///|
test "a wrong-typed embedding cell is a decode error" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      200, "{\"ids\":[[\"a\"]],\"embeddings\":[[\"bad\"]]}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_true(
    try_catch(() => {
      ignore(
        client.query_embeddings(
          "c1",
          [[1.0]],
          include_fields=@chroma-client.Include::all(),
        ),
      )
    })
    is Decode(_),
  )
}

///|
test "a 2xx with a corrupt body still counts the chunk as stored" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
    @chroma-client.Response::json(200, "not json"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let records = [
    @chroma-client.Record::of_embedding("r1", [1.0]),
    @chroma-client.Record::of_embedding("r2", [2.0]),
  ]
  let failure = try_catch(() => {
    client.add(
      "c1",
      records,
      options=@chroma-client.WriteOptions::new(max_batch_size=1),
    )
  })
  match failure {
    PartialFailure(partial) => {
      // Both chunks were accepted by the server; only the second response was
      // corrupt. The count must reflect what landed, not what parsed.
      assert_eq(partial.sent, 2)
      assert_true(partial.cause is Decode(_))
    }
    other => fail("expected a PartialFailure, got " + other.to_string())
  }
}

///|
test "a PartialFailure raised by a composed transport is not flattened" {
  let client = @chroma-client.ChromaClient::new(PartialTransport::new())
  let error = try_catch(() => ignore(client.get("c1")))
  match error {
    PartialFailure(partial) => {
      assert_eq(partial.sent, 3)
      assert_true(partial.cause is Api(_))
    }
    other =>
      fail("expected the partial failure to survive, got " + other.to_string())
  }
}

///|
struct PartialTransport {}

///|
fn PartialTransport::new() -> PartialTransport {
  PartialTransport::{ }
}

///|
impl @chroma-client.Transport for PartialTransport with fn send(self, _) {
  ignore(self)
  let failure : @chroma-client.PartialFailure = {
    sent: 3,
    cause: @chroma-client.api_error(503, "{\"error\":\"Unavailable\"}"),
  }
  raise @chroma-client.ChromaError::PartialFailure(failure)
}
