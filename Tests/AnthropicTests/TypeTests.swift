import Foundation
import Testing

@testable import Anthropic

@Suite struct TypeTests {
    func decode<Value: Decodable>(_ json: JSONValue, as type: Value.Type = Value.self) throws -> Value {
        try JSON.decode(type, from: JSON.encode(json))
    }

    func json(_ value: some Encodable) throws -> JSONValue {
        try JSON.decode(JSONValue.self, from: JSON.encode(value))
    }

    let message: JSONValue = [
        "id": "msg_1", "type": "message", "role": "assistant", "model": "claude-future-9",
        "content": [
            ["type": "text", "text": "Hi", "new_field": [1, nil]],
            ["type": "hologram", "data": ["x": 1]],
            ["type": "tool_use", "id": "t", "name": "n", "input": ["a": 1.5]],
        ],
        "stop_reason": "bored", "usage": ["input_tokens": 1, "output_tokens": 2, "vibes": "good"],
    ]

    @Test func unknownValuesSurviveARoundTrip() throws {
        let decoded: Message = try decode(message)
        #expect(decoded.model == "claude-future-9")
        #expect(decoded.stopReason == StopReason(rawValue: "bored"))
        #expect(decoded.usage.additionalFields == ["vibes": "good"])
        guard case .text(let text) = decoded.content[0], case .unknown(let unknown) = decoded.content[1],
            case .toolUse(let toolUse) = decoded.content[2]
        else {
            Issue.record("Unexpected content: \(decoded.content)")
            return
        }
        #expect(text.additionalFields == ["new_field": [1, nil]])
        #expect(unknown["type"] == "hologram")
        #expect(toolUse.caller == nil)
        #expect(try json(decoded) == message)
    }

    @Test(arguments: ["id", "content", "model", "usage"])
    func missingEssentialsThrow(field: String) throws {
        guard case .object(var object) = message else { return }
        object[field] = nil
        #expect(throws: AnthropicError.self) { try decode(.object(object), as: Message.self) }
    }

    @Test func knownBlockMissingAnEssentialFieldThrows() {
        #expect(throws: AnthropicError.self) { try decode(["type": "text"], as: ContentBlock.self) }
    }

    @Test func malformedOptionalFieldIsKeptRaw() throws {
        let source: JSONValue = ["type": "tool_use", "id": "t", "name": "n", "input": [:], "toolset_name": 7]
        let block: ToolUseBlock = try decode(source)
        #expect(block.toolsetName == nil)
        #expect(block.additionalFields == ["toolset_name": 7])
        #expect(try json(block) == source)
    }

    @Test func nilIsOmittedAndAdditionalFieldsWin() throws {
        var tool = Tool(name: "n", inputSchema: InputSchema())
        #expect(try json(tool) == ["name": "n", "input_schema": ["type": "object"]])
        tool.additionalFields = ["name": "other", "cache_control": .null]
        #expect(try json(tool) == ["name": "other", "cache_control": nil, "input_schema": ["type": "object"]])
    }

    @Test func toolChoice() throws {
        let params = MessageCreateParams(
            model: .claudeHaiku5_5, messages: [], maxTokens: 1, toolChoice: .noTools(.init()))
        #expect(try json(params)["tool_choice"] == ["type": "none"])
    }

    @Test func toolWithoutATypeIsCustom() throws {
        let source: JSONValue = ["name": "n", "input_schema": ["type": "object", "additionalProperties": false]]
        let tool: ToolUnion = try decode(source)
        guard case .custom(let custom) = tool else {
            Issue.record("Unexpected tool: \(tool)")
            return
        }
        #expect(custom.inputSchema.additionalFields == ["additionalProperties": false])
        #expect(try json(tool) == source)
    }

    @Test func stringOrArrayUnions() throws {
        #expect(try decode("text", as: InputMessageContent.self) == "text")
        #expect(try decode([["type": "text", "text": "a"]], as: SystemPrompt.self) == .blocks([.init(text: "a")]))
        #expect(
            try decode(
                ["type": "web_search_tool_result_error", "error_code": "unavailable"],
                as: WebSearchToolResultContent.self)
                == .webSearchToolResultError(.init(errorCode: .unavailable)))
        #expect(try decode(5, as: ToolResultContent.self) == .unknown(5))
    }
}
