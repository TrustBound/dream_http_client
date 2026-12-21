import dream_http_client/storage.{type StorageError, load_recording_files}
import gleam/list.{map}
import gleam/result

pub fn load_paths(directory: String) -> Result(List(String), StorageError) {
  use files <- result.map(load_recording_files(directory))
  map(files, fn(file) { file.0 })
}
