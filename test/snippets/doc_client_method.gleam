import dream_http_client/client.{type ClientRequest, method, new}
import gleam/http.{Post}

pub fn post_request() -> ClientRequest {
  new()
  |> method(Post)
}
