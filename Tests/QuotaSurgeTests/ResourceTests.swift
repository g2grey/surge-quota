import Foundation
import QuotaCore
import Testing
@testable import QuotaSurge

@Test func resourceListContainersAndPolicyPaths() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let link = "https://example.invalid/a%2Fb?x=1&y=2"
    let id = try #require(SubscriptionLink.resource(link))
    let policy = """
    {"key":"synthetic","type":"policy-group","path":"\(link)","ready":true,"updating":false,"updatedAt":1700000000}
    """
    let other = #"{"type":"rule-set","path":"https://example.invalid/rules","ready":true}"#
    func parse(_ text: String) throws -> [String:Date] {
        try ResourceEvents.parse(Data(text.utf8), now: now)
    }
    for key in ["defines", "resources", "result", "list"] {
        let events = try parse("{\"\(key)\":[\(other),\(policy)]}")
        #expect(events == [id: Date(timeIntervalSince1970: 1_700_000_000)])
    }
    #expect(try parse("{\"result\":{\"item\":\(policy)}}")[id] != nil)
    #expect(try parse("{\"defines\":[\(policy),\(policy)]}").isEmpty)
    #expect(try parse(#"{"defines":[]}"#).isEmpty)
    for invalid in [#"{"defines":null}"#, #"{"defines":[false]}"#, #"{"error":"failed","defines":[]}"#,
                    #"{"defines":{},"resources":[]}"#] {
        #expect(throws: SurgeError.incompatible) { try parse(invalid) }
    }
}

@Test func resourceIdentityAndEventValidation() throws {
    let link = "https://a.invalid/p%2Fx?a=1&b=2"
    let id = try #require(SubscriptionLink.resource(link))
    for changed in ["p%2fx?a=1&b=2", "p/x?a=1&b=2", "p%2Fx?b=2&a=1", "q?a=1&b=2"] {
        #expect(SubscriptionLink.resource("https://a.invalid/" + changed) != id)
    }
    #expect(SubscriptionLink.resource(link + "#fragment") == id)
    #expect(SubscriptionLink.resource("http://a.invalid") == nil)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let item = """
    {"type":"policy-group","url":"\(link)","ready":true,"updating":false,"updatedAt":1700000000}
    """
    func event(_ text: String) throws -> Date? {
        try ResourceEvents.parse(Data("{\"resources\":[\(text)]}".utf8), now: now)[id]
    }
    #expect(try event(item) == Date(timeIntervalSince1970: 1_700_000_000))
    #expect(try event(item + "," + item) == nil)
    for (a,b) in [("true","false"), ("false","true"), ("1700000000","true"), ("1700000000","0"),
                  ("1700000000","1800000001"), ("policy-group","rule"), ("url","other"),
                  ("\"ready\"", "\"error\":\"private\",\"ready\""), ("\"ready\"", "\"remote\":false,\"ready\"")] {
        #expect(try event(item.replacingOccurrences(of: a, with: b)) == nil)
    }
    #expect(throws: SurgeError.incompatible) { try ResourceEvents.parse(Data("{}".utf8), now: now) }
}
