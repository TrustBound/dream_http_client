import dream_http_client/matching.{get_request_key}
import dream_http_client/recorder.{
  type RecorderBuilder, Record, directory, key, mode, new,
  set_request_transformer, set_response_transformer,
}
import dream_http_client/recording.{
  type RecordedRequest, type RecordedResponse, BlockingResponse, RecordedRequest,
  StreamingResponse,
}

pub fn drop_headers(request: RecordedRequest) -> RecordedRequest {
  RecordedRequest(..request, headers: [])
}

pub fn drop_body(
  _request: RecordedRequest,
  response: RecordedResponse,
) -> RecordedResponse {
  case response {
    BlockingResponse(status, headers, _body) ->
      BlockingResponse(status: status, headers: headers, body: <<>>)
    StreamingResponse(..) -> response
  }
}

pub fn record_builder(mocks_directory: String) -> RecorderBuilder {
  new()
  |> directory(mocks_directory)
  |> mode(Record)
  |> key(get_request_key(
    _,
    method: True,
    url: True,
    headers: False,
    body: False,
  ))
  |> set_request_transformer(drop_headers)
  |> set_response_transformer(drop_body)
}
