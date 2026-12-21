import dream_http_client/client.{
  cancel_stream_handle, host, new, path, port, scheme, start_stream,
}
import gleam/http.{Http}
import gleam/result.{map}

pub fn start_then_cancel() -> Result(Nil, String) {
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/slow")
  use stream <- map(start_stream(request))
  // Later:
  cancel_stream_handle(stream)
}
