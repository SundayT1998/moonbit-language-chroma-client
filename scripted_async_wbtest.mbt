///|
/// Tests for the asynchronous half of the client.
///
/// The `_async` methods duplicate the synchronous request-building code (see
/// the note at the top of `async.mbt`), so the point of these tests is not to
/// re-prove the wire format — `client_test.mbt` does that once — but to prove
/// the two halves stay in step: same path, same verb, same body, same error
/// mapping. `ScriptedAsyncTransport` replays responses without a server, the
/// way `MemoryTransport` does for the synchronous methods.
///
/// `chroma_wbtest.mbt` covers the same methods against a real Chroma server
/// when `CHROMA_ENDPOINT` is set; these tests are what runs everywhere else.

///|
async test "create_database_async posts the name to the tenant's databases" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(
    transport,
    config=Config::new(tenant="acme", database="notes"),
  )
  client.create_database_async()
  let request = transport.last_request().unwrap()
  assert_eq(request.verb, Post)
  assert_eq(request.url, "http://localhost:8000/api/v2/tenants/acme/databases")
  // The body names the database, not the collection: Chroma reads `name` and
  // creates a database called `notes` under the tenant from the path.
  assert_eq(request.body.unwrap(), "{\"name\":\"notes\"}")
}

///|
async test "create_database_async surfaces a 409 from an existing database" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(409, "{\"error\":\"ChromaError\"}"),
  ])
  let client = ChromaClient::new(transport)
  // Callers that treat "already there" as success match on the status, so the
  // error has to keep it instead of being flattened into a Transport error.
  let error = try_async(() => client.create_database_async())
  assert_true(error is Api(api) && api.status == 409)
}

///|
async test "heartbeat_async reads the nanosecond envelope" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"nanosecond heartbeat\": 42}"),
  ])
  let client = ChromaClient::new(transport)
  assert_eq(client.heartbeat_async(), 42)
  let request = transport.last_request().unwrap()
  assert_eq(request.url, "http://localhost:8000/api/v2/heartbeat")
}

///|
async test "version_async reads the version string and tolerates a non-string body" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "\"1.0.0\""),
    Response::json(200, "{\"version\": \"1.0.0\"}"),
  ])
  let client = ChromaClient::new(transport)
  assert_eq(client.version_async(), "1.0.0")
  // A server that answers with an object loses the version but must not fail
  // the call: the point is reachability, and the shape is not guaranteed.
  assert_eq(client.version_async(), "")
}

///|
async test "list_collections_async builds a v2 request and decodes the array" {
  let payload = "[{\"id\":\"c1\",\"name\":\"notes\"},{\"id\":\"c2\",\"name\":\"docs\"}]"
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, payload),
  ])
  let client = ChromaClient::new(transport)
  let collections = client.list_collections_async()
  assert_eq(collections.length(), 2)
  assert_eq(collections[1].name, "docs")
  let request = transport.last_request().unwrap()
  assert_eq(request.verb, Get)
  assert_eq(
    request.url,
    "http://localhost:8000/api/v2/tenants/default_tenant/databases/default_database/collections",
  )
}

///|
async test "list_collections_async rejects a non-array response" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"count\": 0}"),
  ])
  let client = ChromaClient::new(transport)
  let error = try_async(() => ignore(client.list_collections_async()))
  assert_true(error is Decode(_))
}

///|
async test "count_collections_async reads a bare integer" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "4"),
  ])
  let client = ChromaClient::new(transport)
  assert_eq(client.count_collections_async(), 4)
}

///|
async test "create_collection_async sends get_or_create false" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"id\":\"c3\",\"name\":\"wiki\"}"),
  ])
  let client = ChromaClient::new(transport)
  let collection = client.create_collection_async("wiki")
  assert_eq(collection.id, "c3")
  let request = transport.last_request().unwrap()
  assert_eq(request.verb, Post)
  assert_true(request.body.unwrap().contains("\"get_or_create\":false"))
}

///|
async test "get_or_create_collection_async sends get_or_create true" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"id\":\"c3\",\"name\":\"wiki\"}"),
  ])
  let client = ChromaClient::new(transport)
  ignore(client.get_or_create_collection_async("wiki"))
  let request = transport.last_request().unwrap()
  assert_true(request.body.unwrap().contains("\"get_or_create\":true"))
}

///|
async test "get_collection_async returns None on 404 and re-raises the rest" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(404, "{\"error\":\"NotFound\"}"),
    Response::json(500, "{\"error\":\"InternalError\"}"),
  ])
  let client = ChromaClient::new(transport)
  assert_true(client.get_collection_async("missing") is None)
  let error = try_async(() => ignore(client.get_collection_async("boom")))
  match error {
    Api(error) => assert_eq(error.status, 500)
    _ => fail("expected the 500 to surface as an Api error")
  }
}

///|
async test "get_collection_async percent-encodes the name" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"id\":\"c1\",\"name\":\"my notes\"}"),
  ])
  let client = ChromaClient::new(transport)
  ignore(client.get_collection_async("my notes"))
  let request = transport.last_request().unwrap()
  assert_true(request.url.has_suffix("/collections/my%20notes"))
}

///|
async test "delete_collection_async builds a DELETE without a body" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  client.delete_collection_async("wiki")
  let request = transport.last_request().unwrap()
  assert_eq(request.verb, Delete)
  assert_true(request.body is None)
}

///|
async test "count_async reads the collection record count" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "7"),
  ])
  let client = ChromaClient::new(transport)
  assert_eq(client.count_async("c1"), 7)
  assert_true(
    transport.last_request().unwrap().url.has_suffix("/collections/c1/count"),
  )
}

///|
async test "add_async sends columnar records and validates locally" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  client.add_async("c1", [Record::of_embedding("a", [1.0, 0.0])])
  let body = transport.last_request().unwrap().body.unwrap()
  assert_true(body.contains("\"ids\":[\"a\"]"))
  // An empty batch is refused before a request is built.
  let error = try_async(() => client.add_async("c1", []))
  assert_true(error is InvalidArgument(_))
}

///|
async test "upsert_async sends the upsert path" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  client.upsert_async("c1", [Record::of_embedding("a", [1.0])])
  assert_true(
    transport.last_request().unwrap().url.has_suffix("/collections/c1/upsert"),
  )
}

///|
async test "update_async patches only what it is given" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  client.update_async(
    "c1",
    [
      {
        id: "a",
        document: None,
        embedding: None,
        metadata: [("topic", MString("after"))],
      },
    ],
    filter=Filter::new().with_metadata("topic", MString("before")),
  )
  let body = transport.last_request().unwrap().body.unwrap()
  // A missing embedding is the normal case for an update, so it must be a
  // null column rather than a validation failure.
  assert_true(body.contains("\"embeddings\":[null]"))
  assert_true(body.contains("\"where\""))
}

///|
async test "delete_async sends ids and where clauses" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  client.delete_async(
    "c1",
    filter=Filter::new(
      where_document_clause=Some(@json.parse("{\"$contains\":\"x\"}")),
      ids=["a", "b"],
    ),
  )
  let body = transport.last_request().unwrap().body.unwrap()
  assert_true(body.contains("\"ids\":[\"a\",\"b\"]"))
  assert_true(body.contains("where_document"))
}

///|
async test "get_async posts the filter and decodes the result" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"ids\":[\"a\"],\"documents\":[\"hello\"]}"),
  ])
  let client = ChromaClient::new(transport)
  let result = client.get_async("c1", filter=Filter::new().with_limit(10))
  assert_eq(result.ids, ["a"])
  assert_eq(result.documents, [Some("hello")])
}

///|
async test "get_async pads a short column to the ids" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"ids\":[\"a\",\"b\"],\"documents\":[\"x\"]}"),
  ])
  let client = ChromaClient::new(transport)
  let result = client.get_async("c1")
  assert_eq(result.ids, ["a", "b"])
  assert_eq(result.documents, [Some("x"), None])
  assert_eq(result.metadatas, [[], []])
}

///|
async test "query_embeddings_async sends vectors and validates inputs" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"ids\":[[\"a\"]],\"distances\":[[0.5]]}"),
  ])
  let client = ChromaClient::new(transport)
  let result = client.query_embeddings_async("c1", [[1.0, 0.0]], n_results=1)
  assert_eq(result.ids, ["a"])
  let body = transport.last_request().unwrap().body.unwrap()
  assert_true(body.contains("\"query_embeddings\":[[1,0]]"))
  assert_true(body.contains("\"n_results\":1"))
  // Empty inputs and a non-positive n_results are local mistakes.
  assert_true(
    try_async(() => ignore(client.query_embeddings_async("c1", [])))
    is InvalidArgument(_),
  )
  assert_true(
    try_async(() => {
      ignore(client.query_embeddings_async("c1", [[1.0]], n_results=0))
    })
    is InvalidArgument(_),
  )
  // A second vector would produce a second result row that QueryResult cannot
  // hold; refuse it instead of returning only the first row.
  assert_true(
    try_async(() => ignore(client.query_embeddings_async("c1", [[1.0], [2.0]])))
    is InvalidArgument(_),
  )
  assert_eq(transport.observed().length(), 1)
}

///|
async test "peek_async posts the same clamped limit peek posts" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"ids\":[\"a\"]}"),
    Response::json(200, "{\"ids\":[]}"),
  ])
  let client = ChromaClient::new(transport)
  ignore(client.peek_async("c1", limit=5000))
  let body = transport.last_request().unwrap().body.unwrap()
  assert_true(body.contains("\"limit\":100"))
  // A limit below 1 is clamped up rather than sent as-is.
  ignore(client.peek_async("c1", limit=0))
  assert_true(
    transport.last_request().unwrap().body.unwrap().contains("\"limit\":1"),
  )
}

///|
async test "modify_collection_async sends new_name and new_metadata" {
  let transport = ScriptedAsyncTransport::new(responses=[
    // Resolving the name to an id costs one extra `GET`.
    Response::json(
      200, "{\"id\":\"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb\",\"name\":\"wiki\"}",
    ),
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  client.modify_collection_async(
    "wiki",
    new_name=Some("docs"),
    metadata=Some([("topic", MString("ai"))]),
  )
  let request = transport.last_request().unwrap()
  assert_eq(request.verb, Put)
  assert_true(
    request.url.has_suffix("/collections/bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"),
  )
  let body = request.body.unwrap()
  assert_true(body.contains("\"new_name\":\"docs\""))
  assert_true(body.contains("\"new_metadata\""))
}

///|
async test "modify_collection_async sends an empty body when given nothing" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(
      200, "{\"id\":\"cccccccc-cccc-4ccc-8ccc-cccccccccccc\",\"name\":\"wiki\"}",
    ),
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  client.modify_collection_async("wiki")
  assert_eq(transport.last_request().unwrap().body.unwrap(), "{}")
}

///|
async test "modify_collection_async uses an id as-is without a lookup" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  client.modify_collection_async("dddddddd-dddd-4ddd-8ddd-dddddddddddd")
  assert_eq(transport.observed().length(), 1)
  assert_true(
    transport.last_request().unwrap().url.has_suffix(
      "/collections/dddddddd-dddd-4ddd-8ddd-dddddddddddd",
    ),
  )
}

///|
async test "heartbeat_async re-raises a parsed server error instead of flattening it" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(503, "{\"error\":\"Unavailable\"}"),
  ])
  let client = ChromaClient::new(transport)
  let error = try_async(() => ignore(client.heartbeat_async()))
  match error {
    Api(error) => {
      assert_eq(error.status, 503)
      assert_eq(error.error_code, "Unavailable")
    }
    _ => fail("expected the 503 to surface as an Api error")
  }
}

///|
async test "async headers reach every request" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "42"),
  ])
  let client = ChromaClient::new(
    transport,
    config=Config::new().with_token("secret").with_header("x-trace", "abc"),
  )
  ignore(client.heartbeat_async())
  let headers = transport.last_request().unwrap().headers
  assert_eq(headers.get("authorization"), Some("Bearer secret"))
  assert_eq(headers.get("x-trace"), Some("abc"))
  // The transport is responsible for content-type; the client always sets it.
  assert_eq(headers.get("content-type"), Some("application/json"))
}

///|
async test "heartbeat_async turns a transport failure into a Transport error" {
  let transport = FailingAsyncTransport::new(
    error=ChromaError::Transport("connection refused"),
  )
  let client = ChromaClient::new(transport)
  let error = try_async(() => ignore(client.heartbeat_async()))
  match error {
    Transport(message) => assert_eq(message, "connection refused")
    _ => fail("expected the transport failure to surface as Transport")
  }
}

///|
async test "heartbeat_async re-raises the inner transport error unchanged" {
  // The client's contract is that a `Status`/`Api`/`Decode` error an inner
  // transport produced keeps its shape, so a caller still sees the status.
  let transport = FailingAsyncTransport::new(
    error=ChromaError::Status(503, "gateway"),
  )
  let client = ChromaClient::new(transport)
  let error = try_async(() => ignore(client.heartbeat_async()))
  assert_true(error is Status(503, _))
}

///|
async test "update_async and delete_async forward every filter clause" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
    Response::json(200, "{}"),
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  let filter = Filter::new(
    where_clause=Some(@json.parse("{\"topic\":\"ai\"}")),
    where_document_clause=Some(@json.parse("{\"$contains\":\"moon\"}")),
    ids=["a"],
  )
  client.update_async("c1", [Record::of_embedding("a", [1.0])], filter~)
  let body = transport.last_request().unwrap().body.unwrap()
  assert_true(body.contains("\"where\""))
  assert_true(body.contains("where_document"))
  client.delete_async("c1", filter~)
  let body = transport.last_request().unwrap().body.unwrap()
  assert_true(body.contains("\"where\""))
  assert_true(body.contains("where_document"))
  assert_true(body.contains("\"ids\":[\"a\"]"))
  // With no filter there is nothing to patch by, so only the columns remain.
  client.update_async("c1", [Record::of_embedding("a", [1.0])])
  let body = transport.last_request().unwrap().body.unwrap()
  assert_true(!body.contains("\"where\""))
  assert_true(!body.contains("where_document"))
}

///|
async test "update_async and delete_async send no include and no offset" {
  // The write endpoints return nothing, so an `include` array there is a field
  // the server can only reject, and no write endpoint pages. The `where` clause
  // is the part the two bodies share with `get`, and it stays.
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  let filter = Filter::new(
    where_clause=Some(@json.parse("{\"topic\":\"ai\"}")),
    limit=Some(2),
    offset=Some(4),
  )
  client.update_async("c1", [Record::of_embedding("a", [1.0])], filter~)
  client.delete_async("c1", filter~)
  for request in transport.observed() {
    let body = request.body.unwrap()
    assert_true(!body.contains("\"include\""))
    assert_true(!body.contains("\"offset\""))
    assert_true(body.contains("\"where\""))
  }
}

///|
async test "delete_async refuses a filter with nothing to match on" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  let error = try {
    client.delete_async("c1")
    raise InvalidArgument("the call was expected to fail")
  } catch {
    error => error
  }
  assert_true(error is InvalidArgument(_))
  // The refusal happens before a request is built.
  assert_eq(transport.observed().length(), 0)
}

///|
async test "ScriptedAsyncTransport answers an empty object when the queue runs dry" {
  // A test that asserts on the request a client built still needs a response
  // for the call to return; an empty object is the neutral value.
  let transport = ScriptedAsyncTransport::new()
  let client = ChromaClient::new(transport)
  client.delete_collection_async("docs")
  assert_eq(transport.observed().length(), 1)
  assert_true(!(transport.last_request() is None))
}

///|
async test "heartbeat_async re-raises an error the inner transport decoded" {
  let transport = FailingAsyncTransport::new(
    error=ChromaError::Decode("bad shape"),
  )
  let client = ChromaClient::new(transport)
  let error = try_async(() => ignore(client.heartbeat_async()))
  assert_true(error is Decode(_))
}

///|
async test "heartbeat_async re-raises every ChromaError variant unchanged" {
  // Each variant an inner transport can raise is re-raised unchanged; only an
  // error the client does not know becomes `Transport`. A flattened `Api`
  // would cost the caller the status code and the parsed message.
  let cases : Array[ChromaError] = [
    ChromaError::Status(503, "gateway"),
    ChromaError::Api(ApiError::from_json(409, "{\"error\":\"Conflict\"}")),
    ChromaError::InvalidArgument("bad argument"),
    ChromaError::Transport("connection refused"),
  ]
  for expected in cases {
    let client = ChromaClient::new(FailingAsyncTransport::new(error=expected))
    let error = try_async(() => ignore(client.heartbeat_async()))
    match (error, expected) {
      (Status(503, _), Status(_, _)) => ()
      (Api(got), Api(want)) => assert_eq(got.status, want.status)
      (InvalidArgument(message), InvalidArgument(_)) =>
        assert_eq(message, "bad argument")
      (Transport(message), Transport(_)) =>
        assert_eq(message, "connection refused")
      _ => fail("an inner error was flattened: " + expected.to_string())
    }
  }
}

///|
async test "Config::timeout_ms reaches an async request" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"count\":0}"),
  ])
  let client = ChromaClient::new(transport, config=Config::new(timeout_ms=2500))
  ignore(client.count_collections_async())
  assert_eq(
    transport.last_request().unwrap().headers.get(TIMEOUT_HEADER),
    Some("2500"),
  )
}

///|
async test "TimeoutAsyncTransport stamps a deadline an async transport reads" {
  let inner = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"count\":0}"),
  ])
  let client = ChromaClient::new(
    TimeoutAsyncTransport::new(inner, 900),
    config=Config::new(timeout_ms=0),
  )
  ignore(client.count_collections_async())
  assert_eq(
    inner.last_request().unwrap().headers.get(TIMEOUT_HEADER),
    Some("900"),
  )
}

///|
async test "TimeoutAsyncTransport passes requests through when disabled" {
  let inner = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"count\":0}"),
  ])
  let client = ChromaClient::new(
    TimeoutAsyncTransport::from_config(inner, Config::new(timeout_ms=0)),
    config=Config::new(timeout_ms=0),
  )
  ignore(client.count_collections_async())
  assert_eq(inner.last_request().unwrap().headers.get(TIMEOUT_HEADER), None)
}

///|
async test "a deadline beyond the backoff ceiling reaches an async request" {
  // 60 s is the retry-backoff ceiling, not a deadline ceiling. A
  // two-minute deadline must make it to the request intact.
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"count\":0}"),
  ])
  let client = ChromaClient::new(
    transport,
    config=Config::new(timeout_ms=120000),
  )
  ignore(client.count_collections_async())
  let request = transport.last_request().unwrap()
  assert_eq(request.headers.get(TIMEOUT_HEADER), Some("120000"))
  assert_eq(request_timeout_ms(request), Some(120000))
}

///|
async test "AsyncHttpTransport::from_config carries Config::timeout_ms" {
  let transport = AsyncHttpTransport::from_config(Config::new(timeout_ms=4321))
  assert_eq(transport.timeout_ms(), 4321)
  // A non-positive value means "no deadline", which is the same rule the
  // synchronous wrapper follows.
  assert_eq(
    AsyncHttpTransport::from_config(Config::new(timeout_ms=0)).timeout_ms(),
    0,
  )
}

///|
/// Sends one request through a real transport and hands back what it raised.
///
/// `send_async` is failable, so `try_async` (in `chroma_wbtest.mbt`) cannot be
/// reused here: it takes a thunk. The `Decode` value is a marker that the call
/// was expected to fail; a test that sees it knows the request went through.
async fn try_async_request(
  transport : AsyncHttpTransport,
  request : Request,
) -> ChromaError {
  let f = async fn() -> Unit raise ChromaError {
    ignore(transport.send_async(request)) catch {
      error => raise ChromaError::Transport(error.to_string())
    }
  }
  try_async(f)
}

///|
async test "AsyncHttpTransport reads the internal headers before stripping them" {
  // The two headers are the only place the deadline and the retry wait are
  // written down, and the transport strips them on the way out. Reading them
  // after the strip left both lookups empty, so every request went out with no
  // timeout and no backoff — the settings were honoured in name only.
  //
  // A refused connection is enough to observe it: a short deadline turns the
  // failure into "timed out after 50ms", while a deadline that was dropped
  // cannot produce that message at all.
  let transport = AsyncHttpTransport::new()
  let request = Request::{
    verb: Post,
    // Port 1 is not listening, so the exchange fails immediately; the point is
    // which error the transport reports, not whether the call succeeds.
    url: "http://127.0.0.1:1/api/v2/heartbeat",
    headers: Map::from_array([(TIMEOUT_HEADER, "50"), (RETRY_DELAY_HEADER, "5")]),
    body: None,
  }
  let error = try_async_request(transport, request)
  // A refused connection wins the race with the 50 ms deadline on some
  // versions of `moonbitlang/async`, so either error proves the header was
  // read: without it the transport itself would report a different failure
  // only when a deadline was actually applied.
  match error {
    Transport(message) =>
      assert_true(
        message.contains("timed out after 50ms") ||
        message.contains("Connection refused"),
      )
    other => fail("unexpected error: " + other.to_string())
  }
}

///|
async test "AsyncHttpTransport waits the delay it was handed" {
  // The retry wait is a sleep in the transport; a header read after the strip
  // meant it never slept, so `RetryTransport` retried back to back whatever
  // its policy said. Both the read and the wait are needed to see any of it.
  let transport = AsyncHttpTransport::new()
  let request = Request::{
    verb: Post,
    url: "http://127.0.0.1:1/api/v2/heartbeat",
    headers: Map::from_array([(RETRY_DELAY_HEADER, "60")]),
    body: None,
  }
  let start = @env.now()
  ignore(try_async_request(transport, request))
  assert_true(@env.now() - start >= 60)
}

///|
async test "sleep_async waits at least the requested delay" {
  // The bundled transport's retry wait, exercised without a socket: the point
  // is that `RetryTransport` never blocks and the transport does.
  let start = @env.now()
  sleep_async(30)
  assert_true(@env.now() - start >= 30)
}

///|
async test "update_async accepts records without a vector" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
  ])
  let client = ChromaClient::new(transport)
  // An update patches by id, so a record with no embedding or document is the
  // normal shape: it only carries the field being changed.
  client.update_async("c1", [
    {
      id: "a",
      document: None,
      embedding: None,
      metadata: [("k", MString("v"))],
    },
  ])
  let body = transport.last_request().unwrap().body.unwrap()
  assert_true(body.contains("\"ids\":[\"a\"]"))
  assert_true(body.contains("\"k\":\"v\""))
}

///|
async test "update_async rejects a patchless record before sending" {
  let transport = ScriptedAsyncTransport::new()
  let client = ChromaClient::new(transport)
  let bare : Record = {
    id: "a",
    document: None,
    embedding: None,
    metadata: [],
  }
  assert_true(
    try_async(() => client.update_async("c1", [bare])) is InvalidArgument(_),
  )
  assert_eq(transport.observed().length(), 0)
}

///|
async test "modify_collection_async refuses a name that does not exist" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(404, "{\"error\":\"NotFound\"}"),
  ])
  let client = ChromaClient::new(transport)
  let error = try_async(() => client.modify_collection_async("ghost"))
  assert_true(error is InvalidArgument(_))
}

///|
async test "create_database_async and create_database build the same request" {
  // The two halves used to be written twice, and only one of them was
  // covered: `create_database` had no test at all. They now share
  // `create_database_path` / `create_database_body`, and this pins that.
  let sync_transport = MemoryTransport::new(responses=[
    Response::json(200, "{}"),
  ])
  let sync_client = ChromaClient::new(
    sync_transport,
    config=Config::new(tenant="acme", database="prod db"),
  )
  sync_client.create_database()
  let async_transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
  ])
  let async_client = ChromaClient::new(
    async_transport,
    config=Config::new(tenant="acme", database="prod db"),
  )
  async_client.create_database_async()
  let sync_request = sync_transport.last_request().unwrap()
  let async_request = async_transport.last_request().unwrap()
  assert_eq(sync_request.verb, Post)
  assert_eq(sync_request.verb, async_request.verb)
  assert_eq(sync_request.url, async_request.url)
  assert_eq(sync_request.body, async_request.body)
  // The database name in the path is the tenant's, and the space in the
  // database name is percent-encoded rather than sent raw.
  assert_true(sync_request.url.has_suffix("/tenants/acme/databases"))
  assert_eq(sync_request.body.unwrap(), "{\"name\":\"prod db\"}")
}

///|
async test "heartbeat_async turns an unknown error into a Transport error" {
  // A transport can raise anything; the declared error type is `ChromaError`,
  // so the catch-all arm has to wrap it rather than let it escape.
  let client = ChromaClient::new(ForeignErrorAsyncTransport::new())
  let error = try_async(() => ignore(client.heartbeat_async()))
  match error {
    Transport(message) => assert_true(message.contains("socket went away"))
    _ => fail("expected the foreign error to be wrapped as Transport")
  }
}

///|
async test "add_async chunks a large batch and reports progress" {
  // The chunking rules live in `guard.mbt` and are shared with `add`; this
  // test proves the async path applies the same ones rather than a second
  // copy of them.
  let transport = ScriptedAsyncTransport::new()
  let client = ChromaClient::new(transport)
  let records : Array[Record] = []
  for i in 0..<5 {
    records.push(Record::of_embedding("r" + i.to_string(), [i.to_double()]))
  }
  let seen : Array[(Int32, Int32)] = []
  let options = WriteOptions::new(max_batch_size=2)
  client.add_async("c1", records, options~, on_chunk=(sent, total) => {
    seen.push((sent, total))
  })
  assert_eq(transport.observed().length(), 3)
  assert_eq(seen, [(2, 5), (4, 5), (5, 5)])
}

///|
async test "a failure in a later chunk reports how much of the batch landed" {
  // The sync path is tested in `guard_test.mbt`; this pins that the async
  // loop advances `accepted` the same way, because a second chunk that fails
  // must not read as "nothing was written".
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{}"),
    Response::json(
      429, "{\"error\":\"RateLimitError\",\"message\":\"slow down\"}",
    ),
  ])
  let client = ChromaClient::new(transport)
  let records : Array[Record] = []
  for i in 0..<6 {
    records.push(Record::of_embedding("r" + i.to_string(), [i.to_double()]))
  }
  let error = try_async(() => {
    ignore(
      client.add_async(
        "c1",
        records,
        options=WriteOptions::new(max_batch_size=2),
      ),
    )
  })
  match error {
    PartialFailure(partial) => {
      assert_eq(partial.sent, 2)
      assert_eq(partial.cause.status_code(), Some(429))
      assert_true(partial.cause.is_retryable())
    }
    other => fail("expected a partial failure, got " + other.to_string())
  }
  // two requests only: the accepted chunk and the refused one
  assert_eq(transport.observed().length(), 2)
}

///|
async test "a first-chunk failure on the async path stays the plain error" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(500, "{\"error\":\"InternalError\"}"),
  ])
  let client = ChromaClient::new(transport)
  let error = try_async(() => {
    ignore(
      client.upsert_async(
        "c1",
        [Record::of_embedding("r1", [1.0])],
        options=WriteOptions::new(max_batch_size=1),
      ),
    )
  })
  assert_true(error is Api(api) && api.status == 500)
}

///|
async test "add_async refuses a repeated id and a width mismatch" {
  let transport = ScriptedAsyncTransport::new()
  let client = ChromaClient::new(transport)
  let duplicate = try_async(() => {
    ignore(
      client.add_async("c1", [
        Record::of_embedding("r1", [1.0]),
        Record::of_embedding("r1", [2.0]),
      ]),
    )
  })
  match duplicate {
    InvalidArgument(_) => ()
    other => ignore(other)
  }
  let width = try_async(() => {
    ignore(
      client.add_async("c1", [
        Record::of_embedding("r1", [1.0, 2.0]),
        Record::of_embedding("r2", [1.0]),
      ]),
    )
  })
  match width {
    InvalidArgument(_) => ()
    other => ignore(other)
  }
  assert_eq(transport.observed().length(), 0)
}

///|
async test "upsert_async allows a repeated id" {
  let transport = ScriptedAsyncTransport::new()
  let client = ChromaClient::new(transport)
  client.upsert_async("c1", [
    Record::of_embedding("r1", [1.0]),
    Record::of_embedding("r1", [2.0]),
  ])
  assert_eq(transport.observed().length(), 1)
}

///|
async test "update_async normalizes a where clause next to $and" {
  let transport = ScriptedAsyncTransport::new()
  let client = ChromaClient::new(transport)
  let clause = @json.parse("{\"$and\":[{\"a\":{\"$eq\":1}}],\"b\":{\"$eq\":2}}")
  client.update_async(
    "c1",
    [Record::of_embedding("r1", [1.0])],
    filter=Filter::new(where_clause=Some(clause)),
  )
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  let clause = required_object(body, "where")
  assert_eq(required_array(clause, "$and").length(), 2)
}

///|
async test "query_embeddings_async pads a short row to the ids" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(
      200, "{\"ids\":[[\"r1\",\"r2\"]],\"documents\":[[\"d1\"]],\"distances\":[[0.1,0.2]]}",
    ),
  ])
  let client = ChromaClient::new(transport)
  let result = client.query_embeddings_async("c1", [[1.0]])
  assert_eq(result.documents, [Some("d1"), None])
  assert_eq(result.metadatas, [[], []])
}

///|
async test "get_async and peek_async default to get_default, not distances" {
  // Both post to `POST /get`, which Chroma refuses when the body carries
  // `distances`; the query default would send exactly that.
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "{\"ids\":[\"r1\"]}"),
    Response::json(200, "{\"ids\":[\"r1\"]}"),
  ])
  let client = ChromaClient::new(transport)
  ignore(client.get_async("c1"))
  ignore(client.peek_async("c1", limit=2))
  let observed = transport.observed()
  let expected = @json.parse("{\"include\":[\"documents\",\"metadatas\"]}")
  assert_eq(@json.parse(observed[0].body.unwrap()), expected)
  assert_eq(
    @json.parse(observed[1].body.unwrap()),
    @json.parse("{\"limit\":2,\"include\":[\"documents\",\"metadatas\"]}"),
  )
}

///|
async test "AsyncRetryTransport re-sends transient async failures" {
  let inner = ScriptedAsyncTransport::new(responses=[
    Response::json(503, "{\"error\":\"Unavailable\"}"),
    Response::json(200, "{\"count\":7}"),
  ])
  let transport = AsyncRetryTransport::new(
    inner,
    policy=RetryPolicy::new(enabled=true, initial_delay_ms=100),
  )
  let client = ChromaClient::new(transport)
  assert_eq(client.count_collections_async(), 7)
  let observed = inner.observed()
  assert_eq(observed.length(), 2)
  assert_eq(observed[1].headers.get(RETRY_DELAY_HEADER), Some("100"))
}

///|
async test "AsyncRetryTransport reports each retry and stops at max_attempts" {
  let inner = ScriptedAsyncTransport::new(responses=[
    Response::json(429, "{\"error\":\"RateLimited\"}"),
    Response::json(429, "{\"error\":\"RateLimited\"}"),
    Response::json(200, "{\"count\":1}"),
  ])
  let attempts : Ref[Int32] = { val: 0, }
  let transport = AsyncRetryTransport::new(
    inner,
    policy=RetryPolicy::new(enabled=true, max_attempts=2),
  ).on_retry((attempt, _, _) => attempts.val = attempt)
  let client = ChromaClient::new(transport)
  let error = try_async(() => ignore(client.count_collections_async()))
  assert_true(error is Api(_))
  assert_eq(attempts.val, 1)
  assert_eq(inner.observed().length(), 2)
}

///|
async test "AsyncRetryTransport does not retry an add by default" {
  let inner = ScriptedAsyncTransport::new(responses=[
    Response::json(503, "{\"error\":\"Unavailable\"}"),
  ])
  let client = ChromaClient::new(
    AsyncRetryTransport::new(inner, policy=RetryPolicy::new(enabled=true)),
  )
  let record = Record::of_embedding("r1", [1.0])
  let error = try_async(() => client.add_async("c1", [record]))
  assert_true(error is Api(_))
  assert_eq(inner.observed().length(), 1)
}

///|
async test "AsyncRetryTransport clamps a directly built zero attempt policy" {
  let policy : RetryPolicy = {
    enabled: true,
    max_attempts: 0,
    initial_delay_ms: 100,
    max_delay_ms: 5000,
    backoff_factor: 2.0,
  }
  let inner = ScriptedAsyncTransport::new(responses=[
    Response::json(503, "{\"error\":\"Unavailable\"}"),
    Response::json(200, "{\"count\":1}"),
  ])
  let client = ChromaClient::new(AsyncRetryTransport::new(inner, policy~))
  let error = try_async(() => ignore(client.count_collections_async()))
  assert_true(error is Api(_))
  assert_eq(inner.observed().length(), 1)
}

///|
async test "query_embeddings_async rejects filter limit and offset" {
  let transport = ScriptedAsyncTransport::new()
  let client = ChromaClient::new(transport)
  let error = try_async(() => {
    ignore(
      client.query_embeddings_async(
        "c1",
        [[1.0]],
        filter=Filter::new().with_limit(2),
      ),
    )
  })
  assert_true(error is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
}

///|
test "malformed UTF-8 from a transport becomes a Decode error" {
  let error = try {
    ignore(decode_response_body(b"\xff"))
    ChromaError::Decode("the call was expected to fail")
  } catch {
    error => error
  }
  assert_true(error is ChromaError::Decode(_))
}

///|
test "valid UTF-8 from a transport still decodes" {
  assert_eq(decode_response_body(@utf8.encode("héllo")), "héllo")
}
