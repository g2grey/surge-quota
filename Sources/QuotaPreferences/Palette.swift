import AppKit
import QuotaCore

extension ColorTheme {
    var title: String {
        switch self {
        case .system: tr("系统原色", "System")
        case .celadon: tr("青瓷", "Celadon")
        case .tide: tr("潮汐", "Tide")
        case .dusk: tr("暮山", "Dusk")
        case .custom: tr("自定义", "Custom")
        }
    }

    private static let celadonColors = [PlanAppearance(bar: "087F7C", darkBar: "58D6BD")]
    private static let tideColors = [
        PlanAppearance(bar: "246DAA", darkBar: "7DBBFD"),
        PlanAppearance(bar: "0C8376", darkBar: "54D4BD"),
        PlanAppearance(bar: "7659AF", darkBar: "B8A0F1")
    ]
    private static let duskColors = [
        PlanAppearance(bar: "526B86", darkBar: "A4BAD1"),
        PlanAppearance(bar: "A35A77", darkBar: "E79BB5"),
        PlanAppearance(bar: "62774D", darkBar: "B0C892")
    ]

    func samples(custom: PlanAppearance) -> [PlanAppearance] {
        switch self {
        case .system: [PlanAppearance()]
        case .celadon: Self.celadonColors
        case .tide: Self.tideColors
        case .dusk: Self.duskColors
        case .custom: [custom]
        }
    }
}

extension PlanAppearance {
    func panelColor(dark: Bool) -> String? { dark ? darkBar ?? bar : bar }
}

extension Options {
    func colors(for id: UUID) -> PlanAppearance {
        let colors = theme.samples(custom: customColors)
        return colors.count == 1 ? colors[0] : colors[themeSlot(for: id)]
    }
}

/// Resolve against the appearance of the drawing surface, not the whole app.
/// Keep the user's original selection even if this appearance needs a fallback.
@MainActor
public enum Palette {
    static func parse(_ value: String) -> String? {
        var hex = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.first == "#" { hex.removeFirst() }
        return color(hex) == nil ? nil : hex.uppercased()
    }

    public static func color(_ hex: String?) -> NSColor? {
        guard let hex, hex.utf8.count == 6, hex.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }), let rgb = UInt32(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    public static func hex(_ color: NSColor) -> String? {
        guard let c = color.usingColorSpace(.sRGB) else { return nil }
        let channels = [c.redComponent, c.greenComponent, c.blueComponent]
        guard channels.allSatisfy(\.isFinite) else { return nil }
        return channels.map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }

    private static func luminance(_ c: NSColor) -> Double {
        func linear(_ component: CGFloat) -> Double {
            let x = Double(component)
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
    }

    struct ResolvedColor {
        let color: NSColor
        let lowContrast: Bool
    }

    static func resolve(_ slot: ColorSlot, in scheme: PlanAppearance, dark: Bool) -> ResolvedColor {
        let system: NSColor = switch slot {
        case .bar: .systemTeal
        case .menuBar: dark ? .systemMint : .systemTeal
        case .text: .labelColor
        }
        // A system selection or an unavailable color isn't evidence of low contrast.
        let fallback = ResolvedColor(color: system, lowContrast: false)
        guard let c = color(slot.choice(in: scheme, dark: dark)),
              let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return fallback }
        var background: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            background = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)
        }
        guard let background else { return fallback }
        let a = luminance(c), b = luminance(background)
        let minimum = slot == .text ? 4.5 : 3
        let lowContrast = (max(a,b) + 0.05) / (min(a,b) + 0.05) < minimum
        return ResolvedColor(color: lowContrast ? system : c, lowContrast: lowContrast)
    }

    public static func text(_ plan: Plan, dark: Bool, options: Options = Options()) -> NSColor {
        let scheme = plan.appearance ?? options.colors(for: plan.id)
        return resolve(.text, in: scheme, dark: dark).color
    }

    public static func bar(_ plan: Plan, menu: Bool, dark: Bool, pace: Pace = .normal,
                           warningColors: Bool = true, options: Options = Options()) -> NSColor {
        if warningColors {
            switch pace {
            case .fast: return dark ? .systemOrange : .systemBrown
            case .mild: return dark ? .systemYellow : NSColor(srgbRed: 0.73, green: 0.49, blue: 0.03, alpha: 1)
            case .normal: break
            }
        }
        let scheme = plan.appearance ?? options.colors(for: plan.id)
        return resolve(menu ? .menuBar : .bar, in: scheme, dark: dark).color
    }
}
