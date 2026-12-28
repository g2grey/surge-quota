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

@Test func textOnlySuggestionsRequireConsistentLabeledAmounts() throws {
    func parse(_ fields: [String], _ header: String? = nil) throws -> SubscriptionPayload {
        let body = (["Edge"] + fields).map { $0 + " = ss, proxy.invalid, 443" }.joined(separator: "\n")
        return try SubscriptionPayload(body: Data(body.utf8), userInfo: header, title: nil)
    }
    for label in ["剩余流量 80 GiB", "剩餘流量：８０ ＧｉＢ", "80 GiB left"] {
        let value = try parse([label])
        #expect(value.used == nil)
        #expect(value.suggestion?.usage(quota: 100 << 30) == 20 << 30)
        #expect(value.suggestion?.usage(quota: 79 << 30) == nil)
    }
    #expect(try parse(["Used 20 GiB / 100 GiB"]).suggestion?.total?.bytes == 100 << 30)
    #expect(try parse(["Upload 1,234.5 MB", "下載 1 GB"]).suggestion?.usage(quota: 3_000_000_000) == 2_234_500_000)
    for fields in [["20 GB / 100 GB"], ["20 GiB/s left"], ["Node 2"], ["Restante 80 GB"], ["Used 1,2 GB"],
                   ["Used 1 TB x2"], ["Used 5%"], ["Used 1 GB", "已用 2 GB"], ["Used 1 GB / 5 GB", "3 GB left"]] {
        #expect(try parse(fields).suggestion == nil)
    }
    for header in ["total=1;total=1", "upload=2;download=-1", "upload=0;upload=0", "total=100.0"] {
        #expect(try parse(["Used 4 GiB"], header).suggestion == nil)
    }
    let valid = try parse(["Used 4 GiB", "已用 2 GB"], "DOWNLOAD = 2; other=1; Upload=3; TOTAL=10")
    #expect(valid.used == 5 && valid.suggestion == nil)
    #expect(try parse(["Used 4 GB / 10 GB"], "total=10737418240").suggestion == nil)
}

@Test func sectionedCommentsAndMergedHeaders() throws {
    let body = Data("""
    # Used 8 GB
    [General]
    ; Used 7 GB
    [Proxy]
    // Used 2 GB
    Edge = ss, edge.invalid, 123
    [Rule]
    # Used 6 GB
    """.utf8)
    let result = try SubscriptionPayload(body: body, userInfo: nil, title: nil)
    #expect(result.suggestion?.usage(quota: 9_000_000_000) == 2_000_000_000)
    let merged = try SubscriptionPayload(body: body, userInfo: "total=9; upload=1, download=2", title: nil)
    #expect(merged.used == nil && merged.suggestion == nil)
}
