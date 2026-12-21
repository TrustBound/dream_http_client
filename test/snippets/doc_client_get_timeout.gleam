import dream_http_client/client.{get_timeout, new, timeout}
import gleam/option.{type Option}

pub fn request_timeout() -> Option(Int) {
  let request = new() |> timeout(5000)
  get_timeout(request)
}
