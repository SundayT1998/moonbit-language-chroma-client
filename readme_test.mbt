///|
/// The code blocks in `README.mbt.md`, compiled.
///
/// Every published example lives here too, so `moon check` fails when the
/// README drifts from the API. The code is the README's own text, copied
/// verbatim and namespace-qualified: the fence says `ChromaClient`, this file
/// says `@chroma-client.ChromaClient`. Nothing is renamed and nothing is
/// dropped, so a block that stops compiling is a README bug rather than a
/// drift between two versions of the same example.
///
/// The functions are never called: this file is a type check, not a test of a
/// running server. The README's `quick_start` keeps the `_readme_` prefix
/// because the block declares its own `client`, and this file's other blocks
/// declare a `client` parameter of their own.

///|
async fn _readme_quick_start() -> Unit raise @chroma-client.ChromaError {
  // `@chroma-client.AsyncHttpTransport` is bundled; point the config at your Chroma server.
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.AsyncHttpTransport::new(),
    config=@chroma-client.Config::new(endpoint="http://localhost:8000"),
  )
  let collection = client.get_or_create_collection_async("notes")
  // Chroma 1.x stores vectors, not text: every record needs coordinates.
  client.add_async(collection.id, [
    @chroma-client.Record::of_embedding("r1", [1.0, 0.0, 0.0]).with_document(
      "MoonBit is a language for the web",
    ),
    @chroma-client.Record::of_embedding("r2", [0.0, 1.0, 0.0]).with_document(
      "Chroma stores embeddings",
    ),
  ])
  let result = client.query_embeddings_async(
    collection.id,
    [[1.0, 0.0, 0.0]],
    n_results=2,
  )
  for id in result.ids {
    println(id)
  }
}

///|
async fn query_with_everything(
  client : @chroma-client.ChromaClient[@chroma-client.AsyncHttpTransport],
  collection_id : String,
) -> Unit raise @chroma-client.ChromaError {
  ignore(
    client.query_embeddings_async(
      collection_id,
      [[0.1, 0.9, 0.0]],
      n_results=5,
      include_fields=@chroma-client.Include::all(),
    ),
  )
}

///|
async fn filtered_get(
  client : @chroma-client.ChromaClient[@chroma-client.AsyncHttpTransport],
  collection_id : String,
) -> Unit raise @chroma-client.ChromaError {
  let filter = @chroma-client.Filter::new()
    .with_metadata("source", @chroma-client.MString("handbook"))
    .with_limit(20)
  ignore(client.get_async(collection_id, filter~))
}

///|
let greeting : @chroma-client.MetadataValue = @chroma-client.MString("hello")

///|
let answer : @chroma-client.MetadataValue = @chroma-client.MInt(42)

///|
let ratio : @chroma-client.MetadataValue = @chroma-client.MFloat(0.5)

///|
let pinned : @chroma-client.MetadataValue = @chroma-client.MBool(true)

///|
let nothing : @chroma-client.MetadataValue = @chroma-client.MNull

///|
let authed_client : @chroma-client.ChromaClient[
  @chroma-client.AsyncHttpTransport,
] = @chroma-client.ChromaClient::new(
  @chroma-client.AsyncHttpTransport::new(),
  config=@chroma-client.Config::new()
    .with_token("my-api-token")
    .with_basic_auth("user", "password"),
)

///|
let timed_client : @chroma-client.ChromaClient[
  @chroma-client.AsyncHttpTransport,
] = @chroma-client.ChromaClient::new(
  @chroma-client.AsyncHttpTransport::new(),
  config=@chroma-client.Config::new(
    endpoint="http://localhost:8000",
    timeout_ms=500,
  ),
)

///|
let timed_sync_client : @chroma-client.ChromaClient[
  @chroma-client.TimeoutTransport[@chroma-client.MemoryTransport],
] = @chroma-client.ChromaClient::new(
  @chroma-client.TimeoutTransport::new(
    @chroma-client.MemoryTransport::new(),
    5000,
  ),
)

///|
let timed_async_client : @chroma-client.ChromaClient[
  @chroma-client.TimeoutAsyncTransport[@chroma-client.AsyncHttpTransport],
] = @chroma-client.ChromaClient::new(
  @chroma-client.TimeoutAsyncTransport::new(
    @chroma-client.AsyncHttpTransport::new(),
    5000,
  ),
)

///|
fn count_and_preview(
  client : @chroma-client.ChromaClient[@chroma-client.MemoryTransport],
  collection_id : String,
) -> Unit raise @chroma-client.ChromaError {
  let total = client.count(collection_id)
  let sample = client.peek(collection_id, limit=5)
  println(
    total.to_string() + " records, showing " + sample.ids.length().to_string(),
  )
}

///|
fn rename_collection(
  client : @chroma-client.ChromaClient[@chroma-client.MemoryTransport],
) -> Unit raise @chroma-client.ChromaError {
  client.modify_collection(
    "notes",
    new_name=Some("notes-v2"),
    metadata=Some([("topic", @chroma-client.MString("docs"))]),
  )
}

///|
async fn page(
  client : @chroma-client.ChromaClient[@chroma-client.AsyncHttpTransport],
  collection_id : String,
) -> Unit raise @chroma-client.ChromaError {
  ignore(
    client.get_async(
      collection_id,
      filter=@chroma-client.Filter::new(limit=Some(100), offset=Some(200)),
      include_fields=@chroma-client.Include::get_default(),
    ),
  )
}

///|
let with_text : @chroma-client.Record = @chroma-client.Record::of_embedding(
  "r1",
  [1.0, 0.0],
).with_document("hello")

///|
let with_vector : @chroma-client.Record = @chroma-client.Record::of_document(
  "r2", "world",
).with_embedding([0.0, 1.0])

///|
let with_metadata : @chroma-client.Record = @chroma-client.Record::of_embedding(
  "r3",
  [1.0, 1.0],
).with_metadata([("source", @chroma-client.MString("handbook"))])

///|
fn report(
  result : Result[@chroma-client.QueryResult, @chroma-client.ChromaError],
) -> Unit {
  match result {
    Err(@chroma-client.Transport(message)) =>
      println("could not send: " + message)
    Err(api_error) =>
      if api_error.status_code() == Some(404) {
        println("nothing there")
      } else if api_error.is_retryable() {
        println("429 or 5xx, worth trying again: " + api_error.message())
      } else {
        println(api_error.message())
      }
    Ok(value) => println(value.ids.length().to_string() + " rows")
  }
}

///|
let retrying_client : @chroma-client.ChromaClient[
  @chroma-client.AsyncRetryTransport[@chroma-client.AsyncHttpTransport],
] = @chroma-client.ChromaClient::new(
  @chroma-client.AsyncRetryTransport::new(
    @chroma-client.AsyncHttpTransport::new(),
    policy=@chroma-client.RetryPolicy::new(
      enabled=true,
      max_attempts=3,
      initial_delay_ms=200,
      max_delay_ms=5000,
      backoff_factor=2.0,
    ),
  ),
)

///|
fn retry_with_logging(
  transport : @chroma-client.MemoryTransport,
) -> @chroma-client.RetryTransport[@chroma-client.MemoryTransport] {
  @chroma-client.RetryTransport::new(
    transport,
    policy=@chroma-client.RetryPolicy::new(enabled=true),
  ).on_retry((attempt, delay_ms, error) => {
    println(
      "retry " +
      attempt.to_string() +
      " in " +
      delay_ms.to_string() +
      "ms: " +
      error.to_string(),
    )
  })
}

///|
/// Touches every README item once.
///
/// The examples exist to be compiled, and `moon check --deny-warn` is what
/// makes that a gate: an unused function or `let` is a warning, so the test
/// below references each of them and the CI check stays meaningful. It runs
/// no request and starts no server.
test "readme examples are covered by a test attribute" {
  assert_eq(@chroma-client.MetadataValue::MInt(42), answer)
  assert_eq(greeting, @chroma-client.MString("hello"))
  assert_eq(ratio, @chroma-client.MFloat(0.5))
  assert_eq(pinned, @chroma-client.MBool(true))
  assert_eq(nothing, @chroma-client.MNull)
  // The blocks whose value is the request they build: referencing the
  // function is what keeps them from being reported as dead code.
  let _ = _readme_quick_start
  let _ = _write_in_chunks_example
  let _ = query_with_everything
  let _ = filtered_get
  let _ = count_and_preview
  let _ = page
  let _ = report
  let _ = retry_with_logging
  let _ = rename_collection
  let _ = authed_client
  let _ = timed_client
  let _ = timed_sync_client
  let _ = timed_async_client
  let _ = retrying_client
  let _ = with_text
  let _ = with_vector
  let _ = with_metadata
}

///|
/// The chunked-write example from `docs/protocol-constraints.md`.
///
/// `preflight` is a synchronous call and `add_async` is not, so the two cannot
/// share one client instance: an `AsyncTransport` implements `send_async` only
/// and a `Transport` implements `send` only. The snippet in the doc is the
/// synchronous path end to end; this one pins the async path after it.
async fn _write_in_chunks_example() -> Unit raise @chroma-client.ChromaError {
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.AsyncHttpTransport::new(),
  )
  let collection = client.get_or_create_collection_async("notes")
  let records : Array[@chroma-client.Record] = []
  // 0 means "one request"; a caller that knows the server's limit passes it
  let options = @chroma-client.WriteOptions::new(max_batch_size=500)
  client.add_async(collection.id, records, options~, on_chunk=(sent, total) => {
    println(sent.to_string() + "/" + total.to_string() + " written")
  })
}
