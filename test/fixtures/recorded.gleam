//// Recorded requests and responses that tests use as input.

import dream_http_client/recording.{
  type RecordedRequest, type RecordedResponse, type Recording, BlockingResponse,
  RecordedRequest, Recording, StreamingResponse,
}
import dream_http_client/storage.{load_recordings}
import gleam/http.{Get, Http, Post}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result

/// A recorded `GET http://localhost:9876/text` with no headers and no body.
pub fn text_request() -> RecordedRequest {
  RecordedRequest(
    method: Get,
    scheme: Http,
    host: "localhost",
    port: Some(9876),
    path: "/text",
    query: None,
    headers: [],
    body: <<>>,
  )
}

/// A blocking 200 response with no headers and `body`.
pub fn ok_response(body: String) -> RecordedResponse {
  BlockingResponse(status: 200, headers: [], body: <<body:utf8>>)
}

/// A recorded POST to `/text` with an `Authorization` header and a JSON
/// body that both hold `secret`. The port is not set.
pub fn secret_post_request(secret: String) -> RecordedRequest {
  RecordedRequest(
    ..text_request(),
    method: Post,
    port: None,
    headers: [#("Authorization", "Bearer " <> secret), #("X-Ok", "1")],
    body: <<{ "{\"secret\":\"" <> secret <> "\"}" }:utf8>>,
  )
}

/// `secret_post_request` after `transformers.scrub_auth_and_body`.
pub fn scrubbed_post_request() -> RecordedRequest {
  RecordedRequest(..text_request(), method: Post, port: None, headers: [
    #("X-Ok", "1"),
  ])
}

/// A recording of `text_request()` with a 200 `Hello, World!` response.
pub fn text_recording() -> Recording {
  Recording(request: text_request(), response: ok_response("Hello, World!"))
}

/// A recording of a GET to `path` on localhost:9876, with an optional
/// `query` and a 200 response with `body`.
pub fn recording_at(
  path: String,
  query: Option(String),
  body: String,
) -> Recording {
  Recording(
    request: RecordedRequest(..text_request(), path: path, query: query),
    response: ok_response(body),
  )
}

/// The status of each recording saved in `path`.
pub fn saved_statuses(path: String) -> Result(List(Int), String) {
  load_recordings(path)
  |> result.map(list.map(_, status_of))
}

fn status_of(entry: Recording) -> Int {
  case entry.response {
    StreamingResponse(status, _headers, _chunks) -> status
    BlockingResponse(status, _headers, _body) -> status
  }
}
