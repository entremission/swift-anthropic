# Examples

How to call each public interface of the `Anthropic` library, for people building a harness on it. The [README](README.md) is the short introduction, and [`Examples/Chat`](Examples/Chat) is a complete program.

The examples share these two values. They use Haiku to keep costs low.

```swift
import Anthropic
import Foundation

let client = try AnthropicClient()
let params = MessageCreateParams(
    model: .claudeHaiku5_5, messages: [.user(text: "Name a river.")], maxTokens: 1024)
```

**Contents**

- [Client](#client): [creating one](#creating-a-client), [options for one request](#options-for-one-request)
- [Messages](#messages): [create](#create), [conversations](#conversations), [system prompt and caching](#system-prompt-and-caching), [images and documents](#images-and-documents), [token counting](#token-counting)
- [Streaming](#streaming): [every event](#every-event), [whole reply](#whole-reply), [stopping](#stopping)
- [Thinking and effort](#thinking-and-effort)
- [Tools](#tools): [defining](#defining-a-tool), [the loop](#the-loop), [tool choice](#tool-choice), [input while it arrives](#input-while-it-arrives), [server tools](#server-tools)
- [Structured output](#structured-output)
- [Replies](#replies): [content](#content), [stop reasons](#stop-reasons), [usage](#usage)
- [Errors and retries](#errors-and-retries)
- [JSONValue](#jsonvalue)
- [New API features](#new-api-features): [fields and values](#fields-and-values), [other endpoints](#other-endpoints)
- [Transports](#transports): [wrapping](#wrapping-the-default-transport), [testing](#testing-a-harness)

## Client

### Creating a client

`AnthropicClient` is a `Sendable` struct. Copies are cheap, all clients share their connections, and one client can serve many tasks at once.

```swift
var custom = try AnthropicClient(
    apiKey: "your-key",  // default: ANTHROPIC_API_KEY, then ANTHROPIC_AUTH_TOKEN
    baseURL: URL(string: "https://api.anthropic.com"),  // default: ANTHROPIC_BASE_URL, then this
    timeout: .seconds(120),  // longest silence; default: 10 minutes, or 5 for streams
    maxRetries: 4,  // default: 2
    headers: ["x-my-header": "value"])  // sent with every request

custom.maxRetries = 0
custom.timeout = nil
custom.headers["x-my-header"] = nil
print(custom.baseURL, AnthropicClient.apiVersion)
```

It throws `AnthropicError.configuration` when there is no key, the key has invalid characters, or the URL isn't valid. The key and base URL can't be changed later; create another client instead. Printing a client doesn't show its key.

### Options for one request

Every method that sends a request takes `RequestOptions`. They take precedence over the client's settings.

```swift
let options = AnthropicClient.RequestOptions(
    headers: ["x-trace": "42"],
    query: [],  // query items, for `send` and `stream` on the client
    betas: [],  // names for the anthropic-beta header
    timeout: .seconds(30),
    maxRetries: 0)
print(try await client.messages.create(params, options: options).text)
```

## Messages

### Create

`messages.create` waits for the whole reply.

```swift
let message = try await client.messages.create(params)
print(message.id, message.model.rawValue, message.text)
```

It throws `AnthropicError.configuration` without sending anything when `maxTokens` is above 21,333 and no timeout is set, because such a reply could outlast the connection. Stream those.

`MessageCreateParams` has a property for every documented field. All but `model`, `messages` and `maxTokens` are optional:

```swift
var request = params
request.system = "Be brief."
request.stopSequences = ["END"]
request.metadata = Metadata(userID: "opaque-user-id")
request.serviceTier = .auto
print(try await client.messages.create(request).text)
```

`Model` accepts any string, so a new model doesn't need a new version of this package:

```swift
let models: [Model] = [.claudeOpus5_6, "claude-haiku-5-5", Model(rawValue: "claude-haiku-5-5")]
print(models[1] == .claudeHaiku5_5)
```

### Conversations

The API keeps no state. Send the whole conversation every time.

```swift
var conversation = params
let reply = try await client.messages.create(conversation)

conversation.messages.append(try MessageParam(reply))
conversation.messages.append(.user(text: "How long is it?"))
print(try await client.messages.create(conversation).text)
```

`MessageParam(message)` keeps everything in the reply, including thinking signatures and content this package doesn't know. Don't rebuild a reply from its text. The other constructors:

```swift
let messages: [MessageParam] = [
    .user(text: "Hi"),
    .assistant(text: "Hello."),
    .user(blocks: [.text(TextBlockParam(text: "Two")), .text(TextBlockParam(text: "blocks"))]),
    .assistant(blocks: [.text(TextBlockParam(text: "I see."))]),
]
print(messages.count)
```

All parameter and reply types are `Codable`, so a conversation can be saved as JSON:

```swift
let data = try JSONEncoder().encode(params.messages)
let restored = try JSONDecoder().decode([MessageParam].self, from: data)
print(restored == params.messages)
```

### System prompt and caching

Use blocks instead of a string to mark where a cached prefix ends. A prefix shorter than the model's minimum isn't cached.

```swift
var cached = params
cached.system = .blocks([
    TextBlockParam(text: "Long instructions.", cacheControl: CacheControlEphemeral(ttl: .oneHour))
])
let usage = try await client.messages.create(cached).usage
print(usage.cacheCreationInputTokens ?? 0, usage.cacheReadInputTokens ?? 0)
```

Identical requests are encoded to identical bytes, so dictionaries in tool schemas don't break the cache.

### Images and documents

```swift
let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
var vision = params
vision.messages = [
    .user(blocks: [
        .image(ImageBlockParam(source: .base64(Base64ImageSource(data: png, mediaType: .imagePng)))),
        .document(
            DocumentBlockParam(source: .text(PlainTextSource(data: "The code is 7.")), title: "Notes")),
        .text(TextBlockParam(text: "Describe the image, then give the code. One line.")),
    ])
]
print(try await client.messages.create(vision).text)
```

Other sources are `.url(URLImageSource(url:))` and `.file(FileImageSource(fileID:))` for images, and `.base64(Base64PDFSource(data:))` and `.url(URLPDFSource(url:))` for PDFs.

### Token counting

Pass the same system prompt, tools and thinking as the real request. Otherwise the count is wrong, and the API can reject thinking blocks in the conversation.

```swift
let count = try await client.messages.countTokens(
    MessageCountTokensParams(
        messages: params.messages, model: params.model, system: params.system, thinking: params.thinking,
        toolChoice: params.toolChoice, tools: params.tools))
print(count.inputTokens)
```

On Amazon Bedrock it isn't always available. [BEDROCK.md](BEDROCK.md#token-counting-is-optional) shows how to do without it.

## Streaming

### Every event

`messages.stream` returns once the reply starts. `index` is the block's position in the message's `content`.

```swift
let stream = try await client.messages.stream(params)
print("Request ID:", stream.requestID ?? "none")

for try await event in stream {
    switch event {
    case .messageStart(let message): print("start", message.id)  // no content yet
    case .contentBlockStart(let index, let block): print("block", index, block)  // still empty
    case .text(_, let text): print(text)
    case .thinking(_, let thinking): print(thinking)
    case .signature(_, let signature): print("signed", signature.count)
    case .inputJSON(_, let partialJSON): print(partialJSON)  // a piece of a tool call's input
    case .citation(_, let citation): print(citation)
    case .contentBlockStop(let index, let block): print("complete", index, block)
    case .messageDelta(let delta): print(delta.delta.stopReason?.rawValue ?? "", delta.usage.outputTokens)
    case .messageStop(let message): print("whole reply:", message.text)
    case .other(let raw): print("unknown to this package", raw)
    }
}
```

Most harnesses need only `.text`, `.thinking` and `.messageStop`. The message in `.messageStop` is complete, so you don't have to collect the pieces.

### Whole reply

Use `finalMessage()` for long replies that you don't show as they arrive. A stream can be read only once, so either call this or iterate.

```swift
let whole = try await client.messages.stream(params).finalMessage()
print(whole.text)
```

### Stopping

Leaving the loop closes the connection. So does cancelling the task, which throws `CancellationError`.

```swift
let task = Task {
    for try await event in try await client.messages.stream(params) {
        if case .text(_, let text) = event { print(text) }
    }
}
task.cancel()
do { try await task.value } catch is CancellationError { print("cancelled") }
```

A stream that breaks off throws `AnthropicError.connection`, so a partial reply never looks complete. Retries cover only the start of a stream. To recover later on, send the request again.

## Thinking and effort

```swift
var thinking = params
thinking.thinking = .adaptive(ThinkingConfigAdaptive(display: .summarized))
thinking.outputConfig = OutputConfig(effort: .low)
for block in try await client.messages.create(thinking).content {
    if case .thinking(let block) = block { print("Thought:", block.thinking) }
}
```

- Without `display: .summarized`, the thinking text is empty.
- Newer models reject `.enabled(ThinkingConfigEnabled(budgetTokens:))`. Use `.adaptive`.
- A model can think even if you didn't ask for it.
- Thinking blocks are bound to the conversation. If you change the system prompt, the tools or earlier messages, remove the blocks from earlier replies, or the API answers with a 400 error:

```swift
func withoutThinking(_ messages: [MessageParam]) -> [MessageParam] {
    messages.map { message in
        guard case .assistant(let assistant) = message, case .blocks(let blocks) = assistant.content else {
            return message
        }
        return .assistant(
            blocks: blocks.filter {
                switch $0 {
                case .thinking, .redactedThinking: false
                default: true
                }
            })
    }
}
print(withoutThinking(params.messages).count)
```

## Tools

### Defining a tool

```swift
let schema: JSONValue = [
    "type": "object",
    "properties": ["city": ["type": "string", "description": "A city name"]],
    "required": ["city"],
    "additionalProperties": false,
]
let fromJSON = Tool(name: "get_weather", inputSchema: try schema.decoded(), description: "Returns the weather.")

let fromParts = Tool(
    name: "get_weather",
    inputSchema: InputSchema(
        properties: ["city": ["type": "string"]], required: ["city"],
        additionalFields: ["additionalProperties": false]),
    description: "Returns the weather.",
    strict: true)
print(fromJSON.name, fromParts.name)
```

`strict` makes the API hold the model to the schema.

### The loop

The library has no loop that runs tools: that is the harness's job. This one has a limit on turns.

```swift
struct WeatherInput: Decodable { var city: String }

func run(_ toolUse: ToolUseBlock) -> ContentBlockParam {
    do {
        guard toolUse.name == "get_weather" else {
            return .toolResult(id: toolUse.id, content: "There is no such tool.", isError: true)
        }
        let input: WeatherInput = try toolUse.decodedInput()
        return .toolResult(id: toolUse.id, content: .string("Sunny in \(input.city)"))
    } catch {
        return .toolResult(id: toolUse.id, content: .string("\(error)"), isError: true)
    }
}

var chat = params
chat.messages = [.user(text: "What's the weather in Oslo and in Rome? One line.")]
chat.tools = [
    .custom(
        Tool(
            name: "get_weather", inputSchema: InputSchema(properties: ["city": ["type": "string"]], required: ["city"]),
            description: "Returns the weather in one city."))
]
turns: for _ in 0..<10 {
    let message = try await client.messages.create(chat)
    chat.messages.append(try MessageParam(message))
    switch message.stopReason {
    case .toolUse?:
        // One user message must answer every call.
        chat.messages.append(.user(blocks: message.toolUses.map(run)))
    case .pauseTurn?:
        continue  // a server tool needs more time: send the conversation again as it is
    default:
        print(message.text)
        break turns
    }
}
```

- Run tools only when `stopReason` is `.toolUse`. A reply that was cut off can hold incomplete calls.
- Every call needs a result, or the API rejects the conversation. Report failures with `isError: true`, and give a result for calls that the user refused too.
- `toolUse.input` is the raw input, as `[String: JSONValue]`.

A result can also hold blocks, such as a screenshot:

```swift
let result = ContentBlockParam.toolResult(
    id: "toolu_1",
    content: .blocks([
        .text(TextBlockParam(text: "Screenshot:")),
        .image(ImageBlockParam(source: .base64(Base64ImageSource(data: "...", mediaType: .imagePng)))),
    ]))
print(result)
```

### Tool choice

```swift
let choices: [ToolChoice] = [
    .auto(ToolChoiceAuto(disableParallelToolUse: true)),  // at most one call
    .any(ToolChoiceAny()),  // must call some tool
    .tool(ToolChoiceTool(name: "get_weather")),  // must call this one
    .noTools(ToolChoiceNone()),  // the API's "none"
]
print(choices.count)
```

### Input while it arrives

`JSONValue(partialJSON:)` reads the start of a JSON document, to show a tool call before it is complete. It leaves out values that aren't complete, and returns nil if nothing is.

```swift
var input = ""
for piece in [#"{"path": "a.txt", "#, #""text": "unfin"#] {  // from .inputJSON events
    input += piece
    if let soFar = JSONValue(partialJSON: input) { print(soFar["path"]?.stringValue ?? "") }
}
```

Only show partial input. Run the tool with the finished block.

### Server tools

Anthropic runs these itself. Results are in the reply's content, and `toolUses` holds only calls of your own tools.

```swift
let tools: [ToolUnion] = [.webSearch20260318(WebSearchTool20260318(allowedDomains: ["swift.org"], maxUses: 2))]
print(tools)
```

## Structured output

```swift
struct River: Decodable {
    var name: String
    var country: String
}

var structured = params
structured.outputConfig = OutputConfig(
    format: JsonOutputFormat(schema: [
        "type": "object",
        "properties": ["name": ["type": "string"], "country": ["type": "string"]],
        "required": ["name", "country"],
        "additionalProperties": false,
    ]))
let answer = try await client.messages.create(structured)
let river = try JSONDecoder().decode(River.self, from: Data(answer.text.utf8))
print(river.name, river.country)
```

Check `stopReason` first in real code: a reply cut off by `maxTokens` isn't valid JSON.

## Replies

### Content

`text` joins the text blocks and `toolUses` lists the calls of your tools. For anything else, go through `content`:

```swift
for block in try await client.messages.create(params).content {
    switch block {
    case .text(let text): print(text.text, text.citations?.count ?? 0)
    case .thinking(let thinking): print(thinking.thinking)
    case .redactedThinking: print("hidden thinking")
    case .toolUse(let toolUse): print(toolUse.name, toolUse.input)
    case .serverToolUse(let toolUse): print(toolUse.name.rawValue)
    case .unknown(let json): print("new kind of block", json)
    default: print("a server tool's result")
    }
}
```

### Stop reasons

| `stopReason` | What to do |
|---|---|
| `.endTurn`, `.stopSequence` | The reply is finished |
| `.toolUse` | Run the tools and continue |
| `.pauseTurn` | Send the conversation again as it is, reply included |
| `.maxTokens` | The reply was cut off; raise `maxTokens` |
| `.modelContextWindowExceeded` | The conversation is too long; shorten it |
| `.refusal` | The model declined; see `stopDetails` |
| `.schemaEnforcementFailed` | The output didn't match the schema |

Keep a `default` case. `StopReason` isn't an enum, so new values are possible.

```swift
let checked = try await client.messages.create(params)
if checked.stopReason == .refusal, case .refusal(let details)? = checked.stopDetails {
    print(details.category?.rawValue ?? "unknown", details.explanation ?? "")
}
```

### Usage

```swift
let used = try await client.messages.create(params).usage
print("Input:", used.inputTokens + (used.cacheCreationInputTokens ?? 0) + (used.cacheReadInputTokens ?? 0))
print("Output:", used.outputTokens, "of which thinking:", used.outputTokensDetails?.thinkingTokens ?? 0)
```

## Errors and retries

```swift
var invalid = params
invalid.messages = []
do {
    _ = try await client.messages.create(invalid)
} catch let error as AnthropicError {
    switch error {
    case .status(let error):
        print(error.status, error.kind, error.type ?? "", error.message ?? "", error.errorCode ?? "")
        print(error.requestID ?? "", error.headers["retry-after"] ?? "")
        switch error.kind {
        case .rateLimit, .overloaded: print("wait, then try again")
        case .authentication, .permissionDenied, .billing: print("check the key or account")
        case .badRequest, .contentTooLarge: print("change the request")
        default: print("report it")
        }
    case .connection(let message): print("network:", message)
    case .timeout: print("no data for too long")
    case .decoding(let message, let body): print("unexpected response:", message, body.count)
    case .configuration(let message): print("setup:", message)
    }
} catch is CancellationError {
    print("cancelled")
}
```

- `error.localizedDescription` is a readable summary of any `AnthropicError`. It can quote the API's message.
- The client has already retried when you see an error: connection errors, timeouts, and statuses 408, 409, 429 and 5xx. It waits as long as the API asks, or 0.5 to 8 seconds. Set `maxRetries: 0` if the harness retries by itself.
- An error partway through a stream has `status` 200. Use `kind`, which is right in both cases.

## JSONValue

Any JSON, with literals and `Codable` support.

```swift
let value: JSONValue = ["name": "Nile", "lengths": [6650, 4130.5], "dry": false, "source": nil]

print(value["name"]?.stringValue ?? "none")
if case .array(let lengths)? = value["lengths"] { print(lengths.count) }
if case .bool(let dry)? = value["dry"] { print(dry) }

struct Named: Decodable { var name: String }
print(try value.decoded(as: Named.self).name)

let text = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
print(text)
```

A literal needs its type stated, as above. The cases are `null`, `bool`, `integer`, `number`, `string`, `array` and `object`.

## New API features

### Fields and values

New things in the API don't break decoding, and can be used before this package has names for them:

```swift
var future = params
future.additionalFields["metadata"] = ["user_id": "abc"]  // any field, sent as it is
future.additionalFields["inference_geo"] = .null  // an explicit null, for fields that allow it; nil leaves a field out
future.tools = [.unknown(["type": "web_search_20250305", "name": "web_search", "max_uses": 1])]
future.outputConfig = OutputConfig(effort: EffortLevel(rawValue: "low"))

let received = try await client.messages.create(future)
print(received.additionalFields.keys.sorted())  // fields of the reply without a property here
```

- Additional fields take precedence over properties for the same field.
- Every union has an `.unknown(JSONValue)` case, and every string type takes a `rawValue`.
- An optional field with an unexpected type becomes nil, and its value stays in `additionalFields`. Only a missing essential, such as a message's `id`, throws `AnthropicError.decoding`.

### Other endpoints

`send` and `stream` on the client reach any endpoint, with the same authentication, retries and errors. Bodies can be any `Encodable & Sendable`, and responses any `Decodable`.

```swift
struct ModelList: Decodable {
    struct Model: Decodable { var id: String }
    var data: [Model]
}

let list: ModelList = try await client.send(
    "GET", "/v1/models", options: .init(query: [URLQueryItem(name: "limit", value: "3")]))
print(list.data.map(\.id))

let body: JSONValue = [
    "model": "claude-haiku-5-5", "max_tokens": 20, "stream": true,
    "messages": [["role": "user", "content": "Hi"]],
]
let events = try await client.stream("POST", "/v1/messages", body: body, of: JSONValue.self)
print(events.requestID ?? "none")
for try await event in events { print(event["type"]?.stringValue ?? "") }
```

A path starts with a slash and may carry its own query. Characters that a URL can't hold are percent-encoded, and a path that names another host throws `AnthropicError.configuration`.

`stream` returns an `EventStream`, which decodes each server-sent event. It doesn't check that the reply is complete; `messages.stream` does.

## Transports

`HTTPTransport` has one method, and `URLSessionTransport` is the default. The client handles authentication, retries and statuses, so a transport only sends.

### Wrapping the default transport

Use this for logging, metrics, proxies or [request signing](BEDROCK.md#signing-with-aws-credentials). It runs once per attempt, retries included.

```swift
struct LoggingTransport: HTTPTransport {
    let inner = URLSessionTransport()

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var request = request
        request.headers["x-trace"] = UUID().uuidString
        let response = try await inner.send(request)
        print(request.method, request.url.path, response.status)  // never log the authorization header
        return response
    }
}

let logged = try AnthropicClient(transport: LoggingTransport())
print(try await logged.messages.create(params).text)
```

`HTTPHeaders` ignores the case of names. Set a name to nil to remove it, use `merge` to add several, and iterate it for `(name, value)` pairs.

A transport must return error statuses as ordinary responses, throw `CancellationError` when cancelled, and throw `AnthropicError.timeout` or `.connection` for network failures. Only those two are retried.

### Testing a harness

Answer from memory, without a network or a key:

```swift
struct FakeTransport: HTTPTransport {
    let reply: String

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let (body, continuation) = HTTPResponse.Body.makeStream()
        continuation.yield(Data(reply.utf8))
        continuation.finish()
        return HTTPResponse(status: 200, headers: ["request-id": "req_test"], body: body)
    }
}

let fakeReply = """
    {"id": "msg_1", "type": "message", "role": "assistant", "model": "test", "stop_reason": "end_turn",
    "content": [{"type": "text", "text": "Hello"}], "usage": {"input_tokens": 1, "output_tokens": 1}}
    """
let fake = try AnthropicClient(apiKey: "test", transport: FakeTransport(reply: fakeReply))
print(try await fake.messages.create(params).text)
```

For a stream, reply with server-sent events. [`Tests/AnthropicTests/Fixtures`](Tests/AnthropicTests/Fixtures) has transcripts to use; add an empty line at the end of each.
