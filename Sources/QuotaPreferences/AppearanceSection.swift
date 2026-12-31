import QuotaCore
import SwiftUI

enum ColorSlot: CaseIterable {
    case bar, menuBar, text

    var title: String {
        switch self {
        case .bar: tr("流量条", "Panel bar")
        case .menuBar: tr("菜单栏进度条", "Menu bar progress")
        case .text: tr("菜单栏文字", "Menu bar text")
        }
    }

    func choice(in colors: PlanAppearance, dark: Bool) -> String? {
        switch self {
        case .bar: colors.panelColor(dark: dark)
        case .menuBar: colors.followsBar ? colors.panelColor(dark: dark) : colors.menuBar
        case .text: colors.text
        }
    }

    /// Freeze the inherited palette on first edit. An explicit system choice
    /// (non-nil default appearance) differs from following the global theme.
    func set(_ hex: String?, on plan: inout Plan, options: Options,
             follow: Bool = false, darkBar: String? = nil) {
        var appearance = plan.appearance ?? options.colors(for: plan.id)
        switch self {
        case .bar:
            appearance.bar = hex
            appearance.darkBar = hex == nil ? nil : darkBar
        case .menuBar:
            appearance.followsBar = follow
            appearance.menuBar = follow ? nil : hex
        case .text: appearance.text = hex
        }
        plan.appearance = appearance
    }

    @MainActor
    func displayColor(for plan: Plan, dark: Bool, options: Options = Options()) -> NSColor {
        switch self {
        case .bar, .menuBar: Palette.bar(plan, menu: self == .menuBar, dark: dark, options: options)
        case .text: Palette.text(plan, dark: dark, options: options)
        }
    }
}

struct AppearanceSection: View {
    @Binding var plan: Plan
    let options: Options
    var global = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let preview = ColorPreview(plan: plan, options: options, dark: scheme == .dark)
        Section {
            ForEach(ColorSlot.allCases, id: \.self) { slot in
                ColorLine(slot: slot, plan: $plan, options: options)
            }
            HStack(spacing: 12) {
                Text(tr("示例预览", "Sample preview")).foregroundStyle(.secondary)
                preview
                    .help(tr("对比度不足时暂用系统色，保留原选色。",
                             "Low contrast temporarily switches the preview to system colors. Your choices are kept."))
                if !global {
                    Button(tr("跟随全局", "Use global theme")) { plan.appearance = nil }
                        .disabled(plan.appearance == nil)
                        .help(tr("取消该套餐的单独配色，跟随全局主题。",
                                 "Clear this plan’s colors and follow the global theme."))
                }
            }
            if let notice = preview.contrastNotice {
                Text(notice).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            if global {
                Text(tr("统一配色", "Shared colors"))
            } else {
                Text(plan.appearance == nil ? tr("跟随全局 · ", "Global · ") + options.theme.title
                     : tr("单独配色", "Individual colors"))
            }
        }
    }
}

private struct ColorLine: View {
    let slot: ColorSlot
    @Binding var plan: Plan
    let options: Options
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }
    private var colors: PlanAppearance { plan.appearance ?? options.colors(for: plan.id) }

    var body: some View {
        let choice = slot.choice(in: colors, dark: dark)
        let color = Palette.color(choice) ?? slot.displayColor(for: plan, dark: dark, options: options)
        HStack(spacing: 10) {
            Text(slot.title)
            Spacer()
            if slot == .bar {
                presets
            } else {
                if slot == .menuBar {
                    Button(tr("跟随流量条", "Follow panel")) { select(nil, follow: true) }
                        .disabled(colors.followsBar)
                        .help(tr("菜单栏进度条沿用面板的配色。", "Use the panel bar color in the menu bar."))
                }
                Button(tr("系统", "System")) { select(nil) }
                    .disabled(plan.appearance != nil && choice == nil && (slot != .menuBar || !colors.followsBar))
                    .help(tr("使用随明暗外观变化的系统色。", "Use the system color for the current appearance."))
            }
            NativeColorWell(color: color) { select($0) }
                .frame(width: 38, height: 23)
                .help(tr("打开系统取色器。", "Open the system color picker."))
                .accessibilityLabel(slot.title + tr(" · 自选颜色", " · Choose a color"))
            HexControl(title: slot.title, hex: choice ?? Palette.hex(color)) { select($0) }
        }
        .controlSize(.small)
    }

    private func select(_ hex: String?, follow: Bool = false, darkBar: String? = nil) {
        slot.set(hex, on: &plan, options: options, follow: follow, darkBar: darkBar)
    }

    private var presets: some View {
        Menu(tr("预设颜色", "Presets")) {
            Button(ColorTheme.system.title) { select(nil) }
            ForEach([ColorTheme.celadon, .tide, .dusk], id: \.self) { theme in
                let choices = theme.samples(custom: options.customColors)
                Section(theme.title) {
                    ForEach(choices.indices, id: \.self) { index in
                        let pair = choices[index]
                        let hex = pair.panelColor(dark: dark) ?? ""
                        Button { select(pair.bar, darkBar: pair.darkBar) } label: {
                            Label("#" + hex, systemImage: "circle.fill")
                                .foregroundStyle(Color(nsColor: Palette.color(hex) ?? .labelColor))
                        }
                    }
                }
            }
        }
        .fixedSize()
        .help(tr("预设颜色会随浅色和深色外观切换。", "Presets adapt to light and dark appearances."))
    }
}

/// Editing an incomplete value never mutates the draft or intercepts a plan save.
private struct HexControl: View {
    let title: String
    let hex: String?
    let select: (String) -> Void
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            Text(hex.map { "#" + $0 } ?? "HEX").monospaced().frame(width: 62)
        }
        .accessibilityLabel(title + " HEX " + (hex ?? ""))
        .help(tr("点击输入或复制六位 HEX 色值。", "Enter or copy a six-digit HEX color."))
        .popover(isPresented: $editing) {
            HexEditor(title: title, hex: hex) { value in
                if let value { select(value) }
                editing = false
            }
        }
    }
}

struct HexEditor: View {
    let title: String
    let finish: (String?) -> Void
    @State private var input: String
    @State private var copied = false

    init(title: String, hex: String?, finish: @escaping (String?) -> Void) {
        self.title = title
        self.finish = finish
        _input = State(initialValue: hex.map { "#" + $0 } ?? "")
    }

    var body: some View {
        let value = Palette.parse(input)
        VStack(alignment: .leading, spacing: 10) {
            Text(title + " · HEX").font(.headline)
            HStack {
                TextField("#RRGGBB", text: $input).monospaced().frame(width: 110)
                    .onChange(of: input) { _, _ in copied = false }
                    .accessibilityLabel(tr("六位十六进制色值", "Six-digit HEX value"))
                Button {
                    guard let value else { return }
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString("#" + value, forType: .string)
                } label: {
                    Label(copied ? tr("已复制", "Copied") : tr("复制", "Copy"),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .help(tr("复制规范化的 #RRGGBB 色值。", "Copy the color as #RRGGBB."))
                .disabled(value == nil)
            }
            Text(tr("六位 sRGB 色值，应用于浅色和深色外观。",
                    "Six hex digits (sRGB) for light and dark modes."))
                .foregroundStyle(value == nil ? Color.orange : Color.secondary).font(.callout)
            HStack {
                Spacer()
                Button(tr("取消", "Cancel")) { finish(nil) }.keyboardShortcut(.cancelAction)
                Button(tr("应用", "Apply")) { if let value { finish(value) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(value == nil)
            }
        }
        .fixedSize().padding(16).controlSize(.regular)
    }
}

struct ColorPreview: View {
    private let label: String
    private let style: QuotaCore.MenuStyle
    private let ratio: CGFloat
    private let panelBar: Palette.ResolvedColor
    private let menuBar: Palette.ResolvedColor?
    private let text: Palette.ResolvedColor

    init(plan: Plan, options: Options, dark: Bool, ratio: CGFloat = 0.65) {
        let colors = plan.appearance ?? options.colors(for: plan.id)
        label = QuotaText.label(plan, style: options.style)
        style = options.style
        self.ratio = ratio
        panelBar = Palette.resolve(.bar, in: colors, dark: dark)
        menuBar = options.style == .progress ? Palette.resolve(.menuBar, in: colors, dark: dark) : nil
        text = Palette.resolve(.text, in: colors, dark: dark)
    }

    var substitutedSlots: [ColorSlot] {
        var slots = [ColorSlot]()
        if panelBar.lowContrast { slots.append(.bar) }
        if menuBar?.lowContrast == true { slots.append(.menuBar) }
        if text.lowContrast { slots.append(.text) }
        return slots
    }

    var contrastNotice: String? {
        let slots = substitutedSlots
        guard !slots.isEmpty else { return nil }
        let names = slots.map(\.title).joined(separator: tr("、", ", "))
        return tr("\(names)对比度不足，预览暂用系统色。原选色已保留。",
                  "The preview uses system colors for \(names) due to low contrast. Your choices are kept.")
    }

    var body: some View {
        HStack(spacing: 10) {
            sampleBar(panelBar.color, menu: false)
            Divider().frame(height: 21)
            menuPreview
        }
        .accessibilityElement(children: .combine)
    }

    private var menuPreview: some View {
        let name = Text(label.isEmpty ? "—" : label).lineLimit(1).frame(maxWidth: 55)
        let value = Text("\(Int((ratio * 100).rounded()))%").monospacedDigit().fontWeight(.semibold)
        return VStack(spacing: 1) {
            if style == .stacked {
                name
                value
            } else {
                HStack(spacing: 4) { name; value }
                if let menuBar { sampleBar(menuBar.color, menu: true) }
            }
        }
        .frame(width: 82)
        .font(.system(size: style == .initials ? 12 : 10, weight: .medium))
        .foregroundStyle(Color(nsColor: text.color))
    }

    private func sampleBar(_ color: NSColor, menu: Bool) -> some View {
        let height: CGFloat = menu ? 3 : 7
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(menu ? 0.24 : 0.11)).frame(height: height)
                Capsule().fill(Color(nsColor: color))
                    .frame(width: geo.size.width * ratio, height: height)
                Rectangle().fill(Color.primary).frame(width: menu ? 1 : 2, height: height + 5)
                    .background(Color(nsColor: .windowBackgroundColor).padding(-1))
                    .offset(x: geo.size.width * 0.45)
            }
            .frame(height: height)
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// NSColorWell sends an action only on selection. Activating or closing it
/// leaves a system or inherited color unchanged in the draft.
struct NativeColorWell: NSViewRepresentable {
    let color: NSColor
    let select: (String) -> Void

    final class Coordinator: NSObject {
        var select: ((String) -> Void)?
        @MainActor @objc func changed(_ well: NSColorWell) {
            if let hex = Palette.hex(well.color) { select?(hex) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell(style: .minimal)
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        well.supportsAlpha = false
        return well
    }

    func updateNSView(_ well: NSColorWell, context: Context) {
        context.coordinator.select = select
        if Self.needsSync(well.color, to: color, active: well.isActive) { well.color = color }
    }

    static func needsSync(_ current: NSColor, to desired: NSColor, active: Bool) -> Bool {
        guard current != desired else { return false }
        // Writing the rounded sRGB echo back to an active HSB picker loses its hue at black.
        if active, let hex = Palette.hex(current), hex == Palette.hex(desired) { return false }
        return true
    }

    static func dismantleNSView(_ well: NSColorWell, coordinator: Coordinator) {
        coordinator.select = nil
        if well.isActive { NSColorPanel.shared.orderOut(nil) }
        well.deactivate()
    }
}
