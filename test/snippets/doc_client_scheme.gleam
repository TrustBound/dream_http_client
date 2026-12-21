import dream_http_client/client.{type ClientRequest, new, scheme}
import gleam/http.{Http}

pub fn plain_http_request() -> ClientRequest {
  new()
  |> scheme(Http)
}
