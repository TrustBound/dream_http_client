import dream_http_client/recording.{
  type RecordedResponse, BlockingResponse, Chunk, StreamingResponse,
}

pub fn blocking() -> RecordedResponse {
  BlockingResponse(
    status: 200,
    headers: [#("Content-Type", "application/json")],
    body: <<"{\"users\": []}">>,
  )
}

pub fn streaming() -> RecordedResponse {
  StreamingResponse(
    status: 200,
    headers: [#("Content-Type", "text/event-stream")],
    chunks: [
      Chunk(data: <<"chunk1":utf8>>, delay_ms: 100),
      Chunk(data: <<"chunk2":utf8>>, delay_ms: 100),
    ],
  )
}
