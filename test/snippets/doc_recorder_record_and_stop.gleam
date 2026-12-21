import dream_http_client/client.{host, path, port, scheme, send}
import dream_http_client/recorder.{
  Record, directory, format_recorder_error, mode, start, stop,
}
import gleam/http.{Http}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

pub fn record_and_stop(mocks_directory: String) -> Result(Nil, String) {
  // Record mode
  use rec <- try(
    recorder.new()
    |> directory(mocks_directory)
    |> mode(Record)
    |> start()
    |> map_error(format_recorder_error),
  )

  // Use the recorder with requests
  use _response <- try(
    client.new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/text")
    |> client.recorder(rec)
    |> send()
    |> map_error(inspect),
  )

  // Cleanup (optional: the recordings are already saved)
  stop(rec) |> map_error(format_recorder_error)
}
