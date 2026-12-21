import dream_http_client/client.{get_recorder}
import dream_http_client/recorder.{Record, directory, mode, start}
import gleam/option.{is_some}
import gleam/result.{map}

pub fn has_recorder(mocks_directory: String) -> Result(Bool, String) {
  use rec <- map(
    recorder.new()
    |> directory(mocks_directory)
    |> mode(Record)
    |> start(),
  )
  let request = client.new() |> client.recorder(rec)
  is_some(get_recorder(request))
}
