//// Every log line of the client goes through `dream_http_client_log`, so
//// the `set_log_level` setting applies to it. A log call in another module of
//// `src/` would not follow the setting, so this test finds none.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/int.{to_string}
import gleam/list.{any, filter, flat_map, index_map, map, sort}
import gleam/string.{
  compare, contains, inspect, split, starts_with, trim, trim_start,
}
import simplifile.{read, read_directory}

const source_directory = "src/dream_http_client"

/// The one module that may call the OTP logger.
const log_module = "dream_http_client_log.erl"

/// Calls that write a log line or print to the terminal.
const log_calls = [
  "logger:", "error_logger:", "io:format", "io:put_chars", "io.print",
  "io.println", "io.debug",
]

pub fn tests() -> TestSuite {
  describe("dream_http_client logs in one place", [
    it(
      "no module of src/ other than dream_http_client_log writes a log line",
      fn() {
        // Arrange
        let files = source_files()

        // Act
        let log_lines = flat_map(files, log_lines_of)

        // Assert
        log_lines
        |> should
        |> be_equal([])
        |> or_fail_with("Every log call goes through dream_http_client_log")
      },
    ),
  ])
}

fn source_files() -> List(String) {
  case read_directory(source_directory) {
    Ok(names) ->
      names
      |> filter(fn(name) { name != log_module })
      |> sort(compare)
    Error(error) -> [
      "cannot read " <> source_directory <> ": " <> inspect(error),
    ]
  }
}

/// Each code line of the file that calls a log function, as
/// `"file:line: text"`. Comment lines and doc comments do not count.
fn log_lines_of(name: String) -> List(String) {
  case read(source_directory <> "/" <> name) {
    Ok(content) ->
      content
      |> split("\n")
      |> index_map(fn(line, index) { #(index + 1, line) })
      |> filter(fn(numbered) { is_log_call(numbered.1) })
      |> map(fn(numbered) {
        name <> ":" <> to_string(numbered.0) <> ": " <> trim(numbered.1)
      })
    Error(error) -> [name <> ": " <> inspect(error)]
  }
}

fn is_log_call(line: String) -> Bool {
  let code = trim_start(line)
  let is_comment = is_comment_line(code)
  !is_comment && any(log_calls, fn(call) { contains(code, call) })
}

fn is_comment_line(code: String) -> Bool {
  starts_with(code, "//") || starts_with(code, "%")
}
