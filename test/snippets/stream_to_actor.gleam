//// Message-based streaming in an OTP actor
////
//// Note: Uses localhost:9876 (dream_mock_server).

import dream_http_client/client.{
  type StreamMessage, Chunk, StreamEnd, StreamError, StreamStart, host, new,
  path, port, scheme, start_inbox_stream, stream_failure_to_string,
}
import gleam/bit_array.{append}
import gleam/erlang/process.{
  type Subject, new_selector, new_subject, receive, select, send,
}
import gleam/http.{Http}
import gleam/otp/actor.{
  type Initialised, type Next, type StartError, InitExited, InitFailed,
  InitTimeout, continue, initialised, new_with_initialiser, on_message,
  selecting, start, stop,
}
import gleam/result.{map_error, try}

pub type State {
  State(body: BitArray, done: Subject(Result(BitArray, String)))
}

pub fn download_body() -> Result(BitArray, String) {
  let done = new_subject()
  use _started <- try(
    new_with_initialiser(1000, fn(_self) { start_download(done) })
    |> on_message(handle_stream_message)
    |> start
    |> map_error(describe_start_error),
  )
  case receive(done, 10_000) {
    Ok(body_result) -> body_result
    Error(Nil) -> Error("The download did not end within 10 seconds")
  }
}

fn start_download(
  done: Subject(Result(BitArray, String)),
) -> Result(Initialised(State, StreamMessage, Nil), String) {
  let inbox = new_subject()
  let request =
    new()
    |> scheme(Http)
    |> host("localhost")
    |> port(9876)
    |> path("/stream/fast")
  // The actor owns the stream: the stream stops when the actor stops
  let _request_id = start_inbox_stream(request, inbox)
  let selector = new_selector() |> select(inbox)
  initialised(State(body: <<>>, done: done))
  |> selecting(selector)
  |> Ok
}

fn handle_stream_message(
  state: State,
  message: StreamMessage,
) -> Next(State, StreamMessage) {
  case message {
    StreamStart(..) -> continue(state)
    Chunk(data: data, ..) ->
      continue(State(..state, body: append(state.body, data)))
    StreamEnd(..) -> finish_download(state, Ok(state.body))
    StreamError(error: error, ..) ->
      finish_download(state, Error(stream_failure_to_string(error)))
  }
}

fn describe_start_error(error: StartError) -> String {
  case error {
    InitTimeout -> "The download actor did not start in time"
    InitFailed(reason) -> reason
    InitExited(_reason) -> "The download actor stopped while it started"
  }
}

fn finish_download(
  state: State,
  result: Result(BitArray, String),
) -> Next(State, StreamMessage) {
  send(state.done, result)
  stop()
}
