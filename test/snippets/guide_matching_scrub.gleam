//// Guide: Matching requests and hiding secrets in recordings, steps 3
//// and 4
////
//// A recorder that removes the token from each request and the cookie
//// from each response before it saves them.

import dream_http_client/recorder.{
  type Mode, type Recorder, type RecorderError, directory, mode, new,
  set_request_transformer, set_response_transformer, start,
}
import dream_http_client/recording.{
  type RecordedRequest, type RecordedResponse, BlockingResponse, RecordedRequest,
  StreamingResponse,
}
import gleam/list.{filter}
import gleam/string.{lowercase}

pub fn start_scrubbing_recorder(
  recorder_mode: Mode,
  recordings: String,
) -> Result(Recorder, RecorderError) {
  new()
  |> directory(recordings)
  |> mode(recorder_mode)
  |> set_request_transformer(drop_authorization)
  |> set_response_transformer(drop_cookies)
  |> start()
}

/// Runs before the recorder computes the key and before it saves, in
/// every mode, so a request with another token still matches.
pub fn drop_authorization(request: RecordedRequest) -> RecordedRequest {
  RecordedRequest(
    ..request,
    headers: filter(request.headers, fn(header) {
      lowercase(header.0) != "authorization"
    }),
  )
}

/// Runs only in record mode, before the recorder saves the response.
pub fn drop_cookies(
  _request: RecordedRequest,
  response: RecordedResponse,
) -> RecordedResponse {
  case response {
    BlockingResponse(status: status, headers: headers, body: body) ->
      BlockingResponse(
        status: status,
        headers: without_cookies(headers),
        body: body,
      )
    StreamingResponse(status: status, headers: headers, chunks: chunks) ->
      StreamingResponse(
        status: status,
        headers: without_cookies(headers),
        chunks: chunks,
      )
  }
}

fn without_cookies(
  headers: List(#(String, String)),
) -> List(#(String, String)) {
  filter(headers, fn(header) { lowercase(header.0) != "set-cookie" })
}
