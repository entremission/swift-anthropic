import Foundation

/// Sends HTTP requests for a client. Implement it to replace `URLSessionTransport`.
///
/// Retries, authentication and status handling happen above the transport, so it returns
/// error statuses as ordinary responses. It should throw `CancellationError` when cancelled,
/// and `AnthropicError.timeout` or `.connection` for network failures.
public protocol HTTPTransport: Sendable {
    /// Returns once the response headers arrive. The body is delivered as it is received.
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

public struct HTTPRequest: Sendable {
    public var method: String
    public var url: URL
    public var headers: HTTPHeaders
    public var body: Data?
    /// The longest time to wait without receiving any data.
    public var timeout: Duration

    public init(
        method: String, url: URL, headers: HTTPHeaders = [:], body: Data? = nil, timeout: Duration = .seconds(600)
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct HTTPResponse: Sendable {
    public typealias Body = AsyncThrowingStream<Data, any Error>

    public var status: Int
    public var headers: HTTPHeaders
    public var body: Body

    public init(status: Int, headers: HTTPHeaders = [:], body: Body) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// Header fields with case-insensitive names. Setting a name replaces its value.
public struct HTTPHeaders: Sendable, Equatable, ExpressibleByDictionaryLiteral, Sequence {
    private var fields: [String: String] = [:]

    public init() {}

    public init(dictionaryLiteral elements: (String, String)...) {
        for (name, value) in elements { self[name] = value }
    }

    public subscript(name: String) -> String? {
        get { fields[name.lowercased()] }
        set { fields[name.lowercased()] = newValue }
    }

    /// Adds every field of `other`, replacing the ones already set.
    public mutating func merge(_ other: HTTPHeaders) {
        fields.merge(other.fields) { $1 }
    }

    public func makeIterator() -> AnyIterator<(name: String, value: String)> {
        var iterator = fields.makeIterator()
        return AnyIterator { iterator.next().map { (name: $0.key, value: $0.value) } }
    }
}
