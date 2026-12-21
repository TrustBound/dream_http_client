import dream_http_client/client.{type ClientRequest, host, new, port}

pub fn local_request() -> ClientRequest {
  new()
  |> host("localhost")
  |> port(3000)
}
