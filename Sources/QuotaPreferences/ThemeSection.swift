import QuotaCore
import SwiftUI

struct ThemeSection: View {
    let options: Options
    let bridge: PreferencesBridge
    let onApply: (Options) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var customizing = false
    @State private var pending: PlanAppearance?

    var body: some View {
        let previews = (0..<3).map { index in
            ColorPreview(plan: sample(index), options: options, dark: scheme == .dark, ratio: [0.86, 0.68, 0.5][index])
        }
        Section {
            HStack(spacing: 8) {
                ForEach(ColorTheme.allCases, id: \.self) { theme in
                    tile(theme)
                }
            }
            HStack(spacing: 16) {
                Text(tr("示例用量", "Sample usage")).font(.callout).foregroundStyle(.secondary).fixedSize()
                ForEach(previews.indices, id: \.self) { previews[$0] }
            }
            .accessibilityLabel(tr("示例用量预览", "Sample usage preview"))
            if options.theme == .custom, let notice = previews.first?.contrastNotice {
                Text(notice).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text(tr("全局主题", "Global theme"))
        }
        .sheet(isPresented: $customizing, onDismiss: {
            bridge.confirming = false
            if let pending {
                self.pending = nil
                apply(.custom, colors: pending)
            }
        }) {
            CustomThemeEditor(options: options) { colors in
                pending = colors
                customizing = false
            }
            .onChange(of: bridge.closeRequest) { _, _ in customizing = false }
        }
    }

    private func sample(_ index: Int) -> Plan {
        let choices = options.theme.samples(custom: options.customColors)
        var plan = Plan()
        plan.name = ["A", "B", "C"][index]
        plan.appearance = choices[index % choices.count]
        return plan
    }

    private func apply(_ theme: ColorTheme, colors: PlanAppearance? = nil) {
        var next = options
        next.theme = theme
        if let colors { next.customColors = colors }
        if next != options { onApply(next) }
    }

    private func tile(_ theme: ColorTheme) -> some View {
        let selected = theme == options.theme
        let samples = theme.samples(custom: options.customColors)
        return Button {
            if theme == .custom {
                bridge.confirming = true
                customizing = true
            } else {
                apply(theme)
            }
        } label: {
            VStack(spacing: 7) {
                HStack(spacing: 4) {
                    if theme == .custom {
                        Image(systemName: "eyedropper").font(.system(size: 15))
                    } else {
                        ForEach(samples.indices, id: \.self) { index in
                            let hex = samples[index].panelColor(dark: scheme == .dark)
                            Circle().fill(Color(nsColor: Palette.color(hex) ?? .systemTeal))
                                .frame(width: 15, height: 15)
                        }
                    }
                }
                Text(theme.title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
            }
            .frame(maxWidth: .infinity, minHeight: 59)
            .background(selected ? Color.accentColor.opacity(0.09) : Color.secondary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.18),
                                  lineWidth: selected ? 1.5 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(theme.hint)
    }
}

private extension ColorTheme {
    var hint: String {
        switch self {
        case .system: tr("保留原有的系统青色和薄荷色。", "Use the original system teal and mint.")
        case .celadon: tr("推荐默认配色，所有套餐使用同一组青绿色。", "Recommended default. One adaptive green for every plan.")
        case .tide: tr("按套餐分配蓝、青、紫，排序不换色。", "Blue, teal and purple stay with each plan when reordered.")
        case .dusk: tr("按套餐分配石蓝、玫瑰和苔绿，排序不换色。", "Blue, rose and moss stay with each plan when reordered.")
        case .custom: tr("统一设置流量条、菜单栏进度条和文字颜色。", "Customize both bars and menu text for all plans following the theme.")
        }
    }
}

struct CustomThemeEditor: View {
    let options: Options
    let finish: (PlanAppearance?) -> Void
    @State private var plan: Plan

    init(options: Options, finish: @escaping (PlanAppearance?) -> Void) {
        self.options = options
        self.finish = finish
        var sample = Plan()
        sample.name = "A"
        sample.appearance = options.customColors
        _plan = State(initialValue: sample)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                AppearanceSection(plan: $plan, options: options, global: true)
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Button(tr("系统原色", "System colors")) { plan.appearance = PlanAppearance() }
                    .help(tr("将预览的三项颜色恢复为系统原色。", "Preview system colors for all three settings."))
                Spacer()
                Button(tr("取消", "Cancel")) { finish(nil) }.keyboardShortcut(.cancelAction)
                Button(tr("应用", "Apply")) { finish(plan.appearance) }.keyboardShortcut(.defaultAction)
                    .help(tr("用于跟随全局的套餐，保留单独配色。", "Update plans using global colors. Keep individual colors."))
            }
            .padding(16)
        }
        .frame(width: 550, height: 370)
        .interactiveDismissDisabled()
    }
}
