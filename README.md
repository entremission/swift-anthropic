# swift-anthropic

An unofficial Swift client for the [Anthropic API](https://docs.anthropic.com), for macOS, iOS and Linux. It has no dependencies beyond Foundation.

> **Early development.** The client core works: requests, streaming, retries and errors. There are no typed models or `messages.create` method yet, so requests and responses are `JSONValue` or your own `Codable` types. The API will change.

This project is not affiliated with or endorsed by Anthropic.

## Requirements

- Swift 6.2 or later
- macOS 26, iOS 26 or Linux

Development happens on Linux with Swift 6.4. The package has not been built on an Apple platform yet.

## Installation

There is no release yet. Add a local checkout to your `Package.swift`:

```swift
dependencies: [
    .package(path: "../swift-anthropic")
],
targets: [
    .target(
        name: "YourTarget",
        dependencies: [.product(name: "Anthropic", package: "swift-anthropic")]
    )
]
```

## Usage

Set `ANTHROPIC_API_KEY`, or pass `apiKey:` to the client. Don't ship an API key inside an app: anyone can extract it. Send requests through your own server instead.

```swift
import Anthropic

let client = try AnthropicClient()

let body: JSONValue = [
    "model": "claude-opus-5-6",
    "max_tokens": 1024,
    "messages": [["role": "user", "content": "Hello, Claude"]],
]
let message: JSONValue = try await client.send("POST", "/v1/messages", body: body)
print(message)
```

### Streaming

Set `stream` in the body and call `stream`. Leaving the loop or cancelling the task closes the connection.

```swift
let body: JSONValue = [
    "model": "claude-opus-5-6",
    "max_tokens": 1024,
    "stream": true,
    "messages": [["role": "user", "content": "Hello, Claude"]],
]
let events = try await client.stream("POST", "/v1/messages", body: body, of: JSONValue.self)
for try await event in events {
    if let text = event["delta"]?["text"]?.stringValue { print(text, terminator: "") }
}
```

### Errors

```swift
do {
    let models: JSONValue = try await client.send("GET", "/v1/models")
    print(models)
} catch AnthropicError.status(let error) where error.kind == .rateLimit {
    print("Rate limited. Request ID: \(error.requestID ?? "none")")
}
```

Connection errors, timeouts, and statuses 408, 409, 429 and 5xx are retried twice by default. Change this with `maxRetries`. A failure partway through a stream is not retried.

### Options

Client settings are arguments of `AnthropicClient.init`. `RequestOptions` overrides them for one request, and adds beta features and query items:

```swift
let options = AnthropicClient.RequestOptions(betas: ["some-beta"], timeout: .seconds(30), maxRetries: 0)
```

`ANTHROPIC_BASE_URL` changes the API's address. To use another HTTP library, implement `HTTPTransport` and pass it as `transport:`.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). Parts are based on the [Anthropic Python SDK](https://github.com/anthropics/anthropic-sdk-python), which uses the same license.
