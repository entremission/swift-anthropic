import Foundation

/// A client for the Anthropic API.
public struct AnthropicClient: Sendable {
    public static let apiVersion = "2026-10-21"
    static let version = "0.1.0"

    /// Settings for one request, which take precedence over the client's.
    public struct RequestOptions: Sendable {
        public var headers: HTTPHeaders
        public var query: [URLQueryItem]
        /// Beta features to turn on.
        public var betas: [String]
        /// The longest time to wait without receiving any data.
        public var timeout: Duration?
        public var maxRetries: Int?

        public init(
            headers: HTTPHeaders = [:], query: [URLQueryItem] = [], betas: [String] = [], timeout: Duration? = nil,
            maxRetries: Int? = nil
        ) {
            self.headers = headers
            self.query = query
            self.betas = betas
            self.timeout = timeout
            self.maxRetries = maxRetries
        }
    }

    public let baseURL: URL
    public var timeout: Duration?
    public var maxRetries: Int
    public var headers: HTTPHeaders
    private let credential: Credential
    private let transport: any HTTPTransport
    /// Waits before a retry. Tests replace it.
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// Creates a client.
    ///
    /// - Parameters:
    ///   - apiKey: Defaults to `ANTHROPIC_API_KEY`, then `ANTHROPIC_AUTH_TOKEN`, from the environment.
    ///   - baseURL: Defaults to `ANTHROPIC_BASE_URL` from the environment, then the public API.
    ///   - timeout: The longest time to wait without receiving any data. Defaults to 10 minutes, or 5 for streams.
    ///   - maxRetries: How often to retry a request that failed for a temporary reason.
    ///   - headers: Extra headers for every request.
    public init(
        apiKey: String? = nil, baseURL: URL? = nil, timeout: Duration? = nil, maxRetries: Int = 2,
        headers: HTTPHeaders = [:], transport: any HTTPTransport = URLSessionTransport()
    ) throws {
        try self.init(
            apiKey: apiKey, baseURL: baseURL, timeout: timeout, maxRetries: maxRetries, headers: headers,
            transport: transport, environment: ProcessInfo.processInfo.environment)
    }

    init(
        apiKey: String? = nil, baseURL: URL? = nil, timeout: Duration? = nil, maxRetries: Int = 2,
        headers: HTTPHeaders = [:], transport: any HTTPTransport, environment: [String: String]
    ) throws {
        func variable(_ name: String) -> String? { environment[name].flatMap { $0.isEmpty ? nil : $0 } }

        guard let key = apiKey ?? variable("ANTHROPIC_API_KEY") ?? variable("ANTHROPIC_AUTH_TOKEN") else {
            throw AnthropicError.configuration("No API key. Pass apiKey or set ANTHROPIC_API_KEY.")
        }
        guard !key.isEmpty, key.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else {
            throw AnthropicError.configuration(
                "The API key is empty, or has spaces, line breaks or non-ASCII characters.")
        }
        let url =
            try baseURL ?? variable("ANTHROPIC_BASE_URL").map { text in
                guard let url = URL(string: text) else {
                    throw AnthropicError.configuration("ANTHROPIC_BASE_URL is not a valid URL.")
                }
                return url
            } ?? URL(string: "https://api.anthropic.com")!
        guard ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else {
            throw AnthropicError.configuration("The base URL must be an http or https URL with a host.")
        }

        credential = Credential(value: key)
        self.baseURL = url
        self.timeout = timeout
        self.maxRetries = maxRetries
        self.headers = headers
        self.transport = transport
    }

    /// Sends a request and decodes its JSON response. Use it for endpoints that have no method of their own.
    public func send<Response: Decodable>(
        _ method: String, _ path: String, body: (any Encodable & Sendable)? = nil, options: RequestOptions = .init(),
        as type: Response.Type = Response.self
    ) async throws -> Response {
        let request = try makeRequest(method, path, body: body, options: options, defaultTimeout: .seconds(600))
        let data = try await perform(request, options: options) { try await $0.body.collect() }
        return try JSON.decode(type, from: data)
    }

    /// Sends a request and returns the events of its response as they arrive.
    ///
    /// Only the start of the response is covered by retries: a failure partway through a stream is thrown.
    public func stream<Event: Decodable>(
        _ method: String, _ path: String, body: (any Encodable & Sendable)? = nil, options: RequestOptions = .init(),
        of type: Event.Type = Event.self
    ) async throws -> EventStream<Event> {
        var request = try makeRequest(method, path, body: body, options: options, defaultTimeout: .seconds(300))
        request.headers["accept"] = "text/event-stream"
        return EventStream(response: try await perform(request, options: options) { $0 })
    }

    private func makeRequest(
        _ method: String, _ path: String, body: (any Encodable & Sendable)?, options: RequestOptions,
        defaultTimeout: Duration
    ) throws -> HTTPRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true) else {
            throw AnthropicError.configuration("The base URL is not valid.")
        }
        // Parsing encodes what a path can't hold. Setting such a path directly would stop the process.
        guard let target = URLComponents(string: path), target.scheme == nil, target.host == nil,
            target.percentEncodedPath.hasPrefix("/")
        else { throw AnthropicError.configuration("The path \(path) is not valid. It must start with a slash.") }
        let basePath = components.percentEncodedPath
        components.percentEncodedPath =
            (basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath) + target.percentEncodedPath

        var extra = URLComponents()
        extra.queryItems = options.query.isEmpty ? nil : options.query
        // Left as it is by URLComponents, but servers read it as a space.
        let items = extra.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let queries = [components.percentEncodedQuery, target.percentEncodedQuery, items].compactMap { $0 }
        if !queries.isEmpty { components.percentEncodedQuery = queries.joined(separator: "&") }
        guard let url = components.url else { throw AnthropicError.configuration("The path \(path) is not valid.") }

        var fields: HTTPHeaders = [
            "accept": "application/json",
            "anthropic-version": Self.apiVersion,
            "authorization": "Bearer \(credential.value)",
            "user-agent": "swift-anthropic/\(Self.version)",
        ]
        if body != nil { fields["content-type"] = "application/json" }
        if !options.betas.isEmpty { fields["anthropic-beta"] = options.betas.joined(separator: ",") }
        fields.merge(headers)
        fields.merge(options.headers)

        return HTTPRequest(
            method: method, url: url, headers: fields, body: try body.map { try JSON.encode($0) },
            timeout: options.timeout ?? timeout ?? defaultTimeout)
    }

    /// Sends a request, with retries, and passes a successful response to `read`, whose failures are retried too.
    private func perform<Result>(
        _ request: HTTPRequest, options: RequestOptions, read: (HTTPResponse) async throws -> Result
    ) async throws -> Result {
        let maxRetries = options.maxRetries ?? maxRetries
        var retry = 0
        while true {
            var headers: HTTPHeaders?
            do {
                let response = try await transport.send(request)
                headers = response.headers
                if (200..<300).contains(response.status) { return try await read(response) }
                // The status matters more than a failure to read the rest of the error.
                let body = (try? await response.body.collect()) ?? Data()
                try Task.checkCancellation()
                throw AnthropicError.status(
                    APIStatusError(status: response.status, headers: response.headers, body: body))
            } catch let error as AnthropicError {
                let isTemporary =
                    switch error {
                    case .status(let error): RetryPolicy.shouldRetry(status: error.status, headers: error.headers)
                    case .connection, .timeout: headers?["x-should-retry"] != "false"
                    case .configuration, .decoding: false
                    }
                guard isTemporary, retry < maxRetries else { throw error }
            }
            try await sleep(RetryPolicy.delay(retry: retry, headers: headers))
            retry += 1
        }
    }
}

/// Keeps the key out of logs that print or dump a client.
private struct Credential: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let value: String
    var description: String { "<redacted>" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

extension HTTPResponse.Body {
    /// Reads the whole body.
    func collect() async throws -> Data {
        var data = Data()
        for try await chunk in self { data += chunk }
        // A cancelled AsyncThrowingStream ends as if it were complete.
        try Task.checkCancellation()
        return data
    }
}
