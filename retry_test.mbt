///|
test "a policy that is not enabled retries nothing" {
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, "{\"error\":\"InternalError\"}"),
    @chroma-client.Response::json(200, "{\"count\":1}"),
  ])
  let transport = @chroma-client.RetryTransport::new(inner)
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is Api(_))
  // exactly one request went out
  assert_eq(inner.observed().length(), 1)
}

///|
test "an enabled policy re-sends 5xx until it succeeds" {
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(503, "{\"error\":\"Unavailable\"}"),
    @chroma-client.Response::json(500, "{\"error\":\"InternalError\"}"),
    @chroma-client.Response::json(200, "{\"count\":7}"),
  ])
  let transport = @chroma-client.RetryTransport::new(
    inner,
    policy=@chroma-client.RetryPolicy::new(enabled=true),
  )
  let client = @chroma-client.ChromaClient::new(transport)
  assert_eq(client.count_collections(), 7)
  assert_eq(inner.observed().length(), 3)
}

///|
test "an enabled policy re-sends 429 and reports each attempt" {
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(429, "{\"error\":\"TooManyRequests\"}"),
    @chroma-client.Response::json(200, "{\"ids\":[]}"),
  ])
  let attempts : Ref[Int32] = { val: 0, }
  let delays : Ref[Int32] = { val: 0, }
  let transport = @chroma-client.RetryTransport::new(
    inner,
    policy=@chroma-client.RetryPolicy::new(enabled=true, initial_delay_ms=100),
  ).on_retry((attempt, delay, _) => {
    attempts.val = attempt
    delays.val = delay
  })
  let client = @chroma-client.ChromaClient::new(transport)
  assert_eq(client.get("c1").ids, [])
  assert_eq(attempts.val, 1)
  assert_eq(delays.val, 100)
}

///|
test "a policy gives up after max_attempts and returns the last error" {
  // the third response is a success, but max_attempts=2 stops before it
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, "{\"error\":\"InternalError\"}"),
    @chroma-client.Response::json(500, "{\"error\":\"InternalError\"}"),
    @chroma-client.Response::json(200, "{\"count\":3}"),
  ])
  let transport = @chroma-client.RetryTransport::new(
    inner,
    policy=@chroma-client.RetryPolicy::new(enabled=true, max_attempts=2),
  )
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is Api(_))
  assert_eq(inner.observed().length(), 2)
}

///|
test "a policy does not re-send deterministic client errors" {
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(400, "{\"error\":\"BadRequest\"}"),
  ])
  let transport = @chroma-client.RetryTransport::new(
    inner,
    policy=@chroma-client.RetryPolicy::new(enabled=true),
  )
  let client = @chroma-client.ChromaClient::new(transport)
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is Api(_))
  assert_eq(inner.observed().length(), 1)
}

///|
test "RetryTransport stamps the delay header for the next attempt" {
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, "{\"error\":\"InternalError\"}"),
    @chroma-client.Response::json(200, "{\"count\":1}"),
  ])
  let transport = @chroma-client.RetryTransport::new(
    inner,
    policy=@chroma-client.RetryPolicy::new(
      enabled=true,
      initial_delay_ms=250,
      backoff_factor=2.0,
    ),
  )
  let client = @chroma-client.ChromaClient::new(transport)
  ignore(client.count_collections())
  let observed = inner.observed()
  assert_eq(
    observed[1].headers.get(@chroma-client.RETRY_DELAY_HEADER),
    Some("250"),
  )
}

///|
test "RetryPolicy::delay_ms computes an exponential backoff with a ceiling" {
  let policy = @chroma-client.RetryPolicy::new(
    enabled=true,
    initial_delay_ms=100,
    max_delay_ms=500,
    backoff_factor=2.0,
  )
  assert_eq(policy.delay_ms(0), 100)
  assert_eq(policy.delay_ms(1), 200)
  assert_eq(policy.delay_ms(2), 400)
  // capped at max_delay_ms
  assert_eq(policy.delay_ms(3), 500)
}

///|
test "RetryPolicy::new clamps nonsensical settings" {
  let policy = @chroma-client.RetryPolicy::new(
    enabled=true,
    max_attempts=0,
    initial_delay_ms=-5,
    backoff_factor=0.25,
  )
  assert_eq(policy.max_attempts, 1)
  assert_eq(policy.initial_delay_ms, 0)
  assert_eq(policy.backoff_factor, 1.0)
}

///|
test "a directly built policy with no attempts still sends one request" {
  // `RetryPolicy` has public fields, so callers can skip `RetryPolicy::new`.
  // The old use-site clamp only capped the upper end: zero or negative here
  // skipped the loop entirely and hit `abort("retry loop never ran")`.
  for attempts in [0, -3] {
    let policy : @chroma-client.RetryPolicy = {
      enabled: true,
      max_attempts: attempts,
      initial_delay_ms: 200,
      max_delay_ms: 5000,
      backoff_factor: 2.0,
    }
    let inner = @chroma-client.MemoryTransport::new(responses=[
      @chroma-client.Response::json(503, "{\"error\":\"Unavailable\"}"),
      @chroma-client.Response::json(200, "{\"count\":1}"),
    ])
    let client = @chroma-client.ChromaClient::new(
      @chroma-client.RetryTransport::new(inner, policy~),
    )
    let result = try_catch(() => ignore(client.count_collections()))
    assert_true(result is Api(_))
    assert_eq(inner.observed().length(), 1)
  }
}

///|
test "a directly built policy cannot ask for a negative delay" {
  let policy : @chroma-client.RetryPolicy = {
    enabled: true,
    max_attempts: 2,
    initial_delay_ms: -5,
    max_delay_ms: 5000,
    backoff_factor: 0.25,
  }
  assert_eq(policy.delay_ms(0), 0)
  assert_eq(policy.delay_ms(3), 0)
}

///|
test "RetryTransport composes with the timeout transport" {
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, "{\"error\":\"InternalError\"}"),
    @chroma-client.Response::json(200, "{\"count\":1}"),
  ])
  let transport = @chroma-client.RetryTransport::new(
    @chroma-client.TimeoutTransport::new(inner, 4000),
    policy=@chroma-client.RetryPolicy::new(enabled=true),
  )
  let client = @chroma-client.ChromaClient::new(transport)
  assert_eq(client.count_collections(), 1)
  let observed = inner.observed()
  assert_eq(observed.length(), 2)
  assert_eq(
    observed[1].headers.get(@chroma-client.TIMEOUT_HEADER),
    Some("4000"),
  )
}

///|
test "an inner transport's parsed error is not flattened into Transport" {
  // A composed transport raises `Api`; the client must not rebrand it as a
  // transport failure, or the caller loses the status and the message.
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      404, "{\"error\":\"NotFound\",\"message\":\"gone\"}",
    ),
  ])
  let transport = @chroma-client.RetryTransport::new(
    inner,
    policy=@chroma-client.RetryPolicy::new(enabled=true),
  )
  let client = @chroma-client.ChromaClient::new(transport)
  // get_collection turns a 404 into None, so nothing is raised here
  ignore(client.get_collection("notes")) catch {
    error => fail("the 404 should have become None, got " + error.to_string())
  }

  let missing = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(
      409, "{\"error\":\"Conflict\",\"message\":\"exists\"}",
    ),
  ])
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.RetryTransport::new(
      missing,
      policy=@chroma-client.RetryPolicy::new(enabled=true),
    ),
  )
  let result = try_catch(() => ignore(client.get_collection("notes")))
  match result {
    Api(error) => {
      assert_eq(error.status, 409)
      assert_eq(error.message, "exists")
    }
    _ => fail("expected the inner Api error to survive composition")
  }
}

///|
test "every attempt carries its own delay, not the ceiling" {
  // The header is a snapshot of the wait before *that* attempt. Stamping it on
  // the caller's request instead of on a copy left every recorded request
  // reading as the delay of the last retry — a `Request`'s header map is shared
  // by reference, so the backoff sequence collapsed onto one value and the
  // caller's own request came back mutated. Asserted on the whole sequence,
  // because "recomputed per attempt" is exactly what the old test could not
  // see: under the bug it held 400 everywhere and still looked per-attempt.
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(503, "{\"error\":\"Unavailable\"}"),
    @chroma-client.Response::json(503, "{\"error\":\"Unavailable\"}"),
    @chroma-client.Response::json(503, "{\"error\":\"Unavailable\"}"),
    @chroma-client.Response::json(200, "{\"count\":1}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.RetryTransport::new(
      inner,
      policy=@chroma-client.RetryPolicy::new(
        enabled=true,
        max_attempts=4,
        initial_delay_ms=100,
        max_delay_ms=5000,
        backoff_factor=2.0,
      ),
    ),
  )
  assert_eq(client.count_collections(), 1)
  let observed = inner.observed()
  assert_eq(observed.length(), 4)
  // The first attempt is the call itself: it waits for nothing.
  assert_eq(observed[0].headers.get(@chroma-client.RETRY_DELAY_HEADER), None)
  assert_eq(
    observed[1].headers.get(@chroma-client.RETRY_DELAY_HEADER),
    Some("100"),
  )
  assert_eq(
    observed[2].headers.get(@chroma-client.RETRY_DELAY_HEADER),
    Some("200"),
  )
  assert_eq(
    observed[3].headers.get(@chroma-client.RETRY_DELAY_HEADER),
    Some("400"),
  )
}

///|
test "a retried request keeps the deadline it was given" {
  // The retry path copies the request and adds a delay; dropping the deadline
  // on the way would turn a bounded call into an unbounded one.
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(429, "{\"error\":\"RateLimited\"}"),
    @chroma-client.Response::json(200, "{\"count\":1}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.RetryTransport::new(
      inner,
      policy=@chroma-client.RetryPolicy::new(enabled=true),
    ),
  )
  assert_eq(client.count_collections(), 1)
  for request in inner.observed() {
    assert_eq(request.headers.get(@chroma-client.TIMEOUT_HEADER), Some("30000"))
  }
}

///|
test "a disabled policy sends exactly one request" {
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, "{\"error\":\"InternalError\"}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.RetryTransport::new(
      inner,
      policy=@chroma-client.RetryPolicy::new(enabled=false),
    ),
  )
  let result = try_catch(() => ignore(client.count_collections()))
  assert_true(result is Api(_))
  assert_eq(inner.observed().length(), 1)
}

///|
test "request_retry_delay_ms reads the delay and ignores junk" {
  let with_delay = @chroma-client.Request::{
    verb: Post,
    url: "http://localhost/api/v2/heartbeat",
    headers: Map::from_array([(@chroma-client.RETRY_DELAY_HEADER, "250")]),
    body: None,
  }
  assert_eq(@chroma-client.request_retry_delay_ms(with_delay), Some(250))
  let junk = {
    ..with_delay,
    headers: Map::from_array([(@chroma-client.RETRY_DELAY_HEADER, "soon")]),
  }
  assert_eq(@chroma-client.request_retry_delay_ms(junk), None)
  let bare = { ..with_delay, headers: Map([]), }
  assert_eq(@chroma-client.request_retry_delay_ms(bare), None)
  // A zero delay is "no wait", not "wait forever".
  let zero = {
    ..with_delay,
    headers: Map::from_array([(@chroma-client.RETRY_DELAY_HEADER, "0")]),
  }
  assert_eq(@chroma-client.request_retry_delay_ms(zero), None)
}

///|
test "the transport and is_retryable agree on what is worth re-sending" {
  // One status per attempt, through both the transport's decision and the
  // caller-facing predicate.
  let transient : Array[Int32] = [429, 500, 503, 599]
  for code in transient {
    let inner = @chroma-client.MemoryTransport::new(responses=[
      @chroma-client.Response::json(code, "upstream boom"),
      @chroma-client.Response::json(200, "{\"count\":1}"),
    ])
    let client = @chroma-client.ChromaClient::new(
      @chroma-client.RetryTransport::new(
        inner,
        policy=@chroma-client.RetryPolicy::new(enabled=true),
      ),
    )
    assert_eq(client.count_collections(), 1)
    assert_eq(inner.observed().length(), 2)
  }
  // A 4xx that is not 429 is answered once and reported as fatal.
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(400, "{\"error\":\"BadRequest\"}"),
    @chroma-client.Response::json(200, "{\"count\":1}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.RetryTransport::new(
      inner,
      policy=@chroma-client.RetryPolicy::new(enabled=true),
    ),
  )
  let error = try_catch(() => ignore(client.count_collections()))
  assert_true(!error.is_retryable())
  assert_eq(inner.observed().length(), 1)
}

///|
test "an enabled policy does not replay non-idempotent writes by default" {
  for endpoint in ["add", "delete", "collections"] {
    let inner = @chroma-client.MemoryTransport::new(responses=[
      @chroma-client.Response::json(
        500, "{\"error\":\"InternalError\",\"message\":\"boom\"}",
      ),
      @chroma-client.Response::json(200, "{}"),
    ])
    let client = @chroma-client.ChromaClient::new(
      @chroma-client.RetryTransport::new(
        inner,
        policy=@chroma-client.RetryPolicy::new(enabled=true),
      ),
    )
    let result = if endpoint == "add" {
      try_catch(() => {
        ignore(
          client.add("c1", [@chroma-client.Record::of_embedding("r1", [1.0])]),
        )
      })
    } else if endpoint == "delete" {
      try_catch(() => {
        client.delete("c1", filter=@chroma-client.Filter::new(ids=["r1"]))
      })
    } else {
      try_catch(() => ignore(client.create_collection("c1")))
    }
    assert_true(result is Api(_))
    assert_eq(inner.observed().length(), 1)
  }
}

///|
test "an enabled policy still replays idempotent writes" {
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, "{\"error\":\"InternalError\"}"),
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.RetryTransport::new(
      inner,
      policy=@chroma-client.RetryPolicy::new(enabled=true),
    ),
  )
  client.upsert("c1", [@chroma-client.Record::of_embedding("r1", [1.0])])
  assert_eq(inner.observed().length(), 2)
  assert_true(inner.observed()[1].url.has_suffix("/upsert"))
}

///|
test "non-idempotent retries require an explicit opt-in" {
  let inner = @chroma-client.MemoryTransport::new(responses=[
    @chroma-client.Response::json(500, "{\"error\":\"InternalError\"}"),
    @chroma-client.Response::json(200, "{}"),
  ])
  let client = @chroma-client.ChromaClient::new(
    @chroma-client.RetryTransport::new(
      inner,
      policy=@chroma-client.RetryPolicy::new(enabled=true),
    ).with_non_idempotent_retry(),
  )
  client.add("c1", [@chroma-client.Record::of_embedding("r1", [1.0])])
  assert_eq(inner.observed().length(), 2)
}
