import dream_http_client/client.{type ClientRequest, host, new}

pub fn api_request() -> ClientRequest {
  new()
  |> host("api.example.com")
}
