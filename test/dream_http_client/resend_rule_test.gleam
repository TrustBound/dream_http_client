//// Tests for the rule that decides when the client sends a request once
//// more on another connection (RFC 9110, section 9.2.2; RFC 9113, sections
//// 6.8 and 8.7).
////
//// The `close` server reads a request and closes the connection with no
//// answer, so the server can have processed it. The client sends an
//// idempotent request (GET, PUT, DELETE) once more, and a POST or PATCH
//// only once. The server counts the requests it read.

import dream_http_client/client.{
  type ClientRequest, type HttpResponse, type SendError, type StreamFailure,
  type StreamMessage, Goaway, Http2Only, NoError, ProcessDown, RemoteClosed,
  RequestError, StreamError, TransportFailure, body, on_stream_error, protocols,
  start_stream, stream_to, stream_yielder, timeout,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/edge_server.{
  lose_connections, requests_received, stop_connections, suspend_connections,
  with,
}
import gleam/bytes_tree.{type BytesTree}
import gleam/erlang/process.{type Subject, new_subject, receive, spawn}
import gleam/http.{type Method, Delete, Get, Patch, Post, Put}
import gleam/result
import gleam/yielder.{take, to_list}

pub fn tests() -> TestSuite {
  describe("sending a request again after the connection closed", [
    group("send", [
      it("sends a POST once", fn() {
        // Arrange
        use port <- with("close")

        // Act
        let outcome = send_and_count(port, Post)

        // Assert
        outcome
        |> should
        |> be_equal(#(Error(RequestError(RemoteClosed)), 1))
        |> or_fail_with("A POST must not be sent again")
      }),
      it("sends a PATCH once", fn() {
        // Arrange
        use port <- with("close")

        // Act
        let outcome = send_and_count(port, Patch)

        // Assert
        outcome
        |> should
        |> be_equal(#(Error(RequestError(RemoteClosed)), 1))
        |> or_fail_with("A PATCH must not be sent again")
      }),
      it("sends a POST once when its connection process stopped", fn() {
        // Arrange
        use port <- with("silent")
        let results = new_subject()
        let post = request(port, Post) |> timeout(600)
        spawn(fn() { process.send(results, client.send(post)) })
        let stopped = stop_connections(port)

        // Act
        let result = receive(results, 5000)

        // Assert
        #(stopped, result, requests_received(port))
        |> should
        |> be_equal(#(1, Ok(Error(RequestError(ProcessDown("shutdown")))), 1))
        |> or_fail_with("A POST on a stopped connection must not be sent again")
      }),
      it("sends a POST again when gun stopped before it took the request", fn() {
        // Arrange
        use port <- with("empty")
        let _ = client.send(edge_server.request(port))
        let suspended = suspend_connections(port)
        let results = new_subject()
        let post = request(port, Post)
        spawn(fn() {
          process.send(results, post |> client.send() |> result.map(status))
        })
        let lost = lose_connections(port)

        // Act
        let result = receive(results, 5000)

        // Assert
        #(suspended, lost, result, requests_received(port))
        |> should
        |> be_equal(#(1, 1, Ok(Ok(200)), 2))
        |> or_fail_with("A request that gun never took should be sent again")
      }),
      it("sends a GET twice", fn() {
        // Arrange
        use port <- with("close")

        // Act
        let outcome = send_and_count(port, Get)

        // Assert
        outcome
        |> should
        |> be_equal(#(Error(RequestError(RemoteClosed)), 2))
        |> or_fail_with("A GET should be sent once more")
      }),
      it("sends a PUT twice", fn() {
        // Arrange
        use port <- with("close")

        // Act
        let outcome = send_and_count(port, Put)

        // Assert
        outcome
        |> should
        |> be_equal(#(Error(RequestError(RemoteClosed)), 2))
        |> or_fail_with("A PUT should be sent once more")
      }),
      it("sends a DELETE twice", fn() {
        // Arrange
        use port <- with("close")

        // Act
        let outcome = send_and_count(port, Delete)

        // Assert
        outcome
        |> should
        |> be_equal(#(Error(RequestError(RemoteClosed)), 2))
        |> or_fail_with("A DELETE should be sent once more")
      }),
    ]),
    group("stream_yielder", [
      it("sends a POST once", fn() {
        // Arrange
        use port <- with("close")

        // Act
        let outcome = yield_and_count(port, Post)

        // Assert
        outcome
        |> should
        |> be_equal(#([Error(TransportFailure(RemoteClosed))], 1))
        |> or_fail_with("A streamed POST must not be sent again")
      }),
      it("sends a GET twice", fn() {
        // Arrange
        use port <- with("close")

        // Act
        let outcome = yield_and_count(port, Get)

        // Assert
        outcome
        |> should
        |> be_equal(#([Error(TransportFailure(RemoteClosed))], 2))
        |> or_fail_with("A streamed GET should be sent once more")
      }),
    ]),
    group("start_stream", [
      it("sends a POST once", fn() {
        // Arrange
        use port <- with("close")

        // Act
        let outcome = start_stream_and_count(port, Post)

        // Assert
        outcome
        |> should
        |> be_equal(#(Ok(TransportFailure(RemoteClosed)), 1))
        |> or_fail_with("A POST from start_stream must not be sent again")
      }),
      it("sends a GET twice", fn() {
        // Arrange
        use port <- with("close")

        // Act
        let outcome = start_stream_and_count(port, Get)

        // Assert
        outcome
        |> should
        |> be_equal(#(Ok(TransportFailure(RemoteClosed)), 2))
        |> or_fail_with("A GET from start_stream should be sent once more")
      }),
    ]),
    group("stream_to", [
      it("sends a POST once", fn() {
        // Arrange
        use port <- with("close")

        // Act
        let outcome = stream_to_and_count(port, Post)

        // Assert
        outcome
        |> should
        |> be_equal(#(Ok(TransportFailure(RemoteClosed)), 1))
        |> or_fail_with("A POST from stream_to must not be sent again")
      }),
      it("sends a GET twice", fn() {
        // Arrange
        use port <- with("close")

        // Act
        let outcome = stream_to_and_count(port, Get)

        // Assert
        outcome
        |> should
        |> be_equal(#(Ok(TransportFailure(RemoteClosed)), 2))
        |> or_fail_with("A GET from stream_to should be sent once more")
      }),
    ]),
    group("HTTP/2", [
      it("sends a POST once when the connection closed", fn() {
        // Arrange
        use port <- with("h2_close")

        // Act
        let outcome = send_http2_and_count(port, Post)

        // Assert
        outcome
        |> should
        |> be_equal(#(Error(RequestError(RemoteClosed)), 1))
        |> or_fail_with("A POST on a closed HTTP/2 connection is sent once")
      }),
      it("sends a GET twice when the connection closed", fn() {
        // Arrange
        use port <- with("h2_close")

        // Act
        let outcome = send_http2_and_count(port, Get)

        // Assert
        outcome
        |> should
        |> be_equal(#(Error(RequestError(RemoteClosed)), 2))
        |> or_fail_with("A GET on a closed HTTP/2 connection is sent again")
      }),
      it("sends a POST again after a GOAWAY that did not keep it", fn() {
        // Arrange
        use port <- with("h2_goaway")

        // Act
        let outcome = send_http2_and_count(port, Post)

        // Assert
        outcome
        |> should
        |> be_equal(#(
          Error(
            RequestError(Goaway(
              code: NoError,
              description: "The connection is going away.",
            )),
          ),
          2,
        ))
        |> or_fail_with("A GOAWAY that did not keep the stream allows a resend")
      }),
      it("sends a POST again after REFUSED_STREAM", fn() {
        // Arrange
        use port <- with("h2s_refuse_first")

        // Act
        let outcome =
          request(port, Post)
          |> protocols(Http2Only)
          |> client.send()
          |> result.map(fn(response) { #(response.status, response.body) })

        // Assert
        outcome
        |> should
        |> be_equal(Ok(#(200, <<"ok">>)))
        |> or_fail_with("A refused stream was not processed, so it is resent")
      }),
    ]),
  ])
}

fn request(port: Int, method: Method) -> ClientRequest {
  edge_server.request(port)
  |> client.method(method)
  |> body("order=42")
}

fn status(response: HttpResponse) -> Int {
  response.status
}

fn send_and_count(port: Int, method: Method) -> #(Result(Int, SendError), Int) {
  let result =
    request(port, method)
    |> client.send()
    |> result.map(fn(response) { response.status })
  #(result, requests_received(port))
}

fn send_http2_and_count(
  port: Int,
  method: Method,
) -> #(Result(Int, SendError), Int) {
  let result =
    request(port, method)
    |> protocols(Http2Only)
    |> client.send()
    |> result.map(fn(response) { response.status })
  #(result, requests_received(port))
}

fn yield_and_count(
  port: Int,
  method: Method,
) -> #(List(Result(BytesTree, StreamFailure)), Int) {
  let items =
    request(port, method)
    |> stream_yielder()
    |> take(5)
    |> to_list()
  #(items, requests_received(port))
}

fn start_stream_and_count(
  port: Int,
  method: Method,
) -> #(Result(StreamFailure, Nil), Int) {
  let failures = new_subject()
  let started =
    request(port, method)
    |> on_stream_error(fn(failure) { process.send(failures, failure) })
    |> start_stream()
  let failure = case started {
    Ok(_handle) -> receive(failures, 5000)
    Error(_reason) -> Error(Nil)
  }
  #(failure, requests_received(port))
}

fn stream_to_and_count(
  port: Int,
  method: Method,
) -> #(Result(StreamFailure, Nil), Int) {
  let inbox = new_subject()
  let started = request(port, method) |> stream_to(inbox)
  let failure = case started {
    Ok(_request_id) -> receive_failure(inbox)
    Error(_reason) -> Error(Nil)
  }
  #(failure, requests_received(port))
}

/// Receives messages until the stream fails or ends.
fn receive_failure(
  inbox: Subject(StreamMessage),
) -> Result(StreamFailure, Nil) {
  case receive(inbox, 5000) {
    Ok(StreamError(error: failure, ..)) -> Ok(failure)
    Ok(_other) -> receive_failure(inbox)
    Error(Nil) -> Error(Nil)
  }
}
