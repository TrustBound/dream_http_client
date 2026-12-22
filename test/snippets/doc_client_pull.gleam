import dream_http_client/client.{type ClientRequest, set_pull_on_demand}

pub fn set_download_policy(request: ClientRequest) -> ClientRequest {
  request |> set_pull_on_demand
}
