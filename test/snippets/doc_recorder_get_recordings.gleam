import dream_http_client/client.{host, path, port, scheme, send}
import dream_http_client/recorder.{
  Record, directory, format_recorder_error, get_recordings, mode, start,
}
import gleam/http.{Http}
import gleam/int.{to_string}
import gleam/list.{length}
import gleam/result.{map, map_error, try}
import gleam/string.{inspect}

pub fn count_captured(mocks_directory: String) -> Result(String, String) {
  use rec <- try(
    recorder.new()
    |> directory(mocks_directory)
    |> mode(Record)
    |> start()
    |> map_error(format_recorder_error),
  )

  use _response <- map(
    client.new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/text")
    |> client.recorder(rec)
    |> send()
    |> map_error(inspect),
  )

  let recordings = get_recordings(rec)
  "Captured " <> to_string(length(recordings)) <> " recordings"
}
