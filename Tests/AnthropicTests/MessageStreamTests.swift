import Foundation
import Testing

@testable import Anthropic

/// The expected results come from the Python SDK's tests/lib/streaming.
@Suite struct MessageStreamTests {
    let params = MessageCreateParams(model: .claudeHaiku5_5, messages: [.user(text: "Hi")], maxTokens: 10)

    func fixture(_ name: String) throws -> String {
        let url = ServerSentEventTests.fixtureFolder.appending(path: name + "_response.txt")
        return try String(contentsOf: url, encoding: .utf8) + "\n\n"
    }

    func stream(_ text: String) async throws -> MessageStream {
        let transport = MockTransport(.response(200, ["request-id": "req_1"], [text]))
        let client = try AnthropicClient(apiKey: "key", transport: transport, environment: [:])
        let stream = try await client.messages.stream(params)
        let body = try JSON.decode(JSONValue.self, from: #require(transport.requests.first?.body))
        #expect(body["stream"] == true)
        return stream
    }

    func read(_ name: String) async throws -> (events: [MessageStreamEvent], message: Message) {
        let events = try await stream(fixture(name)).collect()
        let message = try await stream(fixture(name)).finalMessage()
        return (events, message)
    }

    func json(_ value: some Encodable) throws -> JSONValue {
        try JSON.decode(JSONValue.self, from: JSON.encode(value))
    }

    func names(_ events: [MessageStreamEvent]) -> [String] {
        events.map {
            switch $0 {
            case .messageStart: "start"
            case .contentBlockStart: "block"
            case .text: "text"
            case .thinking: "thinking"
            case .signature: "signature"
            case .inputJSON: "input"
            case .citation: "citation"
            case .contentBlockStop: "end"
            case .messageDelta: "delta"
            case .messageStop: "stop"
            case .other: "other"
            }
        }
    }

    @Test func basic() async throws {
        let (events, message) = try await read("basic")
        #expect(message.id == "msg_4QpJur2dWWDjF6C758FbBw5vm12BaVipnK")
        #expect(message.stopReason == .endTurn)
        #expect(try json(message.content) == [["type": "text", "text": "Hello there!"]])
        #expect(names(events) == ["start", "block", "text", "text", "text", "end", "delta", "stop"])
        #expect(events.last == .messageStop(message))
    }

    @Test func unknownEvents() async throws {
        let (events, message) = try await read("unknown_events")
        #expect(
            names(events) == [
                "other", "other", "start", "block", "text", "text", "text", "end", "other", "delta", "stop", "other",
            ])
        #expect(
            events.first
                == .other(.unknown(["type": "future_event", "usage": ["input_tokens": 99, "output_tokens": 99]])))
        #expect(message.text == "Hello there!")
        #expect(try json(message.usage) == ["input_tokens": 11, "output_tokens": 6])
    }

    @Test func toolUse() async throws {
        let (events, message) = try await read("tool_use")
        #expect(message.stopReason == .toolUse)
        #expect(message.text == "I'll check the current weather in Paris for you.")
        let toolUse = try #require(message.toolUses.first)
        #expect(toolUse.id == "toolu_01NRLabsLyVHZPKxbKvkfSMn")
        #expect(toolUse.input == ["location": "Paris"])
        #expect(toolUse.caller == .direct(.init()))
        #expect(message.usage.inputTokens == 377)
        #expect(message.usage.outputTokens == 65)
        #expect(message.usage.serverToolUse == nil)
        #expect(
            names(events) == ["start", "block", "text", "text", "end", "block"]
                + Array(repeating: "input", count: 5) + ["end", "delta", "stop"])
        #expect(events.contains(.contentBlockStop(index: 1, block: .toolUse(toolUse))))
    }

    @Test func omittedCallerStaysOmitted() async throws {
        let text = try fixture("tool_use").replacingOccurrences(of: #""caller":{"type":"direct"},"#, with: "")
        let toolUse = try #require(try await stream(text).finalMessage().toolUses.first)
        #expect(toolUse.input == ["location": "Paris"])
        #expect(try json(toolUse)["caller"] == nil)
    }

    @Test func serverToolUse() async throws {
        let (events, message) = try await read("server_tool_use")
        guard case .serverToolUse(let toolUse) = message.content[0] else {
            Issue.record("Unexpected block: \(message.content[0])")
            return
        }
        #expect(toolUse.input == ["query": "anthropic claude release notes"])
        #expect(
            names(events) == ["start", "block"] + Array(repeating: "input", count: 6)
                + ["end", "block", "end", "block", "citation", "text", "text", "end", "delta", "stop"])
    }

    @Test func citations() async throws {
        let message = try await read("citations").message
        let cited = message.content.flatMap { block -> [String] in
            guard case .text(let text) = block else { return [] }
            return (text.citations ?? []).map {
                if case .webSearchResultLocation(let citation) = $0 { citation.citedText } else { "" }
            }
        }
        #expect(cited == ["The sky is blue. ", "Grass is green. "])
    }

    @Test func refusal() async throws {
        let message = try await read("refusal").message
        #expect(message.stopReason == .refusal)
        #expect(
            message.stopDetails
                == .refusal(.init(category: .cyber, explanation: "This request was refused due to policy.")))
    }

    @Test func messageDeltaFields() async throws {
        let message = try await read("message_delta_fields").message
        #expect(message.container?.id == "container_01AbCdEfGh")
        #expect(message.usage.outputTokens == 8)
        #expect(message.usage.inputTokens == 40)
        #expect(message.usage.cacheCreationInputTokens == 12)
        #expect(message.usage.cacheReadInputTokens == 7)
        #expect(message.usage.outputTokensDetails?.thinkingTokens == 3)
        #expect(message.usage.serverToolUse?.webSearchRequests == 1)
        #expect(message.usage.serviceTier == .standard)
        #expect(message.usage.cacheCreation?.ephemeral5mInputTokens == 10)
    }

    @Test func omittedUsageKeepsTheStartValues() async throws {
        let message = try await read("message_delta_omitted_usage").message
        #expect(message.usage.outputTokens == 8)
        #expect(message.usage.inputTokens == 25)
        #expect(message.usage.cacheCreationInputTokens == 10)
        #expect(message.usage.cacheReadInputTokens == 5)
        #expect(message.usage.serviceTier == .priority)
        #expect(message.container == nil)
    }

    @Test func invalidToolInputThrows() async throws {
        let stream = try await stream(fixture("tool_use_invalid_json"))
        await #expect {
            try await stream.finalMessage()
        } throws: {
            guard case AnthropicError.decoding(_, let body) = $0 else { return false }
            return String(decoding: body, as: UTF8.self) == #"{"location": "Paris", "unit": celsius}"#
        }
    }

    @Test func truncatedToolInput() async throws {
        let (events, message) = try await read("incomplete_partial_json")
        #expect(message.stopReason == .maxTokens)
        #expect(
            message.toolUses.first?.input == [
                "filename": "taxes.txt",
                "lines_of_text": [
                    "# COMPREHENSIVE TAX GUIDE FOR INDIVIDUALS WITH MULTIPLE W-2s", "", "## INTRODUCTION", "",
                ],
            ])
        #expect(names(events).suffix(6) == ["input", "input", "input", "input", "delta", "stop"])
    }

    @Test(arguments: ServerSentEventTests.fixtures.filter { !$0.contains("invalid") })
    func everyFixtureFinishes(name: String) async throws {
        _ = try await read(name.replacingOccurrences(of: "_response.txt", with: ""))
    }

    @Test func thinking() async throws {
        let events = [
            #"{"type":"message_start","message":{"id":"m","content":[],"model":"x","usage":{"input_tokens":1,"output_tokens":1}}}"#,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"a"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"b"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"s"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"misplaced"}}"#,
            #"{"type":"content_block_stop","index":0}"#, #"{"type":"message_stop"}"#,
        ]
        let text = events.map { "event: e\ndata: \($0)\n\n" }.joined()
        #expect(try await stream(text).finalMessage().content == [.thinking(.init(signature: "s", thinking: "ab"))])
        #expect(
            try await names(stream(text).collect()) == [
                "start", "block", "thinking", "thinking", "signature", "other", "end", "stop",
            ])
    }

    @Test func incompleteStreamThrows() async throws {
        let text = try fixture("basic")
        let cut = String(text[..<text.range(of: "event: message_stop")!.lowerBound])
        for text in [cut, ""] {
            let stream = try await stream(text)
            #expect(stream.requestID == "req_1")
            await #expect {
                _ = try await stream.collect()
            } throws: {
                if case AnthropicError.connection = $0 { true } else { false }
            }
        }
    }

    @Test func deltaForAMissingBlockThrows() async throws {
        let text = try fixture("basic").replacingOccurrences(of: #""index":0,"delta""#, with: #""index":3,"delta""#)
        let stream = try await stream(text)
        await #expect(throws: AnthropicError.self) { try await stream.finalMessage() }
    }
}
