import dream_http_client/client.{
  type StreamHandle, HttpFailure, TransportFailure, host, new, path, port,
  scheme, set_error_handler, start_stream, transport_error_to_string,
}
import gleam/erlang/process.{type Subject, send}
import gleam/http.{Http}
import gleam/int.{to_string}

pub fn report_failure(reply_to: Subject(String)) -> StreamHandle {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/status/500")
  |> set_error_handler(fn(failure) {
    case failure {
      HttpFailure(response: response) ->
        send(reply_to, "HTTP " <> to_string(response.status))
      TransportFailure(error: error) ->
        send(reply_to, "Transport: " <> transport_error_to_string(error))
    }
  })
  |> start_stream()
}
