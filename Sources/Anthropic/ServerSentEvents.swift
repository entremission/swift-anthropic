import Foundation

struct ServerSentEvent: Equatable {
    var name: String?
    var data: String
}

/// Decodes a server-sent event stream, following the WHATWG specification.
///
/// It works on bytes, so chunks may split a line ending or a UTF-8 character. An event that isn't followed by
/// a blank line before the stream ends is dropped, as the specification requires.
struct ServerSentEventDecoder {
    private var line: [UInt8] = []
    private var name: String?
    private var data: [String] = []
    private var previousWasCR = false
    private var isFirstLine = true

    mutating func decode(_ chunk: Data) -> [ServerSentEvent] {
        var events: [ServerSentEvent] = []
        for byte in chunk {
            defer { previousWasCR = byte == 0x0D }
            switch byte {
            case 0x0A where previousWasCR: break  // the second half of CRLF
            case 0x0A, 0x0D: if let event = endLine() { events.append(event) }
            default: line.append(byte)
            }
        }
        return events
    }

    private mutating func endLine() -> ServerSentEvent? {
        defer { line.removeAll(keepingCapacity: true) }
        if isFirstLine {
            isFirstLine = false
            if line.starts(with: [0xEF, 0xBB, 0xBF]) { line.removeFirst(3) }
        }

        if line.isEmpty {
            defer { (name, data) = (nil, []) }
            return data.isEmpty ? nil : ServerSentEvent(name: name, data: data.joined(separator: "\n"))
        }

        let colon = line.firstIndex(of: 0x3A) ?? line.endIndex
        var value = line[colon...].dropFirst()
        if value.first == 0x20 { value.removeFirst() }
        switch String(decoding: line[..<colon], as: UTF8.self) {
        case "event": name = String(decoding: value, as: UTF8.self)
        case "data": data.append(String(decoding: value, as: UTF8.self))
        default: break  // comments, and `id` and `retry`, which only matter for reconnecting
        }
        return nil
    }
}

/// The events of a streaming response, decoded as they arrive.
///
/// Iterate it once. Stopping early, or cancelling the task that reads it, closes the connection.
public struct EventStream<Event: Decodable>: AsyncSequence, Sendable {
    /// The ID to quote to Anthropic support.
    public let requestID: String?
    let response: HTTPResponse

    init(response: HTTPResponse) {
        self.response = response
        requestID = response.headers["request-id"]
    }

    public func makeAsyncIterator() -> Iterator {
        Iterator(response: response, chunks: response.body.makeAsyncIterator())
    }

    public struct Iterator: AsyncIteratorProtocol {
        let response: HTTPResponse
        var chunks: HTTPResponse.Body.Iterator
        var decoder = ServerSentEventDecoder()
        var pending: ArraySlice<ServerSentEvent> = []

        public mutating func next() async throws -> Event? {
            try await next(isolation: #isolation)
        }

        public mutating func next(isolation actor: isolated (any Actor)?) async throws -> Event? {
            while true {
                while let event = pending.popFirst() {
                    switch event.name {
                    case nil, "ping": continue
                    case "error":
                        throw AnthropicError.status(
                            APIStatusError(
                                status: response.status, headers: response.headers, body: Data(event.data.utf8)))
                    default: return try JSON.decode(Event.self, from: Data(event.data.utf8))
                    }
                }
                guard let chunk = try await chunks.next(isolation: actor) else {
                    // A cancelled AsyncThrowingStream ends as if it were complete.
                    try Task.checkCancellation()
                    return nil
                }
                pending = decoder.decode(chunk)[...]
            }
        }
    }
}
