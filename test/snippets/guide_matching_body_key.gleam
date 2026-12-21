//// Guide: Matching requests and hiding secrets in recordings, step 2
////
//// A recorder for an API where the body says what the request asks for,
//// so two requests to the same URL need two recordings.

import dream_http_client/matching.{request_key}
import dream_http_client/recorder.{
  type Mode, type Recorder, directory, key, mode, new, start,
}

pub fn start_search_recorder(
  recorder_mode: Mode,
  recordings: String,
) -> Result(Recorder, String) {
  new()
  |> directory(recordings)
  |> mode(recorder_mode)
  |> key(request_key(method: True, url: True, headers: False, body: True))
  |> start()
}
