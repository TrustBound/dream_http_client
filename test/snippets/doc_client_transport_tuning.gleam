import dream_http_client/client.{
  type TransportConfig, closing_timeout, default_certificate_authority_file,
  default_connect_timeout, domain_lookup_timeout, idle_timeout,
  initial_connection_window_size, initial_stream_window_size, keepalive,
  keepalive_tolerance, max_concurrent_streams, max_connections,
  tls_handshake_timeout, transport_config,
}

pub fn tuned_transport() -> TransportConfig {
  transport_config()
  |> max_connections(100)
  |> idle_timeout(30_000)
  |> default_connect_timeout(5000)
  |> domain_lookup_timeout(2000)
  |> tls_handshake_timeout(5000)
  |> keepalive(10_000)
  |> keepalive_tolerance(3)
  |> max_concurrent_streams(200)
  |> initial_connection_window_size(1_048_576)
  |> initial_stream_window_size(262_144)
  |> closing_timeout(5000)
  |> default_certificate_authority_file("certs/ca.pem")
}
