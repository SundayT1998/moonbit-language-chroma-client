///|
async test "async twins build the same bodies as their sync counterparts" {
  let transport = ScriptedAsyncTransport::new(responses=[
    Response::json(200, "[]"),
    Response::json(200, "{\"max_batch_size\":10}"),
    Response::json(200, "{\"user_id\":\"u1\"}"),
    Response::json(200, "{\"ids\":[]}"),
  ])
  let client = ChromaClient::new(transport)
  ignore(client.list_collections_async(limit=5, offset=10))
  assert_true(
    transport.last_request().unwrap().url.contains("limit=5&offset=10"),
  )
  let checks = client.preflight_async()
  assert_eq(checks.max_batch_size, Some(10))
  let identity = client.identity_async()
  assert_eq(identity.user_id, "u1")
  ignore(client.get_async("c1", include_fields=Include::ids_only()))
  assert_eq(transport.last_request().unwrap().body.unwrap(), "{\"include\":[]}")
}
