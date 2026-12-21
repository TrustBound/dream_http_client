//// Guide: Sending data to an API, step 1
////
//// Sends a JSON body with POST.

import dream_http_client/client.{
  type ClientRequest, type HttpResponse, type SendError, add_header, body,
  method, path, send,
}
import gleam/http.{Post}
import gleam/json.{bool, object, string, to_string}

pub fn create_todo(
  api: ClientRequest,
  title: String,
) -> Result(HttpResponse, SendError) {
  let todo_json = object([#("title", string(title)), #("done", bool(False))])

  api
  |> method(Post)
  |> path("/post")
  |> add_header("content-type", "application/json")
  |> body(to_string(todo_json))
  |> send()
}
