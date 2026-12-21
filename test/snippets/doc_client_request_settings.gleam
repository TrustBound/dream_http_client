import dream_http_client/client.{
  type ClientRequest, auto_redirect, certificate_authority_file, connect_timeout,
  get_auto_redirect, get_certificate_authority_file, get_connect_timeout, host,
  new,
}
import gleam/option.{type Option}

pub fn internal_request() -> ClientRequest {
  new()
  |> host("internal.example.com")
  |> certificate_authority_file("certs/internal-ca.pem")
  |> connect_timeout(2000)
  |> auto_redirect(False)
}

pub fn request_settings(
  request: ClientRequest,
) -> #(Option(String), Option(Int), Option(Bool)) {
  #(
    get_certificate_authority_file(request),
    get_connect_timeout(request),
    get_auto_redirect(request),
  )
}
