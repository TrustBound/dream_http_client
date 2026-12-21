import dream_http_client/client.{
  cancel_stream_handle, host, is_stream_active, new, path, port, scheme,
  start_stream,
}
import gleam/http.{Http}
import gleam/result.{map}

pub fn running_after_start() -> Result(Bool, String) {
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/slow")
  use stream <- map(start_stream(request))
  let active = is_stream_active(stream)
  cancel_stream_handle(stream)
  active
}
