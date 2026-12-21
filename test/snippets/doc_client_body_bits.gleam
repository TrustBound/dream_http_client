import dream_http_client/client.{
  type ClientRequest, add_header, body_bits, host, method, new, path,
}
import gleam/http.{Put}

pub fn upload_request(file: BitArray) -> ClientRequest {
  new()
  |> method(Put)
  |> host("files.example.com")
  |> path("/reports/2026.pdf")
  |> add_header("Content-Type", "application/pdf")
  |> body_bits(file)
}
