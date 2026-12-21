import dream_http_client/client.{type ClientRequest, add_header, new}

pub fn json_api_request(token: String) -> ClientRequest {
  new()
  |> add_header("Authorization", "Bearer " <> token)
  |> add_header("Content-Type", "application/json")
}
