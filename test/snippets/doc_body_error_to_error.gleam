import dream_errors.{Invalid}
import dream_http_client/client.{InvalidUtf8, body_error_to_error}

pub fn check_body_error_to_error() -> Bool {
  let cause = InvalidUtf8
  body_error_to_error(cause) == Invalid("the response body is not UTF-8", cause)
}
