//// Tests that stop and start the application and its connection manager.
////
//// The application starts before coverage starts, so these tests start it
//// again while coverage runs. They change state that every request uses,
//// so the test entry point runs this suite last, one test at a time.

import dream_http_client/client.{
  LogDebug, LogError, LogNone, configure_transport, idle_timeout, log_level,
  send, transport_config,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/application.{
  await_connection_count, client_log_level, restart_application,
  restart_connection_manager, send_unknown_messages,
}
import fixtures/mock_server.{get}
import gleam/result.{map}

pub fn tests() -> TestSuite {
  describe("application lifecycle", [
    it("serves requests after a restart, with no transport config", fn() {
      // Arrange
      restart_application()

      // Act
      let status = send(get("/text")) |> map(fn(r) { r.status })

      // Assert
      status
      |> should
      |> be_equal(Ok(200))
      |> or_fail_with("A restarted application should serve requests")
    }),
    it("starts with the warning log level", fn() {
      // Arrange
      restart_application()

      // Act
      let level = client_log_level()

      // Assert
      level
      |> should
      |> be_equal("warning")
      |> or_fail_with("The application should start at the warning level")
    }),
    it("sets the debug log level", fn() {
      // Arrange
      let config = transport_config() |> log_level(LogDebug)

      // Act
      configure_transport(config)
      let level = client_log_level()
      configure_transport(transport_config())

      // Assert
      level
      |> should
      |> be_equal("debug")
      |> or_fail_with("LogDebug should set the debug level")
    }),
    it("sets the error log level", fn() {
      // Arrange
      let config = transport_config() |> log_level(LogError)

      // Act
      configure_transport(config)
      let level = client_log_level()
      configure_transport(transport_config())

      // Assert
      level
      |> should
      |> be_equal("error")
      |> or_fail_with("LogError should set the error level")
    }),
    it("turns logging off", fn() {
      // Arrange
      let config = transport_config() |> log_level(LogNone)

      // Act
      configure_transport(config)
      let level = client_log_level()
      configure_transport(transport_config())

      // Assert
      level
      |> should
      |> be_equal("none")
      |> or_fail_with("LogNone should turn logging off")
    }),
    it("serves requests after an unknown cast and message", fn() {
      // Arrange
      configure_transport(transport_config())
      send_unknown_messages()

      // Act
      let status = send(get("/text")) |> map(fn(r) { r.status })

      // Assert
      status
      |> should
      |> be_equal(Ok(200))
      |> or_fail_with("Unknown messages should not stop the manager")
    }),
    it("closes connections that stay idle", fn() {
      // Arrange
      transport_config()
      |> idle_timeout(50)
      |> configure_transport()
      restart_connection_manager()

      // Act
      let _ = send(get("/text"))
      let count = await_connection_count(0, 3000)
      configure_transport(transport_config())
      restart_connection_manager()

      // Assert
      count
      |> should
      |> be_equal(0)
      |> or_fail_with("An idle connection should be closed")
    }),
  ])
}
