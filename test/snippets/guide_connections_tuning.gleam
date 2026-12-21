//// Guide: Controlling connections, step 5
////
//// The transport settings of a busy service, in one value.

import dream_http_client/client.{
  type TransportConfig, configure_transport, idle_timeout,
  max_concurrent_streams, max_connections, transport_config,
}

pub fn busy_service_config() -> TransportConfig {
  transport_config()
  |> max_connections(200)
  |> idle_timeout(120_000)
  |> max_concurrent_streams(500)
}

/// Apply it once, when the program starts.
pub fn configure_busy_service() -> Nil {
  configure_transport(busy_service_config())
}
