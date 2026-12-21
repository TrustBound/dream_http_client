import dream_http_client/matching.{get_request_key}
import dream_http_client/recording.{type Recording}
import dream_http_client/storage.{format_storage_error, save_recordings}

pub fn save_all(
  mocks_directory: String,
  recordings: List(Recording),
) -> String {
  let key_fn = get_request_key(
    _,
    method: True,
    url: True,
    headers: False,
    body: False,
  )

  case save_recordings(mocks_directory, recordings, key_fn) {
    Ok(_) -> "Saved recordings successfully"
    Error(reason) -> "Failed to save: " <> format_storage_error(reason)
  }
}
