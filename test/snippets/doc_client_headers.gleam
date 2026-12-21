import dream_http_client/client.{type ClientRequest, Header, headers, new}

pub fn json_api_request(token: String) -> ClientRequest {
  new()
  |> headers([
    Header("Authorization", "Bearer " <> token),
    Header("Content-Type", "application/json"),
  ])
}
