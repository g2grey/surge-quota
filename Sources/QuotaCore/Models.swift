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

/// Stored in device-independent sRGB. Optional cosmetic data must never make a
/// valid metering ledger unreadable, even if a color is malformed.
public struct PlanAppearance: Codable, Equatable, Sendable {
    public var bar: String?
    /// Preserve both variants when detaching a plan from an adaptive theme.
    public var darkBar: String?
    public var menuBar: String?
    public var text: String?
    public var followsBar: Bool

    public init(bar: String? = nil, darkBar: String? = nil, menuBar: String? = nil,
                text: String? = nil, followsBar: Bool = true) {
        self.bar = bar
        self.darkBar = bar == nil ? nil : darkBar
        self.menuBar = menuBar
        self.text = text
        self.followsBar = followsBar
    }

    private static func isHex(_ value: String) -> Bool {
        value.utf8.count == 6 && value.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    var valid: Bool {
        [bar, darkBar, menuBar, text].compactMap { $0 }.allSatisfy(Self.isHex)
    }

    public init(from decoder: Decoder) throws {
        let fields = try? decoder.container(keyedBy: CodingKeys.self)
        func color(_ key: CodingKeys) -> String? {
            guard let hex = try? fields?.decode(String.self, forKey: key),
                  Self.isHex(hex) else { return nil }
            return hex.uppercased()
        }
        self.init(bar: color(.bar), darkBar: color(.darkBar), menuBar: color(.menuBar), text: color(.text),
                  followsBar: (try? fields?.decode(Bool.self, forKey: .followsBar)) ?? true)
    }
}

public struct Plan: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var name = ""
    public var shortName = ""
    public var quota: Int64 = 0
    public var unit: VolumeUnit = .gib
    public var day = 1
    /// Absent in monthly plans, including every pre-1.3 ledger.
    public var fixedReset: FixedReset?
    public var hour = 0
    public var minute = 0
    public var timeZone = TimeZone.current.identifier
    public var prefixes: [String] = []
    public var groupIDs: Set<String> = []
    public var nodeIDs: Set<String> = []
    public var pinned = true
    public var appearance: PlanAppearance?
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

public enum ColorTheme: String, Codable, CaseIterable, Sendable {
    case system, celadon, tide, dusk, custom
}

public struct Options: Codable, Equatable, Sendable {
    public var style: MenuStyle = .progress
    public var reminders = Reminders()
    public var login = false
    public var cliWrite = false
    public var warningColors = true
    public var checkUpdates = false
    public var theme: ColorTheme = .celadon
    public var customColors = PlanAppearance()
    private var themeSlots: [UUID: Int] = [:]
    public init() {}

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        style = try fields.decode(MenuStyle.self, forKey: .style)
        reminders = try fields.decode(Reminders.self, forKey: .reminders)
        login = try fields.decode(Bool.self, forKey: .login)
        cliWrite = try fields.decodeIfPresent(Bool.self, forKey: .cliWrite) ?? false
        warningColors = (try? fields.decode(Bool.self, forKey: .warningColors)) ?? true
        checkUpdates = (try? fields.decode(Bool.self, forKey: .checkUpdates)) ?? false
        // Upgrades keep the previous dynamic system colors, including for unstyled plans.
        theme = (try? fields.decode(ColorTheme.self, forKey: .theme)) ?? .system
        customColors = (try? fields.decode(PlanAppearance.self, forKey: .customColors)) ?? PlanAppearance()
        themeSlots = (try? fields.decode([UUID:Int].self, forKey: .themeSlots))?.filter {
            (0..<3).contains($0.value)
        } ?? [:]
    }

    /// Colors follow the plan's identity across reordering, deletion, and theme changes.
    public mutating func syncThemeSlots(_ plans: [Plan]) {
        let ids = Set(plans.map(\.id))
        themeSlots = themeSlots.filter { ids.contains($0.key) }
        var counts = slotCounts
        for plan in plans where themeSlots[plan.id] == nil {
            let slot = Self.nextSlot(counts)
            themeSlots[plan.id] = slot
            counts[slot] += 1
        }
    }

    public func themeSlot(for id: UUID) -> Int {
        themeSlots[id] ?? Self.nextSlot(slotCounts)
    }

    private var slotCounts: [Int] {
        themeSlots.values.reduce(into: [0, 0, 0]) { $0[$1] += 1 }
    }

    private static func nextSlot(_ counts: [Int]) -> Int {
        counts.indices.min { counts[$0] < counts[$1] } ?? 0
    }
}

public struct Notice: Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case low, fast, empty }
    public var planID: UUID
    public var kind: Kind
    public init(planID: UUID, kind: Kind) { self.planID = planID; self.kind = kind }
}
