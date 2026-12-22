# swift-anthropic: porting notes

Working notes for a Swift port of the Anthropic Python SDK. Last updated 2026-12-21.

**To resume:** read this file, then start at [Next steps](#next-steps).

How far to trust each statement:

- **[V]** checked directly in the code or by running something.
- **[R]** reported by a sub-agent that read the Python SDK, not rechecked. Confirm in the source before building on it.
- **[P]** a proposal, not yet agreed with Dylan.

## Status

- The Messages API is typed: `create`, `stream` and `countTokens`, with 287 types generated from the spec. **[V]**
- 53 tests pass on macOS, in the iOS simulator and on Linux, one slow test is skipped by default, and the thread sanitizer finds no real races (`CLAUDE.md` explains the false ones). They include the Python SDK's streaming expectations. **[V]**
- Checked by hand against the real API on 2026-12-21 with `claude-haiku-5-5`: chat over several turns, streaming, summarized thinking, parallel tool calls, a tool call after thinking in the same reply, token counting and errors. **[V]**
- `Examples/Chat` is a terminal chat that uses all of it.
- Verified on 2026-12-21 with macOS 27.3, Xcode 27.3 and Swift 6.4.4 on Apple silicon: **[V]**
  - macOS: debug and release builds without warnings, 10 repeated test runs, the thread sanitizer without reports, and 75 seconds of silence.
  - Live with `claude-haiku-5-5`: `Examples/Chat`, a wrong key, 20 short-lived clients, 10 streams at once and cancellation.
  - Live in a SwiftUI app with the App Sandbox, the hardened runtime and main-actor default isolation: streaming into a view model, stopping, and sending again.
  - iOS: a device build, and the tests in the iOS 27.3 simulator. No live requests.
  - No library code had to change. One test did: its suite's time limit was too short for it.
  - Not covered: physical iOS devices, and macOS 26 and iOS 26, the minimum versions.

## Decisions

1. Support Linux and Apple platforms. The first and main use is a macOS app, and iOS comes second.
2. Minimum macOS 26 and iOS 26. That needs tools version 6.2; 6.1 doesn't have them. **[V]**
3. Networking sits behind a protocol, `HTTPTransport`.
4. No dependencies if it can be helped.
5. Apache License 2.0. Dylan asked for MIT or Apache style; Apache matches the Python SDK, parts of which are ported or copied here.
6. The project will probably be published. It is hosted at `github.com/entremission/swift-anthropic`.
7. Format and lint with the toolchain's `swift format`.
8. The client stays lightweight, and no more ambitious than the Python SDK. Harnesses are separate projects, so there is no loop that runs tools.
9. Decoding fails only when something essential is missing.
10. Request fields have no separate null state. `nil` omits a field, and `additionalFields` can send a null.
11. Types are generated and committed. The generator is Python, needed only for development.

## Environment [V]

The Linux container where the port was written:

| Item | Value |
|---|---|
| Swift package | `/work/swift-anthropic` |
| Limit on one command | about 30 s; run long jobs in parts |
| Python SDK checkout | `/work/anthropic-sdk-python` |
| Python SDK version | 2.24.0, commit `2cadad6b`, branch `main` |
| Python SDK source | https://github.com/anthropics/anthropic-sdk-python |
| Python SDK license | Apache 2.0 since version 2.0.0, MIT before that |
| OS | Debian 13, aarch64 |
| Swift | 6.4.4 |
| Python | 3.13.5 (`uv` is not on the path) |
| Node | `node` and `npx` are present; `docker` is not |

## Package

`CLAUDE.md` has the layout and commands. Library product and target: `Anthropic`. Test target: `AnthropicTests`.

Both targets enable the upcoming features `NonisolatedNonsendingByDefault` and `InferIsolatedConformances`.

## Networking on Linux

Tested on this server with Swift 6.4.4: **[V]**

- `URLSession.bytes(for:)` **does not exist** on Linux. It fails to compile.
- `URLSessionDataDelegate` **does stream incrementally**. Four server-sent events written 0.5 s apart arrived 0.5 s apart, without buffering.
- `URLSession` on Linux needs a conditional import:

```swift
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
```

`URLSessionTransport` is therefore delegate-based on every platform. Tests cover incremental delivery, cancellation before and during a response, leaving a stream early, timeouts, refused connections and redirects. **[V]**

Not covered: backpressure (received data is buffered without a limit), HTTP/2, proxies, and a separate connect timeout. AsyncHTTPClient in a separate target is the fallback if `URLSession` proves inadequate.

### Intended differences from the Python SDK

- Redirects to another origin are not followed. Those within the origin are, by the transport itself.
- An event cut off by the end of a stream is dropped, as the SSE specification says. The fixtures lack a final blank line, so tests add one.
- An `error` event in a stream gets its error kind from the API's error type. Python uses the HTTP status, which is 200. **[R]**
- There is no separate connect timeout; the timeout is the longest wait without data.
- `ANTHROPIC_PROFILE`, workload identity and on-disk profiles are not supported.
- The `X-Stainless-*` headers are not sent.
- The lower token limits for Bedrock and Vertex model names are left out of the check on long non-streaming requests.
- Tool input is parsed when its block ends, not on every piece, which would take quadratic time.
- A stream that ends without `message_stop` throws.
- Stream events carry the new piece, not a snapshot of the block so far.

## Python SDK overview

- `src/` has 3,727 `.py` files **[V]** and about 252,000 lines. **[R]**
- `types/` (91,320 lines) and `resources/` (119,488 lines) are mostly generated by Stainless. `lib/` (21,718 lines) is mostly handwritten. **[R]**
- Generated files carry no marker. Generator commits have a `Stainless-Generated-From` trailer. **[R]**

Key files, under `src/anthropic/`: **[R]**

| File | Contents |
|---|---|
| `_client.py` | Public clients, authentication headers |
| `_base_client.py` | Request building, retries, timeouts |
| `_constants.py` | Defaults |
| `_error_classes.py` | Status and error code to exception class |
| `_streaming.py` | SSE decoder (`SSEDecoder`, line 340) |
| `lib/streaming/_messages.py` | Message accumulation (`accumulate_event`, line 484) |
| `_models.py` | Lenient decoding (`construct_type`, line 707) |
| `resources/messages/messages.py` | `Messages.create` (line 1266) |
| `pagination.py` | Page types |

### OpenAPI spec

`scripts/mock-spec.json.gz` in the Python checkout is the source for generating Swift types.

- OpenAPI 3.1.0, 329 paths, 2,846 schemas. **[V]**
- It has no security schemes. **[V]**
- `POST /v1/messages` declares only a JSON 200 response, not the stream. A `MessageStreamEvent` schema does exist. **[V]**
- Beta operations appear as separate `?beta=true` paths **[V]**, but the Python SDK sends the same URL as stable. **[R]**
- `Message`, `CreateMessageParams` and `MessageStreamEvent` together reach 245 schemas; the beta equivalents reach 334. **[R]**
- It includes discriminator mappings and `x-stainless-*` naming hints. **[R]**
- Unknown: where the spec is published, and whether this copy matches the live API.

### Client defaults

| Setting | Value | |
|---|---|---|
| Base URL | `https://api.anthropic.com`, or `ANTHROPIC_BASE_URL` | **[R]** |
| API key header | `Authorization: Bearer <key>`, **not** `x-api-key` | **[V]** |
| `anthropic-version` | `2026-10-21` | **[V]** |
| Timeout | 600 s, with 5 s to connect | **[V]** |
| Stream idle timeout | 300 s | **[V]** |
| Maximum retries | 2 | **[V]** |

Credential order, first match wins: **[R]**

1. Explicit argument. More than one is an error.
2. `ANTHROPIC_API_KEY`, then `ANTHROPIC_AUTH_TOKEN`
3. `ANTHROPIC_PROFILE`
4. Workload identity variables
5. The active on-disk profile in `~/.config/anthropic`

Other headers: `User-Agent`, `X-Stainless-*` platform headers, `x-stainless-retry-count`, `x-stainless-timeout`. Header precedence is client defaults, then custom client headers, then per-call headers. **[R]**

### Retries

- Backoff starts at 0.5 s and is capped at 8 s. **[V]**
- The wait is `min(0.5 * 2^n, 8)` s, multiplied by a random factor from 0.75 to 1.0. **[R]**
- `x-should-retry: true` or `false` decides first. Otherwise retry 408, 409, 429, every status >= 500, connection errors and timeouts. **[R]**
- `retry-after-ms`, then `retry-after` (seconds or a date), replaces the calculated wait. **[R]**
- Idempotency keys are generated, but the header name is never set in the code found, so none appears to be sent. **[R]**

### Non-streaming limit [R]

With default timeouts, a non-streaming call raises an error when `3600 * max_tokens / 128000 > 600`, which is above about 21,333 tokens. Some older models have a limit of 8,192.

### Errors [R]

Lookup order: status plus `error.details.error_code`, then status, then `InternalServerError` for >= 500, then `APIStatusError`. There are 192 code-specific classes and these status classes:

| Status | Class | Status | Class |
|---|---|---|---|
| 400 | `BadRequestError` | 422 | `UnprocessableEntityError` |
| 401 | `AuthenticationError` | 429 | `RateLimitError` |
| 402 | `PaymentRequiredError` | 431 | `RequestHeaderFieldsTooLargeError` |
| 403 | `PermissionDeniedError` | 499 | `ClientClosedRequestError` |
| 404 | `NotFoundError` | 501 | `HTTPNotImplementedError` |
| 408 | `RequestTimeoutError` | 503 | `ServiceUnavailableError` |
| 409 | `ConflictError` | 504 | `GatewayTimeoutError` |
| 412 | `PreconditionFailedError` | 529 | `OverloadedError` |
| 413 | `ContentTooLargeError` | | |

- Transport failures are `APIConnectionError` or `APITimeoutError`.
- Status errors expose `request_id`, `type`, `error_code`, `details` and `body`.

### Streaming [R]

- Events: `message_start`, `message_delta`, `message_stop`, `content_block_start`, `content_block_delta`, `content_block_stop`.
- Deltas: `text_delta`, `input_json_delta`, `citations_delta`, `thinking_delta`, `signature_delta`. Beta adds `compaction_delta`.
- `ping` events and events without a name are skipped. An `error` event raises.
- Split the byte stream on blank lines **before** decoding UTF-8.
- Text, thinking and citations append. A signature replaces.
- Usage in `message_delta` is cumulative and overwrites. Optional counts that are absent keep their `message_start` values.
- Tool input JSON is buffered per block and re-parsed in partial mode on every delta. Invalid JSON raises an error.

### Types [R]

- Response decoding is lenient: a missing or wrongly typed field does not raise by default.
- Unknown fields are kept, and unknown enum values pass through as strings.
- Requests distinguish an omitted key from an explicit `null`.
- About 473 stable response models and 269 stable request types; 1,176 and 624 for beta.

### Endpoints [R]

There are 488: 139 stable and 349 beta. Only GET, POST and DELETE are used; updates are POST.

- **Stable:** `messages`, `messages.batches`, `models`, `files`, `skills`, `user_profiles`, `organization` (the largest group by far).
- **Beta adds:** `agents`, `environments`, `sessions`, `deployments`, `deployment_runs`, `vaults`, `memory_stores`, `dreams`, `tunnels`, `compliance`, `webhooks`, `bedrock`.
- Beta features are requested through the `anthropic-beta` header.

Messages endpoints:

| Method | Request |
|---|---|
| `create`, `stream`, `parse` | `POST /v1/messages` |
| `count_tokens` | `POST /v1/messages/count_tokens` |
| `batches.create`, `batches.list` | `POST`, `GET /v1/messages/batches` |
| `batches.retrieve`, `batches.delete` | `GET`, `DELETE /v1/messages/batches/{id}` |
| `batches.cancel` | `POST /v1/messages/batches/{id}/cancel` |
| `batches.results` | `GET` the batch's `results_url`, returns JSONL |

### Handwritten helpers, for later [R]

| Python location | Role |
|---|---|
| `lib/tools/` | Tool runner (beta messages only), agent toolset, MCP, memory sync |
| `lib/credentials/` | Profiles, workload identity, token cache |
| `lib/middleware/` | Fallback to other models after a refusal |
| `lib/threads/`, `lib/sessions/`, `lib/environments/` | Server-held threads, managed-agent sessions, self-hosted worker |
| `lib/_parse/` | Structured output |
| `_tracing.py`, `lib/_tracing/` | OpenTelemetry |
| `_cloud_clients/` | Bedrock, AWS, Vertex, Google Cloud, Foundry |

## Test resources

In the Python checkout:

- `tests/lib/streaming/fixtures/*.txt`: 17 SSE transcripts **[V]**. Expected results are Python assertions and need rewriting. **[R]**
- `tests/fixtures/fable-fallback/`: 3 `.sse` files. **[R]**
- `scripts/mock`: runs the Steady mock server on `127.0.0.1:4010` from the spec. It installs `@stdy/cli` with `npm ci`, so it needs `npm` and network access. **[V]** by reading; it has not been run here.

## Next steps

1. Run on a physical iPhone or iPad, and on macOS 26 and iOS 26.
2. Decide whether to build request signing for Amazon Bedrock. With an API key, `BEDROCK.md` was checked on both endpoints on 2026-12-22.
3. Add continuous integration, on macOS and Linux.
4. Add typed `models`, `batches` and `files` if a harness needs them. The generator's `ROOTS` decides which types exist.

Later, only if needed: beta endpoints, structured output, credential profiles, and cloud clients as separate targets. For live checks, ask Dylan for a key.

## Open questions for Dylan

- Will the GitHub repository be public? If so, the README should give its URL for installation.
- Is the name `swift-anthropic` final?
