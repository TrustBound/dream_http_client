//// Guide: Sending data to an API, step 2
////
//// Sends PUT, PATCH and DELETE requests through one helper.

import dream_http_client/client.{
  type ClientRequest, type HttpResponse, type SendError, add_header, body,
  method, path, send,
}
import gleam/http.{type Method, Delete, Patch, Put}
import gleam/json.{type Json, bool, object, string, to_string}

pub fn replace_todo(
  api: ClientRequest,
  title: String,
) -> Result(HttpResponse, SendError) {
  let todo_json = object([#("title", string(title)), #("done", bool(False))])
  send_json(api, Put, "/put", todo_json)
}

pub fn mark_done(api: ClientRequest) -> Result(HttpResponse, SendError) {
  send_json(api, Patch, "/patch", object([#("done", bool(True))]))
}

pub fn delete_todo(api: ClientRequest) -> Result(HttpResponse, SendError) {
  api
  |> method(Delete)
  |> path("/delete")
  |> send()
}

fn send_json(
  api: ClientRequest,
  verb: Method,
  to: String,
  payload: Json,
) -> Result(HttpResponse, SendError) {
  api
  |> method(verb)
  |> path(to)
  |> add_header("content-type", "application/json")
  |> body(to_string(payload))
  |> send()
}
