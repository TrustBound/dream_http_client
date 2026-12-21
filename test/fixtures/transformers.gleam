//// Request and response transformers that tests give to the recorder.

import dream_http_client/recording.{
  type RecordedRequest, type RecordedResponse, BlockingResponse, RecordedRequest,
  StreamingResponse,
}
import gleam/list.{filter}

/// Remove the `Authorization` header and the body of a request.
pub fn scrub_auth_and_body(request: RecordedRequest) -> RecordedRequest {
  RecordedRequest(
    ..request,
    headers: filter(request.headers, fn(header) { header.0 != "Authorization" }),
    body: <<>>,
  )
}

/// Remove `set-cookie` headers from a response, and the body of a blocking
/// response.
pub fn scrub_cookies_and_body(
  _request: RecordedRequest,
  response: RecordedResponse,
) -> RecordedResponse {
  case response {
    BlockingResponse(status, headers, _body) ->
      BlockingResponse(
        status: status,
        headers: without_set_cookie(headers),
        body: <<>>,
      )
    StreamingResponse(status, headers, chunks) ->
      StreamingResponse(
        status: status,
        headers: without_set_cookie(headers),
        chunks: chunks,
      )
  }
}

fn without_set_cookie(
  headers: List(#(String, String)),
) -> List(#(String, String)) {
  filter(headers, fn(header) { header.0 != "set-cookie" })
}
