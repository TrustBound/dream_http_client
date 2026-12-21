import dream_http_client/client.{
  cancel_stream, host, new, path, port, scheme, stream_to,
}
import gleam/erlang/process.{new_subject, receive}
import gleam/http.{Http}
import gleam/result.{try}

pub fn first_message_is_ours() -> Result(Bool, String) {
  let inbox = new_subject()
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/fast")
  use request_id <- try(stream_to(request, inbox))
  let first_message = receive(inbox, 5000)
  cancel_stream(request_id)
  case first_message {
    // Every message of the stream carries the id that stream_to returned
    Ok(message) -> Ok(message.request_id == request_id)
    Error(Nil) -> Error("No message within 5 seconds")
  }
}
