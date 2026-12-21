import dream_http_client/client.{
  type SendError, host, new, path, port, scheme, send, set_auto_redirect,
}
import gleam/http.{Http}
import gleam/result.{map}

pub fn redirect_status() -> Result(Int, SendError) {
  // Disable auto-redirect to inspect the 3xx response
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/redirect/301")
  |> set_auto_redirect(False)
  |> send()
  |> map(fn(response) { response.status })
}
