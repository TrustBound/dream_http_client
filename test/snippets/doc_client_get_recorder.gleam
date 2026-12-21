import dream_http_client/client.{get_recorder}
import dream_http_client/recorder.{
  type RecorderError, Record, directory, mode, start,
}
import gleam/option.{is_some}
import gleam/result.{map}

pub fn get_recorder_status(
  mocks_directory: String,
) -> Result(Bool, RecorderError) {
  use rec <- map(
    recorder.new()
    |> directory(mocks_directory)
    |> mode(Record)
    |> start(),
  )
  let request = client.new() |> client.recorder(rec)
  is_some(get_recorder(request))
}
