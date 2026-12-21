import dream_http_client/matching.{request_key}
import dream_http_client/recorder.{type RecorderBuilder, key, new}

pub fn method_and_url_builder() -> RecorderBuilder {
  let key_fn = request_key(method: True, url: True, headers: False, body: False)

  new() |> key(key_fn)
}
