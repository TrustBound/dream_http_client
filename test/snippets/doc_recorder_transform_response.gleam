import dream_http_client/recorder.{
  type RecorderError, Record, apply_response_transformer, directory, mode, new,
  set_response_transformer, start,
}
import dream_http_client/recording.{
  type RecordedRequest, type RecordedResponse, BlockingResponse,
  StreamingResponse,
}
import gleam/result.{map}

pub fn scrubbed(
  mocks_directory: String,
  request: RecordedRequest,
  response: RecordedResponse,
) -> Result(RecordedResponse, RecorderError) {
  use rec <- map(
    new()
    |> directory(mocks_directory)
    |> mode(Record)
    |> set_response_transformer(drop_body)
    |> start(),
  )
  apply_response_transformer(rec, request, response)
}

fn drop_body(
  _request: RecordedRequest,
  response: RecordedResponse,
) -> RecordedResponse {
  case response {
    BlockingResponse(status, headers, _body) ->
      BlockingResponse(status: status, headers: headers, body: <<>>)
    StreamingResponse(..) -> response
  }
}
