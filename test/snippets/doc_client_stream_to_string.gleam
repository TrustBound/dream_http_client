import dream_http_client/client.{
  host, new, path, port, scheme, stream_failure_to_string, stream_yielder,
}
import gleam/bit_array.{to_string}
import gleam/bytes_tree.{to_bit_array}
import gleam/http.{Http}
import gleam/list.{map, try_map}
import gleam/result.{unwrap}
import gleam/string.{join}
import gleam/yielder.{to_list}

pub fn stream_to_string() -> Result(String, String) {
  // The stream ends by itself: no need for take()
  let chunks =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/fast")
    |> stream_yielder()
    |> to_list()

  case try_map(chunks, fn(chunk) { chunk }) {
    Ok(chunk_list) ->
      chunk_list
      |> map(to_bit_array)
      |> map(fn(data) { to_string(data) |> unwrap("") })
      |> join("")
      |> Ok
    Error(failure) -> Error(stream_failure_to_string(failure))
  }
}
