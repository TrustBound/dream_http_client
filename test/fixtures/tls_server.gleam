//// A mist server over TLS, with test certificates, for the certificate
//// authority tests.

import dream_http_client/client.{
  type ClientRequest, apply_transport_config, host, method, scheme,
  set_default_certificate_authority_file, transport_config,
}
import gleam/bytes_tree.{from_string}
import gleam/erlang/process.{type Pid, sleep}
import gleam/http.{Get, Https}
import gleam/http/request.{type Request}
import gleam/http/response.{type Response, set_body, set_header}
import gleam/int.{to_string}
import mist.{type Connection, type ResponseData, Bytes, bind, start, with_tls}

/// The certificate files of one test server.
pub type Certificates {
  Certificates(
    port: Int,
    certificate_authority: String,
    other_certificate_authority: String,
  )
}

/// Start a TLS server on `localhost:<port>` that answers `GET /tls` with
/// `hello over tls`, `GET /tls/slow` with the same text after 300 ms, and
/// any other request with status 404. The server offers HTTP/2 through ALPN.
/// Run `body`, stop the server, and return what `body` returned. The port is
/// closed when this function returns. Each port gets its own certificates,
/// so one test never reuses the server or the pooled connection of another
/// test.
pub fn with(port: Int, body: fn(Certificates) -> a) -> a {
  let #(certfile, keyfile, certificate_authority, other) =
    write_certificates("build/test_tls/" <> to_string(port))
  let assert Ok(started) =
    mist.new(handle)
    |> bind("localhost")
    |> mist.port(port)
    |> with_tls(certfile:, keyfile:)
    |> start
  let result = body(Certificates(port, certificate_authority, other))
  stop_supervisor(started.pid)
  result
}

/// Run `body` with `path` as the client-wide default certificate authority
/// file, then put the default transport configuration back.
pub fn with_default_certificate_authority_file(
  path: String,
  body: fn() -> a,
) -> a {
  transport_config()
  |> set_default_certificate_authority_file(path)
  |> apply_transport_config()
  let result = body()
  apply_transport_config(transport_config())
  result
}

/// A GET request to `https://localhost:<port>/tls`.
pub fn request(port: Int) -> ClientRequest {
  client.new()
  |> method(Get)
  |> scheme(Https)
  |> host("localhost")
  |> client.port(port)
  |> client.path("/tls")
}

fn handle(request: Request(Connection)) -> Response(ResponseData) {
  case request.method, request.path {
    Get, "/tls" -> hello()
    Get, "/tls/slow" -> get_slow_response()
    _, _ ->
      response.new(404)
      |> set_body(Bytes(bytes_tree.new()))
  }
}

fn hello() -> Response(ResponseData) {
  response.new(200)
  |> set_header("content-type", "text/plain; charset=utf-8")
  |> set_body(Bytes(from_string("hello over tls")))
}

@external(erlang, "certificate_authority_ffi", "write_certificates")
fn write_certificates(directory: String) -> #(String, String, String, String)

@external(erlang, "certificate_authority_ffi", "stop_supervisor")
fn stop_supervisor(supervisor: Pid) -> Nil

fn get_slow_response() -> Response(ResponseData) {
  sleep(300)
  hello()
}
