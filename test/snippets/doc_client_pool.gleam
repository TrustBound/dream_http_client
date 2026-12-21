import dream_http_client/client.{
  type ClientRequest, type ConnectionPool, body, get_pool,
  get_pool_max_connections, host, new, new_pool, path,
}
import gleam/option.{type Option, map}

pub fn model_pool() -> ConnectionPool {
  new_pool(max_connections: 3)
}

pub fn model_request(pool: ConnectionPool, prompt: String) -> ClientRequest {
  new()
  |> host("api.llm.example")
  |> path("/v1/chat")
  |> body(prompt)
  |> client.pool(pool)
}

pub fn pool_limit(request: ClientRequest) -> Option(Int) {
  get_pool(request)
  |> map(get_pool_max_connections)
}
