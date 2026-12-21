//// Guide: Getting started, step 1
////
//// Sends one GET request and prints the status and the body.

import dream_http_client/client.{
  type BodyError, type ClientRequest, type HttpResponse, RequestError,
  ResponseError, host, new, parse_body_text, path, port, scheme, send,
  transport_error_to_string,
}
import gleam/http.{Http}
import gleam/int.{to_string}
import gleam/io.{println}
import gleam/string.{inspect}

pub fn main() -> Nil {
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/text")

  print_outcome(request)
}

fn print_response(response: HttpResponse) -> Nil {
  let text = describe_body(parse_body_text(response))
  println("Status: " <> to_string(response.status))
  println("Body: " <> text)
}

fn describe_body(body: Result(String, BodyError)) -> String {
  case body {
    Ok(text) -> text
    Error(reason) -> "<not text: " <> inspect(reason) <> ">"
  }
}

fn print_outcome(request: ClientRequest) -> Nil {
  case send(request) {
    Ok(response) -> print_response(response)
    Error(ResponseError(response)) -> print_response(response)
    Error(RequestError(error)) ->
      println("The request failed: " <> transport_error_to_string(error))
  }
}
