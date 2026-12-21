//// Request matching logic
////
//// Provides helpers for building stable request match keys.
////
//// A match key is a function that converts a `recording.RecordedRequest` into a
//// string. Requests that produce the same key are considered equivalent for
//// recording lookup and playback.
////
//// ## Keys + transformers
////
//// For many use cases, a key alone is enough. For cases like “ignore one query
//// parameter” or “scrub secrets but still match”, pair a key with a
//// `recorder.set_request_transformer(...)` so both matching and persistence see the same
//// normalized request.

import dream_http_client/recording.{type RecordedRequest}
import gleam/bit_array.{base64_encode}
import gleam/http.{
  type Method, type Scheme, Connect, Delete, Get, Head, Http, Https, Options,
  Other, Patch, Post, Put, Trace,
}
import gleam/int
import gleam/list.{map, sort}
import gleam/option.{None, Some}
import gleam/order.{type Order}
import gleam/string.{compare, join, uppercase}

/// A function that produces a stable match key for a request.
///
/// A `MatchKey` is the core of playback matching: it maps a `RecordedRequest` to a
/// deterministic string. Requests that produce the same key are considered the
/// “same request” for playback lookup.
///
/// **Tip:** If your requests contain secrets (Authorization headers, tokens) or
/// volatile fields (timestamps, request IDs), use a `recorder.set_request_transformer`
/// to normalize/scrub the request before the key is computed.
///
/// ## Example
///
/// ### Key on method and URL <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_matching_key.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/matching.{get_request_key}
/// import dream_http_client/recorder.{type RecorderBuilder, key, new}
///
/// pub fn method_and_url_builder() -> RecorderBuilder {
///   let key_fn = get_request_key(
///     _,
///     method: True,
///     url: True,
///     headers: False,
///     body: False,
///   )
///
///   new() |> key(key_fn)
/// }
/// ```
pub type MatchKey =
  fn(RecordedRequest) -> String

/// Create a request key function from simple include/exclude flags.
///
/// This is intended for the most common matching policies. For more advanced
/// matching (ignore specific headers, normalize paths, drop query params, etc.)
/// compose a `recorder.set_request_transformer(...)` with a custom key function.
///
/// ## Parameters
///
/// - `method`: Include the HTTP method in the key
/// - `url`: Include the full URL (scheme + host + port + path + query) in the key
/// - `headers`: Include request headers in the key (sorted by header name)
/// - `body`: Include the request body in the key
///
/// ## Returns
///
/// A `MatchKey` function.
///
/// ## Example
///
/// ### Key without the Authorization header <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_matching_scrubbed_key.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/matching.{get_request_key}
/// import dream_http_client/recorder.{
///   type RecorderError, Record, directory, is_record_mode, key, mode, new,
///   set_request_transformer, start,
/// }
/// import dream_http_client/recording.{type RecordedRequest, RecordedRequest}
/// import gleam/list.{filter}
/// import gleam/result.{map}
///
/// pub fn start_scrubbed(mocks_directory: String) -> Result(Bool, RecorderError) {
///   // Build a key that ignores headers and body.
///   let key_fn = get_request_key(
///     _,
///     method: True,
///     url: True,
///     headers: False,
///     body: False,
///   )
///
///   use rec <- map(
///     new()
///     |> mode(Record)
///     |> directory(mocks_directory)
///     |> key(key_fn)
///     |> set_request_transformer(drop_auth)
///     |> start(),
///   )
///   is_record_mode(rec)
/// }
///
/// // Drop Authorization before keying and before writing to disk.
/// fn drop_auth(request: RecordedRequest) -> RecordedRequest {
///   let headers =
///     request.headers
///     |> filter(fn(header) { header.0 != "Authorization" })
///   RecordedRequest(..request, headers: headers)
/// }
/// ```
pub fn get_request_key(
  request: RecordedRequest,
  method method: Bool,
  url url: Bool,
  headers headers: Bool,
  body body: Bool,
) -> String {
  let method_str = format_method_field(request, method)

  let url_str = format_url_field(request, url)

  let headers_str = format_headers_field(request, headers)

  let body_str = format_body_field(request, body)

  method_str <> url_str <> headers_str <> body_str
}

// The body as a part of a key: the text of a UTF-8 body, and "base64:"
// with the base64 form of any other body.
fn format_body_key(body: BitArray) -> String {
  case bit_array.to_string(body) {
    Ok(text) -> text
    Error(Nil) -> "base64:" <> base64_encode(body, True)
  }
}

fn method_to_string(method: Method) -> String {
  case method {
    Get -> "GET"
    Post -> "POST"
    Put -> "PUT"
    Delete -> "DELETE"
    Patch -> "PATCH"
    Head -> "HEAD"
    Options -> "OPTIONS"
    Trace -> "TRACE"
    Connect -> "CONNECT"
    Other(s) -> uppercase(s)
  }
}

fn build_url(request: RecordedRequest) -> String {
  let port_string = case request.port {
    Some(port) -> ":" <> int.to_string(port)
    None -> ""
  }
  let query_string = format_query(request)
  scheme_to_string(request.scheme)
  <> "://"
  <> request.host
  <> port_string
  <> request.path
  <> query_string
}

fn scheme_to_string(scheme: Scheme) -> String {
  case scheme {
    Http -> "http"
    Https -> "https"
  }
}

fn headers_to_string(headers: List(#(String, String))) -> String {
  // Sort headers for consistent matching
  let sorted = sort(headers, compare_header_names)
  let header_strings = map(sorted, format_header_pair)
  join(header_strings, "|")
}

fn compare_header_names(
  header1: #(String, String),
  header2: #(String, String),
) -> Order {
  compare(header1.0, header2.0)
}

fn format_header_pair(header: #(String, String)) -> String {
  header.0 <> ":" <> header.1
}

fn format_query(request: RecordedRequest) -> String {
  case request.query {
    Some(query) -> "?" <> query
    None -> ""
  }
}

fn format_method_field(request: RecordedRequest, method: Bool) -> String {
  case method {
    True -> method_to_string(request.method)
    False -> ""
  }
}

fn format_url_field(request: RecordedRequest, url: Bool) -> String {
  case url {
    True -> build_url(request)
    False -> ""
  }
}

fn format_headers_field(request: RecordedRequest, headers: Bool) -> String {
  case headers {
    True -> headers_to_string(request.headers)
    False -> ""
  }
}

fn format_body_field(request: RecordedRequest, body: Bool) -> String {
  case body {
    True -> format_body_key(request.body)
    False -> ""
  }
}
