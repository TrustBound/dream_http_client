//// Guide: Handling errors, timeouts and retries, step 4
////
//// Sends a request again after a failure that can pass, with a growing
//// wait, and only for a method that is safe to repeat.

import dream_http_client/client.{type ClientRequest, get_method, send}
import gleam/erlang/process.{sleep}
import gleam/http.{type Method, Delete, Get, Head, Options, Put, Trace}
import gleam/list.{contains}
import snippets/guide_errors_classify.{type Outcome, TryLater, classify}

pub fn send_with_retry(
  request: ClientRequest,
  attempts: Int,
  wait_ms: Int,
) -> Outcome {
  let outcome = classify(send(request))
  let may_repeat = can_retry(request, attempts)
  case outcome, may_repeat {
    TryLater(..), True -> {
      sleep(wait_ms)
      send_with_retry(request, attempts - 1, wait_ms * 2)
    }
    _, _ -> outcome
  }
}

/// The methods that RFC 9110 calls idempotent: sending one twice has the
/// same effect as sending it once.
fn is_safe_to_repeat(method: Method) -> Bool {
  contains([Get, Head, Options, Trace, Put, Delete], method)
}

fn can_retry(request: ClientRequest, attempts: Int) -> Bool {
  attempts > 1 && is_safe_to_repeat(get_method(request))
}
