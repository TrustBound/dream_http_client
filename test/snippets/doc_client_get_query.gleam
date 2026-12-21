import dream_http_client/client.{get_query, new, query}
import gleam/option.{type Option}

pub fn request_query() -> Option(String) {
  let request = new() |> query("page=1&limit=10")
  get_query(request)
}
