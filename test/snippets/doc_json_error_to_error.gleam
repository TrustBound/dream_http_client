import dream_errors.{Invalid}
import dream_http_client/recording.{format_json_error, json_error_to_error}
import gleam/json.{UnexpectedEndOfInput}

pub fn check_json_error_to_error() -> Bool {
  let cause = UnexpectedEndOfInput
  json_error_to_error(cause) == Invalid(format_json_error(cause), cause)
}
