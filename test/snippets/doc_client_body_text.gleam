import dream_http_client/client.{type HttpResponse, body_text}

pub fn text_of(response: HttpResponse) -> String {
  case body_text(response) {
    Ok(text) -> text
    Error(Nil) -> "The body is not text"
  }
}
