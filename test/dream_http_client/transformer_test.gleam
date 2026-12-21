import dream_http_client/matching.{get_request_key}
import dream_http_client/recorder.{
  Playback, Record, add_recording, directory, find_recording, key, mode, new,
  set_request_transformer, start, stop,
}
import dream_http_client/recording.{Recording}
import dream_http_client/storage.{load_recordings}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/recorded.{
  ok_response, scrubbed_post_request, secret_post_request,
}
import fixtures/temp_directory
import fixtures/transformers.{scrub_auth_and_body}
import gleam/option.{Some}

pub fn tests() -> TestSuite {
  describe("recorder.request_transformer", [
    it("changes the request before the recorder saves it", fn() {
      // Arrange
      let path = temp_directory.path("request_transformer_persist")
      let assert Ok(rec) =
        new()
        |> directory(path)
        |> mode(Record)
        |> key(get_request_key(
          _,
          method: True,
          url: True,
          headers: True,
          body: True,
        ))
        |> set_request_transformer(scrub_auth_and_body)
        |> start()

      // Act
      let assert Ok(Nil) =
        add_recording(
          rec,
          Recording(
            request: secret_post_request("secret"),
            response: ok_response("OK"),
          ),
        )
      let assert Ok(Nil) = stop(rec)
      let loaded = load_recordings(path)

      // Assert
      loaded
      |> should
      |> be_equal(
        Ok([
          Recording(
            request: scrubbed_post_request(),
            response: ok_response("OK"),
          ),
        ]),
      )
      |> or_fail_with("Saved request should have no Authorization and no body")
    }),
    it("finds a recording for a request with a different secret", fn() {
      // Arrange
      let path = temp_directory.path("request_transformer_playback")
      let assert Ok(rec) =
        new()
        |> directory(path)
        |> mode(Record)
        |> key(get_request_key(
          _,
          method: True,
          url: True,
          headers: True,
          body: True,
        ))
        |> set_request_transformer(scrub_auth_and_body)
        |> start()
      let assert Ok(Nil) =
        add_recording(
          rec,
          Recording(
            request: secret_post_request("secret"),
            response: ok_response("OK"),
          ),
        )
      let assert Ok(Nil) = stop(rec)
      let assert Ok(playback) =
        new()
        |> directory(path)
        |> mode(Playback)
        |> key(get_request_key(
          _,
          method: True,
          url: True,
          headers: True,
          body: True,
        ))
        |> set_request_transformer(scrub_auth_and_body)
        |> start()

      // Act
      let found = find_recording(playback, secret_post_request("different"))
      let assert Ok(Nil) = stop(playback)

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
      |> or_fail_with("The transformed request should match the recording")
    }),
  ])
}
