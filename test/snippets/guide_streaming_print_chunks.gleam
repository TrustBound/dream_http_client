//// Guide: Streaming a response, step 1
////
//// Prints each chunk of a stream as it arrives, with its size.

import dream_http_client/client.{
  type StreamFailure, host, new, path, port, scheme, stream_yielder,
}
import gleam/bit_array.{byte_size}
import gleam/bytes_tree.{type BytesTree, to_bit_array}
import gleam/http.{Http}
import gleam/int
import gleam/io.{print}
import gleam/result.{map, unwrap}
import gleam/yielder.{try_fold}

pub fn print_chunks() -> Result(Int, StreamFailure) {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/stream/fast")
  |> stream_yielder()
  |> try_fold(0, print_chunk)
}

fn print_chunk(
  count: Int,
  chunk_result: Result(BytesTree, StreamFailure),
) -> Result(Int, StreamFailure) {
  use chunk <- map(chunk_result)
  let bytes = to_bit_array(chunk)
  let text = bit_array.to_string(bytes) |> unwrap("<binary>")
  print("[" <> int.to_string(byte_size(bytes)) <> " bytes] " <> text)
  count + 1
}
