import Foundation

/// A bounded, numeric projection. Never retain an information node or a comment.
public struct TextAmount: Sendable, Equatable {
    public let number: String
    public let unit: String
    public let bytes: Int64
    public let tolerance: Decimal

    public init?(number: String, unit: String) {
        let factors: [String:Int64] = ["MB": 1_000_000, "MiB": 1 << 20, "GB": 1_000_000_000,
                                       "GiB": 1 << 30, "TB": 1_000_000_000_000, "TiB": 1 << 40]
        guard let factor = factors[unit], let bytes = Amount.bytes(number, factor: factor) else { return nil }
        self.number = number
        self.unit = unit
        self.bytes = bytes
        let places = number.split(separator: ".").dropFirst().first?.count ?? 0
        tolerance = Decimal(factor) / (2 * pow(Decimal(10), places))
    }

    public var label: String { number + " " + unit }
}

public struct TextUsage: Sendable, Equatable, Error {
    public var total, used, remaining, upload, download: TextAmount?
    public init(remaining: TextAmount? = nil) { self.remaining = remaining }

    public var consistent: Bool {
        guard total != nil || used != nil || remaining != nil || (upload != nil && download != nil),
              total?.bytes != 0 else { return false }
        if let upload, let download {
            let sum = Decimal(upload.bytes) + Decimal(download.bytes)
            guard sum <= Decimal(Int64.max) else { return false }
            if let used, abs(Decimal(used.bytes) - sum) > max(used.tolerance, upload.tolerance, download.tolerance) {
                return false
            }
        }
        guard let total else { return true }
        if let remaining, remaining.bytes > total.bytes { return false }
        if let direct, direct.value > total.bytes { return false }
        if let direct, let remaining {
            let delta = Decimal(direct.value) + Decimal(remaining.bytes) - Decimal(total.bytes)
            return abs(delta) <= max(direct.tolerance, remaining.tolerance, total.tolerance)
        }
        return true
    }

    private var direct: (value: Int64, tolerance: Decimal)? {
        if let used { return (used.bytes, used.tolerance) }
        if let upload, let download, upload.bytes <= Int64.max - download.bytes {
            return (upload.bytes + download.bytes, max(upload.tolerance, download.tolerance))
        }
        return nil
    }

    public func matches(_ quota: Int64) -> Bool {
        guard consistent, quota > 0 else { return false }
        if let total, abs(Decimal(total.bytes) - Decimal(quota)) > total.tolerance { return false }
        if let remaining, let direct {
            let delta = Decimal(direct.value) + Decimal(remaining.bytes) - Decimal(quota)
            guard abs(delta) <= max(direct.tolerance, remaining.tolerance) else { return false }
        }
        return (remaining?.bytes ?? 0) <= quota && (direct?.value ?? 0) <= quota
    }

    public func usage(quota: Int64) -> Int64? {
        guard matches(quota) else { return nil }
        return direct?.value ?? remaining.map { quota - $0.bytes }
    }
}
