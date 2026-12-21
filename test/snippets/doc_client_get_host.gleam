import dream_http_client/client.{get_host, host, new}

pub fn request_host() -> String {
  let request = new() |> host("api.example.com")
  get_host(request)
}
