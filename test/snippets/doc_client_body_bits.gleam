import dream_http_client/client.{
  type ClientRequest, add_header, host, method, new, path, set_body_bits,
}
import gleam/http.{Put}

pub fn upload_request(file: BitArray) -> ClientRequest {
  new()
  |> method(Put)
  |> host("files.example.com")
  |> path("/reports/2026.pdf")
  |> add_header("Content-Type", "application/pdf")
  |> set_body_bits(file)
}
