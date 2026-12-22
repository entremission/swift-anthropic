import Foundation

/// A step in a streamed reply.
public enum MessageStreamEvent: Hashable, Sendable {
    /// The reply has started. The message has no content yet.
    case messageStart(Message)
    /// A block has started. Text, thinking and tool input are still empty.
    case contentBlockStart(index: Int, block: ContentBlock)
    /// More text of the block at `index`.
    case text(index: Int, text: String)
    /// More thinking of the block at `index`. It only arrives when the request sets `display` to `.summarized`.
    case thinking(index: Int, thinking: String)
    /// The signature of the thinking block at `index`.
    case signature(index: Int, signature: String)
    /// More of the input of the tool call at `index`, as a piece of JSON text.
    ///
    /// To show input while it arrives, join the pieces and read them with `JSONValue(partialJSON:)`.
    case inputJSON(index: Int, partialJSON: String)
    /// Another citation for the text block at `index`.
    case citation(index: Int, citation: TextCitation)
    /// A block is complete. A block that `maxTokens` cut off may not get this event.
    case contentBlockStop(index: Int, block: ContentBlock)
    /// The stop reason and final usage. `messageStop` has them too.
    case messageDelta(MessageDeltaEvent)
    /// The reply is complete.
    case messageStop(Message)
    /// An event that this version of the package doesn't know, or that belongs to no message.
    case other(RawMessageStreamEvent)
}

/// A reply that arrives while the model writes it.
///
/// Read it once, either by iterating it or with `finalMessage()`. Stopping early, or cancelling the task that reads
/// it, closes the connection. A reply that breaks off throws an error, so it can't be mistaken for a complete one.
public struct MessageStream: AsyncSequence, Sendable {
    let events: EventStream<RawMessageStreamEvent>

    /// The ID to quote to Anthropic support.
    public var requestID: String? { events.requestID }

    /// Reads the whole stream and returns the reply. Use it instead of iterating.
    public func finalMessage() async throws -> Message {
        var message: Message?
        for try await event in self {
            if case .messageStop(let final) = event { message = final }
        }
        guard let message else { throw Self.incomplete }
        return message
    }

    public func makeAsyncIterator() -> Iterator {
        Iterator(events: events.makeAsyncIterator())
    }

    public struct Iterator: AsyncIteratorProtocol {
        var events: EventStream<RawMessageStreamEvent>.Iterator
        var accumulator = MessageAccumulator()

        public mutating func next() async throws -> MessageStreamEvent? {
            try await next(isolation: #isolation)
        }

        public mutating func next(isolation actor: isolated (any Actor)?) async throws -> MessageStreamEvent? {
            guard let event = try await events.next(isolation: actor) else {
                guard accumulator.isComplete else { throw MessageStream.incomplete }
                return nil
            }
            return try accumulator.add(event)
        }
    }

    private static let incomplete = AnthropicError.connection("The stream ended before the reply was complete.")
}

/// Puts a reply together from the events of its stream.
struct MessageAccumulator {
    private var message: Message?
    /// The input of tool calls that haven't ended, by block index.
    private var inputs: [Int: String] = [:]
    private(set) var isComplete = false

    mutating func add(_ event: RawMessageStreamEvent) throws -> MessageStreamEvent {
        guard message != nil, !isComplete else {
            guard message == nil, case .messageStart(let start) = event else { return .other(event) }
            message = start.message
            return .messageStart(start.message)
        }

        switch event {
        case .messageStart, .unknown:
            return .other(event)
        case .contentBlockStart(let start):
            message!.content.append(start.contentBlock)
            return .contentBlockStart(index: start.index, block: start.contentBlock)
        case .contentBlockDelta(let delta):
            return try add(delta, from: event)
        case .contentBlockStop(let stop):
            try checkIndex(stop.index)
            if let input = inputs.removeValue(forKey: stop.index), !input.isEmpty {
                setInput(try JSON.decode([String: JSONValue].self, from: Data(input.utf8)), at: stop.index)
            }
            return .contentBlockStop(index: stop.index, block: message!.content[stop.index])
        case .messageDelta(let delta):
            add(delta)
            return .messageDelta(delta)
        case .messageStop:
            // A tool call that maxTokens cut off gets no content_block_stop.
            for (index, input) in inputs {
                if case .object(let object)? = JSONValue(partialJSON: input) { setInput(object, at: index) }
            }
            inputs = [:]
            isComplete = true
            return .messageStop(message!)
        }
    }

    private mutating func add(
        _ event: ContentBlockDeltaEvent, from raw: RawMessageStreamEvent
    ) throws -> MessageStreamEvent {
        let index = event.index
        try checkIndex(index)
        // Taking the block out while it changes keeps long text from being copied for every event.
        let block = message!.content[index]
        message!.content[index] = .unknown(.null)
        let (updated, result) = Self.apply(event.delta, to: consume block, index: index)
        message!.content[index] = updated
        if case .inputJSON(_, let piece)? = result { inputs[index, default: ""] += piece }
        return result ?? .other(raw)
    }

    /// Returns the changed block and the event to report, or nil for a delta that doesn't fit the block.
    private static func apply(
        _ delta: ContentBlockDelta, to block: consuming ContentBlock, index: Int
    ) -> (ContentBlock, MessageStreamEvent?) {
        switch (consume block, delta) {
        case (.text(var text), .textDelta(let delta)):
            text.text += delta.text
            return (.text(text), .text(index: index, text: delta.text))
        case (.text(var text), .citationsDelta(let delta)):
            text.citations = (text.citations ?? []) + [delta.citation]
            return (.text(text), .citation(index: index, citation: delta.citation))
        case (.thinking(var thinking), .thinkingDelta(let delta)):
            thinking.thinking += delta.thinking
            return (.thinking(thinking), .thinking(index: index, thinking: delta.thinking))
        case (.thinking(var thinking), .signatureDelta(let delta)):
            thinking.signature = delta.signature
            return (.thinking(thinking), .signature(index: index, signature: delta.signature))
        case (.toolUse(let toolUse), .inputJSONDelta(let delta)):
            return (.toolUse(toolUse), .inputJSON(index: index, partialJSON: delta.partialJSON))
        case (.serverToolUse(let toolUse), .inputJSONDelta(let delta)):
            return (.serverToolUse(toolUse), .inputJSON(index: index, partialJSON: delta.partialJSON))
        case (let block, _):
            return (block, nil)
        }
    }

    private mutating func setInput(_ input: [String: JSONValue], at index: Int) {
        switch message!.content[index] {
        case .toolUse(var block):
            block.input = input
            message!.content[index] = .toolUse(block)
        case .serverToolUse(var block):
            block.input = input
            message!.content[index] = .serverToolUse(block)
        default:
            break
        }
    }

    private mutating func add(_ event: MessageDeltaEvent) {
        message!.stopReason = event.delta.stopReason
        message!.stopSequence = event.delta.stopSequence
        message!.stopDetails = event.delta.stopDetails
        if let container = event.delta.container { message!.container = container }

        // Counts are totals, not additions. The ones left out keep their values from the start.
        let usage = event.usage
        message!.usage.outputTokens = usage.outputTokens
        if let tokens = usage.inputTokens { message!.usage.inputTokens = tokens }
        if let tokens = usage.cacheCreationInputTokens { message!.usage.cacheCreationInputTokens = tokens }
        if let tokens = usage.cacheReadInputTokens { message!.usage.cacheReadInputTokens = tokens }
        if let details = usage.outputTokensDetails { message!.usage.outputTokensDetails = details }
        if let serverToolUse = usage.serverToolUse { message!.usage.serverToolUse = serverToolUse }
    }

    private func checkIndex(_ index: Int) throws {
        guard message!.content.indices.contains(index) else {
            throw AnthropicError.decoding(
                "The stream refers to content block \(index), which hasn't started.", body: Data())
        }
    }
}
