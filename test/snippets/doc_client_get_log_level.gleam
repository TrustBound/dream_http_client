import dream_http_client/client.{type LogLevel, get_log_level, transport_config}

pub fn default_log_level() -> LogLevel {
  transport_config()
  |> get_log_level()
}
