//// Test the shared error boundary for requests, streams and recordings.

import dream_errors.{Conflict, Failed, Timeout}
import dream_http_client/client.{
  HttpFailure, HttpResponse, ResponseError, send_error_to_error,
  stream_failure_to_error,
}
import dream_http_client/recorder.{
  AmbiguousRecordings, Playback, SaveFailed, StopTimedOut, directory,
  format_recorder_error, mode, new, recorder_error_to_error, start, stop,
}
import dream_http_client/storage.{EmptyRecording}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/recorded.{text_request}
import fixtures/temp_directory.{path}
import gleam/option.{Some}
import snippets/doc_body_error_to_error.{check_body_error_to_error}
import snippets/doc_find_playback_miss.{get_diagnostic}
import snippets/doc_is_playback_mode.{can_contact_server}
import snippets/doc_json_error_to_error.{check_json_error_to_error}
import snippets/doc_load_recording_files.{load_paths}
import snippets/doc_recorder_error_to_error.{check_recorder_error_to_error}
import snippets/doc_send_error_to_error.{check_send_error_to_error}
import snippets/doc_storage_error_to_error.{check_storage_error_to_error}
import snippets/doc_stream_failure_to_error.{check_stream_failure_to_error}

pub fn tests() -> TestSuite {
  describe("HTTP error conversions", [
    it("maps InvalidUtf8 to Invalid and preserves its cause", fn() {
      // Act
      let correct = check_body_error_to_error()
      // Assert
      correct
      |> should
      |> be_equal(True)
      |> or_fail_with("expected the original cause and category")
    }),
    it("maps RequestError to Unavailable and preserves its cause", fn() {
      // Act
      let correct = check_send_error_to_error()
      // Assert
      correct
      |> should
      |> be_equal(True)
      |> or_fail_with("expected the original cause and category")
    }),
    it("maps TransportFailure to Unavailable and preserves its cause", fn() {
      // Act
      let correct = check_stream_failure_to_error()
      // Assert
      correct
      |> should
      |> be_equal(True)
      |> or_fail_with("expected the original cause and category")
    }),
    it("maps MissingDirectory to Invalid and preserves its cause", fn() {
      // Act
      let correct = check_recorder_error_to_error()
      // Assert
      correct
      |> should
      |> be_equal(True)
      |> or_fail_with("expected the original cause and category")
    }),
    it("maps EmptyRecording to Failed and preserves its cause", fn() {
      // Act
      let correct = check_storage_error_to_error()
      // Assert
      correct
      |> should
      |> be_equal(True)
      |> or_fail_with("expected the original cause and category")
    }),
    it("maps UnexpectedEndOfInput to Invalid and preserves its cause", fn() {
      // Act
      let correct = check_json_error_to_error()
      // Assert
      correct
      |> should
      |> be_equal(True)
      |> or_fail_with("expected the original cause and category")
    }),
    it("keeps the response body for blocking and streaming failures", fn() {
      // Arrange
      let response = HttpResponse(503, [], <<"offline":utf8>>)
      // Act
      let errors = #(
        send_error_to_error(ResponseError(response)),
        stream_failure_to_error(HttpFailure(response)),
      )
      // Assert
      errors
      |> should
      |> be_equal(#(
        Failed("HTTP 503", ResponseError(response)),
        Failed("HTTP 503", HttpFailure(response)),
      ))
      |> or_fail_with("expected the complete response")
    }),
    it("distinguishes timeouts, conflicts and failed storage", fn() {
      // Arrange
      let conflict = AmbiguousRecordings("key", 2)
      let storage = SaveFailed(EmptyRecording("empty.json"))
      // Act
      let errors = #(
        recorder_error_to_error(StopTimedOut),
        recorder_error_to_error(conflict),
        recorder_error_to_error(storage),
      )
      // Assert
      errors
      |> should
      |> be_equal(#(
        Timeout(format_recorder_error(StopTimedOut), StopTimedOut),
        Conflict(format_recorder_error(conflict), conflict),
        Failed(format_recorder_error(storage), storage),
      ))
      |> or_fail_with("expected the original recorder errors")
    }),
    it("explains a playback miss in an empty directory", fn() {
      // Arrange
      let folder = path("empty_playback_diagnostic")
      let assert Ok(recorder) =
        new() |> directory(folder) |> mode(Playback) |> start()
      // Act
      let possible = can_contact_server(recorder)
      let found = get_diagnostic(recorder, text_request())
      let files = load_paths(folder)
      let assert Ok(Nil) = stop(recorder)
      // Assert
      let assert Some(miss) = found
      #(possible, miss.directory, miss.nearest, files)
      |> should
      |> be_equal(#(False, folder, [], Ok([])))
      |> or_fail_with("expected an offline miss with no candidates")
    }),
  ])
}
