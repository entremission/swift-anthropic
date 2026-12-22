import Foundation

extension Message {
    /// The text of the reply, without thinking or tool calls.
    public var text: String {
        content.map { if case .text(let block) = $0 { block.text } else { "" } }.joined()
    }

    /// The calls of your tools. Run them only when `stopReason` is `.toolUse`: otherwise they may be incomplete.
    public var toolUses: [ToolUseBlock] {
        content.compactMap { if case .toolUse(let block) = $0 { block } else { nil } }
    }
}

extension MessageParam {
    /// A reply to send back as part of the conversation.
    ///
    /// Everything in it is kept, including thinking, which the API needs unchanged while the model uses tools.
    public init(_ message: Message) throws {
        let blocks = try JSON.decode([ContentBlockParam].self, from: JSON.encode(message.content))
        self = .assistant(blocks: blocks)
    }

    public static func user(text: String) -> Self { .user(.init(content: .string(text))) }
    public static func user(blocks: [ContentBlockParam]) -> Self { .user(.init(content: .blocks(blocks))) }
    public static func assistant(text: String) -> Self { .assistant(.init(content: .string(text))) }
    public static func assistant(blocks: [ContentBlockParam]) -> Self { .assistant(.init(content: .blocks(blocks))) }
}

extension ContentBlockParam {
    /// The result of a tool call, to send in the user message that follows it.
    ///
    /// Set `isError` when the tool failed, with content that tells the model why.
    public static func toolResult(id: String, content: ToolResultContent, isError: Bool = false) -> Self {
        .toolResult(.init(toolUseID: id, content: content, isError: isError ? true : nil))
    }
}

extension ToolUseBlock {
    /// Decodes the input into your own type.
    public func decodedInput<Input: Decodable>(as type: Input.Type = Input.self) throws -> Input {
        try JSONValue.object(input).decoded(as: type)
    }
}

extension JSONValue {
    /// Decodes this value into another type, such as `InputSchema` for a JSON schema.
    public func decoded<Value: Decodable>(as type: Value.Type = Value.self) throws -> Value {
        try JSON.decode(type, from: JSON.encode(self))
    }
}
