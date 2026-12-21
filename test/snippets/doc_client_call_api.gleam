import dream_http_client/client.{
  type SendError, add_header, host, new, path, port, scheme, send,
}
import gleam/http.{Http}
import gleam/result.{map}

pub fn call_api(token: String) -> Result(BitArray, SendError) {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/text")
  |> add_header("Authorization", "Bearer " <> token)
  |> send()
  |> map(fn(response) { response.body })
}
