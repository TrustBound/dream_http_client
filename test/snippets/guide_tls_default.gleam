//// Guide: Calling a service with a private certificate authority, step 4
////
//// Makes every request trust a private certificate authority, unless the
//// request names its own file.

import dream_http_client/client.{
  apply_transport_config, set_default_certificate_authority_file,
  transport_config,
}

pub fn trust_company_ca(ca_file: String) -> Nil {
  transport_config()
  |> set_default_certificate_authority_file(ca_file)
  |> apply_transport_config()
}
