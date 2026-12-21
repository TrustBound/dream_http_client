import dream_http_client/client.{type ClientRequest, host, new, timeout}

pub fn slow_request() -> ClientRequest {
  new()
  |> host("slow-api.example.com")
  |> timeout(60_000)
}
