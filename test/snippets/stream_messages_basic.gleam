//// README: Process-Based Streaming - start_stream()
////
//// Streams a response in its own process and prints each part of it.

import dream_http_client/client.{
  type Header, type StreamFailure, host, new, path, port, run_until_stream_ends,
  scheme, set_chunk_handler, set_end_handler, set_error_handler,
  set_start_handler, start_stream, stream_failure_to_string,
}
import gleam/bit_array.{to_string}
import gleam/http.{Http}
import gleam/io.{print, println, println_error}

pub fn stream_and_print() -> Nil {
  let stream_handle =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/fast")
    |> set_start_handler(print_stream_start)
    |> set_chunk_handler(print_chunk)
    |> set_end_handler(print_stream_end)
    |> set_error_handler(print_stream_error)
    |> start_stream()

  run_until_stream_ends(stream_handle)
}

fn print_stream_start(_headers: List(Header)) -> Nil {
  println("Stream started")
}

fn print_chunk(data: BitArray) -> Nil {
  case to_string(data) {
    Ok(text) -> print(text)
    Error(Nil) -> print("<binary>")
  }
}

fn print_stream_end(_headers: List(Header)) -> Nil {
  println("\nStream completed")
}

fn print_stream_error(failure: StreamFailure) -> Nil {
  println_error("Stream error: " <> stream_failure_to_string(failure))
}
