import dream_http_client/matching.{request_key}
import dream_http_client/recording.{type Recording}
import dream_http_client/storage.{save_recordings}

pub fn save_all(
  mocks_directory: String,
  recordings: List(Recording),
) -> String {
  let key_fn = request_key(method: True, url: True, headers: False, body: False)

  case save_recordings(mocks_directory, recordings, key_fn) {
    Ok(_) -> "Saved recordings successfully"
    Error(reason) -> "Failed to save: " <> reason
  }
}
