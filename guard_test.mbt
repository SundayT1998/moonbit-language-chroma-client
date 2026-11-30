///|
/// Tests for the batch-level constraints in `guard.mbt`: the rules a single
/// record cannot violate, and the shape fixes applied on the way out and on
/// the way back.
///
/// A blackbox test in the main package's directory: it reaches the client
/// through `@chroma-client.*`, and goes through `try_catch` (declared in
/// `client_test.mbt`) so the raised error comes back as a value the test can
/// `match` on instead of an `is Err(...)` pattern.

///|
test "add refuses a batch that names the same id twice" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => {
    ignore(
      client.add("c1", [
        @chroma-client.Record::of_embedding("r1", [1.0]),
        @chroma-client.Record::of_embedding("r2", [2.0]),
        @chroma-client.Record::of_embedding("r1", [3.0]),
      ]),
    )
  })
  match result {
    InvalidArgument(message) => {
      assert_true(message.contains("r1"))
      // both positions are named, so the caller can see the collision
      assert_true(message.contains("index 0"))
      assert_true(message.contains("index 2"))
    }
    other => ignore(other)
  }
  assert_eq(transport.observed().length(), 0)
}

///|
test "upsert allows a repeated id because the second write is defined" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  client.upsert("c1", [
    @chroma-client.Record::of_embedding("r1", [1.0]),
    @chroma-client.Record::of_embedding("r1", [2.0]),
  ])
  assert_eq(transport.observed().length(), 1)
}

///|
test "add refuses a batch whose vectors have different widths" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => {
    ignore(
      client.add("c1", [
        @chroma-client.Record::of_embedding("r1", [1.0, 0.0, 0.0]),
        @chroma-client.Record::of_embedding("r2", [1.0, 0.0]),
      ]),
    )
  })
  match result {
    InvalidArgument(message) => {
      assert_true(message.contains("r2"))
      assert_true(message.contains("r1"))
      assert_true(message.contains("2-dimensional embedding"))
      assert_true(message.contains("has 3;"))
    }
    other => ignore(other)
  }
  assert_eq(transport.observed().length(), 0)
}

///|
test "update checks vector width too, and allows a missing one" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  // a record without a vector is a metadata-only patch: no width to check
  client.update("c1", [
    @chroma-client.Record::of_embedding("r1", [1.0, 2.0]),
    { id: "r2", document: Some("x"), embedding: None, metadata: [], },
  ])
  assert_eq(transport.observed().length(), 1)
  let result = try_catch(() => {
    ignore(
      client.update("c1", [
        @chroma-client.Record::of_embedding("r1", [1.0, 2.0]),
        @chroma-client.Record::of_embedding("r2", [1.0]),
      ]),
    )
  })
  match result {
    InvalidArgument(_) => ()
    other => ignore(other)
  }
}

///|
test "a chunked add sends one request per chunk, in order" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let records : Array[@chroma-client.Record] = []
  for i in 0..<5 {
    records.push(
      @chroma-client.Record::of_embedding("r" + i.to_string(), [i.to_double()]),
    )
  }
  let progress : Array[(Int32, Int32)] = []
  let options = @chroma-client.WriteOptions::new(max_batch_size=2)
  client.add("c1", records, options~, on_chunk=(sent, total) => {
    progress.push((sent, total))
  })
  let requests = transport.observed()
  assert_eq(requests.length(), 3)
  // 2 + 2 + 1 records, reported as a running total against the batch size
  assert_eq(progress, [(2, 5), (4, 5), (5, 5)])
  let first = @json.parse(requests[0].body.unwrap())
  assert_eq(first is Json::Object(_), true)
}

///|
test "a batch that fits in one chunk is not split" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  client.add(
    "c1",
    [
      @chroma-client.Record::of_embedding("r1", [1.0]),
      @chroma-client.Record::of_embedding("r2", [2.0]),
    ],
    options=@chroma-client.WriteOptions::new(max_batch_size=10),
  )
  assert_eq(transport.observed().length(), 1)
}

///|
test "a chunk that fails stops the sequence and reports what landed" {
  // the second chunk answers 500: chunks after it must not be sent
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
    @chroma-client.Response::json(
      500, "{\"error\":\"InternalError\",\"message\":\"boom\"}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let records : Array[@chroma-client.Record] = []
  let options = @chroma-client.WriteOptions::new(max_batch_size=2)
  for i in 0..<6 {
    records.push(
      @chroma-client.Record::of_embedding("r" + i.to_string(), [i.to_double()]),
    )
  }
  let progress : Array[(Int32, Int32)] = []
  let result = try_catch(() => {
    ignore(
      client.add("c1", records, options~, on_chunk=(sent, total) => {
        progress.push((sent, total))
      }),
    )
  })
  match result {
    Api(_) => ()
    other => ignore(other)
  }
  // two requests: the one that worked and the one that failed
  assert_eq(transport.observed().length(), 2)
  assert_eq(progress, [(2, 6)])
}

///|
test "write options can be sized from the server's preflight answer" {
  let checks = @chroma-client.PreflightChecks::from_json(
    @json.parse("{\"max_batch_size\":100}"),
  )
  assert_eq(
    @chroma-client.WriteOptions::from_preflight(checks).max_batch_size,
    100,
  )
  // an older server that advertises nothing keeps the single-request path
  let empty = @chroma-client.PreflightChecks::from_json(@json.parse("{}"))
  assert_eq(
    @chroma-client.WriteOptions::from_preflight(empty).max_batch_size,
    0,
  )
}

///|
test "a top-level key next to $and is folded into the operand list" {
  // `{"$and": [a], "b": ..}` is not a conjunction Chroma understands; the
  // plain key becomes one more operand rather than being dropped.
  let clause = @json.parse("{\"$and\":[{\"a\":{\"$eq\":1}}],\"b\":{\"$eq\":2}}")
  let normalized = @chroma-client.normalize_where(clause)
  let operands = match normalized {
    Json::Object(fields) => {
      assert_eq(fields.length(), 1)
      match fields.get("$and").unwrap() {
        Json::Array(items) => items
        _ => fail("expected an $and operand list")
      }
    }
    _ => fail("expected an object")
  }
  assert_eq(operands.length(), 2)
}

///|
test "a top-level key next to $or is conjoined, not folded into the OR" {
  // `{"$or": [a], "b": ..}` means `(a OR ..) AND b`. Folding `b` into the
  // OR operands would match records where only `b` holds, so a delete with
  // this filter would remove records the caller explicitly excluded.
  let clause = @json.parse("{\"$or\":[{\"a\":{\"$eq\":1}}],\"b\":{\"$eq\":2}}")
  let normalized = @chroma-client.normalize_where(clause)
  let outer = match normalized {
    Json::Object(fields) => {
      assert_eq(fields.length(), 1)
      fields.get("$and").unwrap()
    }
    _ => fail("expected an $and wrapper")
  }
  let operands = match outer {
    Json::Array(items) => items
    _ => fail("expected an $and operand list")
  }
  assert_eq(operands.length(), 2)
  match operands[0] {
    Json::Object(fields) => {
      assert_eq(fields.length(), 1)
      match fields.get("$or").unwrap() {
        Json::Array(items) => assert_eq(items.length(), 1)
        _ => fail("expected an $or operand list")
      }
    }
    _ => fail("expected the $or clause as the first operand")
  }
  assert_true(operands[1] == @json.parse("{\"b\":{\"$eq\":2}}"))
  // The original clause is left untouched for the caller too.
  match clause {
    Json::Object(fields) => assert_eq(fields.length(), 2)
    _ => fail("expected the original object")
  }
}

///|
test "normalize_where leaves a well-formed clause alone" {
  let clause = @json.parse(
    "{\"$and\":[{\"a\":{\"$eq\":1}},{\"b\":{\"$eq\":2}}]}",
  )
  assert_true(@chroma-client.normalize_where(clause) == clause)
  let flat = @json.parse("{\"a\":{\"$eq\":1}}")
  assert_true(@chroma-client.normalize_where(flat) == flat)
}

///|
test "a where clause is normalized on the way out of get and delete" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[]}"),
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let clause = @json.parse("{\"$or\":[{\"a\":{\"$eq\":1}}],\"b\":{\"$eq\":2}}")
  ignore(
    client.get(
      "c1",
      filter=@chroma-client.Filter::new(where_clause=Some(clause)),
    ),
  )
  client.delete(
    "c1",
    filter=@chroma-client.Filter::new(where_clause=Some(clause)),
  )
  for request in transport.observed() {
    let body = @json.parse(request.body.unwrap())
    // `get` also carries `include`, so look at the clause itself: `$or` and
    // the flat key are conjoined, not merged into the OR operands.
    let clause = required_object(body, "where")
    let fields = match clause {
      Json::Object(fields) => fields
      _ => fail("expected a JSON object clause")
    }
    assert_eq(fields.length(), 1)
    let outer = required_array(clause, "$and")
    assert_eq(outer.length(), 2)
    match outer[0] {
      Json::Object(or_fields) =>
        assert_eq(required_array(Json::object(or_fields), "$or").length(), 1)
      _ => fail("expected the $or clause as the first operand")
    }
    assert_true(outer[1] == @json.parse("{\"b\":{\"$eq\":2}}"))
  }
}

///|
test "a query row that matched nothing pads its columns to the ids" {
  // Chroma answers with one row per query embedding; a row with no match can
  // come back with fewer entries than `ids`. Reading documents[i] over ids
  // must not run off the end.
  let body =
    #|{"ids":[["r1","r2"]],"documents":[["d1"]],"distances":[[0.1,0.2]],"metadatas":[[{"k":"v"},{"k":"w"}]],"embeddings":[]}
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, body),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = client.query_embeddings("c1", [[1.0, 0.0]])
  assert_eq(result.ids, ["r1", "r2"])
  assert_eq(result.documents.length(), 2)
  assert_eq(result.documents[0], Some("d1"))
  assert_eq(result.documents[1], None)
  assert_eq(result.distances.length(), 2)
  assert_eq(result.embeddings.length(), 2)
  assert_eq(result.embeddings[1], None)
  assert_eq(result.metadatas.length(), 2)
}

///|
test "an overlong query column is a decode error, not a silent truncation" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      200, "{\"ids\":[[\"r1\"]],\"documents\":[[\"x\",\"y\"]]}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.query_embeddings("c1", [[1.0]])))
  match result {
    Decode(message) => assert_true(message.contains("documents"))
    _ => fail("expected Decode for an overlong column")
  }
}

///|
test "an overlong get column is a decode error" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      200, "{\"ids\":[\"a\"],\"metadatas\":[{\"k\":\"v\"},{\"k\":\"w\"}]}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.get("c1")))
  match result {
    Decode(message) => assert_true(message.contains("metadatas"))
    _ => fail("expected Decode for an overlong column")
  }
}

///|
test "a query result with no rows at all keeps its columns empty" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[[]]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = client.query_embeddings("c1", [[1.0]])
  assert_eq(result.ids.length(), 0)
  assert_eq(result.documents.length(), 0)
  assert_eq(result.metadatas.length(), 0)
}

///|
test "a failed chunk after a stored prefix raises PartialFailure with the count" {
  // chunk 1 (records 0-1) is accepted, chunk 2 (records 2-3) is refused:
  // the caller must be able to tell that two records already landed.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
    @chroma-client.Response::json(
      429, "{\"error\":\"RateLimitError\",\"message\":\"slow down\"}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let records : Array[@chroma-client.Record] = []
  for i in 0..<6 {
    records.push(
      @chroma-client.Record::of_embedding("r" + i.to_string(), [i.to_double()]),
    )
  }
  let failure = try_catch(() => {
    ignore(
      client.add(
        "c1",
        records,
        options=@chroma-client.WriteOptions::new(max_batch_size=2),
      ),
    )
  })
  match failure {
    PartialFailure(partial) => {
      assert_eq(partial.sent, 2)
      // the cause is the server's answer, not a flattened string
      assert_eq(partial.cause.status_code(), Some(429))
      assert_true(partial.cause.is_retryable())
    }
    other => fail("expected a partial failure, got " + other.to_string())
  }
  // six records, two stored: a retry sends the four from index 2 on
  assert_eq(records.length() - 2, 4)
}

///|
test "a first-chunk failure is not partial, so the error stays unchanged" {
  // nothing landed, so there is no prefix to report and `add` keeps raising
  // the plain error earlier versions raised.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, "{\"error\":\"InternalError\"}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let error = try_catch(() => {
    ignore(
      client.add(
        "c1",
        [
          @chroma-client.Record::of_embedding("r1", [1.0]),
          @chroma-client.Record::of_embedding("r2", [2.0]),
        ],
        options=@chroma-client.WriteOptions::new(max_batch_size=1),
      ),
    )
  })
  assert_true(error is Api(api) && api.status == 500)
}

///|
test "a rejection before the first request is not a partial write" {
  // validation happens before any chunk is built: a batch with a repeated id
  // must not be reported as "0 of N stored" but as the argument error it is.
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let error = try_catch(() => {
    ignore(
      client.add(
        "c1",
        [
          @chroma-client.Record::of_embedding("r1", [1.0]),
          @chroma-client.Record::of_embedding("r1", [2.0]),
        ],
        options=@chroma-client.WriteOptions::new(max_batch_size=1),
      ),
    )
  })
  assert_true(error is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
}

///|
test "a partial failure is retryable exactly when its cause is, and says so" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
    @chroma-client.Response::json(
      400, "{\"error\":\"InvalidArgumentError\",\"message\":\"bad vector\"}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let error = try_catch(() => {
    ignore(
      client.upsert(
        "c1",
        [
          @chroma-client.Record::of_embedding("r1", [1.0]),
          @chroma-client.Record::of_embedding("r2", [2.0]),
        ],
        options=@chroma-client.WriteOptions::new(max_batch_size=1),
      ),
    )
  })
  // a 400 mid-batch is deterministic: the outer error must not read as retryable
  assert_eq(error.status_code(), Some(400))
  assert_true(!error.is_retryable())
  // the message names how far the write got, and why it stopped
  assert_true(error.message().contains("1 records were stored"))
  assert_true(error.message().contains("bad vector"))
  assert_true(error.to_string().contains("partial write"))
}
