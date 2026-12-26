import Foundation
import CryptoKit

public func opaqueID(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}

public func tr(_ zh: String, _ en: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? zh : en
}

public enum VolumeUnit: String, Codable, Sendable, CaseIterable {
    case gib = "GiB", gb = "GB"
    public var bytes: Int64 { self == .gib ? 1_073_741_824 : 1_000_000_000 }
}

public struct Plan: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var name = ""
    public var shortName = ""
    public var quota: Int64 = 0
    public var unit: VolumeUnit = .gib
    public var day = 1
    public var hour = 0
    public var minute = 0
    public var timeZone = TimeZone.current.identifier
    public var prefixes: [String] = []
    public var groupIDs: Set<String> = []
    public var nodeIDs: Set<String> = []
    public var pinned = true
    public init() {}
}

public struct Node: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var groups: [String:String]
    public init(id: String, name: String, groups: [String:String] = [:]) {
        self.id = id
        self.name = name
        self.groups = groups
    }
}

public struct Counter: Sendable, Equatable {
    public var nodeID: String
    public var total: Int64
    public init(nodeID: String, total: Int64) { self.nodeID = nodeID; self.total = total }
}

public struct Sample: Sendable {
    public var date: Date
    public var nodes: [Node]
    public var counters: [String:Counter]
    public var unknown: Int
    public init(date: Date, nodes: [Node], counters: [String:Counter], unknown: Int = 0) {
        self.date = date
        self.nodes = nodes
        self.counters = counters
        self.unknown = unknown
    }
}

public enum MenuStyle: String, Codable, CaseIterable, Sendable {
    case progress, initials, stacked
}

public struct Reminders: Codable, Equatable, Sendable {
    public var enabled = false
    public var low = true
    public var fast = true
    public var empty = true
    public var lowPercent = 10
    public var fastPercent = 10
    public init() {}
}

public struct Options: Codable, Equatable, Sendable {
    public var style: MenuStyle = .progress
    public var reminders = Reminders()
    public var login = false
    public var cliWrite = false
    public init() {}

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        style = try fields.decode(MenuStyle.self, forKey: .style)
        reminders = try fields.decode(Reminders.self, forKey: .reminders)
        login = try fields.decode(Bool.self, forKey: .login)
        cliWrite = try fields.decodeIfPresent(Bool.self, forKey: .cliWrite) ?? false
    }
}

public struct Notice: Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case low, fast, empty }
    public var planID: UUID
    public var kind: Kind
    public init(planID: UUID, kind: Kind) { self.planID = planID; self.kind = kind }
}
