import Foundation
import QuotaCore

/// Drop all resource metadata except an exact HTTPS identity and its successful update.
enum ResourceEvents {
    static func parse(_ data: Data, now: Date) throws -> [String:Date] {
        typealias Row = [String:Any]
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Row,
              root["error"] == nil, let list = root["defines"] ?? root["resources"] ?? root["result"] ?? root["list"]
        else { throw SurgeError.incompatible }
        let rows: [Row]
        if let array = list as? [Row] { rows = array }
        else if root["defines"] == nil, let map = list as? [String:Row] { rows = Array(map.values) }
        else { throw SurgeError.incompatible }

        func flag(_ value: Any?) -> Bool? {
            guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
            return n.boolValue
        }
        var seen = Set<String>()
        var events = [String:Date]()
        for row in rows where row["type"] as? String == "policy-group" {
            guard let address = (row["url"] ?? row["remoteURL"] ?? row["path"]) as? String,
                  let resource = SubscriptionLink.resource(address) else { continue }
            guard seen.insert(resource).inserted else { events[resource] = nil; continue }
            guard flag(row["ready"]) == true, flag(row["updating"]) == false,
                  ["remote", "isRemote"].allSatisfy({ row[$0] == nil || flag(row[$0]) == true }),
                  ["error", "lastError"].allSatisfy({ row[$0] == nil || row[$0] is NSNull || row[$0] as? String == "" }),
                  let seconds = row["updatedAt"] as? NSNumber, CFGetTypeID(seconds) != CFBooleanGetTypeID(),
                  seconds.doubleValue > 0, seconds.doubleValue <= now.timeIntervalSince1970 else { continue }
            events[resource] = Date(timeIntervalSince1970: seconds.doubleValue)
        }
        return events
    }
}
