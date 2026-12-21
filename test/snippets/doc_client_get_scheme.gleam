import dream_http_client/client.{get_scheme, new, scheme}
import gleam/http.{type Scheme, Http}

pub fn request_scheme() -> Scheme {
  let request = new() |> scheme(Http)
  get_scheme(request)
}
