//// Internal utilities for HTTP client
////
//// This module provides internal utilities for the HTTP client, including
//// Erlang externals and low-level stream handling. These functions are used
//// internally by the public API and should not be used directly by application
//// code.
////
//// This is an internal module. Use `dream_http_client/client`,
//// `dream_http_client/recorder`, and `dream_http_client/matching` instead.

import gleam/erlang/atom.{type Atom, create}
import gleam/erlang/process.{type Pid}
import gleam/erlang/reference.{type Reference}
import gleam/http.{
  type Method, Connect, Delete, Get, Head, Options, Other, Patch, Post, Put,
  Trace, scheme_to_string,
}
import gleam/http/request.{type Request}
import gleam/int.{to_string}
import gleam/option.{type Option, None, Some}
import gleam/string.{lowercase}

/// The settings that decide which connection a request uses
///
/// `protocols` is the protocol preference (`default`, `http1_only`,
/// `http2_only` or `http2_preferred`). `set_certificate_authority_file` is the
/// PEM file of the certificate authorities to trust over TLS, in place of the
/// system ones. `None` uses the client-wide default, and if that is not set,
/// the system certificate authorities.
pub type ConnectionSettings {
  ConnectionSettings(
    protocols: Atom,
    certificate_authority_file: Option(String),
    pool: Option(#(Reference, Int)),
  )
}

/// A live pull stream and its optional idle expiry record. The yielder
/// can still report expiry after the stream process has stopped.
pub type StreamOwner

/// One event of a pull-based stream, as the stream owner process gives it
///
/// `failure` is `client.StreamFailure`. The type is a parameter because this
/// module cannot import `client`.
///
/// - `Chunk`: the next part of the body.
/// - `LastChunk`: the final bytes of a complete response.
/// - `Done`: the body is complete. `trailers` holds the trailing headers.
/// - `Failed`: the stream failed.
pub type StreamEvent(failure) {
  Chunk(data: BitArray)
  LastChunk(data: BitArray)
  Done(trailers: List(#(String, String)))
  Failed(failure: failure)
}

/// Writes a warning to the log. Every log line of the client goes through
/// the Erlang module `dream_http_client_log`, so the `set_log_level` setting of
/// the transport configuration applies to it.
@external(erlang, "dream_http_client_log", "warning")
pub fn print_warning(message: String) -> Nil

/// Get the next event of a stream that `start_gun_stream` started
///
/// Waits until the stream owner process has the next event. The owner
/// gives a `TimedOut` failure when no data comes within the timeout of the
/// request.
@external(erlang, "dream_http_shim", "fetch_next")
pub fn load_next_event(owner: StreamOwner) -> StreamEvent(failure)

/// Get the response headers of a stream that `start_gun_stream` started
///
/// Returns the failure of the stream when the response did not start.
@external(erlang, "dream_http_shim", "fetch_start_headers")
pub fn load_start_headers(
  owner: StreamOwner,
) -> Result(#(Int, List(#(String, String))), failure)

/// Convert an HTTP method to an Erlang atom
///
/// Converts a Gleam HTTP method type to an Erlang atom for use with the
/// Erlang gun library. This is an internal function used by the streaming
/// request implementation.
///
/// ## Parameters
///
/// - `method`: The HTTP method to convert
///
/// ## Returns
///
/// An Erlang atom representing the HTTP method (e.g., `"get"`, `"post"`).
pub fn atomize_method(method: Method) -> Atom {
  case method {
    Get -> create("get")
    Post -> create("post")
    Put -> create("put")
    Delete -> create("delete")
    Patch -> create("patch")
    Head -> create("head")
    Options -> create("options")
    Trace -> create("trace")
    Connect -> create("connect")
    Other(method_string) -> create(lowercase(method_string))
  }
}

/// Start an HTTP streaming request
///
/// Starts a stream owner process that sends the request, follows redirects
/// and collects the body. Use `load_next_event` to get each chunk or
/// `load_start_headers` to get the response headers.
///
/// ## Parameters
///
/// - `request`: The HTTP request to send
/// - `timeout_ms`: Timeout in milliseconds for the request
/// - `connect_timeout_ms`: Timeout in milliseconds for the connection
/// - `autoredirect`: Whether to follow redirects
/// - `connection_settings`: The protocols and certificate authorities to use
/// - `pull_settings`: whether to read on demand and how long a reader may pause
///
/// ## Returns
///
/// The handle of the stream owner.
pub fn start_gun_stream(
  request: Request(BitArray),
  timeout_ms: Int,
  connect_timeout_ms: Int,
  autoredirect: Bool,
  connection_settings: ConnectionSettings,
  pull_settings: #(Bool, Option(Int)),
) -> StreamOwner {
  let url = build_url(request)
  start_stream_owner(
    atomize_method(request.method),
    url,
    request.headers,
    request.body,
    timeout_ms,
    connect_timeout_ms,
    autoredirect,
    connection_settings,
    pull_settings,
  )
}

// ============================================================================
// Message-Based Streaming FFI
// ============================================================================

/// Start a message-based streaming HTTP request
///
/// Starts a translator process that sends the request and sends the stream
/// to the calling process (the stream process) as
/// `{http, TranslatorMessage}` messages: one start, zero or more chunks, then
/// one end or one error. The translator is linked to the calling process.
/// When the calling process stops, the translator cancels the request and
/// stops too.
///
/// **Note:** This is an internal function used by the public API. Use
/// `client.start_stream()` or `client.start_inbox_stream()` instead.
///
/// ## Parameters
///
/// - `method`: HTTP method as an Erlang atom (e.g., `atom.create("get")`)
/// - `url`: Full request URL (scheme://host:port/path?query)
/// - `headers`: List of HTTP header name-value pairs
/// - `body`: Request body as a `BitArray`
/// - `timeout_ms`: Request timeout in milliseconds
/// - `connect_timeout_ms`: Connection timeout in milliseconds
/// - `autoredirect`: Whether to follow redirects
/// - `connection_settings`: The protocols and certificate authorities to use
@external(erlang, "dream_http_shim", "request_stream_messages")
pub fn start_stream_messages(
  method: Atom,
  url: String,
  headers: List(#(String, String)),
  body: BitArray,
  timeout_ms: Int,
  connect_timeout_ms: Int,
  autoredirect: Bool,
  connection_settings: ConnectionSettings,
) -> Pid

/// Tell the translator of a message stream that the stream process handled
/// a chunk. The translator then lets gun read the next chunk from the
/// server.
@external(erlang, "dream_http_shim", "grant_next")
pub fn handle_next_chunk(translator: Pid) -> Nil

/// Build the same URL for synchronous, pull and callback requests.
pub fn build_url(request: Request(BitArray)) -> String {
  let port_string = case request.port {
    Some(port) -> ":" <> to_string(port)
    None -> ""
  }
  let query_string = format_query(request)
  scheme_to_string(request.scheme)
  <> "://"
  <> request.host
  <> port_string
  <> request.path
  <> query_string
}

@external(erlang, "dream_http_shim", "request_stream")
fn start_stream_owner(
  method: Atom,
  url: String,
  headers: List(#(String, String)),
  body: BitArray,
  timeout_ms: Int,
  connect_timeout_ms: Int,
  autoredirect: Bool,
  connection_settings: ConnectionSettings,
  pull_settings: #(Bool, Option(Int)),
) -> StreamOwner

fn format_query(request: Request(BitArray)) -> String {
  case request.query {
    Some(query) -> "?" <> query
    None -> ""
  }
}
