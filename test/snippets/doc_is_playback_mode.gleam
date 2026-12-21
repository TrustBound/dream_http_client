import dream_http_client/recorder.{type Recorder, is_playback_mode}

pub fn can_contact_server(recorder: Recorder) -> Bool {
  !is_playback_mode(recorder)
}
