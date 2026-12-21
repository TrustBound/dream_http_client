//// Guide: Testing with recorded responses, steps 1 and 2
////
//// Records fetch_text once against the server, then plays it back.

import dream_http_client/client.{type ClientRequest, recorder as with_recorder}
import dream_http_client/recorder.{Playback, Record, stop}
import gleam/result.{try}
import snippets/guide_recording_client.{fetch_text, start_recorder}

pub fn record_text(
  api: ClientRequest,
  recordings: String,
) -> Result(String, String) {
  use recording <- try(start_recorder(Record, recordings))
  let text = fetch_text(api |> with_recorder(recording))
  // Ends the recorder process: the recording is already on disk
  use Nil <- try(stop(recording))
  text
}

pub fn play_back_text(
  api: ClientRequest,
  recordings: String,
) -> Result(String, String) {
  use playback <- try(start_recorder(Playback, recordings))
  fetch_text(api |> with_recorder(playback))
}
