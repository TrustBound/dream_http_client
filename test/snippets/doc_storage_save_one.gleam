import dream_http_client/matching.{request_key}
import dream_http_client/recording.{type Recording}
import dream_http_client/storage.{save_recording_immediately}

pub fn save_one(mocks_directory: String, recorded: Recording) -> String {
  // Compute the key with the same key policy you use for playback
  let key_fn = request_key(method: True, url: True, headers: False, body: False)
  let key = key_fn(recorded.request)

  case save_recording_immediately(mocks_directory, recorded, key) {
    Ok(_) -> "Saved recording"
    Error(reason) -> "Failed to save: " <> reason
  }
}
