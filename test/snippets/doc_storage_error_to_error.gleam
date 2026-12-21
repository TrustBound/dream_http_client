import dream_errors.{Failed}
import dream_http_client/storage.{
  EmptyRecording, format_storage_error, storage_error_to_error,
}

pub fn check_storage_error_to_error() -> Bool {
  let cause = EmptyRecording("empty.json")
  storage_error_to_error(cause) == Failed(format_storage_error(cause), cause)
}
