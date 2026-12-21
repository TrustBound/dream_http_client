import dream_http_client/client.{
  type SendError, connect_timeout, host, new, path, port, scheme, send,
}
import gleam/http.{Http}
import gleam/result.{map}

pub fn fetch_with_connect_timeout() -> Result(BitArray, SendError) {
  new()
  |> scheme(Http)
  |> host("localhost")
  |> port(9876)
  |> path("/text")
  |> connect_timeout(5000)
  |> send()
  |> map(fn(response) { response.body })
}
