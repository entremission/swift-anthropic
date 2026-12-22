# Changelog

## Unreleased

- `AnthropicClient`, with `send` for JSON responses and `stream` for server-sent events.
- Retries with backoff, honouring `retry-after`, `retry-after-ms` and `x-should-retry`.
- `AnthropicError` and `APIStatusError`.
- `HTTPTransport`, with a `URLSession` implementation for Linux and Apple platforms.
- `JSONValue` for untyped JSON.
