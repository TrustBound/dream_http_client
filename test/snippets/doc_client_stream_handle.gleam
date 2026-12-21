import dream_http_client/client.{
  await_stream, host, is_stream_active, new, path, port, scheme, start_stream,
}
import gleam/http.{Http}
import gleam/result.{map}

pub fn run_to_end() -> Result(Bool, String) {
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/fast")
  use stream <- map(start_stream(request))
  // Wait for completion
  await_stream(stream)
  // False: the stream is done
  is_stream_active(stream)
}
