import Foundation
import Synchronization

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// The default transport. It uses a session delegate because `URLSession.bytes(for:)` doesn't exist on Linux.
///
/// Received data is buffered without a limit when the body is read more slowly than it arrives.
/// Redirects to another origin are not followed, so that credentials and prompts stay with the host
/// they were sent to; the 3xx response is returned instead.
public final class URLSessionTransport: HTTPTransport {
    /// Shared by all transports and never invalidated: on Linux, Foundation crashes when a session that has made
    /// HTTPS requests is torn down. Sharing it also lets clients reuse each other's connections.
    private static let delegate = SessionDelegate()
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        // The default of 6 would make further requests wait behind long-running streams.
        configuration.httpMaximumConnectionsPerHost = 100
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }()

    public init() {}

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var request = request
        var response = try await sendOnce(request)
        for _ in 0..<10 {
            guard let url = Self.redirect(of: request, by: response) else { break }
            request.url = url
            response = try await sendOnce(request)
        }
        return response
    }

    /// Where to repeat a request, or nil if the response is final.
    ///
    /// `URLSession` could follow redirects itself, but on Linux it then sends an empty body.
    private static func redirect(of request: HTTPRequest, by response: HTTPResponse) -> URL? {
        switch response.status {
        case 307, 308: break
        case 301, 302: guard request.method == "GET" else { return nil }
        default: return nil
        }
        guard let location = response.headers["location"],
            let url = URL(string: location, relativeTo: request.url)?.absoluteURL
        else { return nil }
        return origin(url) == origin(request.url) ? url : nil
    }

    private static func origin(_ url: URL) -> [String?] {
        let scheme = url.scheme?.lowercased()
        return [scheme, url.host?.lowercased(), String(url.port ?? (scheme == "https" ? 443 : 80))]
    }

    private func sendOnce(_ request: HTTPRequest) async throws -> HTTPResponse {
        try Task.checkCancellation()

        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        urlRequest.timeoutInterval = request.timeout / .seconds(1)
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }

        let task = Self.session.dataTask(with: urlRequest)
        let exchange = Exchange(task: task)
        Self.delegate.add(exchange)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if exchange.start(continuation) { task.resume() } else { Self.delegate.remove(task) }
            }
        } onCancel: {
            exchange.finish(throwing: CancellationError())
            task.cancel()
        }
    }
}

/// One request and its response.
private final class Exchange: Sendable {
    private enum State {
        case created
        case waiting(CheckedContinuation<HTTPResponse, any Error>)
        case receiving(HTTPResponse.Body.Continuation)
        case finished((any Error)?)
    }

    let task: URLSessionDataTask
    private let state = Mutex(State.created)

    init(task: URLSessionDataTask) {
        self.task = task
    }

    /// Returns false, having resumed the continuation, when the exchange was cancelled first.
    func start(_ continuation: CheckedContinuation<HTTPResponse, any Error>) -> Bool {
        let failure: (any Error)? = state.withLock { state in
            if case .finished(let error) = state { return error ?? CancellationError() }
            state = .waiting(continuation)
            return nil
        }
        if let failure { continuation.resume(throwing: failure) }
        return failure == nil
    }

    func receive(status: Int, headers: HTTPHeaders) {
        let (body, bodyContinuation) = HTTPResponse.Body.makeStream()
        // Runs when the reader is cancelled or drops the body, and also after a normal end.
        bodyContinuation.onTermination = { [task] in
            if case .cancelled = $0 { task.cancel() }
        }
        let waiting: CheckedContinuation<HTTPResponse, any Error>? = state.withLock { state in
            guard case .waiting(let continuation) = state else { return nil }
            state = .receiving(bodyContinuation)
            return continuation
        }
        waiting?.resume(returning: HTTPResponse(status: status, headers: headers, body: body))
    }

    func receive(_ data: Data) {
        let body: HTTPResponse.Body.Continuation? = state.withLock {
            if case .receiving(let body) = $0 { body } else { nil }
        }
        body?.yield(data)
    }

    func finish(throwing error: (any Error)?) {
        let previous = state.withLock { state in
            defer { if case .finished = state {} else { state = .finished(error) } }
            return state
        }
        switch previous {
        case .waiting(let continuation):
            continuation.resume(
                throwing: error ?? AnthropicError.connection("The connection closed without a response."))
        case .receiving(let body):
            body.finish(throwing: error)
        case .created, .finished:
            break
        }
    }
}

private final class SessionDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private let exchanges = Mutex<[Int: Exchange]>([:])

    func add(_ exchange: Exchange) {
        exchanges.withLock { $0[exchange.task.taskIdentifier] = exchange }
    }

    @discardableResult
    func remove(_ task: URLSessionTask) -> Exchange? {
        exchanges.withLock { $0.removeValue(forKey: task.taskIdentifier) }
    }

    private func exchange(for task: URLSessionTask) -> Exchange? {
        exchanges.withLock { $0[task.taskIdentifier] }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let response = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        var headers = HTTPHeaders()
        for (name, value) in response.allHeaderFields {
            if let name = name as? String { headers[name] = "\(value)" }
        }
        exchange(for: dataTask)?.receive(status: response.statusCode, headers: headers)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        exchange(for: dataTask)?.receive(data)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        remove(task)?.finish(
            throwing: error.map { error in
                switch (error as? URLError)?.code {
                case .cancelled: CancellationError()
                case .timedOut: AnthropicError.timeout
                default: AnthropicError.connection(error.localizedDescription)
                }
            })
    }
}
