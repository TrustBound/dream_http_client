import dream_http_client/recorder.{
  Playback, directory, find_recording, mode, new, start,
}
import dream_http_client/recording.{RecordedRequest}
import gleam/http.{Get, Http}
import gleam/option.{None, Some}
import gleam/result.{map}

pub fn look_up_text(mocks_directory: String) -> Result(String, String) {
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

  case find_recording(rec, request) {
    Ok(Some(_recording)) -> "Found recording"
    Ok(None) -> "No recording found"
    Error(reason) -> "Ambiguous match: " <> reason
  }
}
