import Foundation
import Testing

@testable import Anthropic

@Suite struct ServerSentEventTests {
    func decode(_ text: String, chunkSize: Int = .max) -> [ServerSentEvent] {
        var decoder = ServerSentEventDecoder()
        var rest = Data(text.utf8)
        var events: [ServerSentEvent] = []
        while !rest.isEmpty {
            events += decoder.decode(rest.prefix(chunkSize))
            rest = rest.dropFirst(min(chunkSize, rest.count))
        }
        return events
    }

    @Test(arguments: ["\n", "\r", "\r\n"], [1, 2, 3, .max])
    func lineEndingsAndChunkSizes(ending: String, chunkSize: Int) {
        let text = "\u{FEFF}: comment\nevent: a\ndata: é🙂\ndata:  two\n\n\ndata\n\nid: 1\n\nevent: cut\ndata: off"
        #expect(
            decode(text.replacingOccurrences(of: "\n", with: ending), chunkSize: chunkSize) == [
                ServerSentEvent(name: "a", data: "é🙂\n two"), ServerSentEvent(name: nil, data: ""),
            ])
    }

    @Test func unicodeLineSeparatorsDoNotEndLines() {
        #expect(decode("data: a\u{2028}b\u{85}c\n\n") == [ServerSentEvent(name: nil, data: "a\u{2028}b\u{85}c")])
    }

    static let fixtureFolder = (Bundle.module.resourceURL ?? Bundle.module.bundleURL).appending(path: "Fixtures")
    static let fixtures = ((try? FileManager.default.contentsOfDirectory(atPath: fixtureFolder.path)) ?? []).sorted()

    @Test func fixturesAreBundled() {
        #expect(Self.fixtures.count == 17)
    }

    @Test(arguments: fixtures)
    func fixtureDecodesToJSONEvents(name: String) async throws {
        // The Python SDK's tests feed these without the final blank line.
        let text = try String(contentsOf: Self.fixtureFolder.appending(path: name), encoding: .utf8) + "\n\n"
        let whole = decode(text)
        #expect(decode(text, chunkSize: 7) == whole)

        let expected = try text.split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("data:") }
            .map { try JSON.decode(JSONValue.self, from: Data($0.dropFirst(5).utf8)) }
            .filter { $0["type"] != "ping" }
        #expect(!expected.isEmpty)
        let transport = MockTransport(.response(200, [:], [text]))
        let client = try AnthropicClient(apiKey: "key", transport: transport, environment: [:])
        let events = try await client.stream("POST", "/v1/messages", of: JSONValue.self).collect()
        #expect(events == expected)
    }
}
