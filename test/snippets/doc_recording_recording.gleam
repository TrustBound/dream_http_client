import dream_http_client/recording.{
  type RecordedRequest, type RecordedResponse, type Recording, Recording,
}

pub fn pair(
  recorded_request: RecordedRequest,
  recorded_response: RecordedResponse,
) -> Recording {
  Recording(request: recorded_request, response: recorded_response)
}
