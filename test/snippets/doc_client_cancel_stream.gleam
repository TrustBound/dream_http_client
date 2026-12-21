import dream_http_client/client.{
  host, new, path, port, scheme, start_inbox_stream, stop_stream,
}
import gleam/erlang/process.{new_subject}
import gleam/http.{Http}

pub fn start_then_cancel() -> Nil {
  let inbox = new_subject()
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/fast")
  let request_id = start_inbox_stream(request, inbox)
  // Later: no message of this stream comes after the cancel
  stop_stream(request_id)
}
