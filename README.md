# swift-anthropic

An unofficial Swift client for the [Anthropic API](https://docs.anthropic.com), for macOS, iOS and Linux. It has no dependencies beyond Foundation.

> **Early development.** The Messages API works: chat, streaming, tool calling, thinking and token counting. Other endpoints have no typed methods yet. The API of this package may still change.

This project is not affiliated with or endorsed by Anthropic.

## In production

Quiver, an upcoming application by Entremission Inc., uses this client in production. That is a good indication that the client can power a harness tool as it is.

## Requirements

- Swift 6.2 or later
- macOS 26, iOS 26 or Linux

Tested with Swift 6.4.4 on macOS 27.3, in the iOS 27.3 simulator and on Linux. It has not been run on an iPhone or iPad, or on macOS 26 or iOS 26.

A sandboxed macOS app needs the outgoing network entitlement, `com.apple.security.network.client` ("Outgoing Connections (Client)" in Xcode). Without it, requests fail with `AnthropicError.connection` and a misleading message that the hostname could not be found.

## Installation

Add the package to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/entremission/swift-anthropic.git", from: "0.1.0")
],
targets: [
    .target(
        name: "YourTarget",
        dependencies: [.product(name: "Anthropic", package: "swift-anthropic")]
    )
]
```

## Usage

[EXAMPLES.md](EXAMPLES.md) covers every public interface. For Amazon Bedrock, see [BEDROCK.md](BEDROCK.md).

Set `ANTHROPIC_API_KEY`, or pass `apiKey:` to the client. Don't ship an API key inside an app: anyone can extract it. Send requests through your own server instead.

```swift
import Anthropic

let client = try AnthropicClient()

let message = try await client.messages.create(
    MessageCreateParams(model: .claudeOpus5_6, messages: [.user(text: "Hello, Claude")], maxTokens: 1024))
print(message.text)
```

To continue a conversation, send all of it again. `MessageParam(message)` turns a reply into a message to send:

```swift
var params = MessageCreateParams(
    model: .claudeOpus5_6, messages: [.user(text: "Name a river.")], maxTokens: 1024, system: "Be brief.")
let reply = try await client.messages.create(params)

params.messages += [try MessageParam(reply), .user(text: "How long is it?")]
print(try await client.messages.create(params).text)
```

### Streaming

`messages.stream` takes the same parameters. Leaving the loop or cancelling the task closes the connection.

```swift
let stream = try await client.messages.stream(params)
for try await event in stream {
    switch event {
    case .text(_, let text): print(text, terminator: "")
    case .messageStop(let message): print("\nUsed \(message.usage.outputTokens) tokens")
    default: break
    }
}
```

If you only want the whole reply, call `stream.finalMessage()` instead of iterating. Long replies need streaming: `create` throws when `maxTokens` is above 21,333, unless you set a timeout.

### Thinking

Set `display` to `.summarized` to see the model's thinking. Without it, thinking blocks have a signature but no text.

```swift
params.thinking = .adaptive(.init(display: .summarized))
for try await event in try await client.messages.stream(params) {
    if case .thinking(_, let thinking) = event { print(thinking, terminator: "") }
}
```

A thinking block is signed for the conversation it came from. The API rejects it with a 400 error if the system prompt, the tools or the messages before it have changed since. If you change any of them partway through, remove the `.thinking` and `.redactedThinking` blocks from earlier replies first.

### Tools

Describe your tools, run the ones the model calls, and send back the results. Run them only when `stopReason` is `.toolUse`: a reply that was cut off can hold incomplete calls.

```swift
struct WeatherInput: Decodable { var city: String }

let schema: JSONValue = [
    "type": "object",
    "properties": ["city": ["type": "string"]],
    "required": ["city"],
]
params.tools = [
    .custom(Tool(name: "get_weather", inputSchema: try schema.decoded(), description: "Returns the weather in a city."))
]
params.messages = [.user(text: "Think about which is farther north, Oslo or Rome, then get the weather there.")]

var answer = try await client.messages.create(params)
while answer.stopReason == .toolUse {
    let results = answer.toolUses.map { toolUse -> ContentBlockParam in
        do {
            let input: WeatherInput = try toolUse.decodedInput()
            return .toolResult(id: toolUse.id, content: .string("Sunny in \(input.city)"))
        } catch {
            return .toolResult(id: toolUse.id, content: .string("\(error)"), isError: true)
        }
    }
    params.messages += [try MessageParam(answer), .user(blocks: results)]
    answer = try await client.messages.create(params)
}
print(answer.text)
```

[`Examples/Chat`](Examples/Chat) is a small terminal chat that combines all of this.

### Counting tokens

```swift
let count = try await client.messages.countTokens(
    MessageCountTokensParams(
        messages: params.messages, model: params.model, system: params.system, thinking: params.thinking,
        tools: params.tools))
print(count.inputTokens)
```

### New and untyped features

Values that this package doesn't know yet don't break it. New kinds of content arrive as `.unknown` with their JSON, and new fields are in `additionalFields`, which also sends fields that have no property here. `nil` leaves a field out; put `.null` in `additionalFields` to send a null.

For endpoints without a typed method, use `send` and `stream` on the client with `JSONValue` or your own `Codable` types:

```swift
let models: JSONValue = try await client.send("GET", "/v1/models")
print(models)
```

### Errors

```swift
do {
    print(try await client.messages.create(params).text)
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

Pull requests that add features are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for what to do before opening one.

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). Parts are based on the [Anthropic Python SDK](https://github.com/anthropics/anthropic-sdk-python), which uses the same license.
