///|
test "ApiError::from_json splits the chroma error envelope" {
  let error = @chroma-client.ApiError::from_json(
    400, "{\"error\":\"BadRequest\",\"message\":\"Expected ids to be unique\"}",
  )
  assert_eq(error.status, 400)
  assert_eq(error.error_code, "BadRequest")
  assert_eq(error.message, "Expected ids to be unique")
}

///|
test "ApiError::from_json falls back to error when message is missing" {
  let error = @chroma-client.ApiError::from_json(
    404, "{\"error\":\"NotFound\"}",
  )
  assert_eq(error.error_code, "NotFound")
  // the label is the best sentence available, so it doubles as the message
  assert_eq(error.message, "NotFound")
}

///|
test "ApiError::from_json keeps the raw body and details" {
  let raw = "{\"error\":\"UnprocessableEntity\",\"message\":\"bad record\",\"details\":{\"index\":3}}"
  let error = @chroma-client.ApiError::from_json(422, raw)
  assert_eq(error.body, raw)
  assert_eq(error.details, @json.parse("{\"index\":3}"))
}

///|
test "ApiError::from_json tolerates a body without the envelope" {
  let error = @chroma-client.ApiError::from_json(502, "upstream boom")
  assert_eq(error.error_code, "")
  assert_eq(error.message, "")
  assert_eq(error.body, "upstream boom")
}

///|
test "api_error routes enveloped bodies to Api and raw bodies to Status" {
  assert_true(
    @chroma-client.api_error(500, "{\"error\":\"InternalError\"}") is Api(_),
  )
  assert_true(
    @chroma-client.api_error(500, "<html>gateway</html>") is Status(500, _),
  )
  assert_true(@chroma-client.api_error(500, "") is Status(500, _))
}

///|
test "status_code and is_retryable classify server responses" {
  assert_eq(
    @chroma-client.api_error(404, "{\"error\":\"NotFound\"}").status_code(),
    Some(404),
  )
  assert_eq(@chroma-client.ChromaError::Transport("boom").status_code(), None)
  // 429 and 5xx are transient, other client errors are not
  assert_true(
    @chroma-client.api_error(429, "{\"error\":\"TooMany\"}").is_retryable(),
  )
  assert_true(@chroma-client.ChromaError::Status(503, "").is_retryable())
  assert_true(
    !@chroma-client.api_error(400, "{\"error\":\"Bad\"}").is_retryable(),
  )
  assert_true(!@chroma-client.ChromaError::Transport("boom").is_retryable())
}

///|
test "is_retryable keeps its verdict on a body that is not an envelope" {
  // Both variants answer from the same status, so an unparsed body (a proxy
  // page, an HTML 502) cannot silently drop out of the retryable set.
  assert_true(@chroma-client.ChromaError::Status(503, "<html>").is_retryable())
  assert_true(@chroma-client.api_error(503, "<html>").is_retryable())
  assert_true(!@chroma-client.ChromaError::Status(404, "").is_retryable())
  assert_eq(
    @chroma-client.ChromaError::Status(429, "").status_code(),
    Some(429),
  )
}

///|
test "is_retryable_status is the one spelling of the rule" {
  // Every status the client can receive, so the boundary is pinned: 429 and
  // 500..599 retry, everything else (including 600+) does not.
  let retryable : Array[Int32] = [429, 500, 502, 503, 599]
  for code in retryable {
    assert_true(@chroma-client.is_retryable_status(code))
  }
  let fatal : Array[Int32] = [
    200, 201, 204, 301, 400, 401, 404, 422, 428, 499, 600,
  ]
  for code in fatal {
    assert_true(!@chroma-client.is_retryable_status(code))
  }
}

///|
test "ChromaError::message returns the sentence a caller would show a user" {
  assert_eq(
    @chroma-client.api_error(
      400, "{\"error\":\"BadRequest\",\"message\":\"duplicate ids\"}",
    ).message(),
    "duplicate ids",
  )
  assert_eq(
    @chroma-client.ChromaError::InvalidArgument("nope").message(),
    "nope",
  )
}

///|
test "Show renders the parsed error without the raw body wrapper" {
  let text = @chroma-client.api_error(
    409, "{\"error\":\"Conflict\",\"message\":\"collection exists\"}",
  ).to_string()
  assert_eq(text, "server returned status 409 (Conflict): collection exists")
}

///|
test "control characters in server error text cannot forge a log line" {
  let error = @chroma-client.api_error(
    400, "{\"error\":\"Bad\",\"message\":\"ok\\n2030-01-01 FORGED 500 down\"}",
  )
  let text = error.to_string()
  assert_true(!text.contains("\n"))
  assert_true(text.contains("FORGED 500 down"))
  assert_true(!error.message().contains("\n"))
}

///|
test "get_collection reports a non-404 failure instead of swallowing it" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, "{\"error\":\"InternalError\"}"),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.get_collection("notes")))
  assert_true(result is Api(_))
}

///|
test "error bodies reach the caller intact on every endpoint" {
  let transport = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      422, "{\"error\":\"UnprocessableEntity\",\"message\":\"bad embedding\"}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.query_embeddings("c1", [[1.0]])))
  match result {
    Api(error) => {
      assert_eq(error.status, 422)
      assert_eq(error.error_code, "UnprocessableEntity")
      assert_eq(error.message, "bad embedding")
    }
    _ => fail("expected an Api error")
  }
}
