import Foundation

/// A JSON key that is only known as a string.
struct FieldKey: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringLiteral value: String) { stringValue = value }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Reads the fields of a generated type.
struct FieldDecoder {
    private let container: KeyedDecodingContainer<FieldKey>
    private var malformed: Set<String> = []

    init(_ decoder: any Decoder) throws {
        container = try decoder.container(keyedBy: FieldKey.self)
    }

    func required<Value: Decodable>(_ key: FieldKey) throws -> Value {
        try container.decode(Value.self, forKey: key)
    }

    /// Returns nil when the field is missing, null or malformed. Only required fields can make decoding fail.
    mutating func optional<Value: Decodable>(_ key: FieldKey) -> Value? {
        do {
            return try container.decodeIfPresent(Value.self, forKey: key)
        } catch {
            malformed.insert(key.stringValue)
            return nil
        }
    }

    /// The fields that the type has no property for, and those that were malformed.
    func others(than known: Set<String>) throws -> [String: JSONValue] {
        var others: [String: JSONValue] = [:]
        for key in container.allKeys where !known.contains(key.stringValue) || malformed.contains(key.stringValue) {
            others[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }
        return others
    }
}

/// Writes the fields of a generated type. Additional fields take precedence over typed ones.
struct FieldEncoder {
    private var container: KeyedEncodingContainer<FieldKey>
    private let additionalFields: [String: JSONValue]

    init(_ encoder: any Encoder, additionalFields: [String: JSONValue]) throws {
        container = encoder.container(keyedBy: FieldKey.self)
        self.additionalFields = additionalFields
        for (key, value) in additionalFields { try container.encode(value, forKey: FieldKey(stringValue: key)) }
    }

    /// Leaves the field out when the value is nil.
    mutating func encode<Value: Encodable>(_ value: Value?, for key: FieldKey) throws {
        guard additionalFields[key.stringValue] == nil else { return }
        try container.encodeIfPresent(value, forKey: key)
    }
}

extension Decoder {
    /// The string in a field that tells the members of a union apart, or nil if there is none.
    func tag(_ key: FieldKey) -> String? {
        try? container(keyedBy: FieldKey.self).decode(String.self, forKey: key)
    }

    var string: String? { try? singleValueContainer().decode(String.self) }
    var isArray: Bool { (try? unkeyedContainer()) != nil }
}
