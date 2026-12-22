import Foundation

extension AnthropicClient {
    /// The Messages API.
    public var messages: Messages { Messages(client: self) }
}

/// Sends conversations to a model. Get it from `AnthropicClient.messages`.
public struct Messages: Sendable {
    let client: AnthropicClient

    /// Sends a conversation and returns the model's whole reply.
    ///
    /// A connection that stays silent for long may be dropped, so this throws when `maxTokens` allows a reply that
    /// could take more than 10 minutes. Use `stream` for those, or set a timeout to send the request anyway.
    public func create(
        _ params: MessageCreateParams, options: AnthropicClient.RequestOptions = .init()
    ) async throws -> Message {
        if client.timeout == nil, options.timeout == nil {
            let limit = Self.nonStreamingLimits[params.model.rawValue] ?? 21_333
            guard params.maxTokens <= limit else {
                throw AnthropicError.configuration(
                    "A reply of up to \(params.maxTokens) tokens may take more than 10 minutes. Use messages.stream, "
                        + "set maxTokens to \(limit) or less, or set a timeout.")
            }
        }
        return try await client.send("POST", "/v1/messages", body: params, options: options)
    }

    /// Sends a conversation and returns the model's reply as it is written.
    public func stream(
        _ params: MessageCreateParams, options: AnthropicClient.RequestOptions = .init()
    ) async throws -> MessageStream {
        var params = params
        params.additionalFields["stream"] = true
        return MessageStream(events: try await client.stream("POST", "/v1/messages", body: params, options: options))
    }

    /// Counts the input tokens of a conversation without sending it to a model.
    public func countTokens(
        _ params: MessageCountTokensParams, options: AnthropicClient.RequestOptions = .init()
    ) async throws -> MessageTokensCount {
        try await client.send("POST", "/v1/messages/count_tokens", body: params, options: options)
    }

    /// Lower limits of older models, from the Python SDK.
    private static let nonStreamingLimits = [
        "claude-opus-4-20250514": 8192, "claude-opus-4-0": 8192, "claude-4-opus-20250514": 8192,
    ]
}
