import dream_http_client/recorder.{
  type RecorderBuilder, Record, directory, mode, new, set_request_transformer,
}
import dream_http_client/recording.{type RecordedRequest, RecordedRequest}
import gleam/list.{filter}

pub fn drop_auth_header(request: RecordedRequest) -> RecordedRequest {
  let headers =
    request.headers
    |> filter(fn(header) { header.0 != "Authorization" })
  RecordedRequest(..request, headers: headers)
}

pub fn scrubbing_builder() -> RecorderBuilder {
  new()
  |> mode(Record)
  |> directory("mocks")
  |> set_request_transformer(drop_auth_header)
}
