//// Tests of the client-wide default certificate authority file over
//// HTTPS. The default is part of the global transport configuration, so
//// these tests run with the lifecycle suites, one test at a time: a test
//// beside them that sends with no file would trust the default too.
//// `tls_server.with_default_certificate_authority_file` puts the default
//// configuration back.

import dream_http_client/client.{send, set_certificate_authority_file}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/tls_server.{with, with_default_certificate_authority_file}
import gleam/result.{map}

pub fn tests() -> TestSuite {
  describe("default certificate authority", [
    it("send uses the default certificate authority file", fn() {
      // Arrange
      use certificates <- with(19_963)
      use <- with_default_certificate_authority_file(
        certificates.certificate_authority,
      )
      let request = tls_server.request(certificates.port)

      // Act
      let body = send(request) |> map(fn(r) { r.body })

      // Assert
      body
      |> should
      |> be_equal(Ok(<<"hello over tls">>))
      |> or_fail_with("The default authority file should be used")
    }),
    it("the request file wins over the default file", fn() {
      // Arrange
      use certificates <- with(19_964)
      use <- with_default_certificate_authority_file(
        certificates.other_certificate_authority,
      )
      let request =
        tls_server.request(certificates.port)
        |> set_certificate_authority_file(certificates.certificate_authority)

      // Act
      let body = send(request) |> map(fn(r) { r.body })

      // Assert
      body
      |> should
      |> be_equal(Ok(<<"hello over tls">>))
      |> or_fail_with("The request authority file should win")
    }),
  ])
}
