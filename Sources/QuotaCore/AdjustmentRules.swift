import Foundation

public struct AdjustmentRules: Sendable {
    public enum Action: Equatable, Sendable {
        case ignore, review, increase(Int64)
    }

    public let quota: Int64
    public var limit: Int64 { quota / 100 }
    public var ignore: Int64 { min(10_000_000, limit) }
    public init(quota: Int64) { self.quota = quota }

    public static func eligible(_ update: Date, cycle: Cycle, now: Date, calibrated: Date?) -> Bool {
        cycle.start.addingTimeInterval(3600) < update && update < cycle.end &&
        update <= now && now < cycle.end && update > (calibrated ?? cycle.start)
    }

    /// Inputs are validated, capped byte counts. Never infer the size of an overage.
    public func compare(_ local: Int64, _ provider: Int64, suspicious: Bool = false) -> Action {
        guard quota > 0, (0...quota).contains(local), (0...quota).contains(provider) else { return .review }
        if local == quota || provider == quota { return local == provider ? .ignore : .review }
        let delta = provider - local
        if abs(delta) <= ignore { return .ignore }
        guard !suspicious, delta > 0, delta <= limit else { return .review }
        return .increase(delta)
    }
}

/// The comparison stays anchored to the response. Only the confirmed post-response
/// bytes advance to the commit sample. This value never enters the state file.
public struct AutomaticReading: Sendable {
    public let id: UUID
    public let grant: AutoGrant
    public let update: Date
    public var checked: Date { anchor.date }
    public let expiry: Date?
    public let local, provider, advanced: Int64
    public let anchor, sample: Sample

    public init(id: UUID, grant: AutoGrant, update: Date, anchor: Sample, expiry: Date?,
                local: Int64, provider: Int64, advanced: Int64, sample: Sample) {
        self.id = id
        self.grant = grant
        self.update = update
        self.anchor = anchor
        self.expiry = expiry
        self.local = local
        self.provider = provider
        self.advanced = advanced
        self.sample = sample
    }
}
