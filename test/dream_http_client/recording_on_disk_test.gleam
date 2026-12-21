//// A recorded call returns only when its recording is on disk. A playback
//// recorder that starts on the same directory at once finds every
//// recording, with no wait and no call to `recorder.stop`.

import dream_http_client/client.{
  type ClientRequest, type SendError, RecordingFailed, RequestError,
  TransportFailure, set_error_handler, start_stream, stream_yielder,
}
import dream_http_client/matching.{get_request_key}
import dream_http_client/recorder.{
  type Mode, type Recorder, type RecorderError, Playback, Record, SaveFailed,
  directory, format_recorder_error, key, mode, new, start,
}
import dream_http_client/storage.{DirectoryCreateFailed}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/mock_server.{get}
import fixtures/temp_directory.{path, root}
import gleam/erlang/process.{new_subject, receive}
import gleam/http.{Post}
import gleam/int.{range, to_string}
import gleam/list.{last, try_map}
import gleam/result.{map, map_error, try}
import gleam/string.{inspect}
import gleam/yielder.{to_list}
import simplifile.{Enotdir, create_directory_all, write}

pub fn tests() -> TestSuite {
  describe("dream_http_client/recording on disk", [
    group("a recorded call returns when its recording is on disk", [
      it(
        "a playback recorder started at once finds both POSTs, 100 times in sequence",
        fn() {
          // Arrange
          let first_attempt = 1

          // Act
          let missed =
            range(
              from: first_attempt,
              to: 101,
              with: [],
              run: fn(missed, attempt) {
                case record_and_play(attempt) {
                  Ok([201, 201]) -> missed
                  other -> [
                    to_string(attempt) <> ": " <> inspect(other),
                    ..missed
                  ]
                }
              },
            )

          // Assert
          missed
          |> should
          |> be_equal([])
          |> or_fail_with("Every recording is on disk when send returns")
        },
      ),
    ]),
    group("a failed write is the error of the call", [
      it("send returns the write error", fn() {
        // Arrange
        let request = unwritable_request("on_disk_send")

        // Act
        let value = client.send(request)

        // Assert
        value
        |> should
        |> be_equal(
          Error(RequestError(RecordingFailed(write_error("on_disk_send")))),
        )
        |> or_fail_with("send gives the write error, not the response")
      }),
      it("stream_yielder ends with the write error", fn() {
        // Arrange
        let request = unwritable_request("on_disk_yielder")

        // Act
        let value =
          stream_yielder(request)
          |> to_list()
          |> last()

        // Assert
        value
        |> should
        |> be_equal(
          Ok(
            Error(
              TransportFailure(RecordingFailed(write_error("on_disk_yielder"))),
            ),
          ),
        )
        |> or_fail_with("The last item of the yielder is the write error")
      }),
      it("start_stream gives the write error to on_stream_error", fn() {
        // Arrange
        let errors = new_subject()
        let request =
          unwritable_request("on_disk_start_stream")
          |> set_error_handler(fn(failure) { process.send(errors, failure) })

        // Act
        let _handle = start_stream(request)
        let value = receive(errors, 5000)

        // Assert
        value
        |> should
        |> be_equal(
          Ok(
            TransportFailure(
              RecordingFailed(write_error("on_disk_start_stream")),
            ),
          ),
        )
        |> or_fail_with("The stream ends with the write error")
      }),
    ]),
  ])
}

/// A GET with a record-mode recorder whose directory cannot be created:
/// after the recorder starts, its parent becomes a file.
fn unwritable_request(label: String) -> ClientRequest {
  let parent = path(label)
  let assert Ok(recorder_instance) =
    new()
    |> directory(parent <> "/recordings")
    |> mode(Record)
    |> start()
  let assert Ok(Nil) = create_directory_all(root)
  let assert Ok(Nil) = write(parent, "a file, not a directory")
  get("/text")
  |> client.recorder(recorder_instance)
}

fn write_error(label: String) -> RecorderError {
  SaveFailed(DirectoryCreateFailed(path(label) <> "/recordings", Enotdir))
}

/// Records two POSTs, then at once plays them back from a new playback
/// recorder on the same directory. Gives the statuses of the playback.
fn record_and_play(attempt: Int) -> Result(List(Int), String) {
  let mocks_directory = path("recording_on_disk_" <> to_string(attempt))
  let recorded =
    start_recorder(mocks_directory, Record)
    |> map_error(format_recorder_error)
    |> try(fn(recording_recorder) {
      send_both(recording_recorder)
      |> map_error(inspect)
    })
  recorded
  |> try(fn(_recorded_statuses) {
    start_recorder(mocks_directory, Playback)
    |> map_error(format_recorder_error)
  })
  |> try(fn(playback_recorder) {
    send_both(playback_recorder)
    |> map_error(inspect)
  })
}

fn start_recorder(
  mocks_directory: String,
  recorder_mode: Mode,
) -> Result(Recorder, RecorderError) {
  new()
  |> directory(mocks_directory)
  |> mode(recorder_mode)
  |> key(get_request_key(_, method: True, url: True, headers: False, body: True))
  |> start()
}

fn send_both(recorder_instance: Recorder) -> Result(List(Int), SendError) {
  ["first", "second"]
  |> try_map(fn(body) { send_post(recorder_instance, body) })
}

fn send_post(
  recorder_instance: Recorder,
  body: String,
) -> Result(Int, SendError) {
  mock_server.request(Post, "/post")
  |> client.body(body)
  |> client.recorder(recorder_instance)
  |> client.send()
  |> map(fn(response) { response.status })
}
