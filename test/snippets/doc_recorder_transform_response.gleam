import dream_http_client/recorder.{
  Record, directory, mode, new, response_transformer, start, transform_response,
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
) -> Result(RecordedResponse, String) {
  use rec <- map(
    new()
    |> directory(mocks_directory)
    |> mode(Record)
    |> response_transformer(drop_body)
    |> start(),
  )
  transform_response(rec, request, response)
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
