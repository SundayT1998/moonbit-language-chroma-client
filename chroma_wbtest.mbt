///|
/// End-to-end tests against a real Chroma server.
///
/// These exercise the wire protocol itself: the columnar record body, the
/// `get_or_create` flag, and the response shape of `count` / `heartbeat`.
/// Each one was written after a live server rejected or reshaped something
/// `MemoryTransport` had happily accepted — scripted responses only prove the
/// client agrees with itself.
///
/// Every test returns early when `CHROMA_ENDPOINT` is unset, so the suite is
/// a no-op in ordinary `moon test` runs and only does work in the CI job that
/// starts a server.
///
/// MoonBit's runner executes these tests concurrently, so a test that reads a
/// database-wide number (`collections_count`, the collection listing) is
/// racing every other test creating and dropping collections in the same
/// database. Those tests use `isolated_client`, which points the client at a
/// fresh database of its own instead.

///|
async test "heartbeat reports a reachable server" {
  guard chroma_endpoint() is Some(_) else { return }
  let client = live_client()
  // Chroma answers `{"nanosecond heartbeat": <ns>}`; reading the field
  // wrongly used to yield 0 for a perfectly healthy server.
  assert_true(client.heartbeat_async() > 0)
}

///|
async test "version returns the server's version string" {
  guard chroma_endpoint() is Some(_) else { return }
  assert_true(live_client().version_async().length() > 0)
}

///|
async test "get_or_create_collection is idempotent" {
  guard chroma_endpoint() is Some(_) else { return }
  let client = live_client()
  let name = unique_name("idempotent")
  // Wrapped so the cleanup still runs when the test is cancelled: the
  // compiler rejects an async call reached straight from `defer`.
  defer @async.protect_from_cancel() <| () => {
    client.delete_collection_async(name) catch {
      _ => ()
    }
  }
  let first = client.get_or_create_collection_async(name)
  // Without `get_or_create: true` the server answers 409 here, which is the
  // bug this asserts against.
  let second = client.get_or_create_collection_async(name)
  assert_eq(first.id, second.id)
  assert_eq(first.name, name)
}

///|
async test "create_collection refuses a duplicate name" {
  guard chroma_endpoint() is Some(_) else { return }
  let client = live_client()
  let name = unique_name("duplicate")
  // Wrapped so the cleanup still runs when the test is cancelled: the
  // compiler rejects an async call reached straight from `defer`.
  defer @async.protect_from_cancel() <| () => {
    client.delete_collection_async(name) catch {
      _ => ()
    }
  }
  ignore(client.create_collection_async(name))
  let error = try_async(() => ignore(client.create_collection_async(name)))
  match error {
    ChromaError::Api(error) => assert_eq(error.status, 409)
    _ => fail("expected a 409 conflict, got " + error.to_string())
  }
}

///|
async test "add stores columnar records and count reads back" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("add", (client, collection) => {
    // A row-shaped body (`{"records": [...]}`) is rejected by the server with
    // 422, and that is exactly what the client used to send.
    client.add_async(collection.id, [
      Record::of_embedding("a", [1.0, 0.0, 0.0], metadata=[
        ("topic", MString("language")),
      ]),
      Record::of_embedding("b", [0.0, 1.0, 0.0]),
    ])
    client.add_async(collection.id, [
      Record::of_document("c", "a document with a vector").with_embedding([
        0.0, 0.0, 1.0,
      ]),
    ])
    // `count` answers with a bare integer, not `{"count": 3}`.
    assert_eq(client.count_async(collection.id), 3)
  })
}

///|
async test "query returns ids, distances and metadata" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("query", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("near", [1.0, 0.0], metadata=[
        ("kind", MString("near")),
      ]),
      Record::of_embedding("far", [0.0, 1.0], metadata=[
        ("kind", MString("far")),
      ]),
    ])
    let result = client.query_embeddings_async(
      collection.id,
      [[1.0, 0.0]],
      n_results=2,
    )
    // The query response nests one row per query embedding; the client
    // flattens the first.
    assert_eq(result.ids, ["near", "far"])
    assert_eq(result.distances[0], Some(0.0))
    assert_eq(result.metadatas[0], [("kind", MString("near"))])
  })
}

///|
async test "get filters by metadata" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("get-filter", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("a", [1.0, 0.0], metadata=[
        ("topic", MString("language")),
      ]),
      Record::of_embedding("b", [0.0, 1.0], metadata=[
        ("topic", MString("database")),
      ]),
    ])
    let filtered = client.get_async(
      collection.id,
      filter=Filter::new().with_metadata("topic", MString("language")),
    )
    assert_eq(filtered.ids, ["a"])
  })
}

///|
async test "update patches only the fields it is given" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("update", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("a", [1.0, 0.0], metadata=[
        ("topic", MString("before")),
      ]),
    ])
    // An update that carries only metadata must not erase the vector, which
    // is what a `null` column entry means on the wire.
    client.update_async(collection.id, [
      {
        id: "a",
        document: None,
        embedding: None,
        metadata: [("topic", MString("after"))],
      },
    ])
    let fetched = client.get_async(
      collection.id,
      filter=Filter::new().with_limit(10),
    )
    assert_eq(fetched.ids, ["a"])
    assert_eq(fetched.metadatas[0], [("topic", MString("after"))])
  })
}

///|
async test "delete removes records by id and leaves the rest" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("delete", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("keep", [1.0, 0.0]),
      Record::of_embedding("drop", [0.0, 1.0]),
    ])
    client.delete_async(collection.id, filter=Filter::new(ids=["drop"]))
    assert_eq(client.count_async(collection.id), 1)
  })
}

///|
async test "delete refuses an empty $and instead of emptying the collection" {
  guard chroma_endpoint() is Some(_) else { return }
  // Measured against a live server: `POST /delete` with `{"where":{"$and":[]}}`
  // answers `200 {"deleted": n}` and leaves the collection empty, because an
  // empty conjunction matches everything. The caller's intent — a filter built
  // from an empty operand list — was never "delete all of it", so the client
  // has to refuse locally. That this test sees three records afterwards is the
  // proof the request was never sent.
  with_collection("delete-empty-and", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("a", [1.0, 0.0]),
      Record::of_embedding("b", [0.0, 1.0]),
      Record::of_embedding("c", [1.0, 1.0]),
    ])
    let error = try_async(() => {
      client.delete_async(
        collection.id,
        filter=Filter::new(where_clause=Some(where_and([]))),
      )
    })
    assert_true(error is InvalidArgument(_))
    assert_eq(client.count_async(collection.id), 3)
  })
}

///|
async test "upsert replaces an existing id" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("upsert", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("a", [1.0, 0.0], metadata=[("v", MString("1"))]),
    ])
    client.upsert_async(collection.id, [
      Record::of_embedding("a", [0.0, 1.0], metadata=[("v", MString("2"))]),
    ])
    // upsert must not turn a replace into an insert.
    assert_eq(client.count_async(collection.id), 1)
    assert_eq(
      client.get_async(collection.id, filter=Filter::new().with_limit(10)).metadatas[0],
      [("v", MString("2"))],
    )
  })
}

///|
async test "list_collections includes the collection just created" {
  guard chroma_endpoint() is Some(_) else { return }
  // A database of its own, so a concurrent test cannot drop a collection
  // between the create and the listing below.
  let client = isolated_client("list")
  let name = unique_name("list")
  // Wrapped so the cleanup still runs when the test is cancelled: the
  // compiler rejects an async call reached straight from `defer`.
  defer @async.protect_from_cancel() <| () => {
    client.delete_collection_async(name) catch {
      _ => ()
    }
  }
  ignore(client.get_or_create_collection_async(name))
  let names : Array[String] = []
  for collection in client.list_collections_async() {
    names.push(collection.name)
  }
  assert_true(names.contains(name))
}

///|
async test "get_collection returns None for a missing name" {
  guard chroma_endpoint() is Some(_) else { return }
  let missing = live_client().get_collection_async(unique_name("missing"))
  assert_true(missing is None)
}

///|
async test "count_collections counts the collections in the database" {
  guard chroma_endpoint() is Some(_) else { return }
  // The endpoint counts the whole database, and every other test in this file
  // is creating and deleting collections in `default_database` while this one
  // runs: `count` after the create can still be the one from before it. A
  // database nothing else touches makes the number this test's own.
  let client = isolated_client("count-collections")
  let name = unique_name("count-collections")
  // Wrapped so the cleanup still runs when the test is cancelled: the
  // compiler rejects an async call reached straight from `defer`.
  defer @async.protect_from_cancel() <| () => {
    client.delete_collection_async(name) catch {
      _ => ()
    }
  }
  // The endpoint answers with a bare integer and, unlike
  // `collections/{id}/count`, over the whole database: create one collection
  // and the count has to include it.
  assert_eq(client.count_collections_async(), 0)
  ignore(client.get_or_create_collection_async(name))
  assert_eq(client.count_collections_async(), 1)
}

///|
async test "get_collection returns the collection just created" {
  guard chroma_endpoint() is Some(_) else { return }
  let client = live_client()
  let name = unique_name("get")
  // Wrapped so the cleanup still runs when the test is cancelled: the
  // compiler rejects an async call reached straight from `defer`.
  defer @async.protect_from_cancel() <| () => {
    client.delete_collection_async(name) catch {
      _ => ()
    }
  }
  let created = client.get_or_create_collection_async(name)
  let fetched = client.get_collection_async(name).unwrap()
  // The lookup goes through the same `/collections/{id}` endpoint the create
  // response came from, so a wrong path would not find it.
  assert_eq(fetched.id, created.id)
  assert_eq(fetched.name, name)
}

///|
async test "modify_collection renames and replaces metadata" {
  guard chroma_endpoint() is Some(_) else { return }
  let client = live_client()
  let name = unique_name("modify")
  let renamed = unique_name("modify-renamed")
  // Wrapped for the same reason as the other cleanups: cancelling the test
  // must not cancel the delete that removes the collection.
  defer @async.protect_from_cancel() <| () => {
    client.delete_collection_async(renamed) catch {
      _ => ()
    }
  }
  ignore(
    client.get_or_create_collection_async(
      name,
      config=CollectionConfig::new(metadata=[("keep", MString("yes"))]),
    ),
  )
  // `new_metadata` is the field name the server actually reads; sending
  // `metadata` is silently ignored, and nothing but a live server catches it.
  client.modify_collection_async(
    name,
    new_name=Some(renamed),
    metadata=Some([("topic", MString("changed"))]),
  )
  let modified = client.get_collection_async(renamed).unwrap()
  assert_eq(modified.name, renamed)
  assert_eq(modified.metadata, [("topic", MString("changed"))])
}

///|
async test "peek returns at most the limit it is given" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("peek", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("a", [1.0, 0.0]),
      Record::of_embedding("b", [0.0, 1.0]),
      Record::of_embedding("c", [1.0, 1.0]),
    ])
    // `peek` posts to `/get` with a limit, so the server is what decides the
    // page size: asking for 2 of the 3 records has to come back with 2.
    let peeked = client.peek_async(collection.id, limit=2)
    assert_eq(peeked.ids.length(), 2)
    assert_eq(client.peek_async(collection.id, limit=99).ids.length(), 3)
  })
}

///|
async test "create_database is what makes a fresh namespace writable" {
  guard chroma_endpoint() is Some(_) else { return }
  // A database is not created on demand: writing into a missing one is a 400.
  // This is the one call that prepares the namespace. It is used by
  // `isolated_client` on every isolated test, but the 409 path and the
  // "now writable" claim were never asserted. Names are random per run, so a
  // leftovers from an interrupted run cannot turn the first call into a 409.
  let name = isolated_name("create-database")
  let client = ChromaClient::new(
    AsyncHttpTransport::new(),
    config=Config::new(
      endpoint=chroma_endpoint().unwrap(),
      tenant=name + "-tenant",
      database=name,
    ),
  )
  client.create_database_async()
  // Creating it again is a 409, and callers rely on being able to tell that
  // apart from a real failure.
  let error = try_async(() => client.create_database_async())
  match error {
    Api(error) => assert_eq(error.status, 409)
    _ => fail("expected a 409, got " + error.to_string())
  }
  // The proof that the database exists is that a write into it succeeds: a
  // missing database answers 400 here. This one is disposable, so the name can
  // be picked freely.
  let collection = client.create_collection_async(
    "chroma-client-created-db-" + name,
  )
  assert_eq(client.count_async(collection.id), 0)
  assert_eq(client.count_collections_async(), 1)
}

///|
async test "preflight and identity answer on a plain server" {
  guard chroma_endpoint() is Some(_) else { return }
  let client = live_client()
  // A server that does not implement pre-flight answers 404; both outcomes
  // are "nothing to see", but a 5xx or a decode failure is not.
  let checks = client.preflight_async() catch {
    ChromaError::Api(error) if error.status == 404 => return
    error => raise error
  }
  ignore(checks.max_batch_size)
  // `auth/identity` returns an empty object without authentication, which
  // decodes to blank fields rather than failing.
  let identity = client.identity_async()
  ignore(identity.user_id)
}

///|
async test "get returns only the columns include asks for" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("get-include", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("a", [1.0, 0.0], metadata=[("k", MString("v"))]).with_document(
        "hello",
      ),
    ])
    // `ids_only` must not come back with documents or metadatas: the server
    // decides which columns exist, so this is the one place the include array
    // is really exercised. Absent columns are padded with one None / [] cell
    // per id, so length is 1 even though no value came back.
    let ids_only = client.get_async(
      collection.id,
      include_fields=Include::ids_only(),
    )
    assert_eq(ids_only.ids, ["a"])
    assert_eq(ids_only.documents, [None])
    assert_eq(ids_only.metadatas, [[]])
    // `Include::all()` brings the vector back.
    let everything = client.get_async(
      collection.id,
      include_fields=Include::all(),
    )
    assert_eq(everything.embeddings[0], Some([1.0, 0.0]))
    assert_eq(everything.metadatas[0], [("k", MString("v"))])
  })
}

///|
async test "get pages with limit and offset past the page size" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("paging", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("a", [1.0, 0.0]),
      Record::of_embedding("b", [0.9, 0.1]),
      Record::of_embedding("c", [0.0, 1.0]),
    ])
    // chroma-go's documented paging pattern: an offset larger than the page.
    let page = client.get_async(
      collection.id,
      filter=Filter::new(limit=Some(1), offset=Some(2)),
      include_fields=Include::ids_only(),
    )
    assert_eq(page.ids.length(), 1)
    let first = client.get_async(
      collection.id,
      filter=Filter::new(limit=Some(2)),
      include_fields=Include::ids_only(),
    )
    assert_eq(first.ids.length(), 2)
  })
}

///|
async test "a filter built with with_metadata accumulates keys" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("filter-accumulate", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("both", [1.0, 0.0], metadata=[
        ("topic", MString("ai")),
        ("lang", MString("moonbit")),
      ]),
      Record::of_embedding("topic-only", [1.0, 0.0], metadata=[
        ("topic", MString("ai")),
        ("lang", MString("rust")),
      ]),
    ])
    // chroma-go's `WithWhere(EqString(..))` options stack; the second key must
    // narrow the first rather than replace it.
    let filtered = client.get_async(
      collection.id,
      filter=Filter::new()
        .with_metadata("topic", MString("ai"))
        .with_metadata("lang", MString("moonbit")),
    )
    assert_eq(filtered.ids, ["both"])
  })
}

///|
async test "update with a where clause patches the records it names" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("update-where", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("a", [1.0, 0.0], metadata=[("k", MString("old"))]),
      Record::of_embedding("b", [0.0, 1.0], metadata=[("k", MString("old"))]),
    ])
    // An update that names records by `where` instead of `ids`: the server
    // has to accept the clause on the update model.
    client.update_async(
      collection.id,
      [
        {
          id: "a",
          document: None,
          embedding: None,
          metadata: [("k", MString("new"))],
        },
      ],
      filter=Filter::new(where_clause=Some(where_eq("k", MString("old")))),
    )
    let fetched = client.get_async(
      collection.id,
      filter=Filter::new(ids=["a"]),
      include_fields=Include::get_default(),
    )
    assert_eq(fetched.metadatas[0], [("k", MString("new"))])
  })
}

///|
async test "delete honours a limit together with a where clause" {
  guard chroma_endpoint() is Some(_) else { return }
  with_collection("delete-limit", (client, collection) => {
    client.add_async(collection.id, [
      Record::of_embedding("a", [1.0, 0.0], metadata=[("k", MString("x"))]),
      Record::of_embedding("b", [0.9, 0.1], metadata=[("k", MString("x"))]),
    ])
    // Chroma only accepts `limit` on a delete that also carries a clause;
    // sending it without one is a 400 the client refuses locally.
    client.delete_async(
      collection.id,
      filter=Filter::new(
        where_clause=Some(where_eq("k", MString("x"))),
        limit=Some(1),
      ),
    )
    assert_eq(client.count_async(collection.id), 1)
  })
}

///|
async test "create_collection sends the configuration it was given" {
  guard chroma_endpoint() is Some(_) else { return }
  let client = live_client()
  let name = unique_name("config")
  // Wrapped so the cleanup still runs when the test is cancelled: the
  // compiler rejects an async call reached straight from `defer`.
  defer @async.protect_from_cancel() <| () => {
    client.delete_collection_async(name) catch {
      _ => ()
    }
  }
  // `configuration` is forwarded verbatim, so a space the server knows about
  // has to come back on the collection it created.
  let collection = client.create_collection_async(
    name,
    config=CollectionConfig::new(
      configuration=Some(@json.parse("{\"hnsw\":{\"space\":\"cosine\"}}")),
    ),
  )
  let fetched = client.get_collection_async(name).unwrap()
  assert_eq(fetched.id, collection.id)
  let configuration = fetched.configuration.stringify()
  assert_true(configuration.contains("cosine"))
}

///|
async test "an error status carries the server's message" {
  guard chroma_endpoint() is Some(_) else { return }
  // A malformed id makes Chroma answer 400 with a JSON envelope; the client
  // must surface that as a parsed `Api` error rather than a bare status.
  let client = live_client()
  let error = try_async(() => {
    client.add_async("not-a-uuid", [Record::of_embedding("a", [1.0])])
  })
  match error {
    ChromaError::Api(error) => {
      assert_true(error.status == 400 || error.status == 404)
      assert_true(error.message != "")
    }
    _ => fail("expected a parsed API error, got " + error.to_string())
  }
}

///|
/// Runs an async thunk and hands back whatever it raised.
///
/// The declared type is the error rather than `Result[Unit, ChromaError]`: a
/// failable API spells failure as `raise`, and `Result` here would trip
/// `result_error_return` under `moon check --deny-warn` (see `scripts/ci.sh`).
/// Annotating the return type at the call site is what narrows the catch-all
/// arm below, so the `catch` does not quietly swallow unrelated failures.
async fn try_async(f : async () -> Unit raise ChromaError) -> ChromaError {
  let result = Ok(f()) catch { error => Err(error) }
  match result {
    Ok(_) => ChromaError::Decode("the call was expected to fail")
    Err(error) => error
  }
}

///|
/// The endpoint of the Chroma server under test, or `None` when the suite
/// should be skipped.
///
/// These tests only run when `CHROMA_ENDPOINT` is set. That keeps
/// `moon test` green on a laptop with no Docker daemon and on the GitHub
/// Actions matrix (macOS and Windows do not get a Chroma container), while CI
/// jobs that do start a server opt in by exporting the variable.
fn chroma_endpoint() -> String? {
  @env.get_env_var("CHROMA_ENDPOINT")
}

///|
/// Builds a client pointed at the server under test.
fn live_client() -> ChromaClient[AsyncHttpTransport] {
  let endpoint = chroma_endpoint().unwrap()
  ChromaClient::new(AsyncHttpTransport::new(), config=Config::new(endpoint~))
}

///|
/// A client in a tenant/database of its own, created on the way.
///
/// Use it for any assertion about the *set* of collections (`collections_count`,
/// the listing): `default_database` is shared with every concurrently running
/// test in this file, so its totals go up and down mid-test and a count
/// compared across two requests is meaningless there.
///
/// The database is created explicitly rather than left to Chroma: creating a
/// collection in a database that does not exist is a 400, so a lazily created
/// database would only work once and then fail on every re-run against the
/// same server.
async fn isolated_client(tag : String) -> ChromaClient[AsyncHttpTransport] {
  let endpoint = chroma_endpoint().unwrap()
  let name = isolated_name(tag)
  let client = ChromaClient::new(
    AsyncHttpTransport::new(),
    config=Config::new(endpoint~, tenant=name + "-tenant", database=name),
  )
  client.create_database_async() catch {
    // A 409 from an earlier run is fine: the database exists and is empty for
    // this test either way.
    ChromaError::Api(error) if error.status == 409 => ()
    error => raise error
  }
  client
}

///|
/// A tenant/database name nothing else uses.
///
/// The run id keeps CI runs apart; the random suffix keeps re-runs apart, which
/// matters because Chroma refuses to create a database that already exists and
/// the leftover from the previous run survives on a long-lived server.
fn isolated_name(tag : String) -> String {
  let run = match @env.get_env_var("CHROMA_TEST_RUN_ID") {
    Some(value) if value != "" => value
    _ => "local"
  }
  sanitize(
    "chroma-client-" +
    tag +
    "-" +
    run +
    "-" +
    @random.Rand::chacha8().uint64().to_string(),
  )
}

///|
/// A collection name that no other run can collide with.
///
/// A shared server (the CI sidecar is one) is used by parallel tests, so the
/// name carries a caller-supplied tag plus a run id. The tag keeps a failing
/// test's leftovers identifiable in `list_collections`.
fn unique_name(tag : String) -> String {
  let suffix = match @env.get_env_var("CHROMA_TEST_RUN_ID") {
    Some(value) if value != "" => value
    _ => "local"
  }
  "chroma-client-" + tag + "-" + sanitize(suffix)
}

///|
/// Replaces anything Chroma would reject in a collection name with `-`.
fn sanitize(value : String) -> String {
  let out = StringBuilder()
  for c in value {
    match c {
      'a'..<='z' | 'A'..<='Z' | '0'..<='9' | '-' | '_' => out.write_char(c)
      _ => out.write_char('-')
    }
  }
  out.to_string()
}

///|
/// Creates a collection for one test and deletes it afterwards.
async fn with_collection(
  tag : String,
  body : async (ChromaClient[AsyncHttpTransport], Collection) -> Unit,
) -> Unit {
  let client = live_client()
  let name = unique_name(tag)
  // A leftover collection from an interrupted run would make the test
  // order-dependent, so start from a known-clean slate.
  client.delete_collection_async(name) catch {
    _ => ()
  }
  let collection = client.create_collection_async(name)
  // Cleanup must run even when the body raises, otherwise a failing test
  // leaves a collection behind and the next run sees a different server.
  // Wrapped so the cleanup still runs when the test is cancelled: the
  // compiler rejects an async call reached straight from `defer`.
  defer @async.protect_from_cancel() <| () => {
    client.delete_collection_async(name) catch {
      _ => ()
    }
  }
  body(client, collection)
}
