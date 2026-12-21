//// Guide: Getting started, steps 2 and 3
////
//// A small client for one endpoint of an API: it sends the request,
//// checks the answer and decodes its JSON into a Gleam type.

import dream_http_client/client.{
  type ClientRequest, type SendError, type TransportError, RequestError,
  ResponseError, host, new, path, port, scheme, send, transport_error_to_string,
}
import gleam/dynamic/decode.{type Decoder, bool, field, string}
import gleam/http.{Http}
import gleam/int.{to_string}
import gleam/json.{type DecodeError, parse_bits}
import gleam/result.{map_error, try}

pub type Greeting {
  Greeting(message: String, success: Bool)
}

pub type ApiError {
  /// The request did not get an answer: no connection, a timeout, a
  /// connection that closed.
  Unreachable(error: TransportError)
  /// The server answered with a status of 400 or more.
  BadStatus(status: Int)
  /// The server answered 2xx, but the body is not the JSON we expect.
  BadBody(error: DecodeError)
}

/// The base request of the API: its scheme, host and port. Every endpoint
/// function starts from it, so one place says where the API lives.
pub fn local_api() -> ClientRequest {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
}

pub fn fetch_greeting(api: ClientRequest) -> Result(Greeting, ApiError) {
  use response <- try(
    api
    |> path("/json")
    |> send()
    |> map_error(to_api_error),
  )
  parse_bits(response.body, greeting_decoder())
  |> map_error(BadBody)
}

/// A message about the error, for a log or for the person who waits.
pub fn describe_api_error(error: ApiError) -> String {
  case error {
    Unreachable(error: transport_error) ->
      "Cannot reach the API: " <> transport_error_to_string(transport_error)
    BadStatus(status: status) -> "The API answered " <> to_string(status)
    BadBody(error: _) -> "The API sent a body that is not a greeting"
  }
}

fn to_api_error(error: SendError) -> ApiError {
  case error {
    ResponseError(response: response) -> BadStatus(status: response.status)
    RequestError(error: transport_error) -> Unreachable(error: transport_error)
  }
}

fn greeting_decoder() -> Decoder(Greeting) {
  use message <- field("message", string)
  use success <- field("success", bool)
  decode.success(Greeting(message: message, success: success))
}
