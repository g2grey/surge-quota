import Foundation
import XCTest
@testable import SurgeQuota

private class UpdateStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        XCTAssertEqual(request.url?.absoluteString, "https://api.github.com/repos/g2grey/surge-quota/releases/latest")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "SurgeQuota")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.timeoutInterval, 8)
        let url = request.url!
        if self is Offline { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
        if self is Wait { return }
        if self is Redirect {
            let other = URL(string: "https://other.invalid/")!
            let http = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                       headerFields: ["Location": other.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: other), redirectResponse: http)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let status = self is Limit ? 429 : 200
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Retry-After":"120"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if self is Stall { return }
        var body = Data(#"{"tag_name":"v1.10.0","draft":false,"prerelease":false,"html_url":"https://other.invalid/"}"#.utf8)
        if self is Huge { body.append(Data(repeating: 32, count: 262_145 - body.count)) }
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class Limit: UpdateStub, @unchecked Sendable {}
private final class Wait: UpdateStub, @unchecked Sendable {}
private final class Stall: UpdateStub, @unchecked Sendable {}
private final class Offline: UpdateStub, @unchecked Sendable {}
private final class Redirect: UpdateStub, @unchecked Sendable {}
private final class Huge: UpdateStub, @unchecked Sendable {}

@MainActor
final class UpdateTransportTests: XCTestCase {
    func testStrictVersionsAndFixedLink() throws {
        let v = try XCTUnwrap(UpdateVersion("1.10.0"))
        XCTAssertGreaterThan(v, try XCTUnwrap(UpdateVersion("1.9.0")))
        XCTAssertEqual(UpdateChecker.releaseURL("1.10.0")?.absoluteString,
                       "https://github.com/g2grey/surge-quota/releases/tag/v1.10.0")
        for version in ["1.2", "v1.2.3", "01.2.3", "1..3", "1.0.3.0", "2.0.0-rc1", "2.0.0+build",
                        "0.0.1\n", "1.0.0/a", "-0.0.1", "+0.0.1", "1.1.١", "9999999999999999999999.0.0"] {
            XCTAssertNil(UpdateChecker.releaseURL(version))
        }
        for body in [
            #"{"tag_name":"1.2.3","draft":false,"prerelease":false}"#,
            #"{"tag_name":"v01.2.3","draft":false,"prerelease":false}"#,
            #"{"tag_name":"v1.2.3-rc.1","draft":false,"prerelease":false}"#,
            #"{"tag_name":"v1.2.3","draft":true,"prerelease":false}"#,
            #"{"tag_name":"v1.2.3","draft":false,"prerelease":true}"#,
            #"{"tag_name":"v1.2.3","draft":false}"#
        ] {
            XCTAssertEqual(UpdateTransport.parse(Data(body.utf8)), .unavailable)
        }
    }

    func testLimitDeadlineAndErrors() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        func delay(_ code: Int, _ fields: [String:String], body: String = "") -> TimeInterval? {
            let response = HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: code,
                                           httpVersion: nil, headerFields: fields)!
            return UpdateTransport.throttle(response, body: Data(body.utf8), now: now)
        }
        XCTAssertNil(delay(403, [:]))
        XCTAssertEqual(delay(429, [:]), 60)
        XCTAssertEqual(delay(403, [:], body: #"{"message":"secondary rate limit"}"#), 60)
        XCTAssertEqual(delay(403, ["X-RateLimit-Remaining":"0","X-RateLimit-Reset":"2000000200","Retry-After":"80"]), 200)
        XCTAssertEqual(delay(403, ["X-RateLimit-Remaining":"0","X-RateLimit-Reset":"2000000020","Retry-After":"80"]), 80)
        XCTAssertEqual(delay(429, ["Retry-After": "Wed, 18 May 2033 03:34:40 GMT"]), 80)
        XCTAssertEqual(delay(429, ["retry-after":"bad-value"]), 60)
        XCTAssertEqual(delay(429, ["retry-after":"999999999"]), 86400)
        XCTAssertNil(delay(500, ["Retry-After":"2"]))
    }

    func testFixedRequestRedirectFailureTimeoutAndLimit() async throws {
        let valid = await UpdateTransport.fetch(protocolClasses: [UpdateStub.self])
        XCTAssertEqual(valid, .release(try XCTUnwrap(UpdateVersion("1.10.0"))))
        let throttled = await UpdateTransport.fetch(protocolClasses: [Limit.self])
        XCTAssertEqual(throttled, .limited(120))
        for stub in [Redirect.self, Offline.self, Huge.self] as [UpdateStub.Type] {
            let result = await UpdateTransport.fetch(protocolClasses: [stub])
            XCTAssertEqual(result, .unavailable)
        }
        for stub in [Wait.self, Stall.self] as [UpdateStub.Type] {
            let task = Task { await UpdateTransport.fetch(protocolClasses: [stub]) }
            try await Task.sleep(for: .milliseconds(20))
            let start = ContinuousClock.now
            task.cancel()
            let result = await task.value
            XCTAssertEqual(result, .unavailable)
            XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        }
    }
}
