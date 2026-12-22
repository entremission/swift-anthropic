# Using Amazon Bedrock

**With a Bedrock API key, no code has to be built.** Give the client Bedrock's address, the key and a Bedrock model ID. Signing requests with AWS credentials (IAM roles, access keys) isn't built in; see [below](#signing-with-aws-credentials).

What was checked, in December 2026:

- Both endpoints received this package's requests and answered a made-up key with an authentication error, which the client decoded.
- **No request has succeeded on Bedrock yet**, because no AWS account was available. Do the [first check](#first-check) before relying on it.
- The rest comes from the documentation of [Anthropic](https://platform.claude.com/docs/en/build-with-claude/claude-in-amazon-bedrock) and [AWS](https://docs.aws.amazon.com/bedrock/latest/userguide/inference-messages-api.html), and from the Anthropic Python SDK 2.24.0.

## With an API key

1. In the AWS console, get access to the model and generate a [Bedrock API key](https://docs.aws.amazon.com/bedrock/latest/userguide/api-keys.html). For `bedrock-mantle`, its IAM identity needs `bedrock-mantle:CallWithBearerToken` and `bedrock-mantle:CreateInference`.
2. Put the key in `AWS_BEARER_TOKEN_BEDROCK`, the name AWS uses. This package doesn't read that variable itself.
3. Create the client:

```swift
import Anthropic
import Foundation

let environment = ProcessInfo.processInfo.environment
let region = environment["AWS_REGION"] ?? "us-east-1"
let client = try AnthropicClient(
    apiKey: environment["AWS_BEARER_TOKEN_BEDROCK"] ?? "",
    baseURL: URL(string: "https://bedrock-mantle.\(region).api.aws/anthropic"))

let params = MessageCreateParams(
    model: "anthropic.claude-haiku-5-5", messages: [.user(text: "Hello, Claude")], maxTokens: 100)
print(try await client.messages.create(params).text)
```

`?? ""` makes a missing key an error. With nil, the client would use `ANTHROPIC_API_KEY` and send your Anthropic key to AWS.

Streaming, tools and thinking use the same calls as in [EXAMPLES.md](EXAMPLES.md).

## Which endpoint

| | `bedrock-mantle` | `bedrock-runtime` |
|---|---|---|
| Base URL | `https://bedrock-mantle.{region}.api.aws/anthropic` | `https://bedrock-runtime.{region}.amazonaws.com/anthropic` |
| Model ID | `anthropic.claude-haiku-5-5` | With a routing prefix: `global.anthropic.claude-haiku-5-5` |
| `messages.create`, `messages.stream` | Yes | Yes |
| `messages.countTokens` | Yes | No: it throws `AnthropicError.decoding` |
| Newest models | Not all; Opus 5.6 isn't in Anthropic's list for it | More of them, including Opus 5.6 |
| Request ID of an error | `error.requestID` | `error.headers["x-amzn-requestid"]` |

Anthropic's page for the Messages API on Bedrock describes `bedrock-mantle`. AWS recommends `bedrock-runtime` for new applications. Choose by the model you need, and by whether you count tokens.

`bedrock-runtime` also has the older `InvokeModel` paths (`/model/{id}/invoke`). This package doesn't support them, and doesn't need them.

## Differences to plan for

- **Model names:** the constants, such as `.claudeHaiku5_5`, are the names of Anthropic's own API. Pass Bedrock's as strings.
- **Not available on `bedrock-mantle`:** images and documents by URL or file ID, server tools such as web search and code execution, and the models, files and batches endpoints. Send images as base64.
- **API version:** the client sends `anthropic-version: 2026-10-21`. Anthropic says that models numbered 4.6 or lower on `bedrock-runtime` don't support it. For those, try `headers: ["anthropic-version": "2023-06-01"]`, the value in AWS's examples. This is untested here.
- **Expiring keys:** a short-term key lasts at most 12 hours, and a client's key can't be changed. Create a new client with the new key; clients are cheap and share connections.
- **Stream request IDs:** `stream.requestID` can be nil, because it reads the header that Anthropic's own API sends.

## Signing with AWS credentials

AWS recommends temporary credentials over API keys. There are two ways to use them.

**Without building anything:** exchange the credentials for a short-term key with AWS's [token generator](https://pypi.org/project/aws-bedrock-token-generator/), and use it as above. This needs Python or another supported language beside your harness.

**In Swift:** write a transport that signs each request with AWS Signature Version 4. The client needs no change, because it calls the transport once per attempt, so retries get a new signature:

```swift
struct SigningTransport: HTTPTransport {
    let inner = URLSessionTransport()
    /// Returns the headers to add: `authorization`, `x-amz-date`, `x-amz-content-sha256` and,
    /// for temporary credentials, `x-amz-security-token`.
    let sign: @Sendable (HTTPRequest) async throws -> HTTPHeaders

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var request = request
        request.headers["authorization"] = nil
        request.headers.merge(try await sign(request))
        return try await inner.send(request)
    }
}
```

Pass it as `transport:`, with any placeholder as `apiKey`, such as `"unused"`.

What has to be built:

| Part | Details |
|---|---|
| Signature | [Signature Version 4](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_sigv-create-signed-request.html) for method, path, query, headers and the SHA-256 of the body |
| Service name | `bedrock-mantle` for that endpoint. The Python SDK uses `bedrock` for `bedrock-runtime`; confirm it for the `/anthropic` path |
| Signed headers | Only `host`, `content-type` and the `x-amz-` ones. `URLSession` adds others after signing |
| SHA-256 and HMAC | `CryptoKit` on Apple platforms. Linux has nothing built in: use `swift-crypto`, or a small implementation |
| Credentials | At least `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN`. Profiles, SSO and instance roles are much more work; an AWS SDK for Swift can provide them |
| Tests | AWS's published signature examples, and a request to each endpoint |

Because this package has no dependencies, signing belongs in a separate package or in your harness, unless it uses its own SHA-256. The signature is small. Finding and refreshing credentials is the larger part.

## First check

With a real key, confirm each of these on the endpoint you chose:

1. `create` returns text.
2. `stream` delivers text in pieces and ends with `.messageStop`.
3. A tool call works, with its result sent back.
4. Thinking with `display: .summarized` has text, and the next turn accepts it.
5. `countTokens` works, on `bedrock-mantle`.
6. A wrong key gives `AnthropicError.status`.

Then update the note at the top of this file.
