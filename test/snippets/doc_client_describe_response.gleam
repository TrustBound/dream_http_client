import dream_http_client/client.{type ClientRequest, HttpResponse, send}
import gleam/bit_array.{byte_size}
import gleam/int.{to_string}

pub fn describe_response(request: ClientRequest) -> String {
  case send(request) {
    Ok(HttpResponse(status: 200, body: body, ..)) ->
      "OK: " <> to_string(byte_size(body)) <> " bytes"
    Ok(HttpResponse(status: status, ..)) -> "Status " <> to_string(status)
    Error(_) -> "Request failed"
  }
}
