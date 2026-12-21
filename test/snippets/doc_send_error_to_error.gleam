import dream_errors.{Unavailable}
import dream_http_client/client.{
  ConnectFailed, RequestError, send_error_to_error,
}

pub fn check_send_error_to_error() -> Bool {
  let cause = RequestError(ConnectFailed("refused"))
  send_error_to_error(cause)
  == Unavailable(
    "the HTTP client could not connect to the server: refused",
    cause,
  )
}
