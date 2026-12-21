//// Auto-redirect integration tests
////
//// Tests the shim's manual redirect-following logic against live mock server
//// endpoints. Gun does not auto-redirect natively, so the shim implements
//// redirect following for 301, 302, 303, 307, and 308 status codes.

import dream_http_client/client.{
  set_auto_redirect, set_chunk_handler, set_end_handler, start_stream,
  stream_yielder,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/mailbox.{drain_bits}
import fixtures/mock_server.{get}
import gleam/bytes_tree.{concat, to_bit_array}
import gleam/erlang/process.{new_subject, receive}
import gleam/list.{find}
import gleam/result.{all, map}
import gleam/string.{lowercase}
import gleam/yielder.{to_list}

pub fn tests() -> TestSuite {
  describe("auto redirect", [
    group("client.send", [
      it("follows a 301 to /text", fn() {
        // Arrange
        let request = get("/redirect/301")

        // Act
        let response =
          client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        response
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("A 301 should be followed to /text")
      }),
      it("follows a 302 to /text", fn() {
        // Arrange
        let request = get("/redirect/302")

        // Act
        let response =
          client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        response
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("A 302 should be followed to /text")
      }),
      it("follows a 303 to /text", fn() {
        // Arrange
        let request = get("/redirect/303")

        // Act
        let response =
          client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        response
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("A 303 should be followed to /text")
      }),
      it("follows a 307 to /text", fn() {
        // Arrange
        let request = get("/redirect/307")

        // Act
        let response =
          client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        response
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("A 307 should be followed to /text")
      }),
      it("follows a 308 to /text", fn() {
        // Arrange
        let request = get("/redirect/308")

        // Act
        let response =
          client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        response
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("A 308 should be followed to /text")
      }),
      it("returns the 3xx response when auto_redirect is False", fn() {
        // Arrange
        let request = get("/redirect/301") |> set_auto_redirect(False)

        // Act
        let response =
          client.send(request)
          |> map(fn(r) {
            #(
              r.status,
              find(r.headers, fn(h) { lowercase(h.name) == "location" })
                |> map(fn(h) { h.value }),
            )
          })

        // Assert
        response
        |> should
        |> be_equal(Ok(#(301, Ok("/text"))))
        |> or_fail_with("The 301 and its Location header should come back")
      }),
      it("follows a chain of two redirects", fn() {
        // Arrange
        let request = get("/redirect/chain")

        // Act
        let response =
          client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        response
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("Both redirects should be followed")
      }),
      it("follows an absolute Location URL", fn() {
        // Arrange
        let request = get("/redirect/absolute")

        // Act
        let response =
          client.send(request) |> map(fn(r) { #(r.status, r.body) })

        // Assert
        response
        |> should
        |> be_equal(Ok(#(200, <<"Hello, World!">>)))
        |> or_fail_with("An absolute Location should be followed")
      }),
    ]),
    group("client.stream_yielder", [
      it("follows a 301 to /text", fn() {
        // Arrange
        let request = get("/redirect/301")

        // Act
        let body =
          stream_yielder(request)
          |> to_list
          |> all
          |> map(fn(chunks) { concat(chunks) |> to_bit_array })

        // Assert
        body
        |> should
        |> be_equal(Ok(<<"Hello, World!">>))
        |> or_fail_with("The stream should yield the body of /text")
      }),
      it("follows a chain of two redirects", fn() {
        // Arrange
        let request = get("/redirect/chain")

        // Act
        let body =
          stream_yielder(request)
          |> to_list
          |> all
          |> map(fn(chunks) { concat(chunks) |> to_bit_array })

        // Assert
        body
        |> should
        |> be_equal(Ok(<<"Hello, World!">>))
        |> or_fail_with("The stream should yield the body of /text")
      }),
    ]),
    group("client.start_stream", [
      it("follows a 301 to /text", fn() {
        // Arrange
        let chunks = new_subject()
        let ended = new_subject()
        let request =
          get("/redirect/301")
          |> set_chunk_handler(fn(data) { process.send(chunks, data) })
          |> set_end_handler(fn(_headers) { process.send(ended, Nil) })
        let _handle = start_stream(request)

        // Act
        let end = receive(ended, 10_000)
        let body = drain_bits(chunks)

        // Assert
        #(end, body)
        |> should
        |> be_equal(#(Ok(Nil), <<"Hello, World!">>))
        |> or_fail_with("The callbacks should get the body of /text")
      }),
    ]),
  ])
}
