import dream_http_client/client.{
  host, new, path, port, scheme, start_inbox_stream, stop_stream,
}
import gleam/erlang/process.{new_subject, receive}
import gleam/http.{Http}

pub fn first_message_is_ours() -> Result(Bool, String) {
  let inbox = new_subject()
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/fast")
  let request_id = start_inbox_stream(request, inbox)
  let first_message = receive(inbox, 5000)
  stop_stream(request_id)
  case first_message {
    // Every message of the stream carries the id that stream_to returned
    Ok(message) -> Ok(message.request_id == request_id)
    Error(Nil) -> Error("No message within 5 seconds")
  }
}
