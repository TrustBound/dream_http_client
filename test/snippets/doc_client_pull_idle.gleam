import dream_errors.{type Error}
import dream_http_client/client.{type ClientRequest, set_pull_idle_timeout}

pub fn set_reader_pause(
  request: ClientRequest,
  milliseconds: Int,
) -> Result(ClientRequest, Error(Int)) {
  request |> set_pull_idle_timeout(milliseconds)
}
