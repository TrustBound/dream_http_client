import dream_http_client/client.{
  type StreamHandle, host, new, path, port, scheme, set_start_handler,
  start_stream,
}
import gleam/erlang/process.{type Subject, send}
import gleam/http.{Http}
import gleam/list.{length}

pub fn report_header_count(reply_to: Subject(Int)) -> StreamHandle {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/stream/fast")
  |> set_start_handler(fn(headers) { send(reply_to, length(headers)) })
  |> start_stream()
}
