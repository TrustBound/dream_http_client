import dream_http_client/client.{type ClientRequest, host, recorder}
import dream_http_client/recorder.{Record, directory, mode, start}
import gleam/result.{map}

pub fn recorded_request(
  mocks_directory: String,
) -> Result(ClientRequest, String) {
  use rec <- map(
    recorder.new()
    |> directory(mocks_directory)
    |> mode(Record)
    |> start(),
  )
  client.new() |> host("api.example.com") |> recorder(rec)
}
