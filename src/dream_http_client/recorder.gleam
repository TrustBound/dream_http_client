//// Recorder process and state management
////
//// Manages HTTP request/response recordings using a process to store state.
//// Supports recording, playback, and passthrough modes.

import dream_errors.{Conflict, Failed, Invalid, Timeout}
import dream_http_client/internal.{print_warning}
import dream_http_client/matching.{type MatchKey, get_request_key}
import dream_http_client/recording.{
  type RecordedRequest, type RecordedResponse, type Recording, BlockingResponse,
  RecordedRequest, Recording,
}
import dream_http_client/storage.{
  type StorageError, FileDeleteFailed, format_storage_error,
  load_recording_files, save_recording_immediately,
}
import gleam/bit_array.{base64_encode, byte_size, from_string}
import gleam/dict.{type Dict, delete, get, insert, values}
import gleam/erlang/process.{type Subject, new_subject, receive, send}
import gleam/http.{method_to_string, scheme_to_string}
import gleam/int
import gleam/list.{
  all, any, append, drop, filter, flat_map, flatten, fold, length, map, sort,
  take, try_each, unique,
}
import gleam/option.{type Option, None, Some}
import gleam/order.{type Order, break_tie}
import gleam/otp/actor.{
  type Next, type StartError, type Started, continue, on_message,
}
import gleam/result
import gleam/string.{contains, inspect, join, split}
import simplifile.{Enoent, delete as delete_file}

/// Opaque recorder handle for managing HTTP request/response recordings
///
/// A `Recorder` is a handle to an OTP actor process that manages recording state.
/// Multiple HTTP requests can share the same recorder by passing the same handle.
/// The recorder handles saving recordings to disk, loading them for playback,
/// and matching requests to recorded responses.
///
/// ## Thread Safety
///
/// Recorders are safe to use concurrently - multiple requests can use the same
/// recorder handle simultaneously. The internal actor processes messages sequentially.
///
/// ## Lifecycle
///
/// 1. Build with `recorder.new() |> ... |> start()`
/// 2. Attach to requests with `client.recorder(rec)`
/// 3. Optionally cleanup with `recorder.stop(rec)` (recordings already saved)
///
/// ## Examples
///
/// ### Record and stop <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_record_and_stop.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{host, path, port, scheme, send}
/// import dream_http_client/recorder.{
///   Record, directory, format_recorder_error, mode, start, stop,
/// }
/// import gleam/http.{Http}
/// import gleam/result.{map_error, try}
/// import gleam/string.{inspect}
///
/// pub fn record_and_stop(mocks_directory: String) -> Result(Nil, String) {
///   // Record mode
///   use rec <- try(
///     recorder.new()
///     |> directory(mocks_directory)
///     |> mode(Record)
///     |> start()
///     |> map_error(format_recorder_error),
///   )
///
///   // Use the recorder with requests
///   use _response <- try(
///     client.new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/text")
///     |> client.recorder(rec)
///     |> send()
///     |> map_error(inspect),
///   )
///
///   // Cleanup (optional: the recordings are already saved)
///   stop(rec) |> map_error(format_recorder_error)
/// }
/// ```
pub opaque type Recorder {
  Recorder(subject: Subject(RecorderMessage))
}

/// A request transformer applied before keying and persistence.
///
/// A transformer is a pure function `RecordedRequest -> RecordedRequest` that
/// runs in two places:
///
/// - Before computing the match key (so matching uses the transformed request)
/// - Before persisting recordings to disk (so secrets can be removed)
///
/// This is how you implement “scrub secrets and still match”: normalize the
/// request (remove auth headers, drop query params, normalize paths, etc.),
/// then choose a key that matches on the remaining stable fields.
///
/// ## Example (drop Authorization header)
///
/// ### Drop the Authorization header <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_request_transformer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{
///   type RecorderBuilder, Record, directory, mode, new, set_request_transformer,
/// }
/// import dream_http_client/recording.{type RecordedRequest, RecordedRequest}
/// import gleam/list.{filter}
///
/// pub fn drop_auth_header(request: RecordedRequest) -> RecordedRequest {
///   let headers =
///     request.headers
///     |> filter(fn(header) { header.0 != "Authorization" })
///   RecordedRequest(..request, headers: headers)
/// }
///
/// pub fn scrubbing_builder() -> RecorderBuilder {
///   new()
///   |> mode(Record)
///   |> directory("mocks")
///   |> set_request_transformer(drop_auth_header)
/// }
/// ```
pub type RequestTransformer =
  fn(RecordedRequest) -> RecordedRequest

/// A response transformer applied before persistence in Record mode.
///
/// This hook is for scrubbing secrets out of recorded responses (set-cookie,
/// authorization echoes, PII, etc.) before they are written to disk.
///
/// **Order of operations in Record mode:**
///
/// 1. The request transformer runs (request normalization + request scrubbing)
/// 2. The key is computed from the transformed request
/// 3. The response transformer runs (response scrubbing)
/// 4. The scrubbed recording is stored in memory and persisted to disk
///
/// Note: this transformer runs **only in Record mode**. Playback returns
/// whatever is in the saved fixtures.
pub type ResponseTransformer =
  fn(RecordedRequest, RecordedResponse) -> RecordedResponse

/// What a recorder does with each request.
///
/// - `Record`: sends the request to the network, and saves the request and
///   its response to a file.
/// - `Playback`: answers the request from a recording, and sends nothing.
/// - `Passthrough`: sends the request to the network, and saves nothing.
///
/// Set it with `mode()`. For a mode in a text, for example from an
/// environment variable, use `parse_mode()`.
///
/// ### Build a playback recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_builder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{
///   type RecorderBuilder, Playback, directory, mode, new,
/// }
///
/// pub fn playback_builder() -> RecorderBuilder {
///   new()
///   |> directory("mocks/api")
///   |> mode(Playback)
/// }
/// ```
pub type Mode {
  /// Send requests to the server and save responses for later playback.
  Record
  /// Serve matching recordings without contacting the server.
  Playback
  /// Send requests without reading or writing recordings.
  Passthrough
}

/// Builder for configuring and starting a recorder.
///
/// Recorder configuration uses a builder so options can evolve without adding a
/// combinatorial set of `start_with_*` functions.
///
/// ## Fields
///
/// - `mode`: `Record`, `Playback` or `Passthrough`, as set by `mode()`.
///   The default is `Passthrough`.
/// - `directory`: the recordings directory. It is `None` until `directory()`
///   is called.
/// - `key`: the `MatchKey` that matches requests to recordings. The default
///   uses the method and the URL, as set by `key()`.
/// - `set_request_transformer`: changes each request before the key is computed
///   and before it is stored, as set by `set_request_transformer()`. The default
///   returns the request unchanged.
/// - `set_response_transformer`: changes each response before it is stored in
///   Record mode, as set by `set_response_transformer()`. The default returns the
///   response unchanged.
///
/// ### Build a playback recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_builder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{
///   type RecorderBuilder, Playback, directory, mode, new,
/// }
///
/// pub fn playback_builder() -> RecorderBuilder {
///   new()
///   |> directory("mocks/api")
///   |> mode(Playback)
/// }
/// ```
pub type RecorderBuilder {
  /// The mode, directory and transformations to use when the recorder starts.
  RecorderBuilder(
    mode: Mode,
    directory: Option(String),
    key: MatchKey,
    request_transformer: RequestTransformer,
    response_transformer: ResponseTransformer,
  )
}

/// Recorder process state
type RecorderState {
  RecorderState(
    mode: Mode,
    directory: String,
    key: MatchKey,
    request_transformer: RequestTransformer,
    response_transformer: ResponseTransformer,
    recordings: Dict(String, List(Recording)),
    // Playback mode: every recording with the path of its file, after the
    // request transformer. A miss looks here for the nearest recordings.
    files: List(#(String, Recording)),
    // Record mode: the files that were in the directory at start, by key.
    // The first recording of a key in this run removes them.
    earlier_files: Dict(String, List(String)),
  )
}

/// A recorder failure. Storage and actor errors retain their original causes.
pub type RecorderError {
  /// The mode was not record, playback or passthrough.
  UnknownMode(text: String)
  /// Recording and playback need a directory.
  MissingDirectory
  /// The recorder process could not start.
  StartFailed(reason: StartError)
  /// Reading the playback fixtures failed.
  PlaybackLoadFailed(reason: StorageError)
  /// Reading earlier recording filenames failed.
  RecordLoadFailed(reason: StorageError)
  /// Updating a recording failed.
  SaveFailed(reason: StorageError)
  /// No reply was received while persisting a recording.
  SaveTimedOut
  /// No reply was received while stopping the recorder.
  StopTimedOut
  /// Several recordings had the same key and incompatible responses.
  AmbiguousRecordings(key: String, count: Int)
}

type RecorderMessage {
  AddRecording(
    recording: Recording,
    reply_to: Subject(Result(Nil, RecorderError)),
  )
  FindRecording(
    request: RecordedRequest,
    reply_to: Subject(Result(Option(Recording), RecorderError)),
  )
  ExplainMiss(request: RecordedRequest, reply_to: Subject(Option(PlaybackMiss)))
  GetRecordings(reply_to: Subject(List(Recording)))
  CheckMode(reply_to: Subject(Mode))
  TransformResponse(
    request: RecordedRequest,
    response: RecordedResponse,
    reply_to: Subject(RecordedResponse),
  )
  Stop(reply_to: Subject(Result(Nil, RecorderError)))
}

/// A part of a request that a playback miss compares with a recording.
///
/// - `Origin` — the scheme, the host and the port, for example
///   `http://localhost:19801`.
/// - `Query` — the query string, without the `?`.
/// - `Header(name)` — the values of one header, joined with `", "`.
/// - `Body` — the body: its text when it is UTF-8, otherwise `base64:`
///   and the base64 form.
pub type RequestPart {
  /// Compare the scheme, host and port together.
  Origin
  /// Compare the query strings of the requests.
  Query
  /// Compare the values of this named request header.
  Header(name: String)
  /// Compare the bytes sent in the two requests.
  Body
}

/// One part that differs between a recording and the request that no
/// recording matches. `recorded` is the value in the recording and
/// `requested` is the value in the request, both after the request
/// transformer. `None` is a part that is not there: no query, no such
/// header, or an empty body.
pub type Difference {
  /// The part used by the match key and the two values that differed.
  Difference(
    part: RequestPart,
    recorded: Option(String),
    requested: Option(String),
  )
}

/// A recording near a request that no recording matches: the path of its
/// file and the parts that differ, in the order origin, query, headers by
/// name, body.
pub type NearestRecording {
  /// A candidate file with the same method and path and its key differences.
  NearestRecording(path: String, differences: List(Difference))
}

/// What a playback recorder knows about a request that no recording
/// matches. The client turns it into `client.NoRecording`.
pub type PlaybackMiss {
  /// The unmatched request and the closest candidates in the playback directory.
  PlaybackMiss(
    method: String,
    url: String,
    directory: String,
    nearest: List(NearestRecording),
  )
}

/// The most recordings that a miss names.
const nearest_limit = 3

/// Create a new recorder builder with safe defaults.
///
/// Defaults:
/// - `mode`: `Passthrough`
/// - `directory`: unset
/// - `key`: `matching.get_request_key(_, method: True, url: True, headers: False, body: False)`
/// - `set_request_transformer`: identity
/// - `set_response_transformer`: identity
///
/// ## Example
///
/// ### Build a record recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_builder_steps.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/matching.{get_request_key}
/// import dream_http_client/recorder.{
///   type RecorderBuilder, Record, directory, key, mode, new,
///   set_request_transformer, set_response_transformer,
/// }
/// import dream_http_client/recording.{
///   type RecordedRequest, type RecordedResponse, BlockingResponse, RecordedRequest,
///   StreamingResponse,
/// }
///
/// pub fn drop_headers(request: RecordedRequest) -> RecordedRequest {
///   RecordedRequest(..request, headers: [])
/// }
///
/// pub fn drop_body(
///   _request: RecordedRequest,
///   response: RecordedResponse,
/// ) -> RecordedResponse {
///   case response {
///     BlockingResponse(status, headers, _body) ->
///       BlockingResponse(status: status, headers: headers, body: <<>>)
///     StreamingResponse(..) -> response
///   }
/// }
///
/// pub fn record_builder(mocks_directory: String) -> RecorderBuilder {
///   new()
///   |> directory(mocks_directory)
///   |> mode(Record)
///   |> key(get_request_key(
///     _,
///     method: True,
///     url: True,
///     headers: False,
///     body: False,
///   ))
///   |> set_request_transformer(drop_headers)
///   |> set_response_transformer(drop_body)
/// }
/// ```
pub fn new() -> RecorderBuilder {
  RecorderBuilder(
    mode: Passthrough,
    directory: None,
    key: get_request_key(
      _,
      method: True,
      url: True,
      headers: False,
      body: False,
    ),
    request_transformer: copy_request,
    response_transformer: copy_response,
  )
}

/// Set the recording directory used by `Record` and `Playback` modes.
///
/// The directory is **required** for `Record` and `Playback` (validated in
/// `start()`), and ignored for `Passthrough`.
///
/// ## Example
///
/// ### Build a record recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_builder_steps.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/matching.{get_request_key}
/// import dream_http_client/recorder.{
///   type RecorderBuilder, Record, directory, key, mode, new,
///   set_request_transformer, set_response_transformer,
/// }
/// import dream_http_client/recording.{
///   type RecordedRequest, type RecordedResponse, BlockingResponse, RecordedRequest,
///   StreamingResponse,
/// }
///
/// pub fn drop_headers(request: RecordedRequest) -> RecordedRequest {
///   RecordedRequest(..request, headers: [])
/// }
///
/// pub fn drop_body(
///   _request: RecordedRequest,
///   response: RecordedResponse,
/// ) -> RecordedResponse {
///   case response {
///     BlockingResponse(status, headers, _body) ->
///       BlockingResponse(status: status, headers: headers, body: <<>>)
///     StreamingResponse(..) -> response
///   }
/// }
///
/// pub fn record_builder(mocks_directory: String) -> RecorderBuilder {
///   new()
///   |> directory(mocks_directory)
///   |> mode(Record)
///   |> key(get_request_key(
///     _,
///     method: True,
///     url: True,
///     headers: False,
///     body: False,
///   ))
///   |> set_request_transformer(drop_headers)
///   |> set_response_transformer(drop_body)
/// }
/// ```
pub fn directory(
  builder: RecorderBuilder,
  directory: String,
) -> RecorderBuilder {
  RecorderBuilder(..builder, directory: Some(directory))
}

/// Set the recorder mode: `Record`, `Playback` or `Passthrough`.
///
/// For a mode in a text, use `parse_mode()` first.
///
/// ## Example
///
/// ### Build a record recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_builder_steps.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/matching.{get_request_key}
/// import dream_http_client/recorder.{
///   type RecorderBuilder, Record, directory, key, mode, new,
///   set_request_transformer, set_response_transformer,
/// }
/// import dream_http_client/recording.{
///   type RecordedRequest, type RecordedResponse, BlockingResponse, RecordedRequest,
///   StreamingResponse,
/// }
///
/// pub fn drop_headers(request: RecordedRequest) -> RecordedRequest {
///   RecordedRequest(..request, headers: [])
/// }
///
/// pub fn drop_body(
///   _request: RecordedRequest,
///   response: RecordedResponse,
/// ) -> RecordedResponse {
///   case response {
///     BlockingResponse(status, headers, _body) ->
///       BlockingResponse(status: status, headers: headers, body: <<>>)
///     StreamingResponse(..) -> response
///   }
/// }
///
/// pub fn record_builder(mocks_directory: String) -> RecorderBuilder {
///   new()
///   |> directory(mocks_directory)
///   |> mode(Record)
///   |> key(get_request_key(
///     _,
///     method: True,
///     url: True,
///     headers: False,
///     body: False,
///   ))
///   |> set_request_transformer(drop_headers)
///   |> set_response_transformer(drop_body)
/// }
/// ```
pub fn mode(builder: RecorderBuilder, mode: Mode) -> RecorderBuilder {
  RecorderBuilder(..builder, mode: mode)
}

/// Read a mode from a text, for example from an environment variable or a
/// command line.
///
/// The texts are `"record"`, `"playback"` and `"passthrough"`. They are
/// case-sensitive. Any other text gives
/// `Error(UnknownMode(text))`.
///
/// ### Start a recorder from a mode text <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_parse_mode.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{
///   type Recorder, type RecorderError, directory, mode, new, parse_mode, start,
/// }
/// import gleam/result.{try}
///
/// pub fn start_from_text(
///   mode_text: String,
///   mocks_directory: String,
/// ) -> Result(Recorder, RecorderError) {
///   use recorder_mode <- try(parse_mode(mode_text))
///   new()
///   |> directory(mocks_directory)
///   |> mode(recorder_mode)
///   |> start()
/// }
/// ```
pub fn parse_mode(text: String) -> Result(Mode, RecorderError) {
  case text {
    "record" -> Ok(Record)
    "playback" -> Ok(Playback)
    "passthrough" -> Ok(Passthrough)
    _ -> Error(UnknownMode(text))
  }
}

/// Set the match key function.
///
/// The key function determines how requests are grouped for playback lookup.
/// Keys should be stable and should generally **not** include secrets.
///
/// The key also names the recording file, so a record run that records a
/// key again replaces the file of that key. If two files in the directory
/// hold different recordings with the same key (for example, a file written
/// by hand), playback lookup becomes ambiguous and `find_recording()` will
/// return `Error(...)`.
///
/// ## Example
///
/// ### Build a record recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_builder_steps.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/matching.{get_request_key}
/// import dream_http_client/recorder.{
///   type RecorderBuilder, Record, directory, key, mode, new,
///   set_request_transformer, set_response_transformer,
/// }
/// import dream_http_client/recording.{
///   type RecordedRequest, type RecordedResponse, BlockingResponse, RecordedRequest,
///   StreamingResponse,
/// }
///
/// pub fn drop_headers(request: RecordedRequest) -> RecordedRequest {
///   RecordedRequest(..request, headers: [])
/// }
///
/// pub fn drop_body(
///   _request: RecordedRequest,
///   response: RecordedResponse,
/// ) -> RecordedResponse {
///   case response {
///     BlockingResponse(status, headers, _body) ->
///       BlockingResponse(status: status, headers: headers, body: <<>>)
///     StreamingResponse(..) -> response
///   }
/// }
///
/// pub fn record_builder(mocks_directory: String) -> RecorderBuilder {
///   new()
///   |> directory(mocks_directory)
///   |> mode(Record)
///   |> key(get_request_key(
///     _,
///     method: True,
///     url: True,
///     headers: False,
///     body: False,
///   ))
///   |> set_request_transformer(drop_headers)
///   |> set_response_transformer(drop_body)
/// }
/// ```
pub fn key(builder: RecorderBuilder, key: MatchKey) -> RecorderBuilder {
  RecorderBuilder(..builder, key: key)
}

/// Set the request transformer.
///
/// The transformer is applied before keying *and* before persistence, so it’s
/// the right place to normalize requests and scrub secrets.
///
/// ## Example
///
/// ### Build a record recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_builder_steps.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/matching.{get_request_key}
/// import dream_http_client/recorder.{
///   type RecorderBuilder, Record, directory, key, mode, new,
///   set_request_transformer, set_response_transformer,
/// }
/// import dream_http_client/recording.{
///   type RecordedRequest, type RecordedResponse, BlockingResponse, RecordedRequest,
///   StreamingResponse,
/// }
///
/// pub fn drop_headers(request: RecordedRequest) -> RecordedRequest {
///   RecordedRequest(..request, headers: [])
/// }
///
/// pub fn drop_body(
///   _request: RecordedRequest,
///   response: RecordedResponse,
/// ) -> RecordedResponse {
///   case response {
///     BlockingResponse(status, headers, _body) ->
///       BlockingResponse(status: status, headers: headers, body: <<>>)
///     StreamingResponse(..) -> response
///   }
/// }
///
/// pub fn record_builder(mocks_directory: String) -> RecorderBuilder {
///   new()
///   |> directory(mocks_directory)
///   |> mode(Record)
///   |> key(get_request_key(
///     _,
///     method: True,
///     url: True,
///     headers: False,
///     body: False,
///   ))
///   |> set_request_transformer(drop_headers)
///   |> set_response_transformer(drop_body)
/// }
/// ```
pub fn set_request_transformer(
  builder: RecorderBuilder,
  request_transformer: RequestTransformer,
) -> RecorderBuilder {
  RecorderBuilder(..builder, request_transformer: request_transformer)
}

/// Set the response transformer.
///
/// This transformer is applied **only in Record mode** and runs before
/// persistence so recorded fixtures can be safely committed/shared.
///
/// ## Example
///
/// ### Build a record recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_builder_steps.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/matching.{get_request_key}
/// import dream_http_client/recorder.{
///   type RecorderBuilder, Record, directory, key, mode, new,
///   set_request_transformer, set_response_transformer,
/// }
/// import dream_http_client/recording.{
///   type RecordedRequest, type RecordedResponse, BlockingResponse, RecordedRequest,
///   StreamingResponse,
/// }
///
/// pub fn drop_headers(request: RecordedRequest) -> RecordedRequest {
///   RecordedRequest(..request, headers: [])
/// }
///
/// pub fn drop_body(
///   _request: RecordedRequest,
///   response: RecordedResponse,
/// ) -> RecordedResponse {
///   case response {
///     BlockingResponse(status, headers, _body) ->
///       BlockingResponse(status: status, headers: headers, body: <<>>)
///     StreamingResponse(..) -> response
///   }
/// }
///
/// pub fn record_builder(mocks_directory: String) -> RecorderBuilder {
///   new()
///   |> directory(mocks_directory)
///   |> mode(Record)
///   |> key(get_request_key(
///     _,
///     method: True,
///     url: True,
///     headers: False,
///     body: False,
///   ))
///   |> set_request_transformer(drop_headers)
///   |> set_response_transformer(drop_body)
/// }
/// ```
pub fn set_response_transformer(
  builder: RecorderBuilder,
  response_transformer: ResponseTransformer,
) -> RecorderBuilder {
  RecorderBuilder(..builder, response_transformer: response_transformer)
}

/// Start a new recorder from a builder.
///
/// Creates an OTP actor process to manage recorder state. The recorder handles
/// saving recordings to disk (Record mode), loading them for playback (Playback mode),
/// or passing requests through unchanged (Passthrough mode).
///
/// ## Parameters
///
/// - `builder`: Recorder configuration builder
///
/// ## Returns
///
/// - `Ok(Recorder)`: Successfully started recorder
/// - `Error(RecorderError)` with the startup or storage failure
///
/// ## Examples
///
/// ### Start a playback recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_start.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{
///   type RecorderError, Playback, directory, is_record_mode, mode, new, start,
/// }
/// import gleam/result.{map}
///
/// pub fn start_playback(mocks_directory: String) -> Result(Bool, RecorderError) {
///   use rec <- map(
///     new()
///     |> directory(mocks_directory)
///     |> mode(Playback)
///     |> start(),
///   )
///   is_record_mode(rec)
/// }
/// ```
///
/// ## Notes
///
/// - In Playback mode, recordings are loaded from disk at startup
/// - In Record mode, the recorder reads the files in the directory at
///   startup. The first recording of a key in the run removes the files
///   that held that key, and writes one file with a name from the key.
///   Files of keys that the run does not record stay. A file that cannot be
///   read or decoded stops the start with an error
/// - In Record mode, a recorded call returns only when its recording is on
///   disk (the end of the stream for a stream), so there is no need to call
///   `stop()`. A failed write is the error of the call
/// - Multiple requests can share the same recorder handle safely
/// - The recorder process runs until `stop()` is called or the VM shuts down
pub fn start(builder: RecorderBuilder) -> Result(Recorder, RecorderError) {
  use directory <- result.try(find_recording_directory(
    builder.mode,
    builder.directory,
  ))
  use files <- result.try(load_initial_playback_files(builder, directory))
  use earlier_files <- result.try(load_initial_files(builder, directory))
  let initial_state =
    RecorderState(
      mode: builder.mode,
      directory: directory,
      key: builder.key,
      request_transformer: builder.request_transformer,
      response_transformer: builder.response_transformer,
      recordings: build_recordings_map(files, builder.key),
      files: files,
      earlier_files: earlier_files,
    )
  actor.new(initial_state)
  |> on_message(handle_recorder_message)
  |> actor.start
  |> result.map(create_recorder)
  |> result.map_error(StartFailed)
}

/// Add a recording to the recorder
///
/// Manually adds a recording to the recorder's in-memory state and saves it to disk
/// immediately if in Record mode. This function is typically called automatically
/// by the HTTP client when a request completes, but can be used directly for testing
/// or manual recording creation.
///
/// ## Parameters
///
/// - `recorder`: The recorder to add the recording to
/// - `rec`: The recording (request/response pair) to add
///
/// ## Behavior by Mode
///
/// - **Record mode**: Writes the recording to disk, keeps it in memory, and
///   returns `Ok(Nil)` when the file is on disk. The file replaces the files
///   that held the same key
/// - **Playback mode**: No-op, returns `Ok(Nil)` (recordings loaded from disk
///   at startup)
/// - **Passthrough mode**: No-op, returns `Ok(Nil)` (no recording
///   functionality)
///
/// ## Returns
///
/// - `Ok(Nil)`: the recording is on disk (or the mode keeps no recordings)
/// - `Error(SaveFailed(cause))` if the write failed, or `Error(SaveTimedOut)`
///   if the recorder did not answer within 5 seconds
///
/// ## Examples
///
/// ### Add a recording by hand <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_add_recording.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{
///   type RecorderError, Record, add_recording, directory, get_recordings, mode,
///   new, start,
/// }
/// import dream_http_client/recording.{BlockingResponse, RecordedRequest, Recording}
/// import gleam/http.{Get, Https}
/// import gleam/list.{length}
/// import gleam/option.{None}
/// import gleam/result.{map, try}
///
/// pub fn add_by_hand(mocks_directory: String) -> Result(Int, RecorderError) {
///   use rec <- try(
///     new()
///     |> directory(mocks_directory)
///     |> mode(Record)
///     |> start(),
///   )
///
///   // Manually add a recording
///   let manual_recording =
///     Recording(
///       request: RecordedRequest(
///         method: Get,
///         scheme: Https,
///         host: "api.example.com",
///         port: None,
///         path: "/users",
///         query: None,
///         headers: [],
///         body: <<>>,
///       ),
///       response: BlockingResponse(status: 200, headers: [], body: <<
///         "[]",
///       >>),
///     )
///   // Returns when the recording is on disk, or with the write error
///   use Nil <- map(add_recording(rec, manual_recording))
///   length(get_recordings(rec))
/// }
/// ```
///
/// ## Notes
///
/// - The recording is on disk when this function returns `Ok(Nil)`: no need
///   to call `stop()`, and a playback recorder started next finds it
/// - If the write fails, the recording is not kept in memory either, so the
///   same recording can be added again
/// - An equal recording (the same key and an equal response) is not written
///   twice
/// - A recording with the same match key and a different response replaces
///   the one before, in memory and on disk
pub fn add_recording(
  recorder: Recorder,
  rec: Recording,
) -> Result(Nil, RecorderError) {
  let Recorder(subject) = recorder
  let reply_subject = new_subject()
  send(subject, AddRecording(rec, reply_subject))

  case receive(reply_subject, 5000) {
    Ok(saved) -> saved
    Error(Nil) -> Error(SaveTimedOut)
  }
}

/// Check if recorder is in Record mode
///
/// Determines whether the recorder is configured to capture and save real HTTP
/// requests/responses. Useful for conditional logic that only applies during recording.
///
/// ## Parameters
///
/// - `recorder`: The recorder to check
///
/// ## Returns
///
/// - `True`: Recorder is in Record mode
/// - `False`: Recorder is in Playback or Passthrough mode
///
/// ## Examples
///
/// ### Check the mode <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_is_record_mode.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{
///   type RecorderError, Record, directory, is_record_mode, mode, new, start,
/// }
/// import gleam/result.{map}
///
/// pub fn recording_mode_active(
///   mocks_directory: String,
/// ) -> Result(Bool, RecorderError) {
///   use rec <- map(
///     new()
///     |> directory(mocks_directory)
///     |> mode(Record)
///     |> start(),
///   )
///   is_record_mode(rec)
/// }
/// ```
///
/// ## Notes
///
/// - Returns `False` if the recorder process doesn't respond (safe default)
/// - Timeout is 1 second - recorder should respond quickly
pub fn is_record_mode(recorder: Recorder) -> Bool {
  get_current_mode(recorder) == Ok(Record)
}

/// Apply the recorder's response transformer to a response.
///
/// ## Example
///
/// ### Scrub a response <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_transform_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{
///   type RecorderError, Record, apply_response_transformer, directory, mode, new,
///   set_response_transformer, start,
/// }
/// import dream_http_client/recording.{
///   type RecordedRequest, type RecordedResponse, BlockingResponse,
///   StreamingResponse,
/// }
/// import gleam/result.{map}
///
/// pub fn scrubbed(
///   mocks_directory: String,
///   request: RecordedRequest,
///   response: RecordedResponse,
/// ) -> Result(RecordedResponse, RecorderError) {
///   use rec <- map(
///     new()
///     |> directory(mocks_directory)
///     |> mode(Record)
///     |> set_response_transformer(drop_body)
///     |> start(),
///   )
///   apply_response_transformer(rec, request, response)
/// }
///
/// fn drop_body(
///   _request: RecordedRequest,
///   response: RecordedResponse,
/// ) -> RecordedResponse {
///   case response {
///     BlockingResponse(status, headers, _body) ->
///       BlockingResponse(status: status, headers: headers, body: <<>>)
///     StreamingResponse(..) -> response
///   }
/// }
/// ```
pub fn apply_response_transformer(
  recorder: Recorder,
  request: RecordedRequest,
  response: RecordedResponse,
) -> RecordedResponse {
  let Recorder(subject) = recorder
  let reply_subject = new_subject()
  send(subject, TransformResponse(request, response, reply_subject))

  case receive(reply_subject, 1000) {
    Ok(transformed) -> transformed
    Error(timeout_error) -> {
      print_warning(
        "Recorder did not respond to TransformResponse within 1 second: "
        <> inspect(timeout_error),
      )
      response
    }
  }
}

/// Find a matching recording for a request
///
/// Searches for a recording that matches the given request based on the recorder's
/// configured match key and request transformer. This is used internally by the HTTP client
/// during playback, but can be called directly to check if a recording exists.
///
/// ## Parameters
///
/// - `recorder`: The recorder to search in
/// - `request`: The request to find a matching recording for
///
/// ## Returns
///
/// - `Ok(Some(Recording))`: Matching recording found (unambiguous)
/// - `Ok(None)`: No matching recording found (or not in Playback mode)
/// - `Error(AmbiguousRecordings(key, count))` if the same key has different responses
///
/// ## Examples
///
/// ### Find a recording <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_find_recording.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{
///   type Recorder, type RecorderError, Playback, directory, find_recording,
///   format_recorder_error, mode, new, start,
/// }
/// import dream_http_client/recording.{type RecordedRequest, RecordedRequest}
/// import gleam/http.{Get, Http}
/// import gleam/option.{None, Some}
/// import gleam/result.{map}
///
/// pub fn look_up_text(mocks_directory: String) -> Result(String, RecorderError) {
///   use rec <- map(
///     new()
///     |> directory(mocks_directory)
///     |> mode(Playback)
///     |> start(),
///   )
///
///   let request =
///     RecordedRequest(
///       method: Get,
///       scheme: Http,
///       host: "localhost",
///       port: Some(9876),
///       path: "/text",
///       query: None,
///       headers: [],
///       body: <<>>,
///     )
///
///   describe_recording(rec, request)
/// }
///
/// fn describe_recording(rec: Recorder, request: RecordedRequest) -> String {
///   case find_recording(rec, request) {
///     Ok(Some(_recording)) -> "Found recording"
///     Ok(None) -> "No recording found"
///     Error(reason) -> "Ambiguous match: " <> format_recorder_error(reason)
///   }
/// }
/// ```
///
/// ## Notes
///
/// - Only works in Playback mode (returns `None` in other modes)
/// - When it returns `None` in Playback mode, the client does not send the
///   request: `send` and the stream functions fail with
///   `client.NoRecording(method, url, directory, nearest)`. In Record and Passthrough mode the
///   client sends the request to the network.
/// - Matching uses the recorder's configured key + request transformer
/// - Returns `None` if recorder doesn't respond (safe default)
/// - Timeout is 1 second - recorder should respond quickly
pub fn find_recording(
  recorder: Recorder,
  request: RecordedRequest,
) -> Result(Option(Recording), RecorderError) {
  let Recorder(subject) = recorder
  let reply_subject = new_subject()
  send(subject, FindRecording(request, reply_subject))

  case receive(reply_subject, 1000) {
    Ok(result) -> result
    Error(timeout_error) -> {
      // Process timeout (1 second) - recorder is not responding. Log the
      // timeout and return None as a safe default.
      print_warning(
        "Recorder did not respond to FindRecording within 1 second: "
        <> inspect(timeout_error),
      )
      Ok(None)
    }
  }
}

/// Get all recordings from the recorder
///
/// Retrieves all recordings currently stored in the recorder's in-memory state.
/// In Playback mode, this returns all recordings loaded from disk at startup.
/// In Record mode, this returns all recordings captured so far (including unsaved ones).
///
/// ## Parameters
///
/// - `recorder`: The recorder to get recordings from
///
/// ## Returns
///
/// - `List(Recording)`: All recordings in the recorder (empty list if none or error)
///
/// ## Examples
///
/// ### Read the captured recordings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_get_recordings.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/client.{host, path, port, scheme, send}
/// import dream_http_client/recorder.{
///   Record, directory, format_recorder_error, get_recordings, mode, start,
/// }
/// import gleam/http.{Http}
/// import gleam/int.{to_string}
/// import gleam/list.{length}
/// import gleam/result.{map, map_error, try}
/// import gleam/string.{inspect}
///
/// pub fn count_captured(mocks_directory: String) -> Result(String, String) {
///   use rec <- try(
///     recorder.new()
///     |> directory(mocks_directory)
///     |> mode(Record)
///     |> start()
///     |> map_error(format_recorder_error),
///   )
///
///   use _response <- map(
///     client.new()
///     |> scheme(Http)
///     |> host("localhost")
///     |> port(9876)
///     |> path("/text")
///     |> client.recorder(rec)
///     |> send()
///     |> map_error(inspect),
///   )
///
///   let recordings = get_recordings(rec)
///   "Captured " <> to_string(length(recordings)) <> " recordings"
/// }
/// ```
///
/// ## Notes
///
/// - Returns empty list if recorder doesn't respond (safe default)
/// - In Record mode, every recording in the list is on disk
/// - Timeout is 1 second - recorder should respond quickly
pub fn get_recordings(recorder: Recorder) -> List(Recording) {
  let Recorder(subject) = recorder
  let reply_subject = new_subject()
  send(subject, GetRecordings(reply_subject))

  case receive(reply_subject, 1000) {
    Ok(recordings) -> recordings
    Error(timeout_error) -> {
      // Process timeout (1 second) - recorder is not responding. Log the
      // timeout and return an empty list as a safe default.
      print_warning(
        "Recorder did not respond to GetRecordings within 1 second: "
        <> inspect(timeout_error),
      )
      []
    }
  }
}

/// Stop the recorder and cleanup
///
/// Stops the recorder's OTP actor process and releases resources. In Record mode,
/// recordings are already saved to disk immediately when captured, so this function
/// only performs cleanup. Calling `stop()` is optional but recommended for proper
/// resource management.
///
/// ## Parameters
///
/// - `recorder`: The recorder to stop
///
/// ## Returns
///
/// - `Ok(Nil)`: Successfully stopped the recorder
/// - `Error(StopTimedOut)` if the recorder does not respond within 5 seconds
///
/// ## Examples
///
/// ### Stop a recorder <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_stop.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{
///   type RecorderError, Record, directory, mode, new, start, stop,
/// }
/// import gleam/result.{try}
///
/// pub fn start_and_stop(
///   mocks_directory: String,
/// ) -> Result(String, RecorderError) {
///   use rec <- try(
///     new()
///     |> directory(mocks_directory)
///     |> mode(Record)
///     |> start(),
///   )
///
///   // Cleanup (optional: the recordings are already saved)
///   case stop(rec) {
///     Ok(_) -> Ok("Recorder stopped")
///     Error(reason) -> Error(reason)
///   }
/// }
/// ```
///
/// ## Notes
///
/// - A recorded call returns only when its recording is on disk - `stop()` is not required for persistence
/// - This function is optional but recommended for proper resource cleanup
/// - Timeout is 5 seconds - recorder should stop quickly
/// - After calling `stop()`, the recorder handle is no longer valid
pub fn stop(recorder: Recorder) -> Result(Nil, RecorderError) {
  let Recorder(subject) = recorder
  let reply_subject = new_subject()
  send(subject, Stop(reply_subject))

  case receive(reply_subject, 5000) {
    Ok(result) -> result
    Error(Nil) -> Error(StopTimedOut)
  }
}

/// True when the recorder is in playback mode. The client asks this when
/// no recording matches a request: in playback mode the request fails with
/// `NoRecording` and goes to no server.
///
/// ## Example
///
/// ### Check the playback policy <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_is_playback_mode.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{type Recorder, is_playback_mode}
///
/// pub fn can_contact_server(recorder: Recorder) -> Bool {
///   !is_playback_mode(recorder)
/// }
/// ```
pub fn is_playback_mode(recorder: Recorder) -> Bool {
  get_current_mode(recorder) == Ok(Playback)
}

/// Explain a request that no recording matches. A playback recorder
/// returns `Some` with the nearest recordings; a recorder in another mode,
/// or one that does not answer within 1 second, returns `None`.
///
/// The client calls it when `find_recording` finds nothing. In playback
/// mode the request then fails with `client.NoRecording`, and in the other
/// modes it goes to the network.
///
/// ## Which recordings are nearest
///
/// The recorder compares the request after its request transformer with
/// the recordings, which are also after the transformer, so a value that
/// the transformer removes never shows. A candidate is a recording with
/// the same method and path. For each candidate, a part differs when its
/// value differs and the recorder's key changes when the request takes the
/// candidate's value of that part. So a part that the key does not compare
/// never shows. The parts are the origin, the query, each header by name,
/// and the body. The nearest candidates have the fewest parts that differ;
/// candidates with the same number are in the order of their paths. The
/// miss holds at most 3 candidates.
///
/// ## Example
///
/// ### Locate recordings for a missed request <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_find_playback_miss.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/recorder.{
///   type PlaybackMiss, type Recorder, find_playback_miss,
/// }
/// import dream_http_client/recording.{type RecordedRequest}
/// import gleam/option.{type Option}
///
/// pub fn get_diagnostic(
///   recorder: Recorder,
///   request: RecordedRequest,
/// ) -> Option(PlaybackMiss) {
///   find_playback_miss(recorder, request)
/// }
/// ```
pub fn find_playback_miss(
  recorder: Recorder,
  request: RecordedRequest,
) -> Option(PlaybackMiss) {
  let Recorder(subject) = recorder
  let reply_subject = new_subject()
  send(subject, ExplainMiss(request, reply_subject))
  receive(reply_subject, 1000)
  |> result.unwrap(None)
}

/// Render a recorder failure at an application boundary.
///
/// ## Example
///
/// ### Keep the RecorderError cause <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_error_to_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{Invalid}
/// import dream_http_client/recorder.{
///   MissingDirectory, format_recorder_error, recorder_error_to_error,
/// }
///
/// pub fn check_recorder_error_to_error() -> Bool {
///   let cause = MissingDirectory
///   recorder_error_to_error(cause) == Invalid(format_recorder_error(cause), cause)
/// }
/// ```
pub fn format_recorder_error(error: RecorderError) -> String {
  case error {
    UnknownMode(text) ->
      "Unknown recorder mode: "
      <> text
      <> ". Expected one of: record, playback, passthrough"
    MissingDirectory -> "Recorder directory is required for record/playback"
    StartFailed(reason) -> "Failed to start recorder: " <> inspect(reason)
    PlaybackLoadFailed(reason) ->
      "Failed to load recordings in playback mode: "
      <> format_storage_error(reason)
    RecordLoadFailed(reason) ->
      "Failed to load recordings in record mode: "
      <> format_storage_error(reason)
    SaveFailed(reason) ->
      "Failed to save recording: " <> format_storage_error(reason)
    SaveTimedOut -> "Recorder did not save the recording within 5 seconds"
    StopTimedOut -> "Recorder did not respond within 5 seconds"
    AmbiguousRecordings(key, count) ->
      "Ambiguous recording match for key: "
      <> key
      <> " ("
      <> int.to_string(count)
      <> " recordings)"
  }
}

/// Distinguish setup mistakes, timeouts and ambiguous recordings. The cause retains any nested storage error.
///
/// ## Example
///
/// ### Keep the RecorderError cause <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_recorder_error_to_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{Invalid}
/// import dream_http_client/recorder.{
///   MissingDirectory, format_recorder_error, recorder_error_to_error,
/// }
///
/// pub fn check_recorder_error_to_error() -> Bool {
///   let cause = MissingDirectory
///   recorder_error_to_error(cause) == Invalid(format_recorder_error(cause), cause)
/// }
/// ```
pub fn recorder_error_to_error(
  cause: RecorderError,
) -> dream_errors.Error(RecorderError) {
  let message = format_recorder_error(cause)
  classify_recorder_error(cause, message)
}

fn copy_request(request: RecordedRequest) -> RecordedRequest {
  request
}

fn copy_response(
  _request: RecordedRequest,
  response: RecordedResponse,
) -> RecordedResponse {
  response
}

// A playback recorder starts with every recording in its directory, with
// the path of its file, after the request transformer. The other modes
// start with none.
fn load_initial_playback_files(
  builder: RecorderBuilder,
  directory: String,
) -> Result(List(#(String, Recording)), RecorderError) {
  case builder.mode {
    Playback ->
      load_recording_files(directory)
      |> result.map(map(_, build_playback_file(_, builder)))
      |> result.map_error(PlaybackLoadFailed)
    Record | Passthrough -> Ok([])
  }
}

// A record recorder starts with the file paths of the recordings in its
// directory, grouped by key. The key is the one that playback computes
// for the file, so a record run replaces exactly the files that playback
// would find for the request. The other modes start with none.
fn load_initial_files(
  builder: RecorderBuilder,
  directory: String,
) -> Result(Dict(String, List(String)), RecorderError) {
  case builder.mode {
    Record ->
      load_recording_files(directory)
      |> result.map(
        // list.fold takes two arguments, so capture the transformation settings.
        fold(_, dict.new(), fn(recordings_so_far, file) {
          add_recording_path(recordings_so_far, file, builder)
        }),
      )
      |> result.map_error(RecordLoadFailed)
    Playback | Passthrough -> Ok(dict.new())
  }
}

fn create_recorder(started: Started(Subject(RecorderMessage))) -> Recorder {
  Recorder(subject: started.data)
}

fn build_recordings_map(
  files: List(#(String, Recording)),
  key: MatchKey,
) -> Dict(String, List(Recording)) {
  // list.fold supplies the accumulator and file. The key belongs to this recorder.
  fold(files, dict.new(), fn(recordings_so_far, file) {
    add_playback_recording(recordings_so_far, file, key)
  })
}

fn apply_request_transformer(
  rec: Recording,
  request_transformer: RequestTransformer,
) -> Recording {
  let Recording(request, response) = rec
  let request2 = request_transformer(request)
  Recording(request: request2, response: response)
}

fn build_stored_recording(
  rec: Recording,
  request_transformer: RequestTransformer,
  response_transformer: ResponseTransformer,
) -> Recording {
  let Recording(request, response) = rec
  let request2 = request_transformer(request)
  let response2 = response_transformer(request2, response)
  Recording(request: request2, response: response2)
}

fn find_recording_directory(
  mode: Mode,
  directory: Option(String),
) -> Result(String, RecorderError) {
  case mode, directory {
    Record, Some(dir) | Playback, Some(dir) -> Ok(dir)
    Record, None | Playback, None -> Error(MissingDirectory)
    Passthrough, _ -> Ok("")
  }
}

fn handle_recorder_message(
  state: RecorderState,
  message: RecorderMessage,
) -> Next(RecorderState, RecorderMessage) {
  case message {
    AddRecording(rec, reply_to) -> handle_add_recording(state, rec, reply_to)
    FindRecording(request, reply_to) ->
      send_and_continue(state, reply_to, find_in_playback(state, request))
    ExplainMiss(request, reply_to) ->
      send_and_continue(state, reply_to, get_miss(state, request))
    GetRecordings(reply_to) ->
      send_and_continue(
        state,
        reply_to,
        join_recordings(values(state.recordings)),
      )
    CheckMode(reply_to) -> send_and_continue(state, reply_to, state.mode)
    TransformResponse(request, response, reply_to) ->
      send_and_continue(
        state,
        reply_to,
        state.response_transformer(state.request_transformer(request), response),
      )
    Stop(reply_to) -> stop_and_reply(reply_to)
  }
}

// Keeps a recording in record mode and writes it to disk, then replies.
// The reply comes after the write, so the caller of add_recording knows
// that the recording is on disk. A duplicate (the same key and an equal
// response) is not written again. A record run keeps one recording for
// each key: a new response replaces the one before.
fn record_and_reply(
  state: RecorderState,
  rec: Recording,
  reply_to: Subject(Result(Nil, RecorderError)),
) -> Next(RecorderState, RecorderMessage) {
  let transformed =
    build_stored_recording(
      rec,
      state.request_transformer,
      state.response_transformer,
    )
  let key = state.key(transformed.request)
  let existing = result.unwrap(get(state.recordings, key), [])
  let duplicate = any(existing, compare_recording(_, transformed.response))
  case duplicate {
    True -> {
      send(reply_to, Ok(Nil))
      continue(state)
    }
    False -> save_and_reply(state, transformed, key, reply_to)
  }
}

// Removes the files that held the key before this run, then writes the
// recording, and keeps it in memory only when the write succeeded: a
// recording that is not on disk would hide the next attempt as a
// duplicate. The caller gets the removal or write error.
fn save_and_reply(
  state: RecorderState,
  transformed: Recording,
  key: String,
  reply_to: Subject(Result(Nil, RecorderError)),
) -> Next(RecorderState, RecorderMessage) {
  let earlier = result.unwrap(get(state.earlier_files, key), [])
  let saved = {
    use _ <- result.try(try_each(earlier, remove_recording_file))
    save_recording_immediately(state.directory, transformed, key)
  }
  case saved {
    Ok(Nil) -> {
      send(reply_to, Ok(Nil))
      continue(
        RecorderState(
          ..state,
          recordings: insert(state.recordings, key, [transformed]),
          earlier_files: delete(state.earlier_files, key),
        ),
      )
    }
    Error(save_error) -> {
      send(reply_to, Error(SaveFailed(save_error)))
      continue(state)
    }
  }
}

fn join_recordings(lists: List(List(Recording))) -> List(Recording) {
  flatten(lists)
}

fn find_matching_recording(
  key: String,
  first: Recording,
  rest: List(Recording),
) -> Result(Option(Recording), RecorderError) {
  case all(rest, compare_recording(_, first.response)) {
    True -> Ok(Some(first))
    False -> Error(AmbiguousRecordings(key, 1 + length(rest)))
  }
}

fn compare_responses(left: RecordedResponse, right: RecordedResponse) -> Bool {
  case left, right {
    BlockingResponse(status_a, headers_a, body_a),
      BlockingResponse(status_b, headers_b, body_b)
    ->
      status_a == status_b
      && headers_a == headers_b
      && format_body_for_compare(body_a) == format_body_for_compare(body_b)
    _, _ -> False
  }
}

// A body that is not text is compared as it is.
fn format_body_for_compare(body: BitArray) -> BitArray {
  case bit_array.to_string(body) {
    Ok(text) -> from_string(format_text_for_compare(text))
    Error(Nil) -> body
  }
}

fn format_text_for_compare(body: String) -> String {
  case get_response_kind(body) {
    "auth_result" -> format_auth_result_body(body)
    _ -> body
  }
}

fn get_response_kind(body: String) -> String {
  case contains(body, "AuthenticationResult") {
    True -> "auth_result"
    False -> "other"
  }
}

fn format_auth_result_body(body: String) -> String {
  body
  |> set_json_string_value("AccessToken", "<REDACTED_TOKEN>")
  |> set_json_string_value("IdToken", "<REDACTED_TOKEN>")
  |> set_json_string_value("RefreshToken", "<REDACTED_TOKEN>")
}

fn set_json_string_value(
  body: String,
  key: String,
  replacement: String,
) -> String {
  let marker = "\"" <> key <> "\":\""
  case split(body, marker) {
    // `rest` is the value and the text after it, up to the next marker.
    [prefix, rest, ..] -> {
      let tail = split(rest, "\"") |> drop(1)
      prefix <> marker <> replacement <> "\"" <> join(tail, "\"")
    }
    _ -> body
  }
}

/// The mode of the recorder, or `Error(Nil)` when the recorder does not
/// answer within 1 second.
fn get_current_mode(recorder: Recorder) -> Result(Mode, Nil) {
  let Recorder(subject) = recorder
  let reply_subject = new_subject()
  send(subject, CheckMode(reply_subject))

  case receive(reply_subject, 1000) {
    Ok(mode) -> Ok(mode)
    Error(timeout_error) -> {
      // Process timeout (1 second) - recorder is not responding. Log the
      // timeout, and the caller treats the recorder as in no mode.
      print_warning(
        "Recorder did not respond to CheckMode within 1 second: "
        <> inspect(timeout_error),
      )
      Error(timeout_error)
    }
  }
}

fn explain_miss(
  state: RecorderState,
  request: RecordedRequest,
) -> PlaybackMiss {
  let requested = state.request_transformer(request)
  let nearest =
    state.files
    |> filter(has_method_and_path(_, requested))
    |> map(build_nearest_recording(_, state, requested))
    |> sort(compare_nearest)
    |> take(nearest_limit)
  PlaybackMiss(
    method: method_to_string(requested.method),
    url: get_origin(requested)
      <> requested.path
      <> format_query_suffix(requested),
    directory: state.directory,
    nearest: nearest,
  )
}

fn compare_nearest(left: NearestRecording, right: NearestRecording) -> Order {
  int.compare(length(left.differences), length(right.differences))
  |> break_tie(string.compare(left.path, right.path))
}

// The parts that differ and that the key compares: the key of the request
// changes when the request takes the recorded value of the part.
fn differences(
  key: MatchKey,
  recorded: RecordedRequest,
  requested: RecordedRequest,
) -> List(Difference) {
  let requested_key = key(requested)
  let origin =
    compare_part(
      Origin,
      Some(get_origin(recorded)),
      Some(get_origin(requested)),
      RecordedRequest(
        ..requested,
        scheme: recorded.scheme,
        host: recorded.host,
        port: recorded.port,
      ),
      key,
      requested_key,
    )
  let query =
    compare_part(
      Query,
      recorded.query,
      requested.query,
      RecordedRequest(..requested, query: recorded.query),
      key,
      requested_key,
    )
  let headers =
    append(recorded.headers, requested.headers)
    |> map(get_header_name)
    |> unique()
    |> sort(string.compare)
    |> flat_map(compare_header(_, key, requested_key, recorded, requested))
  let body =
    compare_part(
      Body,
      get_body_value(recorded.body),
      get_body_value(requested.body),
      RecordedRequest(..requested, body: recorded.body),
      key,
      requested_key,
    )
  flatten([origin, query, headers, body])
}

fn get_origin(request: RecordedRequest) -> String {
  let port = case request.port {
    Some(port) -> ":" <> int.to_string(port)
    None -> ""
  }
  scheme_to_string(request.scheme) <> "://" <> request.host <> port
}

fn format_query_suffix(request: RecordedRequest) -> String {
  case request.query {
    Some(query) -> "?" <> query
    None -> ""
  }
}

fn get_header_values(
  headers: List(#(String, String)),
  name: String,
) -> Option(String) {
  case filter(headers, has_name(_, name)) {
    [] -> None
    found -> Some(join(map(found, get_header_value), ", "))
  }
}

// The body as `matching` puts it in a key: its text when it is UTF-8, and
// "base64:" with the base64 form of any other body. An empty body is None.
fn get_body_value(body: BitArray) -> Option(String) {
  case byte_size(body), bit_array.to_string(body) {
    0, _ -> None
    _, Ok(text) -> Some(text)
    _, Error(Nil) -> Some("base64:" <> base64_encode(body, True))
  }
}

fn build_playback_file(
  file: #(String, Recording),
  builder: RecorderBuilder,
) -> #(String, Recording) {
  #(file.0, apply_request_transformer(file.1, builder.request_transformer))
}

fn add_recording_path(
  recordings_so_far: Dict(String, List(String)),
  file: #(String, Recording),
  builder: RecorderBuilder,
) -> Dict(String, List(String)) {
  let #(file_path, rec) = file
  let transformed = apply_request_transformer(rec, builder.request_transformer)
  let signature = builder.key(transformed.request)
  let paths = result.unwrap(get(recordings_so_far, signature), [])
  insert(recordings_so_far, signature, [file_path, ..paths])
}

fn add_playback_recording(
  recordings_so_far: Dict(String, List(Recording)),
  file: #(String, Recording),
  key: fn(RecordedRequest) -> String,
) -> Dict(String, List(Recording)) {
  let transformed = file.1
  let signature = key(transformed.request)
  case get(recordings_so_far, signature) {
    Ok(existing) ->
      insert(recordings_so_far, signature, [transformed, ..existing])
    Error(Nil) -> insert(recordings_so_far, signature, [transformed])
  }
}

fn compare_recording(rec: Recording, first_response: RecordedResponse) -> Bool {
  let Recording(_, response) = rec
  compare_responses(first_response, response)
}

fn has_method_and_path(
  file: #(String, Recording),
  requested: RecordedRequest,
) -> Bool {
  let recorded = { file.1 }.request
  recorded.method == requested.method && recorded.path == requested.path
}

fn build_nearest_recording(
  file: #(String, Recording),
  state: RecorderState,
  requested: RecordedRequest,
) -> NearestRecording {
  NearestRecording(
    path: file.0,
    differences: differences(state.key, { file.1 }.request, requested),
  )
}

fn compare_part(
  part: RequestPart,
  recorded_value: Option(String),
  requested_value: Option(String),
  swapped: RecordedRequest,
  key: fn(RecordedRequest) -> String,
  requested_key: String,
) -> List(Difference) {
  case recorded_value, requested_value {
    a, b if a == b -> []
    _, _ ->
      compare_key(
        part,
        recorded_value,
        requested_value,
        swapped,
        key,
        requested_key,
      )
  }
}

fn compare_key(
  part: RequestPart,
  recorded_value: Option(String),
  requested_value: Option(String),
  swapped: RecordedRequest,
  key: MatchKey,
  requested_key: String,
) -> List(Difference) {
  case key(swapped) != requested_key {
    True -> [Difference(part, recorded_value, requested_value)]
    False -> []
  }
}

fn get_header_name(header: #(String, String)) -> String {
  header.0
}

fn has_other_name(header: #(String, String), name: String) -> Bool {
  header.0 != name
}

fn has_name(header: #(String, String), name: String) -> Bool {
  header.0 == name
}

fn compare_header(
  name: String,
  key: MatchKey,
  requested_key: String,
  recorded: RecordedRequest,
  requested: RecordedRequest,
) -> List(Difference) {
  compare_part(
    Header(name),
    get_header_values(recorded.headers, name),
    get_header_values(requested.headers, name),
    RecordedRequest(
      ..requested,
      headers: append(
        filter(requested.headers, has_other_name(_, name)),
        filter(recorded.headers, has_name(_, name)),
      ),
    ),
    key,
    requested_key,
  )
}

fn get_header_value(h: #(String, String)) -> String {
  h.1
}

/// Remove a recording file. A file that is already gone is not an error,
/// because another recorder can remove it first.
fn remove_recording_file(file_path: String) -> Result(Nil, StorageError) {
  case delete_file(file_path) {
    Ok(Nil) | Error(Enoent) -> Ok(Nil)
    Error(reason) -> Error(FileDeleteFailed(file_path, reason))
  }
}

fn classify_recorder_error(
  cause: RecorderError,
  message: String,
) -> dream_errors.Error(RecorderError) {
  case cause {
    UnknownMode(..) | MissingDirectory -> Invalid(message, cause)
    SaveTimedOut | StopTimedOut -> Timeout(message, cause)
    AmbiguousRecordings(..) -> Conflict(message, cause)
    StartFailed(..)
    | SaveFailed(..)
    | PlaybackLoadFailed(..)
    | RecordLoadFailed(..) -> Failed(message, cause)
  }
}

fn send_and_continue(
  state: RecorderState,
  reply_to: Subject(a),
  value: a,
) -> Next(RecorderState, RecorderMessage) {
  send(reply_to, value)
  continue(state)
}

fn handle_add_recording(
  state: RecorderState,
  rec: Recording,
  reply_to: Subject(Result(Nil, RecorderError)),
) -> Next(RecorderState, RecorderMessage) {
  case state.mode {
    Record -> record_and_reply(state, rec, reply_to)
    Playback | Passthrough -> send_and_continue(state, reply_to, Ok(Nil))
  }
}

fn stop_and_reply(
  reply_to: Subject(Result(Nil, RecorderError)),
) -> Next(RecorderState, RecorderMessage) {
  // The recorder writes each response to disk before acknowledging it.
  send(reply_to, Ok(Nil))
  actor.stop()
}

fn get_miss(
  state: RecorderState,
  request: RecordedRequest,
) -> Option(PlaybackMiss) {
  case state.mode {
    Playback -> Some(explain_miss(state, request))
    Record | Passthrough -> None
  }
}

fn find_in_playback(
  state: RecorderState,
  request: RecordedRequest,
) -> Result(Option(Recording), RecorderError) {
  case state.mode {
    Playback ->
      find_by_key(
        state.recordings,
        state.key(state.request_transformer(request)),
      )
    Record | Passthrough -> Ok(None)
  }
}

fn find_by_key(
  recordings: Dict(String, List(Recording)),
  key: String,
) -> Result(Option(Recording), RecorderError) {
  case get(recordings, key) {
    Error(Nil) | Ok([]) -> Ok(None)
    Ok([first, ..rest]) -> find_matching_recording(key, first, rest)
  }
}
