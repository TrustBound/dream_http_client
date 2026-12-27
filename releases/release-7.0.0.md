# dream_http_client 7.0.0 Release Notes

**Release Date:** Unreleased

This release adds `client.transport_error_to_error`. It maps a `TransportError` to `dream_errors.Error`, the error type that the Dream packages share. An app that uses several Dream packages can then handle their errors with one type.

This major release also changes stream startup, recorder errors and the names of public functions. See the migration guide below.

## Key Highlights

- **`client.transport_error_to_error`**: maps each `TransportError` to `dream_errors.Error`, and keeps the `TransportError` as the cause
- **New dependency**: `dream_errors`, a small package with the shared error type and no other dependency than `gleam_stdlib`
- **Fix**: HTTP/1.1 connections get the configured `set_closing_timeout`, so a long stream from a server that answers `Connection: close` is no longer cut after 15 seconds

## What's New

### Set a method with the client import

Use `client.new() |> client.method(client.post)` to build a POST request.
The client exports constants for all nine standard HTTP methods. Code that
already passes a `gleam/http.Method` can keep doing so.

### Control how a live yielder reads

For a reader that processes one chunk at a time, pipe the request through `client.set_pull_on_demand`. This asks Gun for one chunk on each pull. HTTP/2 and the operating system can still buffer data. HTTP/1.1 connections that delivered data in this mode are retired after the response.

To release an unfinished download when its reader stops asking for data, use `client.set_pull_idle_timeout(request, ms)`. Handle the configuration result before starting the yielder. A reader that returns after expiry receives `TransportFailure(TimedOut(ms))` once. The server read timeout is independent.

Both settings are optional. Existing callers keep 16 chunks of initial read-ahead and no reader deadline. See the [streaming guide](../docs/guides/streaming.md#how-fast-the-client-reads).

### `client.transport_error_to_error`

`client.transport_error_to_error(error)` gives a `dream_errors.Error(TransportError)`:

- `TimedOut` gives `Timeout`
- `ConnectFailed` gives `Unavailable`
- Every other error gives `Failed`

`RemoteClosed` and `ConnectionError` give `Failed`, not `Unavailable`, because the client reached the server for both of them. Use `client.send_error_to_error` for a `ResponseError`. It returns `Failed` with the complete response. Read its status before deciding whether to retry. The message is text for developers and logs. Do not show it to the users of an app.

#### Write a log line for a transport error <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_client_transport_error_to_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{get_kind_name, get_message}
import dream_http_client/client.{type TransportError, transport_error_to_error}

pub fn log_line(error: TransportError) -> String {
  let shared = transport_error_to_error(error)
  get_kind_name(shared) <> ": " <> get_message(shared)
}
```

## Bug Fixes

- A callback stopped while waiting for headers cancels the HTTP/1.1 request or resets just its HTTP/2 stream. A callback that times out before headers also resets its HTTP/2 stream.

- The last chunk of a completed response releases the connection even when the reader stops before the final `Done` step.

- HTTP/1.1 connections now get the configured `set_closing_timeout`. Before, the pool passed it only to the HTTP/2 options of gun, so an HTTP/1.1 connection closed 15 seconds after a server answered `Connection: close`, even while a long stream was still running.

## Testing

On a Mac13,1 running macOS 27.2.1, Gleam 1.19.2 and Erlang/OTP 28, all 839 tests passed and covered 1,411 of 1,411 executable source lines. The suite checks all nine method constants. It also exercises local HTTP, TLS, streaming, playback and the new error conversions. The pull tests verify demand on both HTTP versions, idle cancellation, connection reuse and empty 204 responses. The documentation check verified 209 Gleam blocks.

## Upgrading

Update your dependencies:

```toml
[dependencies]
dream_http_client = ">= 7.0.0 and < 8.0.0"
```

Then run:

```bash
gleam deps update dream_http_client
```

### Migration Guide

Replace the names below wherever you import or call them. The old names have been removed.

| Module | 6.x | 7.0 |
|---|---|---|
| client | `body_text` | `parse_body_text` |
| client | `body_bits` | `set_body_bits` |
| client | `connect_timeout` | `set_connect_timeout` |
| client | `auto_redirect` | `set_auto_redirect` |
| client | `certificate_authority_file` | `set_certificate_authority_file` |
| client | `max_connections` | `set_max_connections` |
| client | `idle_timeout` | `set_idle_timeout` |
| client | `default_connect_timeout` | `set_default_connect_timeout` |
| client | `domain_lookup_timeout` | `set_domain_lookup_timeout` |
| client | `tls_handshake_timeout` | `set_tls_handshake_timeout` |
| client | `keepalive_tolerance` | `set_keepalive_tolerance` |
| client | `max_concurrent_streams` | `set_max_concurrent_streams` |
| client | `initial_connection_window_size` | `set_initial_connection_window_size` |
| client | `initial_stream_window_size` | `set_initial_stream_window_size` |
| client | `closing_timeout` | `set_closing_timeout` |
| client | `log_level` | `set_log_level` |
| client | `default_certificate_authority_file` | `set_default_certificate_authority_file` |
| client | `configure_transport` | `apply_transport_config` |
| client | `on_stream_start` | `set_start_handler` |
| client | `on_stream_chunk` | `set_chunk_handler` |
| client | `on_stream_end` | `set_end_handler` |
| client | `on_stream_error` | `set_error_handler` |
| client | `stream_to` | `start_inbox_stream` |
| client | `cancel_stream_handle` | `stop_stream_handle` |
| client | `await_stream` | `run_until_stream_ends` |
| client | `cancel_stream` | `stop_stream` |
| recorder | `request_transformer` | `set_request_transformer` |
| recorder | `response_transformer` | `set_response_transformer` |
| recorder | `transform_response` | `apply_response_transformer` |
| recording | `decode_recording_file` | `parse_recording_file` |
| matching | `request_key` | `get_request_key` |

- Use the handle returned directly by `start_stream` and the request ID returned directly by `start_inbox_stream`. Drop the synchronous `Ok` match. Handle failures in the error callback or the inbox's `StreamError` message.
- Pass the recorded request first to `get_request_key`. To pass a key function to the recorder, capture the first argument with `_` and supply the settings by label.
- Match `InvalidUtf8` when decoding a binary response. Handle `RecordingFailed` when matching transport errors. Its cause distinguishes an ambiguous match from failures to load or save files.
- Match `RecorderError` and `StorageError` directly. For a log message use `format_recorder_error` or `format_storage_error`. The JSON parser returns `gleam/json.DecodeError`, which you can render with `format_json_error`.

## Documentation

- [dream_http_client hexdocs](https://hexdocs.pm/dream_http_client) -- v7.0.0
- [README](https://github.com/TrustBound/dream_http_client/tree/main)
- [Handling errors, timeouts and retries](https://github.com/TrustBound/dream_http_client/blob/main/docs/guides/errors.md#the-shared-error-type)
- [CHANGELOG](https://github.com/TrustBound/dream_http_client/blob/main/CHANGELOG.md)

## Community

- [Discussions](https://github.com/TrustBound/dream/discussions)
- [Report Issues](https://github.com/TrustBound/dream_http_client/issues)
- [Contributing Guide](https://github.com/TrustBound/dream_http_client/blob/main/CONTRIBUTING.md)
