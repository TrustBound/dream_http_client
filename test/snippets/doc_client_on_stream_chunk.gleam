import dream_http_client/client.{
  type StreamHandle, host, new, path, port, scheme, set_chunk_handler,
  start_stream,
}
import gleam/bit_array.{to_string}
import gleam/erlang/process.{type Subject, send}
import gleam/http.{Http}
import gleam/result.{unwrap}

pub fn forward_chunks(reply_to: Subject(String)) -> StreamHandle {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/stream/fast")
  |> set_chunk_handler(fn(data) {
    let text = to_string(data) |> unwrap("<binary>")
    send(reply_to, text)
  })
  |> start_stream()
}
