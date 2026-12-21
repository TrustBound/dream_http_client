import dream_http_client/client.{type ClientRequest, new, path, query}

pub fn first_page_request() -> ClientRequest {
  new()
  |> path("/api/users")
  |> query("page=1&limit=10")
}
