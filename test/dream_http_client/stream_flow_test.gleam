//// Flow control of streams: the client reads the response from the server
//// only as fast as the caller takes it, and a recording says what the
//// server really sent.

import dream_http_client/client.{
  HttpFailure, TransportFailure, body_bits, cancel_stream_handle, method,
  on_stream_chunk, on_stream_end, on_stream_error, start_stream, stream_yielder,
}
import dream_http_client/recorder.{
  Record, directory, get_recordings, mode, new, start, stop,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/edge_server.{flood_sent, request, with}
import fixtures/mailbox.{drain}
import fixtures/recorded.{saved_statuses}
import fixtures/temp_directory
import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process.{new_subject, receive, sleep}
import gleam/http.{Put}
import gleam/int.{sum, to_string}
import gleam/list.{length}
import gleam/result.{map, map_error, replace, unwrap}
import gleam/yielder.{fold, take, to_list}

pub fn tests() -> TestSuite {
  describe("stream flow control", [
    group("stream_yielder", [
      it("stops the server while the caller does not read", fn() {
        // Arrange
        use port <- with("flood")
        let _first =
          request(port)
          |> stream_yielder
          |> take(1)
          |> to_list

        // Act
        sleep(500)
        let sent = flood_sent(port)

        // Assert
        sent
        |> should
        |> be_equal(False)
        |> or_fail_with(
          "The server should wait for a caller that does not read",
        )
      }),
      it("reads the whole body when the caller keeps reading", fn() {
        // Arrange
        use port <- with("flood")

        // Act
        let size =
          request(port)
          |> stream_yielder
          |> fold(0, fn(total, chunk) {
            total + { chunk |> map(bytes_tree.byte_size) |> unwrap(0) }
          })

        // Assert
        size
        |> should
        |> be_equal(67_108_864)
        |> or_fail_with("Every byte of the body should arrive")
      }),
    ]),
    group("request bodies", [
      it("send sends the exact bytes of body_bits", fn() {
        // Arrange
        use port <- with("echo_body")

        // Act
        let body =
          request(port)
          |> method(Put)
          |> body_bits(<<255, 0, 254, 1>>)
          |> client.send()
          |> map(fn(response) { response.body })

        // Assert
        body
        |> should
        |> be_equal(Ok(<<255, 0, 254, 1>>))
        |> or_fail_with("The server should get the exact bytes of the body")
      }),
    ]),
    group("error responses", [
      it("stream_yielder reads the whole body of an error response", fn() {
        // Arrange
        use port <- with("error_parts")

        // Act
        let first =
          request(port)
          |> stream_yielder
          |> yielder.first
          |> map(
            map_error(_, fn(failure) {
              case failure {
                HttpFailure(response) -> #(response.status, response.body)
                TransportFailure(_error) -> #(0, <<>>)
              }
            }),
          )
          |> map(replace(_, Nil))

        // Assert
        first
        |> should
        |> be_equal(Ok(Error(#(500, <<"helloworld">>))))
        |> or_fail_with("The error body should arrive whole")
      }),
    ]),
    group("start_stream", [
      it("stops the server while the chunk handler is busy", fn() {
        // Arrange
        use port <- with("flood")
        let assert Ok(handle) =
          request(port)
          |> on_stream_chunk(fn(_data) { sleep(2000) })
          |> start_stream()

        // Act
        sleep(500)
        let sent = flood_sent(port)
        cancel_stream_handle(handle)

        // Assert
        sent
        |> should
        |> be_equal(False)
        |> or_fail_with("The server should wait for a busy chunk handler")
      }),
      it("reads the whole body when the handler returns at once", fn() {
        // Arrange
        use port <- with("flood")
        let sizes = new_subject()
        let ended = new_subject()
        let assert Ok(_handle) =
          request(port)
          |> on_stream_chunk(fn(data) {
            process.send(sizes, bit_array.byte_size(data))
          })
          |> on_stream_end(fn(_headers) { process.send(ended, Nil) })
          |> start_stream()

        // Act
        let assert Ok(Nil) = receive(ended, 20_000)
        let size = drain(sizes) |> sum

        // Assert
        size
        |> should
        |> be_equal(67_108_864)
        |> or_fail_with("Every byte of the body should arrive")
      }),
    ]),
    group("recordings", [
      it("stream_yielder saves the status that the server sent", fn() {
        // Arrange
        use port <- with("created_stream")
        let path = temp_directory.path("flow_yield_status_" <> to_string(port))
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()

        // Act
        let _chunks =
          request(port)
          |> client.recorder(rec)
          |> stream_yielder
          |> to_list
        let assert Ok(Nil) = stop(rec)
        let statuses = saved_statuses(path)

        // Assert
        statuses
        |> should
        |> be_equal(Ok([201]))
        |> or_fail_with("The recording should have the status 201")
      }),
      it("start_stream saves the status that the server sent", fn() {
        // Arrange
        use port <- with("created_stream")
        let path = temp_directory.path("flow_start_status_" <> to_string(port))
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()
        let ended = new_subject()
        let assert Ok(_handle) =
          request(port)
          |> client.recorder(rec)
          |> on_stream_end(fn(_headers) { process.send(ended, Nil) })
          |> start_stream()

        // Act
        let assert Ok(Nil) = receive(ended, 5000)
        let assert Ok(Nil) = stop(rec)
        let statuses = saved_statuses(path)

        // Assert
        statuses
        |> should
        |> be_equal(Ok([201]))
        |> or_fail_with("The recording should have the status 201")
      }),
      it("stream_yielder saves no recording of a stream that failed", fn() {
        // Arrange
        use port <- with("chunk_then_close")
        let path = temp_directory.path("flow_yield_failed_" <> to_string(port))
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()

        // Act
        let _chunks =
          request(port)
          |> client.recorder(rec)
          |> stream_yielder
          |> take(2)
          |> to_list
        let saved = get_recordings(rec) |> length
        let assert Ok(Nil) = stop(rec)

        // Assert
        saved
        |> should
        |> be_equal(0)
        |> or_fail_with("A stream that failed should not be saved")
      }),
      it("start_stream saves no recording of a stream that failed", fn() {
        // Arrange
        use port <- with("chunk_then_close")
        let path = temp_directory.path("flow_start_failed_" <> to_string(port))
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()
        let failed = new_subject()
        let assert Ok(_handle) =
          request(port)
          |> client.recorder(rec)
          |> on_stream_error(fn(_failure) { process.send(failed, Nil) })
          |> start_stream()

        // Act
        let assert Ok(Nil) = receive(failed, 5000)
        let saved = get_recordings(rec) |> length
        let assert Ok(Nil) = stop(rec)

        // Assert
        saved
        |> should
        |> be_equal(0)
        |> or_fail_with("A stream that failed should not be saved")
      }),
    ]),
  ])
}
