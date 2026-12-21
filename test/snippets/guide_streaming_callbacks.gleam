//// Guide: Streaming a response, step 4
////
//// Downloads a stream to a file in the background with callbacks, and waits
//// for the outcome.

import dream_http_client/client.{
  host, new, path, port, scheme, set_chunk_handler, set_end_handler,
  set_error_handler, start_stream, stop_stream_handle, stream_failure_to_string,
}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/http.{Http}
import gleam/io.{println_error}
import gleam/result.{map_error, try}
import simplifile.{append_bits, describe_error, write_bits}

pub fn download_to_file(file_path: String) -> Result(Nil, String) {
  use Nil <- try(
    write_bits(file_path, <<>>)
    |> map_error(describe_error),
  )
  let finished = new_subject()
  let handle =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/fast")
    // These callbacks run in the stream process, not in this one
    |> set_chunk_handler(fn(chunk) { append_chunk(file_path, chunk) })
    |> set_end_handler(fn(_trailers) { send(finished, Ok(Nil)) })
    |> set_error_handler(fn(failure) {
      send(finished, Error(stream_failure_to_string(failure)))
    })
    |> start_stream()
  // This process is free until it waits here
  case receive(finished, 60_000) {
    Ok(outcome) -> outcome
    Error(Nil) -> {
      stop_stream_handle(handle)
      Error("The download did not finish within 60 seconds")
    }
  }
}

fn append_chunk(file_path: String, chunk: BitArray) -> Nil {
  case append_bits(file_path, chunk) {
    Ok(Nil) -> Nil
    Error(error) ->
      println_error(
        "Cannot write " <> file_path <> ": " <> describe_error(error),
      )
  }
}
