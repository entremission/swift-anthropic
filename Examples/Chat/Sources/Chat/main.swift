// A terminal chat with streaming, visible thinking and one tool.
//
//     ANTHROPIC_API_KEY=... swift run Chat

import Anthropic
import Foundation

struct TimeInput: Decodable {
    var timeZone: String

    enum CodingKeys: String, CodingKey { case timeZone = "time_zone" }
}

struct ToolError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

let timeTool = Tool(
    name: "get_time",
    inputSchema: InputSchema(
        properties: ["time_zone": ["type": "string", "description": "An IANA name, such as America/Montreal"]],
        required: ["time_zone"]),
    description: "Returns the current date and time in a time zone.")

func run(_ toolUse: ToolUseBlock) throws -> String {
    guard toolUse.name == timeTool.name else { throw ToolError(message: "There is no tool named \(toolUse.name).") }
    let input: TimeInput = try toolUse.decodedInput()
    guard let timeZone = TimeZone(identifier: input.timeZone) else {
        throw ToolError(message: "\(input.timeZone) is not a known time zone.")
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "EEEE yyyy-MM-dd HH:mm"
    return formatter.string(from: Date())
}

func json(_ value: some Encodable) throws -> String {
    String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
}

func write(_ text: String) {
    FileHandle.standardOutput.write(Data(text.utf8))
}

/// Prints a reply as it arrives and returns it whole.
func reply(to params: MessageCreateParams, from client: AnthropicClient) async throws -> Message? {
    var message: Message?
    for try await event in try await client.messages.stream(params) {
        switch event {
        case .contentBlockStart(_, .thinking): write("\n[thinking] ")
        case .contentBlockStart(_, .text): write("\n")
        case .thinking(_, let thinking): write(thinking)
        case .text(_, let text): write(text)
        case .contentBlockStop(_, .toolUse(let toolUse)): write("\n[tool] \(toolUse.name) \(try json(toolUse.input))")
        case .messageStop(let final): message = final
        default: break
        }
    }
    write("\n")
    return message
}

let client = try AnthropicClient()
var params = MessageCreateParams(
    model: .claudeHaiku5_5, messages: [], maxTokens: 2048, thinking: .adaptive(.init(display: .summarized)),
    tools: [.custom(timeTool)])

write("Type a message, or press Control-D to quit.\n> ")
while let line = readLine() {
    guard !line.isEmpty else {
        write("> ")
        continue
    }
    let history = params.messages
    params.messages.append(.user(text: line))
    do {
        // Goes around again for as long as the model asks for tools.
        while let message = try await reply(to: params, from: client) {
            params.messages.append(try MessageParam(message))
            guard message.stopReason == .toolUse else {
                // The API rejects a conversation with a tool call that has no result.
                if !message.toolUses.isEmpty { throw ToolError(message: "The reply was cut off in a tool call.") }
                break
            }

            let results = message.toolUses.map { toolUse -> ContentBlockParam in
                do {
                    return .toolResult(id: toolUse.id, content: .string(try run(toolUse)))
                } catch {
                    return .toolResult(id: toolUse.id, content: .string(error.localizedDescription), isError: true)
                }
            }
            params.messages.append(.user(blocks: results))
        }
    } catch {
        // Drops the failed turn, so that the conversation stays valid.
        params.messages = history
        write("\nError: \(error.localizedDescription)\n")
    }
    write("\n> ")
}
