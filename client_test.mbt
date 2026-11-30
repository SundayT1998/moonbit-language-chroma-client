///|
test "collection decodes required and optional fields" {
  let raw =
    #|{
    #|  "id": "c1",
    #|  "name": "notes",
    #|  "metadata": { "topic": "ai", "size": 3, "ratio": 1.5, "pinned": true },
    #|  "configuration": { "hnsw": { "space": "l2" } },
    #|  "log_position": 7,
    #|  "version": 2
    #|}
  let json = @json.parse(raw)
  let collection = @chroma-client.Collection::from_json(json)
  assert_eq(collection.id, "c1")
  assert_eq(collection.name, "notes")
  assert_eq(collection.log_position, 7)
  assert_eq(collection.version, 2)
  assert_eq(collection.metadata, [
    ("topic", MString("ai")),
    ("size", MInt(3)),
    ("ratio", MFloat(1.5)),
    ("pinned", MBool(true)),
  ])
}

///|
test "collection tolerates missing optional fields" {
  let collection = @chroma-client.Collection::from_json(
    @json.parse("{\"id\":\"c1\",\"name\":\"notes\"}"),
  )
  assert_eq(collection.log_position, 0)
  assert_eq(collection.version, 0)
  assert_eq(collection.metadata, [])
}

///|
test "collection requires id and name" {
  let json = @json.parse("{\"name\":\"notes\"}")
  let failed = try {
    ignore(@chroma-client.Collection::from_json(json))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}

///|
test "list_collections builds a v2 request and decodes the array" {
  let collections_payload = "[{\"id\":\"c1\",\"name\":\"notes\"},{\"id\":\"c2\",\"name\":\"docs\"}]"
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, collections_payload),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let collections = client.list_collections()
  assert_eq(collections.length(), 2)
  assert_eq(collections[0].name, "notes")
  let request = transport.last_request().unwrap()
  assert_eq(request.verb, Get)
  assert_eq(
    request.url,
    "http://localhost:8000/api/v2/tenants/default_tenant/databases/default_database/collections",
  )
  assert_true(request.body is None)
}

///|
test "count_collections reads the count field" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"count\": 4}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_eq(client.count_collections(), 4)
}

///|
test "create_collection sends get_or_create false and no embedding_function" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"id\":\"c3\",\"name\":\"wiki\"}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let collection = client.create_collection(
    "wiki",
    config=@chroma-client.CollectionConfig::new(metadata=[
      ("purpose", MString("docs")),
    ]),
  )
  assert_eq(collection.id, "c3")
  assert_eq(collection.name, "wiki")
  let request = transport.last_request().unwrap()
  assert_eq(request.verb, Post)
  let body = @json.parse(request.body.unwrap())
  assert_eq(required_string(body, "name"), "wiki")
  // Chroma's CreateCollection model has no `embedding_function` field; the
  // old client sent one and the server ignored it.
  assert_true(!has_field(body, "embedding_function"))
  assert_eq(required_bool(body, "get_or_create"), false)
  let configuration = required_object(body, "configuration")
  assert_eq(
    required_string(required_object(configuration, "hnsw"), "space"),
    "l2",
  )
  let metadata = required_object(body, "metadata")
  assert_eq(required_string(metadata, "purpose"), "docs")
}

///|
test "get_or_create_collection sends get_or_create true" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"id\":\"c3\",\"name\":\"wiki\"}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  ignore(client.get_or_create_collection("wiki"))
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  assert_eq(required_bool(body, "get_or_create"), true)
}

///|
test "get_collection returns None on 404" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(404, "{\"error\":\"not found\"}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_true(client.get_collection("missing") is None)
}

///|
test "get_collection percent-encodes the name" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"id\":\"c1\",\"name\":\"my notes\"}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let collection = client.get_collection("my notes").unwrap()
  assert_eq(collection.name, "my notes")
  assert_true(transport.last_request().unwrap().url.contains("my%20notes"))
}

///|
test "a non-2xx response surfaces as an Api error" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, "{\"error\":\"boom\"}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let error = try_catch(() => ignore(client.list_collections()))
  match error {
    Api(error) => {
      assert_eq(error.status, 500)
      assert_eq(error.error_code, "boom")
    }
    _ => fail("expected an Api error")
  }
}

///|
test "invalid json bodies surface as a decode error" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "not json"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_true(try_catch(() => ignore(client.list_collections())) is Decode(_))
}

///|
/// Test-local field readers, mirroring the record helpers.
fn required_object(json : Json, key : String) -> Json raise {
  match json {
    Json::Object(fields) =>
      match fields.get(key) {
        Some(value) => value
        None => fail("missing field " + key)
      }
    _ => fail("expected object")
  }
}

///|
fn required_string(json : Json, key : String) -> String raise {
  match required_object(json, key) {
    Json::String(s) => s
    _ => fail("field " + key + " is not a string")
  }
}

///|
fn required_bool(json : Json, key : String) -> Bool raise {
  match required_object(json, key) {
    Json::True => true
    Json::False => false
    _ => fail("field " + key + " is not a boolean")
  }
}

///|
/// Whether an object carries a key, used to assert that a field the old
/// client used to send is gone rather than merely empty.
fn has_field(json : Json, key : String) -> Bool {
  match json {
    Json::Object(fields) => fields.get(key) is Some(_)
    _ => false
  }
}

///|
test "add serializes records with documents, embeddings and metadata" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  client.add("c1", [
    @chroma-client.Record::of_document("r1", "hello", metadata=[
      ("tag", MString("greeting")),
    ]).with_embedding([1.0, 0.0]),
    @chroma-client.Record::of_embedding("r2", [0.5, 0.25], metadata=[
      ("n", MInt(2)),
    ]),
  ])
  let request = transport.last_request().unwrap()
  assert_eq(request.verb, Post)
  assert_true(request.url.has_suffix("/collections/c1/add"))
  let body = @json.parse(request.body.unwrap())
  // Chroma's add model is columnar: parallel arrays aligned by index, with
  // no `records` wrapper.
  assert_true(!has_field(body, "records"))
  assert_eq(required_array(body, "ids"), [
    Json::string("r1"),
    Json::string("r2"),
  ])
  assert_eq(required_array(body, "documents")[0], Json::string("hello"))
  // r2 has no document, so its slot is a null placeholder that keeps the
  // documents column aligned with ids.
  assert_true(required_array(body, "documents")[1] is Json::Null)
  let embeddings = required_array(body, "embeddings")
  assert_eq(embeddings[0], Json::array([Json::number(1.0), Json::number(0.0)]))
  assert_eq(embeddings[1], Json::array([Json::number(0.5), Json::number(0.25)]))
  assert_eq(
    required_string(required_array(body, "metadatas")[0], "tag"),
    "greeting",
  )
}

///|
test "a query flattens the per-query nesting" {
  let query_payload =
    #|{
    #|  "ids": [["r1", "r2"]],
    #|  "documents": [["alpha", "beta"]],
    #|  "metadatas": [[{"tag": "x"}, {"tag": "y"}]],
    #|  "distances": [[0.1, 0.2]]
    #|}
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, query_payload),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = client.query_embeddings("c1", [[1.0, 0.0]], n_results=2)
  assert_eq(result.ids, ["r1", "r2"])
  assert_eq(result.documents, [Some("alpha"), Some("beta")])
  assert_eq(result.distances, [Some(0.1), Some(0.2)])
  assert_eq(result.metadatas, [[("tag", MString("x"))], [("tag", MString("y"))]])
  // embeddings were not requested, so the field is absent from the response;
  // the column is still padded to one cell per id, so reading it by index
  // alongside `ids` stays in bounds
  assert_eq(result.embeddings, [None, None])
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  assert_eq(required_array(body, "query_embeddings").length(), 1)
  assert_eq(required_array(body, "include").length(), 3)
}

///|
test "query_embeddings sends vectors directly" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      200, "{\"ids\":[[\"r1\"]],\"embeddings\":[[[1.0,2.0]]]}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = client.query_embeddings(
    "c1",
    [[1.0, 2.0]],
    include_fields=@chroma-client.Include::all(),
  )
  assert_eq(result.ids, ["r1"])
  assert_eq(result.embeddings, [Some([1.0, 2.0])])
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  assert_eq(required_array(body, "query_embeddings").length(), 1)
  assert_eq(required_array(body, "include").length(), 4)
}

///|
test "filter builds a where clause and a limit" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[\"r1\"]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let filter = @chroma-client.Filter::new()
    .with_metadata("tag", MString("x"))
    .with_limit(5)
  let result = client.get("c1", filter~)
  assert_eq(result.ids, ["r1"])
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  let clause = required_object(body, "where")
  let tag = required_object(clause, "tag")
  assert_eq(required_string(tag, "$eq"), "x")
}

///|
test "delete sends ids and where clauses" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  client.delete("c1", filter=@chroma-client.Filter::new(ids=["r1", "r2"]))
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  assert_eq(required_array(body, "ids").length(), 2)
}

///|
test "heartbeat and version read scalar responses" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "1234"),
    @chroma-client.Response::json(200, "\"1.0.0\""),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_eq(client.heartbeat(), 1234)
  assert_eq(client.version(), "1.0.0")
}

///|
test "config customisation changes the api prefix" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"count\":0}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new(
      endpoint="https://chroma.example.com/",
      tenant="acme",
      database="prod db",
    ),
  )
  ignore(client.count_collections())
  assert_eq(
    transport.last_request().unwrap().url,
    "https://chroma.example.com/api/v2/tenants/acme/databases/prod%20db/collections_count",
  )
}

///|
test "custom headers are merged into every request" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"count\":0}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new(headers={
      "authorization": "Bearer token",
    }),
  )
  ignore(client.count_collections())
  let headers = transport.last_request().unwrap().headers
  assert_eq(headers.get("authorization"), Some("Bearer token"))
  assert_eq(headers.get("content-type"), Some("application/json"))
}

///|
test "transport failures surface as a transport error" {
  let client = @chroma-client.ChromaClient::new(FailingTransport::new())
  let error = try_catch(() => ignore(client.list_collections()))
  match error {
    Transport(message) => assert_true(message.contains("connection refused"))
    _ => fail("expected a Transport error")
  }
}

///|
/// Reads a required array field for assertions.
fn required_array(json : Json, key : String) -> Array[Json] raise {
  match required_object(json, key) {
    Json::Array(items) => items
    _ => fail("field " + key + " is not an array")
  }
}

///|
/// A transport that always fails, used to check error mapping.
struct FailingTransport {
  marker : Int32
}

///|
fn FailingTransport::new() -> FailingTransport {
  { marker: 0, }
}

///|
impl Transport for FailingTransport with fn send(self, _) {
  raise Failure::Failure("connection refused " + self.marker.to_string())
}

///|
/// Runs a thunk and hands back whatever it raised.
///
/// The declared type is the error rather than `Result[Unit, ChromaError]`:
/// a failable API spells failure as `raise`, and `Result` here would trip
/// `result_error_return` under `moon check --deny-warn` (see `scripts/ci.sh`).
/// Annotating the return type at the call site is what narrows the catch-all
/// arm below, so the `catch` does not quietly swallow unrelated failures.
///
/// The `try Ok(...) catch { e => Err(e) }` form is what keeps the function
/// itself non-failable. Writing the same thing as `-> ChromaError raise` is
/// rejected on two counts: the declared error type is never raised (`[0024]`
/// `unused_error_type` under `--deny-warn`) and every caller would have to
/// handle an error that cannot happen.
fn try_catch(
  f : () -> Unit raise @chroma-client.ChromaError,
) -> @chroma-client.ChromaError {
  let result = Ok(f()) catch { error => Err(error) }
  match result {
    Ok(_) => @chroma-client.ChromaError::Decode("the call was expected to fail")
    Err(error) => error
  }
}

///|
test "with_token and with_basic_auth stamp the authorization header" {
  let base = @chroma-client.Config::new()
  let bearer = base.with_token("s3cret")
  assert_eq(bearer.headers.get("authorization"), Some("Bearer s3cret"))
  // the original config is untouched
  assert_eq(base.headers.length(), 0)

  let basic = base.with_basic_auth("alice", "hunter2")
  assert_eq(
    basic.headers.get("authorization"),
    Some("Basic YWxpY2U6aHVudGVyMg=="),
  )
}

///|
test "authentication headers reach every request" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"count\":0}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new().with_token("t"),
  )
  ignore(client.count_collections())
  assert_eq(
    transport.last_request().unwrap().headers.get("authorization"),
    Some("Bearer t"),
  )
}

///|
test "with_headers merges without mutating the receiver" {
  let base = @chroma-client.Config::new(headers={ "x-base": "1" })
  let merged = base.with_headers({ "x-extra": "2" })
  assert_eq(merged.headers.get("x-base"), Some("1"))
  assert_eq(merged.headers.get("x-extra"), Some("2"))
  assert_eq(base.headers.get("x-extra"), None)
}

///|
test "with_token overrides an earlier Authorization header" {
  let config = @chroma-client.Config::new(headers={
    "authorization": "Bearer stale",
  }).with_token("fresh")
  assert_eq(config.headers.get("authorization"), Some("Bearer fresh"))
  assert_eq(config.headers.length(), 1)
}

///|
test "timeout transport stamps the deadline header" {
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"count\":0}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.TimeoutTransport::new(inner, 5000),
  )
  ignore(client.count_collections())
  let request = inner.last_request().unwrap()
  assert_eq(request.headers.get(@chroma-client.TIMEOUT_HEADER), Some("5000"))
}

///|
test "timeout transport passes requests through when disabled" {
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"count\":0}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.TimeoutTransport::from_config(
      inner,
      @chroma-client.Config::new(timeout_ms=0),
    ),
    config=@chroma-client.Config::new(timeout_ms=0),
  )
  ignore(client.count_collections())
  assert_eq(
    inner.last_request().unwrap().headers.get(@chroma-client.TIMEOUT_HEADER),
    None,
  )
}

///|
test "Config::timeout_ms reaches the wire without a wrapper" {
  // A configured deadline used to be dropped: only `TimeoutTransport` stamped
  // the header, and a plain client wrapped in nothing had no deadline at all.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"count\":0}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new(timeout_ms=750),
  )
  ignore(client.count_collections())
  assert_eq(
    transport.last_request().unwrap().headers.get(@chroma-client.TIMEOUT_HEADER),
    Some("750"),
  )
}

///|
test "a non-positive timeout_ms stamps no deadline" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"count\":0}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new(timeout_ms=0),
  )
  ignore(client.count_collections())
  assert_eq(
    transport.last_request().unwrap().headers.get(@chroma-client.TIMEOUT_HEADER),
    None,
  )
}

///|
test "internal headers in Config::headers are ignored" {
  // `x-chroma-*` headers are transport instructions, not caller configuration:
  // accepting one would let a config make the bundled transport sleep for days
  // or drop a deadline. The client's own timeout_ms still applies.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"count\":0}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new(timeout_ms=750, headers={
      "x-chroma-timeout-ms": "42",
      "x-chroma-retry-delay-ms": "2147483647",
    }),
  )
  ignore(client.count_collections())
  assert_eq(
    transport.last_request().unwrap().headers.get(@chroma-client.TIMEOUT_HEADER),
    Some("750"),
  )
  assert_eq(
    transport.last_request().unwrap().headers.get(
      @chroma-client.RETRY_DELAY_HEADER,
    ),
    None,
  )
}

///|
test "with_timeout_ms returns a copy" {
  let base = @chroma-client.Config::new()
  let timed = base.with_timeout_ms(1000)
  assert_eq(timed.timeout_ms, 1000)
  assert_eq(base.timeout_ms, 30000)
  assert_eq(timed.endpoint, base.endpoint)
}

///|
test "count reads the collection record count" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"count\": 17}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_eq(client.count("c1"), 17)
  let request = transport.last_request().unwrap()
  assert_eq(request.verb, Get)
  assert_true(request.url.has_suffix("/collections/c1/count"))
}

///|
test "modify_collection sends new_metadata and new_name" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    // A name is resolved to the collection's id first: the server's `PUT`
    // route rejects a name with 400.
    @chroma-client.Response::json(
      200, "{\"id\":\"66666666-6666-4666-8666-666666666666\",\"name\":\"notes\"}",
    ),
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let metadata : Array[(String, @chroma-client.MetadataValue)] = [
    ("topic", @chroma-client.MString("ai")),
  ]
  ignore(
    client.modify_collection(
      "notes",
      new_name=Some("renamed"),
      metadata=Some(metadata),
    ),
  )
  let request = transport.last_request().unwrap()
  assert_eq(request.verb, Put)
  assert_true(
    request.url.has_suffix("/collections/66666666-6666-4666-8666-666666666666"),
  )
  // The server ignores a `metadata` field here, so the name of the field is
  // the whole point of the test.
  assert_eq(
    @json.parse(request.body.unwrap()),
    @json.parse(
      "{\"new_name\":\"renamed\",\"new_metadata\":{\"topic\":\"ai\"}}",
    ),
  )
}

///|
test "modify_collection omits the fields it is not given" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      200, "{\"id\":\"77777777-7777-4777-8777-777777777777\",\"name\":\"notes\"}",
    ),
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  ignore(client.modify_collection("notes"))
  assert_eq(
    @json.parse(transport.last_request().unwrap().body.unwrap()),
    @json.parse("{}"),
  )
}

///|
test "modify_collection percent-encodes the collection name it looks up" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      200, "{\"id\":\"88888888-8888-4888-8888-888888888888\",\"name\":\"my notes\"}",
    ),
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  ignore(client.modify_collection("my notes", new_name=Some("x")))
  let requests = transport.observed()
  assert_true(requests[0].url.contains("my%20notes"))
  assert_true(
    requests[1].url.has_suffix(
      "/collections/88888888-8888-4888-8888-888888888888",
    ),
  )
}

///|
test "modify_collection uses an id as-is without a lookup" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  ignore(client.modify_collection("99999999-9999-4999-8999-999999999999"))
  assert_eq(transport.observed().length(), 1)
  assert_true(
    transport.last_request().unwrap().url.has_suffix(
      "/collections/99999999-9999-4999-8999-999999999999",
    ),
  )
}

///|
test "modify_collection rejects a name no collection has" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(404, "{\"error\":\"NotFound\"}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try client.modify_collection("missing") catch {
    error => error
  } noraise {
    _ => fail("expected an error for a missing collection")
  }
  assert_true(result is @chroma-client.InvalidArgument(_))
}

///|
test "get pads short columns so ids and every column stay indexable" {
  // A get response is flat, but Chroma can still return fewer cells in an
  // optional column than there are ids. Reading documents[1] must not abort.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      200, "{\"ids\":[\"a\",\"b\"],\"documents\":[\"x\"],\"metadatas\":[{\"k\":\"v\"}]}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = client.get("c1")
  assert_eq(result.ids, ["a", "b"])
  assert_eq(result.documents, [Some("x"), None])
  assert_eq(result.metadatas.length(), 2)
  assert_eq(result.metadatas[1], [])
  assert_eq(result.distances, [None, None])
  assert_eq(result.embeddings, [None, None])
}

///|
test "peek posts a bounded limit and decodes a flat result" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      200, "{\"ids\":[\"r1\",\"r2\"],\"documents\":[\"a\",\"b\"]}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = client.peek("c1", limit=2)
  assert_eq(result.ids, ["r1", "r2"])
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  assert_eq(
    body,
    @json.parse("{\"limit\":2,\"include\":[\"documents\",\"metadatas\"]}"),
  )
}

///|
test "peek clamps out-of-range limits" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[]}"),
    @chroma-client.Response::json(200, "{\"ids\":[]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  ignore(client.peek("c1", limit=0))
  ignore(client.peek("c1", limit=9999))
  let observed = transport.observed()
  let first = @json.parse(observed[0].body.unwrap())
  let second = @json.parse(observed[1].body.unwrap())
  assert_eq(
    first,
    @json.parse("{\"limit\":1,\"include\":[\"documents\",\"metadatas\"]}"),
  )
  assert_eq(
    second,
    @json.parse("{\"limit\":100,\"include\":[\"documents\",\"metadatas\"]}"),
  )
}

///|
test "get defaults to get_default and never sends distances" {
  // `POST /get` is not a ranked search: Chroma rejects a get that asks for
  // `distances` ("distances are not supported in get"), so the default has to
  // be `Include::get_default()`. The query default is the wrong one here.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[\"r1\"]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_eq(client.get("c1").ids, ["r1"])
  assert_eq(
    @json.parse(transport.last_request().unwrap().body.unwrap()),
    @json.parse("{\"include\":[\"documents\",\"metadatas\"]}"),
  )
}

///|
test "get pages with a limit and an offset independently" {
  // chroma-go pages with `WithLimit(100), WithOffset(200)`, i.e. an offset
  // larger than the page size. Requiring `offset < limit` would reject the
  // documented paging pattern, so the two are independent.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[\"r1\"]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let filter = @chroma-client.Filter::new(limit=Some(100), offset=Some(200))
  assert_eq(client.get("c1", filter~).ids, ["r1"])
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  assert_eq(
    body,
    @json.parse(
      "{\"limit\":100,\"offset\":200,\"include\":[\"documents\",\"metadatas\"]}",
    ),
  )
}

///|
test "get still rejects a negative offset" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  let filter = @chroma-client.Filter::new(offset=Some(-1))
  assert_true(
    try_catch(() => ignore(client.get("c1", filter~))) is InvalidArgument(_),
  )
  // nothing was sent
  assert_eq(transport.observed().length(), 0)
}

///|
test "get tolerates an offset without a limit" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let filter = @chroma-client.Filter::new(offset=Some(99))
  ignore(client.get("c1", filter~))
  assert_eq(transport.observed().length(), 1)
}

///|
test "get reports a missing ids field as a decode error" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"documents\":[\"a\"]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_true(try_catch(() => ignore(client.get("c1"))) is Decode(_))
}

///|
test "query rejects a non-positive n_results" {
  let transport = @chroma-client.MemoryTransport::new()
  let client = @chroma-client.ChromaClient::new(transport)
  assert_true(
    try_catch(() => ignore(client.query_embeddings("c1", [[1.0]], n_results=0)))
    is InvalidArgument(_),
  )
  assert_eq(transport.observed().length(), 0)
}

///|
test "query forwards where clauses but not the pagination window" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[[\"r1\"]]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let filter = @chroma-client.Filter::new(
    where_clause=Some(@json.parse("{\"tag\":{\"$eq\":\"x\"}}")),
  )
  ignore(client.query_embeddings("c1", [[1.0]], filter~))
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  assert_eq(
    body,
    @json.parse(
      "{\"query_embeddings\":[[1]],\"n_results\":10,\"include\":[\"documents\",\"metadatas\",\"distances\"],\"where\":{\"tag\":{\"$eq\":\"x\"}}}",
    ),
  )
}

///|
test "add refuses a document-only batch instead of sending it" {
  // Chroma 1.x does not embed documents server-side, and its add model
  // requires `embeddings`; a record without a vector used to be serialized
  // as a row and rejected by the server with 422.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_true(
    try_catch(() => {
      client.add("c1", [@chroma-client.Record::of_document("r1", "hello")])
    })
    is InvalidArgument(_),
  )
  // Nothing was sent: the batch is rejected before a request is built.
  assert_true(transport.last_request() is None)
}

///|
test "with_embedding makes a document-only record storable" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let record = @chroma-client.Record::of_document("r1", "hello").with_embedding([
      1.0, 2.0,
    ],
  )
  client.add("c1", [record])
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  assert_eq(required_array(body, "ids"), [Json::string("r1")])
  assert_eq(
    required_array(body, "embeddings")[0],
    Json::array([Json::number(1.0), Json::number(2.0)]),
  )
  assert_eq(required_array(body, "documents"), [Json::string("hello")])
}

///|
test "update sends null for fields it does not change" {
  // An update patches records by id, so a null column entry means "leave
  // this alone" — which is how Chroma distinguishes it from an empty string.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  client.update("c1", [
    @chroma-client.Record::of_embedding("r1", [1.0], metadata=[]),
  ])
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  assert_eq(required_array(body, "ids"), [Json::string("r1")])
  // documents and metadatas were not supplied, so the columns are omitted.
  assert_true(!has_field(body, "documents"))
  assert_true(!has_field(body, "metadatas"))
}

///|
test "update and delete never send include or offset" {
  // `include` selects which columns come back and `offset` pages a result
  // set; neither means anything on a write endpoint. Sending them anyway was
  // the old behaviour — a `where` was the only thing the two bodies shared with
  // `get` — so this pins the write bodies as clauses-only.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let filter = @chroma-client.Filter::new(
    where_clause=Some(@chroma-client.where_eq("k", MString("v"))),
    limit=Some(5),
    offset=Some(10),
  )
  client.update(
    "c1",
    [@chroma-client.Record::of_embedding("r1", [1.0])],
    filter~,
  )
  client.delete("c1", filter~)
  for request in transport.observed() {
    let body = @json.parse(request.body.unwrap())
    assert_true(!has_field(body, "include"))
    assert_true(!has_field(body, "offset"))
    // The clause that does belong on a write is still there, normalized.
    assert_eq(
      required_object(body, "where"),
      @chroma-client.where_eq("k", MString("v")),
    )
  }
}

///|
test "delete sends a limit only when the filter carries one" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  client.delete("c1", filter=@chroma-client.Filter::new(ids=["r1"]))
  client.delete(
    "c1",
    filter=@chroma-client.Filter::new(
      where_clause=Some(@chroma-client.where_eq("k", MString("v"))),
      limit=Some(3),
    ),
  )
  let observed = transport.observed()
  assert_true(!has_field(@json.parse(observed[0].body.unwrap()), "limit"))
  let with_limit = @json.parse(observed[1].body.unwrap())
  assert_eq(required_object(with_limit, "limit"), Json::number(3.0))
  // A delete asks for nothing back, so no include array either.
  assert_true(!has_field(with_limit, "include"))
}

///|
test "collection tolerant of missing optional fields still requires id" {
  let json = @json.parse("{\"name\":\"n\"}")
  assert_true(
    try_catch(() => ignore(@chroma-client.Collection::from_json(json)))
    is Decode(_),
  )
}

///|
test "validate_limit_offset accepts an empty window" {
  @chroma-client.validate_limit_offset(None, None) catch {
    _ => fail("unexpected error")
  }
  @chroma-client.validate_limit_offset(Some(10), None) catch {
    _ => fail("unexpected error")
  }
}

///|
test "list_collections forwards paging as a query string" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "[]"),
    @chroma-client.Response::json(200, "[]"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  ignore(client.list_collections(limit=10, offset=20))
  assert_eq(
    transport.last_request().unwrap().url,
    "http://localhost:8000/api/v2/tenants/default_tenant/databases/default_database/collections?limit=10&offset=20",
  )
  // No paging means no query string at all.
  ignore(client.list_collections())
  assert_eq(
    transport.last_request().unwrap().url,
    "http://localhost:8000/api/v2/tenants/default_tenant/databases/default_database/collections",
  )
}

///|
test "get sends the include set it was given" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      200, "{\"ids\":[\"r1\"],\"embeddings\":[[1.0,2.0]]}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = client.get("c1", include_fields=@chroma-client.Include::all())
  assert_eq(result.embeddings, [Some([1.0, 2.0])])
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  assert_eq(required_array(body, "include").length(), 4)
}

///|
test "a query rejects a filter with limit or offset" {
  // chroma-go's `WithIDs` restricts a query to a known set of records. `limit`
  // / `offset` have no meaning on a query: the count is `n_results`, and the
  // old code silently dropped them, so callers got an unfiltered search.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[[\"r1\"]]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let filter = @chroma-client.Filter::new(
    ids=["r1", "r2"],
    where_clause=Some(@chroma-client.where_eq("topic", MString("ai"))),
    limit=Some(5),
    offset=Some(5),
  )
  let result = try_catch(() => {
    ignore(client.query_embeddings("c1", [[1.0, 0.0]], filter~))
  })
  assert_true(result is InvalidArgument(_))
  assert_eq(transport.observed().length(), 0)
  // Without paging, the same filter is forwarded as ids and where only.
  let plain = @chroma-client.Filter::new(
    ids=["r1", "r2"],
    where_clause=Some(@chroma-client.where_eq("topic", MString("ai"))),
  )
  ignore(client.query_embeddings("c1", [[1.0, 0.0]], filter=plain))
  let text = transport.last_request().unwrap().body.unwrap()
  let body = @json.parse(text)
  assert_eq(required_array(body, "ids").length(), 2)
  assert_true(text.contains("\"where\""))
  assert_true(!text.contains("\"limit\""))
  assert_true(!text.contains("\"offset\""))
}

///|
test "query option builders mirror chroma-go's where helpers" {
  let clause = @chroma-client.where_and([
    @chroma-client.where_eq("topic", MString("ai")),
    @chroma-client.where_gt("year", MInt(2020)),
  ])
  assert_eq(
    clause,
    @json.parse(
      "{\"$and\":[{\"topic\":{\"$eq\":\"ai\"}},{\"year\":{\"$gt\":2020}}]}",
    ),
  )
  assert_eq(
    @chroma-client.where_in("tag", [MString("a"), MString("b")]),
    @json.parse("{\"tag\":{\"$in\":[\"a\",\"b\"]}}"),
  )
  assert_eq(
    @chroma-client.where_document_and([
      @chroma-client.where_document_contains("moon"),
      @chroma-client.where_document_not_contains("rust"),
    ]),
    @json.parse(
      "{\"$and\":[{\"$contains\":\"moon\"},{\"$not_contains\":\"rust\"}]}",
    ),
  )
}

///|
test "delete forwards a limit only with a where clause" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let filter = @chroma-client.Filter::new(
    where_clause=Some(sample_where()),
    limit=Some(3),
  )
  client.delete("c1", filter~)
  let body = transport.last_request().unwrap().body.unwrap()
  assert_true(body.contains("\"limit\":3"))
  // A limit without a clause is refused: Chroma only accepts it alongside
  // `where` / `where_document`.
  let bad = @chroma-client.Filter::new(ids=["r1"], limit=Some(3))
  assert_true(
    try_catch(() => client.delete("c1", filter=bad)) is InvalidArgument(_),
  )
  // A non-positive limit is refused too.
  let zero = @chroma-client.Filter::new(
    where_clause=Some(sample_where()),
    limit=Some(0),
  )
  assert_true(
    try_catch(() => client.delete("c1", filter=zero)) is InvalidArgument(_),
  )
}

///|
fn sample_where() -> Json {
  @chroma-client.where_eq("topic", @chroma-client.MString("ai"))
}

///|
test "preflight and identity decode the API root endpoints" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"max_batch_size\": 41666}"),
    @chroma-client.Response::json(
      200, "{\"user_id\":\"u1\",\"tenant\":\"acme\",\"databases\":[\"prod\"]}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let checks = client.preflight()
  assert_eq(checks.max_batch_size, Some(41666))
  assert_eq(
    transport.last_request().unwrap().url,
    "http://localhost:8000/api/v2/pre-flight-checks",
  )
  let identity = client.identity()
  assert_eq(identity.user_id, "u1")
  assert_eq(identity.tenant, "acme")
  assert_eq(identity.databases, ["prod"])
  assert_eq(
    transport.last_request().unwrap().url,
    "http://localhost:8000/api/v2/auth/identity",
  )
}

///|
test "preflight tolerates a string field, a missing field and a bare array" {
  // Servers differ: `max_batch_size` comes back as a number on current
  // releases, and older ones answer with an empty object or a different shape
  // entirely. None of those is worth a decode error.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"max_batch_size\": \"4096\"}"),
    @chroma-client.Response::json(200, "{}"),
    @chroma-client.Response::json(200, "[]"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  assert_eq(client.preflight().max_batch_size, Some(4096))
  assert_eq(client.preflight().max_batch_size, None)
  assert_eq(client.preflight().max_batch_size, None)
}

///|
test "identity defaults every field a quiet server omits" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"user_id\":\"u1\"}"),
    @chroma-client.Response::json(200, "[]"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let identity = client.identity()
  assert_eq(identity.user_id, "u1")
  assert_eq(identity.tenant, "")
  assert_eq(identity.databases, [])
  // A server without authentication answers a body with no identity at all.
  assert_eq(client.identity().user_id, "")
}

///|
test "request_timeout_ms reads the deadline and ignores junk" {
  let timed = @chroma-client.Request::{
    verb: Get,
    url: "http://localhost/api/v2/heartbeat",
    headers: Map::from_array([(@chroma-client.TIMEOUT_HEADER, "5000")]),
    body: None,
  }
  assert_eq(@chroma-client.request_timeout_ms(timed), Some(5000))
  let bare = { ..timed, headers: Map([]), }
  assert_eq(@chroma-client.request_timeout_ms(bare), None)
  let junk = {
    ..timed,
    headers: Map::from_array([(@chroma-client.TIMEOUT_HEADER, "soon")]),
  }
  assert_eq(@chroma-client.request_timeout_ms(junk), None)
}

///|
test "request_timeout_ms keeps deadlines above the retry backoff ceiling" {
  // MAX_RETRY_DELAY_MS (60 s) caps retry backoff, not request deadlines. A
  // two-minute timeout must survive the header round-trip or the request
  // would have no deadline at all.
  let timed = @chroma-client.Request::{
    verb: Get,
    url: "http://localhost/api/v2/heartbeat",
    headers: Map::from_array([(@chroma-client.TIMEOUT_HEADER, "120000")]),
    body: None,
  }
  assert_eq(@chroma-client.request_timeout_ms(timed), Some(120000))
  let too_large = {
    ..timed,
    headers: Map::from_array([(@chroma-client.TIMEOUT_HEADER, "120001")]),
  }
  assert_eq(@chroma-client.request_timeout_ms(too_large), Some(120001))
}

///|
test "without_internal_headers strips the transport-only headers" {
  // Both headers are addressed to the transport; a proxy in front of Chroma is
  // free to reject an unknown one, so a real transport sends the stripped copy.
  let request = @chroma-client.Request::{
    verb: Post,
    url: "http://localhost/api/v2/heartbeat",
    headers: Map::from_array([
      ("content-type", "application/json"),
      (@chroma-client.TIMEOUT_HEADER, "5000"),
      (@chroma-client.RETRY_DELAY_HEADER, "100"),
    ]),
    body: None,
  }
  let stripped = @chroma-client.without_internal_headers(request)
  assert_eq(stripped.headers.get(@chroma-client.TIMEOUT_HEADER), None)
  assert_eq(stripped.headers.get(@chroma-client.RETRY_DELAY_HEADER), None)
  assert_eq(stripped.headers.get("content-type"), Some("application/json"))
  // The original is untouched.
  assert_eq(request.headers.length(), 3)
}

///|
test "internal headers are honored and stripped in any casing" {
  let request = @chroma-client.Request::{
    verb: Get,
    url: "http://localhost/api/v2/heartbeat",
    headers: Map::from_array([
      ("X-Chroma-Timeout-Ms", "5000"),
      ("X-Chroma-Retry-Delay-Ms", "100"),
    ]),
    body: None,
  }
  assert_eq(@chroma-client.request_timeout_ms(request), Some(5000))
  assert_eq(@chroma-client.request_retry_delay_ms(request), Some(100))
  let stripped = @chroma-client.without_internal_headers(request)
  assert_eq(stripped.headers.length(), 0)
  assert_eq(request.headers.length(), 2)
}

///|
test "create_database posts the configured database name to its tenant" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    transport,
    config=@chroma-client.Config::new(tenant="acme", database="prod db"),
  )
  client.create_database()
  let request = transport.last_request().unwrap()
  assert_eq(request.verb, Post)
  // The space in the database name is a body value, not a path segment: only
  // the tenant is percent-encoded into the URL.
  assert_eq(request.url, "http://localhost:8000/api/v2/tenants/acme/databases")
  assert_eq(request.body.unwrap(), "{\"name\":\"prod db\"}")
}

///|
test "create_database surfaces a 409 from an existing database" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      409, "{\"error\":\"UniqueConstraintError\",\"message\":\"exists\"}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let error = try_catch(() => client.create_database())
  match error {
    Api(error) => {
      assert_eq(error.status, 409)
      assert_eq(error.message, "exists")
    }
    _ => fail("expected a parsed 409")
  }
}

///|
test "with_metadata accumulates keys instead of replacing them" {
  // chroma-go's `WithWhere(EqString(..))` options stack, so the second key has
  // to narrow the first rather than overwrite it.
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(200, "{\"ids\":[]}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let filter = @chroma-client.Filter::new()
    .with_metadata("topic", MString("ai"))
    .with_metadata("lang", MString("moonbit"))
  ignore(client.get("c1", filter~))
  let body = @json.parse(transport.last_request().unwrap().body.unwrap())
  // Two sibling keys are not a conjunction to Chroma: a flat `where` with more
  // than one key is answered with 400 "Invalid where clause". `$and` is the
  // only shape the server accepts for two conditions.
  assert_eq(
    required_object(body, "where"),
    @json.parse(
      "{\"$and\":[{\"topic\":{\"$eq\":\"ai\"}},{\"lang\":{\"$eq\":\"moonbit\"}}]}",
    ),
  )
}

///|
test "with_metadata does not mutate the filter it was called on" {
  let base = @chroma-client.Filter::new().with_metadata("a", MString("1"))
  let extended = base.with_metadata("b", MString("2"))
  assert_eq(base.where_clause, Some(@json.parse("{\"a\":{\"$eq\":\"1\"}}")))
  assert_eq(
    extended.where_clause,
    Some(
      @json.parse(
        "{\"$and\":[{\"a\":{\"$eq\":\"1\"}},{\"b\":{\"$eq\":\"2\"}}]}",
      ),
    ),
  )
}

///|
test "with_metadata keeps sibling keys of a hand-written $and" {
  // `{"$and": [A], "b": B}` is a conjunction of A and B. Dropping `b` when
  // appending the metadata condition would widen the filter and could make a
  // delete remove records the caller excluded.
  let filter = @chroma-client.Filter::new(
    where_clause=Some(
      @json.parse("{\"$and\":[{\"a\":{\"$eq\":1}}],\"b\":{\"$eq\":2}}"),
    ),
  ).with_metadata("c", MInt(3))
  assert_eq(
    filter.where_clause,
    Some(
      @json.parse(
        "{\"$and\":[{\"a\":{\"$eq\":1}},{\"b\":{\"$eq\":2}},{\"c\":{\"$eq\":3}}]}",
      ),
    ),
  )
}

///|
test "with_metadata starts a clause when there is none to extend" {
  let filter = @chroma-client.Filter::new().with_metadata("a", MInt(1))
  assert_eq(filter.where_clause, Some(@json.parse("{\"a\":{\"$eq\":1}}")))
}

///|
test "with_metadata keeps a clause it cannot merge into as a conjunct" {
  // A non-object `where` is not something Chroma accepts, but dropping it
  // would silently widen the filter; keeping it as an `$and` operand makes the
  // server reject the request instead of returning records the caller meant to
  // filter out.
  let filter = @chroma-client.Filter::new(
    where_clause=Some(@json.parse("\"not a clause\"")),
  ).with_metadata("a", MBool(true))
  assert_eq(
    filter.where_clause,
    Some(@json.parse("{\"$and\":[\"not a clause\",{\"a\":{\"$eq\":true}}]}")),
  )
}

///|
test "with_metadata keeps a hand-written conjunction flat" {
  let filter = @chroma-client.Filter::new(
    where_clause=Some(
      @chroma-client.where_and([
        @json.parse("{\"a\":{\"$eq\":1}}"),
        @json.parse("{\"b\":{\"$eq\":2}}"),
      ]),
    ),
  ).with_metadata("c", MInt(3))
  assert_eq(
    filter.where_clause,
    Some(
      @json.parse(
        "{\"$and\":[{\"a\":{\"$eq\":1}},{\"b\":{\"$eq\":2}},{\"c\":{\"$eq\":3}}]}",
      ),
    ),
  )
}
