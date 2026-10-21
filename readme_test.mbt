///|
/// The code blocks in `README.mbt.md`, compiled.
///
/// Every published example lives here too, so `moon check` fails when the
/// README drifts from the API. Some names are renamed to avoid clashing with
/// each other (`authed_client`, `timed_client`, ...); the calls themselves are
/// the ones the README shows.
///
/// The functions are never called: this file is a type check, not a test of a
/// running server, so every item is prefixed with `_` ... except the ones the
/// test attribute below keeps alive.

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
async fn _readme_query_with_everything(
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
async fn _readme_filtered_get(
  client : @chroma-client.ChromaClient[@chroma-client.AsyncHttpTransport],
  collection_id : String,
) -> Unit raise @chroma-client.ChromaError {
  let filter = @chroma-client.Filter::new()
    .with_metadata("source", @chroma-client.MString("handbook"))
    .with_limit(20)
  ignore(client.get_async(collection_id, filter~))
}

///|
let _readme_greeting : @chroma-client.MetadataValue = @chroma-client.MString(
  "hello",
)

///|
let _readme_answer : @chroma-client.MetadataValue = @chroma-client.MInt(42)

///|
let _readme_ratio : @chroma-client.MetadataValue = @chroma-client.MFloat(0.5)

///|
let _readme_pinned : @chroma-client.MetadataValue = @chroma-client.MBool(true)

///|
let _readme_nothing : @chroma-client.MetadataValue = @chroma-client.MNull

///|
let _readme_authed_client : @chroma-client.ChromaClient[
  @chroma-client.AsyncHttpTransport,
] = @chroma-client.ChromaClient::new(
  @chroma-client.AsyncHttpTransport::new(),
  config=@chroma-client.Config::new()
    .with_token("my-api-token")
    .with_basic_auth("user", "password"),
)

///|
let _readme_timed_client : @chroma-client.ChromaClient[
  @chroma-client.AsyncHttpTransport,
] = @chroma-client.ChromaClient::new(
  @chroma-client.AsyncHttpTransport::new(),
  config=@chroma-client.Config::new(
    endpoint="http://localhost:8000",
    timeout_ms=500,
  ),
)

///|
let _readme_timed_sync_client : @chroma-client.ChromaClient[
  @chroma-client.TimeoutTransport[@chroma-client.MemoryTransport],
] = @chroma-client.ChromaClient::new(
  @chroma-client.TimeoutTransport::new(
    @chroma-client.MemoryTransport::new(),
    5000,
  ),
)

///|
let _readme_timed_async_client : @chroma-client.ChromaClient[
  @chroma-client.TimeoutAsyncTransport[@chroma-client.AsyncHttpTransport],
] = @chroma-client.ChromaClient::new(
  @chroma-client.TimeoutAsyncTransport::new(
    @chroma-client.AsyncHttpTransport::new(),
    5000,
  ),
)

///|
fn _readme_count_and_preview(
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
async fn _readme_page(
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
let _readme_with_text : @chroma-client.Record = @chroma-client.Record::of_embedding(
  "r1",
  [1.0, 0.0],
).with_document("hello")

///|
let _readme_with_vector : @chroma-client.Record = @chroma-client.Record::of_document(
  "r2", "world",
).with_embedding([0.0, 1.0])

///|
let _readme_with_metadata : @chroma-client.Record = @chroma-client.Record::of_embedding(
  "r3",
  [1.0, 1.0],
).with_metadata([("source", @chroma-client.MString("handbook"))])

///|
fn _readme_report(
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
let _readme_retrying_client : @chroma-client.ChromaClient[
  @chroma-client.RetryTransport[@chroma-client.AsyncHttpTransport],
] = @chroma-client.ChromaClient::new(
  @chroma-client.RetryTransport::new(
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
fn _readme_retry_with_logging(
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
/// Keeps the examples above from being dead code: the point is that they
/// compile, and an unused `let` would collapse at compile time anyway.
test "readme examples are covered by a test attribute" {
  assert_eq(@chroma-client.MetadataValue::MInt(42), _readme_answer)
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
