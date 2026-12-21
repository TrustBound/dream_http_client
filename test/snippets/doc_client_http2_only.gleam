import dream_http_client/client.{
  type ClientRequest, Http2Only, host, new, protocols, scheme,
}
import gleam/http.{Http}

pub fn http2_only_request() -> ClientRequest {
  new()
  |> scheme(Http)
  |> host("internal-service.local")
  |> protocols(Http2Only)
}
