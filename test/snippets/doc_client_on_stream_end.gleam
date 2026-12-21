import dream_http_client/client.{
  type StreamHandle, host, new, on_stream_end, path, port, scheme, start_stream,
}
import gleam/erlang/process.{type Subject, send}
import gleam/http.{Http}

pub fn report_end(reply_to: Subject(String)) -> Result(StreamHandle, String) {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/stream/fast")
  |> on_stream_end(fn(_headers) { send(reply_to, "Stream completed") })
  |> start_stream()
}
