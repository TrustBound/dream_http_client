import dream_http_client/recording.{format_json_error, parse_recording_file}
import gleam/int.{to_string}
import gleam/list.{length}
import gleam/result.{map_error, try}
import gleam/string.{inspect}
import simplifile.{read}

pub fn count_entries(path: String) -> Result(String, String) {
  // Read JSON from one recording file
  use json_content <- try(read(path) |> map_error(inspect))

  // Decode it to a RecordingFile (each file holds one entry)
  case parse_recording_file(json_content) {
    Ok(file) ->
      Ok("Loaded " <> to_string(length(file.entries)) <> " recording(s)")
    Error(reason) -> Error("Failed to decode: " <> format_json_error(reason))
  }
}
