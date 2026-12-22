# Changelog

## Unreleased

- `messages.create`, `messages.stream` and `messages.countTokens`, with types for the whole Messages API.
- Helpers for tool calls, tool results and continuing a conversation.
- `JSONValue(partialJSON:)`, for reading tool input while it arrives.
- An example terminal chat.
- `AnthropicClient`, with `send` for JSON responses and `stream` for server-sent events.
- Retries with backoff, honouring `retry-after`, `retry-after-ms` and `x-should-retry`.
- `AnthropicError` and `APIStatusError`.
- `HTTPTransport`, with a `URLSession` implementation for Linux and Apple platforms.
- `JSONValue` for untyped JSON.
