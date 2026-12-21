//// README: Blocking - send()
////
//// Sends a request and turns each kind of error into a message.

import dream_http_client/client.{
  type HttpResponse, type SendError, RequestError, ResponseError, host, new,
  parse_body_text, path, port, scheme, send, transport_error_to_string,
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

  parse_response(result)
}

fn parse_response(
  result: Result(HttpResponse, SendError),
) -> Result(String, String) {
  case result {
    Ok(response) ->
      parse_body_text(response)
      |> result.replace_error("The body is not text")
    Error(ResponseError(response: response)) ->
      Error("HTTP error " <> to_string(response.status))
    Error(RequestError(error: error)) -> Error(transport_error_to_string(error))
  }
}
