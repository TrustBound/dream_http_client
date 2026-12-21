import dream_http_client/client.{type ClientRequest, body, method, new}
import gleam/http.{Post}
import gleam/json.{object, string, to_string}

pub fn create_user_request() -> ClientRequest {
  let json_body =
    object([
      #("name", string("Alice")),
      #("email", string("alice@example.com")),
    ])

  new()
  |> method(Post)
  |> body(to_string(json_body))
}
