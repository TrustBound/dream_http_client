//// Guide: Testing with recorded responses, step 3
////
//// Reads every chunk of a stream, live or from a recording.

import dream_http_client/client.{
  type ClientRequest, type StreamFailure, path, stream_yielder,
}
import gleam/bytes_tree.{to_bit_array}
import gleam/list
import gleam/result.{all}
import gleam/yielder.{to_list}

pub fn fetch_chunks(
  api: ClientRequest,
) -> Result(List(BitArray), StreamFailure) {
  api
  |> path("/stream/fast")
  |> stream_yielder()
  |> to_list()
  |> all()
  |> result.map(list.map(_, to_bit_array))
}
