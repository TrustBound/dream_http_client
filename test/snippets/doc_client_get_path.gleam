import dream_http_client/client.{get_path, new, path}

pub fn request_path() -> String {
  let request = new() |> path("/api/users")
  get_path(request)
}
