//// HTTP/2 over cleartext (h2c) against the local mock server.

import dream_http_client/client.{
  Header, Http1Only, Http2Only, RequestError, ResponseError, body,
  cancel_stream_handle, on_stream_chunk, on_stream_end, on_stream_error,
  on_stream_start, protocols, start_stream, stream_yielder,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/mailbox.{drain_bits, take}
import fixtures/mock_server.{get}
import gleam/bytes_tree.{concat, to_bit_array}
import gleam/erlang/process.{new_subject, receive, spawn_unlinked}
import gleam/http.{Post}
import gleam/list.{each, find}
import gleam/result.{all, map, map_error, try}
import gleam/string.{lowercase}
import gleam/yielder.{to_list}

pub fn tests() -> TestSuite {
  describe("h2c", [
    group("client.send", [
      it("send to /text returns its body", fn() {
        // Arrange
        let request = get("/text") |> protocols(Http2Only)

        // Act
        let value = client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        value
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("h2c should route to /text")
      }),
      it("send to /json returns its body", fn() {
        // Arrange
        let request = get("/json") |> protocols(Http2Only)

        // Act
        let value = client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        value
        |> should
        |> be_equal(
          Ok(#(200, <<"{\"message\":\"Hello, World!\",\"success\":true}">>)),
        )
        |> or_fail_with("h2c should route to /json")
      }),
      it("send to /status/500 returns a ResponseError", fn() {
        // Arrange
        let request = get("/status/500") |> protocols(Http2Only)

        // Act
        let value =
          client.send(request)
          |> map_error(fn(error) {
            case error {
              ResponseError(response) -> Ok(response.status)
              RequestError(transport) -> Error(transport)
            }
          })

        // Assert
        value
        |> should
        |> be_equal(Error(Ok(500)))
        |> or_fail_with("h2c should surface the 500")
      }),
      it("send POST with a body returns 201", fn() {
        // Arrange
        let request =
          mock_server.request(Post, "/post")
          |> protocols(Http2Only)
          |> body("{\"key\":\"value\"}")
          |> client.headers([Header("Content-Type", "application/json")])

        // Act
        let value = client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        value
        |> should
        |> be_equal(
          Ok(
            #(201, <<
              "{\"method\":\"POST\",\"url\":\"/post\",\"data\":\"{\\\"key\\\":\\\"value\\\"}\"}",
            >>),
          ),
        )
        |> or_fail_with("h2c POST should echo the body")
      }),
      it("send decompresses a gzip body", fn() {
        // Arrange
        let request = get("/gzip") |> protocols(Http2Only)

        // Act
        let value = client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        value
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("h2c should decompress gzip")
      }),
      it("send returns the response headers", fn() {
        // Arrange
        let request = get("/text") |> protocols(Http2Only)

        // Act
        let value =
          client.send(request)
          |> map(fn(response) {
            find(response.headers, fn(header) {
              lowercase(header.name) == "content-type"
            })
            |> map(fn(header) { header.value })
          })

        // Assert
        value
        |> should
        |> be_equal(Ok(Ok("text/plain; charset=utf-8")))
        |> or_fail_with("h2c should return the Content-Type header")
      }),
      it("three concurrent sends all return the body", fn() {
        // Arrange
        let results = new_subject()

        // Act
        each([1, 2, 3], fn(_) {
          spawn_unlinked(fn() {
            let request = get("/text") |> protocols(Http2Only)
            process.send(
              results,
              client.send(request) |> map(fn(r) { #(r.status, r.body) }),
            )
          })
        })
        let value = take(results, 3, 10_000)

        // Assert
        value
        |> should
        |> be_equal([
          Ok(#(200, <<"Hello, World!">>)),
          Ok(#(200, <<"Hello, World!">>)),
          Ok(#(200, <<"Hello, World!">>)),
        ])
        |> or_fail_with("All three h2c sends should succeed")
      }),
      it("HTTP/1.1 still works after an h2c request", fn() {
        // Arrange
        let assert Ok(_h2c) = client.send(get("/text") |> protocols(Http2Only))
        let request = get("/text")

        // Act
        let value = client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        value
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("HTTP/1.1 should work after h2c")
      }),
    ]),
    group("client.stream_yielder", [
      it("stream_yielder gets every chunk of /stream/fast", fn() {
        // Arrange
        let request = get("/stream/fast") |> protocols(Http2Only)

        // Act
        let value =
          stream_yielder(request)
          |> to_list
          |> all
          |> map(fn(chunks) { concat(chunks) |> to_bit_array })

        // Assert
        value
        |> should
        |> be_equal(
          Ok(<<
            "Chunk 1\nChunk 2\nChunk 3\nChunk 4\nChunk 5\n",
            "Chunk 6\nChunk 7\nChunk 8\nChunk 9\nChunk 10\n",
          >>),
        )
        |> or_fail_with("h2c stream should yield all chunks")
      }),
      it("stream_yielder decompresses gzip chunks", fn() {
        // Arrange
        let request = get("/stream/gzip") |> protocols(Http2Only)

        // Act
        let value =
          stream_yielder(request)
          |> to_list
          |> all
          |> map(fn(chunks) { concat(chunks) |> to_bit_array })

        // Assert
        value
        |> should
        |> be_equal(Ok(<<"Chunk 1\nChunk 2\nChunk 3\nChunk 4\nChunk 5\n">>))
        |> or_fail_with("h2c stream should decompress gzip")
      }),
      it("Http1Only stream_yielder gets every chunk", fn() {
        // Arrange
        let request = get("/stream/fast") |> protocols(Http1Only)

        // Act
        let value =
          stream_yielder(request)
          |> to_list
          |> all
          |> map(fn(chunks) { concat(chunks) |> to_bit_array })

        // Assert
        value
        |> should
        |> be_equal(
          Ok(<<
            "Chunk 1\nChunk 2\nChunk 3\nChunk 4\nChunk 5\n",
            "Chunk 6\nChunk 7\nChunk 8\nChunk 9\nChunk 10\n",
          >>),
        )
        |> or_fail_with("Http1Only stream should yield all chunks")
      }),
      it("Http1Only send returns the body", fn() {
        // Arrange
        let request = get("/text") |> protocols(Http1Only)

        // Act
        let value = client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        value
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("Http1Only should return the body")
      }),
    ]),
    group("client.start_stream", [
      it("start_stream delivers every chunk", fn() {
        // Arrange
        let chunks = new_subject()
        let ended = new_subject()
        let request =
          get("/stream/fast")
          |> protocols(Http2Only)
          |> on_stream_chunk(fn(data) { process.send(chunks, data) })
          |> on_stream_end(fn(_headers) { process.send(ended, True) })
          |> on_stream_error(fn(_failure) { process.send(ended, False) })
        let assert Ok(_handle) = start_stream(request)

        // Act
        let end = receive(ended, 10_000)
        let value = #(end, drain_bits(chunks))

        // Assert
        value
        |> should
        |> be_equal(
          #(Ok(True), <<
            "Chunk 1\nChunk 2\nChunk 3\nChunk 4\nChunk 5\n",
            "Chunk 6\nChunk 7\nChunk 8\nChunk 9\nChunk 10\n",
          >>),
        )
        |> or_fail_with("h2c start_stream should deliver every chunk")
      }),
      it("start_stream passes the headers to on_stream_start", fn() {
        // Arrange
        let started = new_subject()
        let request =
          get("/stream/fast")
          |> protocols(Http2Only)
          |> on_stream_start(fn(headers) { process.send(started, headers) })

        // Act
        let assert Ok(handle) = start_stream(request)
        let value =
          receive(started, 10_000)
          |> try(fn(headers) {
            find(headers, fn(header) {
              lowercase(header.name) == "content-type"
            })
          })
          |> map(fn(header) { header.value })
        cancel_stream_handle(handle)

        // Assert
        value
        |> should
        |> be_equal(Ok("text/plain"))
        |> or_fail_with("on_stream_start should get the Content-Type header")
      }),
    ]),
  ])
}
