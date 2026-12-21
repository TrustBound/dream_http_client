//// README: Blocking - send()
////
//// Sends a request and turns each kind of error into a message.

import dream_http_client/client.{
  RequestError, ResponseError, body_text, host, new, path, port, scheme, send,
  transport_error_to_string,
}
import gleam/http.{Http}
import gleam/int.{to_string}
import gleam/result

pub fn fetch_text() -> Result(String, String) {
  let result =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/text")
    |> send()

  case result {
    Ok(response) ->
      body_text(response)
      |> result.replace_error("The body is not text")
    Error(ResponseError(response: response)) ->
      Error("HTTP error " <> to_string(response.status))
    Error(RequestError(error: error)) -> Error(transport_error_to_string(error))
  }
}
