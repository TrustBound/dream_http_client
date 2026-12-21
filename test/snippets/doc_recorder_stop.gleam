import dream_http_client/recorder.{
  type RecorderError, Record, directory, mode, new, start, stop,
}
import gleam/result.{try}

pub fn start_and_stop(
  mocks_directory: String,
) -> Result(String, RecorderError) {
  use rec <- try(
    new()
    |> directory(mocks_directory)
    |> mode(Record)
    |> start(),
  )

  // Cleanup (optional: the recordings are already saved)
  case stop(rec) {
    Ok(_) -> Ok("Recorder stopped")
    Error(reason) -> Error(reason)
  }
}
