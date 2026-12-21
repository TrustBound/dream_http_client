//// Guide: Controlling connections, step 3
////
//// Limits how many connections the client opens to each host.

import dream_http_client/client.{
  apply_transport_config, set_max_connections, transport_config,
}

pub fn limit_connections(limit: Int) -> Nil {
  transport_config()
  |> set_max_connections(limit)
  |> apply_transport_config()
}
