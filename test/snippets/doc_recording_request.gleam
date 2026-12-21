import dream_http_client/recording.{type RecordedRequest, RecordedRequest}
import gleam/http.{Get, Https}
import gleam/option.{None, Some}

pub fn user_request() -> RecordedRequest {
  RecordedRequest(
    method: Get,
    scheme: Https,
    host: "api.example.com",
    port: None,
    path: "/users/123",
    query: Some("fields=name,email"),
    headers: [#("Authorization", "Bearer token123")],
    body: <<>>,
  )
}
