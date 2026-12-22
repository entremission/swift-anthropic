import Foundation

enum RetryPolicy {
    /// Whether to retry a response with an error status.
    static func shouldRetry(status: Int, headers: HTTPHeaders) -> Bool {
        switch headers["x-should-retry"] {
        case "true": true
        case "false": false
        default: status == 408 || status == 409 || status == 429 || status >= 500
        }
    }

    /// How long to wait before retry number `retry`, counting from 0.
    static func delay(
        retry: Int, headers: HTTPHeaders?, now: Date = Date(), jitter: Double = .random(in: 0.75...1)
    ) -> Duration {
        if let seconds = headers.flatMap({ requestedDelay($0, now: now) }), seconds > 0 {
            return .seconds(min(seconds, 4_294_967))
        }
        return .seconds(min(0.5 * pow(2, Double(retry)), 8) * jitter)
    }

    private static func requestedDelay(_ headers: HTTPHeaders, now: Date) -> Double? {
        if let milliseconds = headers["retry-after-ms"].flatMap(Double.init) { return milliseconds / 1000 }
        guard let value = headers["retry-after"] else { return nil }
        if let seconds = Double(value) { return seconds }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value)?.timeIntervalSince(now)
    }
}
