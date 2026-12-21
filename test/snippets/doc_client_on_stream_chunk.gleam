import dream_http_client/client.{
  type StreamHandle, host, new, on_stream_chunk, path, port, scheme,
  start_stream,
}
import gleam/bit_array.{to_string}
import gleam/erlang/process.{type Subject, send}
import gleam/http.{Http}
import gleam/result.{unwrap}

pub fn forward_chunks(
  reply_to: Subject(String),
) -> Result(StreamHandle, String) {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/stream/fast")
  |> on_stream_chunk(fn(data) {
    let text = to_string(data) |> unwrap("<binary>")
    send(reply_to, text)
  })
  |> start_stream()
}
