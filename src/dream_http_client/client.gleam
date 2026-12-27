//// Type-safe HTTP client with recording + streaming support
////
//// Gleam doesn't ship with an HTTPS client, so this module wraps
//// [gun](https://github.com/ninenines/gun) (a high-performance Erlang HTTP/1.1
//// and HTTP/2 client) and adds a friendly builder API, streaming helpers,
//// and optional record/playback via `dream_http_client/recorder`.
////
//// ## Quick Example — blocking request
////
//// ### Call an API with a token <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_call_api.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_http_client/client.{
////   type SendError, add_header, host, new, path, port, scheme, send,
//// }
//// import gleam/http.{Http}
//// import gleam/result.{map}
////
//// pub fn call_api(token: String) -> Result(BitArray, SendError) {
////   new()
////   |> scheme(Http)
////   |> host("localhost")
////   |> port(9876)
////   |> path("/text")
////   |> add_header("Authorization", "Bearer " <> token)
////   |> send()
////   |> map(fn(response) { response.body })
//// }
//// ```
////
//// ## Execution modes
////
//// You can execute the same `ClientRequest` in four ways:
////
//// - **Blocking**: `send()` returns the full response body.
//// - **Pull streaming**: `stream_yielder()` returns a `yielder.Yielder` of chunks.
//// - **Callback streaming**: `start_stream()` spawns a stream process and calls
////   your callbacks (`on_stream_*`) as events arrive.
//// - **Message streaming**: `start_inbox_stream()` spawns a stream process that sends
////   typed `StreamMessage` values to a subject, for OTP actors.
////
//// The “right” choice is mostly about concurrency:
////
//// - Use `send()` for normal JSON APIs.
//// - Use `stream_yielder()` for scripts/one‑offs where blocking is fine.
//// - Use `start_stream()` when you need non‑blocking streaming in OTP code.
//// - Use `start_inbox_stream()` when an OTP actor must handle the stream as messages.
////
//// ## Recording and playback
////
//// Attach a recorder with `recorder()` to record real HTTP traffic to disk, or
//// to play back recordings without network calls. All four execution modes
//// (`send()`, `stream_yielder()`, `start_stream()`, `start_inbox_stream()`) fully
//// support both recording and playback. In playback mode, a request that no
//// recording matches fails with `NoRecording(method, url, directory,
//// nearest)` and is not sent. The error names the nearest recordings and
//// the parts that differ.
////
//// ### Record a call <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_record_call.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_http_client/client.{host, path, port, recorder, scheme, send}
//// import dream_http_client/recorder.{
////   Record, directory, format_recorder_error, mode, start,
//// }
//// import gleam/http.{Http}
//// import gleam/result.{map, map_error, try}
//// import gleam/string.{inspect}
////
//// pub fn record_call(mocks_directory: String) -> Result(BitArray, String) {
////   use rec <- try(
////     recorder.new()
////     |> directory(mocks_directory)
////     |> mode(Record)
////     |> start()
////     |> map_error(format_recorder_error),
////   )
////   client.new()
////   |> scheme(Http)
////   |> host("localhost")
////   |> port(9876)
////   |> path("/text")
////   |> recorder(rec)
////   |> send()
////   |> map(fn(response) { response.body })
////   |> map_error(inspect)
//// }
//// ```
////
//// ## Inspecting requests
////
//// `ClientRequest` is opaque to keep the public API stable; use the `get_*`
//// functions for logging/testing.
////
//// ### Read the target of a request <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_describe_target.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_http_client/client.{get_host, get_path, host, new, path}
////
//// pub fn describe_target() -> String {
////   let request = new() |> host("api.example.com") |> path("/users/123")
////   "Calling: " <> get_host(request) <> get_path(request)
//// }
//// ```

import dream_errors.{type Error, Invalid, Timeout, Unavailable, map_cause}
import dream_http_client/internal.{
  type ConnectionSettings, type StreamOwner, ConnectionSettings, LastChunk,
  atomize_method, build_url, handle_next_chunk, load_next_event,
  load_start_headers, print_warning, start_gun_stream,
}
import dream_http_client/recorder.{type RecorderError, format_recorder_error}
import dream_http_client/recording.{
  type RecordedRequest, type RecordedResponse, BlockingResponse, RecordedRequest,
  Recording, StreamingResponse,
}
import gleam/bit_array.{byte_size, concat}
import gleam/bytes_tree.{type BytesTree, from_bit_array}
import gleam/dynamic/decode.{type Dynamic}
import gleam/erlang/atom.{type Atom, create, to_dynamic}
import gleam/erlang/process.{
  type Down, type Pid, type Selector, type Subject, is_alive, kill, monitor,
  new_selector, select_record, select_specific_monitor, selector_receive,
  selector_receive_forever, self, sleep, spawn_unlinked,
}
import gleam/erlang/reference.{type Reference}
import gleam/http.{
  type Method, type Scheme, Connect, Delete, Get, Head, Https, Options, Patch,
  Post, Put, Trace,
}
import gleam/http/request
import gleam/int.{max}
import gleam/list.{flat_map, reverse}
import gleam/option.{type Option, None, Some, then, unwrap}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{join}
import gleam/yielder.{type Step, type Yielder, Next, single, unfold}

/// The HTTP GET method. Pass this value to `method`.
pub const get: Method = Get

/// The HTTP POST method. Pass this value to `method`.
pub const post: Method = Post

/// The HTTP PATCH method. Pass this value to `method`.
pub const patch: Method = Patch

/// The HTTP PUT method. Pass this value to `method`.
pub const put: Method = Put

/// The HTTP DELETE method. Pass this value to `method`.
pub const delete: Method = Delete

/// The HTTP HEAD method. Pass this value to `method`.
pub const head: Method = Head

/// The HTTP OPTIONS method. Pass this value to `method`.
pub const options: Method = Options

/// The HTTP TRACE method. Pass this value to `method`.
pub const trace: Method = Trace

/// The HTTP CONNECT method. Pass this value to `method`.
pub const connect: Method = Connect

/// HTTP header
///
/// Represents a single HTTP header with a name and value. Used throughout the
/// module for type-safe header handling.
///
/// ## Fields
///
/// - `name`: Header name (e.g., "Content-Type", "Authorization")
/// - `value`: Header value (e.g., "application/json", "Bearer token")
///
/// ## Usage
///
/// Headers are constructed automatically by builder functions like `add_header()`,
/// but you'll work with this type when inspecting headers:
///
/// ### Read the first header <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_first_header.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, Header, get_headers}
///
/// pub fn first_header(request: ClientRequest) -> String {
///   case get_headers(request) {
///     [Header(name, value), ..] -> name <> ": " <> value
///     [] -> "No headers"
///   }
/// }
/// ```
///
/// ## Notes
///
/// - Header names are case-sensitive as stored, but HTTP treats them case-insensitively
/// - Duplicate header names are allowed (e.g., multiple Set-Cookie headers)
/// - Headers are stored in the order they were added
pub type Header {
  /// A single HTTP field. Repeated fields remain separate entries.
  Header(name: String, value: String)
}

/// Complete HTTP response with status code, headers, and body.
///
/// Returned by `send()` for successful HTTP responses (status < 400).
/// Also available inside `ResponseError` for HTTP error responses (status >= 400).
///
/// ## Fields
///
/// - `status`: HTTP status code (e.g. 200, 301, 404, 500)
/// - `headers`: Response headers as `List(Header)` — includes Content-Type,
///   Content-Length, Set-Cookie, and any other headers the server sent
/// - `body`: The complete response body, as the exact bytes the server sent.
///   A body is not always text: it can be an image, a PDF, or text in
///   another encoding. Use `parse_body_text()` to read it as a UTF-8 string.
///
/// ## Example
///
/// ### Match on the response <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_describe_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, HttpResponse, RequestError, ResponseError, send,
///   transport_error_to_string,
/// }
/// import gleam/bit_array.{byte_size}
/// import gleam/int.{to_string}
///
/// pub fn describe_response(request: ClientRequest) -> String {
///   case send(request) {
///     Ok(HttpResponse(status: 200, body: body, ..)) ->
///       "OK: " <> to_string(byte_size(body)) <> " bytes"
///     Ok(HttpResponse(status: status, ..)) -> "Status " <> to_string(status)
///     Error(ResponseError(response)) -> "Status " <> to_string(response.status)
///     Error(RequestError(reason)) -> transport_error_to_string(reason)
///   }
/// }
/// ```
pub type HttpResponse {
  /// The status, headers and unmodified bytes returned to the caller.
  HttpResponse(status: Int, headers: List(Header), body: BitArray)
}

/// An HTTP/2 error code, as RFC 9113 section 7 defines them.
///
/// A server sends one in a RST_STREAM or a GOAWAY frame to say why it ends a
/// stream or a connection. `StreamReset`, `Goaway` and `ConnectionError` of
/// `TransportError` carry it.
///
/// ## Variants
///
/// - `NoError` — No error. A server uses it for a graceful shutdown.
/// - `ProtocolError` — The peer broke the HTTP/2 protocol.
/// - `InternalError` — The peer had an internal error.
/// - `FlowControlError` — The peer broke the flow control rules.
/// - `SettingsTimeout` — A SETTINGS frame got no answer in time.
/// - `StreamClosed` — A frame arrived for a stream that was closed.
/// - `FrameSizeError` — A frame had a size that is not valid.
/// - `RefusedStream` — The server refused the stream before it did any work
///   for it. The request is safe to send again.
/// - `Cancel` — The stream is no longer needed.
/// - `CompressionError` — The header compression state is broken.
/// - `ConnectError` — The connection for a CONNECT request failed.
/// - `EnhanceYourCalm` — The peer makes too much load.
/// - `InadequateSecurity` — The transport does not meet the security needs.
/// - `Http11Required` — The server needs HTTP/1.1 for this request.
/// - `UnknownErrorCode` — A code that is not one of these. `name` is the
///   name that gun gives it.
///
/// ## Example
///
/// ### Explain a transport error <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_explain_transport_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportError, ConnectFailed, Goaway, NoError, RefusedStream,
///   StreamReset, TimedOut, transport_error_to_string,
/// }
/// import gleam/int.{to_string}
///
/// pub fn explain(error: TransportError) -> String {
///   case error {
///     ConnectFailed(reason: reason) -> "Cannot reach server: " <> reason
///     TimedOut(timeout_ms: ms) -> "Timed out after " <> to_string(ms) <> "ms"
///     StreamReset(code: RefusedStream, ..) -> "The server refused the request"
///     Goaway(code: NoError, ..) -> "The server is going away"
///     _ -> transport_error_to_string(error)
///   }
/// }
/// ```
pub type Http2ErrorCode {
  /// The endpoint closed the connection gracefully.
  NoError
  /// The peer detected an HTTP/2 protocol violation.
  ProtocolError
  /// The peer could not complete an operation because of an internal fault.
  InternalError
  /// The sender exceeded a flow control window.
  FlowControlError
  /// The peer did not acknowledge settings in time.
  SettingsTimeout
  /// A frame arrived for a closed stream.
  StreamClosed
  /// A frame had a length its type does not allow.
  FrameSizeError
  /// The peer refused this stream before processing it.
  RefusedStream
  /// The peer no longer needs the stream.
  Cancel
  /// The endpoint failed to decode the compressed header block.
  CompressionError
  /// A connection established by CONNECT ended abnormally.
  ConnectError
  /// The peer wants the client to reduce its load.
  EnhanceYourCalm
  /// The connection does not meet the peer’s security requirements.
  InadequateSecurity
  /// The endpoint requires HTTP/1.1 for this request.
  Http11Required
  /// A code the client does not recognize, preserved by name.
  UnknownErrorCode(name: String)
}

/// Transport-level error from the underlying gun HTTP client.
///
/// Each variant preserves ALL structured information that gun provides for that
/// error class. Use `transport_error_to_string` for human-readable log output,
/// or pattern match on variants for programmatic error handling (retry logic,
/// alerting, circuit breakers).
///
/// ## Variants
///
/// - `StreamReset` — HTTP/2 RST_STREAM frame. The `code` field is the HTTP/2
///   error code (e.g. `InternalError`, `Cancel`, `RefusedStream`,
///   `EnhanceYourCalm`). The `description` field is gun's human-readable
///   explanation.
///
/// - `Goaway` — HTTP/2 GOAWAY frame. The server takes no new requests on the
///   connection. The client sends the request once more on another
///   connection, so this error comes back only when that also fails. The
///   `code` field is the HTTP/2 error code and `description` is gun's
///   human-readable explanation.
///
/// - `ConnectionError` — Connection-level protocol error. The `code` field is
///   the HTTP/2 error code and `description` is gun's human-readable
///   explanation.
///
/// - `RemoteClosed` — The remote peer closed the connection without sending
///   an explicit error code. If it closed before the response head, the
///   server can have processed the request. So the client sends a GET, HEAD,
///   OPTIONS, TRACE, PUT or DELETE request once more on another connection,
///   and this error comes back only when that also fails. It sends a POST,
///   PATCH or other request only once (RFC 9110, section 9.2.2).
///
/// - `TimedOut` — No response was received within the configured timeout.
///   `timeout_ms` is the value that was configured.
///
/// - `ProcessDown` — The connection or stream owner process died unexpectedly.
///   `reason` describes why the process exited.
///
/// - `ConnectFailed` — Could not establish a connection to the server. Common
///   causes include connection refused (server not running), DNS resolution
///   failure (NXDOMAIN), and TLS handshake errors.
///
/// - `Unexpected` — An error that doesn't match any known pattern. `raw`
///   contains the Erlang term formatted as a string for debugging.
///
/// - `NoRecording` — The request has a recorder in playback mode, and no
///   recording matches it. The client sends nothing to the network.
///   `method` is the method in upper case, for example `"GET"`, and `url`
///   is the URL of the request after the recorder's request transformer:
///   the scheme, the host, the port when the request sets one, the path and
///   the query. `directory` is the directory that the recorder searched.
///   `nearest` holds at most 3 recordings with the same method and path,
///   nearest first: see `recorder.NearestRecording` and the recording guide
///   for the rule.
///
/// ## Example
///
/// ### Explain a transport error <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_explain_transport_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportError, ConnectFailed, Goaway, NoError, RefusedStream,
///   StreamReset, TimedOut, transport_error_to_string,
/// }
/// import gleam/int.{to_string}
///
/// pub fn explain(error: TransportError) -> String {
///   case error {
///     ConnectFailed(reason: reason) -> "Cannot reach server: " <> reason
///     TimedOut(timeout_ms: ms) -> "Timed out after " <> to_string(ms) <> "ms"
///     StreamReset(code: RefusedStream, ..) -> "The server refused the request"
///     Goaway(code: NoError, ..) -> "The server is going away"
///     _ -> transport_error_to_string(error)
///   }
/// }
/// ```
pub type TransportError {
  /// The recorder could not identify or save an exchange.
  RecordingFailed(cause: RecorderError)
  /// The peer reset this stream and supplied an HTTP/2 reason.
  StreamReset(code: Http2ErrorCode, description: String)
  /// The peer is closing the connection and accepting no new streams.
  Goaway(code: Http2ErrorCode, description: String)
  /// An HTTP/2 failure affected the connection as a whole.
  ConnectionError(code: Http2ErrorCode, description: String)
  /// The remote endpoint closed the connection before the exchange finished.
  RemoteClosed
  /// The request exceeded its deadline, in milliseconds.
  TimedOut(timeout_ms: Int)
  /// The process responsible for the request exited with this reason.
  ProcessDown(reason: String)
  /// The client could not establish a connection to the host.
  ConnectFailed(reason: String)
  /// The transport returned a failure outside the known cases.
  Unexpected(raw: String)
  /// Playback found no match. The nearest requests help diagnose the mismatch.
  NoRecording(
    method: String,
    url: String,
    directory: String,
    nearest: List(recorder.NearestRecording),
  )
}

/// Failure during streaming, distinguishing HTTP errors from transport errors.
///
/// When a streaming request (`stream_yielder` or `start_stream`) fails, the
/// failure is either an HTTP-level rejection (the server responded with a
/// non-2xx status) or a transport-level error (the connection broke).
///
/// ## Variants
///
/// - `HttpFailure` — The server returned a non-2xx status code before streaming
///   began. The full `HttpResponse` is available including status, headers
///   (useful for `retry-after`, `x-request-id`), and body.
///
/// - `TransportFailure` — A transport-level error occurred during connection
///   or streaming. See `TransportError` for the specific error variants.
///
/// ## Example
///
/// ### Explain a stream failure <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_explain_stream_failure.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type StreamFailure, ConnectFailed, HttpFailure, TransportFailure,
///   transport_error_to_string,
/// }
/// import gleam/int.{to_string}
///
/// pub fn explain_failure(failure: StreamFailure) -> String {
///   case failure {
///     HttpFailure(response: response) -> "HTTP " <> to_string(response.status)
///     TransportFailure(error: ConnectFailed(reason: reason)) ->
///       "Cannot connect: " <> reason
///     TransportFailure(error: error) -> transport_error_to_string(error)
///   }
/// }
/// ```
pub type StreamFailure {
  /// The stream received an unsuccessful HTTP response.
  HttpFailure(response: HttpResponse)
  /// The transport failed while opening or reading the stream.
  TransportFailure(error: TransportError)
}

/// Error types returned by `send()`.
///
/// ## Variants
///
/// - `ResponseError(response: HttpResponse)` — the server responded with a
///   4xx or 5xx status code. The full `HttpResponse` is available with status,
///   headers, and body. The body typically contains error details (e.g. JSON
///   error messages from an API, or HTML error pages).
///
/// - `RequestError(error: TransportError)` — the request could not be
///   completed due to a transport-level failure. Pattern match on the
///   `TransportError` for the specific cause, or use
///   `transport_error_to_string` for logging.
///
/// ## Example
///
/// ### Handle every send error <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_send_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, ConnectFailed, RequestError, ResponseError, send,
///   transport_error_to_string,
/// }
/// import gleam/int.{to_string}
///
/// pub fn send_and_describe(request: ClientRequest) -> String {
///   case send(request) {
///     Ok(response) -> "Got " <> to_string(response.status)
///     Error(ResponseError(response: response)) ->
///       "HTTP " <> to_string(response.status)
///     Error(RequestError(error: ConnectFailed(reason: reason))) ->
///       "Cannot connect: " <> reason
///     Error(RequestError(error: error)) ->
///       "Failed: " <> transport_error_to_string(error)
///   }
/// }
/// ```
pub type SendError {
  /// A server answered with an error status. Its body is still available.
  ResponseError(response: HttpResponse)
  /// The request failed before a usable response arrived.
  RequestError(error: TransportError)
}

/// Per-request protocol preference for HTTP connections.
///
/// Controls which HTTP protocol version gun negotiates when opening a connection.
/// The connection manager uses this to set gun's `protocols` option and, for TLS
/// connections, to align ALPN advertisement accordingly.
///
/// ## Variants
///
/// - `Http1Only` — HTTP/1.1 only. Maps to gun `protocols => [http]`.
///
/// - `Http2Only` — HTTP/2 only. For cleartext (TCP) connections this enables
///   h2c "prior knowledge" mode per RFC 7540 Section 3.4 — gun speaks HTTP/2
///   directly without an upgrade dance. For TLS connections this advertises
///   only `h2` via ALPN.
///
/// - `Http2Preferred` — Prefer HTTP/2, fall back to HTTP/1.1. Maps to gun
///   `protocols => [http2, http]`. This is the default for TLS connections
///   (ALPN negotiation). For TCP, this uses the HTTP/1.1 Upgrade mechanism
///   which most servers do not support — use `Http2Only` for cleartext
///   HTTP/2 instead.
///
/// ## Example
///
/// ### Use HTTP/2 only <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_http2_only.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, Http2Only, host, new, protocols, scheme,
/// }
/// import gleam/http.{Http}
///
/// pub fn http2_only_request() -> ClientRequest {
///   new()
///   |> scheme(Http)
///   |> host("internal-service.local")
///   |> protocols(Http2Only)
/// }
/// ```
pub type Protocols {
  /// Use HTTP/1.1 even if the peer supports HTTP/2.
  Http1Only
  /// Require HTTP/2 for this connection.
  Http2Only
  /// Prefer HTTP/2 and allow HTTP/1.1 when negotiation requires it.
  Http2Preferred
}

/// Minimum log level for dream_http_client's own log output.
///
/// Every log line of the client goes through one Erlang module,
/// `dream_http_client_log`, and this setting is the OTP logger module level
/// of that module (`logger:set_module_level/2`). It changes only the lines of
/// the client: the primary logger level and the logging of the rest of your
/// application stay the same.
///
/// ## Variants
///
/// - `LogDebug` — Every line. The client writes no debug lines, so this shows
///   the same lines as `LogInfo`.
/// - `LogInfo` — Info lines and warnings. The info line is
///   `[dream_http] connection closed: ...`, when a server closes an idle
///   connection.
/// - `LogWarning` — Warnings only (default): a connection that went down while a
///   request was on it, a body that the client cannot decompress, an unknown
///   content encoding, a recorder that does not answer, a recording that
///   cannot be read correctly, and a recorded stream that failed.
/// - `LogError` — Errors only. The client writes no error lines, so this
///   shows nothing.
/// - `LogNone` — No lines.
///
/// ## Example
///
/// ### Show the info lines <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_log_level.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   LogInfo, apply_transport_config, set_log_level, transport_config,
/// }
///
/// pub fn info_lines() -> Nil {
///   transport_config()
///   |> set_log_level(LogInfo)
///   |> apply_transport_config()
/// }
/// ```
pub type LogLevel {
  /// Include detailed events for diagnosing a connection.
  LogDebug
  /// Include routine connection events and more severe messages.
  LogInfo
  /// Report warnings and errors.
  LogWarning
  /// Report errors only.
  LogError
  /// Disable client logging.
  LogNone
}

/// HTTP client request configuration
///
/// Represents a complete HTTP request with all its components. Use the builder
/// pattern with functions like `host()`, `path()`, `method()`, etc. to configure
/// the request, then execute it with `send()`, `stream_yielder()`, or
/// `start_stream()` depending on whether you want a
/// blocking, pull-streaming, or callback-streaming API.
///
/// ## Fields
///
/// - `method`: The HTTP method (GET, POST, etc.)
/// - `scheme`: The protocol (HTTP or HTTPS)
/// - `host`: The server hostname
/// - `port`: Optional port number (defaults to 80 for HTTP, 443 for HTTPS)
/// - `path`: The request path (e.g., "/api/users")
/// - `query`: Optional query string (e.g., "?page=1&limit=10")
/// - `headers`: List of header name-value pairs
/// - `body`: The request body as a string
/// - `timeout`: Optional timeout in milliseconds (defaults to 30000ms)
/// - `recorder`: Optional recorder for request/response recording and playback
///
/// The type is opaque to ensure API stability. Use `new` with builder functions
/// to construct requests, and the getter functions to inspect request properties.
pub opaque type ClientRequest {
  ClientRequest(
    method: Method,
    scheme: Scheme,
    host: String,
    port: Option(Int),
    path: String,
    query: Option(String),
    headers: List(Header),
    body: BitArray,
    pull_on_demand: Bool,
    pull_idle_timeout: Option(Int),
    timeout: Option(Int),
    connect_timeout: Option(Int),
    auto_redirect: Option(Bool),
    recorder: Option(recorder.Recorder),
    on_stream_start: Option(fn(List(Header)) -> Nil),
    on_stream_chunk: Option(fn(BitArray) -> Nil),
    on_stream_end: Option(fn(List(Header)) -> Nil),
    on_stream_error: Option(fn(StreamFailure) -> Nil),
    protocols: Option(Protocols),
    certificate_authority_file: Option(String),
    pool: Option(ConnectionPool),
  )
}

/// A connection pool of its own for some requests.
///
/// Make one with `new_pool()`, keep it, and give it to requests with
/// `pool()`. Requests share connections only with requests that have the
/// same pool. The pool opens at most its `set_max_connections` connections to
/// each host.
///
/// The value is opaque. A pool has one limit, set when it is made, so two
/// requests cannot give the same pool different limits.
///
/// ## Example
///
/// ### Give the model calls their own pool <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_pool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, type ConnectionPool, body, get_pool,
///   get_pool_max_connections, host, new, new_pool, path,
/// }
/// import gleam/option.{type Option, map}
///
/// pub fn model_pool() -> ConnectionPool {
///   new_pool(max_connections: 3)
/// }
///
/// pub fn model_request(pool: ConnectionPool, prompt: String) -> ClientRequest {
///   new()
///   |> host("api.llm.example")
///   |> path("/v1/chat")
///   |> body(prompt)
///   |> client.pool(pool)
/// }
///
/// pub fn pool_limit(request: ClientRequest) -> Option(Int) {
///   get_pool(request)
///   |> map(get_pool_max_connections)
/// }
/// ```
pub opaque type ConnectionPool {
  ConnectionPool(id: Reference, max_connections: Int)
}

// ============================================================================
// Transport Configuration
// ============================================================================

/// Configuration for the HTTP transport layer
///
/// Controls connection pool behavior, gun client options, and log verbosity.
/// These settings are global and affect all subsequent HTTP requests.
/// Gun negotiates HTTP/2 automatically for TLS connections via ALPN,
/// falling back to HTTP/1.1. For cleartext (TCP) connections, the default
/// is HTTP/1.1 only; use `protocols(Http2Only)` on `ClientRequest` for
/// h2c (HTTP/2 over cleartext) per-request.
///
/// Create with `transport_config()`, configure with builder functions,
/// and apply with `apply_transport_config()`.
///
/// ## Example
///
/// ### Configure the pool <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_config.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   apply_transport_config, set_idle_timeout, set_max_connections,
///   transport_config,
/// }
///
/// pub fn configure_pool() -> Nil {
///   transport_config()
///   |> set_max_connections(200)
///   |> set_idle_timeout(120_000)
///   |> apply_transport_config()
/// }
/// ```
pub opaque type TransportConfig {
  TransportConfig(
    max_connections: Int,
    idle_timeout: Int,
    default_connect_timeout: Int,
    domain_lookup_timeout: Int,
    tls_handshake_timeout: Int,
    keepalive: Int,
    keepalive_tolerance: Int,
    max_concurrent_streams: Int,
    initial_connection_window_size: Int,
    initial_stream_window_size: Int,
    closing_timeout: Int,
    log_level: LogLevel,
    default_certificate_authority_file: Option(String),
  )
}

// ============================================================================
// Message-Based Streaming Types
// ============================================================================

/// Identifies one stream that `start_inbox_stream()` started
///
/// `start_inbox_stream()` returns a `RequestId`, and every `StreamMessage` of that
/// stream carries the same value in its `request_id` field. Compare the two
/// with `==` to tell apart the messages of streams that send to one inbox.
/// Give it to `stop_stream()` to stop the stream.
///
/// ## Notes
///
/// - The type is opaque. Only `start_inbox_stream()` makes a `RequestId`, and its
///   contents can change in any release.
/// - Two streams never have the same `RequestId` in one VM. A `RequestId`
///   means nothing in another VM or after a restart.
///
/// ## Example
///
/// ### Match a message to its stream <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_request_id.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   host, new, path, port, scheme, start_inbox_stream, stop_stream,
/// }
/// import gleam/erlang/process.{new_subject, receive}
/// import gleam/http.{Http}
///
/// pub fn first_message_is_ours() -> Result(Bool, String) {
///   let inbox = new_subject()
///   let request =
///     new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/stream/fast")
///   let request_id = start_inbox_stream(request, inbox)
///   let first_message = receive(inbox, 5000)
///   stop_stream(request_id)
///   case first_message {
///     // Every message of the stream carries the id that stream_to returned
///     Ok(message) -> Ok(message.request_id == request_id)
///     Error(Nil) -> Error("No message within 5 seconds")
///   }
/// }
/// ```
///
/// ## See Also
///
/// - `start_inbox_stream()`: starts a stream and returns its `RequestId`
/// - `stop_stream()`: stops the stream of a `RequestId`
pub opaque type RequestId {
  RequestId(stream: Pid)
}

/// A message that a stream of `start_inbox_stream()` sends to its inbox
///
/// A stream sends its messages to the inbox in this order:
///
/// 1. `StreamStart`: once, when the response headers arrive
/// 2. `Chunk`: zero or more times, one for each part of the body, in order
/// 3. `StreamEnd` or `StreamError`: exactly one of them, as the last message
///
/// A stream that fails before the response headers arrive, for example
/// because the connection is refused, sends only one `StreamError`. After
/// the last message, or after `stop_stream()` returns, the stream sends
/// nothing more.
///
/// Every message carries the `RequestId` that `start_inbox_stream()` returned, so
/// `message.request_id` works on each message.
///
/// ## Example
///
/// ### Handle stream messages in an actor <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/stream_to_actor.gleam#L57-L69"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// fn handle_stream_message(
///   state: State,
///   message: StreamMessage,
/// ) -> Next(State, StreamMessage) {
///   case message {
///     StreamStart(..) -> continue(state)
///     Chunk(data: data, ..) ->
///       continue(State(..state, body: append(state.body, data)))
///     StreamEnd(..) -> finish_download(state, Ok(state.body))
///     StreamError(error: error, ..) ->
///       finish_download(state, Error(stream_failure_to_string(error)))
///   }
/// }
/// ```
///
/// ## See Also
///
/// - `start_inbox_stream()`: starts a stream that sends these messages
/// - `stream_failure_to_string()`: describes the failure of a `StreamError`
pub type StreamMessage {
  /// The response headers arrived. Body chunks can follow.
  StreamStart(request_id: RequestId, headers: List(Header))
  /// The next part of the response body.
  Chunk(request_id: RequestId, data: BitArray)
  /// The body is complete. `headers` holds the trailing headers, and is
  /// empty when the response has none.
  StreamEnd(request_id: RequestId, headers: List(Header))
  /// The stream failed: a non-2xx response (`HttpFailure`), or a transport
  /// failure such as a refused connection, a dropped connection or a
  /// timeout (`TransportFailure`). No message follows it.
  StreamError(request_id: RequestId, error: StreamFailure)
}

/// Handle to a running HTTP stream
///
/// Opaque handle returned from `start_stream()` representing a stream running in
/// a dedicated BEAM process. Use this handle to control the stream lifecycle.
///
/// ## Lifecycle Management
///
/// - `run_until_stream_ends(handle)` - Wait for stream to complete
/// - `stop_stream_handle(handle)` - Stop the stream early
/// - `is_stream_active(handle)` - Check if still running
///
/// ## Process Isolation
///
/// Each stream runs in its own BEAM process, which means:
/// - Multiple streams run concurrently without blocking
/// - Stream crashes don't affect your application
/// - Your process mailbox stays clean (HTTP messages go to stream process)
/// - Callbacks execute in the stream process, not your process
///
/// ## Example
///
/// ### Wait for a stream <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_stream_handle.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   host, is_stream_active, new, path, port, run_until_stream_ends, scheme,
///   start_stream,
/// }
/// import gleam/http.{Http}
///
/// pub fn run_to_end() -> Bool {
///   let request =
///     new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/stream/fast")
///   let stream = start_stream(request)
///   // Wait for completion
///   run_until_stream_ends(stream)
///   // False: the stream is done
///   is_stream_active(stream)
/// }
/// ```
pub opaque type StreamHandle {
  StreamHandle(pid: Pid)
}

/// What the recorder of a request says to do with it.
type RecorderAnswer {
  /// A recording matches: play its response back.
  PlayRecording(response: RecordedResponse)
  /// No recording matches, and the recorder is not in playback mode: send
  /// the request to the network (and record it in record mode).
  SendLive
  /// Fail with this error, and send nothing to the network: no recording
  /// matches in playback mode (`NoRecording`), or the lookup failed.
  RecorderFailure(error: TransportError)
}

// The request of a pull stream that has not started yet.
type PullRequest {
  PullRequest(
    http_request: request.Request(BitArray),
    timeout_ms: Int,
    connect_timeout_ms: Int,
    auto_redirect: Bool,
    connection_settings: ConnectionSettings,
    pull_on_demand: Bool,
    pull_idle_timeout: Option(Int),
  )
}

// The state of the yielder of stream_yielder().
//
// - `YielderNotStarted`: no request went out yet. The first step sends it.
// - `YielderStreaming`: `owner` is the stream owner process of a running
//   stream.
// - `YielderComplete`: the last body chunk already ended the response.
//   The next step finishes any recording without another network read.
// - `YielderFailed`: the yielder yielded an `Error`. The stream owner gave
//   the lease back and stopped, so the next step is `Done`, and no request
//   goes out again.
//
// - `YielderPlaybackNotStarted`: playback of a recording, before the first
//   step.
// - `YielderPlayback`: playback of a recording. `chunks` are the chunks that
//   did not come yet, and `previous_due` is the time in milliseconds when
//   the previous chunk was due.
//
// `recording` is the stream that a recorder in record mode saves when the
// stream ends. A stream that fails is not saved.
type YielderState {
  YielderNotStarted(request: PullRequest, recording: Option(StreamRecording))
  YielderStreaming(owner: StreamOwner, recording: Option(StreamRecording))
  YielderComplete(recording: Option(StreamRecording))
  YielderFailed
  YielderPlaybackNotStarted(playback: Playback, timeout_ms: Int)
  YielderPlayback(
    chunks: List(recording.Chunk),
    previous_due: Int,
    timeout_ms: Int,
  )
}

// A message from the translator process of a stream. The Erlang shim builds
// these values, for example `{translator_chunk, Data}`.
type TranslatorMessage {
  TranslatorStart(status: Int, headers: List(Header))
  TranslatorChunk(data: BitArray)
  TranslatorEnd(headers: List(Header))
  TranslatorError(failure: StreamFailure)
}

// A message that a stream process receives.
type StreamProcessMessage {
  FromTranslator(message: TranslatorMessage)
  OwnerStopped
}

// What a stream process does with the stream: call the callbacks of
// start_stream(), or send messages to the inbox of start_inbox_stream().
type StreamHandlers {
  StreamHandlers(
    on_start: fn(List(Header)) -> Nil,
    on_chunk: fn(BitArray) -> Nil,
    on_end: fn(List(Header)) -> Nil,
    on_error: fn(StreamFailure) -> Nil,
  )
}

// A stream that a recorder in record mode saves when the stream ends.
// `chunks` holds the chunks newest first.
type StreamRecording {
  StreamRecording(
    recorder: recorder.Recorder,
    recorded_request: RecordedRequest,
    status: Int,
    headers: List(#(String, String)),
    chunks: List(recording.Chunk),
    last_chunk_time: Option(Int),
  )
}

// What playback of a recorded response gives a stream.
//
// - `PlaybackFailure`: the recorded status is outside 2xx. A live stream
//   gives `HttpFailure` with the whole body, and no chunk.
// - `PlaybackStream`: the recorded status is 2xx. A blocking recording is
//   one chunk with no delay.
type Playback {
  PlaybackFailure(failure: StreamFailure)
  PlaybackStream(headers: List(Header), chunks: List(recording.Chunk))
}

// The wait for the next recorded chunk.
//
// The `delay_ms` of a recorded chunk is the time from the arrival of the
// previous chunk to its own arrival. So a chunk is due `delay_ms` after the
// previous chunk was due, and playback waits only for the time that is
// left: a slow chunk handler does not make the stream slower than the
// recording. As in a live stream, the timeout of the request limits each
// wait for the next chunk.
type RecordedChunkWait {
  // The chunk comes after `wait_ms`.
  ChunkAfter(wait_ms: Int)
  // The timeout ends the wait first: after `timeout_ms`, the stream fails
  // with `TimedOut`.
  TimeoutAfter(timeout_ms: Int)
}

/// Why the bytes of an HTTP body could not be read as text.
pub type BodyError {
  /// The response is binary or uses a different encoding.
  InvalidUtf8
}

/// Read the body of a response as text
///
/// ## Parameters
///
/// - `response`: The response to read
///
/// ## Returns
///
/// - `Ok(String)`: The body, when it is valid UTF-8
/// - `Error(InvalidUtf8)`: The body is not valid UTF-8. Read `response.body` for
///   the bytes.
///
/// ## Example
///
/// ### Read the body as text <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_body_text.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type HttpResponse, InvalidUtf8, parse_body_text}
///
/// pub fn text_of(response: HttpResponse) -> String {
///   case parse_body_text(response) {
///     Ok(text) -> text
///     Error(InvalidUtf8) -> "The body is not text"
///   }
/// }
/// ```
pub fn parse_body_text(response: HttpResponse) -> Result(String, BodyError) {
  bit_array.to_string(response.body) |> replace_error(InvalidUtf8)
}

/// Convert a `TransportError` to a human-readable string for logging.
///
/// Produces a single-line summary suitable for log messages. For programmatic
/// error handling, pattern match on the `TransportError` variants instead.
///
/// `NoRecording` is the one error with more lines. The first line names the
/// request. Then each nearest recording shows its path and the parts that
/// differ, with the recorded value on a `-` line and the requested value on
/// a `+` line. With no nearest recording, the second line names the
/// directory that the recorder searched.
///
/// ## Example
///
/// ### Describe a transport error <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_error_to_string.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{ConnectFailed, transport_error_to_string}
///
/// pub fn connect_failed_message() -> String {
///   transport_error_to_string(ConnectFailed(reason: "Connection refused"))
/// }
/// ```
pub fn transport_error_to_string(error: TransportError) -> String {
  case error {
    StreamReset(code: code, description: description) ->
      "Stream reset (" <> format_http2_error_code(code) <> "): " <> description
    Goaway(code: code, description: description) ->
      "GOAWAY (" <> format_http2_error_code(code) <> "): " <> description
    ConnectionError(code: code, description: description) ->
      "Connection error ("
      <> format_http2_error_code(code)
      <> "): "
      <> description
    RemoteClosed -> "Remote closed connection"
    TimedOut(timeout_ms: ms) -> "Timed out after " <> int.to_string(ms) <> "ms"
    ProcessDown(reason: reason) -> "Process down: " <> reason
    ConnectFailed(reason: reason) -> "Connection failed: " <> reason
    RecordingFailed(cause) -> format_recorder_error(cause)
    Unexpected(raw: raw) -> "Unexpected error: " <> raw
    NoRecording(
      method: method,
      url: url,
      directory: directory,
      nearest: nearest,
    ) ->
      "No recording matches "
      <> method
      <> " "
      <> url
      <> "\n"
      <> format_nearest(directory, nearest)
  }
}

/// Maps a `TransportError` to the shared error of the Dream packages, and
/// keeps the `TransportError` as the cause.
///
/// - `TimedOut` gives `Timeout`
/// - `ConnectFailed` gives `Unavailable`: the client could not open a
///   connection to the server
/// - Every other error gives `Failed`
///
/// `RemoteClosed` and `ConnectionError` give `Failed`, not `Unavailable`.
/// The client reached the server for both of them. After `RemoteClosed`, the
/// server can have processed the request. `ConnectionError` is a broken
/// HTTP/2 protocol rule.
///
/// A `ResponseError` of `send` is not a `TransportError`: the server answered.
/// Read its status to decide what it means for your app.
///
/// The message is text for developers and logs, not for the users of an app.
///
/// ## Example
///
/// ### Write a log line for a transport error <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_error_to_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{get_kind_name, get_message}
/// import dream_http_client/client.{type TransportError, transport_error_to_error}
///
/// pub fn log_line(error: TransportError) -> String {
///   let shared = transport_error_to_error(error)
///   get_kind_name(shared) <> ": " <> get_message(shared)
/// }
/// ```
pub fn transport_error_to_error(
  error: TransportError,
) -> Error(TransportError) {
  case error {
    TimedOut(timeout_ms: ms) ->
      Timeout(
        "the HTTP request got no response in " <> int.to_string(ms) <> " ms",
        error,
      )
    ConnectFailed(reason: reason) ->
      Unavailable(
        "the HTTP client could not connect to the server: " <> reason,
        error,
      )
    StreamReset(..)
    | Goaway(..)
    | ConnectionError(..)
    | RemoteClosed
    | ProcessDown(..)
    | RecordingFailed(..)
    | Unexpected(..)
    | NoRecording(..) ->
      dream_errors.Failed(
        "the HTTP request failed: " <> transport_error_to_string(error),
        error,
      )
  }
}

/// Convert a `StreamFailure` to a human-readable string for logging.
///
/// Produces a single-line summary suitable for log messages. For programmatic
/// error handling, pattern match on the `StreamFailure` variants instead.
///
/// ## Example
///
/// ### Describe a stream failure <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_stream_failure_to_string.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   TimedOut, TransportFailure, stream_failure_to_string,
/// }
///
/// pub fn timeout_message() -> String {
///   stream_failure_to_string(TransportFailure(error: TimedOut(timeout_ms: 5000)))
/// }
/// ```
pub fn stream_failure_to_string(failure: StreamFailure) -> String {
  case failure {
    HttpFailure(response: response) ->
      "HTTP "
      <> int.to_string(response.status)
      <> ": "
      <> format_body(response.body)
    TransportFailure(error: error) -> transport_error_to_string(error)
  }
}

/// Make a connection pool
///
/// Make a pool one time, for example when the application starts, and keep
/// the value with the other services of the application. Each call makes a
/// new pool with its own connections, so a pool made for each request would
/// never use a connection again.
///
/// ## Parameters
///
/// - `set_max_connections`: The most connections the pool opens to one host
///
/// ## Returns
///
/// A new pool with no connections. The pool opens a connection when a
/// request needs one.
///
/// ## Example
///
/// ### Give the model calls their own pool <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_pool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, type ConnectionPool, body, get_pool,
///   get_pool_max_connections, host, new, new_pool, path,
/// }
/// import gleam/option.{type Option, map}
///
/// pub fn model_pool() -> ConnectionPool {
///   new_pool(max_connections: 3)
/// }
///
/// pub fn model_request(pool: ConnectionPool, prompt: String) -> ClientRequest {
///   new()
///   |> host("api.llm.example")
///   |> path("/v1/chat")
///   |> body(prompt)
///   |> client.pool(pool)
/// }
///
/// pub fn pool_limit(request: ClientRequest) -> Option(Int) {
///   get_pool(request)
///   |> map(get_pool_max_connections)
/// }
/// ```
pub fn new_pool(max_connections max_connections: Int) -> ConnectionPool {
  ConnectionPool(id: reference.new(), max_connections:)
}

/// Get the connection limit of a pool
///
/// ## Parameters
///
/// - `pool`: The pool to read
///
/// ## Returns
///
/// The most connections the pool opens to one host.
///
/// ## Example
///
/// ### Give the model calls their own pool <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_pool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, type ConnectionPool, body, get_pool,
///   get_pool_max_connections, host, new, new_pool, path,
/// }
/// import gleam/option.{type Option, map}
///
/// pub fn model_pool() -> ConnectionPool {
///   new_pool(max_connections: 3)
/// }
///
/// pub fn model_request(pool: ConnectionPool, prompt: String) -> ClientRequest {
///   new()
///   |> host("api.llm.example")
///   |> path("/v1/chat")
///   |> body(prompt)
///   |> client.pool(pool)
/// }
///
/// pub fn pool_limit(request: ClientRequest) -> Option(Int) {
///   get_pool(request)
///   |> map(get_pool_max_connections)
/// }
/// ```
pub fn get_pool_max_connections(pool: ConnectionPool) -> Int {
  pool.max_connections
}

/// Default client request configuration
///
/// Creates a new `ClientRequest` with sensible defaults:
/// - Method: GET
/// - Scheme: HTTPS
/// - Host: "localhost"
/// - Port: None (uses default for scheme)
/// - Path: "" (empty)
/// - Query: None
/// - Headers: [] (empty)
/// - Body: "" (empty)
/// - Timeout: None (uses default 30000ms)
///
/// Use this as the starting point for building requests with the builder pattern.
///
/// ## Example
///
/// ### Build a request <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_new.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, host, method, new, path}
/// import gleam/http.{Get}
///
/// pub fn user_request() -> ClientRequest {
///   new()
///   |> host("api.example.com")
///   |> path("/users/123")
///   |> method(Get)
/// }
/// ```
pub fn new() -> ClientRequest {
  ClientRequest(
    method: Get,
    scheme: Https,
    host: "localhost",
    port: None,
    path: "",
    query: None,
    headers: [],
    body: <<>>,
    pull_on_demand: False,
    pull_idle_timeout: None,
    timeout: None,
    connect_timeout: None,
    auto_redirect: None,
    recorder: None,
    on_stream_start: None,
    on_stream_chunk: None,
    on_stream_end: None,
    on_stream_error: None,
    protocols: None,
    certificate_authority_file: None,
    pool: None,
  )
}

/// Set the HTTP method for the request
///
/// Use the client constants such as `post` or pass a `gleam/http.Method`
/// directly. Both forms use the same type, including custom methods.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `method_value`: The HTTP method to use
///
/// ## Returns
///
/// A new `ClientRequest` with the method updated.
///
/// ## Example
///
/// ### Set the method <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_method.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, method, new, post}
///
/// pub fn post_request() -> ClientRequest {
///   new()
///   |> method(post)
/// }
/// ```
pub fn method(
  client_request: ClientRequest,
  method_value: Method,
) -> ClientRequest {
  ClientRequest(..client_request, method: method_value)
}

/// Set the scheme (protocol) for the request
///
/// Configures whether to use HTTP or HTTPS. Defaults to HTTPS for security.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `scheme_value`: The protocol scheme (`http.Http` or `http.Https`)
///
/// ## Returns
///
/// A new `ClientRequest` with the scheme updated.
///
/// ## Example
///
/// ### Set the scheme <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_scheme.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, new, scheme}
/// import gleam/http.{Http}
///
/// pub fn plain_http_request() -> ClientRequest {
///   new()
///   |> scheme(Http)
/// }
/// ```
pub fn scheme(
  client_request: ClientRequest,
  scheme_value: Scheme,
) -> ClientRequest {
  ClientRequest(..client_request, scheme: scheme_value)
}

/// Set the host for the request
///
/// Sets the server hostname or IP address. This is required for all requests.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `host_value`: The hostname (e.g., "api.example.com" or "192.168.1.1")
///
/// ## Returns
///
/// A new `ClientRequest` with the host updated.
///
/// ## Example
///
/// ### Set the host <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_host.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, host, new}
///
/// pub fn api_request() -> ClientRequest {
///   new()
///   |> host("api.example.com")
/// }
/// ```
pub fn host(
  client_request: ClientRequest,
  host_value: String,
) -> ClientRequest {
  ClientRequest(..client_request, host: host_value)
}

/// Set the port for the request
///
/// Sets a custom port number. If not set, defaults to 80 for HTTP and 443
/// for HTTPS. Only set this if you're using a non-standard port.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `port_value`: The port number (e.g., 8080, 3000)
///
/// ## Returns
///
/// A new `ClientRequest` with the port updated.
///
/// ## Example
///
/// ### Set the port <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_port.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, host, new, port}
///
/// pub fn local_request() -> ClientRequest {
///   new()
///   |> host("localhost")
///   |> port(3000)
/// }
/// ```
pub fn port(client_request: ClientRequest, port_value: Int) -> ClientRequest {
  ClientRequest(..client_request, port: option.Some(port_value))
}

/// Set the path for the request
///
/// Sets the request path. Should start with "/" for absolute paths.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `path_value`: The path (e.g., "/api/users" or "/api/users/123")
///
/// ## Returns
///
/// A new `ClientRequest` with the path updated.
///
/// ## Example
///
/// ### Set the path <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_path.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, new, path}
///
/// pub fn user_request() -> ClientRequest {
///   new()
///   |> path("/api/users/123")
/// }
/// ```
pub fn path(
  client_request: ClientRequest,
  path_value: String,
) -> ClientRequest {
  ClientRequest(..client_request, path: path_value)
}

/// Set the query string for the request
///
/// Sets the query string portion of the URL. Do not include the leading "?".
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `query_value`: The query string (e.g., "page=1&limit=10")
///
/// ## Returns
///
/// A new `ClientRequest` with the query string updated.
///
/// ## Example
///
/// ### Set the query string <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_query.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, new, path, query}
///
/// pub fn first_page_request() -> ClientRequest {
///   new()
///   |> path("/api/users")
///   |> query("page=1&limit=10")
/// }
/// ```
pub fn query(
  client_request: ClientRequest,
  query_value: String,
) -> ClientRequest {
  ClientRequest(..client_request, query: option.Some(query_value))
}

/// Set the headers for the request
///
/// Replaces all existing headers with the provided list. Use `add_header()`
/// to add a single header without replacing existing ones.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `headers_value`: List of header tuples `#(name, value)`
///
/// ## Returns
///
/// A new `ClientRequest` with headers replaced.
///
/// ## Example
///
/// ### Set the headers <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_headers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, Header, headers, new}
///
/// pub fn json_api_request(token: String) -> ClientRequest {
///   new()
///   |> headers([
///     Header("Authorization", "Bearer " <> token),
///     Header("Content-Type", "application/json"),
///   ])
/// }
/// ```
pub fn headers(
  client_request: ClientRequest,
  headers_value: List(Header),
) -> ClientRequest {
  ClientRequest(..client_request, headers: headers_value)
}

/// Set the body for the request
///
/// Sets the request body as a string. Typically used for POST, PUT, and PATCH
/// requests. For JSON, serialize your data first. For a body that is not
/// text, such as a file, use `set_body_bits()`.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `body_value`: The request body as a string
///
/// ## Returns
///
/// A new `ClientRequest` with the body updated.
///
/// ## Example
///
/// ### Send a JSON body <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_body.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, body, method, new}
/// import gleam/http.{Post}
/// import gleam/json.{object, string, to_string}
///
/// pub fn create_user_request() -> ClientRequest {
///   let json_body =
///     object([
///       #("name", string("Alice")),
///       #("email", string("alice@example.com")),
///     ])
///
///   new()
///   |> method(Post)
///   |> body(to_string(json_body))
/// }
/// ```
pub fn body(
  client_request: ClientRequest,
  body_value: String,
) -> ClientRequest {
  ClientRequest(..client_request, body: <<body_value:utf8>>)
}

/// Set the body for the request as bytes
///
/// Sets the request body to the exact bytes of `body_value`. Use it for a
/// body that is not text: a file, an image, or text in an encoding that is
/// not UTF-8. For text, `body()` is shorter.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `body_value`: The request body as bytes
///
/// ## Returns
///
/// A new `ClientRequest` with the body updated.
///
/// ## Example
///
/// ### Upload a file <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_body_bits.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, add_header, host, method, new, path, set_body_bits,
/// }
/// import gleam/http.{Put}
///
/// pub fn upload_request(file: BitArray) -> ClientRequest {
///   new()
///   |> method(Put)
///   |> host("files.example.com")
///   |> path("/reports/2026.pdf")
///   |> add_header("Content-Type", "application/pdf")
///   |> set_body_bits(file)
/// }
/// ```
pub fn set_body_bits(
  client_request: ClientRequest,
  body_value: BitArray,
) -> ClientRequest {
  ClientRequest(..client_request, body: body_value)
}

/// Set the recorder for the request
///
/// Attaches a recorder to the request for recording or playback.
/// The recorder must be started with `recorder.start()` before use.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `recorder_value`: The recorder to attach
///
/// ## Returns
///
/// A new `ClientRequest` with the recorder attached.
///
/// ## Example
///
/// ### Attach a recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, host, recorder}
/// import dream_http_client/recorder.{
///   type RecorderError, Record, directory, mode, start,
/// }
/// import gleam/result.{map}
///
/// pub fn recorded_request(
///   mocks_directory: String,
/// ) -> Result(ClientRequest, RecorderError) {
///   use rec <- map(
///     recorder.new()
///     |> directory(mocks_directory)
///     |> mode(Record)
///     |> start(),
///   )
///   client.new() |> host("api.example.com") |> recorder(rec)
/// }
/// ```
pub fn recorder(
  client_request: ClientRequest,
  recorder_value: recorder.Recorder,
) -> ClientRequest {
  ClientRequest(..client_request, recorder: Some(recorder_value))
}

/// Set the timeout for the request in milliseconds
///
/// Sets how long to wait for a response before timing out. If not set,
/// defaults to 30000ms (30 seconds).
///
/// ## Parameters
///
/// - `timeout_ms`: Timeout duration in milliseconds
///
/// ## Example
///
/// ### Set a timeout <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_timeout.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, host, new, timeout}
///
/// pub fn slow_request() -> ClientRequest {
///   new()
///   |> host("slow-api.example.com")
///   |> timeout(60_000)
/// }
/// ```
pub fn timeout(
  client_request: ClientRequest,
  timeout_ms: Int,
) -> ClientRequest {
  ClientRequest(..client_request, timeout: option.Some(timeout_ms))
}

/// Ask for one body chunk per call to the live yielder.
///
/// The first pull starts the request. Each subsequent pull allows Gun to
/// deliver another chunk. The default allows 16 chunks of read-ahead.
/// HTTP/2 frames and bytes already in transit may still be buffered.
/// A one-at-a-time HTTP/1.1 response with data retires its connection.
/// Callbacks, inbox streams and playback keep their usual behavior.
///
/// ### Read on demand <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_pull.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, set_pull_on_demand}
///
/// pub fn set_download_policy(request: ClientRequest) -> ClientRequest {
///   request |> set_pull_on_demand
/// }
/// ```
pub fn set_pull_on_demand(client_request: ClientRequest) -> ClientRequest {
  ClientRequest(..client_request, pull_on_demand: True)
}

/// Cancel an unfinished live yielder when the reader pauses too long.
///
/// There is no idle deadline by default. This timer runs between delivering
/// a nonfinal chunk and the next pull. The request timeout still governs
/// waiting for the server. After cancellation the next pull yields
/// `Error(TransportFailure(TimedOut(milliseconds)))` once, then the stream ends.
///
/// Use 1 through 4,294,967,295 milliseconds. Values outside this range
/// return `Invalid` with the supplied value before the request is sent.
///
/// ### Set the allowed pause between reads <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_pull_idle.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_http_client/client.{type ClientRequest, set_pull_idle_timeout}
///
/// pub fn set_reader_pause(
///   request: ClientRequest,
///   milliseconds: Int,
/// ) -> Result(ClientRequest, Error(Int)) {
///   request |> set_pull_idle_timeout(milliseconds)
/// }
/// ```
pub fn set_pull_idle_timeout(
  client_request: ClientRequest,
  milliseconds: Int,
) -> Result(ClientRequest, Error(Int)) {
  case is_valid_pull_idle_timeout(milliseconds) {
    True ->
      Ok(ClientRequest(..client_request, pull_idle_timeout: Some(milliseconds)))
    False ->
      Error(Invalid(
        "pull idle timeout must be 1 to 4294967295 ms",
        milliseconds,
      ))
  }
}

/// Set TCP connection timeout in milliseconds
///
/// Controls how long to wait for the TCP connection to be established.
/// This is separate from the request `timeout()`, which controls the total
/// time for the entire HTTP request/response cycle.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `ms`: Connection timeout in milliseconds (default: 15000)
///
/// ## Example
///
/// ### Set a connect timeout <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_connect_timeout.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type SendError, host, new, path, port, scheme, send, set_connect_timeout,
/// }
/// import gleam/http.{Http}
/// import gleam/result.{map}
///
/// pub fn fetch_with_connect_timeout() -> Result(BitArray, SendError) {
///   new()
///   |> scheme(Http)
///   |> host("localhost")
///   |> port(9876)
///   |> path("/text")
///   |> set_connect_timeout(5000)
///   |> send()
///   |> map(fn(response) { response.body })
/// }
/// ```
pub fn set_connect_timeout(
  client_request: ClientRequest,
  ms: Int,
) -> ClientRequest {
  ClientRequest(..client_request, connect_timeout: option.Some(ms))
}

/// Set whether HTTP redirects are followed automatically
///
/// When enabled (default), the client follows 3xx redirects automatically
/// and returns the final response. When disabled, the 3xx response is
/// returned as `Ok(HttpResponse(...))` with the redirect status code and
/// Location header visible, allowing manual redirect handling.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `enabled`: Whether to follow redirects automatically (default: True)
///
/// ## Example
///
/// ### Inspect a redirect <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_auto_redirect.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type SendError, host, new, path, port, scheme, send, set_auto_redirect,
/// }
/// import gleam/http.{Http}
/// import gleam/result.{map}
///
/// pub fn redirect_status() -> Result(Int, SendError) {
///   // Disable auto-redirect to inspect the 3xx response
///   new()
///   |> scheme(Http)
///   |> host("localhost")
///   |> port(9876)
///   |> path("/redirect/301")
///   |> set_auto_redirect(False)
///   |> send()
///   |> map(fn(response) { response.status })
/// }
/// ```
pub fn set_auto_redirect(
  client_request: ClientRequest,
  enabled: Bool,
) -> ClientRequest {
  ClientRequest(..client_request, auto_redirect: option.Some(enabled))
}

/// Set the protocol preference for the connection.
///
/// Controls which HTTP protocol version gun negotiates when opening a connection.
/// When not set, defaults to HTTP/2 preferred (via ALPN) for HTTPS connections
/// and HTTP/1.1 only for HTTP connections.
///
/// For HTTP/2 over cleartext (h2c), use `Http2Only` with `scheme(http.Http)`:
///
/// ### Use HTTP/2 only <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_http2_only.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, Http2Only, host, new, protocols, scheme,
/// }
/// import gleam/http.{Http}
///
/// pub fn http2_only_request() -> ClientRequest {
///   new()
///   |> scheme(Http)
///   |> host("internal-service.local")
///   |> protocols(Http2Only)
/// }
/// ```
pub fn protocols(
  client_request: ClientRequest,
  preference: Protocols,
) -> ClientRequest {
  ClientRequest(..client_request, protocols: option.Some(preference))
}

/// Trust only the certificate authorities in a PEM file for this request
///
/// Over HTTPS, the client checks the server's certificate against the system
/// certificate authorities. With this setting, the request trusts the
/// certificate authorities in `path` in their place, the same as
/// `curl --cacert`. Use it for services with a private certificate
/// authority, and for test servers with their own certificate.
///
/// This setting wins over `set_default_certificate_authority_file()`. Requests
/// with different settings never share a connection. Plain HTTP requests
/// ignore it.
///
/// If the file cannot be read, the request fails with a transport error.
///
/// ## Example
///
/// ### Read the request settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_request_settings.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, get_auto_redirect, get_certificate_authority_file,
///   get_connect_timeout, host, new, set_auto_redirect,
///   set_certificate_authority_file, set_connect_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn internal_request() -> ClientRequest {
///   new()
///   |> host("internal.example.com")
///   |> set_certificate_authority_file("certs/internal-ca.pem")
///   |> set_connect_timeout(2000)
///   |> set_auto_redirect(False)
/// }
///
/// pub fn request_settings(
///   request: ClientRequest,
/// ) -> #(Option(String), Option(Int), Option(Bool)) {
///   #(
///     get_certificate_authority_file(request),
///     get_connect_timeout(request),
///     get_auto_redirect(request),
///   )
/// }
/// ```
pub fn set_certificate_authority_file(
  client_request: ClientRequest,
  path: String,
) -> ClientRequest {
  ClientRequest(..client_request, certificate_authority_file: option.Some(path))
}

/// Send this request through a connection pool of its own
///
/// Without this setting, every request uses the default pool, and
/// `set_max_connections()` of the transport config limits the connections to
/// each host. With it, the request shares connections only with requests
/// that have the same pool, and that pool opens at most its own
/// `set_max_connections` connections to each host. A busy caller with a pool of
/// its own does not use up the connections of other callers, and a small
/// limit holds one caller back without a change for the others.
///
/// When every connection of the pool is full, the request waits for room up
/// to its timeout, and then fails with `TimedOut`. On HTTP/2, one
/// connection carries as many requests as the server allows, so the limit
/// is on connections, not on requests.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `pool`: A pool from `new_pool()`
///
/// ## Returns
///
/// The request with the pool set.
///
/// ## Example
///
/// ### Give the model calls their own pool <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_pool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, type ConnectionPool, body, get_pool,
///   get_pool_max_connections, host, new, new_pool, path,
/// }
/// import gleam/option.{type Option, map}
///
/// pub fn model_pool() -> ConnectionPool {
///   new_pool(max_connections: 3)
/// }
///
/// pub fn model_request(pool: ConnectionPool, prompt: String) -> ClientRequest {
///   new()
///   |> host("api.llm.example")
///   |> path("/v1/chat")
///   |> body(prompt)
///   |> client.pool(pool)
/// }
///
/// pub fn pool_limit(request: ClientRequest) -> Option(Int) {
///   get_pool(request)
///   |> map(get_pool_max_connections)
/// }
/// ```
pub fn pool(
  client_request: ClientRequest,
  pool: ConnectionPool,
) -> ClientRequest {
  ClientRequest(..client_request, pool: option.Some(pool))
}

/// Create a transport configuration with default values
///
/// Returns a `TransportConfig` with sensible defaults:
/// - max_connections: 50 (TCP connections per host)
/// - idle_timeout: 60_000ms (close idle connections after 60s)
/// - default_connect_timeout: 15_000ms (TCP connection timeout)
/// - domain_lookup_timeout: 5_000ms (DNS resolution timeout)
/// - tls_handshake_timeout: 10_000ms (TLS negotiation timeout)
/// - keepalive: 30_000ms (HTTP/2 ping interval)
/// - keepalive_tolerance: 3 (unack'd pings before disconnect)
/// - max_concurrent_streams: 100 (the HTTP/2 SETTINGS_MAX_CONCURRENT_STREAMS
///   value that the client sends to the server)
/// - initial_connection_window_size: 65_535 (HTTP/2 connection flow control)
/// - initial_stream_window_size: 65_535 (HTTP/2 per-stream flow control)
/// - closing_timeout: 15_000ms (graceful shutdown wait)
/// - log_level: LogWarning (minimum severity for dream log output: warnings
///   only. The application starts with this level, and a server that closes
///   an idle connection writes no line)
/// - default_certificate_authority_file: None (trust the system certificate
///   authorities over TLS)
///
/// ## Example
///
/// ### Tune the transport <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_tuning.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, keepalive, set_closing_timeout,
///   set_default_certificate_authority_file, set_default_connect_timeout,
///   set_domain_lookup_timeout, set_idle_timeout,
///   set_initial_connection_window_size, set_initial_stream_window_size,
///   set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
///   set_tls_handshake_timeout, transport_config,
/// }
///
/// pub fn tuned_transport() -> TransportConfig {
///   transport_config()
///   |> set_max_connections(100)
///   |> set_idle_timeout(30_000)
///   |> set_default_connect_timeout(5000)
///   |> set_domain_lookup_timeout(2000)
///   |> set_tls_handshake_timeout(5000)
///   |> keepalive(10_000)
///   |> set_keepalive_tolerance(3)
///   |> set_max_concurrent_streams(200)
///   |> set_initial_connection_window_size(1_048_576)
///   |> set_initial_stream_window_size(262_144)
///   |> set_closing_timeout(5000)
///   |> set_default_certificate_authority_file("certs/ca.pem")
/// }
/// ```
pub fn transport_config() -> TransportConfig {
  TransportConfig(
    max_connections: 50,
    idle_timeout: 60_000,
    default_connect_timeout: 15_000,
    domain_lookup_timeout: 5000,
    tls_handshake_timeout: 10_000,
    keepalive: 30_000,
    keepalive_tolerance: 3,
    max_concurrent_streams: 100,
    initial_connection_window_size: 65_535,
    initial_stream_window_size: 65_535,
    closing_timeout: 15_000,
    log_level: LogWarning,
    default_certificate_authority_file: None,
  )
}

/// Set maximum TCP connections per host
///
/// Controls how many simultaneous TCP connections can be open to a single
/// host. With HTTP/2, a single connection supports multiplexed streams,
/// so fewer connections are needed than with HTTP/1.1.
///
/// An HTTP/1.1 connection carries one request at a time. An HTTP/2
/// connection carries as many streams as the server allows with
/// `SETTINGS_MAX_CONCURRENT_STREAMS`. The pool opens a new connection only
/// when every connection to the host is full. When `count` connections are
/// full, a new request waits for room up to its timeout, and then fails
/// with `TimedOut`.
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `count`: Maximum connections per host (default: 50)
///
/// ## Example
///
/// ### Allow more connections <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_max_connections.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   apply_transport_config, set_max_connections, transport_config,
/// }
///
/// pub fn allow_more_connections() -> Nil {
///   transport_config()
///   |> set_max_connections(200)
///   |> apply_transport_config()
/// }
/// ```
pub fn set_max_connections(
  config: TransportConfig,
  count: Int,
) -> TransportConfig {
  TransportConfig(..config, max_connections: count)
}

/// Set idle connection timeout in milliseconds
///
/// Controls how long an idle connection is held open before being closed.
/// Longer timeouts improve connection reuse but consume resources. A
/// connection that serves a response, for example a long stream, is not
/// idle and stays open. The pool checks for idle connections once per
/// timeout, so an idle connection closes between one and two timeouts after
/// its last use. A new value applies at once: `apply_transport_config` makes
/// the pool replace the check that it scheduled with the old value.
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `ms`: Idle timeout in milliseconds (default: 60_000)
///
/// ## Example
///
/// ### Keep idle connections longer <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_idle_timeout.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   apply_transport_config, set_idle_timeout, transport_config,
/// }
///
/// pub fn keep_idle_connections() -> Nil {
///   transport_config()
///   |> set_idle_timeout(120_000)
///   |> apply_transport_config()
/// }
/// ```
pub fn set_idle_timeout(config: TransportConfig, ms: Int) -> TransportConfig {
  TransportConfig(..config, idle_timeout: ms)
}

/// Set default TCP connection timeout in milliseconds
///
/// The default timeout for establishing a TCP connection when not
/// overridden per-request via `set_connect_timeout()`.
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `ms`: Connection timeout in milliseconds (default: 15_000)
///
/// ## Example
///
/// ### Tune the transport <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_tuning.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, keepalive, set_closing_timeout,
///   set_default_certificate_authority_file, set_default_connect_timeout,
///   set_domain_lookup_timeout, set_idle_timeout,
///   set_initial_connection_window_size, set_initial_stream_window_size,
///   set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
///   set_tls_handshake_timeout, transport_config,
/// }
///
/// pub fn tuned_transport() -> TransportConfig {
///   transport_config()
///   |> set_max_connections(100)
///   |> set_idle_timeout(30_000)
///   |> set_default_connect_timeout(5000)
///   |> set_domain_lookup_timeout(2000)
///   |> set_tls_handshake_timeout(5000)
///   |> keepalive(10_000)
///   |> set_keepalive_tolerance(3)
///   |> set_max_concurrent_streams(200)
///   |> set_initial_connection_window_size(1_048_576)
///   |> set_initial_stream_window_size(262_144)
///   |> set_closing_timeout(5000)
///   |> set_default_certificate_authority_file("certs/ca.pem")
/// }
/// ```
pub fn set_default_connect_timeout(
  config: TransportConfig,
  ms: Int,
) -> TransportConfig {
  TransportConfig(..config, default_connect_timeout: ms)
}

/// Set DNS resolution timeout in milliseconds
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `ms`: DNS lookup timeout in milliseconds (default: 5_000)
///
/// ## Example
///
/// ### Tune the transport <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_tuning.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, keepalive, set_closing_timeout,
///   set_default_certificate_authority_file, set_default_connect_timeout,
///   set_domain_lookup_timeout, set_idle_timeout,
///   set_initial_connection_window_size, set_initial_stream_window_size,
///   set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
///   set_tls_handshake_timeout, transport_config,
/// }
///
/// pub fn tuned_transport() -> TransportConfig {
///   transport_config()
///   |> set_max_connections(100)
///   |> set_idle_timeout(30_000)
///   |> set_default_connect_timeout(5000)
///   |> set_domain_lookup_timeout(2000)
///   |> set_tls_handshake_timeout(5000)
///   |> keepalive(10_000)
///   |> set_keepalive_tolerance(3)
///   |> set_max_concurrent_streams(200)
///   |> set_initial_connection_window_size(1_048_576)
///   |> set_initial_stream_window_size(262_144)
///   |> set_closing_timeout(5000)
///   |> set_default_certificate_authority_file("certs/ca.pem")
/// }
/// ```
pub fn set_domain_lookup_timeout(
  config: TransportConfig,
  ms: Int,
) -> TransportConfig {
  TransportConfig(..config, domain_lookup_timeout: ms)
}

/// Set TLS handshake timeout in milliseconds
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `ms`: TLS negotiation timeout in milliseconds (default: 10_000)
///
/// ## Example
///
/// ### Tune the transport <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_tuning.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, keepalive, set_closing_timeout,
///   set_default_certificate_authority_file, set_default_connect_timeout,
///   set_domain_lookup_timeout, set_idle_timeout,
///   set_initial_connection_window_size, set_initial_stream_window_size,
///   set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
///   set_tls_handshake_timeout, transport_config,
/// }
///
/// pub fn tuned_transport() -> TransportConfig {
///   transport_config()
///   |> set_max_connections(100)
///   |> set_idle_timeout(30_000)
///   |> set_default_connect_timeout(5000)
///   |> set_domain_lookup_timeout(2000)
///   |> set_tls_handshake_timeout(5000)
///   |> keepalive(10_000)
///   |> set_keepalive_tolerance(3)
///   |> set_max_concurrent_streams(200)
///   |> set_initial_connection_window_size(1_048_576)
///   |> set_initial_stream_window_size(262_144)
///   |> set_closing_timeout(5000)
///   |> set_default_certificate_authority_file("certs/ca.pem")
/// }
/// ```
pub fn set_tls_handshake_timeout(
  config: TransportConfig,
  ms: Int,
) -> TransportConfig {
  TransportConfig(..config, tls_handshake_timeout: ms)
}

/// Set HTTP/2 keepalive ping interval in milliseconds
///
/// How often to send HTTP/2 PING frames to keep the connection alive
/// and detect dead connections.
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `ms`: Ping interval in milliseconds (default: 30_000)
///
/// ## Example
///
/// ### Tune the transport <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_tuning.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, keepalive, set_closing_timeout,
///   set_default_certificate_authority_file, set_default_connect_timeout,
///   set_domain_lookup_timeout, set_idle_timeout,
///   set_initial_connection_window_size, set_initial_stream_window_size,
///   set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
///   set_tls_handshake_timeout, transport_config,
/// }
///
/// pub fn tuned_transport() -> TransportConfig {
///   transport_config()
///   |> set_max_connections(100)
///   |> set_idle_timeout(30_000)
///   |> set_default_connect_timeout(5000)
///   |> set_domain_lookup_timeout(2000)
///   |> set_tls_handshake_timeout(5000)
///   |> keepalive(10_000)
///   |> set_keepalive_tolerance(3)
///   |> set_max_concurrent_streams(200)
///   |> set_initial_connection_window_size(1_048_576)
///   |> set_initial_stream_window_size(262_144)
///   |> set_closing_timeout(5000)
///   |> set_default_certificate_authority_file("certs/ca.pem")
/// }
/// ```
pub fn keepalive(config: TransportConfig, ms: Int) -> TransportConfig {
  TransportConfig(..config, keepalive: ms)
}

/// Set HTTP/2 keepalive tolerance
///
/// How many unacknowledged PING frames are allowed before the connection
/// is considered dead and closed.
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `count`: Max unacknowledged pings (default: 3)
///
/// ## Example
///
/// ### Tune the transport <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_tuning.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, keepalive, set_closing_timeout,
///   set_default_certificate_authority_file, set_default_connect_timeout,
///   set_domain_lookup_timeout, set_idle_timeout,
///   set_initial_connection_window_size, set_initial_stream_window_size,
///   set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
///   set_tls_handshake_timeout, transport_config,
/// }
///
/// pub fn tuned_transport() -> TransportConfig {
///   transport_config()
///   |> set_max_connections(100)
///   |> set_idle_timeout(30_000)
///   |> set_default_connect_timeout(5000)
///   |> set_domain_lookup_timeout(2000)
///   |> set_tls_handshake_timeout(5000)
///   |> keepalive(10_000)
///   |> set_keepalive_tolerance(3)
///   |> set_max_concurrent_streams(200)
///   |> set_initial_connection_window_size(1_048_576)
///   |> set_initial_stream_window_size(262_144)
///   |> set_closing_timeout(5000)
///   |> set_default_certificate_authority_file("certs/ca.pem")
/// }
/// ```
pub fn set_keepalive_tolerance(
  config: TransportConfig,
  count: Int,
) -> TransportConfig {
  TransportConfig(..config, keepalive_tolerance: count)
}

/// Set the HTTP/2 SETTINGS_MAX_CONCURRENT_STREAMS value that the client sends
///
/// gun sends this value to the server in the client's SETTINGS frame: it is
/// the number of streams that the server may open to the client at once. It
/// does not limit the requests of the client. The pool puts requests on an
/// HTTP/2 connection up to the limit that the server sends in its own
/// SETTINGS frame.
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `count`: Max concurrent streams (default: 100)
///
/// ## Example
///
/// ### Tune the transport <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_tuning.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, keepalive, set_closing_timeout,
///   set_default_certificate_authority_file, set_default_connect_timeout,
///   set_domain_lookup_timeout, set_idle_timeout,
///   set_initial_connection_window_size, set_initial_stream_window_size,
///   set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
///   set_tls_handshake_timeout, transport_config,
/// }
///
/// pub fn tuned_transport() -> TransportConfig {
///   transport_config()
///   |> set_max_connections(100)
///   |> set_idle_timeout(30_000)
///   |> set_default_connect_timeout(5000)
///   |> set_domain_lookup_timeout(2000)
///   |> set_tls_handshake_timeout(5000)
///   |> keepalive(10_000)
///   |> set_keepalive_tolerance(3)
///   |> set_max_concurrent_streams(200)
///   |> set_initial_connection_window_size(1_048_576)
///   |> set_initial_stream_window_size(262_144)
///   |> set_closing_timeout(5000)
///   |> set_default_certificate_authority_file("certs/ca.pem")
/// }
/// ```
pub fn set_max_concurrent_streams(
  config: TransportConfig,
  count: Int,
) -> TransportConfig {
  TransportConfig(..config, max_concurrent_streams: count)
}

/// Set HTTP/2 connection-level flow control window size
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `size`: Window size in bytes (default: 65_535)
///
/// ## Example
///
/// ### Tune the transport <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_tuning.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, keepalive, set_closing_timeout,
///   set_default_certificate_authority_file, set_default_connect_timeout,
///   set_domain_lookup_timeout, set_idle_timeout,
///   set_initial_connection_window_size, set_initial_stream_window_size,
///   set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
///   set_tls_handshake_timeout, transport_config,
/// }
///
/// pub fn tuned_transport() -> TransportConfig {
///   transport_config()
///   |> set_max_connections(100)
///   |> set_idle_timeout(30_000)
///   |> set_default_connect_timeout(5000)
///   |> set_domain_lookup_timeout(2000)
///   |> set_tls_handshake_timeout(5000)
///   |> keepalive(10_000)
///   |> set_keepalive_tolerance(3)
///   |> set_max_concurrent_streams(200)
///   |> set_initial_connection_window_size(1_048_576)
///   |> set_initial_stream_window_size(262_144)
///   |> set_closing_timeout(5000)
///   |> set_default_certificate_authority_file("certs/ca.pem")
/// }
/// ```
pub fn set_initial_connection_window_size(
  config: TransportConfig,
  size: Int,
) -> TransportConfig {
  TransportConfig(..config, initial_connection_window_size: size)
}

/// Set HTTP/2 per-stream flow control window size
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `size`: Window size in bytes (default: 65_535)
///
/// ## Example
///
/// ### Tune the transport <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_tuning.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, keepalive, set_closing_timeout,
///   set_default_certificate_authority_file, set_default_connect_timeout,
///   set_domain_lookup_timeout, set_idle_timeout,
///   set_initial_connection_window_size, set_initial_stream_window_size,
///   set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
///   set_tls_handshake_timeout, transport_config,
/// }
///
/// pub fn tuned_transport() -> TransportConfig {
///   transport_config()
///   |> set_max_connections(100)
///   |> set_idle_timeout(30_000)
///   |> set_default_connect_timeout(5000)
///   |> set_domain_lookup_timeout(2000)
///   |> set_tls_handshake_timeout(5000)
///   |> keepalive(10_000)
///   |> set_keepalive_tolerance(3)
///   |> set_max_concurrent_streams(200)
///   |> set_initial_connection_window_size(1_048_576)
///   |> set_initial_stream_window_size(262_144)
///   |> set_closing_timeout(5000)
///   |> set_default_certificate_authority_file("certs/ca.pem")
/// }
/// ```
pub fn set_initial_stream_window_size(
  config: TransportConfig,
  size: Int,
) -> TransportConfig {
  TransportConfig(..config, initial_stream_window_size: size)
}

/// Set graceful shutdown timeout in milliseconds
///
/// How long to wait for in-flight requests to complete when closing
/// a connection.
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `ms`: Shutdown wait in milliseconds (default: 15_000)
///
/// ## Example
///
/// ### Tune the transport <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_tuning.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, keepalive, set_closing_timeout,
///   set_default_certificate_authority_file, set_default_connect_timeout,
///   set_domain_lookup_timeout, set_idle_timeout,
///   set_initial_connection_window_size, set_initial_stream_window_size,
///   set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
///   set_tls_handshake_timeout, transport_config,
/// }
///
/// pub fn tuned_transport() -> TransportConfig {
///   transport_config()
///   |> set_max_connections(100)
///   |> set_idle_timeout(30_000)
///   |> set_default_connect_timeout(5000)
///   |> set_domain_lookup_timeout(2000)
///   |> set_tls_handshake_timeout(5000)
///   |> keepalive(10_000)
///   |> set_keepalive_tolerance(3)
///   |> set_max_concurrent_streams(200)
///   |> set_initial_connection_window_size(1_048_576)
///   |> set_initial_stream_window_size(262_144)
///   |> set_closing_timeout(5000)
///   |> set_default_certificate_authority_file("certs/ca.pem")
/// }
/// ```
pub fn set_closing_timeout(
  config: TransportConfig,
  ms: Int,
) -> TransportConfig {
  TransportConfig(..config, closing_timeout: ms)
}

/// Set the minimum log level for dream_http_client's own log output
///
/// Every log line of the client goes through one module, and this level
/// applies to all of them (see `LogLevel` for what each level shows). It is
/// the OTP logger module level of that module (`logger:set_module_level/2`),
/// so it does not change the logging of the rest of your application. The
/// level applies when `apply_transport_config` returns.
///
/// ## Parameters
///
/// - `config`: The transport config to modify
/// - `level`: Minimum log level (default: `LogWarning`)
///
/// ## Example
///
/// ### Show the info lines <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_log_level.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   LogInfo, apply_transport_config, set_log_level, transport_config,
/// }
///
/// pub fn info_lines() -> Nil {
///   transport_config()
///   |> set_log_level(LogInfo)
///   |> apply_transport_config()
/// }
/// ```
pub fn set_log_level(
  config: TransportConfig,
  level: LogLevel,
) -> TransportConfig {
  TransportConfig(..config, log_level: level)
}

/// Get the configured maximum TCP connections per host
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_max_connections(config: TransportConfig) -> Int {
  config.max_connections
}

/// Get the configured idle connection timeout in milliseconds
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_idle_timeout(config: TransportConfig) -> Int {
  config.idle_timeout
}

/// Get the configured default TCP connection timeout in milliseconds
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_default_connect_timeout(config: TransportConfig) -> Int {
  config.default_connect_timeout
}

/// Get the configured DNS resolution timeout in milliseconds
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_domain_lookup_timeout(config: TransportConfig) -> Int {
  config.domain_lookup_timeout
}

/// Get the configured TLS handshake timeout in milliseconds
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_tls_handshake_timeout(config: TransportConfig) -> Int {
  config.tls_handshake_timeout
}

/// Get the configured HTTP/2 keepalive ping interval in milliseconds
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_keepalive(config: TransportConfig) -> Int {
  config.keepalive
}

/// Get the configured HTTP/2 keepalive tolerance
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_keepalive_tolerance(config: TransportConfig) -> Int {
  config.keepalive_tolerance
}

/// Get the HTTP/2 SETTINGS_MAX_CONCURRENT_STREAMS value that the client sends
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_max_concurrent_streams(config: TransportConfig) -> Int {
  config.max_concurrent_streams
}

/// Get the configured HTTP/2 connection-level flow control window size
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_initial_connection_window_size(config: TransportConfig) -> Int {
  config.initial_connection_window_size
}

/// Get the configured HTTP/2 per-stream flow control window size
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_initial_stream_window_size(config: TransportConfig) -> Int {
  config.initial_stream_window_size
}

/// Get the configured graceful shutdown timeout in milliseconds
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_closing_timeout(config: TransportConfig) -> Int {
  config.closing_timeout
}

/// Set the certificate authorities that every HTTPS request trusts
///
/// By default, the client checks servers' certificates against the system
/// certificate authorities. With this setting, every request trusts the
/// certificate authorities in the PEM file at `path` in their place, unless
/// the request sets its own with `set_certificate_authority_file()`.
///
/// ## Example
///
/// ### Tune the transport <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_tuning.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, keepalive, set_closing_timeout,
///   set_default_certificate_authority_file, set_default_connect_timeout,
///   set_domain_lookup_timeout, set_idle_timeout,
///   set_initial_connection_window_size, set_initial_stream_window_size,
///   set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
///   set_tls_handshake_timeout, transport_config,
/// }
///
/// pub fn tuned_transport() -> TransportConfig {
///   transport_config()
///   |> set_max_connections(100)
///   |> set_idle_timeout(30_000)
///   |> set_default_connect_timeout(5000)
///   |> set_domain_lookup_timeout(2000)
///   |> set_tls_handshake_timeout(5000)
///   |> keepalive(10_000)
///   |> set_keepalive_tolerance(3)
///   |> set_max_concurrent_streams(200)
///   |> set_initial_connection_window_size(1_048_576)
///   |> set_initial_stream_window_size(262_144)
///   |> set_closing_timeout(5000)
///   |> set_default_certificate_authority_file("certs/ca.pem")
/// }
/// ```
pub fn set_default_certificate_authority_file(
  config: TransportConfig,
  path: String,
) -> TransportConfig {
  TransportConfig(
    ..config,
    default_certificate_authority_file: option.Some(path),
  )
}

/// Get the client-wide certificate authority file, if one is set
///
/// Returns `None` when requests trust the system certificate authorities.
///
/// ## Example
///
/// ### Read the transport settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_getters.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type TransportConfig, get_closing_timeout,
///   get_default_certificate_authority_file, get_default_connect_timeout,
///   get_domain_lookup_timeout, get_idle_timeout,
///   get_initial_connection_window_size, get_initial_stream_window_size,
///   get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
///   get_max_connections, get_tls_handshake_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn pool_settings(config: TransportConfig) -> List(Int) {
///   [
///     get_max_connections(config),
///     get_idle_timeout(config),
///     get_default_connect_timeout(config),
///     get_domain_lookup_timeout(config),
///     get_tls_handshake_timeout(config),
///     get_keepalive(config),
///     get_keepalive_tolerance(config),
///     get_max_concurrent_streams(config),
///     get_initial_connection_window_size(config),
///     get_initial_stream_window_size(config),
///     get_closing_timeout(config),
///   ]
/// }
///
/// pub fn trusted_file(config: TransportConfig) -> Option(String) {
///   get_default_certificate_authority_file(config)
/// }
/// ```
pub fn get_default_certificate_authority_file(
  config: TransportConfig,
) -> Option(String) {
  config.default_certificate_authority_file
}

/// Get the configured minimum log level
///
/// Returns the `LogLevel` that controls which internal log messages are emitted.
/// Only messages at this level or above are output. The default is
/// `LogWarning`.
///
/// ## Example
///
/// ### Read the log level <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_log_level.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type LogLevel, get_log_level, transport_config}
///
/// pub fn default_log_level() -> LogLevel {
///   transport_config()
///   |> get_log_level()
/// }
/// ```
pub fn get_log_level(config: TransportConfig) -> LogLevel {
  config.log_level
}

/// Apply transport configuration to the HTTP client
///
/// Stores transport settings for use by all subsequent HTTP requests.
/// Call this once during application startup. Can be called again to
/// update settings at runtime.
///
/// ## Example
///
/// ### Allow more connections <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_max_connections.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   apply_transport_config, set_max_connections, transport_config,
/// }
///
/// pub fn allow_more_connections() -> Nil {
///   transport_config()
///   |> set_max_connections(200)
///   |> apply_transport_config()
/// }
/// ```
pub fn apply_transport_config(config: TransportConfig) -> Nil {
  apply_native_transport_config(config)
}

/// Set callback for stream start event
///
/// Sets a function to be called when a stream starts and headers are received.
/// Optional - if not set, stream start is ignored.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `callback`: Function called with response headers when stream starts
///
/// ## Example
///
/// ### Count the response headers <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_on_stream_start.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type StreamHandle, host, new, path, port, scheme, set_start_handler,
///   start_stream,
/// }
/// import gleam/erlang/process.{type Subject, send}
/// import gleam/http.{Http}
/// import gleam/list.{length}
///
/// pub fn report_header_count(reply_to: Subject(Int)) -> StreamHandle {
///   new()
///   |> scheme(Http)
///   |> host("localhost")
///   |> port(9876)
///   |> path("/stream/fast")
///   |> set_start_handler(fn(headers) { send(reply_to, length(headers)) })
///   |> start_stream()
/// }
/// ```
pub fn set_start_handler(
  client_request: ClientRequest,
  callback: fn(List(Header)) -> Nil,
) -> ClientRequest {
  ClientRequest(..client_request, on_stream_start: Some(callback))
}

/// Set callback for stream chunk event
///
/// Sets a function to be called for each data chunk received from the stream.
/// This is where you process the actual response data.
///
/// The client allows 16 chunks initially and asks for another each time
/// the callback returns. Gun can still buffer data in flight. The request
/// timeout measures the wait for the server. Pull settings have no effect
/// on callbacks.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `callback`: Function called with each chunk of data
///
/// ## Example
///
/// ### Forward each chunk <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_on_stream_chunk.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type StreamHandle, host, new, path, port, scheme, set_chunk_handler,
///   start_stream,
/// }
/// import gleam/bit_array.{to_string}
/// import gleam/erlang/process.{type Subject, send}
/// import gleam/http.{Http}
/// import gleam/result.{unwrap}
///
/// pub fn forward_chunks(reply_to: Subject(String)) -> StreamHandle {
///   new()
///   |> scheme(Http)
///   |> host("localhost")
///   |> port(9876)
///   |> path("/stream/fast")
///   |> set_chunk_handler(fn(data) {
///     let text = to_string(data) |> unwrap("<binary>")
///     send(reply_to, text)
///   })
///   |> start_stream()
/// }
/// ```
pub fn set_chunk_handler(
  client_request: ClientRequest,
  callback: fn(BitArray) -> Nil,
) -> ClientRequest {
  ClientRequest(..client_request, on_stream_chunk: Some(callback))
}

/// Set callback for stream end event
///
/// Sets a function to be called when a stream completes successfully.
/// Optional - if not set, stream completion is ignored.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `callback`: Function called with trailing headers when stream completes
///
/// ## Example
///
/// ### Report the end of a stream <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_on_stream_end.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type StreamHandle, host, new, path, port, scheme, set_end_handler,
///   start_stream,
/// }
/// import gleam/erlang/process.{type Subject, send}
/// import gleam/http.{Http}
///
/// pub fn report_end(reply_to: Subject(String)) -> StreamHandle {
///   new()
///   |> scheme(Http)
///   |> host("localhost")
///   |> port(9876)
///   |> path("/stream/fast")
///   |> set_end_handler(fn(_headers) { send(reply_to, "Stream completed") })
///   |> start_stream()
/// }
/// ```
pub fn set_end_handler(
  client_request: ClientRequest,
  callback: fn(List(Header)) -> Nil,
) -> ClientRequest {
  ClientRequest(..client_request, on_stream_end: Some(callback))
}

/// Set callback for stream error event
///
/// Sets a function to be called if the stream fails with an error.
/// The callback receives a `StreamFailure` which distinguishes HTTP failures
/// (non-2xx response) from transport failures (connection errors, timeouts).
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `callback`: Function called with a `StreamFailure` if stream fails
///
/// ## Example
///
/// ### Report a stream failure <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_on_stream_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type StreamHandle, HttpFailure, TransportFailure, host, new, path, port,
///   scheme, set_error_handler, start_stream, transport_error_to_string,
/// }
/// import gleam/erlang/process.{type Subject, send}
/// import gleam/http.{Http}
/// import gleam/int.{to_string}
///
/// pub fn report_failure(reply_to: Subject(String)) -> StreamHandle {
///   new()
///   |> scheme(Http)
///   |> host("localhost")
///   |> port(9876)
///   |> path("/status/500")
///   |> set_error_handler(fn(failure) {
///     case failure {
///       HttpFailure(response: response) ->
///         send(reply_to, "HTTP " <> to_string(response.status))
///       TransportFailure(error: error) ->
///         send(reply_to, "Transport: " <> transport_error_to_string(error))
///     }
///   })
///   |> start_stream()
/// }
/// ```
pub fn set_error_handler(
  client_request: ClientRequest,
  callback: fn(StreamFailure) -> Nil,
) -> ClientRequest {
  ClientRequest(..client_request, on_stream_error: Some(callback))
}

/// Add a header to the request
///
/// Adds a single header to the existing headers list without replacing them.
/// The new header is prepended to the list, so it will take precedence if
/// there's a duplicate header name.
///
/// ## Parameters
///
/// - `client_request`: The request to modify
/// - `name`: The header name (e.g., "Authorization", "Content-Type")
/// - `value`: The header value
///
/// ## Returns
///
/// A new `ClientRequest` with the header added.
///
/// ## Example
///
/// ### Add headers one at a time <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_add_header.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type ClientRequest, add_header, new}
///
/// pub fn json_api_request(token: String) -> ClientRequest {
///   new()
///   |> add_header("Authorization", "Bearer " <> token)
///   |> add_header("Content-Type", "application/json")
/// }
/// ```
pub fn add_header(
  client_request: ClientRequest,
  name: String,
  value: String,
) -> ClientRequest {
  ClientRequest(..client_request, headers: [
    Header(name, value),
    ..client_request.headers
  ])
}

// ============================================================================
// Request Inspection (Getters)
// ============================================================================

/// Get the HTTP method from a request
///
/// Returns the HTTP method (GET, POST, etc.) configured for the request.
///
/// ## Example
///
/// ### Read the method <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_method.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{get_method, method, new}
/// import gleam/http.{type Method, Post}
///
/// pub fn request_method() -> Method {
///   let request = new() |> method(Post)
///   get_method(request)
/// }
/// ```
pub fn get_method(client_request: ClientRequest) -> Method {
  client_request.method
}

/// Get the URI scheme from a request
///
/// Returns the scheme (HTTP or HTTPS) configured for the request.
///
/// ## Example
///
/// ### Read the scheme <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_scheme.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{get_scheme, new, scheme}
/// import gleam/http.{type Scheme, Http}
///
/// pub fn request_scheme() -> Scheme {
///   let request = new() |> scheme(Http)
///   get_scheme(request)
/// }
/// ```
pub fn get_scheme(client_request: ClientRequest) -> Scheme {
  client_request.scheme
}

/// Get the host from a request
///
/// Returns the hostname configured for the request.
///
/// ## Example
///
/// ### Read the host <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_host.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{get_host, host, new}
///
/// pub fn request_host() -> String {
///   let request = new() |> host("api.example.com")
///   get_host(request)
/// }
/// ```
pub fn get_host(client_request: ClientRequest) -> String {
  client_request.host
}

/// Get the port from a request
///
/// Returns the optional port number configured for the request.
/// If None, the default port for the scheme will be used (80 for HTTP, 443 for HTTPS).
///
/// ## Example
///
/// ### Read the port <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_port.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{get_port, new, port}
/// import gleam/option.{type Option}
///
/// pub fn request_port() -> Option(Int) {
///   let request = new() |> port(8080)
///   get_port(request)
/// }
/// ```
pub fn get_port(client_request: ClientRequest) -> Option(Int) {
  client_request.port
}

/// Get the path from a request
///
/// Returns the request path configured for the request.
///
/// ## Example
///
/// ### Read the path <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_path.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{get_path, new, path}
///
/// pub fn request_path() -> String {
///   let request = new() |> path("/api/users")
///   get_path(request)
/// }
/// ```
pub fn get_path(client_request: ClientRequest) -> String {
  client_request.path
}

/// Get the query string from a request
///
/// Returns the optional query string configured for the request.
///
/// ## Example
///
/// ### Read the query string <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_query.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{get_query, new, query}
/// import gleam/option.{type Option}
///
/// pub fn request_query() -> Option(String) {
///   let request = new() |> query("page=1&limit=10")
///   get_query(request)
/// }
/// ```
pub fn get_query(client_request: ClientRequest) -> Option(String) {
  client_request.query
}

/// Get the headers from a request
///
/// Returns the list of headers configured for the request.
///
/// ## Example
///
/// ### Read the headers <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_headers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{type Header, add_header, get_headers, new}
///
/// pub fn request_headers() -> List(Header) {
///   let request =
///     new()
///     |> add_header("Authorization", "Bearer token")
///     |> add_header("Content-Type", "application/json")
///   get_headers(request)
/// }
/// ```
pub fn get_headers(client_request: ClientRequest) -> List(Header) {
  client_request.headers
}

/// Get the body from a request
///
/// Returns the request body as bytes. A body set with `body()` is the UTF-8
/// bytes of its string.
///
/// ## Example
///
/// ### Read the body <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_body.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{body, get_body, new}
///
/// pub fn request_body() -> BitArray {
///   let request = new() |> body("{\"name\": \"Alice\"}")
///   get_body(request)
/// }
/// ```
pub fn get_body(client_request: ClientRequest) -> BitArray {
  client_request.body
}

/// Get the timeout from a request
///
/// Returns the optional timeout in milliseconds configured for the request.
/// If None, the default timeout (30000ms) will be used.
///
/// ## Example
///
/// ### Read the timeout <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_timeout.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{get_timeout, new, timeout}
/// import gleam/option.{type Option}
///
/// pub fn request_timeout() -> Option(Int) {
///   let request = new() |> timeout(5000)
///   get_timeout(request)
/// }
/// ```
pub fn get_timeout(client_request: ClientRequest) -> Option(Int) {
  client_request.timeout
}

/// Get the configured TCP connection timeout
///
/// Returns `None` if the default (15000ms) will be used.
///
/// ## Example
///
/// ### Read the request settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_request_settings.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, get_auto_redirect, get_certificate_authority_file,
///   get_connect_timeout, host, new, set_auto_redirect,
///   set_certificate_authority_file, set_connect_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn internal_request() -> ClientRequest {
///   new()
///   |> host("internal.example.com")
///   |> set_certificate_authority_file("certs/internal-ca.pem")
///   |> set_connect_timeout(2000)
///   |> set_auto_redirect(False)
/// }
///
/// pub fn request_settings(
///   request: ClientRequest,
/// ) -> #(Option(String), Option(Int), Option(Bool)) {
///   #(
///     get_certificate_authority_file(request),
///     get_connect_timeout(request),
///     get_auto_redirect(request),
///   )
/// }
/// ```
pub fn get_connect_timeout(client_request: ClientRequest) -> Option(Int) {
  client_request.connect_timeout
}

/// Get the configured auto-redirect setting
///
/// Returns `None` if the default (True) will be used.
///
/// ## Example
///
/// ### Read the request settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_request_settings.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, get_auto_redirect, get_certificate_authority_file,
///   get_connect_timeout, host, new, set_auto_redirect,
///   set_certificate_authority_file, set_connect_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn internal_request() -> ClientRequest {
///   new()
///   |> host("internal.example.com")
///   |> set_certificate_authority_file("certs/internal-ca.pem")
///   |> set_connect_timeout(2000)
///   |> set_auto_redirect(False)
/// }
///
/// pub fn request_settings(
///   request: ClientRequest,
/// ) -> #(Option(String), Option(Int), Option(Bool)) {
///   #(
///     get_certificate_authority_file(request),
///     get_connect_timeout(request),
///     get_auto_redirect(request),
///   )
/// }
/// ```
pub fn get_auto_redirect(client_request: ClientRequest) -> Option(Bool) {
  client_request.auto_redirect
}

/// Get the configured protocol preference for the connection.
///
/// Returns `None` if no explicit protocol preference has been set,
/// meaning transport-specific defaults will apply.
///
/// ### Read the protocols <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_protocols.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type Protocols, Http2Only, get_protocols, new, protocols,
/// }
/// import gleam/option.{type Option}
///
/// pub fn request_protocols() -> Option(Protocols) {
///   let request = new() |> protocols(Http2Only)
///   get_protocols(request)
/// }
/// ```
pub fn get_protocols(client_request: ClientRequest) -> Option(Protocols) {
  client_request.protocols
}

/// Get the certificate authority file for this request, if one is set
///
/// Returns `None` when the request uses the client-wide default.
///
/// ## Example
///
/// ### Read the request settings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_request_settings.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, get_auto_redirect, get_certificate_authority_file,
///   get_connect_timeout, host, new, set_auto_redirect,
///   set_certificate_authority_file, set_connect_timeout,
/// }
/// import gleam/option.{type Option}
///
/// pub fn internal_request() -> ClientRequest {
///   new()
///   |> host("internal.example.com")
///   |> set_certificate_authority_file("certs/internal-ca.pem")
///   |> set_connect_timeout(2000)
///   |> set_auto_redirect(False)
/// }
///
/// pub fn request_settings(
///   request: ClientRequest,
/// ) -> #(Option(String), Option(Int), Option(Bool)) {
///   #(
///     get_certificate_authority_file(request),
///     get_connect_timeout(request),
///     get_auto_redirect(request),
///   )
/// }
/// ```
pub fn get_certificate_authority_file(
  client_request: ClientRequest,
) -> Option(String) {
  client_request.certificate_authority_file
}

/// Get the connection pool of the request
///
/// ## Parameters
///
/// - `client_request`: The request to read
///
/// ## Returns
///
/// `Some(ConnectionPool)` when `pool()` set one, and `None` for a request
/// that uses the default pool.
///
/// ## Example
///
/// ### Give the model calls their own pool <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_pool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type ClientRequest, type ConnectionPool, body, get_pool,
///   get_pool_max_connections, host, new, new_pool, path,
/// }
/// import gleam/option.{type Option, map}
///
/// pub fn model_pool() -> ConnectionPool {
///   new_pool(max_connections: 3)
/// }
///
/// pub fn model_request(pool: ConnectionPool, prompt: String) -> ClientRequest {
///   new()
///   |> host("api.llm.example")
///   |> path("/v1/chat")
///   |> body(prompt)
///   |> client.pool(pool)
/// }
///
/// pub fn pool_limit(request: ClientRequest) -> Option(Int) {
///   get_pool(request)
///   |> map(get_pool_max_connections)
/// }
/// ```
pub fn get_pool(client_request: ClientRequest) -> Option(ConnectionPool) {
  client_request.pool
}

/// Get the recorder from a request
///
/// Returns the optional recorder attached to the request for recording or playback.
///
/// ## Example
///
/// ### Check for a recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_get_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{get_recorder}
/// import dream_http_client/recorder.{
///   type RecorderError, Record, directory, mode, start,
/// }
/// import gleam/option.{is_some}
/// import gleam/result.{map}
///
/// pub fn get_recorder_status(
///   mocks_directory: String,
/// ) -> Result(Bool, RecorderError) {
///   use rec <- map(
///     recorder.new()
///     |> directory(mocks_directory)
///     |> mode(Record)
///     |> start(),
///   )
///   let request = client.new() |> client.recorder(rec)
///   is_some(get_recorder(request))
/// }
/// ```
pub fn get_recorder(
  client_request: ClientRequest,
) -> Option(recorder.Recorder) {
  client_request.recorder
}

// ============================================================================
// Request Execution
// ============================================================================

/// Make a blocking HTTP request and get the complete response
///
/// Sends an HTTP request and collects all response chunks, returning the
/// complete response with status code, headers, and body. This is ideal for:
///
/// - JSON API responses
/// - Small files or documents
/// - Any case where you need the full response before processing
///
/// For large responses or when you need non-blocking streaming, use
/// `stream_yielder()` or `start_stream()` instead.
///
/// ## Recording and Playback
///
/// When a recorder is attached (via `recorder()`), this function fully supports
/// both recording and playback. In record mode, the real response is persisted
/// to disk. In playback mode, the recorded response is returned without making
/// a network call. A request that no recording matches returns
/// `Error(RequestError(NoRecording(method, url, directory, nearest)))` and is not sent.
///
/// ## Parameters
///
/// - `client_request`: The configured HTTP request
///
/// ## Returns
///
/// - `Ok(HttpResponse)`: Successful response (status < 400) with status, headers, and body
/// - `Error(ResponseError(response))`: HTTP error response (status >= 400) with full response
/// - `Error(RequestError(error: transport_error))`: Connection failure, timeout, or other transport error
///
/// ## Example
///
/// ### Send and handle errors <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/blocking_send.gleam#L5-L36"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type HttpResponse, type SendError, RequestError, ResponseError, host, new,
///   parse_body_text, path, port, scheme, send, transport_error_to_string,
/// }
/// import gleam/http.{Http}
/// import gleam/int.{to_string}
/// import gleam/result
///
/// pub fn fetch_text() -> Result(String, String) {
///   let result =
///     new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/text")
///     |> send()
///
///   parse_response(result)
/// }
///
/// fn parse_response(
///   result: Result(HttpResponse, SendError),
/// ) -> Result(String, String) {
///   case result {
///     Ok(response) ->
///       parse_body_text(response)
///       |> result.replace_error("The body is not text")
///     Error(ResponseError(response: response)) ->
///       Error("HTTP error " <> to_string(response.status))
///     Error(RequestError(error: error)) -> Error(transport_error_to_string(error))
///   }
/// }
/// ```
pub fn send(client_request: ClientRequest) -> Result(HttpResponse, SendError) {
  case client_request.recorder {
    option.Some(recorder_instance) ->
      run_with_recorder(client_request, recorder_instance)
    option.None -> run_without_recorder(client_request)
  }
}

/// Stream HTTP response chunks using a yielder
///
/// The first pull sends the request. Each step yields a chunk of the body
/// or a failure. A 204 response ends immediately. This lets you process
/// large responses incrementally without loading the entire response into memory.
///
/// **Use this for simple sequential streaming:**
/// - AI/LLM inference endpoints (stream tokens)
/// - Simple file downloads
/// - Scripts or one-off operations
///
/// **For OTP actors with concurrency, use `start_stream()` instead.**
///
/// ## Recording and Playback
///
/// When a recorder is attached (via `recorder()`), this function fully supports
/// both recording and playback:
///
/// - **Record mode**: Streams from the real server and records chunks to disk,
///   capturing timing information between chunks for realistic replay. The
///   recording has the status that the server sent. A stream that fails is
///   not saved, because playback would show its first part as a whole
///   response.
/// - **Playback mode**: Yields recorded chunks from the fixture file, each
///   after its recorded delay. The timeout of the request limits each wait,
///   as in a live stream: a longer delay yields a `TimedOut` failure. A
///   recording with a status outside 2xx yields one `HttpFailure` with the
///   recorded status, headers and body, as a live stream does. No network
///   calls are made. A request that no recording matches yields one
///   `TransportFailure(NoRecording(method, url, directory, nearest))`, and is not sent.
///
/// The same `StreamingResponse` fixture format is shared with `start_stream()`,
/// so recordings made with either function can be played back by both.
///
/// ## Flow Control
///
/// By default Gun gets permission to deliver 16 chunks, then one more
/// for each chunk you take. Use `set_pull_on_demand` to grant one per pull.
/// Gun and the operating system can still buffer data in flight.
/// `set_pull_idle_timeout` lets you free an unfinished live stream if you
/// stop reading. By default the reader can pause indefinitely.
///
/// ## Error Semantics
///
/// The yielder produces `Result(BytesTree, StreamFailure)` for each chunk:
/// - `Ok(chunk)` - Successful chunk, more may follow
/// - `Error(failure)` - **Terminal error**, stream is done
///
/// After an `Error`, the yielder returns `Done` on the next call. It does not
/// send the request again, and the connection goes back to the pool. So
/// `yielder.to_list` and `yielder.fold` return on a stream that fails, and
/// the list ends with the one `Error`. HTTP stream errors (timeouts,
/// connection drops, etc.) are **not recoverable** - you cannot continue
/// reading from a broken stream.
///
/// **Normal stream completion**: When the stream finishes successfully, the yielder
/// returns `Done` (no more items). The stream does NOT yield an error for normal completion.
///
/// Errors are structured as `StreamFailure`:
/// - `HttpFailure(response)` - Server returned non-2xx (status, headers, body available)
/// - `TransportFailure(error)` - Transport-level failure (timeout, connection drop, etc.)
///
/// ## Parameters
///
/// - `client_request`: The configured HTTP request
///
/// ## Returns
///
/// A `Yielder` that produces `Result(BytesTree, StreamFailure)`. Always check each
/// result - errors are terminal and mean the stream has ended.
///
/// ## Examples
///
/// **Streaming and processing chunks as they arrive:**
///
/// ### Count the bytes of a stream <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/stream_yielder_basic.gleam#L5-L29"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type StreamFailure, host, new, path, port, scheme, stream_yielder,
/// }
/// import gleam/bytes_tree.{type BytesTree, byte_size}
/// import gleam/http.{Http}
/// import gleam/result.{map}
/// import gleam/yielder.{try_fold}
///
/// pub fn count_stream_bytes() -> Result(Int, StreamFailure) {
///   new()
///   |> scheme(Http)
///   |> host("localhost")
///   |> port(9876)
///   |> path("/stream/fast")
///   |> stream_yielder()
///   |> try_fold(0, add_chunk_size)
/// }
///
/// fn add_chunk_size(
///   total: Int,
///   chunk_result: Result(BytesTree, StreamFailure),
/// ) -> Result(Int, StreamFailure) {
///   use chunk <- map(chunk_result)
///   total + byte_size(chunk)
/// }
/// ```
///
/// **Collecting all chunks into a list:**
///
/// ### Collect a stream into a string <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_stream_to_string.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   host, new, path, port, scheme, stream_failure_to_string, stream_yielder,
/// }
/// import gleam/bit_array.{to_string}
/// import gleam/bytes_tree.{to_bit_array}
/// import gleam/http.{Http}
/// import gleam/list.{map, try_map}
/// import gleam/result.{unwrap}
/// import gleam/string.{join}
/// import gleam/yielder.{to_list}
///
/// pub fn stream_to_string() -> Result(String, String) {
///   // The stream ends by itself: no need for take()
///   let chunks =
///     new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/stream/fast")
///     |> stream_yielder()
///     |> to_list()
///
///   case try_map(chunks, fn(chunk) { chunk }) {
///     Ok(chunk_list) ->
///       chunk_list
///       |> map(to_bit_array)
///       |> map(fn(data) { to_string(data) |> unwrap("") })
///       |> join("")
///       |> Ok
///     Error(failure) -> Error(stream_failure_to_string(failure))
///   }
/// }
/// ```
pub fn stream_yielder(
  client_request: ClientRequest,
) -> Yielder(Result(BytesTree, StreamFailure)) {
  case client_request.recorder {
    option.Some(recorder_instance) ->
      stream_yielder_with_recorder(client_request, recorder_instance)
    option.None -> create_stream_yielder_from_client_request(client_request)
  }
}

/// Start an HTTP stream with callback handlers
///
/// Spawns a dedicated process to handle HTTP streaming and calls your callbacks
/// as messages arrive. This is the recommended API for streaming in OTP
/// applications and concurrent contexts.
///
/// Returns a `StreamHandle` immediately (non-blocking). The stream runs in a
/// separate process, and your callbacks execute in that process.
///
/// ## Recording and Playback
///
/// When a recorder is attached (via `recorder()`), this function fully supports
/// both recording and playback:
///
/// - **Record mode**: Streams from the real server and records chunks to disk.
///   The recorded fixture captures each chunk along with timing information.
/// - **Playback mode**: Replays recorded chunks via your callbacks:
///   `set_start_handler`, then `set_chunk_handler` for each chunk after its
///   recorded delay, then `set_end_handler`. The timeout of the request limits
///   each wait, as in a live stream: a longer delay calls `set_error_handler`
///   with a `TimedOut` failure. A recording with a status outside 2xx calls
///   only `set_error_handler`, with an `HttpFailure` that holds the recorded
///   status, headers and body. No network calls are made. A request that
///   no recording matches calls only `set_error_handler`, with
///   `TransportFailure(NoRecording(method, url, directory, nearest))`, and is not sent.
///
/// The same `StreamingResponse` fixture format is shared with `stream_yielder()`,
/// so recordings made with either function can be played back by both.
///
/// ## Parameters
///
/// - `request`: The configured HTTP request with callbacks set via builder pattern
///
/// ## Returns
///
/// The stream handle. Connection and HTTP failures arrive through the error handler.
///
/// ## Example
///
/// ### Stream with callbacks <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/stream_messages_basic.gleam#L5-L47"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type Header, type StreamFailure, host, new, path, port, run_until_stream_ends,
///   scheme, set_chunk_handler, set_end_handler, set_error_handler,
///   set_start_handler, start_stream, stream_failure_to_string,
/// }
/// import gleam/bit_array.{to_string}
/// import gleam/http.{Http}
/// import gleam/io.{print, println, println_error}
///
/// pub fn stream_and_print() -> Nil {
///   let stream_handle =
///     new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/stream/fast")
///     |> set_start_handler(print_stream_start)
///     |> set_chunk_handler(print_chunk)
///     |> set_end_handler(print_stream_end)
///     |> set_error_handler(print_stream_error)
///     |> start_stream()
///
///   run_until_stream_ends(stream_handle)
/// }
///
/// fn print_stream_start(_headers: List(Header)) -> Nil {
///   println("Stream started")
/// }
///
/// fn print_chunk(data: BitArray) -> Nil {
///   case to_string(data) {
///     Ok(text) -> print(text)
///     Error(Nil) -> print("<binary>")
///   }
/// }
///
/// fn print_stream_end(_headers: List(Header)) -> Nil {
///   println("\nStream completed")
/// }
///
/// fn print_stream_error(failure: StreamFailure) -> Nil {
///   println_error("Stream error: " <> stream_failure_to_string(failure))
/// }
/// ```
pub fn start_stream(request: ClientRequest) -> StreamHandle {
  let stream_pid = spawn_unlinked(fn() { run_callback_stream(request) })

  StreamHandle(pid: stream_pid)
}

/// Start an HTTP stream that sends typed messages to an inbox
///
/// Starts the stream in its own process and returns its `RequestId` at once
/// (non-blocking). The stream sends `StreamMessage` values to `inbox`:
/// `StreamStart`, then a `Chunk` for each part of the body, then exactly one
/// `StreamEnd` or `StreamError`. Each message carries the returned
/// `RequestId`. Only `inbox` gets messages: no untyped message reaches the
/// mailbox of your process.
///
/// Use this in an OTP actor. Add `inbox` to the selector of the actor with
/// `process.select`, and handle the stream messages like any other actor
/// message. Use `start_stream()` when callbacks that run in the stream
/// process are enough. `start_inbox_stream()` does not call the `on_stream_*`
/// callbacks of `request`.
///
/// ## Ownership
///
/// The process that calls `start_inbox_stream()` owns the stream. When that process
/// stops, the stream stops too and sends nothing more. A `start_stream()`
/// stream is different: it keeps running after the process that started it
/// stops.
///
/// ## Recording and Playback
///
/// When a recorder is attached (via `recorder()`), `start_inbox_stream()` works like
/// `start_stream()`:
///
/// - **Record mode**: Streams from the real server, sends the messages, and
///   saves the stream in the `StreamingResponse` fixture format that
///   `start_stream()` and `stream_yielder()` use. The stream is saved before
///   its `StreamEnd` or `StreamError` message is sent. A cancelled stream is
///   not saved.
/// - **Playback mode**: Sends `StreamStart` with the recorded headers, a
///   `Chunk` for each recorded chunk after its recorded delay, then
///   `StreamEnd(request_id, [])`. A blocking recording is sent as one chunk.
///   The timeout of the request limits each wait, as in a live stream: a
///   longer delay sends `StreamError` with a `TimedOut` failure. A recording
///   with a status outside 2xx sends only `StreamError`, with an
///   `HttpFailure` that holds the recorded status, headers and body. No
///   network calls are made. A request that no recording matches sends only
///   `StreamError` with `TransportFailure(NoRecording(method, url, directory, nearest))`, and
///   is not sent.
///
/// ## Parameters
///
/// - `request`: The configured HTTP request
/// - `inbox`: The subject that gets the stream messages. The process that
///   created it receives them.
///
/// ## Returns
///
/// The request ID carried by every message of this stream. Connection and HTTP failures arrive as a `StreamError` in the inbox.
///
/// ## Example
///
/// ### Stream into an actor <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/stream_to_actor.gleam#L5-L85"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   type StreamMessage, Chunk, StreamEnd, StreamError, StreamStart, host, new,
///   path, port, scheme, start_inbox_stream, stream_failure_to_string,
/// }
/// import gleam/bit_array.{append}
/// import gleam/erlang/process.{
///   type Subject, new_selector, new_subject, receive, select, send,
/// }
/// import gleam/http.{Http}
/// import gleam/otp/actor.{
///   type Initialised, type Next, type StartError, InitExited, InitFailed,
///   InitTimeout, continue, initialised, new_with_initialiser, on_message,
///   selecting, start, stop,
/// }
/// import gleam/result.{map_error, try}
///
/// pub type State {
///   State(body: BitArray, done: Subject(Result(BitArray, String)))
/// }
///
/// pub fn download_body() -> Result(BitArray, String) {
///   let done = new_subject()
///   use _started <- try(
///     new_with_initialiser(1000, fn(_self) { start_download(done) })
///     |> on_message(handle_stream_message)
///     |> start
///     |> map_error(describe_start_error),
///   )
///   case receive(done, 10_000) {
///     Ok(body_result) -> body_result
///     Error(Nil) -> Error("The download did not end within 10 seconds")
///   }
/// }
///
/// fn start_download(
///   done: Subject(Result(BitArray, String)),
/// ) -> Result(Initialised(State, StreamMessage, Nil), String) {
///   let inbox = new_subject()
///   let request =
///     new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/stream/fast")
///   // The actor owns the stream: the stream stops when the actor stops
///   let _request_id = start_inbox_stream(request, inbox)
///   let selector = new_selector() |> select(inbox)
///   initialised(State(body: <<>>, done: done))
///   |> selecting(selector)
///   |> Ok
/// }
///
/// fn handle_stream_message(
///   state: State,
///   message: StreamMessage,
/// ) -> Next(State, StreamMessage) {
///   case message {
///     StreamStart(..) -> continue(state)
///     Chunk(data: data, ..) ->
///       continue(State(..state, body: append(state.body, data)))
///     StreamEnd(..) -> finish_download(state, Ok(state.body))
///     StreamError(error: error, ..) ->
///       finish_download(state, Error(stream_failure_to_string(error)))
///   }
/// }
///
/// fn describe_start_error(error: StartError) -> String {
///   case error {
///     InitTimeout -> "The download actor did not start in time"
///     InitFailed(reason) -> reason
///     InitExited(_reason) -> "The download actor stopped while it started"
///   }
/// }
///
/// fn finish_download(
///   state: State,
///   result: Result(BitArray, String),
/// ) -> Next(State, StreamMessage) {
///   send(state.done, result)
///   stop()
/// }
/// ```
///
/// ## See Also
///
/// - `stop_stream()`: stops the stream
/// - `StreamMessage`: the messages and their order
/// - `start_stream()`: a stream with callbacks
pub fn start_inbox_stream(
  request: ClientRequest,
  inbox: Subject(StreamMessage),
) -> RequestId {
  let owner = self()
  let stream_pid =
    spawn_unlinked(fn() { run_inbox_stream(owner, inbox, request) })

  RequestId(stream: stream_pid)
}

/// Cancel a stream started with start_stream()
///
/// Stops the stream process and cancels the underlying HTTP request.
/// Safe to call multiple times on the same handle.
///
/// ## Example
///
/// ### Cancel a stream <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_cancel_stream_handle.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   host, new, path, port, scheme, start_stream, stop_stream_handle,
/// }
/// import gleam/http.{Http}
///
/// pub fn start_then_cancel() -> Nil {
///   let request =
///     new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/stream/slow")
///   let stream = start_stream(request)
///   // Later:
///   stop_stream_handle(stream)
/// }
/// ```
pub fn stop_stream_handle(handle: StreamHandle) -> Nil {
  let StreamHandle(pid) = handle
  kill(pid)
}

/// Check if a stream is still active
///
/// Returns True if the stream process is still running, False otherwise.
///
/// ## Example
///
/// ### Check a running stream <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_is_stream_active.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   host, is_stream_active, new, path, port, scheme, start_stream,
///   stop_stream_handle,
/// }
/// import gleam/http.{Http}
///
/// pub fn running_after_start() -> Bool {
///   let request =
///     new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/stream/slow")
///   let stream = start_stream(request)
///   let active = is_stream_active(stream)
///   stop_stream_handle(stream)
///   active
/// }
/// ```
pub fn is_stream_active(handle: StreamHandle) -> Bool {
  let StreamHandle(pid) = handle
  is_alive(pid)
}

/// Wait for a stream to complete
///
/// Blocks until the stream process exits. Use this when you need to wait
/// for the stream to finish before continuing.
///
/// Returns Ok(Nil) when stream completes.
///
/// For timeout behavior, use stop_stream_handle() with a timer, or
/// implement your own timeout logic.
///
/// ## Example
///
/// ### Wait for a stream <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_stream_handle.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   host, is_stream_active, new, path, port, run_until_stream_ends, scheme,
///   start_stream,
/// }
/// import gleam/http.{Http}
///
/// pub fn run_to_end() -> Bool {
///   let request =
///     new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/stream/fast")
///   let stream = start_stream(request)
///   // Wait for completion
///   run_until_stream_ends(stream)
///   // False: the stream is done
///   is_stream_active(stream)
/// }
/// ```
pub fn run_until_stream_ends(handle: StreamHandle) -> Nil {
  let StreamHandle(pid) = handle

  // Poll until process exits
  case is_alive(pid) {
    True -> {
      sleep(50)
      run_until_stream_ends(handle)
    }
    False -> Nil
  }
}

/// Stop a stream that `start_inbox_stream()` started
///
/// Stops the stream process of `request_id` and waits until it has stopped.
/// The request is cancelled: over HTTP/2 the server gets a stream reset,
/// and over HTTP/1.1 the pooled connection reads and drops the rest of the
/// body before it can serve another request. When `stop_stream()`
/// returns, the stream sends no more messages to its inbox. Messages that the stream sent before the cancel can still wait in
/// the mailbox of the process that owns the inbox.
///
/// A cancel of a stream that has already ended, or a second cancel of the
/// same stream, does nothing and returns `Nil`. Any process can cancel a
/// stream, not only its owner. In record mode, a cancelled stream is not
/// saved.
///
/// ## Parameters
///
/// - `request_id`: The `RequestId` that `start_inbox_stream()` returned
///
/// ## Returns
///
/// `Nil`, after the stream has stopped.
///
/// ## Example
///
/// ### Cancel a stream <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_cancel_stream.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{
///   host, new, path, port, scheme, start_inbox_stream, stop_stream,
/// }
/// import gleam/erlang/process.{new_subject}
/// import gleam/http.{Http}
///
/// pub fn start_then_cancel() -> Nil {
///   let inbox = new_subject()
///   let request =
///     new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/stream/fast")
///   let request_id = start_inbox_stream(request, inbox)
///   // Later: no message of this stream comes after the cancel
///   stop_stream(request_id)
/// }
/// ```
///
/// ## See Also
///
/// - `start_inbox_stream()`: starts a stream and returns its `RequestId`
/// - `stop_stream_handle()`: stops a stream of `start_stream()`
pub fn stop_stream(request_id: RequestId) -> Nil {
  let RequestId(stream: stream_pid) = request_id
  let stream_monitor = monitor(stream_pid)
  kill(stream_pid)
  new_selector()
  |> select_specific_monitor(stream_monitor, handle_stream_exit)
  |> selector_receive_forever
}

/// A response that cannot be decoded as UTF-8 preserves its body error.
///
/// ## Example
///
/// ### Keep the BodyError cause <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_body_error_to_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{Invalid}
/// import dream_http_client/client.{InvalidUtf8, body_error_to_error}
///
/// pub fn check_body_error_to_error() -> Bool {
///   let cause = InvalidUtf8
///   body_error_to_error(cause) == Invalid("the response body is not UTF-8", cause)
/// }
/// ```
pub fn body_error_to_error(cause: BodyError) -> dream_errors.Error(BodyError) {
  Invalid("the response body is not UTF-8", cause)
}

/// Map a failed request without discarding the HTTP response or transport cause. Inspect the response status before deciding whether to retry.
///
/// ## Example
///
/// ### Keep the SendError cause <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_send_error_to_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{Unavailable}
/// import dream_http_client/client.{
///   ConnectFailed, RequestError, send_error_to_error,
/// }
///
/// pub fn check_send_error_to_error() -> Bool {
///   let cause = RequestError(ConnectFailed("refused"))
///   send_error_to_error(cause)
///   == Unavailable(
///     "the HTTP client could not connect to the server: refused",
///     cause,
///   )
/// }
/// ```
pub fn send_error_to_error(cause: SendError) -> dream_errors.Error(SendError) {
  case cause {
    RequestError(reason) ->
      transport_error_to_error(reason) |> map_cause(RequestError)
    ResponseError(response) ->
      dream_errors.Failed("HTTP " <> int.to_string(response.status), cause)
  }
}

/// Keep the stream failure, including the response body when a server answered.
///
/// ## Example
///
/// ### Keep the StreamFailure cause <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_stream_failure_to_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{Unavailable}
/// import dream_http_client/client.{
///   ConnectFailed, TransportFailure, stream_failure_to_error,
/// }
///
/// pub fn check_stream_failure_to_error() -> Bool {
///   let cause = TransportFailure(ConnectFailed("offline"))
///   stream_failure_to_error(cause)
///   == Unavailable(
///     "the HTTP client could not connect to the server: offline",
///     cause,
///   )
/// }
/// ```
pub fn stream_failure_to_error(
  cause: StreamFailure,
) -> dream_errors.Error(StreamFailure) {
  case cause {
    TransportFailure(reason) ->
      transport_error_to_error(reason) |> map_cause(TransportFailure)
    HttpFailure(response) ->
      dream_errors.Failed("HTTP " <> int.to_string(response.status), cause)
  }
}

// The nearest recordings of a playback miss, one block for each, or the
// directory that has no recording with the method and path.
fn format_nearest(
  directory: String,
  nearest: List(recorder.NearestRecording),
) -> String {
  case nearest {
    [] -> "No recording in " <> directory <> " has this method and path"
    [first, ..rest] ->
      [
        format_candidate("Nearest recording: ", first),
        ..list.map(rest, format_candidate("Next nearest recording: ", _))
      ]
      |> join("\n")
  }
}

fn format_candidate(
  label: String,
  candidate: recorder.NearestRecording,
) -> String {
  [
    label <> candidate.path,
    ..flat_map(candidate.differences, format_difference)
  ]
  |> join("\n")
}

fn format_difference(difference: recorder.Difference) -> List(String) {
  [
    "  " <> format_part_name(difference.part) <> ":",
    "  - " <> format_value(difference.recorded),
    "  + " <> format_value(difference.requested),
  ]
}

fn format_part_name(part: recorder.RequestPart) -> String {
  case part {
    recorder.Origin -> "origin"
    recorder.Query -> "query"
    recorder.Header(name: name) -> "header " <> name
    recorder.Body -> "body"
  }
}

fn format_value(value: Option(String)) -> String {
  case value {
    Some(text) -> text
    None -> "(none)"
  }
}

// The name of an HTTP/2 error code for a message, in the lowercase form
// that RFC 9113 names have in logs.
fn format_http2_error_code(code: Http2ErrorCode) -> String {
  case code {
    NoError -> "no_error"
    ProtocolError -> "protocol_error"
    InternalError -> "internal_error"
    FlowControlError -> "flow_control_error"
    SettingsTimeout -> "settings_timeout"
    StreamClosed -> "stream_closed"
    FrameSizeError -> "frame_size_error"
    RefusedStream -> "refused_stream"
    Cancel -> "cancel"
    CompressionError -> "compression_error"
    ConnectError -> "connect_error"
    EnhanceYourCalm -> "enhance_your_calm"
    InadequateSecurity -> "inadequate_security"
    Http11Required -> "http_1_1_required"
    UnknownErrorCode(name: name) -> name
  }
}

// A body as text for a message. A body that is not UTF-8 has no text form,
// so the message gives its size.
fn format_body(body: BitArray) -> String {
  case bit_array.to_string(body) {
    Ok(text) -> text
    Error(Nil) -> "<" <> int.to_string(byte_size(body)) <> " bytes, not UTF-8>"
  }
}

@external(erlang, "dream_http_shim", "configure_transport")
fn apply_native_transport_config(config: TransportConfig) -> Nil

fn run_without_recorder(
  client_request: ClientRequest,
) -> Result(HttpResponse, SendError) {
  run_gun_request(client_request)
}

fn run_with_recorder(
  client_request: ClientRequest,
  recorder_instance: recorder.Recorder,
) -> Result(HttpResponse, SendError) {
  let recorded_request = client_request_to_recorded_request(client_request)

  run_selected_request(client_request, recorder_instance, recorded_request)
}

/// The one place that decides how a request with a recorder is answered.
/// `send`, `stream_yielder`, `start_stream` and `start_inbox_stream` all use it.
fn find_playback(
  recorder_instance: recorder.Recorder,
  recorded_request: RecordedRequest,
) -> RecorderAnswer {
  case recorder.find_recording(recorder_instance, recorded_request) {
    Ok(option.Some(Recording(_, response))) -> PlayRecording(response)
    Ok(option.None) ->
      handle_unrecorded_response(recorder_instance, recorded_request)
    Error(reason) -> RecorderFailure(RecordingFailed(reason))
  }
}

// In playback mode the request fails with the nearest recordings, and in
// the other modes it goes to the network.
fn handle_unrecorded_response(
  recorder_instance: recorder.Recorder,
  recorded_request: RecordedRequest,
) -> RecorderAnswer {
  case recorder.find_playback_miss(recorder_instance, recorded_request) {
    option.Some(miss) ->
      RecorderFailure(NoRecording(
        method: miss.method,
        url: miss.url,
        directory: miss.directory,
        nearest: miss.nearest,
      ))
    option.None -> SendLive
  }
}

fn handle_recorded_blocking_response(
  response: RecordedResponse,
) -> Result(HttpResponse, SendError) {
  case response {
    BlockingResponse(status, headers, body) ->
      build_response_result(status, headers, body)
    StreamingResponse(_, _, _) ->
      Error(
        RequestError(error: Unexpected(
          raw: "Recording contains streaming response, use stream_yielder() instead",
        )),
      )
  }
}

fn run_recordable_request(
  client_request: ClientRequest,
  recorder_instance: recorder.Recorder,
  recorded_request: RecordedRequest,
) -> Result(HttpResponse, SendError) {
  use #(status, headers, body) <- try(
    run_gun_request_with_metadata(client_request) |> map_error(RequestError),
  )
  let response = BlockingResponse(status: status, headers: headers, body: body)
  let transformed =
    build_recorded_response(recorder_instance, recorded_request, response)
  use Nil <- try(
    save_response_if_needed(recorder_instance, recorded_request, transformed)
    |> map_error(fn(reason) { RequestError(RecordingFailed(reason)) }),
  )
  build_response_result(status, headers, body)
}

// In record mode, saves the response and returns when it is on disk. A
// failed write is the error of the call.
fn save_response_if_needed(
  recorder_instance: recorder.Recorder,
  recorded_request: RecordedRequest,
  response: RecordedResponse,
) -> Result(Nil, RecorderError) {
  case recorder.is_record_mode(recorder_instance) {
    True -> {
      let recorder_entry =
        Recording(request: recorded_request, response: response)
      recorder.add_recording(recorder_instance, recorder_entry)
    }
    False -> Ok(Nil)
  }
}

fn run_gun_request(
  client_request: ClientRequest,
) -> Result(HttpResponse, SendError) {
  case run_gun_request_with_metadata(client_request) {
    Ok(#(status, headers, body)) -> build_response_result(status, headers, body)
    Error(error) -> Error(RequestError(error: error))
  }
}

fn run_gun_request_with_metadata(
  client_request: ClientRequest,
) -> Result(#(Int, List(#(String, String)), BitArray), TransportError) {
  let http_request = to_http_request(client_request)
  let url = build_url(http_request)
  let method_atom = atomize_method(http_request.method)
  let method_dynamic = to_dynamic(method_atom)
  let body = http_request.body
  let timeout_value = get_request_deadline(client_request)
  let connect_timeout_value = get_connection_deadline(client_request)
  let auto_redirect_value = get_redirect_policy(client_request)
  let connection_settings = resolve_connection_settings(client_request)

  run_sync_request(
    method_dynamic,
    url,
    http_request.headers,
    body,
    timeout_value,
    connect_timeout_value,
    auto_redirect_value,
    connection_settings,
  )
}

fn client_request_to_recorded_request(
  client_request: ClientRequest,
) -> RecordedRequest {
  RecordedRequest(
    method: client_request.method,
    scheme: client_request.scheme,
    host: client_request.host,
    port: client_request.port,
    path: client_request.path,
    query: client_request.query,
    headers: headers_to_tuples(client_request.headers),
    body: client_request.body,
  )
}

fn get_request_deadline(client_request: ClientRequest) -> Int {
  case client_request.timeout {
    Some(timeout_value) -> timeout_value
    None -> 30_000
  }
}

fn get_connection_deadline(client_request: ClientRequest) -> Int {
  case client_request.connect_timeout {
    Some(ms) -> ms
    None -> 15_000
  }
}

fn get_redirect_policy(client_request: ClientRequest) -> Bool {
  case client_request.auto_redirect {
    Some(enabled) -> enabled
    None -> True
  }
}

fn resolve_connection_settings(request: ClientRequest) -> ConnectionSettings {
  let protocols = get_protocol_atom(request)
  ConnectionSettings(
    protocols: protocols,
    certificate_authority_file: request.certificate_authority_file,
    pool: option.map(request.pool, get_pool_limits),
  )
}

@external(erlang, "dream_http_shim", "request_sync")
fn run_sync_request(
  method: Dynamic,
  url: String,
  headers: List(#(String, String)),
  body: BitArray,
  timeout_ms: Int,
  connect_timeout_ms: Int,
  autoredirect: Bool,
  connection_settings: ConnectionSettings,
) -> Result(#(Int, List(#(String, String)), BitArray), TransportError)

fn stream_yielder_with_recorder(
  client_request: ClientRequest,
  recorder_instance: recorder.Recorder,
) -> Yielder(Result(BytesTree, StreamFailure)) {
  let recorded_request = client_request_to_recorded_request(client_request)

  create_playback_yielder(client_request, recorder_instance, recorded_request)
}

// The positive part of the Erlang receive timeout range.
fn is_valid_pull_idle_timeout(milliseconds: Int) -> Bool {
  milliseconds >= 1 && milliseconds <= 4_294_967_295
}

fn create_stream_yielder_from_client_request(
  client_request: ClientRequest,
) -> Yielder(Result(BytesTree, StreamFailure)) {
  let pull_request =
    PullRequest(
      http_request: to_http_request(client_request),
      timeout_ms: get_request_deadline(client_request),
      connect_timeout_ms: get_connection_deadline(client_request),
      auto_redirect: get_redirect_policy(client_request),
      connection_settings: resolve_connection_settings(client_request),
      pull_on_demand: client_request.pull_on_demand,
      pull_idle_timeout: client_request.pull_idle_timeout,
    )
  let stream_recording =
    then(client_request.recorder, start_stream_recording(_, client_request))
  unfold(
    YielderNotStarted(request: pull_request, recording: stream_recording),
    next_yielder_step,
  )
}

fn next_yielder_step(
  state: YielderState,
) -> Step(Result(BytesTree, StreamFailure), YielderState) {
  case state {
    YielderNotStarted(request: pull_request, recording: stream_recording) ->
      start_yielder_stream(pull_request, stream_recording)
    YielderStreaming(owner: owner, recording: stream_recording) ->
      yield_next_event(owner, stream_recording)
    YielderComplete(recording) -> finish_yielder(recording)
    YielderFailed -> yielder.Done
    YielderPlaybackNotStarted(playback: playback, timeout_ms: timeout_ms) ->
      start_yielder_playback(playback, timeout_ms)
    YielderPlayback(
      chunks: chunks,
      previous_due: previous_due,
      timeout_ms: timeout_ms,
    ) -> yield_recorded_chunk(chunks, previous_due, timeout_ms)
  }
}

// The first chunk is due after its delay, counted from the first step: a
// live stream also sends its request at the first step.
fn start_yielder_playback(
  playback: Playback,
  timeout_ms: Int,
) -> Step(Result(BytesTree, StreamFailure), YielderState) {
  case playback {
    PlaybackFailure(failure) -> Next(Error(failure), YielderFailed)
    PlaybackStream(headers: _, chunks: chunks) ->
      yield_recorded_chunk(chunks, get_time_ms(), timeout_ms)
  }
}

// Waits until the next chunk is due, in the process that reads the
// yielder, and yields it. Playback starts no process, so a reader that
// stops reading leaves no wait behind.
fn yield_recorded_chunk(
  chunks: List(recording.Chunk),
  previous_due: Int,
  timeout_ms: Int,
) -> Step(Result(BytesTree, StreamFailure), YielderState) {
  case chunks {
    [] -> yielder.Done
    [chunk, ..rest] -> {
      let due = previous_due + chunk.delay_ms
      let wait = recorded_chunk_wait(due, timeout_ms)
      sleep(run_delay(wait))
      yield_after_wait(wait, chunk, rest, due, timeout_ms)
    }
  }
}

fn yield_after_wait(
  wait: RecordedChunkWait,
  chunk: recording.Chunk,
  rest: List(recording.Chunk),
  due: Int,
  timeout_ms: Int,
) -> Step(Result(BytesTree, StreamFailure), YielderState) {
  case wait {
    ChunkAfter(_wait_ms) ->
      Next(
        Ok(from_bit_array(chunk.data)),
        YielderPlayback(chunks: rest, previous_due: due, timeout_ms: timeout_ms),
      )
    TimeoutAfter(timeout_ms: waited_ms) ->
      Next(Error(get_recorded_timeout(waited_ms)), YielderFailed)
  }
}

fn start_yielder_stream(
  pull_request: PullRequest,
  stream_recording: Option(StreamRecording),
) -> Step(Result(BytesTree, StreamFailure), YielderState) {
  let owner =
    start_gun_stream(
      pull_request.http_request,
      pull_request.timeout_ms,
      pull_request.connect_timeout_ms,
      pull_request.auto_redirect,
      pull_request.connection_settings,
      #(pull_request.pull_on_demand, pull_request.pull_idle_timeout),
    )
  case stream_recording {
    None -> yield_next_event(owner, None)
    Some(state) -> yield_first_recorded_event(owner, state)
  }
}

// A recorded stream saves the status and the headers of the response, so
// it gets them before the first event. A stream that did not start gives
// its failure here.
fn yield_first_recorded_event(
  owner: StreamOwner,
  stream_recording: StreamRecording,
) -> Step(Result(BytesTree, StreamFailure), YielderState) {
  case load_start_headers(owner) {
    Ok(#(status, headers)) ->
      yield_next_event(
        owner,
        Some(
          StreamRecording(..stream_recording, status: status, headers: headers),
        ),
      )
    Error(failure) -> Next(Error(failure), YielderFailed)
  }
}

fn yield_next_event(
  owner: StreamOwner,
  stream_recording: Option(StreamRecording),
) -> Step(Result(BytesTree, StreamFailure), YielderState) {
  case load_next_event(owner) {
    internal.Chunk(data) ->
      Next(
        Ok(from_bit_array(data)),
        YielderStreaming(
          owner: owner,
          recording: add_stream_chunk(stream_recording, data),
        ),
      )
    LastChunk(data) ->
      Next(
        Ok(from_bit_array(data)),
        YielderComplete(add_stream_chunk(stream_recording, data)),
      )
    // The saved headers of a yielder stream are the response headers. The
    // stream ends when its recording is on disk; a failed write is the
    // last item of the yielder.
    internal.Done(_trailers) -> finish_yielder(stream_recording)
    // The stream owner gave the lease back and stopped before it gave the
    // failure.
    internal.Failed(failure) -> Next(Error(failure), YielderFailed)
  }
}

fn to_http_request(client_request: ClientRequest) -> request.Request(BitArray) {
  request.Request(
    method: client_request.method,
    headers: headers_to_tuples(client_request.headers),
    body: client_request.body,
    scheme: client_request.scheme,
    host: client_request.host,
    port: client_request.port,
    path: client_request.path,
    query: client_request.query,
  )
}

fn headers_to_tuples(headers: List(Header)) -> List(#(String, String)) {
  list.map(headers, get_header_pair)
}

fn tuples_to_headers(tuples: List(#(String, String))) -> List(Header) {
  list.map(tuples, fn(t) { Header(name: t.0, value: t.1) })
}

fn build_response_result(
  status: Int,
  headers: List(#(String, String)),
  body: BitArray,
) -> Result(HttpResponse, SendError) {
  let response =
    HttpResponse(
      status: status,
      headers: tuples_to_headers(headers),
      body: body,
    )
  case status >= 400 {
    True -> Error(ResponseError(response: response))
    False -> Ok(response)
  }
}

// Get current time in milliseconds for recording delays
@external(erlang, "erlang", "monotonic_time")
fn monotonic_time_native() -> Int

fn get_time_ms() -> Int {
  // Convert native time units to milliseconds
  let native = monotonic_time_native()
  // erlang:convert_time_unit(native, native, millisecond)
  time_to_unit(native, create("native"), create("millisecond"))
}

@external(erlang, "erlang", "convert_time_unit")
fn time_to_unit(time: Int, from_unit: Atom, to_unit: Atom) -> Int

// Saves a streamed response and returns when it is on disk.
// `reversed_chunks` holds the chunks newest first.
fn save_stream_recording(
  recorder_instance: recorder.Recorder,
  recorded_request: RecordedRequest,
  status: Int,
  headers: List(#(String, String)),
  reversed_chunks: List(recording.Chunk),
) -> Result(Nil, RecorderError) {
  let response =
    StreamingResponse(
      status: status,
      headers: headers,
      chunks: reverse(reversed_chunks),
    )

  recorder.add_recording(
    recorder_instance,
    Recording(request: recorded_request, response: response),
  )
}

// Starts the low-level HTTP stream via gun. A translator process sends the
// stream to the calling process as `{http, TranslatorMessage}` messages.
// Returns the translator.
fn start_stream_messages(client_request: ClientRequest) -> Pid {
  let http_request = to_http_request(client_request)
  internal.start_stream_messages(
    atomize_method(http_request.method),
    build_url(http_request),
    http_request.headers,
    http_request.body,
    get_request_deadline(client_request),
    get_connection_deadline(client_request),
    get_redirect_policy(client_request),
    resolve_connection_settings(client_request),
  )
}

fn select_translator_messages(
  selector: Selector(StreamProcessMessage),
) -> Selector(StreamProcessMessage) {
  select_record(
    selector,
    tag: create("http"),
    fields: 1,
    mapping: parse_translator_message,
  )
}

// The selector gives the whole `{http, TranslatorMessage}` record.
fn parse_translator_message(record: Dynamic) -> StreamProcessMessage {
  FromTranslator(message: get_message_element(2, record))
}

@external(erlang, "erlang", "element")
fn get_message_element(index: Int, record: Dynamic) -> TranslatorMessage

fn callback_handlers(request: ClientRequest) -> StreamHandlers {
  StreamHandlers(
    on_start: unwrap(request.on_stream_start, handle_unused_headers),
    on_chunk: unwrap(request.on_stream_chunk, handle_unused_chunk),
    on_end: unwrap(request.on_stream_end, handle_unused_headers),
    on_error: unwrap(request.on_stream_error, handle_unused_failure),
  )
}

fn handle_unused_headers(_headers: List(Header)) -> Nil {
  Nil
}

fn handle_unused_chunk(_data: BitArray) -> Nil {
  Nil
}

fn handle_unused_failure(_failure: StreamFailure) -> Nil {
  Nil
}

fn inbox_handlers(
  inbox: Subject(StreamMessage),
  request_id: RequestId,
) -> StreamHandlers {
  StreamHandlers(
    on_start: fn(headers) {
      process.send(inbox, StreamStart(request_id: request_id, headers: headers))
    },
    on_chunk: fn(data) {
      process.send(inbox, Chunk(request_id: request_id, data: data))
    },
    on_end: fn(headers) {
      process.send(inbox, StreamEnd(request_id: request_id, headers: headers))
    },
    on_error: fn(error) {
      process.send(inbox, StreamError(request_id: request_id, error: error))
    },
  )
}

// Runs one stream in the calling process. `stop_selector` selects the
// messages that stop a live stream early.
fn run_stream_process(
  request: ClientRequest,
  handlers: StreamHandlers,
  stop_selector: Selector(StreamProcessMessage),
) -> Nil {
  case request.recorder {
    None -> run_live_stream(request, handlers, stop_selector, None)
    Some(recorder_instance) ->
      run_recordable_stream(request, handlers, stop_selector, recorder_instance)
  }
}

fn run_recordable_stream(
  request: ClientRequest,
  handlers: StreamHandlers,
  stop_selector: Selector(StreamProcessMessage),
  recorder_instance: recorder.Recorder,
) -> Nil {
  let recorded_request = client_request_to_recorded_request(request)
  start_selected_stream(
    request,
    handlers,
    stop_selector,
    recorder_instance,
    recorded_request,
  )
}

fn create_stream_recording(
  recorder_instance: recorder.Recorder,
  recorded_request: RecordedRequest,
) -> Option(StreamRecording) {
  case recorder.is_record_mode(recorder_instance) {
    True ->
      Some(StreamRecording(
        recorder: recorder_instance,
        recorded_request: recorded_request,
        status: 0,
        headers: [],
        chunks: [],
        last_chunk_time: None,
      ))
    False -> None
  }
}

fn run_live_stream(
  request: ClientRequest,
  handlers: StreamHandlers,
  stop_selector: Selector(StreamProcessMessage),
  stream_recording: Option(StreamRecording),
) -> Nil {
  let selector = select_translator_messages(stop_selector)
  let translator = start_stream_messages(request)
  run_stream_loop(selector, translator, handlers, stream_recording)
}

fn recorded_playback(response: RecordedResponse) -> Playback {
  case response {
    StreamingResponse(status, headers, chunks) ->
      get_playback(status, headers, chunks)
    BlockingResponse(status, headers, body) ->
      get_playback(status, headers, [recording.Chunk(data: body, delay_ms: 0)])
  }
}

// The same rule as the live stream in dream_http_shim: a status from 200
// to 299 starts a stream, and any other status is an `HttpFailure` with
// the status, the headers and the whole body.
fn get_playback(
  status: Int,
  headers: List(#(String, String)),
  chunks: List(recording.Chunk),
) -> Playback {
  case is_successful_status(status) {
    True -> PlaybackStream(headers: tuples_to_headers(headers), chunks: chunks)
    False ->
      PlaybackFailure(
        HttpFailure(response: HttpResponse(
          status: status,
          headers: tuples_to_headers(headers),
          body: concat(list.map(chunks, get_chunk_data)),
        )),
      )
  }
}

fn recorded_chunk_wait(due: Int, timeout_ms: Int) -> RecordedChunkWait {
  let wait_ms = max(due - get_time_ms(), 0)
  case wait_ms > timeout_ms {
    True -> TimeoutAfter(timeout_ms: timeout_ms)
    False -> ChunkAfter(wait_ms: wait_ms)
  }
}

fn run_delay(wait: RecordedChunkWait) -> Int {
  case wait {
    ChunkAfter(wait_ms: wait_ms) -> wait_ms
    TimeoutAfter(timeout_ms: timeout_ms) -> timeout_ms
  }
}

// The failure of a live stream that got no data within the timeout.
fn get_recorded_timeout(timeout_ms: Int) -> StreamFailure {
  TransportFailure(error: TimedOut(timeout_ms: timeout_ms))
}

// Plays back a recording through the stream handlers. The first chunk is
// due after its delay, counted from the start.
fn run_stream_playback(
  handlers: StreamHandlers,
  stop_selector: Selector(StreamProcessMessage),
  playback: Playback,
  timeout_ms: Int,
) -> Nil {
  case playback {
    PlaybackFailure(failure) -> handlers.on_error(failure)
    PlaybackStream(headers: headers, chunks: chunks) -> {
      let started = get_time_ms()
      handlers.on_start(headers)
      run_chunk_playback(handlers, stop_selector, chunks, started, timeout_ms)
    }
  }
}

// Each wait is a receive with a timeout on `stop_selector`, so a stream of
// start_inbox_stream() stops in a wait when its owner stops. A cancel kills the
// stream process, also in a wait.
fn run_chunk_playback(
  handlers: StreamHandlers,
  stop_selector: Selector(StreamProcessMessage),
  chunks: List(recording.Chunk),
  previous_due: Int,
  timeout_ms: Int,
) -> Nil {
  case chunks {
    [] -> handlers.on_end([])
    [chunk, ..rest] ->
      run_next_chunk(
        handlers,
        stop_selector,
        chunk,
        rest,
        previous_due,
        timeout_ms,
      )
  }
}

fn run_delayed_playback(
  handlers: StreamHandlers,
  stop_selector: Selector(StreamProcessMessage),
  wait: RecordedChunkWait,
  chunk: recording.Chunk,
  rest: List(recording.Chunk),
  due: Int,
  timeout_ms: Int,
) -> Nil {
  case wait {
    ChunkAfter(_wait_ms) -> {
      handlers.on_chunk(chunk.data)
      run_chunk_playback(handlers, stop_selector, rest, due, timeout_ms)
    }
    TimeoutAfter(timeout_ms: waited_ms) ->
      handlers.on_error(get_recorded_timeout(waited_ms))
  }
}

// The translator always ends the stream with a TranslatorEnd or a
// TranslatorError message: after the timeout of the request, the stream
// ends with a TimedOut failure. A stream of start_inbox_stream() also stops when its
// owner stops. The recording is updated before the handler runs, so a
// recording is saved before the end of the stream is reported.
//
// The translator sends the next chunk only after `grant_next`, which this
// loop calls when the chunk handler returned. A slow handler slows the
// server down, and no chunks collect in the mailbox.
fn run_stream_loop(
  selector: Selector(StreamProcessMessage),
  translator: Pid,
  handlers: StreamHandlers,
  stream_recording: Option(StreamRecording),
) -> Nil {
  case selector_receive_forever(selector) {
    FromTranslator(TranslatorStart(status, headers)) ->
      handle_stream_start(
        selector,
        translator,
        handlers,
        stream_recording,
        status,
        headers,
      )
    FromTranslator(TranslatorChunk(data)) ->
      handle_stream_chunk(
        selector,
        translator,
        handlers,
        stream_recording,
        data,
      )
    FromTranslator(TranslatorEnd(headers)) ->
      handle_stream_end(stream_recording, headers, handlers)
    FromTranslator(TranslatorError(failure)) ->
      handle_stream_failure(handlers, stream_recording, failure)
    OwnerStopped -> Nil
  }
}

fn save_stream_start(
  stream_recording: Option(StreamRecording),
  status: Int,
  headers: List(Header),
) -> Option(StreamRecording) {
  option.map(stream_recording, set_recorded_headers(_, status, headers))
}

fn add_stream_chunk(
  stream_recording: Option(StreamRecording),
  data: BitArray,
) -> Option(StreamRecording) {
  option.map(stream_recording, add_timed_chunk(_, data))
}

fn add_recorded_chunk(
  state: StreamRecording,
  data: BitArray,
  now: Int,
) -> StreamRecording {
  let delay = case state.last_chunk_time {
    Some(last_time) -> now - last_time
    None -> 0
  }
  StreamRecording(
    ..state,
    chunks: [recording.Chunk(data: data, delay_ms: delay), ..state.chunks],
    last_chunk_time: Some(now),
  )
}

// Saves the recording of a stream that ended, and returns when it is on
// disk. A failed write is a `TransportFailure` with `Unexpected`.
fn save_stream_end(
  stream_recording: Option(StreamRecording),
  trailers: List(Header),
) -> Result(Nil, StreamFailure) {
  case stream_recording {
    Some(state) ->
      save_stream_recording(
        state.recorder,
        state.recorded_request,
        state.status,
        get_recorded_end_headers(state.headers, trailers),
        state.chunks,
      )
      |> map_error(fn(reason) {
        TransportFailure(error: RecordingFailed(reason))
      })
    None -> Ok(Nil)
  }
}

// The saved headers are the trailing headers when the response has some,
// and the response headers otherwise.
fn get_recorded_end_headers(
  headers: List(#(String, String)),
  trailers: List(Header),
) -> List(#(String, String)) {
  case trailers {
    [] -> headers
    _ -> headers_to_tuples(trailers)
  }
}

// A stream that failed is not complete, so it is not saved. Playback would
// show the part that arrived as a whole response.
fn save_stream_error(
  stream_recording: Option(StreamRecording),
  failure: StreamFailure,
) -> Nil {
  case stream_recording {
    Some(_state) ->
      print_warning(
        "HTTP stream error while recording a stream, so the recording is not saved: "
        <> stream_failure_to_string(failure),
      )
    None -> Nil
  }
}

fn run_callback_stream(request: ClientRequest) -> Nil {
  run_stream_process(request, callback_handlers(request), new_selector())
}

fn handle_owner_exit(_down: Down) -> StreamProcessMessage {
  OwnerStopped
}

fn run_inbox_stream(
  owner: Pid,
  inbox: Subject(StreamMessage),
  request: ClientRequest,
) -> Nil {
  let owner_monitor = monitor(owner)
  let owner_selector =
    new_selector()
    |> select_specific_monitor(owner_monitor, handle_owner_exit)
  let handlers = inbox_handlers(inbox, RequestId(stream: self()))
  run_stream_process(request, handlers, owner_selector)
}

fn handle_stream_exit(_down: Down) -> Nil {
  Nil
}

fn get_pool_limits(pool: ConnectionPool) -> #(Reference, Int) {
  #(pool.id, pool.max_connections)
}

fn start_stream_recording(
  recorder_instance: recorder.Recorder,
  client_request: ClientRequest,
) -> Option(StreamRecording) {
  create_stream_recording(
    recorder_instance,
    client_request_to_recorded_request(client_request),
  )
}

fn get_header_pair(h: Header) -> #(String, String) {
  #(h.name, h.value)
}

fn get_chunk_data(chunk: recording.Chunk) -> BitArray {
  chunk.data
}

fn set_recorded_headers(
  state: StreamRecording,
  status: Int,
  headers: List(Header),
) -> StreamRecording {
  StreamRecording(..state, status: status, headers: headers_to_tuples(headers))
}

fn add_timed_chunk(state: StreamRecording, data: BitArray) -> StreamRecording {
  add_recorded_chunk(state, data, get_time_ms())
}

fn run_selected_request(
  client_request: ClientRequest,
  recorder_instance: recorder.Recorder,
  recorded_request: RecordedRequest,
) -> Result(HttpResponse, SendError) {
  case find_playback(recorder_instance, recorded_request) {
    PlayRecording(response) -> handle_recorded_blocking_response(response)
    SendLive ->
      run_recordable_request(
        client_request,
        recorder_instance,
        recorded_request,
      )
    RecorderFailure(error) -> Error(RequestError(error: error))
  }
}

fn create_playback_yielder(
  client_request: ClientRequest,
  recorder_instance: recorder.Recorder,
  recorded_request: RecordedRequest,
) -> Yielder(Result(BytesTree, StreamFailure)) {
  case find_playback(recorder_instance, recorded_request) {
    PlayRecording(response) ->
      unfold(
        YielderPlaybackNotStarted(
          playback: recorded_playback(response),
          timeout_ms: get_request_deadline(client_request),
        ),
        next_yielder_step,
      )
    SendLive -> create_stream_yielder_from_client_request(client_request)
    RecorderFailure(error) -> single(Error(TransportFailure(error:)))
  }
}

fn start_selected_stream(
  request: ClientRequest,
  handlers: StreamHandlers,
  stop_selector: Selector(StreamProcessMessage),
  recorder_instance: recorder.Recorder,
  recorded_request: RecordedRequest,
) -> Nil {
  case find_playback(recorder_instance, recorded_request) {
    PlayRecording(response) ->
      run_stream_playback(
        handlers,
        stop_selector,
        recorded_playback(response),
        get_request_deadline(request),
      )
    SendLive ->
      run_live_stream(
        request,
        handlers,
        stop_selector,
        create_stream_recording(recorder_instance, recorded_request),
      )
    RecorderFailure(error) -> handlers.on_error(TransportFailure(error:))
  }
}

fn build_recorded_response(
  instance: recorder.Recorder,
  request: RecordedRequest,
  response: RecordedResponse,
) -> RecordedResponse {
  case recorder.is_record_mode(instance) {
    True -> recorder.apply_response_transformer(instance, request, response)
    False -> response
  }
}

fn get_protocol_atom(request: ClientRequest) -> Atom {
  case request.protocols {
    option.Some(Http1Only) -> create("http1_only")
    option.Some(Http2Only) -> create("http2_only")
    option.Some(Http2Preferred) -> create("http2_preferred")
    option.None -> create("default")
  }
}

fn finish_yielder(
  stream_recording: Option(StreamRecording),
) -> Step(Result(BytesTree, StreamFailure), YielderState) {
  case save_stream_end(stream_recording, []) {
    Ok(Nil) -> yielder.Done
    Error(failure) -> Next(Error(failure), YielderFailed)
  }
}

fn is_successful_status(status: Int) -> Bool {
  status >= 200 && status < 300
}

fn run_next_chunk(
  handlers: StreamHandlers,
  stop_selector: Selector(StreamProcessMessage),
  chunk: recording.Chunk,
  rest: List(recording.Chunk),
  previous_due: Int,
  timeout_ms: Int,
) -> Nil {
  let due = previous_due + chunk.delay_ms
  let wait = recorded_chunk_wait(due, timeout_ms)
  case selector_receive(stop_selector, run_delay(wait)) {
    Ok(_owner_stopped) -> Nil
    Error(Nil) ->
      run_delayed_playback(
        handlers,
        stop_selector,
        wait,
        chunk,
        rest,
        due,
        timeout_ms,
      )
  }
}

fn handle_stream_end(
  stream_recording: Option(StreamRecording),
  headers: List(Header),
  handlers: StreamHandlers,
) -> Nil {
  case save_stream_end(stream_recording, headers) {
    Ok(Nil) -> handlers.on_end(headers)
    Error(failure) -> handlers.on_error(failure)
  }
}

fn handle_stream_start(
  selector: Selector(StreamProcessMessage),
  translator: Pid,
  handlers: StreamHandlers,
  stream_recording: Option(StreamRecording),
  status: Int,
  headers: List(Header),
) -> Nil {
  let updated = save_stream_start(stream_recording, status, headers)
  handlers.on_start(headers)
  run_stream_loop(selector, translator, handlers, updated)
}

fn handle_stream_chunk(
  selector: Selector(StreamProcessMessage),
  translator: Pid,
  handlers: StreamHandlers,
  stream_recording: Option(StreamRecording),
  data: BitArray,
) -> Nil {
  let updated = add_stream_chunk(stream_recording, data)
  handlers.on_chunk(data)
  handle_next_chunk(translator)
  run_stream_loop(selector, translator, handlers, updated)
}

fn handle_stream_failure(
  handlers: StreamHandlers,
  stream_recording: Option(StreamRecording),
  failure: StreamFailure,
) -> Nil {
  save_stream_error(stream_recording, failure)
  handlers.on_error(failure)
}
