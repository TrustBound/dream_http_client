//// README: Transport Settings
////
//// Sets the global gun connection pool for many concurrent requests.

import dream_http_client/client.{
  configure_transport, idle_timeout, max_concurrent_streams, max_connections,
  transport_config,
}

pub fn configure_high_concurrency() -> Nil {
  transport_config()
  |> max_connections(200)
  |> idle_timeout(120_000)
  |> max_concurrent_streams(500)
  |> configure_transport()
}
