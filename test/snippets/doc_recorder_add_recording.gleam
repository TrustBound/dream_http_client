import dream_http_client/recorder.{
  type RecorderError, Record, add_recording, directory, get_recordings, mode,
  new, start,
}
import dream_http_client/recording.{BlockingResponse, RecordedRequest, Recording}
import gleam/http.{Get, Https}
import gleam/list.{length}
import gleam/option.{None}
import gleam/result.{map, try}

pub fn add_by_hand(mocks_directory: String) -> Result(Int, RecorderError) {
  use rec <- try(
    new()
    |> directory(mocks_directory)
    |> mode(Record)
    |> start(),
  )

  // Manually add a recording
  let manual_recording =
    Recording(
      request: RecordedRequest(
        method: Get,
        scheme: Https,
        host: "api.example.com",
        port: None,
        path: "/users",
        query: None,
        headers: [],
        body: <<>>,
      ),
      response: BlockingResponse(status: 200, headers: [], body: <<
        "[]",
      >>),
    )
  // Returns when the recording is on disk, or with the write error
  use Nil <- map(add_recording(rec, manual_recording))
  length(get_recordings(rec))
}
