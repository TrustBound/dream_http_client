import dream_http_client/client.{type HttpResponse, InvalidUtf8, parse_body_text}

pub fn text_of(response: HttpResponse) -> String {
  case parse_body_text(response) {
    Ok(text) -> text
    Error(InvalidUtf8) -> "The body is not text"
  }
}
