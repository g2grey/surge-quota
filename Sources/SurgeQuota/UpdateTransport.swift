import Foundation

struct UpdateVersion: Sendable, Comparable {
    private let numbers: [Int]
    var text: String { numbers.map(String.init).joined(separator: ".") }

    init?(_ value: String) {
        guard value.utf8.count <= 3 * String(Int.max).count + 2 else { return nil }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let parsed = parts.compactMap { Int($0) }
        guard parsed.count == 3, parsed.allSatisfy({ $0 >= 0 }) else { return nil }
        numbers = parsed
        guard text == value else { return nil }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.numbers.lexicographicallyPrecedes(rhs.numbers)
    }
}

enum UpdateResult: Equatable, Sendable {
    case release(UpdateVersion)
    case limited(TimeInterval)
    case unavailable
}

/// No stored credentials, cookies, cache, account identifiers or executable downloads.
enum UpdateTransport {
    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    static func parse(_ data: Data) -> UpdateResult {
        guard let response = try? JSONDecoder().decode(Release.self, from: data),
              !response.draft, !response.prerelease, response.tag_name.hasPrefix("v"),
              let version = UpdateVersion(String(response.tag_name.dropFirst())) else { return .unavailable }
        return .release(version)
    }

    static func throttle(_ http: HTTPURLResponse, body: Data, now: Date) -> TimeInterval? {
        guard http.statusCode == 429 || http.statusCode == 403 else { return nil }
        let exhausted = http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
        let retry = http.value(forHTTPHeaderField: "Retry-After")
        guard http.statusCode == 429 || exhausted || retry != nil ||
                String(decoding: body, as: UTF8.self).lowercased().contains("rate limit") else { return nil }
        var wait: TimeInterval = 0
        if let retry {
            if let seconds = UInt64(retry) {
                wait = Double(seconds)
            } else {
                let format = DateFormatter()
                format.locale = Locale(identifier: "en_US_POSIX")
                format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                wait = format.date(from: retry)?.timeIntervalSince(now) ?? 0
            }
        }
        if exhausted, let text = http.value(forHTTPHeaderField: "X-RateLimit-Reset"), let epoch = UInt64(text) {
            wait = max(wait, Double(epoch) - now.timeIntervalSince1970)
        }
        return wait > 0 ? min(86_400, ceil(wait)) : 60
    }

    /// Only offline tests inject a URL protocol.
    static func fetch(protocolClasses: [AnyClass]? = nil) async -> UpdateResult {
        guard !Task.isCancelled,
              let endpoint = URL(string: "https://api.github.com/repos/g2grey/surge-quota/releases/latest")
        else { return .unavailable }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        if let protocolClasses { config.protocolClasses = protocolClasses }
        let session = URLSession(configuration: config, delegate: UpdateDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue("SurgeQuota", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            try Task.checkCancellation()
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == endpoint,
                  [200, 403, 429].contains(http.statusCode) else { return .unavailable }
            // A throttled endpoint may send a very large or incomplete error page.
            if let delay = throttle(http, body: Data(), now: Date()) { return .limited(delay) }
            let limit = 256 * 1024
            guard http.expectedContentLength <= Int64(limit) else { return .unavailable }
            var body = Data()
            for try await byte in stream {
                guard !Task.isCancelled, body.count < limit else { return .unavailable }
                body.append(byte)
            }
            guard !Task.isCancelled else { return .unavailable }
            if let delay = throttle(http, body: body, now: Date()) { return .limited(delay) }
            return http.statusCode == 200 ? parse(body) : .unavailable
        } catch {
            return .unavailable
        }
    }
}

private final class UpdateDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
