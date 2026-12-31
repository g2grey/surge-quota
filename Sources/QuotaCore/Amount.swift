import Foundation

/// Keep text editing separate from the ledger. Ten decimal places resolve one
/// byte in both units, even after toggling units several times.
public enum Amount {
    public static func bytes(_ input: String, factor: Int64) -> Int64? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 28,
              text.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
              text.contains(where: \.isNumber), text.filter({ $0 == "." }).count <= 1,
              let decimal = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var product = decimal * Decimal(factor)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &product, 0, .plain)
        guard rounded >= 0, rounded <= Decimal(Int64.max),
              rounded != 0 || decimal == 0 else { return nil }
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    public static func text(_ bytes: Int64, factor: Int64, places: Int = 10) -> String {
        rounded(Decimal(bytes) / Decimal(factor), places: places).text
    }

    private static func rounded(_ value: Decimal, places: Int) -> (text: String, exact: Bool) {
        var amount = value
        var result = Decimal()
        NSDecimalRound(&result, &amount, places, .plain)
        return (NSDecimalNumber(decimal: result).stringValue, result == value)
    }

    static func volume(_ bytes: Decimal, in unit: VolumeUnit) -> String {
        let value = bytes / Decimal(unit.bytes)
        return value > 0 && value * 100 < 1 ? "<0.01" : rounded(value, places: 2).text
    }

    public static func display(_ bytes: Int64, in unit: VolumeUnit) -> String {
        "\(QuotaText.volume(bytes, unit: unit)) \(unit.rawValue)"
    }

    public static func difference(_ delta: Int64, in unit: VolumeUnit) -> String {
        guard delta != 0 else { return tr("无差额", "No difference") }
        let sign = delta > 0 ? "+" : "−"
        return sign + adjustmentMagnitude(delta.magnitude, in: unit).text
    }

    package static func adjustmentMagnitude(_ bytes: UInt64, in unit: VolumeUnit) -> (text: String, exact: Bool) {
        let (factor, suffix): (Int64, String)
        if bytes >= unit.bytes {
            (factor, suffix) = (unit.bytes, unit.rawValue)
        } else {
            (factor, suffix) = unit == .gib ? (1_048_576, "MiB") : (1_000_000, "MB")
        }
        let value = Decimal(bytes) / Decimal(factor)
        if bytes > 0 && value * 100 < 1 {
            return (tr("不足 0.01", "<0.01") + " " + suffix, false)
        }
        let amount = rounded(value, places: 2)
        return ("\(amount.text) \(suffix)", amount.exact)
    }
}
