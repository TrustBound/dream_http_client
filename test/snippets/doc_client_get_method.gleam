import dream_http_client/client.{get_method, method, new}
import gleam/http.{type Method, Post}

pub fn request_method() -> Method {
  let request = new() |> method(Post)
  get_method(request)
}
