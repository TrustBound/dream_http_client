import dream_http_client/client.{
  type StreamHandle, host, new, path, port, scheme, set_end_handler,
  start_stream,
}
import gleam/erlang/process.{type Subject, send}
import gleam/http.{Http}

pub fn report_end(reply_to: Subject(String)) -> StreamHandle {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/stream/fast")
  |> set_end_handler(fn(_headers) { send(reply_to, "Stream completed") })
  |> start_stream()
}
