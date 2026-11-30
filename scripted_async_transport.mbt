///|
/// A scripted `AsyncTransport` for tests and for hosts that want to drive the
/// client without a network.
///
/// The synchronous `MemoryTransport` cannot serve the `_async` client methods
/// (they take an `AsyncTransport`, and an `async` call cannot be made from a
/// synchronous implementation). This is its async counterpart: it replays
/// queued responses in order and records every request it receives. Once the
/// queue is exhausted it answers `200` with an empty JSON object, matching
/// `MemoryTransport`'s behaviour.
pub(all) struct ScriptedAsyncTransport {
  responses : Array[Response]
  observed : Ref[Array[Request]]
  cursor : Ref[Int32]
}

///|
/// Creates a transport that returns `responses` in order.
pub fn ScriptedAsyncTransport::new(
  responses~ : Array[Response] = [],
) -> ScriptedAsyncTransport {
  { responses, observed: { val: [], }, cursor: { val: 0, }, }
}

///|
/// Returns the requests this transport has observed, in send order.
pub fn ScriptedAsyncTransport::observed(
  self : ScriptedAsyncTransport,
) -> Array[Request] {
  self.observed.val
}

///|
/// Returns the last observed request, if any.
pub fn ScriptedAsyncTransport::last_request(
  self : ScriptedAsyncTransport,
) -> Request? {
  let observed = self.observed.val
  if observed.length() > 0 {
    Some(observed[observed.length() - 1])
  } else {
    None
  }
}

///|
pub impl AsyncTransport for ScriptedAsyncTransport with fn send_async(
  self,
  request,
) {
  self.observed.val.push(request)
  let index = self.cursor.val
  self.cursor.val = index + 1
  if index < self.responses.length() {
    self.responses[index]
  } else {
    { status: 200, headers: {}, body: "{}", }
  }
}

///|
pub extend ScriptedAsyncTransport with AsyncTransport::{send_async}
