import dream_http_client/client.{type ClientRequest, Header, get_headers}

pub fn first_header(request: ClientRequest) -> String {
  case get_headers(request) {
    [Header(name, value), ..] -> name <> ": " <> value
    [] -> "No headers"
  }
}
