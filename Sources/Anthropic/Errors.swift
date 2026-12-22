import Foundation

public enum AnthropicError: Error, Sendable {
    /// The client was set up with missing or invalid values.
    case configuration(String)
    /// The API returned an error, in its response or partway through a stream.
    case status(APIStatusError)
    /// The request or response failed in transit.
    case connection(String)
    /// No data arrived within the timeout.
    case timeout
    /// A response didn't have the expected shape.
    case decoding(String, body: Data)
}

extension AnthropicError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .configuration(let message): message
        case .status(let error): error.description
        case .connection(let message): "Connection error: \(message)"
        case .timeout: "The request timed out."
        case .decoding(let message, _): "The response could not be decoded: \(message)"
        }
    }
}

/// An error that the API reported.
public struct APIStatusError: Error, Sendable, CustomStringConvertible {
    public enum Kind: Sendable, Hashable {
        case badRequest, authentication, billing, permissionDenied, notFound, requestTimeout, conflict
        case preconditionFailed, contentTooLarge, unprocessableEntity, rateLimit, headersTooLarge, clientClosedRequest
        case internalServer, notImplemented, serviceUnavailable, gatewayTimeout, overloaded
        case other
    }

    /// The HTTP status. It is 200 for an error sent partway through a stream; use `kind` to tell errors apart.
    public let status: Int
    public let headers: HTTPHeaders
    public let body: Data
    /// The API's name for the error, such as `rate_limit_error`.
    public let type: String?
    public let message: String?
    /// A more specific code, when the API gives one.
    public let errorCode: String?
    public let details: JSONValue?
    /// The ID to quote to Anthropic support.
    public let requestID: String?

    public init(status: Int, headers: HTTPHeaders, body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
        let json = try? JSONDecoder().decode(JSONValue.self, from: body)
        let error = json?["error"]
        type = error?["type"]?.stringValue
        message = error?["message"]?.stringValue
        details = error?["details"]
        errorCode = details?["error_code"]?.stringValue
        requestID = headers["request-id"] ?? json?["request_id"]?.stringValue
    }

    public var kind: Kind {
        switch status {
        case 400: .badRequest
        case 401: .authentication
        case 402: .billing
        case 403: .permissionDenied
        case 404: .notFound
        case 408: .requestTimeout
        case 409: .conflict
        case 412: .preconditionFailed
        case 413: .contentTooLarge
        case 422: .unprocessableEntity
        case 429: .rateLimit
        case 431: .headersTooLarge
        case 499: .clientClosedRequest
        case 501: .notImplemented
        case 503: .serviceUnavailable
        case 504: .gatewayTimeout
        case 529: .overloaded
        case 500...: .internalServer
        case 200..<300: kindFromType
        default: .other
        }
    }

    private var kindFromType: Kind {
        switch type {
        case "invalid_request_error": .badRequest
        case "authentication_error": .authentication
        case "billing_error": .billing
        case "permission_error": .permissionDenied
        case "not_found_error": .notFound
        case "rate_limit_error": .rateLimit
        case "timeout_error": .gatewayTimeout
        case "api_error": .internalServer
        case "overloaded_error": .overloaded
        default: .other
        }
    }

    public var description: String {
        var text = "\(status) \(message ?? String(decoding: body.prefix(500), as: UTF8.self))"
        if let type { text += " (type: \(type))" }
        if let requestID { text += " (request ID: \(requestID))" }
        return text
    }
}
