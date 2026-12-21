import dream_errors.{Unavailable}
import dream_http_client/client.{
  ConnectFailed, TransportFailure, stream_failure_to_error,
}

pub fn check_stream_failure_to_error() -> Bool {
  let cause = TransportFailure(ConnectFailed("offline"))
  stream_failure_to_error(cause)
  == Unavailable(
    "the HTTP client could not connect to the server: offline",
    cause,
  )
}
