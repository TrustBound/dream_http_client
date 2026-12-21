//// Shared fixtures for the tests that talk to the local mock server.
////
//// The test entry point starts `dream_mock_server` on `port()` before any
//// test runs. Set `MOCK_SERVER_PORT` to use a different port.

import dream_http_client/client.{type ClientRequest, host, new, scheme}
import gleam/http.{type Method, Get, Http}
import gleam/int.{parse}
import gleam/result.{unwrap}

/// The port of the local mock server: `MOCK_SERVER_PORT`, or 9876.
pub fn port() -> Int {
  get_env("MOCK_SERVER_PORT", "9876")
  |> parse
  |> unwrap(9876)
}

/// A GET request to `path` on the local mock server, over plain HTTP.
pub fn get(path: String) -> ClientRequest {
  request(Get, path)
}

/// A request with `method` to `path` on the local mock server.
pub fn request(method: Method, path: String) -> ClientRequest {
  new()
  |> client.method(method)
  |> scheme(Http)
  |> host("localhost")
  |> client.port(port())
  |> client.path(path)
}

/// A GET request to a closed port (1), so the connection is refused.
pub fn closed_port(path: String) -> ClientRequest {
  new()
  |> client.method(Get)
  |> scheme(Http)
  |> host("localhost")
  |> client.port(1)
  |> client.path(path)
}

@external(erlang, "env_ffi", "get_env")
fn get_env(name: String, default: String) -> String
