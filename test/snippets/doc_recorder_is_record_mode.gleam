import dream_http_client/recorder.{
  type RecorderError, Record, directory, is_record_mode, mode, new, start,
}
import gleam/result.{map}

pub fn recording_mode_active(
  mocks_directory: String,
) -> Result(Bool, RecorderError) {
  use rec <- map(
    new()
    |> directory(mocks_directory)
    |> mode(Record)
    |> start(),
  )
  is_record_mode(rec)
}
