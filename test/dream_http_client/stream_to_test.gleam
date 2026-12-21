//// Tests for stream_to() and cancel_stream(): message-based streaming to a
//// typed inbox.

import dream_http_client/client.{
  type ClientRequest, type StreamMessage, ConnectFailed, Header, StreamEnd,
  StreamError, StreamStart, TimedOut, TransportFailure, cancel_stream,
  stream_failure_to_string, stream_to, timeout,
}
import dream_http_client/recorder.{
  Playback, Record, directory, mode, new, start, stop,
}
import dream_http_client/recording.{
  BlockingResponse, Recording, StreamingResponse,
}
import dream_http_client/storage.{load_recordings, save_recording_immediately}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/edge_server.{with}
import fixtures/mailbox.{drain, take}
import fixtures/mock_server.{closed_port, get}
import fixtures/recorded.{text_request}
import fixtures/stream_process.{of}
import fixtures/temp_directory
import gleam/bit_array.{concat}
import gleam/erlang/process.{
  Normal, is_alive, kill, monitor, new_selector, new_subject, receive,
  select_specific_monitor, selector_receive, send, sleep_forever, spawn_unlinked,
}
import gleam/list.{filter_map}
import gleam/result

pub fn tests() -> TestSuite {
  describe("client.stream_to", [
    group("a normal stream", [
      it("sends StreamStart, the Chunk and StreamEnd with exact values", fn() {
        // Arrange
        use port <- with("trailers")
        let inbox = new_subject()
        let assert Ok(request_id) = stream_to(edge_server.request(port), inbox)

        // Act
        let messages = take(inbox, 3, 5000)
        let rest = drain(inbox)

        // Assert
        #(messages, rest)
        |> should
        |> be_equal(
          #(
            [
              StreamStart(request_id: request_id, headers: [
                Header("transfer-encoding", "chunked"),
                Header("trailer", "x-checksum"),
              ]),
              client.Chunk(request_id: request_id, data: <<"hello">>),
              StreamEnd(request_id: request_id, headers: [
                Header("x-checksum", "abc"),
              ]),
            ],
            [],
          ),
        )
        |> or_fail_with("The messages should arrive in order, exactly once")
      }),
      it("sends each chunk in order, as it arrives", fn() {
        // Arrange
        use port <- with("chunks")
        let inbox = new_subject()
        let assert Ok(request_id) = stream_to(edge_server.request(port), inbox)

        // Act
        let messages = take(inbox, 5, 5000)
        let rest = drain(inbox)

        // Assert
        #(messages, rest)
        |> should
        |> be_equal(
          #(
            [
              StreamStart(request_id: request_id, headers: [
                Header("transfer-encoding", "chunked"),
              ]),
              client.Chunk(request_id: request_id, data: <<"one">>),
              client.Chunk(request_id: request_id, data: <<"two">>),
              client.Chunk(request_id: request_id, data: <<"three">>),
              StreamEnd(request_id: request_id, headers: []),
            ],
            [],
          ),
        )
        |> or_fail_with("Each chunk should arrive in order, exactly once")
      }),
    ]),
    group("an empty body", [
      it("sends StreamStart then StreamEnd", fn() {
        // Arrange
        use port <- with("empty")
        let inbox = new_subject()
        let assert Ok(request_id) = stream_to(edge_server.request(port), inbox)

        // Act
        let messages = take(inbox, 2, 5000)
        let rest = drain(inbox)

        // Assert
        #(messages, rest)
        |> should
        |> be_equal(
          #(
            [
              StreamStart(request_id: request_id, headers: [
                Header("content-length", "0"),
              ]),
              StreamEnd(request_id: request_id, headers: []),
            ],
            [],
          ),
        )
        |> or_fail_with("An empty body should send no Chunk")
      }),
    ]),
    group("a failing stream", [
      it("sends exactly one StreamError when the connection is refused", fn() {
        // Arrange
        let inbox = new_subject()
        let assert Ok(request_id) = stream_to(closed_port("/"), inbox)

        // Act
        let first = receive(inbox, 20_000)
        let rest = drain(inbox)

        // Assert
        #(first, rest)
        |> should
        |> be_equal(
          #(
            Ok(StreamError(
              request_id: request_id,
              error: TransportFailure(ConnectFailed("Connection refused")),
            )),
            [],
          ),
        )
        |> or_fail_with("A refused connection should send one StreamError")
      }),
      it("ends with exactly one StreamError when the body times out", fn() {
        // Arrange
        use port <- with("stall_body")
        let inbox = new_subject()
        let request = edge_server.request(port) |> timeout(300)
        let assert Ok(request_id) = stream_to(request, inbox)

        // Act
        let messages = take(inbox, 2, 5000)
        let rest = drain(inbox)

        // Assert
        #(messages, rest)
        |> should
        |> be_equal(
          #(
            [
              StreamStart(request_id: request_id, headers: [
                Header("content-length", "10"),
              ]),
              StreamError(
                request_id: request_id,
                error: TransportFailure(TimedOut(300)),
              ),
            ],
            [],
          ),
        )
        |> or_fail_with("A stalled body should end with one TimedOut error")
      }),
      it("ends with exactly one StreamError when the stream drops", fn() {
        // Arrange
        let request = get("/stream/drop")

        // Act
        let endings = stream_to_endings(request)

        // Assert
        endings
        |> should
        |> be_equal(["StreamError: Remote closed connection"])
        |> or_fail_with("A dropped stream should end with one StreamError")
      }),
      it("ends with exactly one StreamError on a 500 response", fn() {
        // Arrange
        let request = get("/stream/error")

        // Act
        let endings = stream_to_endings(request)

        // Assert
        endings
        |> should
        |> be_equal([
          "StreamError: HTTP 500: Error test chunk 1\nError test chunk 2\nError test chunk 3\n",
        ])
        |> or_fail_with("A 500 response should end with one StreamError")
      }),
    ]),
    group("client.cancel_stream", [
      it("stops further messages", fn() {
        // Arrange
        // The server sends the headers, then no body. Without the cancel,
        // the stream would send a TimedOut StreamError after 1 second.
        use port <- with("stall_body")
        let inbox = new_subject()
        let request = edge_server.request(port) |> timeout(1000)
        let assert Ok(request_id) = stream_to(request, inbox)
        let assert Ok(StreamStart(..)) = receive(inbox, 5000)

        // Act
        cancel_stream(request_id)
        let after_cancel = receive(inbox, 2500)

        // Assert
        after_cancel
        |> should
        |> be_equal(Error(Nil))
        |> or_fail_with("No message should arrive after the cancel")
      }),
      it("ends the stream process before it returns", fn() {
        // Arrange
        use port <- with("stall_body")
        let inbox = new_subject()
        let assert Ok(request_id) = stream_to(edge_server.request(port), inbox)
        let stream_pid = of(request_id)

        // Act
        cancel_stream(request_id)

        // Assert
        is_alive(stream_pid)
        |> should
        |> be_equal(False)
        |> or_fail_with("The stream process should have stopped")
      }),
      it("returns Nil for a stream that has ended", fn() {
        // Arrange
        use port <- with("empty")
        let inbox = new_subject()
        let assert Ok(request_id) = stream_to(edge_server.request(port), inbox)
        let stream_monitor = monitor(of(request_id))
        let assert Ok(Nil) =
          new_selector()
          |> select_specific_monitor(stream_monitor, fn(_down) { Nil })
          |> selector_receive(5000)

        // Act
        let value = cancel_stream(request_id)

        // Assert
        value
        |> should
        |> be_equal(Nil)
        |> or_fail_with("A cancel of an ended stream should return Nil")
      }),
      it("returns Nil when it cancels the same stream twice", fn() {
        // Arrange
        use port <- with("stall_body")
        let inbox = new_subject()
        let assert Ok(request_id) = stream_to(edge_server.request(port), inbox)

        // Act
        let first = cancel_stream(request_id)
        let second = cancel_stream(request_id)

        // Assert
        #(first, second)
        |> should
        |> be_equal(#(Nil, Nil))
        |> or_fail_with("Both cancels should return Nil")
      }),
    ]),
    group("the owner process", [
      it("stops the stream when it stops", fn() {
        // Arrange
        // The server sends the headers, then no body. A stream that kept
        // running would send a TimedOut StreamError after 1 second.
        use port <- with("stall_body")
        let inbox = new_subject()
        let request_ids = new_subject()
        let request = edge_server.request(port) |> timeout(1000)
        let owner =
          spawn_unlinked(fn() {
            let assert Ok(request_id) = stream_to(request, inbox)
            send(request_ids, request_id)
            sleep_forever()
          })
        let assert Ok(request_id) = receive(request_ids, 5000)
        let assert Ok(StreamStart(..)) = receive(inbox, 5000)
        let stream_monitor = monitor(of(request_id))

        // Act
        kill(owner)
        let stream_exit =
          new_selector()
          |> select_specific_monitor(stream_monitor, fn(down) { down.reason })
          |> selector_receive(5000)
        let after_exit = receive(inbox, 2500)

        // Assert
        #(stream_exit, after_exit)
        |> should
        |> be_equal(#(Ok(Normal), Error(Nil)))
        |> or_fail_with("The stream should stop and send nothing more")
      }),
    ]),
    group("two concurrent streams", [
      it("keep their own request_id on each message", fn() {
        // Arrange
        use chunks_port <- with("chunks")
        use trailers_port <- with("trailers")
        let inbox = new_subject()
        let assert Ok(chunks_id) =
          stream_to(edge_server.request(chunks_port), inbox)
        let assert Ok(trailers_id) =
          stream_to(edge_server.request(trailers_port), inbox)

        // Act
        let messages = take(inbox, 8, 5000)
        let chunks_body =
          filter_map(messages, fn(message) {
            case message {
              client.Chunk(request_id: request_id, data: data)
                if request_id == chunks_id
              -> Ok(data)
              _ -> Error(Nil)
            }
          })
          |> concat
        let trailers_body =
          filter_map(messages, fn(message) {
            case message {
              client.Chunk(request_id: request_id, data: data)
                if request_id == trailers_id
              -> Ok(data)
              _ -> Error(Nil)
            }
          })
          |> concat

        // Assert
        #(chunks_body, trailers_body)
        |> should
        |> be_equal(#(<<"onetwothree">>, <<"hello">>))
        |> or_fail_with("Each stream should get only its own chunks")
      }),
    ]),
    group("with a recorder", [
      it("saves the stream in record mode", fn() {
        // Arrange
        let path = temp_directory.path("stream_to_records")
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()
        use port <- with("chunks")
        let inbox = new_subject()
        let request = edge_server.request(port) |> client.recorder(rec)
        let assert Ok(_request_id) = stream_to(request, inbox)

        // Act
        let _messages = take(inbox, 5, 5000)
        let assert Ok(Nil) = stop(rec)
        let value =
          load_recordings(path)
          |> result.map(
            list.map(_, fn(entry) {
              case entry.response {
                StreamingResponse(status, _headers, recorded_chunks) -> #(
                  status,
                  list.map(recorded_chunks, fn(chunk) { chunk.data })
                    |> concat,
                )
                BlockingResponse(status, _headers, _body) -> #(status, <<>>)
              }
            }),
          )

        // Assert
        value
        |> should
        |> be_equal(Ok([#(200, <<"onetwothree">>)]))
        |> or_fail_with("The whole stream should be saved")
      }),
      it("sends the recorded stream in playback mode", fn() {
        // Arrange
        let path = temp_directory.path("stream_to_playback")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              request: text_request(),
              response: StreamingResponse(
                status: 200,
                headers: [#("content-type", "text/plain")],
                chunks: [
                  recording.Chunk(data: <<"one ">>, delay_ms: 0),
                  recording.Chunk(data: <<"two">>, delay_ms: 5),
                ],
              ),
            ),
            "k",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()
        let inbox = new_subject()
        let request = get("/text") |> client.recorder(rec)
        let assert Ok(request_id) = stream_to(request, inbox)

        // Act
        let messages = take(inbox, 4, 5000)
        let rest = drain(inbox)
        let assert Ok(Nil) = stop(rec)

        // Assert
        #(messages, rest)
        |> should
        |> be_equal(
          #(
            [
              StreamStart(request_id: request_id, headers: [
                Header("content-type", "text/plain"),
              ]),
              client.Chunk(request_id: request_id, data: <<"one ">>),
              client.Chunk(request_id: request_id, data: <<"two">>),
              StreamEnd(request_id: request_id, headers: []),
            ],
            [],
          ),
        )
        |> or_fail_with("Playback should send the recorded stream")
      }),
    ]),
  ])
}

// Runs `request` with stream_to() until its stream process stops, and
// returns each StreamEnd and StreamError message, oldest first.
fn stream_to_endings(request: ClientRequest) -> List(String) {
  let inbox = new_subject()
  let assert Ok(request_id) = stream_to(request, inbox)
  let stream_monitor = monitor(of(request_id))
  let assert Ok(_down) =
    new_selector()
    |> select_specific_monitor(stream_monitor, fn(down) { down })
    |> selector_receive(20_000)
  drain(inbox)
  |> filter_map(describe_ending)
}

fn describe_ending(message: StreamMessage) -> Result(String, Nil) {
  case message {
    StreamEnd(..) -> Ok("StreamEnd")
    StreamError(error: error, ..) ->
      Ok("StreamError: " <> stream_failure_to_string(error))
    StreamStart(..) -> Error(Nil)
    client.Chunk(..) -> Error(Nil)
  }
}
