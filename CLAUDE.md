# CLAUDE.md

Unofficial Swift client for the Anthropic API, ported from the Anthropic Python SDK. `PORTING.md` has the status, research on the Python SDK, decisions and next steps. Read it before starting new work, and update it when any of those change. `EXAMPLES.md` documents every public interface: update it with the API, and compile and run what you change. `MACOS-VERIFICATION.md` is for checking on a Mac, and `BEDROCK.md` for Amazon Bedrock.

## Commands

```sh
swift build
swift test
swift test --filter ClientTests
swift test --sanitize=thread --scratch-path /tmp/tsan    # after changing concurrent code
swift format --in-place --recursive Package.swift Sources Tests Examples
swift format lint --strict --recursive Package.swift Sources Tests Examples
python3 Scripts/generate_types.py ../anthropic-sdk-python/scripts/mock-spec.json.gz    # then format
(cd Examples/Chat && swift build)
```

`swift test` prints an XCTest summary of 0 tests first. The real result is the later "Test run with N tests" line. After a failed build, `--skip-build` runs the old binary.

## Rules

- Support Linux and Apple platforms (macOS 26, iOS 26). The first and main use is a macOS app; iOS comes second. Only claim that a platform was tested if it was.
- No package dependencies.
- Keep the client lightweight, and no more ambitious than the Python SDK. It is used in harnesses; it is not one. There is no loop that runs tools.
- Never edit `Sources/Anthropic/Generated/`. Change `Scripts/generate_types.py` and run it.
- Keep the tools version at 6.2, the lowest that has the 26 platforms.
- Format and lint with the toolchain's `swift format`; settings are in `.swift-format`.
- Tests use Swift Testing and never call the real API.
- For live testing by hand, use the current Haiku model (`claude-haiku-5-5` as of December 2026) with a low `max_tokens` to keep costs down. Use another model only when the test needs it.
- Never commit API keys. Pass them only as environment variables.

## Layout

| File in `Sources/Anthropic` | Contents |
|---|---|
| `AnthropicClient.swift` | Configuration, request building, retry loop |
| `Messages.swift` | `messages.create`, `stream` and `countTokens` |
| `MessageStream.swift` | Stream events, and putting the message together |
| `MessageHelpers.swift` | Conveniences for text, tool calls and conversations |
| `PartialJSON.swift` | Reads JSON that is still arriving |
| `Generated/` | Types from the OpenAPI spec |
| `Coding.swift` | Coding helpers that the generated types use |
| `HTTP.swift` | `HTTPTransport` and its request, response and header types |
| `URLSessionTransport.swift` | Default transport |
| `ServerSentEvents.swift` | SSE decoder and `EventStream` |
| `RetryPolicy.swift` | Which failures to retry, and the delay |
| `Errors.swift` | `AnthropicError`, `APIStatusError` |
| `JSONValue.swift` | Untyped JSON, and the encoder and decoder settings |

In `Tests/AnthropicTests`, `Support.swift` has `MockTransport` for client tests and `LocalServer`, a socket server for testing the real transport. `Fixtures/` holds SSE transcripts copied unchanged from the Python SDK; don't edit or format them.

## Things to know

- `URLSession.bytes(for:)` doesn't exist on Linux, so the transport uses a delegate. Files that use `URLSession` need `#if canImport(FoundationNetworking)`.
- All `URLSessionTransport`s share one `URLSession` that is never invalidated. On Linux, tearing down a session that made HTTPS requests crashes the process. Plain HTTP doesn't show it, so the tests can't catch it.
- `URLSession` on Linux drops the body when it follows a redirect, so the transport follows same-origin redirects itself.
- On Linux the thread sanitizer reports false races for `Mutex` from `Synchronization`, even in a minimal correct program. To check, replace it with an `NSLock` wrapper in a temporary copy: that reported none in December 2026.
- On macOS the thread sanitizer reports nothing for this code, so treat a report there as real.
- In the Linux container, `/work` is shared with Dylan's Mac. Use `--scratch-path` when both use that folder, because `.build` holds Linux output.
- To test on Linux from a Mac: `docker run --rm -v "$PWD":/src:ro -w /src swift:6.4 swift test --scratch-path /tmp/build`.
- A suite's `.timeLimit` takes precedence over a longer one on its test.
- A sandboxed macOS app without the `com.apple.security.network.client` entitlement gets `AnthropicError.connection`, saying that the hostname could not be found.
- `FoundationNetworking` types stay out of the public API.
- Retries, authentication and error mapping belong in the client, not in a transport.
- A cancelled `AsyncThrowingStream` ends as if it were complete. Call `Task.checkCancellation()` after reading one, or cut-off data passes for whole data.
- JSON is encoded with sorted keys so that identical requests have identical bytes, which prompt caching needs.
- Only required fields can make decoding fail. A malformed optional field becomes nil and keeps its raw value in `additionalFields`.
- In generated enums, no case is called `none`: `toolChoice: .none` would mean nil. The generator stops if one appears.
- Haiku 5.5 rejects `thinking: enabled`; use `adaptive`. Thinking text is empty unless `display` is `summarized`.
- Thinking blocks are bound to the conversation. Sending one back after changing `system`, `tools` or earlier messages gives a 400, in `countTokens` too. Changing `max_tokens` or `thinking` is fine. Models may think even without a `thinking` parameter. Checked live on Haiku 5.5 in December 2026.
- A tool call cut off by `max_tokens` gets no `content_block_stop`. Its input is read as partial JSON at `message_stop`.
- The API key is sent as `Authorization: Bearer`, as in Python SDK 2.24.0, not as `x-api-key`.
- The Python SDK's code is the reference for behaviour. Check it rather than relying on memory. Intended differences are listed in `PORTING.md`.
