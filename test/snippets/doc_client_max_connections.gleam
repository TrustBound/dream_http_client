import dream_http_client/client.{
  configure_transport, max_connections, transport_config,
}

pub fn allow_more_connections() -> Nil {
  transport_config()
  |> max_connections(200)
  |> configure_transport()
}
