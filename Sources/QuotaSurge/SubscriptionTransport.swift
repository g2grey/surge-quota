import Foundation

/// Raw subscription data is only valid for the current, user-initiated import.
struct SubscriptionResponse: Sendable {
    let body: Data
    let userInfo: String?
    let title: String?
}

enum SubscriptionTransport {
    enum Failure: Error { case invalidLink, unavailable, tooLarge }

    static func fetch(_ url: URL) async throws -> SubscriptionResponse {
        try await fetch(url, protocolClasses: nil)
    }

    // URLProtocol injection is used only by offline tests.
    static func fetch(_ url: URL, protocolClasses: [AnyClass]?) async throws -> SubscriptionResponse {
        try Task.checkCancellation()
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.absoluteString.utf8.count <= 8192 else {
            throw Failure.invalidLink
        }

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        if let protocolClasses { config.protocolClasses = protocolClasses }
        let session = URLSession(configuration: config, delegate: SubscriptionDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Surge Mac/6.13.1", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw Failure.unavailable
            }
            // A missing or compressed Content-Length cannot be trusted as an upper bound.
            let limit = 4 * 1024 * 1024
            guard http.expectedContentLength <= Int64(limit) else { throw Failure.tooLarge }
            var body = Data()
            for try await byte in stream {
                guard body.count < limit else { throw Failure.tooLarge }
                body.append(byte)
            }
            try Task.checkCancellation()
            return SubscriptionResponse(body: body, userInfo: http.value(forHTTPHeaderField: "Subscription-Userinfo"),
                                        title: http.value(forHTTPHeaderField: "Profile-Title"))
        } catch let failure as Failure {
            throw failure
        } catch {
            try Task.checkCancellation()
            // Foundation errors can contain a complete URL and access token.
            throw Failure.unavailable
        }
    }
}

private final class SubscriptionDelegate: NSObject, URLSessionTaskDelegate {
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
