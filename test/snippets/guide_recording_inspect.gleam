//// Guide: Testing with recorded responses, step 5
////
//// Reads the statuses of the recordings in one file, for a script that
//// checks the recordings of a repository.

import dream_http_client/recording.{format_json_error, parse_recording_file}
import gleam/list
import gleam/result.{map_error, try}
import simplifile.{describe_error, read}

pub fn recorded_statuses(file_path: String) -> Result(List(Int), String) {
  use json_text <- try(read(file_path) |> map_error(describe_error))
  use file <- result.map(
    parse_recording_file(json_text) |> map_error(format_json_error),
  )
  list.map(file.entries, fn(entry) { entry.response.status })
}
