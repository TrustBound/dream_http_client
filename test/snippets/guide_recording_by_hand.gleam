//// Guide: Testing with recorded responses, step 5
////
//// Writes a recording without a server: a response that is hard to get
//// from the real API.

import dream_http_client/matching.{get_request_key}
import dream_http_client/recording.{BlockingResponse, RecordedRequest, Recording}
import dream_http_client/storage.{type StorageError, save_recording_immediately}
import gleam/http.{Get, Http}
import gleam/option.{None, Some}

pub fn save_rate_limit_recording(
  recordings: String,
) -> Result(Nil, StorageError) {
  let rate_limited =
    Recording(
      request: RecordedRequest(
        method: Get,
        scheme: Http,
        host: "localhost",
        port: Some(9876),
        path: "/text",
        query: None,
        headers: [],
        body: <<>>,
      ),
      response: BlockingResponse(
        status: 429,
        headers: [#("retry-after", "30")],
        body: <<"Slow down">>,
      ),
    )
  // The key must be the one the recorder uses: method and URL by default
  let key = get_request_key(
    _,
    method: True,
    url: True,
    headers: False,
    body: False,
  )
  save_recording_immediately(
    recordings,
    rate_limited,
    key(rate_limited.request),
  )
}
