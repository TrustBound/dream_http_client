//// The server has the request but has sent no response headers. Stopping
//// the callback must end the request on the wire and free its pool lease.

import dream_http_client/client.{
  Http2Only, protocols, run_until_stream_ends, send, start_stream,
  stop_stream_handle,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/application.{lease_count, restart_application}
import fixtures/edge_server.{load_cancellation, request, with}
import gleam/erlang/process.{type Pid}
import gleam/result.{map}

pub fn tests() -> TestSuite {
  describe("stopping a callback before response headers", [
    it("sends no request when stopped during the HTTP/2 handshake", fn() {
      // Arrange
      restart_application()
      use port <- with("pending_settings")
      let client = request(port) |> protocols(Http2Only)
      let handle = start_stream(client)
      let peer = load_waiting_peer()

      // Act
      stop_stream_handle(handle)
      run_until_stream_ends(handle)
      start_handshake(peer)
      let next = send(client) |> map(fn(response) { response.body })
      let observed = #(next, lease_count())

      // Assert
      observed
      |> should
      |> be_equal(#(Ok(<<"1/1">>), 0))
      |> or_fail_with(
        "The next call should be stream 1 on the first connection",
      )
    }),
    it("closes the unfinished HTTP/1.1 socket", fn() {
      // Arrange
      restart_application()
      use port <- with("waiting_http")
      let client = request(port)
      let handle = start_stream(client)
      load_request()

      // Act
      stop_stream_handle(handle)
      let cancellation = load_cancellation()
      let next = send(client) |> map(fn(response) { response.body })
      let observed = #(cancellation, next, lease_count())

      // Assert
      observed
      |> should
      |> be_equal(#("closed", Ok(<<"new">>), 0))
      |> or_fail_with("The next call should get a fresh connection")
    }),
    it("resets just the unfinished stream on an HTTP/2 connection", fn() {
      // Arrange
      restart_application()
      use port <- with("waiting_h2")
      let client = request(port) |> protocols(Http2Only)
      let handle = start_stream(client)
      load_request()

      // Act
      stop_stream_handle(handle)
      let cancellation = load_cancellation()
      let next = send(client) |> map(fn(response) { response.body })
      let observed = #(cancellation, next, lease_count())

      // Assert
      observed
      |> should
      |> be_equal(#("cancel", Ok(<<"same">>), 0))
      |> or_fail_with("The next call should reuse the same HTTP/2 connection")
    }),
  ])
}

@external(erlang, "edge_server_ffi", "await_request")
fn load_request() -> Nil

@external(erlang, "edge_server_ffi", "await_settings")
fn load_waiting_peer() -> Pid

@external(erlang, "edge_server_ffi", "send_settings")
fn start_handshake(peer: Pid) -> Nil
