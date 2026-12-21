//// README: Transport Settings
////
//// Sets the global gun connection pool for many concurrent requests.

import dream_http_client/client.{
  apply_transport_config, set_idle_timeout, set_max_concurrent_streams,
  set_max_connections, transport_config,
}

pub fn configure_high_concurrency() -> Nil {
  transport_config()
  |> set_max_connections(200)
  |> set_idle_timeout(120_000)
  |> set_max_concurrent_streams(500)
  |> apply_transport_config()
}
