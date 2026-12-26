import AppKit
import QuotaCore
import QuotaPreferences

/// Draw in the status button's own appearance so type remains legible on either wallpaper.
@MainActor final class StatusStrip: NSView {
    private var meters: [Meter] = []
    private var style: MenuStyle = .progress
    private var widths = [CGFloat]()
    private var options = Options()
    private var warningColors = true
    private var missing = Set<UUID>()
    private var badge: String?
    private var normal: NSFont { .systemFont(ofSize: style == .initials ? 12 : 10, weight: .medium) }
    private var numeric: NSFont { .monospacedDigitSystemFont(ofSize: style == .initials ? 12 : 10.5, weight: .semibold) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    func update(_ meters: [Meter], style: MenuStyle, paused: Bool, warning: Bool,
                warningColors: Bool = true, missing: Set<UUID> = [], options: Options = Options()) -> CGFloat {
        self.options = options
        self.warningColors = warningColors && !paused
        self.missing = missing
        self.meters = meters
        self.style = style
        badge = paused ? "Ⅱ" : warning || meters.contains(where: { $0.uncertain }) ? "!" : nil
        let number = ceil(width("100%", numeric))
        widths = meters.map {
            let name = ceil(min(55, width(QuotaText.label($0.plan, style: style), normal)))
            return style == .stacked ? max(31, name, number) : name + number + 4
        }
        needsDisplay = true
        let content = widths.isEmpty ? 17 : widths.reduce(0, +) + CGFloat(widths.count-1) * 10
        return content + 14 + (badge == nil ? 0 : 12)
    }

    private func width(_ label: String, _ font: NSFont) -> CGFloat {
        (label as NSString).size(withAttributes: [.font: font]).width
    }

    private func drawText(_ text: String, _ font: NSFont, _ x: CGFloat, _ centerY: CGFloat,
                          _ width: CGFloat, _ alignment: NSTextAlignment = .left, color: NSColor = .labelColor) {
        let p = NSMutableParagraphStyle()
        p.alignment = alignment
        p.lineBreakMode = .byTruncatingTail
        let h = ceil(font.ascender - font.descender + font.leading)
        (text as NSString).draw(in: NSRect(x: x, y: (centerY - h/2).rounded(), width: width, height: h + 1),
                                withAttributes: [.font: font, .paragraphStyle: p, .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        let y = bounds.midY
        var x: CGFloat = 7
        if meters.isEmpty {
            let icon = NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: "chart.bar", accessibilityDescription: nil)
            icon?.draw(in: NSRect(x: x, y: y-8, width: 17, height: 16))
        }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        for (meter, w) in zip(meters, widths) {
            let ink = Palette.text(meter.plan, dark: dark, options: options)
            let label = QuotaText.label(meter.plan, style: style)
            let value = QuotaText.percent(meter.ratio)
            if style == .stacked {
                drawText(label, .systemFont(ofSize: 9, weight: .medium), x, y+5.2, w, .center, color: ink)
                drawText(value, numeric, x, y-5.1, w, .center, color: ink)
            } else {
                let mid = style == .progress ? y+2.8 : y
                drawText(label, normal, x, mid, w - ceil(width("100%", numeric)) - 3, color: ink)
                drawText(value, numeric, x, mid, w, .right, color: ink)
                if style == .progress {
                    let rect = NSRect(x: x, y: (y-8).rounded(), width: w, height: 3)
                    NSColor.labelColor.withAlphaComponent(0.24).setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
                    if let ratio = meter.ratio {
                        if ratio > 0 {
                            let tint = Palette.bar(meter.plan, menu: true, dark: dark, pace: meter.pace,
                                                   warningColors: warningColors && !meter.uncertain && !missing.contains(meter.id),
                                                   options: options)
                            var fill = rect
                            fill.size.width = max(1, w * ratio)
                            tint.setFill()
                            NSBezierPath(roundedRect: fill, xRadius: 1.5, yRadius: 1.5).fill()
                        }
                        let tick = NSRect(x: (x+(w-1)*meter.time).rounded(), y: rect.minY-1.5, width: 1, height: 6)
                        NSColor.windowBackgroundColor.withAlphaComponent(0.8).setFill()
                        tick.insetBy(dx: -0.5, dy: 0).fill()
                        NSColor.labelColor.setFill()
                        tick.fill()
                    }
                }
            }
            x += w + 10
        }
        if let badge { drawText(badge, .boldSystemFont(ofSize: 12), bounds.width-16, y, 12, .center) }
    }
}
