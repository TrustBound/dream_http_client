import dream_http_client/client.{
  apply_transport_config, set_idle_timeout, set_max_connections,
  transport_config,
}

pub fn configure_pool() -> Nil {
  transport_config()
  |> set_max_connections(200)
  |> set_idle_timeout(120_000)
  |> apply_transport_config()
}
