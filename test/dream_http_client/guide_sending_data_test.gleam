//// Tests for the snippets of the sending data guide
//// (docs/guides/sending-data.md). Each test sends a snippet's request to
//// the local mock server or to an edge server that echoes the request, and
//// asserts the exact value that the guide shows. The output that the guide
//// shows in a `text` block is a file in `test/outputs/`, and the tests
//// compare it with the real output.

import dream_http_client/client.{
  type ClientRequest, type HttpResponse, type SendError, Header, RequestError,
  Unexpected, add_header, get_headers, host, new, parse_body_text, path, query,
  scheme, send, set_body_bits,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/edge_server.{with}
import fixtures/mock_server.{closed_port, get}
import fixtures/output_file.{read}
import gleam/http.{Http, Post}
import gleam/int.{to_string}
import gleam/list.{filter}
import gleam/result
import gleam/string.{drop_end, inspect, split, starts_with}
import snippets/guide_sending_data_create.{create_todo}
import snippets/guide_sending_data_headers.{authorized}
import snippets/guide_sending_data_responses.{explain, header_value}
import snippets/guide_sending_data_search.{search_todos}
import snippets/guide_sending_data_update.{delete_todo, mark_done, replace_todo}
import snippets/guide_sending_data_upload.{upload}

pub fn tests() -> TestSuite {
  describe("sending data guide", [
    group("steps", [
      it("step 1: create_todo posts the JSON body", fn() {
        // Act
        let answer = status_and_body(create_todo(api(), "Buy milk"))

        // Assert
        answer
        |> should
        |> be_equal(Ok(#(201, drop_end(read("guide_sending_data_create"), 1))))
        |> or_fail_with("The mock server should echo the JSON body")
      }),
      it("step 2: replace_todo, mark_done and delete_todo", fn() {
        // Act
        let lines = [
          "replace_todo(api, \"Buy oat milk\") -> "
            <> status_line(replace_todo(api(), "Buy oat milk")),
          "mark_done(api)                    -> "
            <> status_line(mark_done(api())),
          "delete_todo(api)                  -> "
            <> status_line(delete_todo(api())),
        ]

        // Assert
        output_file.lines(lines)
        |> should
        |> be_equal(read("guide_sending_data_update"))
        |> or_fail_with("The mock server should echo each request")
      }),
      it("step 3: search_todos encodes the query", fn() {
        // Act
        let answer = status_and_body(search_todos(api(), "milk & eggs", 2))

        // Assert
        answer
        |> should
        |> be_equal(Ok(#(200, drop_end(read("guide_sending_data_search"), 1))))
        |> or_fail_with("The query should reach the server encoded")
      }),
      it("step 4: authorized adds the headers the server receives", fn() {
        // Arrange
        use port <- with("echo_head")
        let request =
          edge_server.request(port)
          |> path("/items")
          |> authorized("test-token-123")

        // Act
        let head = received_head(request)

        // Assert
        head
        |> result.map(output_file.lines)
        |> should
        |> be_equal(Ok(read("guide_sending_data_headers")))
        |> or_fail_with("The server should receive both headers")
      }),
      it("step 5: upload sends bytes that are not text", fn() {
        // Arrange
        use port <- with("echo_body")
        let bytes = <<137, 80, 78, 71, 0, 255>>

        // Act
        let echoed = upload(edge_server.request(port), bytes)

        // Assert
        echoed
        |> should
        |> be_equal(Ok(<<137, 80, 78, 71, 0, 255>>))
        |> or_fail_with("The server should get the exact bytes")
      }),
      it("step 6: header_value and explain", fn() {
        // Arrange
        use port <- with("echo_head")

        // Act
        let value =
          send(edge_server.request(port))
          |> result.replace_error(Nil)
          |> result.try(header_value(_, "x-request-id"))
        let lines = [
          "header_value(response, \"x-request-id\")          -> "
            <> inspect(value)
            <> "      (the server sent X-Request-Id: req-42)",
          "explain(send(api |> path(\"/status/422\")))       -> "
            <> inspect(explain(send(get("/status/422")))),
          "explain(send(api |> port(1)))                   -> "
            <> inspect(explain(send(closed_port("/")))),
          "explain(send(api |> path(\"/text\")))             -> "
            <> inspect(explain(send(get("/text")))),
        ]

        // Assert
        output_file.lines(lines)
        |> should
        |> be_equal(read("guide_sending_data_responses"))
        |> or_fail_with("explain shows the status, the body or the error")
      }),
    ]),
    group("failures and pitfalls", [
      it("text bytes that are not UTF-8 get a 400 from /post", fn() {
        // Arrange
        let request =
          mock_server.request(Post, "/post")
          |> set_body_bits(<<255, 0>>)

        // Act
        let message = explain(send(request))

        // Assert
        message
        |> should
        |> be_equal(
          "Refused with 400: {\"error\":\"Request body is not UTF-8 text\"}",
        )
        |> or_fail_with("The mock server refuses a body that is not text")
      }),
      it("a raw space in the query is not a valid URI", fn() {
        // Arrange
        let request = get("/get") |> query("q=milk and eggs")

        // Act
        let result = send(request) |> result.map(fn(r) { r.status })

        // Assert
        result
        |> should
        |> be_equal(Error(RequestError(Unexpected("invalid_uri"))))
        |> or_fail_with("A raw space should fail")
      }),
      it("the client sends no content-type of its own", fn() {
        // Arrange
        let request =
          mock_server.request(Post, "/content-type")
          |> client.body("{}")

        // Act
        let answer = status_and_body(send(request))

        // Assert
        answer
        |> should
        |> be_equal(Ok(#(200, "")))
        |> or_fail_with("The server should see no content-type")
      }),
      it("a header name in capitals finds nothing", fn() {
        // Arrange
        use port <- with("echo_head")

        // Act
        let value =
          send(edge_server.request(port))
          |> result.replace_error(Nil)
          |> result.try(header_value(_, "X-Request-Id"))

        // Assert
        value
        |> should
        |> be_equal(Error(Nil))
        |> or_fail_with("Names come in lower case")
      }),
      it("headers replaces the headers that add_header added", fn() {
        // Arrange
        let request =
          new()
          |> add_header("authorization", "Bearer test-token-123")
          |> client.headers([Header("accept", "application/json")])

        // Act
        let headers = get_headers(request)

        // Assert
        headers
        |> should
        |> be_equal([Header("accept", "application/json")])
        |> or_fail_with("headers should replace the list")
      }),
      it("the client asks for gzip and decompresses it", fn() {
        // Act
        let answer = status_and_body(send(get("/gzip")))

        // Assert
        answer
        |> should
        |> be_equal(Ok(#(200, "Hello, World!")))
        |> or_fail_with("The gzip body should arrive decompressed")
      }),
    ]),
  ])
}

fn api() -> ClientRequest {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> client.port(mock_server.port())
}

/// The status and the body of a response, as `200 {...}`.
fn status_line(result: Result(HttpResponse, SendError)) -> String {
  case status_and_body(result) {
    Ok(#(status, body)) -> to_string(status) <> " " <> body
    Error(reason) -> reason
  }
}

fn status_and_body(
  result: Result(HttpResponse, SendError),
) -> Result(#(Int, String), String) {
  use response <- result.try(result.map_error(result, inspect))
  use text <- result.map(parse_body_text(response) |> result.map_error(inspect))
  #(response.status, text)
}

/// The lines of the request head that the echo_head server received,
/// without the host line, whose port changes from run to run.
fn received_head(request: ClientRequest) -> Result(List(String), String) {
  use response <- result.try(send(request) |> result.map_error(inspect))
  use text <- result.map(parse_body_text(response) |> result.map_error(inspect))
  split(text, "\r\n")
  |> filter(fn(line) { line != "" && !starts_with(line, "host: ") })
}
