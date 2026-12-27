import dream_http_client/client.{type ClientRequest, method, new, post}

pub fn post_request() -> ClientRequest {
  new()
  |> method(post)
}
