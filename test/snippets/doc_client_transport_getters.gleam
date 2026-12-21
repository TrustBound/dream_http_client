import dream_http_client/client.{
  type TransportConfig, get_closing_timeout,
  get_default_certificate_authority_file, get_default_connect_timeout,
  get_domain_lookup_timeout, get_idle_timeout,
  get_initial_connection_window_size, get_initial_stream_window_size,
  get_keepalive, get_keepalive_tolerance, get_max_concurrent_streams,
  get_max_connections, get_tls_handshake_timeout,
}
import gleam/option.{type Option}

pub fn pool_settings(config: TransportConfig) -> List(Int) {
  [
    get_max_connections(config),
    get_idle_timeout(config),
    get_default_connect_timeout(config),
    get_domain_lookup_timeout(config),
    get_tls_handshake_timeout(config),
    get_keepalive(config),
    get_keepalive_tolerance(config),
    get_max_concurrent_streams(config),
    get_initial_connection_window_size(config),
    get_initial_stream_window_size(config),
    get_closing_timeout(config),
  ]
}

pub fn trusted_file(config: TransportConfig) -> Option(String) {
  get_default_certificate_authority_file(config)
}
