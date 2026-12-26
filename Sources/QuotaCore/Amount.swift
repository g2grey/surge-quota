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
        var amount = Decimal(bytes) / Decimal(factor)
        var result = Decimal()
        NSDecimalRound(&result, &amount, places, .plain)
        return NSDecimalNumber(decimal: result).stringValue
    }

    public static func display(_ bytes: Int64, in unit: VolumeUnit) -> String {
        "\(QuotaText.volume(bytes, unit: unit)) \(unit.rawValue)"
    }
}
