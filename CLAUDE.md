# CLAUDE.md

Unofficial Swift client for the Anthropic API, ported from the Anthropic Python SDK. `PORTING.md` has the status, research on the Python SDK, decisions and next steps. Read it before starting new work, and update it when any of those change.

## Commands

```sh
swift build
swift test
swift test --filter ClientTests
swift test --sanitize=thread --scratch-path /tmp/tsan    # after changing concurrent code
swift format --in-place --recursive Package.swift Sources Tests
swift format lint --strict --recursive Package.swift Sources Tests
```

`swift test` prints an XCTest summary of 0 tests first. The real result is the later "Test run with N tests" line. After a failed build, `--skip-build` runs the old binary.

## Rules

- Support Linux and Apple platforms (macOS 26, iOS 26). Work happens on Linux, so don't claim that Apple platforms were tested unless they were.
- No package dependencies.
- Keep the tools version at 6.2, the lowest that has the 26 platforms.
- Format and lint with the toolchain's `swift format`; settings are in `.swift-format`.
- Tests use Swift Testing and never call the real API.
- For live testing by hand, use the current Haiku model (`claude-haiku-5-5` as of December 2026) with a low `max_tokens` to keep costs down. Use another model only when the test needs it.
- Never commit API keys. Pass them only as environment variables.

## Layout

| File in `Sources/Anthropic` | Contents |
|---|---|
| `AnthropicClient.swift` | Configuration, request building, retry loop |
| `HTTP.swift` | `HTTPTransport` and its request, response and header types |
| `URLSessionTransport.swift` | Default transport |
| `ServerSentEvents.swift` | SSE decoder and `EventStream` |
| `RetryPolicy.swift` | Which failures to retry, and the delay |
| `Errors.swift` | `AnthropicError`, `APIStatusError` |
| `JSONValue.swift` | Untyped JSON, and the encoder and decoder settings |

In `Tests/AnthropicTests`, `Support.swift` has `MockTransport` for client tests and `LocalServer`, a socket server for testing the real transport. `Fixtures/` holds SSE transcripts copied unchanged from the Python SDK; don't edit or format them.

## Things to know

- `URLSession.bytes(for:)` doesn't exist on Linux, so the transport uses a delegate. Files that use `URLSession` need `#if canImport(FoundationNetworking)`.
- `FoundationNetworking` types stay out of the public API.
- Retries, authentication and error mapping belong in the client, not in a transport.
- A cancelled `AsyncThrowingStream` ends as if it were complete. Call `Task.checkCancellation()` after reading one, or cut-off data passes for whole data.
- JSON is encoded with sorted keys so that identical requests have identical bytes, which prompt caching needs.
- The API key is sent as `Authorization: Bearer`, as in Python SDK 2.24.0, not as `x-api-key`.
- The Python SDK's code is the reference for behaviour. Check it rather than relying on memory. Intended differences are listed in `PORTING.md`.
