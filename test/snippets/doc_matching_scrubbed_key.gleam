import dream_http_client/matching.{get_request_key}
import dream_http_client/recorder.{
  type RecorderError, Record, directory, is_record_mode, key, mode, new,
  set_request_transformer, start,
}
import dream_http_client/recording.{type RecordedRequest, RecordedRequest}
import gleam/list.{filter}
import gleam/result.{map}

pub fn start_scrubbed(mocks_directory: String) -> Result(Bool, RecorderError) {
  // Build a key that ignores headers and body.
  let key_fn = get_request_key(
    _,
    method: True,
    url: True,
    headers: False,
    body: False,
  )

  use rec <- map(
    new()
    |> mode(Record)
    |> directory(mocks_directory)
    |> key(key_fn)
    |> set_request_transformer(drop_auth)
    |> start(),
  )
  is_record_mode(rec)
}

// Drop Authorization before keying and before writing to disk.
fn drop_auth(request: RecordedRequest) -> RecordedRequest {
  let headers =
    request.headers
    |> filter(fn(header) { header.0 != "Authorization" })
  RecordedRequest(..request, headers: headers)
}
