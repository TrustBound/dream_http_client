//// Server edge cases that the mock server cannot produce: redirect loops,
//// trailers, stalled bodies, closed and killed connections, HTTP/2
//// RST_STREAM, GOAWAY and connection errors, DNS and TLS handshake
//// failures, and empty and partial streamed bodies. Each test starts its
//// own `edge_server` on a free port.

import dream_http_client/client.{
  type ClientRequest, type StreamFailure, ConnectFailed, ConnectionError, Goaway,
  Header, Http11Required, Http2Only, HttpFailure, HttpResponse, InternalError,
  NoError, ProcessDown, ProtocolError, RemoteClosed, RequestError, StreamReset,
  TimedOut, TransportFailure, Unexpected, UnknownErrorCode, host, protocols,
  scheme, set_chunk_handler, set_connect_timeout, set_end_handler,
  set_error_handler, start_stream, stream_failure_to_string, stream_yielder,
  timeout,
}
import dream_http_client/recorder.{
  Record, directory, get_recordings, mode, start, stop,
}
import dream_http_client/recording.{BlockingResponse, StreamingResponse}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/edge_server.{
  kill_connections, load_cancellation, stop_connections, with,
}
import fixtures/mock_server.{get}
import fixtures/temp_directory.{path}
import gleam/bytes_tree.{to_bit_array}
import gleam/erlang/process.{new_subject, receive, receive_forever, spawn}
import gleam/http.{Http, Https}
import gleam/list
import gleam/result
import gleam/yielder.{to_list}

const connection_error_description =
  "DATA frames MUST be associated with a stream. (RFC7540 6.1)"

pub fn tests() -> TestSuite {
  describe("server edge cases", [
    group("send", [
      it("gives up after five redirects", fn() {
        // Arrange
        use port <- with("redirect_loop")
        let request = edge_server.request(port)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(
          Error(RequestError(Unexpected("Too many redirects (max 5)"))),
        )
        |> or_fail_with("A redirect loop should stop after five redirects")
      }),
      it("reports a redirect location that is not a URL", fn() {
        // Arrange
        use port <- with("bad_location")
        let request = edge_server.request(port)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(Error(RequestError(Unexpected("invalid_uri"))))
        |> or_fail_with("A location with a space should be rejected")
      }),
      it("returns a redirect that has no location", fn() {
        // Arrange
        let request = get("/status/302")

        // Act
        let status = client.send(request) |> result.map(fn(r) { r.status })

        // Assert
        status
        |> should
        |> be_equal(Ok(302))
        |> or_fail_with("A redirect with no location is the final response")
      }),
      it("reads a chunked body that ends with trailers", fn() {
        // Arrange
        use port <- with("trailers")
        let request = edge_server.request(port)

        // Act
        let body = client.send(request) |> result.map(fn(r) { r.body })

        // Assert
        body
        |> should
        |> be_equal(Ok(<<"hello">>))
        |> or_fail_with("The body before the trailers should be returned")
      }),
      it("times out when the server never answers", fn() {
        // Arrange
        use port <- with("silent")
        let request = create_silent_request(port)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(Error(RequestError(TimedOut(200))))
        |> or_fail_with("A server with no answer should time out")
      }),
      it("times out when the body stops", fn() {
        // Arrange
        use port <- with("stall_body")
        let request = edge_server.request(port) |> timeout(200)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(Error(RequestError(TimedOut(200))))
        |> or_fail_with("A body that stops should time out")
      }),
      it("reports a server that closes the connection", fn() {
        // Arrange
        use port <- with("close")
        let request = edge_server.request(port)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(Error(RequestError(RemoteClosed)))
        |> or_fail_with("A closed connection should give RemoteClosed")
      }),
      it("reports a connection process that stops", fn() {
        // Arrange
        use port <- with("silent")
        let results = new_subject()
        let request = edge_server.request(port) |> timeout(5000)
        spawn(fn() { process.send(results, client.send(request)) })
        let killed = kill_connections(port)

        // Act
        let result = receive(results, 5000)

        // Assert
        #(killed, result)
        |> should
        |> be_equal(#(1, Ok(Error(RequestError(ProcessDown("killed"))))))
        |> or_fail_with("A killed connection should give ProcessDown")
      }),
      it("sends again when the connection lost its socket", fn() {
        // Arrange
        use port <- with("silent")
        let results = new_subject()
        let request = edge_server.request(port) |> timeout(600)
        spawn(fn() { process.send(results, client.send(request)) })
        let stopped = stop_connections(port)

        // Act
        let result = receive(results, 5000)

        // Assert
        #(stopped, result)
        |> should
        |> be_equal(#(1, Ok(Error(RequestError(TimedOut(600))))))
        |> or_fail_with(
          "The request should go to a new connection and time out there",
        )
      }),
      it("uses a new connection after the server closed the old one", fn() {
        // Arrange
        use port <- with("close_after_response")
        let request = edge_server.request(port)
        let _ = client.send(request)

        // Act
        let result =
          client.send(request)
          |> result.map(fn(response) { #(response.status, response.body) })

        // Assert
        result
        |> should
        |> be_equal(Ok(#(200, <<"ok">>)))
        |> or_fail_with("The second request should get a new connection")
      }),
      it("skips 1xx responses and returns the final response", fn() {
        // Arrange
        use port <- with("early_hints")

        // Act
        let result =
          client.send(edge_server.request(port))
          |> result.map(fn(response) { #(response.status, response.body) })

        // Assert
        result
        |> should
        |> be_equal(Ok(#(200, <<"ok">>)))
        |> or_fail_with("send should return the response after the 1xx ones")
      }),
      it("skips a 1xx response over HTTP/2", fn() {
        // Arrange
        use port <- with("h2s_early_hints")

        // Act
        let result =
          edge_server.request(port)
          |> protocols(Http2Only)
          |> client.send()
          |> result.map(fn(response) { #(response.status, response.body) })

        // Assert
        result
        |> should
        |> be_equal(Ok(#(200, <<"ok">>)))
        |> or_fail_with("send should return the response after the 103")
      }),
      it("stream_yielder skips 1xx responses", fn() {
        // Arrange
        use port <- with("early_hints")

        // Act
        let chunks =
          stream_yielder(edge_server.request(port))
          |> to_list
          |> list.map(result.map(_, to_bit_array))

        // Assert
        chunks
        |> should
        |> be_equal([Ok(<<"ok">>)])
        |> or_fail_with("The stream should have the body of the final response")
      }),
      it("reports an HTTP/2 stream reset", fn() {
        // Arrange
        use port <- with("h2_rst")
        let request = edge_server.request(port) |> protocols(Http2Only)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(
          Error(
            RequestError(StreamReset(
              code: InternalError,
              description: "Stream reset by server.",
            )),
          ),
        )
        |> or_fail_with("RST_STREAM should give StreamReset")
      }),
      it("reports the HTTP/2 code that asks for HTTP/1.1", fn() {
        // Arrange
        use port <- with("h2_rst_http11")
        let request = edge_server.request(port) |> protocols(Http2Only)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(
          Error(
            RequestError(StreamReset(
              code: Http11Required,
              description: "Stream reset by server.",
            )),
          ),
        )
        |> or_fail_with("HTTP_1_1_REQUIRED should give Http11Required")
      }),
      it("reports an HTTP/2 code that RFC 9113 does not define", fn() {
        // Arrange
        use port <- with("h2_rst_unknown")
        let request = edge_server.request(port) |> protocols(Http2Only)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(
          Error(
            RequestError(StreamReset(
              code: UnknownErrorCode(name: "unknown_error"),
              description: "Stream reset by server.",
            )),
          ),
        )
        |> or_fail_with("An unknown code should give UnknownErrorCode")
      }),
      it("sends again once, then reports an HTTP/2 GOAWAY", fn() {
        // Arrange
        use port <- with("h2_goaway")
        let request = edge_server.request(port) |> protocols(Http2Only)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(
          Error(
            RequestError(Goaway(
              code: NoError,
              description: "The connection is going away.",
            )),
          ),
        )
        |> or_fail_with("A second GOAWAY should give Goaway")
      }),
      it("reports an HTTP/2 connection error", fn() {
        // Arrange
        use port <- with("h2_connection_error")
        let request = edge_server.request(port) |> protocols(Http2Only)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(
          Error(
            RequestError(ConnectionError(
              code: ProtocolError,
              description: connection_error_description,
            )),
          ),
        )
        |> or_fail_with("A protocol error should give ConnectionError")
      }),
      it("reports a connect timeout that gun rejects", fn() {
        // Arrange
        // A new port, so the request opens a new connection.
        use port <- with("silent")
        let request = edge_server.request(port) |> set_connect_timeout(-1)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(
          Error(RequestError(ConnectFailed("{options,{connect_timeout,-1}}"))),
        )
        |> or_fail_with("gun should reject a negative connect timeout")
      }),
      it("reports a host that DNS cannot find", fn() {
        // Arrange
        let request =
          client.new()
          |> scheme(Http)
          |> host("nonexistent.invalid")
          |> client.port(80)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(
          Error(RequestError(ConnectFailed("DNS resolution failed (NXDOMAIN)"))),
        )
        |> or_fail_with("An unknown host should give NXDOMAIN")
      }),
      it("times out when the TLS handshake never ends", fn() {
        // Arrange
        use port <- with("silent")
        let request =
          edge_server.request(port)
          |> scheme(Https)
          |> set_connect_timeout(300)

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(Error(RequestError(ConnectFailed("Connection timed out"))))
        |> or_fail_with("A TLS server with no answer should time out")
      }),
    ]),
    group("stream_yielder", [
      it("yields the body of a chunked response that ends with trailers", fn() {
        // Arrange
        use port <- with("trailers")
        let request = edge_server.request(port)

        // Act
        let chunks =
          stream_yielder(request)
          |> yielder.map(result.map(_, to_bit_array))
          |> to_list

        // Assert
        chunks
        |> should
        |> be_equal([Ok(<<"hello">>)])
        |> or_fail_with("The body before the trailers should be yielded")
      }),
      it("ends a 204 response without a chunk or an error", fn() {
        // Arrange
        use port <- with("no_content")
        let request = edge_server.request(port)

        // Act
        let items = stream_yielder(request) |> to_list

        // Assert
        items
        |> should
        |> be_equal([])
        |> or_fail_with("No Content should finish the yielder immediately")
      }),
      it("yields nothing for an empty body", fn() {
        // Arrange
        let request = get("/empty")

        // Act
        let chunks =
          stream_yielder(request)
          |> yielder.map(result.map(_, to_bit_array))
          |> to_list

        // Assert
        chunks
        |> should
        |> be_equal([])
        |> or_fail_with("An empty body should end the stream at once")
      }),
      it("yields a body with the identity content encoding", fn() {
        // Arrange
        let request = get("/identity")

        // Act
        let chunks =
          stream_yielder(request)
          |> yielder.map(result.map(_, to_bit_array))
          |> to_list

        // Assert
        chunks
        |> should
        |> be_equal([Ok(<<"Hello, World!">>)])
        |> or_fail_with("An identity body should pass through")
      }),
      it("yields a timeout when the body stops", fn() {
        // Arrange
        use port <- with("stall_body")
        let request = edge_server.request(port) |> timeout(200)

        // Act
        let first = stream_yielder(request) |> yielder.first

        // Assert
        first
        |> should
        |> be_equal(Ok(Error(TransportFailure(TimedOut(200)))))
        |> or_fail_with("A body that stops should time out")
      }),
      it("yields an HTTP failure with an empty body when the body stops", fn() {
        // Arrange
        use port <- with("error_stall")
        let request = edge_server.request(port) |> timeout(200)

        // Act
        let first = stream_yielder(request) |> yielder.first

        // Assert
        first
        |> should
        |> be_equal(
          Ok(
            Error(
              HttpFailure(
                HttpResponse(
                  status: 500,
                  headers: [Header("content-length", "10")],
                  body: <<>>,
                ),
              ),
            ),
          ),
        )
        |> or_fail_with("A 500 whose body stops should have an empty body")
      }),
      it("yields an HTTP/2 connection error", fn() {
        // Arrange
        use port <- with("h2_connection_error")
        let request = edge_server.request(port) |> protocols(Http2Only)

        // Act
        let first = stream_yielder(request) |> yielder.first

        // Assert
        first
        |> should
        |> be_equal(
          Ok(
            Error(
              TransportFailure(ConnectionError(
                code: ProtocolError,
                description: connection_error_description,
              )),
            ),
          ),
        )
        |> or_fail_with("A protocol error should give ConnectionError")
      }),
      it("records the status 206 of a partial response", fn() {
        // Arrange
        use port <- with("content_range")
        let assert Ok(rec) =
          recorder.new()
          |> directory(path("edge_yielder_content_range"))
          |> mode(Record)
          |> start()
        let request = edge_server.request(port) |> client.recorder(rec)

        // Act
        let _ = stream_yielder(request) |> to_list
        let statuses =
          get_recordings(rec)
          |> list.map(fn(r) { r.response.status })
        let assert Ok(Nil) = stop(rec)

        // Assert
        statuses
        |> should
        |> be_equal([206])
        |> or_fail_with("A 206 response should be recorded as 206")
      }),
      it("records an empty body with no chunks", fn() {
        // Arrange
        let assert Ok(rec) =
          recorder.new()
          |> directory(path("edge_yielder_empty"))
          |> mode(Record)
          |> start()
        let request = get("/empty") |> client.recorder(rec)

        // Act
        let chunks = stream_yielder(request) |> to_list
        let recorded =
          get_recordings(rec)
          |> list.map(fn(r) {
            case r.response {
              StreamingResponse(status, _, chunks) -> Ok(#(status, chunks))
              BlockingResponse(_, _, _) -> Error(Nil)
            }
          })
        let assert Ok(Nil) = stop(rec)

        // Assert
        #(chunks, recorded)
        |> should
        |> be_equal(#([], [Ok(#(200, []))]))
        |> or_fail_with("An empty body should be saved with no chunks")
      }),
    ]),
    group("start_stream", [
      it("cancels an HTTP/2 stream that times out before headers", fn() {
        // Arrange
        use port <- with("waiting_h2")
        let request = create_silent_request(port) |> protocols(Http2Only)

        // Act
        let failure = start_failed_stream(request)
        let observed = #(failure, load_cancellation())

        // Assert
        observed
        |> should
        |> be_equal(#(TransportFailure(TimedOut(200)), "cancel"))
        |> or_fail_with("The timeout should also reset the stream")
      }),
      it("keeps a chunked error body after early hints and trailers", fn() {
        // Arrange
        use port <- with("hints_then_error")
        let request = edge_server.request(port)

        // Act
        let failure = start_failed_stream(request) |> stream_failure_to_string

        // Assert
        failure
        |> should
        |> be_equal("HTTP 500: helloworld")
        |> or_fail_with("A 103 must not replace the final response")
      }),
      it("reports a connection process killed before headers", fn() {
        // Arrange
        use port <- with("silent")
        let errors = new_subject()
        let request =
          edge_server.request(port)
          |> set_error_handler(fn(failure) { process.send(errors, failure) })
        let _handle = start_stream(request)

        // Act
        let killed = kill_connections(port)
        let observed = #(killed, receive_forever(errors))

        // Assert
        observed
        |> should
        |> be_equal(#(1, TransportFailure(ProcessDown("killed"))))
        |> or_fail_with("A callback should keep the connection exit reason")
      }),
      it("reports an HTTP/2 stream reset before headers", fn() {
        // Arrange
        use port <- with("h2_rst")
        let request = edge_server.request(port) |> protocols(Http2Only)

        // Act
        let failure = start_failed_stream(request)

        // Assert
        failure
        |> should
        |> be_equal(
          TransportFailure(StreamReset(
            code: InternalError,
            description: "Stream reset by server.",
          )),
        )
        |> or_fail_with("A reset affects one stream")
      }),
      it("reports an HTTP/2 connection error before headers", fn() {
        // Arrange
        use port <- with("h2_error_before_headers")
        let request = edge_server.request(port) |> protocols(Http2Only)

        // Act
        let failure = start_failed_stream(request)

        // Assert
        failure
        |> should
        |> be_equal(
          TransportFailure(ConnectionError(
            code: ProtocolError,
            description: connection_error_description,
          )),
        )
        |> or_fail_with("Invalid framing affects the whole connection")
      }),
      it("reports the end of a 204 before any chunk or error", fn() {
        // Arrange
        use port <- with("no_content")
        let events = new_subject()
        let request =
          edge_server.request(port)
          |> set_chunk_handler(fn(_data) {
            process.send(events, Error("chunk"))
          })
          |> set_error_handler(fn(failure) {
            process.send(events, Error(stream_failure_to_string(failure)))
          })
          |> set_end_handler(fn(trailers) { process.send(events, Ok(trailers)) })

        // Act
        let _handle = start_stream(request)
        let event = receive_forever(events)

        // Assert
        event
        |> should
        |> be_equal(Ok([]))
        |> or_fail_with("No Content should end the stream without a body")
      }),
      it("calls on_stream_end for an empty body", fn() {
        // Arrange
        let ended = new_subject()
        let request =
          get("/empty")
          |> set_end_handler(fn(headers) { process.send(ended, headers) })

        // Act
        let _handle = start_stream(request)
        let end = receive(ended, 5000)

        // Assert
        end
        |> should
        |> be_equal(Ok([]))
        |> or_fail_with("An empty body should end the stream at once")
      }),
      it("passes an HTTP/2 connection error to on_stream_error", fn() {
        // Arrange
        use port <- with("h2_connection_error")
        let errors = new_subject()
        let request =
          edge_server.request(port)
          |> protocols(Http2Only)
          |> set_error_handler(fn(failure) { process.send(errors, failure) })

        // Act
        let _handle = start_stream(request)
        let failure = receive(errors, 5000)

        // Assert
        failure
        |> should
        |> be_equal(
          Ok(
            TransportFailure(ConnectionError(
              code: ProtocolError,
              description: connection_error_description,
            )),
          ),
        )
        |> or_fail_with("A protocol error should give ConnectionError")
      }),
      it("records the trailers as the headers of the recording", fn() {
        // Arrange
        use port <- with("trailers")
        let assert Ok(rec) =
          recorder.new()
          |> directory(path("edge_start_trailers"))
          |> mode(Record)
          |> start()
        let ended = new_subject()
        let request =
          edge_server.request(port)
          |> client.recorder(rec)
          |> set_end_handler(fn(_headers) { process.send(ended, Nil) })

        // Act
        let _handle = start_stream(request)
        let _ = receive(ended, 5000)
        let headers =
          get_recordings(rec)
          |> list.map(fn(r) { r.response.headers })
        let assert Ok(Nil) = stop(rec)

        // Assert
        headers
        |> should
        |> be_equal([[#("x-checksum", "abc")]])
        |> or_fail_with("The trailers should be the recorded headers")
      }),
      it("records the status 206 of a partial response", fn() {
        // Arrange
        use port <- with("content_range")
        let assert Ok(rec) =
          recorder.new()
          |> directory(path("edge_start_content_range"))
          |> mode(Record)
          |> start()
        let ended = new_subject()
        let request =
          edge_server.request(port)
          |> client.recorder(rec)
          |> set_end_handler(fn(_headers) { process.send(ended, Nil) })

        // Act
        let _handle = start_stream(request)
        let _ = receive(ended, 5000)
        let statuses =
          get_recordings(rec)
          |> list.map(fn(r) { r.response.status })
        let assert Ok(Nil) = stop(rec)

        // Assert
        statuses
        |> should
        |> be_equal([206])
        |> or_fail_with("A 206 response should be recorded as 206")
      }),
    ]),
  ])
}

fn create_silent_request(port: Int) -> ClientRequest {
  edge_server.request(port) |> timeout(200)
}

fn start_failed_stream(request: ClientRequest) -> StreamFailure {
  let errors = new_subject()
  let _handle =
    request
    |> set_error_handler(fn(failure) { process.send(errors, failure) })
    |> start_stream()
  receive_forever(errors)
}
