import Foundation
import QuotaCore

enum TextExtractor {
    private typealias Field = WritableKeyPath<TextUsage, TextAmount?>
    private static func field(_ label: String) -> Field? {
        switch label.lowercased().filter({ !$0.isWhitespace }) {
        case "已用", "已用流量", "已使用", "已使用流量", "used", "usage", "dataused": \.used
        case "剩余", "剩餘", "剩余流量", "剩餘流量", "left", "remaining", "dataleft", "dataremaining": \.remaining
        case "总额", "總額", "总流量", "總流量", "总额度", "總額度", "total", "allowance": \.total
        case "上传", "上傳", "上传流量", "上傳流量", "upload", "uploaded": \.upload
        case "下载", "下載", "下载流量", "下載流量", "download", "downloaded": \.download
        default: nil
        }
    }

    // Match the entire label. A speed, date, link or arbitrary suffix invalidates it.
    private static let amount = #"([0-9]{1,18}|[0-9]{1,3}(?:,[0-9]{3}){1,5})(\.[0-9]{1,9})?\s*([MGT]i?B)"#
    private static let pattern = try! NSRegularExpression(
        pattern: #"^([\p{L} ]{0,20}):?\s*"# + amount + #"\s*([\p{L} ]{0,20})(?:\s*/\s*"# + amount + #")?$"#
    )

    static func parse(_ lines: [String], quota: Int64?) -> TextUsage? {
        var result = TextUsage()
        func add(_ value: TextAmount, to key: Field) -> Bool {
            if let prior = result[keyPath: key] { return prior == value }
            result[keyPath: key] = value
            return true
        }
        for line in lines where line.utf8.count <= 160 {
            let text = line.folding(options: .widthInsensitive, locale: nil)
                .trimmingCharacters(in: .whitespaces)
            guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            func part(_ i: Int) -> String {
                Range(match.range(at: i), in: text).map { String(text[$0]) } ?? ""
            }
            func quantity(_ i: Int) -> TextAmount? {
                TextAmount(number: part(i).replacingOccurrences(of: ",", with: "") + part(i + 1), unit: part(i + 2))
            }
            let prefix = part(1).trimmingCharacters(in: .whitespaces)
            let suffix = part(5).trimmingCharacters(in: .whitespaces)
            guard prefix.isEmpty != suffix.isEmpty, let key = field(prefix + suffix) else { continue }
            guard let value = quantity(2), add(value, to: key) else { return nil }
            if !part(6).isEmpty {
                guard key == \.used || key == \.remaining, let total = quantity(6), add(total, to: \.total) else { return nil }
            }
        }
        guard result.consistent, quota.map(result.matches) ?? true else { return nil }
        return result
    }
}
