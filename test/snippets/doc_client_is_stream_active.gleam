import dream_http_client/client.{
  host, is_stream_active, new, path, port, scheme, start_stream,
  stop_stream_handle,
}
import gleam/http.{Http}

pub fn running_after_start() -> Bool {
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/slow")
  let stream = start_stream(request)
  let active = is_stream_active(stream)
  stop_stream_handle(stream)
  active
}
