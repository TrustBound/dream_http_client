import dream_http_client/matching.{get_request_key}
import dream_http_client/recorder.{type RecorderBuilder, key, new}

pub fn method_and_url_builder() -> RecorderBuilder {
  let key_fn = get_request_key(
    _,
    method: True,
    url: True,
    headers: False,
    body: False,
  )

  new() |> key(key_fn)
}
