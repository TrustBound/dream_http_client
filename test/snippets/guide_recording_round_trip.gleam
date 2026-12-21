//// Guide: Testing with recorded responses, steps 1 and 2
////
//// Records fetch_text once against the server, then plays it back.

import dream_http_client/client.{type ClientRequest, recorder as with_recorder}
import dream_http_client/recorder.{Playback, Record, format_recorder_error, stop}
import gleam/result.{map_error, try}
import snippets/guide_recording_client.{fetch_text, start_recorder}

pub fn record_text(
  api: ClientRequest,
  recordings: String,
) -> Result(String, String) {
  use recording <- try(
    start_recorder(Record, recordings) |> map_error(format_recorder_error),
  )
  let text = fetch_text(api |> with_recorder(recording))
  // Ends the recorder process: the recording is already on disk
  use Nil <- try(stop(recording) |> map_error(format_recorder_error))
  text
}

pub fn play_back_text(
  api: ClientRequest,
  recordings: String,
) -> Result(String, String) {
  use playback <- try(
    start_recorder(Playback, recordings) |> map_error(format_recorder_error),
  )
  fetch_text(api |> with_recorder(playback))
}
