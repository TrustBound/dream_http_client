//// Guide: Controlling connections, step 3
////
//// Limits how many connections the client opens to each host.

import dream_http_client/client.{
  configure_transport, max_connections, transport_config,
}

pub fn limit_connections(limit: Int) -> Nil {
  transport_config()
  |> max_connections(limit)
  |> configure_transport()
}
