import dream_http_client/client.{body, get_body, new}

pub fn request_body() -> BitArray {
  let request = new() |> body("{\"name\": \"Alice\"}")
  get_body(request)
}
