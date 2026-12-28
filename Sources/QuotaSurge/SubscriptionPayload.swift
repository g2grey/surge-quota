import Foundation
import QuotaCore

/// Transient import data. Never evaluate directives or fetch resources referenced by a profile.
struct SubscriptionPayload: Sendable {
    let names: Set<String>
    let title: String?
    let suggestion: TextUsage?
    let quota: Int64?
    let used: Int64?
    let overLimit: Bool
    private let expirySeconds: Int64?

    init(body: Data, userInfo: String?, title: String?) throws {
        guard let text = String(data: body, encoding: .utf8) else { throw SurgeError.incompatible }
        var labels: [String] = []
        let names = Self.proxyNames(text, labels: &labels)
        guard !names.isEmpty else { throw SurgeError.incompatible }
        self.names = names
        self.title = Self.suggestion(title).flatMap { names.contains($0) ? nil : $0 }
        let (values, valid) = Self.byteCounts(userInfo)
        expirySeconds = values["expire"]
        quota = values["total"].flatMap { $0 > 0 ? $0 : nil }
        if let quota, let upload = values["upload"], let download = values["download"] {
            // Compare before adding so even two very large valid counters cannot overflow.
            overLimit = upload > quota || download > quota - upload
            used = overLimit ? quota : upload + download
        } else {
            overLimit = false
            used = nil
        }
        suggestion = used == nil && valid ? TextExtractor.parse(labels, quota: quota) : nil
    }

    /// Existing-plan calibration is stricter than the initial import. An absent
    /// or zero expiry makes no assertion. Invalid or repeated fields fail closed.
    func activeExpiry(at now: Date) throws -> Date? {
        guard let expirySeconds else { throw ImportError.unavailable }
        if expirySeconds == 0 { return nil }
        let date = Date(timeIntervalSince1970: Double(expirySeconds))
        guard date > now else { throw ImportError.unavailable }
        return date
    }

    private static let protocols: Set<String> = [
        "http", "https", "http2", "socks5", "socks5-tls", "ss", "snell", "vmess", "vless",
        "trojan", "hysteria2", "tuic", "tuic-v5", "wireguard", "ssh", "anytls", "tailscale", "external"
    ]

    private static func proxyNames(_ text: String, labels: inout [String]) -> Set<String> {
        var names = Set<String>()
        var section: String?
        let padding = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{feff}"))
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: padding)
            if labels.count <= 4096, (section == nil || section == "[proxy]"), line.utf8.count <= 164,
               let marker = ["#", "//", ";"].first(where: { line.hasPrefix($0) }) {
                labels.append(String(line.dropFirst(marker.count)))
            }
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("//"), !line.hasPrefix(";") else { continue }
            if line.hasPrefix("<") { return [] }
            if line.hasPrefix("["), line.hasSuffix("]"), !line.contains("=") {
                // A standalone list has no sections. Once sections appear, ignore everything outside [Proxy].
                if section == nil {
                    names.removeAll()
                    labels.removeAll()
                }
                section = line.lowercased()
                continue
            }
            guard section == nil || section == "[proxy]", let equal = line.firstIndex(of: "=") else { continue }
            let name = line[..<equal].trimmingCharacters(in: .whitespaces)
            let rhs = line[line.index(after: equal)...]
            guard let comma = rhs.firstIndex(of: ","),
                  protocols.contains(rhs[..<comma].trimmingCharacters(in: .whitespaces).lowercased()),
                  !rhs[rhs.index(after: comma)...].trimmingCharacters(in: .whitespaces).isEmpty,
                  !Ownership.isBuiltIn(name), !name.contains("://") else { continue }
            names.insert(name)
            if labels.count <= 4096, name.utf8.count <= 160 { labels.append(name) }
        }
        if labels.count > 4096 { labels = [] }
        return names
    }

    private static func byteCounts(_ header: String?) -> ([String: Int64], Bool) {
        guard let header else { return (["expire": 0], true) }
        guard header.utf8.count <= 4096, !header.contains(","), !header.contains(where: \.isNewline) else { return ([:], false) }
        var valid = true
        var seen = Set<String>()
        var values = ["expire": Int64(0)]
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = pair[0].trimmingCharacters(in: .whitespaces).lowercased()
            guard ["total", "upload", "download", "expire"].contains(key) else { continue }
            guard seen.insert(key).inserted, pair.count == 2 else {
                valid = false
                values.removeValue(forKey: key)
                continue
            }
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            values[key] = value.utf8.allSatisfy({ (48...57).contains($0) }) ? Int64(value) : nil
            if values[key] == nil || (key == "total" && values[key] == 0) { valid = false }
        }
        return (values, valid)
    }

    private static func suggestion(_ header: String?) -> String? {
        guard var value = header, value.utf8.count <= 512 else { return nil }
        if value.lowercased().hasPrefix("base64:") {
            guard let data = Data(base64Encoded: String(value.dropFirst(7))),
                  let text = String(data: data, encoding: .utf8) else { return nil }
            value = text
        }
        let name = value.trimmingCharacters(in: .whitespaces)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " _-()（）·"))
        guard !name.isEmpty, name.count <= 48, name.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return name
    }
}
