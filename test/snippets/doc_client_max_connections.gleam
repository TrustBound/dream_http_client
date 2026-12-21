import dream_http_client/client.{
  apply_transport_config, set_max_connections, transport_config,
}

pub fn allow_more_connections() -> Nil {
  transport_config()
  |> set_max_connections(200)
  |> apply_transport_config()
}
