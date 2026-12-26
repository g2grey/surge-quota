import Foundation
import Testing
@testable import QuotaSurge

private final class TestSubscriptionProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        #expect(url.host == "example.invalid", "A redirect must not initiate another request")
        let status = Int(url.lastPathComponent) ?? 200
        if url.path == "/wait" { return }
        if url.path == "/failure" {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLErrorKey: url]))
            return
        }
        var fields = ["sUBScription-Userinfo": "total=100", "profile-title": "Example"]
        if status == 302 { fields["Location"] = "https://other.invalid/" }
        guard let header = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: fields) else { return }
        if status == 302, let redirect = URL(string: "https://other.invalid/200") {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: redirect), redirectResponse: header)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didReceive: header, cacheStoragePolicy: .notAllowed)
        if url.path == "/stream" {
            client?.urlProtocol(self, didLoad: Data("pending".utf8))
            return
        }
        let body = url.path == "/large" ? Data(repeating: 0, count: 4 * 1024 * 1024 + 1)
            : Data("\(request.httpMethod ?? "")|\(request.value(forHTTPHeaderField: "User-Agent") ?? "")".utf8)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func stubFetch(_ address: String) async throws -> SubscriptionResponse {
    let url = try #require(URL(string: address))
    return try await SubscriptionTransport.fetch(url, protocolClasses: [TestSubscriptionProtocol.self])
}

@Test func subscriptionReadsOnlyExpectedHeaders() async throws {
    let result = try await stubFetch("https://example.invalid/200?key=synthetic")
    #expect(result.userInfo == "total=100")
    #expect(result.title == "Example")
    #expect(String(decoding: result.body, as: UTF8.self) == "GET|Surge Mac/6.13.1")
}

@Test(arguments: ["http://example.invalid/", "https://someone@example.invalid/", "file:///tmp/",
                  "https://example.invalid/302", "https://example.invalid/403", "https://example.invalid/large",
                  "https://example.invalid/failure?key=synthetic"])
func subscriptionRejectsUnsafeAndFailedResponses(_ address: String) async throws {
    await #expect(throws: SubscriptionTransport.Failure.self) { try await stubFetch(address) }
}

@Test(arguments: ["wait", "stream"]) func subscriptionCancellationIsPreserved(_ path: String) async throws {
    let task = Task { try await stubFetch("https://example.invalid/\(path)") }
    try await Task.sleep(for: .milliseconds(25))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
}
