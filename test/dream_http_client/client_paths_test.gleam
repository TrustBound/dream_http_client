//// Client paths that the feature tests do not reach: other methods,
//// protocols, default ports, timeouts, streams with no callbacks, and the
//// recorder edge cases.

import dream_http_client/client.{
  ConnectFailed, Http2Preferred, RequestError, ResponseError, TimedOut,
  TransportFailure, Unexpected, await_stream, certificate_authority_file, host,
  is_stream_active, on_stream_end, on_stream_error, protocols, scheme,
  start_stream, stream_yielder, timeout,
}
import dream_http_client/recorder.{
  Playback, Record, directory, mode, start, stop,
}
import dream_http_client/recording.{
  BlockingResponse, Chunk, Recording, StreamingResponse,
}
import dream_http_client/storage.{load_recordings, save_recording_immediately}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/mock_server.{closed_port, get}
import fixtures/recorded.{ok_response, text_recording, text_request}
import fixtures/temp_directory
import fixtures/tls_server.{with}
import gleam/bit_array.{concat}
import gleam/erlang/process.{new_subject, receive, sleep}
import gleam/http.{Connect, Head, Http, Options, Other, Trace}
import gleam/list
import gleam/result
import gleam/yielder.{first, take, to_list}

pub fn tests() -> TestSuite {
  describe("client paths", [
    group("methods", [
      it("sends the Head method", fn() {
        // Arrange
        let request = mock_server.request(Head, "/nowhere")

        // Act
        let value = case client.send(request) {
          Error(ResponseError(response: response)) ->
            Ok(#(response.status, response.body))
          Ok(_) | Error(_) -> Error(Nil)
        }

        // Assert
        value
        |> should
        |> be_equal(Ok(#(404, <<>>)))
        |> or_fail_with("The method should reach the server and get its 404")
      }),
      it("sends the Options method", fn() {
        // Arrange
        let request = mock_server.request(Options, "/nowhere")

        // Act
        let value = case client.send(request) {
          Error(ResponseError(response: response)) ->
            Ok(#(response.status, response.body))
          Ok(_) | Error(_) -> Error(Nil)
        }

        // Assert
        value
        |> should
        |> be_equal(Ok(#(404, <<"Route not found">>)))
        |> or_fail_with("The method should reach the server and get its 404")
      }),
      it("sends the Trace method", fn() {
        // Arrange
        let request = mock_server.request(Trace, "/nowhere")

        // Act
        let value = case client.send(request) {
          Error(ResponseError(response: response)) ->
            Ok(#(response.status, response.body))
          Ok(_) | Error(_) -> Error(Nil)
        }

        // Assert
        value
        |> should
        |> be_equal(Ok(#(404, <<"Route not found">>)))
        |> or_fail_with("The method should reach the server and get its 404")
      }),
      it("sends the Connect method", fn() {
        // Arrange
        let request = mock_server.request(Connect, "/nowhere")

        // Act
        let value = case client.send(request) {
          Error(ResponseError(response: response)) ->
            Ok(#(response.status, response.body))
          Ok(_) | Error(_) -> Error(Nil)
        }

        // Assert
        value
        |> should
        |> be_equal(Ok(#(404, <<"Route not found">>)))
        |> or_fail_with("The method should reach the server and get its 404")
      }),
      it("sends the Other(PURGE) method", fn() {
        // Arrange
        let request = mock_server.request(Other("PURGE"), "/nowhere")

        // Act
        let value = case client.send(request) {
          Error(ResponseError(response: response)) ->
            Ok(#(response.status, response.body))
          Ok(_) | Error(_) -> Error(Nil)
        }

        // Assert
        value
        |> should
        |> be_equal(Ok(#(404, <<"Route not found">>)))
        |> or_fail_with("The method should reach the server and get its 404")
      }),
    ]),
    group("connections and streams", [
      it("send uses Http2Preferred over TLS", fn() {
        // Arrange
        use certificates <- with(19_969)
        let request =
          tls_server.request(certificates.port)
          |> protocols(Http2Preferred)
          |> certificate_authority_file(certificates.certificate_authority)

        // Act
        let value = client.send(request) |> result.map(fn(r) { r.body })

        // Assert
        value
        |> should
        |> be_equal(Ok(<<"hello over tls">>))
        |> or_fail_with("Http2Preferred should work over TLS")
      }),
      it("send with no port uses the default port", fn() {
        // Arrange
        let request =
          client.new()
          |> scheme(Http)
          |> host("localhost")
          |> client.path("/")

        // Act
        let value = client.send(request)

        // Assert
        value
        |> should
        |> be_equal(Error(RequestError(ConnectFailed("Connection refused"))))
        |> or_fail_with("Nothing listens on port 80 in the tests")
      }),
      it("stream_yielder with no port uses the default port", fn() {
        // Arrange
        let request =
          client.new()
          |> scheme(Http)
          |> host("localhost")
          |> client.path("/")

        // Act
        let value = stream_yielder(request) |> first

        // Assert
        value
        |> should
        |> be_equal(
          Ok(Error(TransportFailure(ConnectFailed("Connection refused")))),
        )
        |> or_fail_with("Nothing listens on port 80 in the tests")
      }),
      it("start_stream reports a timeout", fn() {
        // Arrange
        let errors = new_subject()
        let request =
          get("/stream/slow")
          |> timeout(100)
          |> on_stream_error(fn(failure) { process.send(errors, failure) })

        // Act
        let assert Ok(_handle) = start_stream(request)
        let value = receive(errors, 5000)

        // Assert
        value
        |> should
        |> be_equal(Ok(TransportFailure(TimedOut(100))))
        |> or_fail_with("A slow stream should time out")
      }),
      it("start_stream with no callbacks completes", fn() {
        // Arrange
        let request = get("/stream/fast")

        // Act
        let assert Ok(handle) = start_stream(request)
        await_stream(handle)
        let value = is_stream_active(handle)

        // Assert
        value
        |> should
        |> be_equal(False)
        |> or_fail_with("A stream with no callbacks should still finish")
      }),
      it("start_stream with no error callback ends after an error", fn() {
        // Arrange
        let request = closed_port("/")

        // Act
        let assert Ok(handle) = start_stream(request)
        await_stream(handle)
        let value = is_stream_active(handle)

        // Assert
        value
        |> should
        |> be_equal(False)
        |> or_fail_with("A failed stream with no callback should still finish")
      }),
      it("start_stream with no error callback ends after a timeout", fn() {
        // Arrange
        let request = get("/stream/slow") |> timeout(100)

        // Act
        let assert Ok(handle) = start_stream(request)
        await_stream(handle)
        let value = is_stream_active(handle)

        // Assert
        value
        |> should
        |> be_equal(False)
        |> or_fail_with(
          "A timed out stream with no callback should still finish",
        )
      }),
    ]),
    group("recorder edge cases", [
      it("stream_yielder yields an error for an ambiguous recording", fn() {
        // Arrange
        let path = temp_directory.path("cp_yield_ambiguous")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(request: text_request(), response: ok_response("one")),
            "first",
          )
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(request: text_request(), response: ok_response("two")),
            "second",
          )
        let assert Ok(rec) =
          recorder.new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let value =
          get("/text")
          |> client.recorder(rec)
          |> stream_yielder
          |> to_list
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal([
          Error(
            TransportFailure(Unexpected(
              "Ambiguous recording match for key: GEThttp://localhost:9876/text (2 recordings)",
            )),
          ),
        ])
        |> or_fail_with("An ambiguous match should be one error")
      }),
      it("start_stream passes an ambiguous recording to on_stream_error", fn() {
        // Arrange
        let path = temp_directory.path("cp_start_ambiguous")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(request: text_request(), response: ok_response("one")),
            "first",
          )
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(request: text_request(), response: ok_response("two")),
            "second",
          )
        let assert Ok(rec) =
          recorder.new()
          |> directory(path)
          |> mode(Playback)
          |> start()
        let errors = new_subject()
        let request =
          get("/text")
          |> client.recorder(rec)
          |> on_stream_error(fn(failure) { process.send(errors, failure) })

        // Act
        let assert Ok(_handle) = start_stream(request)
        let value = receive(errors, 5000)
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(
          Ok(
            TransportFailure(Unexpected(
              "Ambiguous recording match for key: GEThttp://localhost:9876/text (2 recordings)",
            )),
          ),
        )
        |> or_fail_with("An ambiguous match should reach on_stream_error")
      }),
      it("start_stream plays back with no callbacks", fn() {
        // Arrange
        let path = temp_directory.path("cp_start_playback_quiet")
        let assert Ok(Nil) =
          save_recording_immediately(path, text_recording(), "k")
        let assert Ok(rec) =
          recorder.new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let assert Ok(handle) =
          get("/text")
          |> client.recorder(rec)
          |> start_stream
        await_stream(handle)
        let value = is_stream_active(handle)
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(False)
        |> or_fail_with("Playback with no callbacks should finish")
      }),
      it("start_stream plays back a stream with no callbacks", fn() {
        // Arrange
        let path = temp_directory.path("cp_start_playback_stream_quiet")
        let streaming =
          Recording(
            request: text_request(),
            response: StreamingResponse(status: 200, headers: [], chunks: [
              Chunk(data: <<"x">>, delay_ms: 0),
            ]),
          )
        let assert Ok(Nil) = save_recording_immediately(path, streaming, "k")
        let assert Ok(rec) =
          recorder.new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let assert Ok(handle) =
          get("/text")
          |> client.recorder(rec)
          |> start_stream
        await_stream(handle)
        let value = is_stream_active(handle)
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(False)
        |> or_fail_with("Stream playback with no callbacks should finish")
      }),
      it("stream_yielder in record mode yields a refused connection", fn() {
        // Arrange
        let path = temp_directory.path("cp_yield_record_refused")
        let assert Ok(rec) =
          recorder.new() |> directory(path) |> mode(Record) |> start()

        // Act
        let value =
          closed_port("/text")
          |> client.recorder(rec)
          |> stream_yielder
          |> first
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(
          Ok(Error(TransportFailure(ConnectFailed("Connection refused")))),
        )
        |> or_fail_with("The record path should yield the start failure")
      }),
      it(
        "stream_yielder in record mode saves no recording of a dropped stream",
        fn() {
          // Arrange
          let path = temp_directory.path("cp_yield_record_drop")
          let assert Ok(rec) =
            recorder.new()
            |> directory(path)
            |> mode(Record)
            |> start()

          // Act
          let _items =
            get("/stream/drop")
            |> client.recorder(rec)
            |> stream_yielder
            |> take(10)
            |> to_list
          let assert Ok(Nil) = stop(rec)
          let value =
            load_recordings(path)
            |> result.map(
              list.map(_, fn(entry) {
                case entry.response {
                  StreamingResponse(status, _headers, chunks) -> #(
                    status,
                    list.map(chunks, fn(chunk) { chunk.data })
                      |> concat,
                  )
                  BlockingResponse(status, _headers, _body) -> #(status, <<>>)
                }
              }),
            )

          // Assert
          value
          |> should
          |> be_equal(Ok([]))
          |> or_fail_with("A stream that dropped should not be saved")
        },
      ),
      it(
        "start_stream in record mode saves no recording of a dropped stream",
        fn() {
          // Arrange
          let path = temp_directory.path("cp_start_record_drop")
          let assert Ok(rec) =
            recorder.new()
            |> directory(path)
            |> mode(Record)
            |> start()
          let ended = new_subject()
          let request =
            get("/stream/drop")
            |> client.recorder(rec)
            |> on_stream_end(fn(_headers) { process.send(ended, True) })
            |> on_stream_error(fn(_failure) { process.send(ended, False) })

          // Act
          let assert Ok(_handle) = start_stream(request)
          let assert Ok(False) = receive(ended, 10_000)
          sleep(100)
          let assert Ok(Nil) = stop(rec)
          let value =
            load_recordings(path)
            |> result.map(
              list.map(_, fn(entry) {
                case entry.response {
                  StreamingResponse(status, _headers, chunks) -> #(
                    status,
                    list.map(chunks, fn(chunk) { chunk.data })
                      |> concat,
                  )
                  BlockingResponse(status, _headers, _body) -> #(status, <<>>)
                }
              }),
            )

          // Assert
          value
          |> should
          |> be_equal(Ok([]))
          |> or_fail_with("A stream that dropped should not be saved")
        },
      ),
    ]),
  ])
}
