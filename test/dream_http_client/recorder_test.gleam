import dream_http_client/client.{RecordingFailed, transport_error_to_string}
import dream_http_client/recorder.{
  MissingDirectory, Passthrough, Playback, Record, StartFailed, add_recording,
  apply_response_transformer, directory, find_recording, format_recorder_error,
  get_recordings, is_playback_mode, is_record_mode, key, mode, new, parse_mode,
  set_request_transformer, set_response_transformer, start, stop,
}
import dream_http_client/recording.{
  BlockingResponse, RecordedRequest, Recording, StreamingResponse,
}
import dream_http_client/storage.{load_recordings, save_recording_immediately}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/recorded.{
  ok_response, scrubbed_post_request, secret_post_request, text_recording,
  text_request,
}
import fixtures/temp_directory
import fixtures/transformers.{scrub_auth_and_body, scrub_cookies_and_body}
import gleam/bit_array.{base64_encode}
import gleam/option.{None, Some, is_some}
import gleam/otp/actor.{InitTimeout}
import gleam/result.{map, map_error}
import simplifile.{create_directory_all, set_permissions_octal, write}

pub fn tests() -> TestSuite {
  describe("dream_http_client/recorder", [
    it("reports an actor startup timeout at the display boundary", fn() {
      // Arrange
      let failure = StartFailed(InitTimeout)

      // Act
      let text = format_recorder_error(failure)

      // Assert
      text
      |> should
      |> be_equal("Failed to start recorder: InitTimeout")
      |> or_fail_with("The startup reason should remain visible")
    }),
    it(
      "renders the underlying recorder failure at the transport boundary",
      fn() {
        // Act
        let text = transport_error_to_string(RecordingFailed(MissingDirectory))

        // Assert
        text
        |> should
        |> be_equal("Recorder directory is required for record/playback")
        |> or_fail_with("The caller should see the missing setting")
      },
    ),
    group("start", [
      it("starts in record mode with a directory", fn() {
        // Arrange
        let builder =
          new()
          |> directory(temp_directory.path("recorder_start_record"))
          |> mode(Record)

        // Act
        let is_record =
          start(builder)
          |> map(fn(rec) {
            let value = is_record_mode(rec)
            let _stopped = stop(rec)
            value
          })

        // Assert
        is_record
        |> should
        |> be_equal(Ok(True))
        |> or_fail_with("A record recorder should start in record mode")
      }),
      it("starts in playback mode with a directory", fn() {
        // Arrange
        let builder =
          new()
          |> directory(temp_directory.path("recorder_start_playback"))
          |> mode(Playback)

        // Act
        let is_record =
          start(builder)
          |> map(fn(rec) {
            let value = is_record_mode(rec)
            let _stopped = stop(rec)
            value
          })

        // Assert
        is_record
        |> should
        |> be_equal(Ok(False))
        |> or_fail_with("A playback recorder should not be in record mode")
      }),
      it("starts in passthrough mode by default", fn() {
        // Arrange
        let builder = new()

        // Act
        let is_record =
          start(builder)
          |> map(fn(rec) {
            let value = is_record_mode(rec)
            let _stopped = stop(rec)
            value
          })

        // Assert
        is_record
        |> should
        |> be_equal(Ok(False))
        |> or_fail_with("The default recorder should be in passthrough mode")
      }),
      it("starts in passthrough mode when the mode is set", fn() {
        // Arrange
        let builder = new() |> mode(Passthrough)

        // Act
        let modes =
          start(builder)
          |> map(fn(rec) {
            let value = #(is_record_mode(rec), is_playback_mode(rec))
            let _stopped = stop(rec)
            value
          })

        // Assert
        modes
        |> should
        |> be_equal(Ok(#(False, False)))
        |> or_fail_with("A passthrough recorder should not record or play back")
      }),
      it("returns an error for record mode with no directory", fn() {
        // Arrange
        let builder = new() |> mode(Record)

        // Act
        let started = start(builder) |> map(fn(_) { Nil })

        // Assert
        started
        |> map_error(format_recorder_error)
        |> should
        |> be_equal(Error("Recorder directory is required for record/playback"))
        |> or_fail_with("Record mode should need a directory")
      }),
      it("returns an error when playback cannot load the directory", fn() {
        // Arrange
        let path = temp_directory.path("recorder_start_bad_playback")
        let assert Ok(Nil) = create_directory_all(path)
        let assert Ok(Nil) = write(path <> "/bad.json", "{}")
        let builder = new() |> directory(path) |> mode(Playback)

        // Act
        let started = start(builder) |> map(fn(_) { Nil })

        // Assert
        started
        |> map_error(format_recorder_error)
        |> should
        |> be_equal(Error(
          "Failed to load recordings in playback mode: Failed to decode "
          <> path
          <> "/bad.json: Expected Field, found Nothing at version",
        ))
        |> or_fail_with("A bad file should stop playback from starting")
      }),
    ]),
    group("parse_mode", [
      it("reads record as Record", fn() {
        // Act
        let parsed = parse_mode("record")

        // Assert
        parsed
        |> should
        |> be_equal(Ok(Record))
        |> or_fail_with("record should be Record")
      }),
      it("reads playback as Playback", fn() {
        // Act
        let parsed = parse_mode("playback")

        // Assert
        parsed
        |> should
        |> be_equal(Ok(Playback))
        |> or_fail_with("playback should be Playback")
      }),
      it("reads passthrough as Passthrough", fn() {
        // Act
        let parsed = parse_mode("passthrough")

        // Assert
        parsed
        |> should
        |> be_equal(Ok(Passthrough))
        |> or_fail_with("passthrough should be Passthrough")
      }),
      it("returns an error for an unknown mode", fn() {
        // Act
        let parsed = parse_mode("replay")

        // Assert
        parsed
        |> map_error(format_recorder_error)
        |> should
        |> be_equal(Error(
          "Unknown recorder mode: replay. Expected one of: record, playback, passthrough",
        ))
        |> or_fail_with("An unknown mode should be an error")
      }),
      it("returns an error for a mode in another case", fn() {
        // Act
        let parsed = parse_mode("Playback")

        // Assert
        parsed
        |> map_error(format_recorder_error)
        |> should
        |> be_equal(Error(
          "Unknown recorder mode: Playback. Expected one of: record, playback, passthrough",
        ))
        |> or_fail_with("Mode texts should be case-sensitive")
      }),
    ]),
    group("add_recording", [
      it("keeps a recording in record mode", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> directory(temp_directory.path("recorder_add_record"))
          |> mode(Record)
          |> start()

        // Act
        let assert Ok(Nil) = add_recording(rec, text_recording())
        let recordings = get_recordings(rec)
        let assert Ok(Nil) = stop(rec)

        // Assert
        recordings
        |> should
        |> be_equal([text_recording()])
        |> or_fail_with("The recording should be kept")
      }),
      it("saves the recording at once in record mode", fn() {
        // Arrange
        let path = temp_directory.path("recorder_add_saves")
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()

        // Act
        let assert Ok(Nil) = add_recording(rec, text_recording())
        let loaded = load_recordings(path)
        let assert Ok(Nil) = stop(rec)

        // Assert
        loaded
        |> should
        |> be_equal(Ok([text_recording()]))
        |> or_fail_with("The recording should be on disk before stop")
      }),
      it("keeps a duplicate recording only once", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> directory(temp_directory.path("recorder_add_duplicate"))
          |> mode(Record)
          |> start()

        // Act
        let assert Ok(Nil) = add_recording(rec, text_recording())
        let assert Ok(Nil) = add_recording(rec, text_recording())
        let recordings = get_recordings(rec)
        let assert Ok(Nil) = stop(rec)

        // Assert
        recordings
        |> should
        |> be_equal([text_recording()])
        |> or_fail_with("A duplicate recording should not be kept twice")
      }),
      it("keeps only the newest of two responses for one key", fn() {
        // Arrange
        let other =
          Recording(..text_recording(), response: ok_response("Different"))
        let assert Ok(rec) =
          new()
          |> directory(temp_directory.path("recorder_add_two"))
          |> mode(Record)
          |> start()

        // Act
        let assert Ok(Nil) = add_recording(rec, text_recording())
        let assert Ok(Nil) = add_recording(rec, other)
        let recordings = get_recordings(rec)
        let assert Ok(Nil) = stop(rec)

        // Assert
        recordings
        |> should
        |> be_equal([other])
        |> or_fail_with("The newest response should replace the first")
      }),
      it("returns the write error when the save fails", fn() {
        // Arrange
        let path = temp_directory.path("recorder_add_read_only")
        let assert Ok(Nil) = create_directory_all(path)
        let assert Ok(Nil) = set_permissions_octal(path, 0o555)
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()

        // Act
        let saved = add_recording(rec, text_recording())
        let assert Ok(Nil) = stop(rec)

        // Assert
        saved
        |> map_error(format_recorder_error)
        |> should
        |> be_equal(Error(
          "Failed to save recording: Failed to write recording file build/test_tmp/recorder_add_read_only/GET_localhost__text_7646ad0d38469745.json: \"eacces\"",
        ))
        |> or_fail_with("A failed write is the error of add_recording")
      }),
      it("does not keep a recording that it could not save", fn() {
        // Arrange
        let path = temp_directory.path("recorder_add_read_only_kept")
        let assert Ok(Nil) = create_directory_all(path)
        let assert Ok(Nil) = set_permissions_octal(path, 0o555)
        let assert Ok(rec) = new() |> directory(path) |> mode(Record) |> start()

        // Act
        let _saved = add_recording(rec, text_recording())
        let recordings = get_recordings(rec)
        let assert Ok(Nil) = stop(rec)

        // Assert
        recordings
        |> should
        |> be_equal([])
        |> or_fail_with("A later add of the same recording is not a duplicate")
      }),
      it("ignores recordings in passthrough mode", fn() {
        // Arrange
        let assert Ok(rec) = new() |> start()

        // Act
        let assert Ok(Nil) = add_recording(rec, text_recording())
        let recordings = get_recordings(rec)
        let assert Ok(Nil) = stop(rec)

        // Assert
        recordings
        |> should
        |> be_equal([])
        |> or_fail_with("Passthrough mode should keep nothing")
      }),
      it("ignores recordings in playback mode", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> directory(temp_directory.path("recorder_add_playback"))
          |> mode(Playback)
          |> start()

        // Act
        let assert Ok(Nil) = add_recording(rec, text_recording())
        let recordings = get_recordings(rec)
        let assert Ok(Nil) = stop(rec)

        // Assert
        recordings
        |> should
        |> be_equal([])
        |> or_fail_with("Playback mode should keep nothing that is added")
      }),
    ]),
    group("find_recording", [
      it("finds a saved recording in playback mode", fn() {
        // Arrange
        let path = temp_directory.path("recorder_find_match")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            text_recording(),
            "GEThttp://localhost:9876/text",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let found = find_recording(rec, text_request())
        let assert Ok(Nil) = stop(rec)

        // Assert
        found
        |> should
        |> be_equal(Ok(Some(text_recording())))
        |> or_fail_with("The saved recording should be found")
      }),
      it("returns None for a request with no recording", fn() {
        // Arrange
        let path = temp_directory.path("recorder_find_none")
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()
        let request = RecordedRequest(..text_request(), path: "/other")

        // Act
        let found = find_recording(rec, request)
        let assert Ok(Nil) = stop(rec)

        // Assert
        found
        |> should
        |> be_equal(Ok(None))
        |> or_fail_with("A request with no recording should give None")
      }),
      it("returns None outside playback mode", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> directory(temp_directory.path("recorder_find_record_mode"))
          |> mode(Record)
          |> start()
        let assert Ok(Nil) = add_recording(rec, text_recording())

        // Act
        let found = find_recording(rec, text_request())
        let assert Ok(Nil) = stop(rec)

        // Assert
        found
        |> should
        |> be_equal(Ok(None))
        |> or_fail_with("Record mode should never return a recording")
      }),
      it("returns an error when one key has different responses", fn() {
        // Arrange
        let path = temp_directory.path("recorder_find_ambiguous")
        // Two files for one request, as a file written by hand gives
        let assert Ok(Nil) =
          save_recording_immediately(path, text_recording(), "first")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(..text_recording(), response: ok_response("Different")),
            "second",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let found = find_recording(rec, text_request())
        let assert Ok(Nil) = stop(rec)

        // Assert
        found
        |> map_error(format_recorder_error)
        |> should
        |> be_equal(Error(
          "Ambiguous recording match for key: GEThttp://localhost:9876/text (2 recordings)",
        ))
        |> or_fail_with("Different responses for one key should be an error")
      }),
      it("returns an error when one key has different binary responses", fn() {
        // Arrange
        let path = temp_directory.path("recorder_find_ambiguous_binary")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              ..text_recording(),
              response: BlockingResponse(200, [], <<255, 0>>),
            ),
            "first",
          )
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              ..text_recording(),
              response: BlockingResponse(200, [], <<255, 1>>),
            ),
            "second",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let found = find_recording(rec, text_request())
        let assert Ok(Nil) = stop(rec)

        // Assert
        found
        |> map_error(format_recorder_error)
        |> should
        |> be_equal(Error(
          "Ambiguous recording match for key: GEThttp://localhost:9876/text (2 recordings)",
        ))
        |> or_fail_with(
          "Different binary bodies for one key should be an error",
        )
      }),
      it("returns an error when one key has two streaming responses", fn() {
        // Arrange
        let path = temp_directory.path("recorder_find_ambiguous_stream")
        let streaming =
          Recording(
            ..text_recording(),
            response: StreamingResponse(status: 200, headers: [], chunks: []),
          )
        let assert Ok(Nil) =
          save_recording_immediately(path, streaming, "first")
        let assert Ok(Nil) =
          save_recording_immediately(path, streaming, "second")
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let found = find_recording(rec, text_request())
        let assert Ok(Nil) = stop(rec)

        // Assert
        found
        |> map_error(format_recorder_error)
        |> should
        |> be_equal(Error(
          "Ambiguous recording match for key: GEThttp://localhost:9876/text (2 recordings)",
        ))
        |> or_fail_with("Streaming responses never count as equal")
      }),
      it("picks one when the responses differ only in auth tokens", fn() {
        // Arrange
        let path = temp_directory.path("recorder_find_auth_tokens")
        let token_body = fn(token: String) {
          "{\"AuthenticationResult\":{\"AccessToken\":\""
          <> token
          <> "\",\"IdToken\":\""
          <> token
          <> "\",\"RefreshToken\":\""
          <> token
          <> "\"}}"
        }
        let first =
          Recording(
            ..text_recording(),
            response: ok_response(token_body("aaa")),
          )
        let second =
          Recording(
            ..text_recording(),
            response: ok_response(token_body("bbb")),
          )
        let assert Ok(Nil) = save_recording_immediately(path, first, "first")
        let assert Ok(Nil) = save_recording_immediately(path, second, "second")
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let found =
          find_recording(rec, text_request())
          |> map(is_some)
        let assert Ok(Nil) = stop(rec)

        // Assert
        found
        |> should
        |> be_equal(Ok(True))
        |> or_fail_with("Responses that differ only in tokens should match")
      }),
      it("keeps an auth body with no IdToken as it is", fn() {
        // Arrange
        let path = temp_directory.path("recorder_find_auth_partial")
        let body = fn(token: String) {
          "{\"AuthenticationResult\":{\"AccessToken\":\"" <> token <> "\"}}"
        }
        let first =
          Recording(..text_recording(), response: ok_response(body("aaa")))
        let second =
          Recording(..text_recording(), response: ok_response(body("bbb")))
        let assert Ok(Nil) = save_recording_immediately(path, first, "first")
        let assert Ok(Nil) = save_recording_immediately(path, second, "second")
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()

        // Act
        let found =
          find_recording(rec, text_request())
          |> map(is_some)
        let assert Ok(Nil) = stop(rec)

        // Assert
        found
        |> should
        |> be_equal(Ok(True))
        |> or_fail_with("The AccessToken alone should be normalized")
      }),
      it("uses the key and the request transformer of the builder", fn() {
        // Arrange
        let path = temp_directory.path("recorder_find_custom_key")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              request: scrubbed_post_request(),
              response: ok_response("OK"),
            ),
            "k",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> key(fn(request) { base64_encode(request.body, True) })
          |> set_request_transformer(scrub_auth_and_body)
          |> start()

        // Act
        let found = find_recording(rec, secret_post_request("abc"))
        let assert Ok(Nil) = stop(rec)

        // Assert
        found
        |> should
        |> be_equal(
          Ok(
            Some(Recording(
              request: scrubbed_post_request(),
              response: ok_response("OK"),
            )),
          ),
        )
        |> or_fail_with("The custom key should match the scrubbed request")
      }),
    ]),
    group("transform_response", [
      it("applies the response transformer", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> set_response_transformer(scrub_cookies_and_body)
          |> start()
        let response =
          BlockingResponse(
            status: 200,
            headers: [#("set-cookie", "a=b"), #("Content-Type", "text/plain")],
            body: <<"secret data">>,
          )

        // Act
        let transformed =
          apply_response_transformer(rec, text_request(), response)
        let assert Ok(Nil) = stop(rec)

        // Assert
        transformed
        |> should
        |> be_equal(
          BlockingResponse(
            status: 200,
            headers: [#("Content-Type", "text/plain")],
            body: <<>>,
          ),
        )
        |> or_fail_with("The transformer should scrub the response")
      }),
      it("returns the response unchanged with no transformer", fn() {
        // Arrange
        let assert Ok(rec) = new() |> start()
        let response = ok_response("untouched data")

        // Act
        let transformed =
          apply_response_transformer(rec, text_request(), response)
        let assert Ok(Nil) = stop(rec)

        // Assert
        transformed
        |> should
        |> be_equal(ok_response("untouched data"))
        |> or_fail_with("The response should not change")
      }),
    ]),
    group("a stopped recorder", [
      it("is_record_mode returns False", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> directory(temp_directory.path("recorder_stopped_mode"))
          |> mode(Record)
          |> start()
        let assert Ok(Nil) = stop(rec)

        // Act
        let value = is_record_mode(rec)

        // Assert
        value
        |> should
        |> be_equal(False)
        |> or_fail_with("A stopped recorder should not report record mode")
      }),
      it("transform_response returns the response unchanged", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> set_response_transformer(scrub_cookies_and_body)
          |> start()
        let assert Ok(Nil) = stop(rec)

        // Act
        let value =
          apply_response_transformer(rec, text_request(), ok_response("kept"))

        // Assert
        value
        |> should
        |> be_equal(ok_response("kept"))
        |> or_fail_with("A stopped recorder should not transform")
      }),
      it("find_recording returns None", fn() {
        // Arrange
        let assert Ok(rec) = new() |> start()
        let assert Ok(Nil) = stop(rec)

        // Act
        let value = find_recording(rec, text_request())

        // Assert
        value
        |> should
        |> be_equal(Ok(None))
        |> or_fail_with("A stopped recorder should find nothing")
      }),
      it("get_recordings returns an empty list", fn() {
        // Arrange
        let assert Ok(rec) = new() |> start()
        let assert Ok(Nil) = stop(rec)

        // Act
        let value = get_recordings(rec)

        // Assert
        value
        |> should
        |> be_equal([])
        |> or_fail_with("A stopped recorder should return no recordings")
      }),
      it("add_recording returns an error", fn() {
        // Arrange
        let assert Ok(rec) =
          new()
          |> directory(temp_directory.path("recorder_stopped_add"))
          |> mode(Record)
          |> start()
        let assert Ok(Nil) = stop(rec)

        // Act
        let value = add_recording(rec, text_recording())

        // Assert
        value
        |> map_error(format_recorder_error)
        |> should
        |> be_equal(Error(
          "Recorder did not save the recording within 5 seconds",
        ))
        |> or_fail_with("A stopped recorder saves nothing")
      }),
      it("stop returns an error", fn() {
        // Arrange
        let assert Ok(rec) = new() |> start()
        let assert Ok(Nil) = stop(rec)

        // Act
        let value = stop(rec)

        // Assert
        value
        |> map_error(format_recorder_error)
        |> should
        |> be_equal(Error("Recorder did not respond within 5 seconds"))
        |> or_fail_with("Stopping twice should time out")
      }),
    ]),
  ])
}
