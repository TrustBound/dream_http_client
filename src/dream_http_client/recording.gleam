//// Recording format types and JSON codecs
////
//// Defines the structure for storing HTTP request/response recordings
//// in a custom JSON format that supports both blocking and streaming responses.

import dream_errors.{Invalid}
import dream_http_client/internal.{print_warning}
import gleam/bit_array.{base64_decode, base64_encode, from_string, to_string}
import gleam/dynamic/decode.{
  type Decoder, at, field, optional, optional_field, success, then,
}
import gleam/http.{
  type Method, type Scheme, Connect, Delete, Get, Head, Http, Https, Options,
  Other, Patch, Post, Put, Trace,
}
import gleam/json.{
  type Json, UnableToDecode, UnexpectedByte, UnexpectedEndOfInput,
  UnexpectedSequence, array, null, object, parse,
}
import gleam/list.{append, take}
import gleam/option.{type Option, None, Some}
import gleam/string.{concat, join, lowercase, uppercase}

/// A recorded HTTP request
///
/// Captures all components of an HTTP request for recording and playback.
/// This type is used internally by the recorder to match incoming requests
/// against recorded ones.
///
/// ## Fields
///
/// - `method`: HTTP method (GET, POST, PUT, DELETE, etc.)
/// - `scheme`: Protocol scheme (HTTP or HTTPS)
/// - `host`: Server hostname or IP address
/// - `port`: Optional port number (None uses default: 80 for HTTP, 443 for HTTPS)
/// - `path`: Request path (e.g., "/api/users/123")
/// - `query`: Optional query string without the leading "?" (e.g., "page=1&limit=10")
/// - `headers`: List of header name-value pairs
/// - `body`: Request body as a string
///
/// ## Examples
///
/// ### Describe a request <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recording_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recording.{type RecordedRequest, RecordedRequest}
/// import gleam/http.{Get, Https}
/// import gleam/option.{None, Some}
///
/// pub fn user_request() -> RecordedRequest {
///   RecordedRequest(
///     method: Get,
///     scheme: Https,
///     host: "api.example.com",
///     port: None,
///     path: "/users/123",
///     query: Some("fields=name,email"),
///     headers: [#("Authorization", "Bearer token123")],
///     body: <<>>,
///   )
/// }
/// ```
pub type RecordedRequest {
  /// The method, address, headers and body used to identify a recording.
  RecordedRequest(
    method: Method,
    scheme: Scheme,
    host: String,
    port: Option(Int),
    path: String,
    query: Option(String),
    headers: List(#(String, String)),
    body: BitArray,
  )
}

/// A recorded HTTP response
///
/// Represents either a blocking (complete) response or a streaming response
/// with chunks. This type captures the response data needed for playback.
///
/// ## Variants
///
/// - `BlockingResponse(status, headers, body)`: Complete response body received at once
/// - `StreamingResponse(status, headers, chunks)`: Response delivered in chunks with timing.
///   Playback of a status outside 2xx gives `HttpFailure` with the status,
///   the headers and all chunks joined as the body, as a live stream does.
///
/// ## Examples
///
/// ### Describe responses <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recording_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recording.{
///   type RecordedResponse, BlockingResponse, Chunk, StreamingResponse,
/// }
///
/// pub fn blocking() -> RecordedResponse {
///   BlockingResponse(
///     status: 200,
///     headers: [#("Content-Type", "application/json")],
///     body: <<"{\"users\": []}">>,
///   )
/// }
///
/// pub fn streaming() -> RecordedResponse {
///   StreamingResponse(
///     status: 200,
///     headers: [#("Content-Type", "text/event-stream")],
///     chunks: [
///       Chunk(data: <<"chunk1":utf8>>, delay_ms: 100),
///       Chunk(data: <<"chunk2":utf8>>, delay_ms: 100),
///     ],
///   )
/// }
/// ```
pub type RecordedResponse {
  /// A complete response returned in one operation.
  BlockingResponse(
    status: Int,
    headers: List(#(String, String)),
    body: BitArray,
  )
  /// A response whose chunks play back with their recorded timing.
  StreamingResponse(
    status: Int,
    headers: List(#(String, String)),
    chunks: List(Chunk),
  )
}

/// A streaming chunk with timing information
///
/// Represents a single chunk of data from a streaming HTTP response, along with
/// the delay (in milliseconds) since the previous chunk. Playback uses this
/// timing to recreate the original streaming behavior: each chunk comes
/// `delay_ms` after the previous chunk came. The timeout of the request
/// limits each wait, as in a live stream. A delay longer than the timeout
/// ends the stream with a `TimedOut` failure.
///
/// ## Fields
///
/// - `data`: The chunk data as a `BitArray`
/// - `delay_ms`: Milliseconds from the arrival of the previous chunk to the
///   arrival of this chunk. Record mode saves 0 for the first chunk. In
///   playback, the delay of the first chunk counts from the start of the
///   stream.
///
/// ## Examples
///
/// ### Describe a chunk <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recording_chunk.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recording.{type Chunk, Chunk}
///
/// pub fn greeting_chunk() -> Chunk {
///   Chunk(
///     data: <<"Hello, ":utf8>>,
///     // 50ms delay before this chunk
///     delay_ms: 50,
///   )
/// }
/// ```
pub type Chunk {
  /// The bytes to deliver and the delay since the previous event in milliseconds.
  Chunk(data: BitArray, delay_ms: Int)
}

/// A complete recording entry (request + response pair)
///
/// Represents a single recorded HTTP interaction: one request and its corresponding
/// response. Multiple `Recording` values are stored together in a `RecordingFile`.
///
/// ## Fields
///
/// - `request`: The recorded HTTP request
/// - `response`: The recorded HTTP response (blocking or streaming)
///
/// ## Examples
///
/// ### Pair a request with a response <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recording_recording.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recording.{
///   type RecordedRequest, type RecordedResponse, type Recording, Recording,
/// }
///
/// pub fn pair(
///   recorded_request: RecordedRequest,
///   recorded_response: RecordedResponse,
/// ) -> Recording {
///   Recording(request: recorded_request, response: recorded_response)
/// }
/// ```
pub type Recording {
  /// One request paired with its recorded response.
  Recording(request: RecordedRequest, response: RecordedResponse)
}

/// Recording file format (versioned container)
///
/// The top-level structure for storing multiple recordings in a JSON file.
/// Includes a version field for future format compatibility and a list of
/// recording entries.
///
/// ## Fields
///
/// - `version`: Format version string (currently "1.0")
/// - `entries`: List of recording entries (request/response pairs)
///
/// ## Examples
///
/// ### Build a recording file <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recording_file.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recording.{
///   type Recording, type RecordingFile, RecordingFile,
/// }
///
/// pub fn file_of(entries: List(Recording)) -> RecordingFile {
///   RecordingFile(version: "1.0", entries: entries)
/// }
/// ```
///
/// ## Notes
///
/// - Version field allows future format changes while maintaining backward compatibility
/// - This type is primarily used internally by `encode_recording_file` and `parse_recording_file`
pub type RecordingFile {
  /// The collection of exchanges stored together in one file.
  RecordingFile(version: String, entries: List(Recording))
}

// ============================================================================
// JSON Encoders
// ============================================================================

/// Encode a `RecordingFile` to JSON
///
/// Converts an in-memory `RecordingFile` value into a `json.Json` tree that can
/// be rendered to a string and written to disk. This function handles the JSON
/// encoding of all nested types (requests, responses, chunks, etc.).
///
/// ## Parameters
///
/// - `file`: The recording file to encode
///
/// ## Returns
///
/// A `json.Json` value representing the recording file structure, ready to be
/// serialized with `json.to_string()`.
///
/// ## Examples
///
/// ### Encode a recording file <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recording_encode.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recording.{
///   type Recording, RecordingFile, encode_recording_file,
/// }
/// import gleam/json.{to_string}
///
/// pub fn to_json_string(entries: List(Recording)) -> String {
///   let file = RecordingFile(version: "1.0", entries: entries)
///   let json_value = encode_recording_file(file)
///   // Now write the string to disk
///   to_string(json_value)
/// }
/// ```
///
/// ## Notes
///
/// - Most callers should use `storage.save_recordings()` instead of calling this directly
/// - This function is used internally by the storage module
/// - The JSON format includes a version field for future compatibility
pub fn encode_recording_file(file: RecordingFile) -> Json {
  let entries_json = list.map(file.entries, encode_recording)
  object([
    #("version", json.string(file.version)),
    #("entries", array(from: entries_json, of: identity_json)),
  ])
}

// ============================================================================
// JSON Decoders
// ============================================================================

/// Decode a JSON string into a `RecordingFile`
///
/// Parses a JSON string and decodes it into a `RecordingFile` value. This is
/// the inverse of `encode_recording_file()` and is used by the storage module
/// when loading recordings from disk.
///
/// ## Parameters
///
/// - `json_string`: The JSON string to decode (typically read from a file)
///
/// ## Returns
///
/// - `Ok(RecordingFile)`: Successfully decoded recording file
/// - `Error(json.DecodeError)` with the original decoding failure
///
/// ## Examples
///
/// ### Decode a recording file <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recording_decode.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recording.{format_json_error, parse_recording_file}
/// import gleam/int.{to_string}
/// import gleam/list.{length}
/// import gleam/result.{map_error, try}
/// import gleam/string.{inspect}
/// import simplifile.{read}
///
/// pub fn count_entries(path: String) -> Result(String, String) {
///   // Read JSON from one recording file
///   use json_content <- try(read(path) |> map_error(inspect))
///
///   // Decode it to a RecordingFile (each file holds one entry)
///   case parse_recording_file(json_content) {
///     Ok(file) ->
///       Ok("Loaded " <> to_string(length(file.entries)) <> " recording(s)")
///     Error(reason) -> Error("Failed to decode: " <> format_json_error(reason))
///   }
/// }
/// ```
///
/// ## Notes
///
/// - Most callers should use `storage.load_recordings()` instead of calling this directly
/// - This function is used internally by the storage module
/// - Error messages include field paths to help identify decoding issues
/// - Handles both blocking and streaming response formats
pub fn parse_recording_file(
  json_string: String,
) -> Result(RecordingFile, json.DecodeError) {
  parse(json_string, decode_recording_file_decoder())
}

/// Format the first invalid field for display while the parser returns every error.
///
/// ## Example
///
/// ### Keep the json.DecodeError cause <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_json_error_to_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{Invalid}
/// import dream_http_client/recording.{format_json_error, json_error_to_error}
/// import gleam/json.{UnexpectedEndOfInput}
///
/// pub fn check_json_error_to_error() -> Bool {
///   let cause = UnexpectedEndOfInput
///   json_error_to_error(cause) == Invalid(format_json_error(cause), cause)
/// }
/// ```
pub fn format_json_error(error: json.DecodeError) -> String {
  case error {
    UnexpectedEndOfInput -> "Unexpected end of JSON input"
    UnexpectedByte(message) -> "Unexpected byte: " <> message
    UnexpectedSequence(message) -> "Unexpected sequence: " <> message
    UnableToDecode(errors) -> format_decode_errors(errors)
  }
}

/// Classify invalid recording input without flattening the decoder’s field errors.
///
/// ## Example
///
/// ### Keep the json.DecodeError cause <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_json_error_to_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{Invalid}
/// import dream_http_client/recording.{format_json_error, json_error_to_error}
/// import gleam/json.{UnexpectedEndOfInput}
///
/// pub fn check_json_error_to_error() -> Bool {
///   let cause = UnexpectedEndOfInput
///   json_error_to_error(cause) == Invalid(format_json_error(cause), cause)
/// }
/// ```
pub fn json_error_to_error(
  cause: json.DecodeError,
) -> dream_errors.Error(json.DecodeError) {
  Invalid(format_json_error(cause), cause)
}

fn identity_json(value: Json) -> Json {
  value
}

fn encode_recording(recording: Recording) -> Json {
  object([
    #("request", encode_recorded_request(recording.request)),
    #("response", encode_recorded_response(recording.response)),
  ])
}

fn encode_recorded_request(recorded_request: RecordedRequest) -> Json {
  let port_json = encode_port(recorded_request)
  let query_json = case recorded_request.query {
    Some(q) -> json.string(q)
    None -> null()
  }
  object(append(
    [
      #("method", encode_method(recorded_request.method)),
      #("scheme", encode_scheme(recorded_request.scheme)),
      #("host", json.string(recorded_request.host)),
      #("port", port_json),
      #("path", json.string(recorded_request.path)),
      #("query", query_json),
      #("headers", encode_headers(recorded_request.headers)),
    ],
    serialize_body_fields(recorded_request.body),
  ))
}

fn encode_recorded_response(resp: RecordedResponse) -> Json {
  case resp {
    BlockingResponse(status, headers, body) ->
      object(append(
        [
          #("mode", json.string("blocking")),
          #("status", json.int(status)),
          #("headers", encode_headers(headers)),
        ],
        serialize_body_fields(body),
      ))
    StreamingResponse(status, headers, chunks) -> {
      let chunks_json = list.map(chunks, encode_chunk)
      object([
        #("mode", json.string("streaming")),
        #("status", json.int(status)),
        #("headers", encode_headers(headers)),
        #("chunks", array(from: chunks_json, of: identity_json)),
      ])
    }
  }
}

/// Encode a request or response body for JSON storage.
///
/// JSON strings can only carry UTF-8, but a body can be any bytes:
/// S3 objects, PDFs, images. A body that is valid UTF-8 is stored as text,
/// so fixtures stay easy to read. Any other body is base64-encoded and
/// tagged with `"body_encoding": "base64"`, so the decoder restores the
/// exact bytes.
fn serialize_body_fields(body: BitArray) -> List(#(String, Json)) {
  case to_string(body) {
    Ok(text) -> [#("body", json.string(text))]
    Error(Nil) -> [
      #("body", json.string(base64_encode(body, True))),
      #("body_encoding", json.string("base64")),
    ]
  }
}

fn encode_chunk(chunk: Chunk) -> Json {
  // Chunk data is a BitArray and may hold raw binary. UTF-8 chunks are
  // stored verbatim (keeps SSE fixtures human-readable); binary chunks
  // are base64-encoded and tagged with `"data_encoding": "base64"` —
  // never silently replaced with a placeholder.
  case to_string(chunk.data) {
    Ok(string_value) ->
      object([
        #("data", json.string(string_value)),
        #("delay_ms", json.int(chunk.delay_ms)),
      ])
    Error(Nil) ->
      object([
        #("data", json.string(base64_encode(chunk.data, True))),
        #("data_encoding", json.string("base64")),
        #("delay_ms", json.int(chunk.delay_ms)),
      ])
  }
}

fn encode_headers(headers: List(#(String, String))) -> Json {
  let header_arrays = list.map(headers, encode_header_pair)
  array(from: header_arrays, of: identity_json)
}

fn encode_header_pair(header: #(String, String)) -> Json {
  array(from: [json.string(header.0), json.string(header.1)], of: identity_json)
}

fn encode_method(method: Method) -> Json {
  let method_str = format_method(method)
  json.string(method_str)
}

fn encode_scheme(scheme: Scheme) -> Json {
  let scheme_str = case scheme {
    Http -> "http"
    Https -> "https"
  }
  json.string(scheme_str)
}

fn decode_recording_file_decoder() -> Decoder(RecordingFile) {
  use version <- field("version", decode.string)
  use entries <- field("entries", decode.list(decode_recording_decoder()))
  success(RecordingFile(version: version, entries: entries))
}

// decode.run gives at least one error. The message names the first one.
fn format_decode_errors(errors: List(decode.DecodeError)) -> String {
  errors
  |> take(1)
  |> list.map(format_single_decode_error)
  |> concat
}

fn format_single_decode_error(error: decode.DecodeError) -> String {
  let decode.DecodeError(expected, found, path) = error
  let field_path = join(path, ".")
  "Expected " <> expected <> ", found " <> found <> " at " <> field_path
}

fn decode_recording_decoder() -> Decoder(Recording) {
  use request <- field("request", decode_recorded_request_decoder())
  use response <- field("response", decode_recorded_response_decoder())
  success(Recording(request: request, response: response))
}

fn decode_recorded_request_decoder() -> Decoder(RecordedRequest) {
  use method_str <- field("method", decode.string)
  use scheme_str <- field("scheme", decode.string)
  use host <- field("host", decode.string)
  use port <- field("port", optional(decode.int))
  use path <- field("path", decode.string)
  use query <- field("query", optional(decode.string))
  use headers <- field("headers", decode.list(decode_header_pair_decoder()))
  use stored_body <- field("body", decode.string)
  use body_encoding <- optional_field("body_encoding", "utf8", decode.string)
  let body = parse_stored_body(stored_body, body_encoding)

  // Parse method and scheme
  // Method: Use Other() for unknown methods (preserves original value)
  // Older recordings with an unknown scheme fall back to HTTP with a warning.
  let method = get_recorded_method(method_str)

  case parse_scheme_string(scheme_str) {
    Ok(scheme) ->
      success(RecordedRequest(
        method: method,
        scheme: scheme,
        host: host,
        port: port,
        path: path,
        query: query,
        headers: headers,
        body: body,
      ))
    Error(parse_error) -> {
      // Invalid scheme in recording - fall back to http and log the error so
      // it is visible when inspecting corrupted recording files.
      print_warning(
        "Unknown scheme in recording; defaulting to http: " <> parse_error,
      )
      success(RecordedRequest(
        method: method,
        scheme: Http,
        host: host,
        port: port,
        path: path,
        query: query,
        headers: headers,
        body: body,
      ))
    }
  }
}

fn decode_recorded_response_decoder() -> Decoder(RecordedResponse) {
  use mode <- field("mode", decode.string)
  use status <- field("status", decode.int)
  use headers <- field("headers", decode.list(decode_header_pair_decoder()))

  decode_response_body(mode, status, headers)
}

fn decode_blocking_response_decoder(
  status: Int,
  headers: List(#(String, String)),
) -> Decoder(RecordedResponse) {
  use stored_body <- field("body", decode.string)
  use body_encoding <- optional_field("body_encoding", "utf8", decode.string)
  success(BlockingResponse(
    status: status,
    headers: headers,
    body: parse_stored_body(stored_body, body_encoding),
  ))
}

/// Restore a stored request or response body to its original bytes. A body tagged
/// `"base64"` decodes to the exact recorded bytes. Any other body
/// (including fixtures written before the tag existed) is UTF-8 text. A
/// base64 body that cannot be decoded is an error in the fixture: the
/// stored text is used, and the error is logged.
fn parse_stored_body(stored: String, encoding: String) -> BitArray {
  case encoding {
    "base64" -> parse_base64(stored, "body")
    _ -> from_string(stored)
  }
}

fn decode_streaming_response_decoder(
  status: Int,
  headers: List(#(String, String)),
) -> Decoder(RecordedResponse) {
  use chunks <- field("chunks", decode.list(decode_chunk_decoder()))
  success(StreamingResponse(status: status, headers: headers, chunks: chunks))
}

fn decode_chunk_decoder() -> Decoder(Chunk) {
  use data_str <- field("data", decode.string)
  use data_encoding <- optional_field("data_encoding", "utf8", decode.string)
  use delay_ms <- field("delay_ms", decode.int)
  let data = case data_encoding {
    "base64" -> parse_base64(data_str, "chunk")
    _ -> from_string(data_str)
  }
  success(Chunk(data: data, delay_ms: delay_ms))
}

fn decode_header_pair_decoder() -> Decoder(#(String, String)) {
  at([0], decode.string)
  |> then(build_header_value_decoder)
}

fn build_header_value_decoder(name: String) -> Decoder(#(String, String)) {
  at([1], decode.string)
  |> decode.map(create_header_pair(_, name))
}

fn parse_method_string(method_str: String) -> Result(Method, String) {
  case lowercase(method_str) {
    "get" -> Ok(Get)
    "post" -> Ok(Post)
    "put" -> Ok(Put)
    "delete" -> Ok(Delete)
    "patch" -> Ok(Patch)
    "head" -> Ok(Head)
    "options" -> Ok(Options)
    "trace" -> Ok(Trace)
    "connect" -> Ok(Connect)
    _ -> Ok(Other(method_str))
  }
}

fn parse_scheme_string(scheme_str: String) -> Result(Scheme, String) {
  case scheme_str {
    "http" -> Ok(Http)
    "https" -> Ok(Https)
    _ -> Error("Unknown scheme: " <> scheme_str)
  }
}

fn parse_base64(text: String, field: String) -> BitArray {
  case base64_decode(text) {
    Ok(bytes) -> bytes
    Error(Nil) -> {
      print_warning(
        "Recording "
        <> field
        <> " tagged base64 failed to decode; using raw value",
      )
      from_string(text)
    }
  }
}

fn create_header_pair(value: String, name: String) -> #(String, String) {
  #(name, value)
}

fn encode_port(recorded_request: RecordedRequest) -> Json {
  case recorded_request.port {
    Some(p) -> json.int(p)
    None -> null()
  }
}

fn format_method(method: Method) -> String {
  case method {
    Get -> "GET"
    Post -> "POST"
    Put -> "PUT"
    Delete -> "DELETE"
    Patch -> "PATCH"
    Head -> "HEAD"
    Options -> "OPTIONS"
    Trace -> "TRACE"
    Connect -> "CONNECT"
    Other(s) -> uppercase(s)
  }
}

fn get_recorded_method(method_str: String) -> Method {
  case parse_method_string(method_str) {
    Ok(parsed_method) -> parsed_method
    Error(parse_error) -> {
      // Preserve the original method string but log the parse error so it is
      // not silently discarded.
      print_warning("Failed to parse HTTP method in recording: " <> parse_error)
      Other(method_str)
    }
  }
}

fn decode_response_body(
  mode: String,
  status: Int,
  headers: List(#(String, String)),
) -> Decoder(RecordedResponse) {
  case mode {
    "blocking" -> decode_blocking_response_decoder(status, headers)
    "streaming" -> decode_streaming_response_decoder(status, headers)
    _ -> decode_blocking_response_decoder(status, headers)
  }
}
