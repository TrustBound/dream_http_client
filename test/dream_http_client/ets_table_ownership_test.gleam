//// Regression tests: ETS table ownership must not cause silent stream crashes
////
//// The `dream_http_client_ref_mapping` ETS table is created by the
//// `dream_http_client` OTP application in its `start/2` callback. The table
//// is owned by the application master process, which lives for the entire
//// application lifetime. This means:
////
//// - No short-lived process can destroy the table by exiting.
//// - No race condition on table creation (application start is serialized).
//// - No try/catch needed on ETS access (the table is always there).
////
//// The stream tests reproduce the scenario of the original bug report
//// (concurrent streams from expired callers) and verify it can never happen
//// again.

import dream_http_client/client.{
  await_stream, on_stream_end, on_stream_error, start_stream,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/ets_table.{
  clear_test_mappings, owner_is_alive, owner_is_not_self, store_test_mapping,
  test_mapping_exists,
}
import fixtures/mailbox.{take}
import fixtures/mock_server.{get}
import gleam/erlang/process.{new_subject, receive, send, sleep, spawn_unlinked}
import gleam/int.{compare}
import gleam/list.{each, sort}

pub fn tests() -> TestSuite {
  describe("ETS table ownership", [
    group("the ref mapping table", [
      it("exists", fn() {
        // Arrange
        let table_name = "dream_http_client_ref_mapping"

        // Act
        let exists = ets_table.exists()

        // Assert
        exists
        |> should
        |> be_equal(True)
        |> or_fail_with(table_name <> " should exist")
      }),
      it("is not owned by the test process", fn() {
        // Arrange
        let table_name = "dream_http_client_ref_mapping"

        // Act
        let not_self = owner_is_not_self()

        // Assert
        not_self
        |> should
        |> be_equal(True)
        |> or_fail_with(table_name <> " should be owned by the application")
      }),
      it("has a live owner", fn() {
        // Arrange
        let table_name = "dream_http_client_ref_mapping"

        // Act
        let alive = owner_is_alive()

        // Assert
        alive
        |> should
        |> be_equal(True)
        |> or_fail_with(table_name <> " owner should be alive")
      }),
      it("keeps a mapping after the writer process exits", fn() {
        // Arrange
        let done = new_subject()
        spawn_unlinked(fn() {
          store_test_mapping()
          send(done, True)
        })
        let assert Ok(True) = receive(done, 2000)
        sleep(200)

        // Act
        let exists = test_mapping_exists()
        clear_test_mappings()

        // Assert
        exists
        |> should
        |> be_equal(True)
        |> or_fail_with("The mapping should outlive the process that wrote it")
      }),
    ]),
    group("streams", [
      it("a stream from an expired caller completes", fn() {
        // Arrange
        let ends = new_subject()

        // Act
        spawn_unlinked(fn() {
          let request =
            get("/stream/fast")
            |> on_stream_end(fn(_headers) { send(ends, 1) })
            |> on_stream_error(fn(_failure) { send(ends, -1) })
          let assert Ok(_handle) = start_stream(request)
        })
        let results = take(ends, 1, 5000)

        // Assert
        results
        |> should
        |> be_equal([1])
        |> or_fail_with("The stream should end without an error")
      }),
      it("two concurrent streams from expired callers both complete", fn() {
        // Arrange
        let ends = new_subject()

        // Act
        spawn_unlinked(fn() {
          let request =
            get("/stream/fast")
            |> on_stream_end(fn(_headers) { send(ends, 1) })
            |> on_stream_error(fn(_failure) { send(ends, -1) })
          let assert Ok(_handle) = start_stream(request)
        })
        sleep(50)
        spawn_unlinked(fn() {
          let request =
            get("/stream/slow")
            |> on_stream_end(fn(_headers) { send(ends, 2) })
            |> on_stream_error(fn(_failure) { send(ends, -2) })
          let assert Ok(_handle) = start_stream(request)
        })
        let results = take(ends, 2, 15_000) |> sort(compare)

        // Assert
        results
        |> should
        |> be_equal([1, 2])
        |> or_fail_with("Both streams should end without an error")
      }),
      it("three concurrent streams from one caller all complete", fn() {
        // Arrange
        let ends = new_subject()

        // Act
        each([1, 2, 3], fn(id) {
          let request =
            get("/stream/fast")
            |> on_stream_end(fn(_headers) { send(ends, id) })
            |> on_stream_error(fn(_failure) { send(ends, -id) })
          let assert Ok(_handle) = start_stream(request)
          Nil
        })
        let results = take(ends, 3, 5000) |> sort(compare)

        // Assert
        results
        |> should
        |> be_equal([1, 2, 3])
        |> or_fail_with("All three streams should end without an error")
      }),
      it("a new stream works after an earlier stream process exits", fn() {
        // Arrange
        let ends = new_subject()
        let assert Ok(first) = start_stream(get("/stream/fast"))
        await_stream(first)
        let request =
          get("/stream/fast")
          |> on_stream_end(fn(_headers) { send(ends, True) })
          |> on_stream_error(fn(_failure) { send(ends, False) })

        // Act
        let assert Ok(_second) = start_stream(request)
        let end = receive(ends, 5000)

        // Assert
        end
        |> should
        |> be_equal(Ok(True))
        |> or_fail_with("The second stream should end without an error")
      }),
      it("five concurrent streams from expired callers all complete", fn() {
        // Arrange
        let ends = new_subject()

        // Act
        each([1, 2, 3, 4, 5], fn(id) {
          spawn_unlinked(fn() {
            let request =
              get("/stream/fast")
              |> on_stream_end(fn(_headers) { send(ends, id) })
              |> on_stream_error(fn(_failure) { send(ends, -id) })
            let assert Ok(_handle) = start_stream(request)
          })
        })
        let results = take(ends, 5, 15_000) |> sort(compare)

        // Assert
        results
        |> should
        |> be_equal([1, 2, 3, 4, 5])
        |> or_fail_with("All five streams should end without an error")
      }),
    ]),
  ])
}
