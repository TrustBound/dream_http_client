//// Pull policy seen by the transport and by a connection pool with no
//// other callers. The test server and the reader run in separate processes.

import dream_errors.{Invalid}
import dream_http_client/client.{
  type ClientRequest, Header, Http2Only, HttpFailure, HttpResponse, TimedOut,
  TransportFailure, new, protocols, send, set_pull_idle_timeout, stream_yielder,
}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/application.{
  connection_protocols, lease_count, restart_application,
}
import fixtures/edge_server.{load_cancellation, request, with}
import fixtures/mock_server.{get}
import gleam/bit_array.{concat}
import gleam/bytes_tree.{to_bit_array}
import gleam/erlang/process.{type Pid, new_subject, receive_forever, spawn}
import gleam/list
import gleam/result.{all}
import gleam/yielder.{Next, step, to_list}
import snippets/doc_client_pull.{set_download_policy}
import snippets/doc_client_pull_idle.{set_reader_pause}

pub fn tests() -> TestSuite {
  describe("pull stream demand", [
    it("keeps read-ahead for an ordinary yielder", fn() {
      // Arrange
      use port <- with("chunks")
      let reader = request(port)

      // Act
      let calls = load_flow_requests(reader)

      // Assert
      calls
      |> should
      |> be_equal(Ok(#([16, 1], [1])))
      |> or_fail_with("Each consumed chunk should replenish the initial window")
    }),
    it("asks for one piece per pull on HTTP/1.1", fn() {
      // Arrange
      use port <- with("chunks")
      let reader = request(port) |> set_download_policy

      // Act
      let calls = load_flow_requests(reader)

      // Assert
      calls
      |> should
      |> be_equal(Ok(#([1], [1])))
      |> or_fail_with("A pull should grant no extra work to the connection")
    }),
    it("asks for one piece per pull on HTTP/2", fn() {
      // Arrange
      use port <- with("h2s_sixteen_parts")
      let reader = request(port) |> set_download_policy |> protocols(Http2Only)

      // Act
      let calls = load_flow_requests(reader)

      // Assert
      calls
      |> should
      |> be_equal(Ok(#([1], [1])))
      |> or_fail_with("A pull should grant no extra work to the stream")
    }),
    it(
      "cancels an unfinished response when its reader exits without a deadline",
      fn() {
        // Arrange
        restart_application()
        use port <- with("paused_http")
        let reader = request(port) |> set_download_policy
        let chunks = new_subject()

        // Act
        let _reader =
          spawn(fn() {
            let assert Next(Ok(chunk), _) = stream_yielder(reader) |> step
            process.send(chunks, to_bit_array(chunk))
          })
        let observed = #(
          receive_forever(chunks),
          load_cancellation(),
          lease_count(),
        )

        // Assert
        observed
        |> should
        |> be_equal(#(<<"one">>, "closed", 0))
        |> or_fail_with(
          "The socket and its lease should go away with the reader",
        )
      },
    ),
    it("returns a short completed response to the pool on its last chunk", fn() {
      // Arrange
      restart_application()
      use port <- with("content_range")
      let reader = request(port)

      // Act
      let assert Next(Ok(body), _rest) = stream_yielder(reader) |> step
      let observed = #(
        to_bit_array(body),
        lease_count(),
        connection_protocols(port),
      )

      // Assert
      observed
      |> should
      |> be_equal(#(<<"part">>, 0, ["http"]))
      |> or_fail_with(
        "A caller that has all bytes should no longer hold a lease",
      )
    }),
    it("closes an idle HTTP/1.1 response while the reader stays alive", fn() {
      // Arrange
      restart_application()
      use port <- with("paused_http")
      let assert Ok(reader) = request(port) |> set_reader_pause(300)

      // Act
      let observed = load_idle_result(reader)

      // Assert
      observed
      |> should
      |> be_equal(#(
        <<"one">>,
        "closed",
        0,
        [Error(TransportFailure(TimedOut(300)))],
        Ok(<<"new">>),
      ))
      |> or_fail_with(
        "The next request should use a fresh socket after idle cleanup",
      )
    }),
    it("cancels an idle HTTP/2 stream and reuses its connection", fn() {
      // Arrange
      restart_application()
      use port <- with("paused_h2")
      let assert Ok(reader) =
        request(port)
        |> protocols(Http2Only)
        |> set_download_policy
        |> set_reader_pause(300)

      // Act
      let observed = load_idle_result(reader)

      // Assert
      observed
      |> should
      |> be_equal(#(
        <<"one">>,
        "cancel",
        0,
        [Error(TransportFailure(TimedOut(300)))],
        Ok(<<"same">>),
      ))
      |> or_fail_with("Cancellation should free only the unfinished stream")
    }),
    it("keeps waiting for a slow server while the caller is reading", fn() {
      // Arrange
      let assert Ok(reader) =
        get("/stream/burst") |> set_download_policy |> set_reader_pause(300)

      // Act
      let response =
        stream_yielder(reader)
        |> to_list
        |> all
        |> result.map(join_chunks)

      // Assert
      response
      |> should
      |> be_equal(
        Ok(<<"Burst 1\nBurst 2\nBurst 3\nBurst 4\nBurst 5\nBurst 6\nBurst 7\n">>),
      )
      |> or_fail_with("The idle deadline should only apply between reads")
    }),
    it("returns a complete HTTP error body even with one chunk per pull", fn() {
      // Arrange
      use port <- with("server_error")
      let assert Ok(reader) =
        request(port) |> set_download_policy |> set_reader_pause(300)

      // Act
      let response = stream_yielder(reader) |> to_list

      // Assert
      response
      |> should
      |> be_equal([
        Error(
          HttpFailure(
            HttpResponse(500, [Header("content-length", "4")], <<"oops">>),
          ),
        ),
      ])
      |> or_fail_with("A failed request should retain the actual HTTP failure")
    }),
    it(
      "retires a paused HTTP/1.1 socket as soon as the final bytes arrive",
      fn() {
        // Arrange
        restart_application()
        use port <- with("content_range")
        let reader = request(port) |> set_download_policy

        // Act
        let assert Next(Ok(body), rest) = stream_yielder(reader) |> step
        let leases = lease_count()
        let connections = connection_protocols(port)
        let response = #(to_bit_array(body), leases, connections, to_list(rest))

        // Assert
        response
        |> should
        |> be_equal(#(<<"part">>, 0, [], []))
        |> or_fail_with(
          "Final data should release a paused socket before another pull",
        )
      },
    ),
    it("accepts the shortest positive reader pause", fn() {
      // Act
      let setting = new() |> set_pull_idle_timeout(1)

      // Assert
      setting |> should |> be_ok() |> or_fail_with("One millisecond is valid")
    }),
    it("accepts the longest supported reader pause", fn() {
      // Act
      let setting = new() |> set_pull_idle_timeout(4_294_967_295)

      // Assert
      setting
      |> should
      |> be_ok()
      |> or_fail_with("The largest receive timeout is valid")
    }),
    it("rejects a negative reader pause and keeps the value", fn() {
      // Act
      let setting = new() |> set_pull_idle_timeout(-1)

      // Assert
      setting
      |> should
      |> be_equal(
        Error(Invalid("pull idle timeout must be 1 to 4294967295 ms", -1)),
      )
      |> or_fail_with(
        "An invalid reader pause should fail during configuration",
      )
    }),
    it("rejects a zero reader pause and keeps the value", fn() {
      // Act
      let setting = new() |> set_pull_idle_timeout(0)

      // Assert
      setting
      |> should
      |> be_equal(
        Error(Invalid("pull idle timeout must be 1 to 4294967295 ms", 0)),
      )
      |> or_fail_with(
        "An invalid reader pause should fail during configuration",
      )
    }),
    it(
      "rejects a reader pause beyond the Erlang receive range and keeps the value",
      fn() {
        // Act
        let setting = new() |> set_pull_idle_timeout(4_294_967_296)

        // Assert
        setting
        |> should
        |> be_equal(
          Error(Invalid(
            "pull idle timeout must be 1 to 4294967295 ms",
            4_294_967_296,
          )),
        )
        |> or_fail_with(
          "An invalid reader pause should fail during configuration",
        )
      },
    ),
  ])
}

// The server must observe cancellation and the pool must have its lease
// back before this process tries the next read.
fn load_idle_result(reader: ClientRequest) {
  let assert Next(Ok(body), rest) = stream_yielder(reader) |> step
  let cancellation = load_cancellation()
  let leases = lease_count()
  let items = to_list(rest)
  let next = send(reader) |> result.map(fn(response) { response.body })
  #(to_bit_array(body), cancellation, leases, items, next)
}

fn join_chunks(chunks) {
  chunks |> list.map(to_bit_array) |> concat
}

fn load_flow_requests(request: ClientRequest) {
  let observer = start_trace()
  let assert Next(Ok(_first), rest) = stream_yielder(request) |> step
  let first = load_requests(observer)
  let assert Next(Ok(_second), tail) = step(rest)
  let second = load_requests(observer)
  stop_trace(observer)
  let remaining = to_list(tail) |> all
  result.map(remaining, fn(_chunks) { #(first, second) })
}

@external(erlang, "pull_probe_ffi", "start")
fn start_trace() -> Pid

@external(erlang, "pull_probe_ffi", "requests")
fn load_requests(observer: Pid) -> List(Int)

@external(erlang, "pull_probe_ffi", "stop")
fn stop_trace(observer: Pid) -> Nil
