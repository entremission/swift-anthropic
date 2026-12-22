# Using Amazon Bedrock

**With a Bedrock API key, no code has to be built.** Give the client Bedrock's address, the key and a Bedrock model ID. Signing requests with AWS credentials (IAM roles, access keys) isn't built in; see [below](#signing-with-aws-credentials).

What was checked on 2026-12-22, with a Bedrock API key in `us-east-1`, on macOS:

- **`bedrock-runtime`** with `global.anthropic.claude-haiku-5-5`: `create`, `stream`, two parallel tool calls with their results sent back, and summarized thinking followed by a tool call and the next turn.
- **`bedrock-mantle`** with `anthropic.claude-haiku-4-5`: `create`, `stream`, the tool calls and `countTokens`. Thinking was checked with `anthropic.claude-sonnet-5`, because Haiku 4.5 rejects adaptive thinking.
- Errors on both: a wrong key, and a model that doesn't exist.
- Not checked: signing with AWS credentials.
- The rest comes from the documentation of [Anthropic](https://platform.claude.com/docs/en/build-with-claude/claude-in-amazon-bedrock) and [AWS](https://docs.aws.amazon.com/bedrock/latest/userguide/inference-messages-api.html), and from the Anthropic Python SDK 2.24.0.

## With an API key

1. In the AWS console, get access to the model and generate a [Bedrock API key](https://docs.aws.amazon.com/bedrock/latest/userguide/api-keys.html), or [create one with the AWS CLI](#creating-a-key-with-the-aws-cli).
2. Put the key in `AWS_BEARER_TOKEN_BEDROCK`, the name AWS uses. This package doesn't read that variable itself.
3. Create the client:

```swift
import Anthropic
import Foundation

let environment = ProcessInfo.processInfo.environment
let region = environment["AWS_REGION"] ?? "us-east-1"
let client = try AnthropicClient(
    apiKey: environment["AWS_BEARER_TOKEN_BEDROCK"] ?? "",
    baseURL: URL(string: "https://bedrock-runtime.\(region).amazonaws.com/anthropic"))

let params = MessageCreateParams(
    model: "global.anthropic.claude-haiku-5-5", messages: [.user(text: "Hello, Claude")], maxTokens: 100)
print(try await client.messages.create(params).text)
```

`?? ""` makes a missing key an error. With nil, the client would use `ANTHROPIC_API_KEY` and send your Anthropic key to AWS.

Streaming, tools and thinking use the same calls as in [EXAMPLES.md](EXAMPLES.md).

## Creating a key with the AWS CLI

A long-term Bedrock API key belongs to an IAM user. Give that user only what inference needs, so that a leaked key can't manage anything.

```sh
aws iam create-user --user-name bedrock-inference

cat > bedrock-inference.json <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "Runtime",
      "Effect": "Allow",
      "Action": [
        "bedrock:CallWithBearerToken",
        "bedrock:InvokeModel",
        "bedrock:InvokeModelWithResponseStream"
      ],
      "Resource": "*"
    },
    {
      "Sid": "Mantle",
      "Effect": "Allow",
      "Action": [
        "bedrock-mantle:CallWithBearerToken",
        "bedrock-mantle:CreateInference",
        "bedrock-mantle:CountTokens",
        "bedrock-mantle:Get*",
        "bedrock-mantle:List*"
      ],
      "Resource": "*"
    }
  ]
}
EOF
aws iam put-user-policy --user-name bedrock-inference --policy-name bedrock-inference \
    --policy-document file://bedrock-inference.json

export AWS_BEARER_TOKEN_BEDROCK=$(aws iam create-service-specific-credential \
    --user-name bedrock-inference --service-name bedrock.amazonaws.com --credential-age-days 30 \
    --query ServiceSpecificCredential.ServiceCredentialSecret --output text)
```

- **This policy hasn't been run as written.** Its action names come from AWS's managed policies and from the error that a missing `bedrock-mantle:CountTokens` gave. The checks at the top of this file used a key whose user had AWS's managed policies. Do the [first check](#first-check) with a key made this way.
- Drop the statement for the endpoint you don't use. `Get*` and `List*` are for listing models.
- The last command puts the key in the variable without showing it. The key can't be read again later, so store it somewhere safe if another machine needs it.
- `--credential-age-days` makes the key expire. Without it, the key never does.
- The account must already have access to the model. The first use of an Anthropic model in an account can need Marketplace permissions that this policy leaves out, so make that first request as an administrator.

AWS's managed policies are quicker to attach, with `aws iam attach-user-policy`, and wider:

| Policy | Allows |
|---|---|
| `AmazonBedrockMantleInferenceAccess` | Inference on `bedrock-mantle`, but not `CountTokens` |
| `AmazonBedrockLimitedAccess` | Inference on both endpoints, and creating or deleting guardrails, custom models and jobs. Not `CountTokens` on `bedrock-mantle` |
| `AmazonBedrockMantleFullAccess`, `AmazonBedrockFullAccess` | Everything in the service. `CountTokens` worked with `AmazonBedrockMantleFullAccess` |

To revoke a key, or to remove the user:

```sh
aws iam list-service-specific-credentials --user-name bedrock-inference
aws iam delete-service-specific-credential --user-name bedrock-inference \
    --service-specific-credential-id THE_ID_FROM_THE_LIST
aws iam delete-user-policy --user-name bedrock-inference --policy-name bedrock-inference
aws iam delete-user --user-name bedrock-inference
```

## Which endpoint

| | `bedrock-mantle` | `bedrock-runtime` |
|---|---|---|
| Base URL | `https://bedrock-mantle.{region}.api.aws/anthropic` | `https://bedrock-runtime.{region}.amazonaws.com/anthropic` |
| Model ID | `anthropic.claude-haiku-4-5` | With a routing prefix: `global.anthropic.claude-haiku-5-5` |
| `messages.create`, `messages.stream` | Yes | Yes |
| `messages.countTokens` | Yes, with the `bedrock-mantle:CountTokens` permission | No: it throws `AnthropicError.decoding` |
| Newest models | Not all. In December 2026 it had no Haiku 5.5 and no Opus 5.6 | More of them, including Haiku 5.5 |
| Request ID of an error | `error.requestID` | `error.headers["x-amzn-requestid"]` |
| Request ID of a stream | `stream.requestID` | None: `stream.requestID` is nil |
| A wrong key | 401, `.authentication` | 403, `.permissionDenied` |
| An unknown model | 404, `.notFound` | 400, `.badRequest` |

To see which models `bedrock-mantle` offers, list them. The list is outside the `/anthropic` path, so it needs a client of its own:

```swift
let mantle = try AnthropicClient(
    apiKey: environment["AWS_BEARER_TOKEN_BEDROCK"] ?? "",
    baseURL: URL(string: "https://bedrock-mantle.\(region).api.aws"))
let models: JSONValue = try await mantle.send("GET", "/v1/models")
```

Anthropic's page for the Messages API on Bedrock describes `bedrock-mantle`. AWS recommends `bedrock-runtime` for new applications. Choose by the model you need, and by whether you count tokens.

`bedrock-runtime` also has the older `InvokeModel` paths (`/model/{id}/invoke`). This package doesn't support them, and doesn't need them.

## Differences to plan for

- **Model names:** the constants, such as `.claudeHaiku5_5`, are the names of Anthropic's own API. Pass Bedrock's as strings.
- **Not available on `bedrock-mantle`:** images and documents by URL or file ID, server tools such as web search and code execution, and the models, files and batches endpoints. Send images as base64.
- **API version:** the client sends `anthropic-version: 2026-10-21`. Anthropic says that models numbered 4.6 or lower on `bedrock-runtime` don't support it. For those, try `headers: ["anthropic-version": "2023-06-01"]`, the value in AWS's examples. This is untested here.
- **Expiring keys:** a short-term key lasts at most 12 hours, and a client's key can't be changed. Create a new client with the new key; clients are cheap and share connections.
- **Stream request IDs:** on `bedrock-runtime`, `stream.requestID` is nil, because it reads the header that Anthropic's own API sends.
- **Thinking:** models differ. Haiku 4.5 answers `thinking: adaptive` with a 400.

## Token counting is optional

Nothing else in the client depends on `countTokens`, so a harness can work without it. Where it isn't available, only that call fails:

- On `bedrock-runtime` it throws `AnthropicError.decoding`.
- On `bedrock-mantle`, a key without `bedrock-mantle:CountTokens` gets a 403: `AnthropicError.status` with the kind `.permissionDenied`.

Treat both as "not available here", and stop calling it:

```swift
/// Returns nil where the endpoint or the key doesn't allow counting.
func inputTokens(_ params: MessageCountTokensParams) async throws -> Int? {
    do {
        return try await client.messages.countTokens(params).inputTokens
    } catch AnthropicError.status(let error) where error.kind == .permissionDenied {
        return nil
    } catch AnthropicError.decoding {
        return nil
    }
}
```

Without it, use the `usage` of each reply. Its `inputTokens`, `cacheCreationInputTokens` and `cacheReadInputTokens` add up to the size of the request that was just sent, which is enough to follow a conversation as it grows. What is lost is the size of a request before it is sent.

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

With your own key, confirm each of these on the endpoint and model you chose:

1. `create` returns text.
2. `stream` delivers text in pieces and ends with `.messageStop`.
3. A tool call works, with its result sent back.
4. Thinking with `display: .summarized` has text, and the next turn accepts it.
5. `countTokens` works, on `bedrock-mantle`.
6. A wrong key gives `AnthropicError.status`.
