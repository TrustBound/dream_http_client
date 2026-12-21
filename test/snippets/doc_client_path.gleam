import dream_http_client/client.{type ClientRequest, new, path}

pub fn user_request() -> ClientRequest {
  new()
  |> path("/api/users/123")
}
