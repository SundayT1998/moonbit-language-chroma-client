///|
/// Serverless doubles for the asynchronous half of the client.
///
/// `MemoryTransport` cannot serve the `_async` methods: they take an
/// `AsyncTransport`, and an `async` call cannot be made from a synchronous
/// implementation. These live here, in a whitebox test file, rather than in
/// the library, because they are only useful to tests — unlike
/// `MemoryTransport`, which is documented API for anyone embedding the client
/// without a network.
///
/// A whitebox file can see them, a blackbox one cannot, so the tests that use
/// them are `*_wbtest.mbt` too.

///|
/// ScriptedAsyncTransport is now public API, defined in
/// `scripted_async_transport.mbt`; the tests below keep using it as a double.

///|
/// A transport that always raises a chosen error, so the client's
/// pass-through mapping can be tested without a socket.
///
/// The client promises that an error an inner transport already classified
/// (`Transport`, `Status`, `Api`, `Decode`, `InvalidArgument`) is re-raised
/// unchanged rather than flattened, and that anything else becomes a
/// `Transport` error. A refused connection is not reachable in a serverless
/// test, so this double raises the error directly.
struct FailingAsyncTransport {
  error : ChromaError
}

///|
/// Creates a transport that raises `error` on every request.
fn FailingAsyncTransport::new(
  error~ : ChromaError = ChromaError::Transport("connection refused"),
) -> FailingAsyncTransport {
  { error, }
}

///|
impl AsyncTransport for FailingAsyncTransport with fn send_async(self, request) {
  ignore(request)
  raise self.error
}

///|
/// Raises something that is not a `ChromaError` at all, so the client's
/// catch-all arm is exercised: an unknown failure still has to reach the caller
/// as a `ChromaError`, not escape the declared error type.
struct ForeignErrorAsyncTransport {
  message : String
}

///|
fn ForeignErrorAsyncTransport::new(
  message~ : String = "socket went away",
) -> ForeignErrorAsyncTransport {
  { message, }
}

///|
impl AsyncTransport for ForeignErrorAsyncTransport with fn send_async(
  self,
  request,
) {
  ignore(request)
  raise Failure::Failure(self.message)
}

///|
/// The synchronous counterpart of `FailingAsyncTransport`, for the same
/// reason: `MemoryTransport` cannot be made to raise.
struct FailingTransport {
  error : ChromaError
}

///|
/// Creates a transport that raises `error` on every request.
fn FailingTransport::new(
  error~ : ChromaError = ChromaError::Transport("connection refused"),
) -> FailingTransport {
  { error, }
}

///|
impl Transport for FailingTransport with fn send(self, request) {
  ignore(request)
  raise self.error
}
