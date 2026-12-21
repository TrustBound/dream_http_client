//// Guide: Sending data to an API, step 3
////
//// Builds a query string from pairs, so each value is encoded.

import dream_http_client/client.{
  type ClientRequest, type HttpResponse, type SendError, path, query, send,
}
import gleam/int.{to_string}
import gleam/uri.{query_to_string}

pub fn search_todos(
  api: ClientRequest,
  words: String,
  page: Int,
) -> Result(HttpResponse, SendError) {
  let query_string =
    query_to_string([#("q", words), #("page", to_string(page))])

  api
  |> path("/get")
  |> query(query_string)
  |> send()
}
