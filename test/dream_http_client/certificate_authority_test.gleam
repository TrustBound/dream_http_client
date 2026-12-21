//// Certificate authority settings over HTTPS
////
//// Each test starts a mist server with a test certificate signed by a test
//// certificate authority, then checks which requests trust it. Covers the
//// per-request setting, the client-wide default, and all three execution
//// modes (send, stream_yielder, start_stream).

import dream_http_client/client.{
  Http2Only, certificate_authority_file, on_stream_chunk, on_stream_end,
  on_stream_error, protocols, start_stream, stream_yielder,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/mailbox.{drain_bits}
import fixtures/tls_server.{with}
import gleam/bytes_tree.{concat, to_bit_array}
import gleam/erlang/process.{new_subject, receive}
import gleam/result.{all, is_error, map}
import gleam/yielder.{to_list}

pub fn tests() -> TestSuite {
  describe("certificate authority", [
    it("send trusts a server signed by the certificate authority file", fn() {
      // Arrange
      use certificates <- with(19_960)
      let request =
        tls_server.request(certificates.port)
        |> certificate_authority_file(certificates.certificate_authority)

      // Act
      let body = client.send(request) |> map(fn(r) { r.body })

      // Assert
      body
      |> should
      |> be_equal(Ok(<<"hello over tls">>))
      |> or_fail_with("The server should be trusted")
    }),
    it("send rejects a server from an unknown certificate authority", fn() {
      // Arrange
      use certificates <- with(19_961)
      let request = tls_server.request(certificates.port)

      // Act
      let failed = client.send(request) |> is_error

      // Assert
      failed
      |> should
      |> be_equal(True)
      |> or_fail_with("A server from an unknown authority should be rejected")
    }),
    it("send rejects a server from another certificate authority", fn() {
      // Arrange
      use certificates <- with(19_962)
      let request =
        tls_server.request(certificates.port)
        |> certificate_authority_file(certificates.other_certificate_authority)

      // Act
      let failed = client.send(request) |> is_error

      // Assert
      failed
      |> should
      |> be_equal(True)
      |> or_fail_with("A server from another authority should be rejected")
    }),
    it("send fails when the certificate authority file is missing", fn() {
      // Arrange
      use certificates <- with(19_965)
      let request =
        tls_server.request(certificates.port)
        |> certificate_authority_file("build/test_tls/missing.pem")

      // Act
      let failed = client.send(request) |> is_error

      // Assert
      failed
      |> should
      |> be_equal(True)
      |> or_fail_with("A missing authority file should fail the request")
    }),
    it("send uses HTTP/2 over TLS with the certificate authority file", fn() {
      // Arrange
      use certificates <- with(19_966)
      let request =
        tls_server.request(certificates.port)
        |> protocols(Http2Only)
        |> certificate_authority_file(certificates.certificate_authority)

      // Act
      let body = client.send(request) |> map(fn(r) { r.body })

      // Assert
      body
      |> should
      |> be_equal(Ok(<<"hello over tls">>))
      |> or_fail_with("HTTP/2 over TLS should trust the server")
    }),
    it("stream_yielder trusts the certificate authority file", fn() {
      // Arrange
      use certificates <- with(19_967)
      let request =
        tls_server.request(certificates.port)
        |> certificate_authority_file(certificates.certificate_authority)

      // Act
      let body =
        stream_yielder(request)
        |> to_list
        |> all
        |> map(fn(chunks) { concat(chunks) |> to_bit_array })

      // Assert
      body
      |> should
      |> be_equal(Ok(<<"hello over tls">>))
      |> or_fail_with("The stream should trust the server")
    }),
    it("start_stream trusts the certificate authority file", fn() {
      // Arrange
      use certificates <- with(19_968)
      let chunks = new_subject()
      let ended = new_subject()
      let request =
        tls_server.request(certificates.port)
        |> certificate_authority_file(certificates.certificate_authority)
        |> on_stream_chunk(fn(data) { process.send(chunks, data) })
        |> on_stream_end(fn(_headers) { process.send(ended, True) })
        |> on_stream_error(fn(_failure) { process.send(ended, False) })
      let assert Ok(_handle) = start_stream(request)

      // Act
      let end = receive(ended, 10_000)
      let body = drain_bits(chunks)

      // Assert
      #(end, body)
      |> should
      |> be_equal(#(Ok(True), <<"hello over tls">>))
      |> or_fail_with("The stream callbacks should get the body")
    }),
  ])
}
