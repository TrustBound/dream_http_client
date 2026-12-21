//// Guide: Sending data to an API, step 5
////
//// Sends bytes that are not text, such as a file.

import dream_http_client/client.{
  type ClientRequest, type SendError, add_header, method, send, set_body_bits,
}
import gleam/http.{Post}
import gleam/result.{map}

pub fn upload(
  api: ClientRequest,
  bytes: BitArray,
) -> Result(BitArray, SendError) {
  api
  |> method(Post)
  |> add_header("content-type", "application/octet-stream")
  |> set_body_bits(bytes)
  |> send()
  |> map(fn(response) { response.body })
}
