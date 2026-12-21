//// Guide: Getting started, step 1
////
//// Sends one GET request and prints the status and the body.

import dream_http_client/client.{
  type HttpResponse, body_text, host, new, path, port, scheme, send,
}
import gleam/http.{Http}
import gleam/int.{to_string}
import gleam/io.{println}
import gleam/result.{unwrap}
import gleam/string.{inspect}

pub fn main() -> Nil {
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/text")

  case send(request) {
    Ok(response) -> print_response(response)
    Error(error) -> println("The request failed: " <> inspect(error))
  }
}

fn print_response(response: HttpResponse) -> Nil {
  let text = body_text(response) |> unwrap("<not text>")
  println("Status: " <> to_string(response.status))
  println("Body: " <> text)
}
