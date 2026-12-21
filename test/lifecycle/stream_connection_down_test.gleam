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

import dream_http_client/client.{
  ProcessDown, TransportFailure, apply_transport_config, set_chunk_handler,
  set_error_handler, set_idle_timeout, start_stream, stream_yielder, timeout,
  transport_config,
}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/application.{kill_connections, restart_application}
import fixtures/mock_server.{get, port}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/list.{last}
import gleam/yielder.{Next, first, step, to_list}

pub fn tests() -> TestSuite {
  describe("a stream and its connection", [
    it(
      "fails at once when its connection process dies, read with stream_yielder",
      fn() {
        // Arrange
        restart_application()
        let request = get("/stream/slow") |> timeout(10_000)
        let assert Next(_first_chunk, rest) = stream_yielder(request) |> step
        let _killed = kill_connections(port())

        // Act
        let next = first(rest)

        // Assert
        next
        |> should
        |> be_equal(Ok(Error(TransportFailure(ProcessDown(reason: "killed")))))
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
        let chunks = new_subject()
        let failures = new_subject()
        let request =
          get("/stream/slow")
          |> timeout(10_000)
          |> set_chunk_handler(fn(chunk) { send(chunks, chunk) })
          |> set_error_handler(fn(failure) { send(failures, failure) })
        let _handle = start_stream(request)
        let assert Ok(_first_chunk) = receive(chunks, 5000)
        let _killed = kill_connections(port())

        // Act
        let failure = receive(failures, 5000)

        // Assert
        failure
        |> should
        |> be_equal(Ok(TransportFailure(ProcessDown(reason: "killed"))))
        |> or_fail_with(
          "The stream should fail with ProcessDown, not wait for its timeout",
        )
      },
    ),
    it("keeps its connection when it lasts longer than the idle timeout", fn() {
      // Arrange
      restart_application()
      transport_config()
      |> set_idle_timeout(200)
      |> apply_transport_config()
      let request = get("/stream/slow") |> timeout(10_000)

      // Act
      let last_item = stream_yielder(request) |> to_list |> last
      transport_config() |> apply_transport_config()

      // Assert
      last_item
      |> should
      |> be_ok()
      |> be_ok()
      |> or_fail_with("The last item of the stream should be a chunk")
    }),
  ])
}
