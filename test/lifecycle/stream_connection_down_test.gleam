//// Tests that a stream ends at once when its gun connection process dies.
////
//// gun leaves watching the connection process to its caller: a process
//// that is killed or crashes sends no message of its own. These tests kill
//// the pooled gun process under an open stream, as a crash inside gun
//// would, and check that the stream fails with `ProcessDown` at once
//// instead of waiting for its timeout.
////
//// Each test restarts the application, so the pool holds only the
//// connection of the stream under test.

import dream_http_client/client
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/application.{kill_connections, restart_application}
import fixtures/mock_server
import gleam/erlang/process
import gleam/list
import gleam/yielder

pub fn tests() -> TestSuite {
  describe("a stream and its connection", [
    it(
      "fails at once when its connection process dies, read with stream_yielder",
      fn() {
        // Arrange
        restart_application()
        let request = mock_server.get("/stream/slow") |> client.timeout(10_000)
        let assert yielder.Next(_first_chunk, rest) =
          client.stream_yielder(request) |> yielder.step
        let _killed = kill_connections(mock_server.port())

        // Act
        let next = yielder.first(rest)

        // Assert
        next
        |> should
        |> be_equal(
          Ok(
            Error(client.TransportFailure(client.ProcessDown(reason: "killed"))),
          ),
        )
        |> or_fail_with(
          "The stream should fail with ProcessDown, not wait for its timeout",
        )
      },
    ),
    it(
      "fails at once when its connection process dies, read with callbacks",
      fn() {
        // Arrange
        restart_application()
        let chunks = process.new_subject()
        let failures = process.new_subject()
        let request =
          mock_server.get("/stream/slow")
          |> client.timeout(10_000)
          |> client.on_stream_chunk(fn(chunk) { process.send(chunks, chunk) })
          |> client.on_stream_error(fn(failure) {
            process.send(failures, failure)
          })
        let assert Ok(_handle) = client.start_stream(request)
        let assert Ok(_first_chunk) = process.receive(chunks, 5000)
        let _killed = kill_connections(mock_server.port())

        // Act
        let failure = process.receive(failures, 5000)

        // Assert
        failure
        |> should
        |> be_equal(
          Ok(client.TransportFailure(client.ProcessDown(reason: "killed"))),
        )
        |> or_fail_with(
          "The stream should fail with ProcessDown, not wait for its timeout",
        )
      },
    ),
    it("keeps its connection when it lasts longer than the idle timeout", fn() {
      // Arrange
      restart_application()
      client.transport_config()
      |> client.idle_timeout(200)
      |> client.configure_transport()
      let request = mock_server.get("/stream/slow") |> client.timeout(10_000)

      // Act
      let last_item =
        client.stream_yielder(request) |> yielder.to_list |> list.last
      client.transport_config() |> client.configure_transport()

      // Assert
      last_item
      |> should
      |> be_ok()
      |> be_ok()
      |> or_fail_with("The last item of the stream should be a chunk")
    }),
  ])
}
