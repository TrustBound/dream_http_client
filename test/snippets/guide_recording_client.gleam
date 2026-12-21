//// Guide: Testing with recorded responses, steps 1 and 2
////
//// An API function that takes its base request, and a recorder that the
//// base request can carry.

import dream_http_client/client.{
  type ClientRequest, type SendError, RequestError, ResponseError,
  parse_body_text, path, send, transport_error_to_string,
}
import dream_http_client/recorder.{
  type Mode, type Recorder, type RecorderError, directory, mode, new, start,
}
import gleam/int.{to_string}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// Starts a recorder in `recorder_mode` (`Record`, `Playback` or
/// `Passthrough`) that keeps its recordings in `recordings`.
pub fn start_recorder(
  recorder_mode: Mode,
  recordings: String,
) -> Result(Recorder, RecorderError) {
  new()
  |> directory(recordings)
  |> mode(recorder_mode)
  |> start()
}

/// The text at /text. The code under test doesn't know about recorders:
/// the base request carries one, or doesn't.
pub fn fetch_text(api: ClientRequest) -> Result(String, String) {
  use response <- try(
    api
    |> path("/text")
    |> send()
    |> map_error(describe_send_error),
  )
  parse_body_text(response) |> map_error(inspect)
}

fn describe_send_error(error: SendError) -> String {
  case error {
    ResponseError(response: response) -> "HTTP " <> to_string(response.status)
    RequestError(error: transport_error) ->
      transport_error_to_string(transport_error)
  }
}
