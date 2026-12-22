import Foundation
import Testing

@testable import Anthropic

@Suite struct ClientTests {
    let sleeps = Recorder<Duration>()

    func client(_ transport: MockTransport, environment: [String: String] = ["ANTHROPIC_API_KEY": "env-key"]) throws
        -> AnthropicClient
    {
        var client = try AnthropicClient(transport: transport, environment: environment)
        client.sleep = { [sleeps] in sleeps.add($0) }
        return client
    }

    func statusError(_ body: () async throws -> Void) async throws -> APIStatusError {
        do {
            try await body()
        } catch AnthropicError.status(let error) {
            return error
        }
        throw AnthropicError.configuration("Nothing was thrown")
    }

    @Test func requestIsBuilt() async throws {
        let transport = MockTransport(.response(200, [:], ["{\"ok\":", "true}"]))
        var client = try client(
            transport, environment: ["ANTHROPIC_API_KEY": "k", "ANTHROPIC_BASE_URL": "https://x.test/base/"])
        client.headers = ["X-One": "client", "x-two": "client"]
        let body: JSONValue = ["model": "m", "b": [1, 2.5, nil], "a": "é/"]
        let options = AnthropicClient.RequestOptions(
            headers: ["x-two": "call"], query: [.init(name: "q", value: "a+b &c")], betas: ["one", "two"],
            timeout: .seconds(5))
        let response: JSONValue = try await client.send("POST", "/v1/messages", body: body, options: options)

        #expect(response == ["ok": true])
        let request = try #require(transport.requests.first)
        #expect(request.url.absoluteString == "https://x.test/base/v1/messages?q=a%2Bb%20%26c")
        #expect(request.method == "POST")
        #expect(request.timeout == .seconds(5))
        #expect(request.headers["Authorization"] == "Bearer k")
        #expect(request.headers["anthropic-version"] == "2026-10-21")
        #expect(request.headers["anthropic-beta"] == "one,two")
        #expect(request.headers["content-type"] == "application/json")
        #expect(request.headers["x-one"] == "client")
        #expect(request.headers["x-two"] == "call")
        #expect(String(decoding: request.body ?? Data(), as: UTF8.self) == #"{"a":"é/","b":[1,2.5,null],"model":"m"}"#)
    }

    @Test(arguments: [
        ("/v1/models?limit=1", "https://x.test/base/v1/models?limit=1&q=a%2Bb"),
        ("/v1/files/a b", "https://x.test/base/v1/files/a%20b?q=a%2Bb"),
        ("/v1/files/a%20b", "https://x.test/base/v1/files/a%20b?q=a%2Bb"),
        ("/v1/files/100%", "https://x.test/base/v1/files/100%25?q=a%2Bb"),
        ("/v1/files/é", "https://x.test/base/v1/files/%C3%A9?q=a%2Bb"),
    ])
    func unusualPathsAreEncoded(path: String, expected: String) async throws {
        let transport = MockTransport(.response(200, [:], ["{}"]))
        let client = try client(
            transport, environment: ["ANTHROPIC_API_KEY": "k", "ANTHROPIC_BASE_URL": "https://x.test/base/"])
        let _: JSONValue = try await client.send("GET", path, options: .init(query: [.init(name: "q", value: "a+b")]))
        #expect(transport.requests.first?.url.absoluteString == expected)
    }

    @Test(arguments: ["v1/models", "", "//other.test/v1/models", "https://other.test/v1/models"])
    func pathsThatLeaveTheBaseURLThrow(path: String) async throws {
        let transport = MockTransport(.response(200, [:], ["{}"]))
        let client = try client(transport)
        await #expect(throws: AnthropicError.self) {
            let _: JSONValue = try await client.send("GET", path)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func credentials() async throws {
        func sentKey(_ apiKey: String?, _ environment: [String: String]) async throws -> String? {
            let transport = MockTransport(.response(200, [:], ["{}"]))
            let client = try AnthropicClient(apiKey: apiKey, transport: transport, environment: environment)
            let _: JSONValue = try await client.send("GET", "/v1/models")
            return transport.requests.first?.headers["authorization"]
        }
        let both = ["ANTHROPIC_API_KEY": "key", "ANTHROPIC_AUTH_TOKEN": "token"]
        #expect(try await sentKey("explicit", both) == "Bearer explicit")
        #expect(try await sentKey(nil, both) == "Bearer key")
        #expect(try await sentKey(nil, ["ANTHROPIC_API_KEY": "", "ANTHROPIC_AUTH_TOKEN": "token"]) == "Bearer token")
        for key in [nil, "", "a\nb", "a b"] {
            #expect(throws: AnthropicError.self) {
                try AnthropicClient(apiKey: key, transport: MockTransport(), environment: [:])
            }
        }
        #expect(throws: AnthropicError.self) {
            try AnthropicClient(
                transport: MockTransport(), environment: ["ANTHROPIC_API_KEY": "k", "ANTHROPIC_BASE_URL": "x.test"])
        }
    }

    @Test func keyIsNotPrinted() throws {
        let client = try AnthropicClient(apiKey: "sk-secret", transport: MockTransport(), environment: [:])
        var dumped = ""
        dump(client, to: &dumped)
        #expect(!dumped.contains("sk-secret"))
        #expect(!"\(client) \(String(reflecting: client))".contains("sk-secret"))
    }

    @Test func retriesThenSucceeds() async throws {
        let transport = MockTransport(
            .response(529, ["retry-after": "3"]), .failure(.timeout),
            .response(200, [:], ["{\"cut"], failure: .connection("reset")), .response(200, [:], ["1"]))
        var client = try client(transport)
        client.maxRetries = 3
        #expect(try await client.send("GET", "/", as: JSONValue.self) == 1)
        #expect(transport.requests.count == 4)
        #expect(sleeps.values.count == 3)
        #expect(sleeps.values.first == .seconds(3))
    }

    @Test func givesUpAfterMaxRetries() async throws {
        let transport = MockTransport(.response(500), .response(500), .response(503))
        let error = try await statusError { _ = try await client(transport).send("GET", "/", as: JSONValue.self) }
        #expect(error.kind == .serviceUnavailable)
        #expect(transport.requests.count == 3)
    }

    @Test func errorIsDecodedAndNotRetried() async throws {
        let body =
            #"{"type":"error","error":{"type":"invalid_request_error","message":"Bad","details":{"error_code":"x"}},"request_id":"b"}"#
        let transport = MockTransport(.response(400, ["Request-Id": "req_1"], [body]))
        let error = try await statusError { _ = try await client(transport).send("GET", "/", as: JSONValue.self) }
        #expect(error.kind == .badRequest)
        #expect(error.errorCode == "x")
        #expect(error.description == "400 Bad (type: invalid_request_error) (request ID: req_1)")
        #expect(transport.requests.count == 1)
    }

    @Test func errorInsideStream() async throws {
        let text =
            "event: a\ndata: 1\n\nevent: ping\ndata: {}\n\nevent: error\ndata: {\"error\":{\"type\":\"overloaded_error\",\"message\":\"Busy\"}}\n\n"
        let stream = try await client(MockTransport(.response(200, ["request-id": "r"], [text]))).stream(
            "POST", "/", of: JSONValue.self)
        #expect(stream.requestID == "r")
        let events = Recorder<JSONValue>()
        let error = try await statusError { for try await event in stream { events.add(event) } }
        #expect(events.values == [1])
        #expect(error.kind == .overloaded)
        #expect(error.status == 200)
    }

    @Test func retryDecision() {
        #expect([408, 409, 429, 500, 529].allSatisfy { RetryPolicy.shouldRetry(status: $0, headers: [:]) })
        #expect([301, 400, 401, 404, 422].allSatisfy { !RetryPolicy.shouldRetry(status: $0, headers: [:]) })
        #expect(RetryPolicy.shouldRetry(status: 400, headers: ["x-should-retry": "true"]))
        #expect(!RetryPolicy.shouldRetry(status: 500, headers: ["x-should-retry": "false"]))
    }

    @Test func retryDelay() {
        func delay(_ retry: Int, _ headers: HTTPHeaders) -> Duration {
            RetryPolicy.delay(
                retry: retry, headers: headers, now: Date(timeIntervalSince1970: 1_445_412_470), jitter: 1)
        }
        #expect([0, 1, 4, 5, 2000].map { delay($0, [:]) } == [0.5, 1, 8, 8, 8].map { .seconds($0) })
        #expect(delay(0, ["retry-after-ms": "250", "retry-after": "9"]) == .milliseconds(250))
        #expect(delay(0, ["retry-after": "1.5"]) == .milliseconds(1500))
        #expect(delay(0, ["retry-after": "Wed, 21 Oct 2015 07:28:00 GMT"]) == .seconds(10))
        #expect(delay(0, ["retry-after": "0"]) == .milliseconds(500))
        #expect(delay(0, ["retry-after": "nonsense"]) == .milliseconds(500))
    }
}
