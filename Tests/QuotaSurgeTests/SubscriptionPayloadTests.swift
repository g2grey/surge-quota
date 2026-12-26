import Foundation
import Testing
@testable import QuotaSurge

private func payload(_ header: String?, title: String? = nil) throws -> SubscriptionPayload {
    try SubscriptionPayload(body: Data("Bay = ss, proxy.invalid, 443, password=not-a-secret".utf8),
                            userInfo: header, title: title)
}

@Test func subscriptionKeepsOnlyProxyNamesAndValidatedUsage() throws {
    let data = Data("""
    \u{FEFF}#!MANAGED-CONFIG https://example.invalid/example
    [General]
    test = ss, proxy.invalid, 80
    [Proxy]
    # Skip = http, proxy.invalid, 443
    // Other = ss, proxy.invalid, 443
    North [1] = ss, proxy.invalid, 443, password=secret
    North [1] = ss, proxy.invalid, 443, password=secret
    Coast = trojan, proxy.invalid, 443
    DIRECT = https, proxy.invalid, 443
    Relay = direct
    [Proxy Group]
    All = select, policy-path=https://example.invalid/more
    [Rule]
    More = ss, proxy.invalid, 80
    """.utf8)
    let result = try SubscriptionPayload(body: data, userInfo: "TOTAL = 100; upload=12; Download = 38; expire=1234",
                                         title: "base64:" + Data("北岸".utf8).base64EncodedString())
    #expect(result.names == ["North [1]", "Coast"])
    #expect(result.title == "北岸")
    #expect(result.quota == 100)
    #expect(result.used == 50)
    #expect(!result.overLimit)
}

@Test func subscriptionBoundsUsageWithoutOverflow() throws {
    for upload in ["51", String(Int64.max)] {
        let result = try payload("total=100; upload=\(upload); download=50")
        #expect(result.used == 100)
        #expect(result.overLimit)
    }
    let full = try payload("total=100;upload=100;download=0")
    #expect(!full.overLimit)
    #expect(full.used == 100)
    #expect(try payload("total=100;upload=0;download=0").used == 0)
}

@Test func subscriptionNeverInventsMissingValues() throws {
    for header in ["total=100; upload=2", "total=100; upload=2; download=-1",
                   "total=100; upload=1; upload=5; download=2", "upload=2; download=0; total=0",
                   "total=99999999999999999999999; upload=2; download=3", "expire=12"] {
        #expect(try payload(header).used == nil)
    }
    #expect(try payload("total=100").quota == 100)
    #expect(try payload(nil).names == ["Bay"])
}

@Test func subscriptionRejectsNonProxyDocuments() {
    for text in ["", "<html>Sign in</html>", "proxy = select, one, two", "Proxy = direct", "[Rule]\nTest = http, p.invalid, 443",
                 "item = bogus, args, args", "[Proxy Group]\nOne = select, policy-path=https://example.invalid/private"] {
        #expect(throws: SurgeError.incompatible) {
            try SubscriptionPayload(body: Data(text.utf8), userInfo: "total=100", title: nil)
        }
    }
}

@Test func subscriptionTitlesAreSuggestionsOnly() throws {
    let link = "https://example.invalid/private"
    for title in [link, "base64:" + Data(link.utf8).base64EncodedString(), "base64:!!", "A\nB",
                  "a\u{202E}b", "secret=value", "Bay", String(repeating: "a", count: 100)] {
        #expect(try payload(nil, title: title).title == nil)
    }
    #expect(try payload(nil, title: "  North Bay ").title == "North Bay")
}
