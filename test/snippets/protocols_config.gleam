//// Demonstrates using HTTP/2 over cleartext (h2c) with protocol preference.

import dream_http_client/client.{
  type HttpResponse, type SendError, Http2Only, host, new, path, port, protocols,
  scheme, send,
}
import gleam/http.{Http}

pub fn h2c_request() -> Result(HttpResponse, SendError) {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/text")
  |> protocols(Http2Only)
  |> send()
}
