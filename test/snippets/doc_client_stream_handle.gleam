import dream_http_client/client.{
  host, is_stream_active, new, path, port, run_until_stream_ends, scheme,
  start_stream,
}
import gleam/http.{Http}

pub fn run_to_end() -> Bool {
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/fast")
  let stream = start_stream(request)
  // Wait for completion
  run_until_stream_ends(stream)
  // False: the stream is done
  is_stream_active(stream)
}
