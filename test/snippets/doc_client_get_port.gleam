import dream_http_client/client.{get_port, new, port}
import gleam/option.{type Option}

pub fn request_port() -> Option(Int) {
  let request = new() |> port(8080)
  get_port(request)
}
