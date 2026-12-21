import dream_http_client/client.{
  host, new, path, port, scheme, start_stream, stop_stream_handle,
}
import gleam/http.{Http}

pub fn start_then_cancel() -> Nil {
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/slow")
  let stream = start_stream(request)
  // Later:
  stop_stream_handle(stream)
}
