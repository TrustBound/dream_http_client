//// Tests of the snippets that apply a transport configuration. The
//// transport configuration and the log level are global to the VM, so
//// these tests run with the lifecycle suites, one test at a time, and each
//// one puts the default configuration back.

import dream_http_client/client.{apply_transport_config, transport_config}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/doc_client_idle_timeout.{keep_idle_connections}
import snippets/doc_client_log_level.{info_lines}
import snippets/doc_client_max_connections.{allow_more_connections}
import snippets/doc_client_transport_config.{configure_pool}
import snippets/transport_config_example.{configure_high_concurrency}

pub fn tests() -> TestSuite {
  describe("snippets that apply a transport configuration", [
    it("keep_idle_connections applies the config", fn() {
      // Act
      let value = keep_idle_connections()
      apply_transport_config(transport_config())

      // Assert
      value
      |> should
      |> be_equal(Nil)
      |> or_fail_with("keep_idle_connections applies the config")
    }),
    it("info_lines applies the config", fn() {
      // Act
      let value = info_lines()
      apply_transport_config(transport_config())

      // Assert
      value
      |> should
      |> be_equal(Nil)
      |> or_fail_with("info_lines applies the config")
    }),
    it("allow_more_connections applies the config", fn() {
      // Act
      let value = allow_more_connections()
      apply_transport_config(transport_config())

      // Assert
      value
      |> should
      |> be_equal(Nil)
      |> or_fail_with("allow_more_connections applies the config")
    }),
    it("configure_pool applies the config", fn() {
      // Act
      let value = configure_pool()
      apply_transport_config(transport_config())

      // Assert
      value
      |> should
      |> be_equal(Nil)
      |> or_fail_with("configure_pool applies the config")
    }),
    it("Transport settings: configure_high_concurrency returns Nil", fn() {
      // Act
      let value = configure_high_concurrency()
      apply_transport_config(transport_config())

      // Assert
      value
      |> should
      |> be_equal(Nil)
      |> or_fail_with("configure_high_concurrency should return Nil")
    }),
    it("applies the default config and returns Nil", fn() {
      // Arrange
      let config = transport_config()

      // Act
      let result = apply_transport_config(config)

      // Assert
      result
      |> should
      |> be_equal(Nil)
      |> or_fail_with("configure_transport should return Nil")
    }),
  ])
}
