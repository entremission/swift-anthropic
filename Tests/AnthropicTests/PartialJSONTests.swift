import Foundation
import Testing

@testable import Anthropic

@Suite struct PartialJSONTests {
    @Test(
        arguments: [
            (#"{"a": "one", "b": "tw"#, ["a": "one"]),
            (#"{"a": "one", "b""#, ["a": "one"]),
            (#"{"a": "one", "b": "#, ["a": "one"]),
            (#"{"a": "one", "#, ["a": "one"]),
            (#"{"a": 12"#, [:]),
            (#"{"a": 12, "b": tr"#, ["a": 12]),
            (#"{"a": [1, {"b": null}, "x"#, ["a": [1, ["b": nil]]]),
            (#"{"a": "q\"}{", "b": ["#, ["a": "q\"}{", "b": []]),
            ("[1, 2 ", [1, 2]),
            (#"{"done": true}"#, ["done": true]),
        ] as [(String, JSONValue)])
    func partial(text: String, expected: JSONValue) {
        #expect(JSONValue(partialJSON: text) == expected)
    }

    @Test(arguments: ["", " ", "\"abc", "tru", "}", "[}", "{\"a\": x, "])
    func nothingComplete(text: String) {
        #expect(JSONValue(partialJSON: text) == nil)
    }

    /// Every start of a document gives a value, and values only ever grow.
    @Test func everyPrefix() throws {
        let text =
            #"{"a": [1, -2.5e3, "x\\\"é🙂", {"b": {}, "c": [[], [true, null]]}], "d" : false , "e": "\u00e9,:]}"}"#
        func size(_ value: JSONValue) -> Int {
            switch value {
            case .array(let values): 1 + values.map(size).reduce(0, +)
            case .object(let object): 1 + object.values.map(size).reduce(0, +)
            default: 1
            }
        }
        var last = 0
        for index in text.indices.dropFirst() {
            let value = try #require(JSONValue(partialJSON: String(text[..<index])), "\(text[..<index])")
            #expect(size(value) >= last)
            last = size(value)
        }
        #expect(JSONValue(partialJSON: text) == (try JSON.decode(JSONValue.self, from: Data(text.utf8))))
    }
}
