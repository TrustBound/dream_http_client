import dream_http_client/client.{
  type StreamHandle, host, new, on_stream_start, path, port, scheme,
  start_stream,
}
import gleam/erlang/process.{type Subject, send}
import gleam/http.{Http}
import gleam/list.{length}

pub fn report_header_count(
  reply_to: Subject(Int),
) -> Result(StreamHandle, String) {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/stream/fast")
  |> on_stream_start(fn(headers) { send(reply_to, length(headers)) })
  |> start_stream()
}
