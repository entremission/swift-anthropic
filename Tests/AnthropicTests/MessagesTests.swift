import Foundation
import Testing

@testable import Anthropic

@Suite struct MessagesTests {
    static let reply = """
        {"id":"msg_1","type":"message","role":"assistant","model":"claude-haiku-5-5","stop_reason":"tool_use",
        "stop_sequence":null,"usage":{"input_tokens":1,"output_tokens":2},"content":[
        {"type":"thinking","thinking":"","signature":"sig"},{"type":"redacted_thinking","data":"secret"},
        {"type":"text","text":"Let me ","citations":null},{"type":"text","text":"look."},{"type":"hologram","x":1},
        {"type":"tool_use","id":"toolu_1","name":"get_weather","input":{"city":"Paris"},"caller":{"type":"direct"}}]}
        """

    func client(_ transport: MockTransport, timeout: Duration? = nil) throws -> AnthropicClient {
        try AnthropicClient(apiKey: "key", timeout: timeout, maxRetries: 0, transport: transport, environment: [:])
    }

    func body(_ request: HTTPRequest?) throws -> JSONValue {
        try JSON.decode(JSONValue.self, from: #require(request?.body))
    }

    @Test func toolRoundTrip() async throws {
        struct Input: Codable, Equatable { var city: String }

        let transport = MockTransport(.response(200, [:], [Self.reply]), .response(200, [:], [Self.reply]))
        let client = try client(transport)
        let schema: JSONValue = [
            "type": "object", "properties": ["city": ["type": "string"]], "required": ["city"],
            "additionalProperties": false,
        ]
        var params = MessageCreateParams(
            model: .claudeHaiku5_5, messages: [.user(text: "Weather in Paris?")], maxTokens: 100, system: "Be brief.",
            thinking: .adaptive(.init(display: .summarized)),
            tools: [.custom(.init(name: "get_weather", inputSchema: try schema.decoded()))])
        let message = try await client.messages.create(params)

        #expect(message.text == "Let me look.")
        #expect(message.stopReason == .toolUse)
        let toolUse = try #require(message.toolUses.first)
        #expect(message.toolUses.count == 1)
        #expect(try toolUse.decodedInput() == Input(city: "Paris"))

        params.messages += [
            try MessageParam(message), .user(blocks: [.toolResult(id: toolUse.id, content: "Too far", isError: true)]),
        ]
        _ = try await client.messages.create(params)

        let request = try #require(transport.requests.last)
        #expect(request.url.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(
            try body(request) == [
                "model": "claude-haiku-5-5", "max_tokens": 100, "system": "Be brief.",
                "thinking": ["type": "adaptive", "display": "summarized"],
                "tools": [["name": "get_weather", "input_schema": schema]],
                "messages": [
                    ["role": "user", "content": "Weather in Paris?"],
                    [
                        "role": "assistant",
                        "content": [
                            ["type": "thinking", "thinking": "", "signature": "sig"],
                            ["type": "redacted_thinking", "data": "secret"],
                            ["type": "text", "text": "Let me "], ["type": "text", "text": "look."],
                            ["type": "hologram", "x": 1],
                            [
                                "type": "tool_use", "id": "toolu_1", "name": "get_weather", "input": ["city": "Paris"],
                                "caller": ["type": "direct"],
                            ],
                        ],
                    ],
                    [
                        "role": "user",
                        "content": [
                            ["type": "tool_result", "tool_use_id": "toolu_1", "content": "Too far", "is_error": true]
                        ],
                    ],
                ],
            ])
    }

    @Test func countTokens() async throws {
        let transport = MockTransport(.response(200, [:], ["{\"input_tokens\":10}"]))
        let count = try await client(transport).messages.countTokens(
            .init(messages: [.user(text: "hi")], model: .claudeHaiku5_5))
        #expect(count.inputTokens == 10)
        #expect(transport.requests.first?.url.path == "/v1/messages/count_tokens")
        #expect(
            try body(transport.requests.first) == [
                "model": "claude-haiku-5-5", "messages": [["role": "user", "content": "hi"]],
            ])
    }

    @Test func longRepliesNeedStreamingOrATimeout() async throws {
        func sent(_ model: Model, _ maxTokens: Int, client timeout: Duration? = nil, call: Duration? = nil) async throws
            -> Bool
        {
            let transport = MockTransport(.response(200, [:], [Self.reply]))
            let params = MessageCreateParams(model: model, messages: [], maxTokens: maxTokens)
            do {
                _ = try await client(transport, timeout: timeout).messages.create(params, options: .init(timeout: call))
            } catch AnthropicError.configuration {}
            return !transport.requests.isEmpty
        }
        #expect(try await sent(.claudeHaiku5_5, 21_333))
        #expect(try await !sent(.claudeHaiku5_5, 21_334))
        #expect(try await sent(.claudeHaiku5_5, 21_334, client: .seconds(900)))
        #expect(try await sent(.claudeHaiku5_5, 21_334, call: .seconds(900)))
        #expect(try await !sent("claude-opus-4-0", 8193))
    }
}
