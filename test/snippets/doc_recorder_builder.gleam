import dream_http_client/recorder.{
  type RecorderBuilder, Playback, directory, mode, new,
}

pub fn playback_builder() -> RecorderBuilder {
  new()
  |> directory("mocks/api")
  |> mode(Playback)
}
