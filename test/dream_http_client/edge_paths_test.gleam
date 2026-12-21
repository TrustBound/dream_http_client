//// Client paths that the other suites do not reach: playback of a blocking
//// recording through start_stream, an empty request path, and a host that
//// is not valid in a URL.

import dream_http_client/client.{
  Header, RequestError, Unexpected, host, on_stream_start, start_stream,
}
import dream_http_client/recorder.{Playback, directory, mode, new, start, stop}
import dream_http_client/recording.{BlockingResponse, Recording}
import dream_http_client/storage.{save_recording_immediately}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/mock_server.{get}
import fixtures/recorded.{text_request}
import fixtures/temp_directory
import gleam/erlang/process.{new_subject, receive}
import gleam/result

pub fn tests() -> TestSuite {
  describe("edge paths", [
    group("playback through start_stream", [
      it("passes the headers of a blocking recording to on_stream_start", fn() {
        // Arrange
        let path = temp_directory.path("edge_start_playback_headers")
        let assert Ok(Nil) =
          save_recording_immediately(
            path,
            Recording(
              request: text_request(),
              response: BlockingResponse(
                status: 200,
                headers: [#("X-Recorded", "yes")],
                body: <<"recorded">>,
              ),
            ),
            "edge",
          )
        let assert Ok(rec) =
          new()
          |> directory(path)
          |> mode(Playback)
          |> start()
        let started = new_subject()
        let request =
          get("/text")
          |> client.recorder(rec)
          |> on_stream_start(fn(headers) { process.send(started, headers) })

        // Act
        let assert Ok(_handle) = start_stream(request)
        let headers = receive(started, 10_000)
        let assert Ok(Nil) = stop(rec)

        // Assert
        headers
        |> should
        |> be_equal(Ok([Header(name: "X-Recorded", value: "yes")]))
        |> or_fail_with("on_stream_start should get the recorded headers")
      }),
    ]),
    group("request URL", [
      it("send uses / for an empty path", fn() {
        // Arrange
        let request = get("")

        // Act
        let status = client.send(request) |> result.map(fn(r) { r.status })

        // Assert
        status
        |> should
        |> be_equal(Ok(200))
        |> or_fail_with("An empty path should request the index route")
      }),
      it("send returns an error for a host that is not valid in a URL", fn() {
        // Arrange
        let request = get("/text") |> host("bad host")

        // Act
        let result = client.send(request)

        // Assert
        result
        |> should
        |> be_equal(Error(RequestError(Unexpected("invalid_uri"))))
        |> or_fail_with("A host with a space should be rejected")
      }),
    ]),
  ])
}
