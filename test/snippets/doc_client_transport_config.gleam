import dream_http_client/client.{
  configure_transport, idle_timeout, max_connections, transport_config,
}

pub fn configure_pool() -> Nil {
  transport_config()
  |> max_connections(200)
  |> idle_timeout(120_000)
  |> configure_transport()
}
