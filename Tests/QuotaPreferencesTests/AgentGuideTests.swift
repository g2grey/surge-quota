import XCTest
import QuotaCore
@testable import QuotaPreferences

final class AgentGuideTests: XCTestCase {
    func testOnlyStaticLocationAndOneReadOnlyCommandPerGuide() {
        for chinese in [true, false] {
            for guide in [AgentGuide.add, .check] {
                let path = "/Applications/Surge Quota.app/Contents/MacOS/SurgeQuota"
                let text = guide.prompt(at: path, chinese: chinese)
                XCTAssertEqual(text.components(separatedBy: path).count, 2)
                XCTAssertEqual(text.components(separatedBy: "--json").count, 2)
                XCTAssertEqual(text.contains("discover --json"), guide == .add)
                XCTAssertEqual(text.contains("status --redacted --json"), guide == .check)
                XCTAssertFalse(text.contains("status --json"))
                XCTAssertTrue(text.contains(chinese ? (guide == .add ? "所有候选来源" : "全部已保存套餐") :
                                              (guide == .add ? "all candidate" : "all saved plan numbers")))
                XCTAssertTrue(text.contains(chinese ? "查一次本机摘要" : "Check once"))
                XCTAssertTrue(text.contains(chinese ? "云端" : "cloud"))
                XCTAssertTrue(text.contains(chinese ? "不要排错" : "Do not troubleshoot"))
                if guide == .add { XCTAssertTrue(text.contains(chinese ? "最低版本" : "minimum version")) }
                XCTAssertTrue(text.contains(chinese ? "留空" : "blank"))
                for location in [nil, "/Users/private/Applications/App", "/Applications/Bad $(echo private).app", path + "2"] {
                    let manual = guide.prompt(at: location, chinese: chinese)
                    XCTAssertFalse(manual.contains("private"))
                    XCTAssertFalse(manual.contains("--json"))
                    XCTAssertFalse(manual.contains(path))
                }
            }
        }
    }

    func testPreviewAndRequestShareHostValidation() {
        XCTAssertEqual(SubscriptionLink.host(" https://quota.example:8443/p/secret?q=token#p "), "quota.example")
        XCTAssertEqual(SubscriptionLink.host("https://quota.example/?to=https://other.example"), "quota.example")
        for invalid in ["http://example.com", "https://a:b@quota.example", "https://a@quota.example",
                        "https://", "https://one%2Fsecret.example", "https://one.example/\nprivate",
                        "https://one.example/" + String(repeating: "x", count: 8200)] {
            XCTAssertNil(SubscriptionLink.parse(invalid))
            XCTAssertNil(SubscriptionLink.host(invalid))
        }
    }
}
