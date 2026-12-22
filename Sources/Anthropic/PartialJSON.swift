import Foundation

extension JSONValue {
    /// Reads the start of a JSON document, such as tool input that is still arriving.
    ///
    /// Values that aren't complete yet are left out, and open arrays and objects are closed. Returns nil when nothing
    /// is complete, or when the text isn't JSON.
    public init?(partialJSON text: String) {
        let decoder = JSONDecoder()
        if let value = try? decoder.decode(JSONValue.self, from: Data(text.utf8)) {
            self = value
            return
        }

        let bytes = Array(text.utf8)
        var closers: [UInt8] = []
        // Where the text can be cut, and what closes it there.
        var cut: (end: Int, closers: [UInt8])?
        var isInString = false
        var isEscaped = false
        var isInScalar = false
        var isKey = false
        var isAfterColon = false

        for (index, byte) in bytes.enumerated() {
            if isInString {
                if isEscaped {
                    isEscaped = false
                } else if byte == UInt8(ascii: "\\") {
                    isEscaped = true
                } else if byte == UInt8(ascii: "\"") {
                    isInString = false
                    if !isKey { cut = (index + 1, closers) }
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""):
                isInString = true
                isKey = closers.last == UInt8(ascii: "}") && !isAfterColon
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                closers.append(byte == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: "]"))
                isAfterColon = false
                cut = (index + 1, closers)
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                guard closers.popLast() == byte else { return nil }
                isInScalar = false
                isAfterColon = false
                cut = (index + 1, closers)
            case UInt8(ascii: ":"):
                isAfterColon = true
            case UInt8(ascii: ","):
                isInScalar = false
                isAfterColon = false
                cut = (index, closers)
            case UInt8(ascii: " "), UInt8(ascii: "\n"), UInt8(ascii: "\r"), UInt8(ascii: "\t"):
                // A number is only known to be complete once something follows it.
                if isInScalar { cut = (index, closers) }
                isInScalar = false
            default:
                isInScalar = true
            }
        }

        guard let cut,
            let value = try? decoder.decode(JSONValue.self, from: Data(bytes[..<cut.end] + cut.closers.reversed()))
        else { return nil }
        self = value
    }
}
