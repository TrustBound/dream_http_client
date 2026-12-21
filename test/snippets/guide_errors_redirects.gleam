//// Guide: Handling errors, timeouts and retries, step 3
////
//// Reads where a redirect points, instead of following it.

import dream_http_client/client.{
  type ClientRequest, path, send, set_auto_redirect,
}
import gleam/list.{find}
import gleam/result.{map, replace_error, try}

pub fn redirect_target(
  api: ClientRequest,
  from: String,
) -> Result(String, Nil) {
  use response <- try(
    api
    |> path(from)
    |> set_auto_redirect(False)
    |> send()
    |> replace_error(Nil),
  )
  find(response.headers, fn(header) { header.name == "location" })
  |> map(fn(header) { header.value })
}
