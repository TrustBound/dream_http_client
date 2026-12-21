import dream_http_client/client.{
  type TransportConfig, keepalive, set_closing_timeout,
  set_default_certificate_authority_file, set_default_connect_timeout,
  set_domain_lookup_timeout, set_idle_timeout,
  set_initial_connection_window_size, set_initial_stream_window_size,
  set_keepalive_tolerance, set_max_concurrent_streams, set_max_connections,
  set_tls_handshake_timeout, transport_config,
}

pub fn tuned_transport() -> TransportConfig {
  transport_config()
  |> set_max_connections(100)
  |> set_idle_timeout(30_000)
  |> set_default_connect_timeout(5000)
  |> set_domain_lookup_timeout(2000)
  |> set_tls_handshake_timeout(5000)
  |> keepalive(10_000)
  |> set_keepalive_tolerance(3)
  |> set_max_concurrent_streams(200)
  |> set_initial_connection_window_size(1_048_576)
  |> set_initial_stream_window_size(262_144)
  |> set_closing_timeout(5000)
  |> set_default_certificate_authority_file("certs/ca.pem")
}
