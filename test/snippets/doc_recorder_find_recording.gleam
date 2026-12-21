import dream_http_client/recorder.{
  type Recorder, type RecorderError, Playback, directory, find_recording,
  format_recorder_error, mode, new, start,
}
import dream_http_client/recording.{type RecordedRequest, RecordedRequest}
import gleam/http.{Get, Http}
import gleam/option.{None, Some}
import gleam/result.{map}

pub fn look_up_text(mocks_directory: String) -> Result(String, RecorderError) {
  use rec <- map(
    new()
    |> directory(mocks_directory)
    |> mode(Playback)
    |> start(),
  )

  let request =
    RecordedRequest(
      method: Get,
      scheme: Http,
      host: "localhost",
      port: Some(9876),
      path: "/text",
      query: None,
      headers: [],
      body: <<>>,
    )

  describe_recording(rec, request)
}

fn describe_recording(rec: Recorder, request: RecordedRequest) -> String {
  case find_recording(rec, request) {
    Ok(Some(_recording)) -> "Found recording"
    Ok(None) -> "No recording found"
    Error(reason) -> "Ambiguous match: " <> format_recorder_error(reason)
  }
}
