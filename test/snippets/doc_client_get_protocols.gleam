import dream_http_client/client.{
  type Protocols, Http2Only, get_protocols, new, protocols,
}
import gleam/option.{type Option}

pub fn request_protocols() -> Option(Protocols) {
  let request = new() |> protocols(Http2Only)
  get_protocols(request)
}
