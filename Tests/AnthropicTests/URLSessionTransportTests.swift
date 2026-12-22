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
        await #expect {
            _ = try await client.send("POST", "/", body: 1 as JSONValue, as: JSONValue.self)
        } throws: {
            if case AnthropicError.status(let error) = $0 { error.status == 307 } else { false }
        }
        #expect(requests.values.isEmpty)
    }

    /// Foundation can drop the body or the authorization header when it follows a redirect itself.
    @Test func redirectWithinTheOriginKeepsTheRequest() async throws {
        let requests = Recorder<String>()
        let server = LocalServer {
            requests.add($0.request)
            if $0.request.hasPrefix("POST /old ") {
                $0.write(
                    "HTTP/1.1 307 Temporary Redirect\r\nLocation: /new\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                )
            } else {
                $0.write("HTTP/1.1 200 OK\r\nContent-Length: 1\r\nConnection: close\r\n\r\n1")
            }
        }
        let response: JSONValue = try await client(server.url).send("POST", "/old", body: ["a": 1] as JSONValue)
        #expect(response == 1)
        let followed = try #require(requests.values.last)
        #expect(followed.hasPrefix("POST /new "))
        #expect(followed.lowercased().contains("\r\nauthorization: bearer key\r\n"))
        #expect(followed.hasSuffix(#"{"a":1}"#))
    }
}

private let silence = ProcessInfo.processInfo.environment["ANTHROPIC_TEST_SILENCE"].flatMap(UInt32.init)

/// Shows that the request's timeout applies, and not the session's default of 60 seconds.
///
/// Off by default because it is slow. Run it with `ANTHROPIC_TEST_SILENCE=75`. It is outside the suite because the
/// suite's shorter time limit would take precedence over its own.
@Test(.enabled(if: silence != nil), .timeLimit(.minutes(5))) func longSilenceIsAllowed() async throws {
    let seconds = try #require(silence)
    let server = LocalServer {
        sleep(seconds)
        $0.write("HTTP/1.1 200 OK\r\nContent-Length: 1\r\nConnection: close\r\n\r\n1")
    }
    let client = try AnthropicClient(
        apiKey: "key", baseURL: server.url, maxRetries: 0, transport: URLSessionTransport(), environment: [:])
    #expect(try await client.send("GET", "/", as: JSONValue.self) == 1)
}
