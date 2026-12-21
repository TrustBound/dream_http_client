//// Guide: Streaming a response, step 5
////
//// Takes the first chunk of a stream, then stops the stream.

import dream_http_client/client.{
  type ClientRequest, set_chunk_handler, start_stream, stop_stream_handle,
}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/result.{replace_error}

pub fn first_chunk(request: ClientRequest) -> Result(BitArray, String) {
  let chunks = new_subject()
  let handle =
    request
    |> set_chunk_handler(fn(chunk) { send(chunks, chunk) })
    |> start_stream()
  let first = receive(chunks, 5000)
  // Stop the stream in both cases: a chunk came, or none came in time
  stop_stream_handle(handle)
  replace_error(first, "No chunk arrived within 5 seconds")
}
