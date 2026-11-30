# SundayT1998/chroma-client

A [Chroma](https://www.trychroma.com/) vector-database client for MoonBit.

Chroma is the embedding database commonly used behind retrieval-augmented
generation (RAG) pipelines. `chroma-client` speaks Chroma's **v2 HTTP API**
so MoonBit programs can create collections, add and query documents, and
manage records without leaving the language.

## Docs

The README is the entry point; everything longer lives in [`docs/`](docs/):

- [`docs/CONTRIBUTING.md`](docs/CONTRIBUTING.md) — setup, the checks a change
  has to pass, the two test layers, code style, commit and PR conventions.
- [`docs/chroma-api-coverage.md`](docs/chroma-api-coverage.md) — which Chroma
  v2 endpoints the client covers, which it deliberately does not, and why.
- [`docs/protocol-constraints.md`](docs/protocol-constraints.md) — the rules
  Chroma imposes that a thin endpoint wrapper gets wrong (columnar records,
  batch limits, destructive filters, `where` spelling, short query rows), with
  the input/output of each and where it is enforced.
- [`docs/serialization-perf.md`](docs/serialization-perf.md) — what a large
  record batch costs to serialize, and why the write path is not streamed.

## Design

The library builds requests and decodes responses, and delegates the actual
sockets to a trait. It ships the transport real applications use —
`AsyncHttpTransport`, backed by `moonbitlang/async/http` — and leaves the trait
open so an application with its own HTTP stack can plug it in. There are two
traits:

- `AsyncTransport` — asynchronous, with `async fn send_async`. This is the one
  the bundled `AsyncHttpTransport` implements, because
  `moonbitlang/async/http` only offers `async` functions and an `async` call
  cannot be made from a synchronous one.

- `Transport` — synchronous. `MemoryTransport` implements it, so scripted
  responses cover the whole request/response cycle in ordinary `moon test`
  runs.

Every public method exists in both flavours: `client.add(...)` is synchronous,
`client.add_async(...)` is asynchronous. Choosing between them is choosing
which trait your transport implements and whether your call site is `async`.

The library ships its own transport, `AsyncHttpTransport`, backed by
`moonbitlang/async/http`: a Chroma client that cannot reach a server is not
useful, and native + wasm both run on the async stack the ecosystem already
has. Callers get a working client out of the box, and the transport is:

- **portable** — the same code runs on `native`, `wasm` and `js`. The
  transport limits the library to the backends `moonbitlang/async` supports;
  `wasm-gc` has no async runtime yet, so it is not a supported target;
- **testable** — `MemoryTransport` implements the synchronous `Transport` and
  replays scripted responses, so the whole request/response cycle is covered by
  ordinary `moon test` runs without a server;
- **replaceable** — `AsyncTransport` is a two-method-wide seam, so an
  application that already owns an HTTP stack can plug it in instead of using
  the bundled one.

## Install

```bash
moon add SundayT1998/chroma-client
```

## Quick start

```moonbit nocheck
///|
async fn quick_start() -> Unit raise ChromaError {
  // AsyncHttpTransport is bundled; point the config at your Chroma server.
  let client = ChromaClient::new(
    AsyncHttpTransport::new(),
    config=Config::new(endpoint="http://localhost:8000"),
  )
  let collection = client.get_or_create_collection_async("notes")
  // Chroma 1.x stores vectors, not text: every record needs coordinates.
  client.add_async(collection.id, [
    Record::of_embedding("r1", [1.0, 0.0, 0.0]).with_document(
      "MoonBit is a language for the web",
    ),
    Record::of_embedding("r2", [0.0, 1.0, 0.0]).with_document(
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
```

`AsyncHttpTransport` ships with the library (see [Native transport](#native-transport)),
so most callers never write a transport. If your application already owns an
HTTP stack, implement `AsyncTransport` instead — see
[Adding a real transport](#adding-a-real-transport).

> **Chroma 1.x has no server-side embedding.** An `add` whose records carry
> documents but no vectors is rejected by the server, so the client refuses it
> locally and points at `Record::with_embedding`. Produce the vectors with
> whatever embedding model you already use; `Record::of_document(...).with_embedding(vec)`
> is the usual shape.

## Choosing what a query returns

`QueryResult` mirrors Chroma's `include` field:

```moonbit nocheck
///|
async fn query_with_everything(
  client : ChromaClient[AsyncHttpTransport],
  collection_id : String,
) -> Unit raise ChromaError {
  ignore(
    client.query_embeddings_async(
      collection_id,
      [[0.1, 0.9, 0.0]],
      n_results=5,
      include_fields=Include::all(),
    ),
  )
}
```

`Include::default()` returns documents, metadata and distances — the query
default, and the same one chroma-go documents. `Include::get_default()` is the
`get` default (documents and metadata; a get has no distances to report),
`Include::all()` adds embeddings, and `Include::ids_only()` returns just ids.

The two defaults are not interchangeable: `get`, `get_async` and `peek` all
post to `POST /get`, which Chroma rejects when the body asks for `distances`
(`distances are not supported in get`). They therefore default to
`Include::get_default()`; only `query_embeddings` defaults to
`Include::default()`.

## Filtering

`Filter` carries Chroma's `where` / `where_document` clauses plus the record
ids, limit and offset an operation may take — the same five pieces chroma-go
spells as `WithWhere`, `WithWhereDocument`, `WithIDs`, `WithLimit` and
`WithOffset`:

```moonbit nocheck
///|
async fn filtered_get(
  client : ChromaClient[AsyncHttpTransport],
  collection_id : String,
) -> Unit raise ChromaError {
  let filter = Filter::new()
    .with_metadata("source", MString("handbook"))
    .with_limit(20)
  ignore(client.get_async(collection_id, filter~))
}
```

`with_metadata` is a one-key equality test. Repeated calls accumulate the way
chroma-go's `WithWhere(EqString(..))` options do — the clause above is
`{"source": {"$eq": "handbook"}}`, and adding a second key narrows the result
rather than replacing the first. For anything richer, the `where_*` helpers
build the JSON chroma-go's typed clauses build:

```moonbit nocheck
///|
let clause = where_and([
  where_eq("topic", MString("ai")),
  where_gt("year", MInt(2020)),
])

///|
let text_clause = where_document_or([
  where_document_contains("moon"),
  where_document_regex("chroma.*client"),
])
```

| chroma-go | here |
| --- | --- |
| `EqString(k, v)` / `EqInt` / `EqFloat` / `EqBool` | `where_eq(k, MString(v))` / `where_eq(k, MInt(v))` … |
| `NotEq*` | `where_ne` |
| `GtInt`, `GtFloat`, `Lt*`, `Gte*`, `Lte*` | `where_gt`, `where_lt`, `where_gte`, `where_lte` |
| `InString`, `InInt`, … | `where_in(k, [MString(..), ..])` |
| `And(...)`, `Or(...)` | `where_and([..])`, `where_or([..])` |
| `Contains(t)`, `NotContains(t)`, `Regex(t)` | `where_document_contains` / `_not_contains` / `_regex` |
| `AndDocument`, `OrDocument` | `where_document_and`, `where_document_or` |

The helpers are plain `Json` builders, so a clause the table does not cover can
be written by hand and passed to `Filter::new(where_clause=Some(...))`.

## Metadata types

Chroma accepts only scalar metadata. `MetadataValue` models that directly:

```moonbit nocheck
///|
let greeting : MetadataValue = MString("hello")

///|
let answer : MetadataValue = MInt(42)

///|
let ratio : MetadataValue = MFloat(0.5)

///|
let pinned : MetadataValue = MBool(true)

///|
let nothing : MetadataValue = MNull
```

Collections and records take a `Metadata` value, which is an ordered list of
`(key, MetadataValue)` pairs.

## Adding a real transport

Implement `AsyncTransport` against whatever HTTP stack you use. With
`moonbitlang/async/http`, the whole transport is a dozen lines:

```moonbit nocheck
///|
impl AsyncTransport for MyTransport with fn send_async(self, request) {
  let headers : @ah.Headers = Map([])
  for entry in request.headers {
    let (key, value) = entry
    headers[key] = value
  }
  let payload : &@aio.Data = match request.body {
    Some(body) => body
    None => ""
  }
  let (response, response_body) = @ah.request(
    request.url,
    my_method(request.verb),
    headers,
    payload,
  )
  let out_headers : Map[String, String] = Map([])
  for entry in response.headers {
    let (key, value) = entry
    out_headers[key.to_string().to_lower()] = value
  }
  { status: response.code, headers: out_headers, body: response_body.text(), }
}
```

`Request` carries the verb, URL, headers and optional JSON body; the transport
only has to return a `Response`.

That is exactly what the bundled `AsyncHttpTransport` does; its source is
`async_http_transport.mbt`. With `moonbitlang/async/http` the `impl` alone is
not enough: MoonBit also needs an `extend` declaration to make the method
callable:

```moonbit nocheck
///|
pub extend MyTransport with AsyncTransport::{send_async}
```

The `extend` line has to sit next to the `impl` in the same file; see
`async_http_transport.mbt` for the authoritative version of both.

## Native transport

`AsyncHttpTransport` (in the library) is wired to `moonbitlang/async/http`,
which is the only HTTP client in the ecosystem that runs on `native`:

```bash
moon run cmd/main --target native -- http://localhost:8000 my-collection
```

It creates a collection, adds vectors, counts, queries with distances, applies
a metadata filter, and deletes the collection — a full round-trip against a
real server, and the fastest way to check that a local Chroma is reachable.

For a long-lived application, hold one `@ah.Client` open and reuse it rather
than connecting per request: `@ah.Client` keeps the connection alive, while
the example's `@ah.request` helper does not.

## Authentication

`Config` carries the headers every request shares. The common schemes have
shorthands so they do not have to be spelled out by hand:

```moonbit nocheck
///|
let authed_client = ChromaClient::new(
  AsyncHttpTransport::new(),
  config=Config::new()
    .with_token("my-api-token")
    .with_basic_auth("user", "password"),
)
```

`with_headers` merges a whole map, and `with_header` sets a single value.
All four return a copy, so the original configuration is never mutated.

## Timeouts

The client builds and decodes; the transport owns the socket. So the client
cannot cancel a read by itself — that is the HTTP stack's job. The deadline
travels as `x-chroma-timeout-ms`, and **the bundled `AsyncHttpTransport`
honours it** with a real `@async.with_timeout` around the whole exchange
(connect, send, read). A timeout surfaces as `ChromaError::Transport`.

The simplest way to set one is on the config; the default is 30 seconds, and a
`timeout_ms` of `0` or less means "no deadline":

```moonbit nocheck
///|
let timed_client = ChromaClient::new(
  AsyncHttpTransport::new(),
  config=Config::new(endpoint="http://localhost:8000", timeout_ms=500),
)
```

`Config::timeout_ms` is stamped on every request by the client itself, as
`x-chroma-timeout-ms`, so the value reaches the transport whether or not you
wrap anything — a transport that ignores the header just has no deadline. It
is a **per-attempt** deadline: when retries are enabled, each attempt gets the
full budget and the backoff waits happen outside it, so a call can take longer
than `timeout_ms` in total. To change the value after construction,
`Config::with_timeout_ms(ms)` returns a copy (`<= 0` turns it off); to build a
transport straight from a config, `AsyncHttpTransport::from_config(config)`
returns a `TimeoutAsyncTransport` wrapping it.

`TimeoutTransport` is the synchronous counterpart — it wraps `Transport`, so it
composes with `MemoryTransport` or your own stack. **It does not fit
`AsyncHttpTransport`**, which needs an `AsyncTransport`: the type checker
refuses that mix rather than silently ignoring the deadline, which is why the
example above passes the config instead.

```moonbit nocheck
///|
let timed_sync_client = ChromaClient::new(
  TimeoutTransport::new(MemoryTransport::new(), 5000),
)
```

For the async side there is `TimeoutAsyncTransport`, which is what
`AsyncHttpTransport::from_config` returns:

```moonbit nocheck
///|
let timed_async_client = ChromaClient::new(
  TimeoutAsyncTransport::new(AsyncHttpTransport::new(), 5000),
)
```

## Counting and previewing

```moonbit nocheck
///|
fn count_and_preview(
  client : ChromaClient[MemoryTransport],
  collection_id : String,
) -> Unit raise ChromaError {
  let total = client.count(collection_id)
  let sample = client.peek(collection_id, limit=5)
  println(
    total.to_string() + " records, showing " + sample.ids.length().to_string(),
  )
}
```

`peek` is a `get` with one page and no filter: it posts to `POST /get` with
`limit` and `include` and nothing else, so it cannot take a `where` clause —
use `get_async(collection_id, filter=...)` for that. `limit` defaults to `10`
and is clamped to `PEEK_LIMIT` (`1..=100`) so a preview can never turn into a
full scan. `include_fields` defaults to `Include::get_default()` — documents
and metadata, the same default as `get`, because `peek` posts to `POST /get`
and Chroma rejects that endpoint when it carries `distances`. Pass
`include_fields=Include::all()` when you want the vectors too.

## Renaming and re-tagging a collection

`modify_collection` updates the name, the metadata, or both:

```moonbit nocheck
///|
fn rename_collection(
  client : ChromaClient[MemoryTransport],
) -> Unit raise ChromaError {
  client.modify_collection(
    "notes",
    new_name=Some("notes-v2"),
    metadata=Some([("topic", MString("docs"))]),
  )
}
```

The signature is `modify_collection(name, new_name~ : String? = None, metadata~
: Metadata? = None)`. A field left as `None` is left alone — `Some([])` is how
metadata is cleared — and `name` may be the collection's name or its id; a
name is looked up first, because the server's `PUT /collections/{id}` accepts
only an id (`400 Collection ID is not a valid UUIDv4` otherwise). The async
twins are `modify_collection_async` and `get_collection_async`.

## Pagination

`Filter` carries `limit` and `offset`, and they are independent — the same way
chroma-go's `WithLimit(100), WithOffset(200)` pages a result set. Only the signs
are checked locally, so a mistake surfaces as `InvalidArgument` instead of a
round-trip and an opaque 400:

```moonbit nocheck
///|
async fn page(
  client : ChromaClient[AsyncHttpTransport],
  collection_id : String,
) -> Unit raise ChromaError {
  ignore(
    client.get_async(
      collection_id,
      filter=Filter::new(limit=Some(100), offset=Some(200)),
      include_fields=Include::get_default(),
    ),
  )
}
```

`get` takes `include_fields`; it defaults to documents and metadata
(`Include::get_default()`), while `Include::default()` — documents, metadata
and distances — is the query default, matching chroma-go. A `get` never sends
`distances` unless you pass `Include::default()` or `Include::all()` yourself,
and Chroma will then answer with an error.

`query_embeddings` accepts `n_results` and rejects values `<= 0` the same way.
A query carries `where`, `where_document` and `ids` (`Filter::new(ids=[...])`
restricts the search to known records, like chroma-go's `WithIDs`); `limit` and
`offset` have no meaning on a query and are rejected locally. **One query
embedding per call:** Chroma returns one result row per vector, but
`QueryResult` holds one row, so passing a second vector raises `InvalidArgument`
instead of silently returning only the first row's neighbours. Issue one query
per embedding when you have several.

## Records and vectors

Chroma stores a vector for every record; the document, when present, is the
text that vector stands for. The client models that directly:

```moonbit nocheck
///|
// Vector first, text attached afterwards.
let with_text = Record::of_embedding("r1", [1.0, 0.0]).with_document("hello")

///|
// Text first, vector attached afterwards.
let with_vector = Record::of_document("r2", "world").with_embedding([0.0, 1.0])

///|
// Metadata, either way.
let with_metadata = Record::of_embedding("r3", [1.0, 1.0]).with_metadata([
  ("source", MString("handbook")),
])
```

`add` and `upsert` require the vector; `update` does not, because an update
patches a record by id and a missing field means "leave this one alone". It
does require **at least one** of document, embedding or metadata per record:
a record with nothing to patch would produce a request Chroma silently
ignores, so it is refused locally. A batch that `add` would have to reject is
refused before a request is built, so the failure names the record instead of
arriving as a server-side 422.

## Errors

Every fallible call raises `ChromaError`:

- `Transport(String)` — the request could not be sent;
- `Api(ApiError)` — the server answered non-2xx with Chroma's error body;
- `Status(Int, String)` — the server answered non-2xx with a body that is not
  a Chroma error envelope (a proxy page, say);
- `Decode(String)` — the response body was not the expected JSON;
- `InvalidArgument(String)` — the arguments would be rejected by Chroma, so
  nothing was sent.

`ApiError` splits the response so no caller has to parse it again: `status`,
`error_code` (Chroma's short label), `message` (the sentence), `details` (any
extra structure) and the raw `body`. A couple of helpers cover the usual
branches:

```moonbit nocheck
///|
fn report(result : Result[QueryResult, ChromaError]) -> Unit {
  match result {
    Err(Transport(message)) => println("could not send: " + message)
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
```

Note the split: `status_code`, `is_retryable` and `message` live on
`ChromaError`. `ApiError` is the parsed body (`status`, `error_code`,
`message`, `details`, `body`) and has none of those helpers, so match on the
error variant before reaching for them.

## Retrying

Retrying is opt-in: a plain client sends one request and reports what came
back. Wrapping the transport with a `RetryPolicy` turns on retries for 429 and
5xx only — a 4xx is a deterministic answer, so repeating it just burns a
round-trip. Even for those statuses, the default only replays requests that
are safe to repeat: `GET`, `PUT`, the read-only `POST /get` and `/query`, and
the idempotent writes `/upsert` and `/update`. `POST /add`, `/delete` and the
create endpoints are never replayed by default, because a retry could collide
with ids the first attempt stored or remove a second page. Call
`with_non_idempotent_retry()` to opt in explicitly.

```moonbit nocheck
///|
let retrying_client = ChromaClient::new(
  AsyncRetryTransport::new(
    AsyncHttpTransport::new(),
    policy=RetryPolicy::new(
      enabled=true,
      max_attempts=3,
      initial_delay_ms=200,
      max_delay_ms=5000,
      backoff_factor=2.0,
    ),
  ),
)
```

`AsyncRetryTransport` wraps the asynchronous `AsyncTransport` trait, so it
composes with `AsyncHttpTransport` and any other async transport you write;
`RetryTransport` is its synchronous counterpart for `MemoryTransport` and
custom synchronous stacks. Both never sleep themselves. Each retry is announced through
`on_retry(attempt, delay_ms, error)`, and the delay is stamped on the request as
`x-chroma-retry-delay-ms`; the bundled `AsyncHttpTransport` is what actually
waits, before it sends. A transport that ignores the header just re-sends back
to back:

```moonbit nocheck
///|
fn retry_with_logging(
  transport : MemoryTransport,
) -> RetryTransport[MemoryTransport] {
  RetryTransport::new(transport, policy=RetryPolicy::new(enabled=true)).on_retry((
      attempt,
      delay_ms,
      error,
    ) => {
      println(
        "retry " +
        attempt.to_string() +
        " in " +
        delay_ms.to_string() +
        "ms: " +
        error.to_string(),
      )
    },
  )
}
```

For example, in a `js` transport the callback is where `setTimeout` belongs.

## Response size

A response body is read into one `String`, so the client caps it at
`MAX_RESPONSE_BYTES` (32 MiB) and raises `Decode` past it. Truncating would
turn a memory problem into silent data loss, so the client fails loudly
instead; the fix on the caller's side is to narrow `include`, lower
`n_results`, or page with `limit`. Error bodies are kept to a 4 KiB prefix
(measured in UTF-8 bytes, never splitting a character), and a body that looks
like it echoes `Authorization`, a bearer/basic token, an API key or a password
is replaced with a redaction marker before it is stored or logged.

## Local validation

Arguments Chroma would reject outright are caught before a request is built,
so a bug in your code surfaces as a `InvalidArgument` with a sentence rather
than a 400 and a round-trip:

- an empty `records` batch on `add` / `upsert` / `update`, or an `update` record
  with no document, embedding or metadata to patch;
- a record with an empty or whitespace-only `id`, or with neither a
  `document` nor an `embedding` (and, on `add` / `upsert`, a document without
  a vector);
- an empty `embeddings` list, or more than one embedding, on
  `query_embeddings`;
- `n_results <= 0`, a negative `limit` or `offset`, and a `delete` whose filter
  names nothing, or whose `limit` comes without a `where` clause;
- a write batch that names the same id twice (both positions are reported —
  `upsert` is exempt, because writing an id twice is defined there), or whose
  vectors do not all share one width;
- NaN or infinite values in an embedding or a float metadata value, which have
  no valid JSON representation;
- a fractional numeric count, and a `delete` carrying an empty `$or` clause
  even when ids are present (it would silently delete nothing).

The checks are exposed as `validate_records`, `validate_batch`,
`validate_query_inputs`, `validate_n_results`, `validate_limit_offset` (and its
`validate_paging` spelling), `validate_finite`, `validate_embedding_values` and
`validate_metadata_values` if you build requests yourself.

Batches are also bounded by the server: `WriteOptions::from_preflight` turns
the `max_batch_size` a server advertises into a chunk size, and `add` /
`upsert` then send that many records per request, reporting progress through
`on_chunk`. A chunk that fails after an earlier one succeeded raises
`ChromaError::PartialFailure`: `partial.sent` is how many records are stored and
`partial.cause` is the error that stopped the write, so the tail
`records[partial.sent:]` is what a retry re-sends. See
[`docs/protocol-constraints.md`](docs/protocol-constraints.md#2-three-constraints-a-single-record-cannot-show)
for the whole story.

## Decoding rules

The client distinguishes fields Chroma always returns from fields that depend
on the request:

- required and missing ⇒ `Decode`. `Collection.id` / `Collection.name` and the
  `ids` of a `get` result are never silently defaulted, because an empty list
  and a broken response are different answers;
- optional and missing ⇒ empty default. `metadata`, `configuration`,
  `log_position`, `version`, and everything `include` controls (`documents`,
  `embeddings`, `metadatas`, `distances`) may legitimately be absent. For both
  `get` and `query` results, short columns are padded to `ids.length()` with
  `None` / `[]`, so every column can be indexed by the same position; a column
  longer than `ids` is a `Decode` error rather than a silent truncation.

## Examples

`cmd/main` is a single runnable example: it talks to a real Chroma server
through the library's `AsyncHttpTransport` — see
[Native transport](#native-transport) above.

```bash
moon run cmd/main --target native -- http://localhost:8000 my-collection
```

## Testing

Two layers, both run by CI. [`docs/CONTRIBUTING.md`](docs/CONTRIBUTING.md)
has the full version, including when a change needs a live test. The gates a
change has to clear are listed there too — in short, everything green via
`sh scripts/ci.sh`, including a core-path coverage floor of 80%.

The unit suites need nothing but `moon`: the synchronous half is driven through
`MemoryTransport`, and the `_async` half through the package-private
`ScriptedAsyncTransport` (see `scripted_transport_wbtest.mbt`), because an
`async` method cannot be driven from the synchronous double.

```bash
sh scripts/ci.sh
```

It runs, in order: formatting, `moon check`, generated-interface freshness,
tests with coverage, coverage reports, a core-path coverage gate (>= 80%), and
debug + release builds. A single step can be run on its own:

```bash
sh scripts/ci.sh fmt check     # just formatting and type-checking
sh scripts/ci.sh test coverage # just tests and coverage
```

The live suite (`chroma_wbtest.mbt`, the white-box tests) runs against a real
Chroma server and is what caught the protocol bugs the unit tests could not:
scripted responses only prove the client agrees with itself. It shares the root
package with the client, and the transport it drives
(`AsyncHttpTransport`, backed by `moonbitlang/async/http`) is exported by the
library, so the code under test is exactly what an application runs.
Those tests skip when `CHROMA_ENDPOINT` is unset, so `scripts/ci.sh` stays
runnable without Docker. To run them, start a server and point the suite at it:

```bash
sh scripts/integration.sh      # starts chromadb/chroma, runs, tears down
```

or, against a server you already have:

```bash
CHROMA_ENDPOINT=http://localhost:8000 \
  moon test --target native -p SundayT1998/chroma-client
```

Both CI platforms run them the same way: through `scripts/integration.sh`,
which starts the container itself, waits for `/api/v2/heartbeat`, exports
`CHROMA_ENDPOINT`, runs the suite and removes the container again. CNB reaches
`integration.sh` from the `push-integration` / `pull-request-integration` jobs
in `.cnb.yml` — the `services: [docker]` there is only a Docker daemon
(dind) for the script to talk to, not a Chroma container — and GitHub Actions
reaches it from the `integration` job in `.github/workflows/ci.yml`, on
`ubuntu-latest` only, because macOS and Windows runners cannot start a Linux
container. Neither path declares Chroma as a `services:` sidecar: that setup
was dropped because GitHub reports "Service container chroma failed" without
the server's own logs, and a moving `latest` tag can invalidate the image's
health check.

Set `CHROMA_TEST_RUN_ID` when several jobs share one server: each run
namespaces its collection names with it, so parallel runs cannot collide.

## Alignment with chroma-go

The shapes here follow the official Go client,
[`chroma-go`](https://github.com/amikos-tech/chroma-go) `pkg/api/v2`, so a
reader who knows one can find their way in the other. The mapping, method by
method:

| chroma-go | here |
| --- | --- |
| `Client.Heartbeat` | `heartbeat` / `heartbeat_async` |
| `Client.GetVersion` | `version` / `version_async` |
| `Client.PreFlight` | `preflight` / `preflight_async` → `PreflightChecks` |
| `Client.GetIdentity` | `identity` / `identity_async` → `Identity` |
| `Client.CreateCollection` | `create_collection` (`get_or_create: false`) |
| `Client.GetOrCreateCollection` | `get_or_create_collection` (`get_or_create: true`) |
| `Client.GetCollection` | `get_collection` (`None` on 404) |
| `Client.DeleteCollection` | `delete_collection` |
| `Client.ListCollections` + `ListWithLimit/Offset` | `list_collections(limit~, offset~)` |
| `Client.CountCollections` | `count_collections` |
| `Collection.Add` + `WithIDs/WithTexts/WithEmbeddings/WithMetadatas` | `add(collection_id, [Record])` |
| `Collection.Upsert` | `upsert` |
| `Collection.Update` | `update` (fields left unset are left alone) |
| `Collection.Delete` + `WithIDs/WithWhere/WithWhereDocument` | `delete(filter)`; a filter is **required** |
| `Collection.Count` | `count` |
| `Collection.Get` + `WithInclude/WithLimit/WithOffset` | `get(filter, include_fields~)` |
| `Collection.Query` + `WithQueryEmbeddings/WithNResults/WithWhere/WithIDs` | `query_embeddings(.., n_results~, include_fields~, filter~)` |
| `Collection.ModifyName` / `ModifyMetadata` | `modify_collection(new_name~, metadata~)` |

Behaviour that was aligned deliberately:

- **`delete` needs a filter.** chroma-go's `Collection.Delete` refuses a call
  with no `ids` / `where` / `where_document`; this client raises
  `InvalidArgument` instead of emptying the collection.
- **`limit` and `offset` are independent.** The `offset < limit` rule this
  client used to enforce is gone: chroma-go pages with
  `WithLimit(100), WithOffset(200)`.
- **`include` is per call.** `get`, `get_async` and `peek` send
  `Include::get_default()` (documents and metadata) unless told otherwise, and
  a query sends `Include::default()` (documents, metadata, distances) — the
  defaults chroma-go documents. `POST /get` cannot carry `distances`
  (`distances are not supported in get`), so the query default would be a bug
  there.
- **A query takes `ids`.** `Filter::new(ids=[...])` restricts a query to known
  records, like `WithIDs`; `limit` / `offset` are still dropped there, because
  a query has no paging in Chroma.
- **`preflight` and `identity` exist.** chroma-go calls `PreFlight` before a
  batch and exposes `GetIdentity`; both are now part of this client, so the
  limits a server advertises are readable from MoonBit.

What is still not covered, and why, is listed in
[`docs/chroma-api-coverage.md`](docs/chroma-api-coverage.md): tenant and
database administration, `fork`, `search` (the newer ranking API) and
server-side embedding.

## Status

Early but functional, and verified against a live server rather than only
against scripted responses. The v2 collection, record and query endpoints are
implemented, including `count`, `peek`, `preflight` and `identity`; token and
basic authentication have shorthands on `Config`, and tenant/database selection
is part of the config. Server errors are parsed into `ApiError`, transient
failures can be retried explicitly, and request arguments are validated locally
before they are sent.

Both a synchronous and an asynchronous API exist, and the wire format matches
Chroma 1.x: columnar record bodies, `get_or_create`, bare-integer counts, and
no text-to-vector conversion on the server. The supported API surface is the
one chroma-go's `Collection` exposes, mapped in
[Alignment with chroma-go](#alignment-with-chroma-go).

## License

Apache-2.0.
