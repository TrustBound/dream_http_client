import dream_http_client/recording.{
  type Recording, RecordingFile, encode_recording_file,
}
import gleam/json.{to_string}

pub fn to_json_string(entries: List(Recording)) -> String {
  let file = RecordingFile(version: "1.0", entries: entries)
  let json_value = encode_recording_file(file)
  // Now write the string to disk
  to_string(json_value)
}
