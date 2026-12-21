//// The recorder used through the client: send, stream_yielder and
//// start_stream in record, playback and passthrough mode.

import dream_http_client/client.{
  type HttpResponse, type SendError, type TransportError, ConnectFailed, Header,
  HttpResponse, RecordingFailed, RequestError, ResponseError, Unexpected,
  add_header, get_recorder, query, run_until_stream_ends, set_chunk_handler,
  set_end_handler, set_error_handler, start_stream, stream_yielder,
}
import dream_http_client/recorder.{
  AmbiguousRecordings, Passthrough, Playback, Record, directory, mode, new,
  set_request_transformer, set_response_transformer, start, stop,
}
import dream_http_client/recording.{
  BlockingResponse, Chunk, RecordedRequest, Recording, StreamingResponse,
}
import dream_http_client/storage.{load_recordings, save_recording_immediately}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/mailbox.{drain, drain_bits}
import fixtures/mock_server.{closed_port, get}
import fixtures/recorded.{
  get_error_response, get_streamed_response, ok_response, text_request,
}
import fixtures/temp_directory
import fixtures/transformers.{scrub_auth_and_body, scrub_cookies_and_body}
import gleam/bytes_tree.{concat, to_bit_array}
import gleam/erlang/process.{new_subject, receive}
import gleam/list.{key_find}
import gleam/option.{Some, is_some}
import gleam/result.{all, map_error}
import gleam/yielder.{to_list}

pub fn tests() -> TestSuite {
  describe("client with a recorder", [
    group("client.send", [
      it("client.recorder sets the recorder of the request", fn() {
        // Arrange
        let assert Ok(rec) = new() |> start()

        // Act
        let value =
          get("/text")
          |> client.recorder(rec)
          |> get_recorder
          |> is_some
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(True)
        |> or_fail_with("The request should hold the recorder")
      }),
      it("returns the recorded response in playback mode", fn() {
        // Arrange
        let path = temp_directory.path("rc_send_playback")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              request: text_request(),
              response: ok_response("RECORDED"),
            ),
            "k",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let value =
          get("/text")
          |> client.recorder(rec)
          |> client.send
          |> result.map(fn(r) { #(r.status, r.body) })
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(Ok(#(200, <<"RECORDED">>)))
        |> or_fail_with("Playback should return the recording, not the server")
      }),
      it("returns a recorded error status as a ResponseError", fn() {
        // Arrange
        let path = temp_directory.path("rc_send_playback_error")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              request: RecordedRequest(..text_request(), path: "/status/404"),
              response: BlockingResponse(
                status: 404,
                headers: [#("x-recorded", "yes")],
                body: <<"MODIFIED_CONTENT">>,
              ),
            ),
            "k",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let value =
          get("/status/404")
          |> client.recorder(rec)
          |> client.send
          |> map_error(get_response_error)
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(
          Error(
            Ok(
              HttpResponse(
                status: 404,
                headers: [Header("x-recorded", "yes")],
                body: <<"MODIFIED_CONTENT">>,
              ),
            ),
          ),
        )
        |> or_fail_with(
          "The recorded status, headers and body should come back",
        )
      }),
      it("returns the recorded headers of a success", fn() {
        // Arrange
        let path = temp_directory.path("rc_send_playback_headers")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              request: text_request(),
              response: BlockingResponse(
                status: 201,
                headers: [#("x-recorded", "yes")],
                body: <<"made">>,
              ),
            ),
            "k",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let value = get("/text") |> client.recorder(rec) |> client.send
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(
          Ok(
            HttpResponse(
              status: 201,
              headers: [Header("x-recorded", "yes")],
              body: <<"made">>,
            ),
          ),
        )
        |> or_fail_with(
          "The recorded status, headers and body should come back",
        )
      }),
      it("returns an error for a recorded streaming response", fn() {
        // Arrange
        let path = temp_directory.path("rc_send_streaming")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              request: text_request(),
              response: StreamingResponse(status: 200, headers: [], chunks: [
                Chunk(data: <<"one ">>, delay_ms: 0),
                Chunk(data: <<"two">>, delay_ms: 5),
              ]),
            ),
            "k",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let value = get("/text") |> client.recorder(rec) |> client.send
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(
          Error(
            RequestError(Unexpected(
              "Recording contains streaming response, use stream_yielder() instead",
            )),
          ),
        )
        |> or_fail_with("send should not play back a streaming recording")
      }),
      it("returns an error for an ambiguous recording", fn() {
        // Arrange
        let path = temp_directory.path("rc_send_ambiguous")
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
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let value = get("/text") |> client.recorder(rec) |> client.send
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(
          Error(
            RequestError(
              RecordingFailed(AmbiguousRecordings(
                "GEThttp://localhost:9876/text",
                2,
              )),
            ),
          ),
        )
        |> or_fail_with("An ambiguous match should be an error")
      }),
      it("sends a real request in passthrough mode", fn() {
        // Arrange
        let assert Ok(rec) = new() |> start()

        // Act
        let value =
          get("/text")
          |> client.recorder(rec)
          |> client.send
          |> result.map(fn(r) { #(r.status, r.body) })
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("Passthrough should reach the server")
      }),
      it("returns the transport error with a recorder", fn() {
        // Arrange
        let assert Ok(rec) = new() |> start()

        // Act
        let value =
          closed_port("/text")
          |> client.recorder(rec)
          |> client.send
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(Error(RequestError(ConnectFailed("Connection refused"))))
        |> or_fail_with("A refused connection should be ConnectFailed")
      }),
      it("returns the real response in record mode", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> directory(temp_directory.path("rc_send_record_response"))
          |> mode(Record)
          |> start()

        // Act
        let value =
          get("/status/418")
          |> client.recorder(rec)
          |> client.send
          |> map_error(get_error_response)
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(Error(Ok(#(418, <<"{\"status\":418}">>))))
        |> or_fail_with("Record mode should return the real 418")
      }),
      it("saves the status and body in record mode", fn() {
        // Arrange
        let path = temp_directory.path("rc_send_record_saves")
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()

        // Act
        let _sent = get("/status/418") |> client.recorder(rec) |> client.send
        let assert Ok(Nil) = stop(rec)
        let value =
          load_recordings(path)
          |> result.map(list.map(_, get_blocking_response))

        // Assert
        value
        |> should
        |> be_equal(Ok([#(418, <<"{\"status\":418}">>)]))
        |> or_fail_with("The 418 should be saved")
      }),
      it("saves the response headers in record mode", fn() {
        // Arrange
        let path = temp_directory.path("rc_send_record_headers")
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()

        // Act
        let _sent = get("/status/418") |> client.recorder(rec) |> client.send
        let assert Ok(Nil) = stop(rec)
        let value =
          load_recordings(path)
          |> result.map(list.map(_, get_saved_content_type))

        // Assert
        value
        |> should
        |> be_equal(Ok([Ok("application/json; charset=utf-8")]))
        |> or_fail_with("The Content-Type header should be saved")
      }),
      it("saves the scrubbed response but returns the real one", fn() {
        // Arrange
        let path = temp_directory.path("rc_send_response_transformer")
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Record)
          |> set_response_transformer(scrub_cookies_and_body)
          |> start()

        // Act
        let sent =
          get("/text")
          |> client.recorder(rec)
          |> client.send
          |> result.map(fn(r) { #(r.status, r.body) })
        let assert Ok(Nil) = stop(rec)
        let saved_body =
          load_recordings(path)
          |> result.map(list.map(_, get_saved_body))
        let value = #(sent, saved_body)

        // Assert
        value
        |> should
        |> be_equal(#(Ok(#(200, <<"Hello, World!">>)), Ok([<<>>])))
        |> or_fail_with(
          "The caller should get the real body and the file the scrubbed one",
        )
      }),
      it("saves the scrubbed request and still plays it back", fn() {
        // Arrange
        let path = temp_directory.path("rc_send_request_transformer")
        let assert Ok(writer) =
          new()
          |> directory(path)
          |> mode(Record)
          |> set_request_transformer(scrub_auth_and_body)
          |> start()
        let assert Ok(_sent) =
          get("/text")
          |> add_header("Authorization", "Bearer secret")
          |> client.recorder(writer)
          |> client.send
        let assert Ok(Nil) = stop(writer)
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> set_request_transformer(scrub_auth_and_body)
          |> start()

        // Act
        let value =
          get("/text")
          |> add_header("Authorization", "Bearer other")
          |> client.recorder(rec)
          |> client.send
          |> result.map(fn(r) { #(r.status, r.body) })
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("The scrubbed recording should still match")
      }),
      it("plays back the committed fixture", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> directory("test/fixtures/recordings")
          |> mode(Playback)
          |> start()

        // Act
        let value =
          get("/text")
          |> client.recorder(rec)
          |> client.send
          |> result.map(fn(r) { #(r.status, r.body) })
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(Ok(#(200, <<"FIXTURE_RESPONSE_NO_NETWORK">>)))
        |> or_fail_with("The fixture should come back, not the server")
      }),
    ]),
    group("client.stream_yielder", [
      it("plays back recorded chunks", fn() {
        // Arrange
        let path = temp_directory.path("rc_yield_playback")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              request: text_request(),
              response: StreamingResponse(status: 200, headers: [], chunks: [
                Chunk(data: <<"one ">>, delay_ms: 0),
                Chunk(data: <<"two">>, delay_ms: 5),
              ]),
            ),
            "k",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let request = get("/text") |> client.recorder(rec)
        let value =
          stream_yielder(request)
          |> to_list
          |> all
          |> result.map(fn(chunks) { concat(chunks) |> to_bit_array })
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(Ok(<<"one two">>))
        |> or_fail_with("The recorded chunks should come back")
      }),
      it("plays back a blocking recording as one chunk", fn() {
        // Arrange
        let path = temp_directory.path("rc_yield_blocking")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              request: text_request(),
              response: ok_response("RECORDED"),
            ),
            "k",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let request = get("/text") |> client.recorder(rec)
        let value =
          stream_yielder(request)
          |> to_list
          |> list.map(result.map(_, to_bit_array))
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal([Ok(<<"RECORDED">>)])
        |> or_fail_with("A blocking recording should be one chunk")
      }),
      it("streams from the server in passthrough mode", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> directory(temp_directory.path("rc_yield_miss"))
          |> mode(Passthrough)
          |> start()

        // Act
        let request = get("/stream/fast") |> client.recorder(rec)
        let value =
          stream_yielder(request)
          |> to_list
          |> all
          |> result.map(fn(chunks) { concat(chunks) |> to_bit_array })
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(
          Ok(<<
            "Chunk 1\nChunk 2\nChunk 3\nChunk 4\nChunk 5\n",
            "Chunk 6\nChunk 7\nChunk 8\nChunk 9\nChunk 10\n",
          >>),
        )
        |> or_fail_with("Passthrough should stream from the server")
      }),
      it("records a real stream", fn() {
        // Arrange
        let path = temp_directory.path("rc_yield_records")
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()

        // Act
        let _chunks =
          get("/stream/fast")
          |> client.recorder(rec)
          |> stream_yielder
          |> to_list
        let assert Ok(Nil) = stop(rec)
        let value =
          load_recordings(path)
          |> result.map(list.map(_, get_streamed_response))

        // Assert
        value
        |> should
        |> be_equal(
          Ok([
            #(200, <<
              "Chunk 1\nChunk 2\nChunk 3\nChunk 4\nChunk 5\n",
              "Chunk 6\nChunk 7\nChunk 8\nChunk 9\nChunk 10\n",
            >>),
          ]),
        )
        |> or_fail_with("The whole stream should be saved")
      }),
      it("plays back what it recorded", fn() {
        // Arrange
        let path = temp_directory.path("rc_yield_round_trip")
        let assert Ok(writer) =
          new() |> directory(path) |> mode(Record) |> start()
        let _chunks =
          get("/stream/fast")
          |> client.recorder(writer)
          |> stream_yielder
          |> to_list
        let assert Ok(Nil) = stop(writer)
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let request = get("/stream/fast") |> client.recorder(rec)
        let value =
          stream_yielder(request)
          |> to_list
          |> all
          |> result.map(fn(chunks) { concat(chunks) |> to_bit_array })
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(
          Ok(<<
            "Chunk 1\nChunk 2\nChunk 3\nChunk 4\nChunk 5\n",
            "Chunk 6\nChunk 7\nChunk 8\nChunk 9\nChunk 10\n",
          >>),
        )
        |> or_fail_with("Playback should give the recorded stream")
      }),
    ]),
    group("client.start_stream", [
      it("plays back recorded chunks to the callbacks", fn() {
        // Arrange
        let path = temp_directory.path("rc_start_playback")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              request: text_request(),
              response: StreamingResponse(status: 200, headers: [], chunks: [
                Chunk(data: <<"one ">>, delay_ms: 0),
                Chunk(data: <<"two">>, delay_ms: 5),
              ]),
            ),
            "k",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()
        let chunks = new_subject()
        let ended = new_subject()
        let request =
          get("/text")
          |> client.recorder(rec)
          |> set_chunk_handler(fn(data) { process.send(chunks, data) })
          |> set_end_handler(fn(_headers) { process.send(ended, True) })
          |> set_error_handler(fn(_failure) { process.send(ended, False) })

        // Act
        let _handle = start_stream(request)
        let end = receive(ended, 10_000)
        let value = #(end, drain_bits(chunks))
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(#(Ok(True), <<"one two">>))
        |> or_fail_with("The callbacks should get the recorded chunks")
      }),
      it("plays back a blocking recording as one chunk", fn() {
        // Arrange
        let path = temp_directory.path("rc_start_blocking")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              request: text_request(),
              response: ok_response("RECORDED"),
            ),
            "k",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()
        let chunks = new_subject()
        let ended = new_subject()
        let request =
          get("/text")
          |> client.recorder(rec)
          |> set_chunk_handler(fn(data) { process.send(chunks, data) })
          |> set_end_handler(fn(_headers) { process.send(ended, True) })
          |> set_error_handler(fn(_failure) { process.send(ended, False) })

        // Act
        let _handle = start_stream(request)
        let end = receive(ended, 10_000)
        let value = #(end, drain_bits(chunks))
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(#(Ok(True), <<"RECORDED">>))
        |> or_fail_with("The callbacks should get the body as one chunk")
      }),
      it("streams from the server in passthrough mode", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> directory(temp_directory.path("rc_start_miss"))
          |> mode(Passthrough)
          |> start()
        let chunks = new_subject()
        let ended = new_subject()
        let request =
          get("/stream/fast")
          |> client.recorder(rec)
          |> set_chunk_handler(fn(data) { process.send(chunks, data) })
          |> set_end_handler(fn(_headers) { process.send(ended, True) })
          |> set_error_handler(fn(_failure) { process.send(ended, False) })

        // Act
        let _handle = start_stream(request)
        let end = receive(ended, 10_000)
        let value = #(end, drain_bits(chunks))
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(
          #(Ok(True), <<
            "Chunk 1\nChunk 2\nChunk 3\nChunk 4\nChunk 5\n",
            "Chunk 6\nChunk 7\nChunk 8\nChunk 9\nChunk 10\n",
          >>),
        )
        |> or_fail_with("Passthrough should stream from the server")
      }),
      it("records a real stream", fn() {
        // Arrange
        let path = temp_directory.path("rc_start_records")
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()
        let chunks = new_subject()
        let ended = new_subject()
        let request =
          get("/stream/fast")
          |> client.recorder(rec)
          |> set_chunk_handler(fn(data) { process.send(chunks, data) })
          |> set_end_handler(fn(_headers) { process.send(ended, True) })
          |> set_error_handler(fn(_failure) { process.send(ended, False) })

        // Act
        let _handle = start_stream(request)
        let assert Ok(True) = receive(ended, 10_000)
        let _chunks = drain(chunks)
        let assert Ok(Nil) = stop(rec)
        let value =
          load_recordings(path)
          |> result.map(list.map(_, get_streamed_response))

        // Assert
        value
        |> should
        |> be_equal(
          Ok([
            #(200, <<
              "Chunk 1\nChunk 2\nChunk 3\nChunk 4\nChunk 5\n",
              "Chunk 6\nChunk 7\nChunk 8\nChunk 9\nChunk 10\n",
            >>),
          ]),
        )
        |> or_fail_with("The whole stream should be saved")
      }),
    ]),
    group("query strings", [
      it("send passes the query string", fn() {
        // Arrange
        let request = get("/get") |> query("page=1&limit=10")

        // Act
        let value =
          client.send(request) |> result.map(fn(r) { #(r.status, r.body) })

        // Assert
        value
        |> should
        |> be_equal(
          Ok(
            #(200, <<
              "{\"method\":\"GET\",\"url\":\"/get\",\"query\":\"page=1&limit=10\",\"headers\":[]}",
            >>),
          ),
        )
        |> or_fail_with("The server should get the query")
      }),
      it("send with no query sends an empty query", fn() {
        // Arrange
        let request = get("/get")

        // Act
        let value =
          client.send(request) |> result.map(fn(r) { #(r.status, r.body) })

        // Assert
        value
        |> should
        |> be_equal(
          Ok(
            #(200, <<
              "{\"method\":\"GET\",\"url\":\"/get\",\"query\":\"\",\"headers\":[]}",
            >>),
          ),
        )
        |> or_fail_with("The server should get no query")
      }),
      it("send passes encoded characters as they are", fn() {
        // Arrange
        let request =
          get("/get")
          |> query("name=hello%20world&tag=a%26b&eq=1%3D1")

        // Act
        let value =
          client.send(request) |> result.map(fn(r) { #(r.status, r.body) })

        // Assert
        value
        |> should
        |> be_equal(
          Ok(
            #(200, <<
              "{\"method\":\"GET\",\"url\":\"/get\",\"query\":\"name=hello%20world&tag=a%26b&eq=1%3D1\",\"headers\":[]}",
            >>),
          ),
        )
        |> or_fail_with("The query should not be encoded twice")
      }),
      it("send with an empty query sends an empty query", fn() {
        // Arrange
        let request = get("/get") |> query("")

        // Act
        let value =
          client.send(request) |> result.map(fn(r) { #(r.status, r.body) })

        // Assert
        value
        |> should
        |> be_equal(
          Ok(
            #(200, <<
              "{\"method\":\"GET\",\"url\":\"/get\",\"query\":\"\",\"headers\":[]}",
            >>),
          ),
        )
        |> or_fail_with("An empty query should arrive empty")
      }),
      it("stream_yielder passes the query string", fn() {
        // Arrange
        let request = get("/get") |> query("format=json")

        // Act
        let value =
          stream_yielder(request)
          |> to_list
          |> all
          |> result.map(fn(chunks) { concat(chunks) |> to_bit_array })

        // Assert
        value
        |> should
        |> be_equal(
          Ok(<<
            "{\"method\":\"GET\",\"url\":\"/get\",\"query\":\"format=json\",\"headers\":[]}",
          >>),
        )
        |> or_fail_with("The stream request should carry the query")
      }),
      it("start_stream passes the query string", fn() {
        // Arrange
        let chunks = new_subject()
        let request =
          get("/get")
          |> query("stream_key=abc")
          |> set_chunk_handler(fn(data) { process.send(chunks, data) })

        // Act
        let handle = start_stream(request)
        run_until_stream_ends(handle)
        let value = drain_bits(chunks)

        // Assert
        value
        |> should
        |> be_equal(<<
          "{\"method\":\"GET\",\"url\":\"/get\",\"query\":\"stream_key=abc\",\"headers\":[]}",
        >>)
        |> or_fail_with("The stream request should carry the query")
      }),
      it("record mode saves the query", fn() {
        // Arrange
        let path = temp_directory.path("rc_query_record")
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()

        // Act
        let _sent =
          get("/get")
          |> query("search=hello")
          |> client.recorder(rec)
          |> client.send
        let assert Ok(Nil) = stop(rec)
        let value =
          load_recordings(path)
          |> result.map(list.map(_, fn(entry) { entry.request.query }))

        // Assert
        value
        |> should
        |> be_equal(Ok([Some("search=hello")]))
        |> or_fail_with("The saved request should hold the query")
      }),
      it("playback matches on the query", fn() {
        // Arrange
        let path = temp_directory.path("rc_query_playback")
        let assert Ok(writer) =
          new() |> directory(path) |> mode(Record) |> start()
        let assert Ok(_sent) =
          get("/get")
          |> query("id=42")
          |> client.recorder(writer)
          |> client.send
        let assert Ok(Nil) = stop(writer)
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let value =
          get("/get")
          |> query("id=42")
          |> client.recorder(rec)
          |> client.send
          |> result.map(fn(r) { #(r.status, r.body) })
        let assert Ok(Nil) = stop(rec)

        // Assert
        value
        |> should
        |> be_equal(
          Ok(
            #(200, <<
              "{\"method\":\"GET\",\"url\":\"/get\",\"query\":\"id=42\",\"headers\":[]}",
            >>),
          ),
        )
        |> or_fail_with("Playback should match the query")
      }),
    ]),
  ])
}

fn get_response_error(
  error: SendError,
) -> Result(HttpResponse, TransportError) {
  case error {
    ResponseError(response) -> Ok(response)
    RequestError(transport) -> Error(transport)
  }
}

fn get_blocking_response(entry: recording.Recording) -> #(Int, BitArray) {
  case entry.response {
    BlockingResponse(status, _headers, body) -> #(status, body)
    StreamingResponse(status, _headers, _chunks) -> #(status, <<>>)
  }
}

fn get_saved_content_type(entry: recording.Recording) -> Result(String, Nil) {
  case entry.response {
    BlockingResponse(_status, headers, _body) ->
      key_find(headers, "content-type")
    StreamingResponse(_status, headers, _chunks) ->
      key_find(headers, "content-type")
  }
}

fn get_saved_body(entry: recording.Recording) -> BitArray {
  case entry.response {
    BlockingResponse(_status, _headers, body) -> body
    StreamingResponse(_status, _headers, _chunks) -> <<
      "stream",
    >>
  }
}
