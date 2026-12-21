import dream_http_client/client.{
  cancel_stream, host, new, path, port, scheme, stream_to,
}
import gleam/erlang/process.{new_subject}
import gleam/http.{Http}
import gleam/result.{map}

pub fn start_then_cancel() -> Result(Nil, String) {
  let inbox = new_subject()
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/fast")
  use request_id <- map(stream_to(request, inbox))
  // Later: no message of this stream comes after the cancel
  cancel_stream(request_id)
}
