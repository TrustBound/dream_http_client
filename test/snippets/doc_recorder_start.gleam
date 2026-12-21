import dream_http_client/recorder.{
  type RecorderError, Playback, directory, is_record_mode, mode, new, start,
}
import gleam/result.{map}

pub fn start_playback(mocks_directory: String) -> Result(Bool, RecorderError) {
  use rec <- map(
    new()
    |> directory(mocks_directory)
    |> mode(Playback)
    |> start(),
  )
  is_record_mode(rec)
}
