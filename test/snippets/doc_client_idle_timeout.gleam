import dream_http_client/client.{
  configure_transport, idle_timeout, transport_config,
}

pub fn keep_idle_connections() -> Nil {
  transport_config()
  |> idle_timeout(120_000)
  |> configure_transport()
}
