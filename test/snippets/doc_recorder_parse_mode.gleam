import dream_http_client/recorder.{
  type Recorder, type RecorderError, directory, mode, new, parse_mode, start,
}
import gleam/result.{try}

pub fn start_from_text(
  mode_text: String,
  mocks_directory: String,
) -> Result(Recorder, RecorderError) {
  use recorder_mode <- try(parse_mode(mode_text))
  new()
  |> directory(mocks_directory)
  |> mode(recorder_mode)
  |> start()
}
