# dream_http_client 6.0.1 Release Notes

**Release Date:** 2026-12-01

A patch release with one fix: a stream fails at once when the process of its connection stops. The public API does not change.

## Key Highlights

- **Streams fail at once when their connection process stops**: `stream_yielder` and the `on_stream_chunk` callbacks get `ProcessDown`, the error `send` already returns, in place of a wait for the timeout

## What's New

Nothing new in the API. This release fixes how a stream ends; see Bug Fixes.

## Bug Fixes

### A stream fails at once when its connection process stops

`dream_http_client` uses [gun](https://github.com/ninenines/gun) for its connections. When the server or the network closes the socket of a connection, gun tells every stream on it, and the stream fails with `TransportFailure(RemoteClosed)`. That already worked.

A gun process can also stop without closing a socket first: it can crash, or something can stop it from outside. A process that stops this way sends no message of its own. Before this release, a stream read with `stream_yielder` or with the `on_stream_chunk` callbacks heard nothing. It waited until its request timeout, then failed with `TimedOut`. With a long timeout, that is a long wait for an answer that will never come.

Now each stream monitors the gun process of its connection, as gun's guide asks of every caller that reads gun's messages itself. When the process stops, the stream fails at once with `TransportFailure(ProcessDown(reason))`. That is the error `send` already returns for the same failure, so one `case` handles it for requests and streams alike. The [errors guide](https://github.com/TrustBound/dream_http_client/blob/main/docs/guides/errors.md) lists `ProcessDown` and what to do about it.

## Testing

784 tests, 0 failed, 100% line coverage (1321 of 1321 lines), in about 169 seconds (with the mock server and the edge server). Apple M1 Max, 10 cores, 64 GB, macOS 27.2.1, OTP 29, Gleam 1.19.2.

The new tests cover:
- A stream read with `stream_yielder` fails with `ProcessDown` when its connection process is killed mid-stream
- The same for a stream read with callbacks
- A stream that lasts longer than the connection idle timeout keeps its connection and finishes

## Upgrading

Update your dependencies:

```toml
[dependencies]
dream_http_client = ">= 6.0.1 and < 7.0.0"
```

Then run:

```bash
gleam deps update dream_http_client
```

### Migration Guide

No code changes. A stream whose connection process stops now ends with `ProcessDown` where it used to end with `TimedOut`, so code that handles `ProcessDown` for `send` now handles it for streams too.

## Documentation

- [dream_http_client hexdocs](https://hexdocs.pm/dream_http_client) -- v6.0.1
- [README](https://github.com/TrustBound/dream_http_client/tree/main)
- [Handling errors, timeouts and retries](https://github.com/TrustBound/dream_http_client/blob/main/docs/guides/errors.md)
- [Streaming a response](https://github.com/TrustBound/dream_http_client/blob/main/docs/guides/streaming.md)
- [CHANGELOG](https://github.com/TrustBound/dream_http_client/blob/main/CHANGELOG.md)

## Community

- [Full Documentation](https://github.com/TrustBound/dream_http_client/tree/main)
- [Discussions](https://github.com/TrustBound/dream/discussions)
- [Report Issues](https://github.com/TrustBound/dream_http_client/issues)
- [Contributing Guide](https://github.com/TrustBound/dream_http_client/blob/main/CONTRIBUTING.md)

**Full Changelog:** [CHANGELOG.md](https://github.com/TrustBound/dream_http_client/blob/main/CHANGELOG.md)
