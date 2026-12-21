import dream_http_client/client.{
  LogInfo, configure_transport, log_level, transport_config,
}

pub fn info_lines() -> Nil {
  transport_config()
  |> log_level(LogInfo)
  |> configure_transport()
}
