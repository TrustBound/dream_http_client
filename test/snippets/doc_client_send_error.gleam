import dream_http_client/client.{
  type ClientRequest, ConnectFailed, RequestError, ResponseError, send,
  transport_error_to_string,
}
import gleam/int.{to_string}

pub fn send_and_describe(request: ClientRequest) -> String {
  case send(request) {
    Ok(response) -> "Got " <> to_string(response.status)
    Error(ResponseError(response: response)) ->
      "HTTP " <> to_string(response.status)
    Error(RequestError(error: ConnectFailed(reason: reason))) ->
      "Cannot connect: " <> reason
    Error(RequestError(error: error)) ->
      "Failed: " <> transport_error_to_string(error)
  }
}
