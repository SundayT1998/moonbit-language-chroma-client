///|
/// How a query should return embeddings, documents and metadata.
///
/// Chroma only honours `include` on query/get endpoints, and uploading
/// `embeddings` is usually what you want to skip on large collections.
#derive(Eq, Debug)
pub(all) struct Include {
  documents : Bool
  embeddings : Bool
  metadatas : Bool
  distances : Bool
}

///|
/// Default include set for a query: documents, metadata and distances, no
/// vectors.
///
/// This is chroma-go's documented default for `Collection.Query`. `get` takes
/// `Include::get_default()` instead: `POST /get` is not a ranked search, so a
/// `distances` column there is only something for the server to reject.
pub fn Include::default() -> Include {
  { documents: true, embeddings: false, metadatas: true, distances: true, }
}

///|
/// Default include set for a `get`: documents and metadata, no distances.
///
/// A `get` has no distances to report, so asking for them only adds a column
/// the server has nothing to fill — Chroma answers `POST /get` carrying
/// `distances` with an error (`distances are not supported in get`), which is
/// why `get`, `get_async` and `peek` all default to this set and not to
/// `Include::default()`.
pub fn Include::get_default() -> Include {
  { documents: true, embeddings: false, metadatas: true, distances: false, }
}

///|
/// Every field, including embeddings.
pub fn Include::all() -> Include {
  { documents: true, embeddings: true, metadatas: true, distances: true, }
}

///|
/// Only ids.
pub fn Include::ids_only() -> Include {
  { documents: false, embeddings: false, metadatas: false, distances: false, }
}

///|
/// Renders the include set as the JSON array Chroma expects.
///
/// An empty array is a valid and meaningful request -- it means "ids only" --
/// so it is always sent rather than dropped. Omitting `include` is not the
/// same thing: Chroma then falls back to `["documents", "metadatas"]` and
/// hands back columns the caller did not ask for.
fn Include::to_json(self : Include) -> Json {
  let items : Array[Json] = []
  if self.documents {
    items.push(Json::string("documents"))
  }
  if self.embeddings {
    items.push(Json::string("embeddings"))
  }
  if self.metadatas {
    items.push(Json::string("metadatas"))
  }
  if self.distances {
    items.push(Json::string("distances"))
  }
  Json::array(items)
}

///|
/// Reads a `QueryResult` from a get response.
///
/// `ids` is the one field every result must carry, so its absence is a
/// decode error rather than an empty result: an empty `ids` is a valid
/// answer, a missing one means the response is not a result set. The
/// remaining fields depend on `include`, so they stay optional.
///
/// The columns are padded to `ids.length()` just like query rows: Chroma can
/// return a short `documents` / `metadatas` column, and a caller that loops
/// over `ids` must be able to index every other column by the same position.
pub fn QueryResult::from_json(json : Json) -> QueryResult raise ChromaError {
  let ids = string_array(required_array(json, "ids"))
  let documents = optional_string_array(optional_array(json, "documents"))
  let metadatas = metadata_array(optional_array(json, "metadatas"))
  let distances = optional_number_array(optional_array(json, "distances"))
  let embeddings = embedding_array(optional_array(json, "embeddings"))
  pad_query_result({ ids, documents, embeddings, metadatas, distances, })
}

///|
/// Reads a query response, where each field is an array with one entry per
/// query embedding. The client sends exactly one embedding per query, so the
/// first row is the whole result; the response is still nested because that is
/// Chroma's wire format.
///
/// Unlike `from_json`, the nested `ids` may legitimately be missing
/// when the query matched nothing, so an absent field still means "no
/// results" here.
pub fn QueryResult::from_query_json(
  json : Json,
) -> QueryResult raise ChromaError {
  let ids = string_array(first_row(optional_query_array(json, "ids")))
  let documents = optional_string_array(
    first_row(optional_query_array(json, "documents")),
  )
  let metadatas = metadata_array(
    first_row(optional_query_array(json, "metadatas")),
  )
  let distances = optional_number_array(
    first_row(optional_query_array(json, "distances")),
  )
  let embeddings = embedding_array(
    first_row(optional_query_array(json, "embeddings")),
  )
  pad_query_result({ ids, documents, embeddings, metadatas, distances, })
}

///|
/// Reads an optional query column, rejecting a present field of the wrong
/// type. The generic `optional_array` defaults a non-array to "absent", which
/// turned `{"ids":"oops"}` into a successful empty result instead of a
/// `Decode` error. A missing field and an explicit null still mean "no rows".
fn optional_query_array(
  json : Json,
  key : String,
) -> Array[Json] raise ChromaError {
  match json {
    Json::Object(fields) =>
      match fields.get(key) {
        Some(Json::Array(items)) => items
        Some(Json::Null) | None => []
        Some(_) =>
          raise ChromaError::Decode(
            "query response field \"" + key + "\" is not an array",
          )
      }
    _ => raise ChromaError::Decode("query response is not an object")
  }
}

///|
/// Unwraps the per-query nesting, returning `[]` when the response is empty.
///
/// A non-empty field whose first row is not an array is a malformed response,
/// not an empty result: returning `[]` here used to hide real hits behind a
/// "no results" answer.
fn first_row(value : Array[Json]) -> Array[Json] raise ChromaError {
  if value.length() == 0 {
    return []
  }
  match value[0] {
    Json::Array(items) => items
    Json::Null => []
    _ => raise ChromaError::Decode("query response field is not a nested array")
  }
}

///|
fn string_array(values : Array[Json]) -> Array[String] raise ChromaError {
  let out : Array[String] = []
  for value in values {
    match value {
      Json::String(s) => out.push(s)
      _ => raise ChromaError::Decode("response contains a non-string id")
    }
  }
  out
}

///|
fn optional_string_array(
  values : Array[Json],
) -> Array[String?] raise ChromaError {
  let out : Array[String?] = []
  for value in values {
    match value {
      Json::String(s) => out.push(Some(s))
      Json::Null => out.push(None)
      _ => raise ChromaError::Decode("response contains a non-string value")
    }
  }
  out
}

///|
fn optional_number_array(
  values : Array[Json],
) -> Array[Double?] raise ChromaError {
  let out : Array[Double?] = []
  for value in values {
    match value {
      Json::Number(n, ..) => out.push(Some(n))
      Json::Null => out.push(None)
      _ => raise ChromaError::Decode("response contains a non-number value")
    }
  }
  out
}

///|
fn metadata_array(values : Array[Json]) -> Array[Metadata] {
  let out : Array[Metadata] = []
  for value in values {
    out.push(metadata_from_json(value))
  }
  out
}

///|
fn embedding_array(values : Array[Json]) -> Array[Embedding?] raise ChromaError {
  let out : Array[Embedding?] = []
  for value in values {
    match value {
      Json::Array(items) => {
        let decoded : Embedding = []
        for item in items {
          match item {
            Json::Number(n, ..) => decoded.push(n)
            _ =>
              raise ChromaError::Decode(
                "embedding contains a non-number element",
              )
          }
        }
        out.push(Some(decoded))
      }
      Json::Null => out.push(None)
      _ =>
        raise ChromaError::Decode("embedding cell is neither an array nor null")
    }
  }
  out
}

///|
/// Searches a collection with caller-supplied query vectors.
///
/// Mirrors chroma-go's `Collection.Query`: the `where` and `where_document`
/// clauses of `filter` narrow what is searched, `ids` restricts the search to
/// a known set of records, and `include_fields` decides which columns come
/// back. `filter.limit` / `filter.offset` are not query parameters in Chroma
/// and are therefore rejected locally with `InvalidArgument` rather than
/// silently ignored — use `n_results` for the result count and `get` for paging.
///
/// Exactly one query embedding is accepted. Chroma answers a multi-vector
/// query with one result row per vector, but `QueryResult` models a single
/// row; returning only the first would silently drop the rest, so a second
/// vector is rejected locally with `InvalidArgument`.
pub fn[T : Transport] ChromaClient::query_embeddings(
  self : ChromaClient[T],
  collection_id : String,
  embeddings : Array[Embedding],
  n_results~ : Int32 = 10,
  include_fields~ : Include = Include::default(),
  filter~ : Filter = Filter::new(),
) -> QueryResult raise ChromaError {
  let body = query_body(
    embeddings,
    n_results,
    include_fields,
    filter,
    filter.limit,
    filter.offset,
  )
  self.run_query(collection_id, body)
}

///|
/// Builds a query body shared by the sync and async entry points.
fn query_body(
  embeddings : Array[Embedding],
  n_results : Int32,
  include_fields : Include,
  filter : Filter,
  limit : Int32?,
  offset : Int32?,
) -> Json raise ChromaError {
  validate_n_results(n_results)
  // Query has no `limit` / `offset` on the wire: the old code validated them
  // and then dropped them, so a caller using `with_limit` got an unfiltered
  // search. Refuse them here so the mistake is visible at the call site.
  if limit is Some(_) || offset is Some(_) {
    raise ChromaError::InvalidArgument(
      "query does not support limit/offset; use n_results for the result count and get for paging",
    )
  }
  let items : Array[Json] = []
  for embedding in embeddings {
    validate_embedding_values(embedding, "query embedding")
    items.push(embedding_to_json(embedding))
  }
  validate_query_inputs("query_embeddings", items, max_inputs=1)
  let body : Map[String, Json] = Map([])
  body["query_embeddings"] = Json::array(items)
  body["n_results"] = Json::number(n_results.to_double())
  body["include"] = include_fields.to_json()
  append_filter(body, filter)
  Json::object(body)
}

///|
/// Posts a query body and decodes the nested query response.
fn[T : Transport] ChromaClient::run_query(
  self : ChromaClient[T],
  collection_id : String,
  body : Json,
) -> QueryResult raise ChromaError {
  let path = self.collection_path(collection_id) + "/query"
  let response = self.send(Post, path, body~)
  // `send` only guards the status line; the guard on the body has to happen
  // here too, otherwise `from_query_json` would walk a huge payload.
  QueryResult::from_query_json(self.response_json_or_null(response))
}

///|
pub extend Include with Eq::{not_equal, equal}

///|
pub extend Include with @debug.Debug::{to_repr}

///|
/// Rejects an `n_results` that Chroma cannot answer.
pub fn validate_n_results(n_results : Int32) -> Unit raise ChromaError {
  if n_results <= 0 {
    raise ChromaError::InvalidArgument(
      "n_results must be greater than zero, got " + n_results.to_string(),
    )
  }
}

///|
/// Copies the filter fields Chroma accepts on a query.
///
/// A query takes `where`, `where_document` and `ids` (the last one restricts
/// the search to those records, exactly like chroma-go's `WithIDs`). It has no
/// `limit` / `offset`: the result count is `n_results`, and paging a result
/// set is `get`'s job, so those two are dropped rather than forwarded.
fn append_filter(body : Map[String, Json], filter : Filter) -> Unit {
  match filter.where_clause {
    Some(value) => body["where"] = normalize_where(value)
    None => ()
  }
  match filter.where_document_clause {
    Some(value) => body["where_document"] = normalize_where(value)
    None => ()
  }
  if filter.ids.length() > 0 {
    let ids : Array[Json] = []
    for id in filter.ids {
      ids.push(Json::string(id))
    }
    body["ids"] = Json::array(ids)
  }
}
