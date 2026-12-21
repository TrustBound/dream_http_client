import dream_http_client/storage.{format_storage_error, load_recordings}
import gleam/int.{to_string}
import gleam/list.{length}

pub fn describe_recordings(mocks_directory: String) -> String {
  // Load recordings for inspection
  case load_recordings(mocks_directory) {
    Ok(recordings) ->
      "Loaded " <> to_string(length(recordings)) <> " recordings"
    Error(reason) -> "Failed to load: " <> format_storage_error(reason)
  }
}
