import dream_errors.{Invalid}
import dream_http_client/recorder.{
  MissingDirectory, format_recorder_error, recorder_error_to_error,
}

pub fn check_recorder_error_to_error() -> Bool {
  let cause = MissingDirectory
  recorder_error_to_error(cause) == Invalid(format_recorder_error(cause), cause)
}
