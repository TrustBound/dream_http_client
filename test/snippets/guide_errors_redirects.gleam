//// Guide: Handling errors, timeouts and retries, step 3
////
//// Reads where a redirect points, instead of following it.

import dream_http_client/client.{type ClientRequest, auto_redirect, path, send}
import gleam/list.{find}
import gleam/result.{map, replace_error, try}

pub fn redirect_target(
  api: ClientRequest,
  from: String,
) -> Result(String, Nil) {
  use response <- try(
    api
    |> path(from)
    |> auto_redirect(False)
    |> send()
    |> replace_error(Nil),
  )
  find(response.headers, fn(header) { header.name == "location" })
  |> map(fn(header) { header.value })
}
