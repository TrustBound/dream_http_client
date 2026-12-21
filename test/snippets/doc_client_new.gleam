import dream_http_client/client.{type ClientRequest, host, method, new, path}
import gleam/http.{Get}

pub fn user_request() -> ClientRequest {
  new()
  |> host("api.example.com")
  |> path("/users/123")
  |> method(Get)
}
