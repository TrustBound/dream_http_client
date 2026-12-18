import dream_errors.{get_kind_name, get_message}
import dream_http_client/client.{type TransportError, transport_error_to_error}

pub fn log_line(error: TransportError) -> String {
  let shared = transport_error_to_error(error)
  get_kind_name(shared) <> ": " <> get_message(shared)
}
