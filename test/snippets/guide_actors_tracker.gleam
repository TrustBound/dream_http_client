//// Guide: Streaming into an OTP actor, steps 1 to 4
////
//// An actor that downloads a stream, keeps its progress, answers questions
//// about it while the stream runs, and can cancel it.

import dream_http_client/client.{
  type ClientRequest, type RequestId, type StreamMessage, Chunk, StreamEnd,
  StreamError, StreamStart, start_inbox_stream, stop_stream,
  stream_failure_to_string,
}
import gleam/bit_array.{byte_size}
import gleam/erlang/process.{
  type Subject, new_selector, new_subject, select, select_map, send,
}
import gleam/option.{type Option, None, Some}
import gleam/otp/actor.{
  type Initialised, type Next, type StartError, call, continue, initialised,
  new_with_initialiser, on_message, returning, selecting, start,
}
import gleam/result.{map}

/// Every message the actor handles: the messages of its stream, and the
/// messages of the rest of your program.
pub type Message {
  FromStream(message: StreamMessage)
  GetProgress(reply_to: Subject(Progress))
  Cancel
}

pub type Progress {
  Progress(bytes: Int, chunks: Int, finished: Bool, failure: Option(String))
}

type State {
  State(request_id: RequestId, progress: Progress)
}

pub fn start_tracker(
  request: ClientRequest,
) -> Result(Subject(Message), StartError) {
  new_with_initialiser(1000, fn(self) { initialise(self, request) })
  |> on_message(handle_message)
  |> start
  |> map(fn(started) { started.data })
}

/// Asks the tracker for its progress. The actor answers between two stream
/// messages, so the answer comes at once while the stream runs.
pub fn progress(tracker: Subject(Message)) -> Progress {
  call(tracker, 1000, GetProgress)
}

/// Stops the stream. No message of the stream reaches the actor after this.
pub fn cancel(tracker: Subject(Message)) -> Nil {
  send(tracker, Cancel)
}

fn initialise(
  self: Subject(Message),
  request: ClientRequest,
) -> Result(Initialised(State, Message, Subject(Message)), String) {
  let inbox = new_subject()
  // The actor calls stream_to, so the actor owns the stream
  let request_id = start_inbox_stream(request, inbox)
  let selector =
    new_selector()
    |> select(self)
    |> select_map(inbox, FromStream)
  let progress = Progress(bytes: 0, chunks: 0, finished: False, failure: None)
  initialised(State(request_id: request_id, progress: progress))
  |> selecting(selector)
  |> returning(self)
  |> Ok
}

fn handle_message(state: State, message: Message) -> Next(State, Message) {
  case message {
    FromStream(message: stream_message) ->
      continue(State(..state, progress: update(state.progress, stream_message)))
    GetProgress(reply_to: reply_to) -> send_progress(state, reply_to)
    Cancel -> stop_download(state)
  }
}

fn update(progress: Progress, message: StreamMessage) -> Progress {
  case message {
    StreamStart(..) -> progress
    Chunk(data: data, ..) ->
      Progress(
        ..progress,
        bytes: progress.bytes + byte_size(data),
        chunks: progress.chunks + 1,
      )
    StreamEnd(..) -> Progress(..progress, finished: True)
    StreamError(error: failure, ..) ->
      Progress(
        ..progress,
        finished: True,
        failure: Some(stream_failure_to_string(failure)),
      )
  }
}

fn send_progress(
  state: State,
  reply_to: Subject(Progress),
) -> Next(State, Message) {
  send(reply_to, state.progress)
  continue(state)
}

fn stop_download(state: State) -> Next(State, Message) {
  stop_stream(state.request_id)
  let progress =
    Progress(..state.progress, finished: True, failure: Some("Cancelled"))
  continue(State(..state, progress: progress))
}
