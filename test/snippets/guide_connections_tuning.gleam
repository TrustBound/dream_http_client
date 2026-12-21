//// Guide: Controlling connections, step 5
////
//// The transport settings of a busy service, in one value.

import dream_http_client/client.{
  type TransportConfig, apply_transport_config, set_idle_timeout,
  set_max_concurrent_streams, set_max_connections, transport_config,
}

pub fn busy_service_config() -> TransportConfig {
  transport_config()
  |> set_max_connections(200)
  |> set_idle_timeout(120_000)
  |> set_max_concurrent_streams(500)
}

/// Apply it once, when the program starts.
pub fn configure_busy_service() -> Nil {
  apply_transport_config(busy_service_config())
}
