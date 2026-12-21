# dream_http_client 4.1.0 Release Notes

**Release Date:** January 28, 2026

dream_http_client 4.1.0 makes recording fixtures safer by writing them atomically, so readers never observe partial files during capture.

## Key Highlights

- **Atomic fixture writes**: recordings are written to a temp file and renamed into place.
- **Safer concurrent reads**: readers only see complete JSON files.
- **Test coverage**: storage tests verify atomic behavior and cleanup.

## Changes

### Atomic Recording Writes

Recording fixtures are now written atomically:

- Write content to a temporary file
- Rename into place once complete

This prevents consumers from reading partially-written recordings during capture.

## What's New

The recorder replaces a file only after the new contents are ready.

## Testing

The storage tests cover atomic writes and cleanup of temporary files.

## Upgrading

Update your dependency:

```toml
[dependencies]
dream_http_client = ">= 4.1.0 and < 5.0.0"
```

## Documentation

[API documentation for 4.1.0](https://hexdocs.pm/dream_http_client/4.1.0/)

## Community

[Report a reproducible issue](https://github.com/TrustBound/dream_http_client/issues) with the client and OTP versions.
