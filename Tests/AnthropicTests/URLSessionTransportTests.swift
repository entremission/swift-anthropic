import Foundation
import Testing

@testable import Anthropic

/// Runs the real transport against a server on localhost.
@Suite(.timeLimit(.minutes(1))) struct URLSessionTransportTests {
    static let streamHead = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"

    func client(_ url: URL, maxRetries: Int = 0) throws -> AnthropicClient {
        try AnthropicClient(
            apiKey: "key", baseURL: url, maxRetries: maxRetries, transport: URLSessionTransport(), environment: [:])
    }

    @Test func sendsBodyAndHeaders() async throws {
        let requests = Recorder<String>()
        let server = LocalServer {
            requests.add($0.request)
            $0.write("HTTP/1.1 200 OK\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":true}")
        }
        let text = String(repeating: "é", count: 200_000)
        let response: JSONValue = try await client(server.url).send(
            "POST", "/v1/x", body: ["text": .string(text)] as JSONValue)
        #expect(response == ["ok": true])
        let request = try #require(requests.values.first)
        #expect(request.hasPrefix("POST /v1/x HTTP/1.1\r\n"))
        #expect(request.lowercased().contains("\r\nauthorization: bearer key\r\n"))
        #expect(request.hasSuffix("{\"text\":\"\(text)\"}"))
    }

    @Test func eventsArriveBeforeTheResponseEnds() async throws {
        let proceed = DispatchSemaphore(value: 0)
        let server = LocalServer {
            $0.write(Self.streamHead + "event: a\ndata: 1\n\n")
            // Only signalled once the first event was read, so a buffering transport fails here.
            guard proceed.wait(timeout: .now() + 10) == .success else { return }
            $0.write("event: a\ndata: 2\n\n")
        }
        var events = try await client(server.url).stream("POST", "/", of: Int.self).makeAsyncIterator()
        #expect(try await events.next() == 1)
        proceed.signal()
        #expect(try await events.next() == 2)
        #expect(try await events.next() == nil)
    }

    /// Streams until the client goes away, then signals.
    func endlessServer(_ closed: AsyncStream<Void>.Continuation) -> LocalServer {
        LocalServer {
            $0.write(Self.streamHead)
            while $0.write("event: a\ndata: 1\n\n") { usleep(10_000) }
            closed.yield()
        }
    }

    @Test func cancellingTheTaskClosesTheConnection() async throws {
        let (closed, continuation) = AsyncStream<Void>.makeStream()
        let server = endlessServer(continuation)
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let client = try client(server.url)
        let task = Task {
            for try await _ in try await client.stream("POST", "/", of: Int.self) { startedContinuation.yield() }
        }
        for await _ in started { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        for await _ in closed { break }
    }

    @Test func leavingTheLoopClosesTheConnection() async throws {
        let (closed, continuation) = AsyncStream<Void>.makeStream()
        let server = endlessServer(continuation)
        for try await _ in try await client(server.url).stream("POST", "/", of: Int.self) { break }
        for await _ in closed { break }
    }

    @Test func cancellingBeforeTheResponse() async throws {
        let (received, continuation) = AsyncStream<Void>.makeStream()
        let server = LocalServer { _ in
            continuation.yield()
            sleep(3)
        }
        let client = try client(server.url)
        let task = Task { try await client.send("GET", "/", as: JSONValue.self) }
        for await _ in received { break }
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func silenceTimesOut() async throws {
        let server = LocalServer { _ in sleep(5) }
        let client = try client(server.url)
        await #expect {
            _ = try await client.send("GET", "/", options: .init(timeout: .seconds(1)), as: JSONValue.self)
        } throws: {
            if case AnthropicError.timeout = $0 { true } else { false }
        }
    }

    @Test func refusedConnectionIsRetried() async throws {
        let sleeps = Recorder<Duration>()
        var client = try client(URL(string: "http://127.0.0.1:1")!, maxRetries: 2)
        client.sleep = { sleeps.add($0) }
        await #expect {
            _ = try await client.send("GET", "/", as: JSONValue.self)
        } throws: {
            if case AnthropicError.connection = $0 { true } else { false }
        }
        #expect(sleeps.values.count == 2)
    }

    @Test func redirectToAnotherOriginIsNotFollowed() async throws {
        let requests = Recorder<String>()
        let other = LocalServer {
            requests.add($0.request)
            $0.write("HTTP/1.1 200 OK\r\nContent-Length: 1\r\nConnection: close\r\n\r\n1")
        }
        let target = other.url.absoluteString
        let server = LocalServer {
            $0.write(
                "HTTP/1.1 307 Temporary Redirect\r\nLocation: \(target)/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            )
        }
        let client = try client(server.url)
        await #expect(throws: AnthropicError.self) {
            _ = try await client.send("POST", "/", body: 1 as JSONValue, as: JSONValue.self)
        }
        #expect(requests.values.isEmpty)
    }
}
