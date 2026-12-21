import dream_http_client/client.{type Header, add_header, get_headers, new}

pub fn request_headers() -> List(Header) {
  let request =
    new()
    |> add_header("Authorization", "Bearer token")
    |> add_header("Content-Type", "application/json")
  get_headers(request)
}
