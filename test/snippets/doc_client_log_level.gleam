import dream_http_client/client.{
  LogInfo, apply_transport_config, set_log_level, transport_config,
}

pub fn info_lines() -> Nil {
  transport_config()
  |> set_log_level(LogInfo)
  |> apply_transport_config()
}
