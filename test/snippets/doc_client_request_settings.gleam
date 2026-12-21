import dream_http_client/client.{
  type ClientRequest, get_auto_redirect, get_certificate_authority_file,
  get_connect_timeout, host, new, set_auto_redirect,
  set_certificate_authority_file, set_connect_timeout,
}
import gleam/option.{type Option}

pub fn internal_request() -> ClientRequest {
  new()
  |> host("internal.example.com")
  |> set_certificate_authority_file("certs/internal-ca.pem")
  |> set_connect_timeout(2000)
  |> set_auto_redirect(False)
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
