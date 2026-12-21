//// Tests for stream error reason decoding robustness
////
//// Verifies that the HTTP client can decode error reasons from gun
//// regardless of the error format: transport-level errors (atoms/tuples),
//// non-UTF-8 response bodies, and connection failures. Both the
//// message-based (start_stream) and pull-based (stream_yielder) paths are
//// tested.

import dream_http_client/client.{
  ConnectFailed, HttpFailure, RemoteClosed, RequestError, ResponseError,
  TransportFailure, on_stream_error, start_stream, stream_failure_to_string,
  stream_yielder, timeout,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/mock_server.{closed_port, get}
import gleam/erlang/process.{new_subject, receive}
import gleam/list
import gleam/result
import gleam/yielder.{take, to_list}

pub fn tests() -> TestSuite {
  describe("stream error decoding", [
    group("connection refused", [
      it("start_stream passes ConnectFailed to on_stream_error", fn() {
        // Arrange
        let errors = new_subject()
        let request =
          closed_port("/anything")
          |> timeout(10_000)
          |> on_stream_error(fn(failure) { process.send(errors, failure) })

        // Act
        let assert Ok(_handle) = start_stream(request)
        let failure = receive(errors, 10_000)

        // Assert
        failure
        |> should
        |> be_equal(Ok(TransportFailure(ConnectFailed("Connection refused"))))
        |> or_fail_with("on_stream_error should get ConnectFailed")
      }),
      it("stream_yielder yields ConnectFailed", fn() {
        // Arrange
        let request = closed_port("/anything") |> timeout(10_000)

        // Act
        let results = stream_yielder(request) |> yielder.first

        // Assert
        results
        |> should
        |> be_equal(
          Ok(Error(TransportFailure(ConnectFailed("Connection refused")))),
        )
        |> or_fail_with("The yielder should yield one ConnectFailed")
      }),
      it("send returns a RequestError with ConnectFailed", fn() {
        // Arrange
        let request = closed_port("/anything") |> timeout(10_000)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(Error(RequestError(ConnectFailed("Connection refused"))))
        |> or_fail_with("send should return ConnectFailed")
      }),
    ]),
    group("connection dropped mid-stream", [
      it("start_stream passes RemoteClosed to on_stream_error", fn() {
        // Arrange
        let errors = new_subject()
        let request =
          get("/stream/drop")
          |> on_stream_error(fn(failure) { process.send(errors, failure) })

        // Act
        let assert Ok(_handle) = start_stream(request)
        let failure = receive(errors, 10_000)

        // Assert
        failure
        |> should
        |> be_equal(Ok(TransportFailure(RemoteClosed)))
        |> or_fail_with("on_stream_error should get RemoteClosed")
      }),
      it("stream_yielder ends with RemoteClosed", fn() {
        // Arrange
        let request = get("/stream/drop")

        // Act
        let last =
          stream_yielder(request)
          |> take(10)
          |> to_list
          |> list.last

        // Assert
        last
        |> should
        |> be_equal(Ok(Error(TransportFailure(RemoteClosed))))
        |> or_fail_with("The last item should be the dropped stream error")
      }),
    ]),
    group("non-UTF-8 error body", [
      it("start_stream passes the 400 response to on_stream_error", fn() {
        // Arrange
        let errors = new_subject()
        let request =
          get("/non-utf8-error")
          |> on_stream_error(fn(failure) {
            process.send(errors, stream_failure_to_string(failure))
          })

        // Act
        let assert Ok(_handle) = start_stream(request)
        let reason = receive(errors, 5000)

        // Assert
        reason
        |> should
        |> be_equal(Ok("HTTP 400: <11 bytes, not UTF-8>"))
        |> or_fail_with("on_stream_error should get the 400 response")
      }),
      it("stream_yielder yields the 400 response", fn() {
        // Arrange
        let request = get("/non-utf8-error")

        // Act
        let first =
          stream_yielder(request)
          |> yielder.first
          |> result.map(fn(item) {
            result.map_error(item, stream_failure_to_string)
          })

        // Assert
        first
        |> should
        |> be_equal(Ok(Error("HTTP 400: <11 bytes, not UTF-8>")))
        |> or_fail_with("The yielder should yield the 400 response")
      }),
      it("start_stream gives on_stream_error the exact body bytes", fn() {
        // Arrange
        let errors = new_subject()
        let request =
          get("/non-utf8-error")
          |> on_stream_error(fn(failure) {
            case failure {
              HttpFailure(response) ->
                process.send(errors, #(response.status, response.body))
              TransportFailure(_error) -> process.send(errors, #(0, <<>>))
            }
          })

        // Act
        let assert Ok(_handle) = start_stream(request)
        let failure = receive(errors, 5000)

        // Assert
        failure
        |> should
        |> be_equal(Ok(#(400, <<"Error: ", 192, 193, 254, 255>>)))
        |> or_fail_with("on_stream_error should get the exact bytes")
      }),
      it("stream_yielder yields the exact body bytes of the 400", fn() {
        // Arrange
        let request = get("/non-utf8-error")

        // Act
        let first =
          stream_yielder(request)
          |> yielder.first
          |> result.map(fn(item) {
            result.map_error(item, fn(failure) {
              case failure {
                HttpFailure(response) -> #(response.status, response.body)
                TransportFailure(_error) -> #(0, <<>>)
              }
            })
            |> result.replace(Nil)
          })

        // Assert
        first
        |> should
        |> be_equal(Ok(Error(#(400, <<"Error: ", 192, 193, 254, 255>>))))
        |> or_fail_with("The yielder should yield the exact bytes")
      }),
      it("send returns a ResponseError with the raw 400 body", fn() {
        // Arrange
        let request = get("/non-utf8-error")

        // Act
        let result =
          client.send(request)
          |> result.map_error(fn(error) {
            case error {
              ResponseError(response) -> Ok(#(response.status, response.body))
              RequestError(transport) -> Error(transport)
            }
          })

        // Assert
        result
        |> should
        |> be_equal(Error(Ok(#(400, <<"Error: ", 192, 193, 254, 255>>))))
        |> or_fail_with("send should return the 400 response with its bytes")
      }),
    ]),
  ])
}
