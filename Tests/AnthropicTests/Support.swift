import Foundation
import Synchronization

@testable import Anthropic

#if canImport(Glibc)
    import Glibc
#elseif canImport(Darwin)
    import Darwin
#endif

/// Answers requests from a list, and records them.
final class MockTransport: HTTPTransport {
    enum Reply: Sendable {
        case response(Int, HTTPHeaders = [:], [String] = [], failure: AnthropicError? = nil)
        case failure(AnthropicError)
    }

    private let replies: Mutex<[Reply]>
    private let recorded = Mutex<[HTTPRequest]>([])
    var requests: [HTTPRequest] { recorded.withLock { $0 } }

    init(_ replies: Reply...) { self.replies = Mutex(replies) }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        recorded.withLock { $0.append(request) }
        switch replies.withLock({ $0.removeFirst() }) {
        case .failure(let error): throw error
        case .response(let status, let headers, let chunks, let failure):
            let (body, continuation) = HTTPResponse.Body.makeStream()
            for chunk in chunks { continuation.yield(Data(chunk.utf8)) }
            continuation.finish(throwing: failure)
            return HTTPResponse(status: status, headers: headers, body: body)
        }
    }
}

/// Collects values from concurrent code.
final class Recorder<Value: Sendable>: Sendable {
    private let storage = Mutex<[Value]>([])
    var values: [Value] { storage.withLock { $0 } }
    func add(_ value: Value) { storage.withLock { $0.append(value) } }
}

/// A one-thread-per-connection HTTP server on localhost, for testing the real transport.
final class LocalServer: Sendable {
    struct Connection: Sendable {
        let socket: Int32
        let request: String

        /// Returns false once the client has gone.
        @discardableResult
        func write(_ text: String) -> Bool {
            let bytes = Array(text.utf8)
            #if canImport(Glibc)
                return send(socket, bytes, bytes.count, Int32(MSG_NOSIGNAL)) == bytes.count
            #else
                return send(socket, bytes, bytes.count, 0) == bytes.count
            #endif
        }
    }

    let url: URL
    private let listener: Int32

    init(_ handler: @escaping @Sendable (Connection) -> Void) {
        #if canImport(Glibc)
            let stream = Int32(SOCK_STREAM.rawValue)
        #else
            let stream = SOCK_STREAM
        #endif
        let listener = socket(AF_INET, stream, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                precondition(bind(listener, $0, length) == 0 && listen(listener, 16) == 0)
                precondition(getsockname(listener, $0, &length) == 0)
            }
        }
        self.listener = listener
        url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))")!

        Thread.detachNewThread {
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                #if canImport(Darwin)
                    var on: Int32 = 1
                    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                #endif
                Thread.detachNewThread {
                    handler(Connection(socket: client, request: Self.readRequest(client)))
                    close(client)
                }
            }
        }
    }

    deinit {
        shutdown(listener, Int32(SHUT_RDWR))
        close(listener)
    }

    private static func readRequest(_ client: Int32) -> String {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = recv(client, &buffer, buffer.count, 0)
            guard count > 0 else { break }
            data += buffer[..<count]
            let text = String(decoding: data, as: UTF8.self)
            guard let end = text.range(of: "\r\n\r\n") else { continue }
            let length =
                text[..<end.lowerBound].split(separator: "\r\n")
                .first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            if text[end.upperBound...].utf8.count >= length { break }
        }
        return String(decoding: data, as: UTF8.self)
    }
}

extension AsyncSequence {
    func collect() async throws -> [Element] {
        var elements: [Element] = []
        for try await element in self { elements.append(element) }
        return elements
    }
}
