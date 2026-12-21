import dream_http_client/recorder.{
  type PlaybackMiss, type Recorder, find_playback_miss,
}
import dream_http_client/recording.{type RecordedRequest}
import gleam/option.{type Option}

pub fn get_diagnostic(
  recorder: Recorder,
  request: RecordedRequest,
) -> Option(PlaybackMiss) {
  find_playback_miss(recorder, request)
}
