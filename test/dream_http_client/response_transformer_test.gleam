import dream_http_client/recorder.{
  Record, add_recording, directory, mode, new, set_response_transformer, start,
  stop,
}
import dream_http_client/recording.{BlockingResponse, Recording}
import dream_http_client/storage.{load_recordings}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/recorded.{text_request}
import fixtures/temp_directory
import fixtures/transformers.{scrub_cookies_and_body}

pub fn tests() -> TestSuite {
  describe("recorder.response_transformer", [
    it("changes the response before the recorder saves it", fn() {
      // Arrange
      let path = temp_directory.path("response_transformer_scrub")
      let entry =
        Recording(
          request: text_request(),
          response: BlockingResponse(
            status: 200,
            headers: [#("set-cookie", "secret_cookie=abc123")],
            body: <<"SECRET_BODY">>,
          ),
        )
      let assert Ok(rec) =
        new()
        |> directory(path)
        |> mode(Record)
        |> set_response_transformer(scrub_cookies_and_body)
        |> start()

      // Act
      let assert Ok(Nil) = add_recording(rec, entry)
      let assert Ok(Nil) = stop(rec)
      let loaded = load_recordings(path)

      // Assert
      loaded
      |> should
      |> be_equal(
        Ok([
          Recording(
            request: text_request(),
            response: BlockingResponse(status: 200, headers: [], body: <<>>),
          ),
        ]),
      )
      |> or_fail_with("Saved response should have no cookie and no body")
    }),
  ])
}
