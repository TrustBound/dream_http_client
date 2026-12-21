import dream_http_client/client.{
  apply_transport_config, set_idle_timeout, transport_config,
}

pub fn keep_idle_connections() -> Nil {
  transport_config()
  |> set_idle_timeout(120_000)
  |> apply_transport_config()
}
