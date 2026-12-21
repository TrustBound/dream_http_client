import dream_http_client/client.{host, path, port, recorder, scheme, send}
import dream_http_client/recorder.{
  Record, directory, format_recorder_error, mode, start,
}
import gleam/http.{Http}
import gleam/result.{map, map_error, try}
import gleam/string.{inspect}

pub fn record_call(mocks_directory: String) -> Result(BitArray, String) {
  use rec <- try(
    recorder.new()
    |> directory(mocks_directory)
    |> mode(Record)
    |> start()
    |> map_error(format_recorder_error),
  )
  client.new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/text")
  |> recorder(rec)
  |> send()
  |> map(fn(response) { response.body })
  |> map_error(inspect)
}
