//// README: Yielder Streaming - stream_yielder()
////
//// Counts the bytes of a streamed response, and stops at the first failure.

import dream_http_client/client.{
  type StreamFailure, host, new, path, port, scheme, stream_yielder,
}
import gleam/bytes_tree.{type BytesTree, byte_size}
import gleam/http.{Http}
import gleam/result.{map}
import gleam/yielder.{try_fold}

pub fn count_stream_bytes() -> Result(Int, StreamFailure) {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/stream/fast")
  |> stream_yielder()
  |> try_fold(0, add_chunk_size)
}

fn add_chunk_size(
  total: Int,
  chunk_result: Result(BytesTree, StreamFailure),
) -> Result(Int, StreamFailure) {
  use chunk <- map(chunk_result)
  total + byte_size(chunk)
}
