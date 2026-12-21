import dream_http_client/recording.{
  type Recording, type RecordingFile, RecordingFile,
}

pub fn file_of(entries: List(Recording)) -> RecordingFile {
  RecordingFile(version: "1.0", entries: entries)
}
