import SwiftUI
import QuotaCore

enum UsageHelp {
    static var units: String {
        tr("有些服务商把 GiB 标成 GB。切换单位只换算显示值。",
           "Some providers label GiB as GB. Switching units only converts the displayed amount.")
    }
    static var local: String {
        tr("仅统计经这台 Mac 的 Surge 转发且归入此套餐的代理流量。",
           "Only proxy traffic routed through Surge on this Mac and matched to this plan is counted.")
    }
    static var scope: String {
        local + " " + tr("服务商还可能计入其他设备的用量。", "Your provider may also count other devices.")
    }
}

enum HelpTopic: Equatable {
    case usage, allowance, units, matching
    case pace(Int, warnings: Bool)
    case connection(installationOnly: Bool)

    var label: String {
        switch self {
        case .usage: tr("查看计量范围", "About usage on multiple devices")
        case .allowance: tr("查看单位与计量范围", "About units and metering")
        case .units: tr("查看流量单位", "About data units")
        case .matching: tr("查看归属规则", "About proxy matching")
        case .pace: tr("查看消耗偏快规则", "About the high usage threshold")
        case .connection: tr("查看连接帮助", "Connection help")
        }
    }

    var text: String {
        switch self {
        case .usage:
            return UsageHelp.scope + " " + tr("校准后，其他设备的用量不会实时同步。",
                                             "Other devices don’t sync in real time after an adjustment.")
        case .allowance, .units:
            let units = tr("1 GiB 是 1,073,741,824 字节，1 GB 是 1,000,000,000 字节。",
                           "1 GiB is 1,073,741,824 bytes. 1 GB is 1,000,000,000 bytes.")
            return units + " " + UsageHelp.units + (self == .allowance ? "\n" + UsageHelp.local : "")
        case .matching:
            return tr("手选节点优先，重复命中只计一次。同级冲突的节点暂不计量。「冲突」只看本套餐，「未归属」统计所有套餐都没匹配到的节点。",
                      "Manual choices take priority. Each proxy counts once. Ties are excluded. Conflicts concern this plan. Unassigned proxies match no plan.")
        case let .pace(points, warnings):
            return Self.paceDescription(points, warnings: warnings)
        case let .connection(installationOnly):
            return installationOnly
                ? tr("请安装 Surge Mac，且只运行一个副本。从 Surge 导入需要 6.11.0 或更高版本。",
                     "Install Surge Mac and run only one copy. Import requires version 6.11.0 or later.")
                : tr("请确认只有一个 Surge Mac 正在运行，然后点「重试」重新读取本机统计。不会刷新订阅。",
                     "Run one copy of Surge Mac, then click Retry to read local counters. This won’t refresh subscriptions.")
        }
    }

    private static func paceDescription(_ points: Int, warnings: Bool) -> String {
        var lines = [points == 100
            ? tr("阈值为 100 个百分点时，只要还有余额就不会标为消耗偏快。",
                 "At 100 percentage points, usage won’t be marked ahead of pace while data remains.")
            : tr("剩余流量比剩余时间少至少 \(points) 个百分点时，标为消耗偏快。",
                 "Usage is ahead of pace when the percentage of data left trails time left by at least \(points) \(points == 1 ? "point" : "points").")]
        if points == 10 {
            lines.append(tr("例如，时间剩 50%，流量剩 40%。", "For example, 50% of the time and 40% of the data remain."))
        }
        lines.append(warnings
            ? tr("差距达到一半阈值且显示的百分比不同时，进度条先变色，不触发偏快通知。",
                 "At half the threshold, different displayed percentages trigger a subtle color change without a high usage alert.")
            : tr("关闭警示色不影响状态文字和通知规则。", "Turning off warning colors leaves status text and alert rules unchanged."))
        return lines.joined(separator: " ")
    }
}

// Each editor (including the adjustment sheet) owns its help independently.
// A delayed dismissal from the previous anchor must not close a newer one.
@MainActor @Observable
final class HelpPresentation {
    var active: HelpTopic?

    func presentation(for topic: HelpTopic) -> Binding<Bool> {
        Binding(get: { self.active == topic }, set: { show in
            if show { self.active = topic }
            else if self.active == topic { self.active = nil }
        })
    }

    func cancel(or exit: (() -> Void)?) {
        if active != nil { active = nil }
        else { exit?() }
    }
}

private struct HelpScope: ViewModifier {
    @State private var help = HelpPresentation()
    let exit: (() -> Void)?
    let blocked: Bool

    func body(content: Content) -> some View {
        content
            .environment(help)
            .onChange(of: blocked) { if blocked { help.active = nil } }
            .onExitCommand { help.cancel(or: exit) }
    }
}

extension View {
    func onExitUnlessHelping(perform exit: (() -> Void)? = nil, blocked: Bool = false) -> some View {
        modifier(HelpScope(exit: exit, blocked: blocked))
    }
}

struct InlineHelp: View {
    private let topic: HelpTopic
    @Environment(HelpPresentation.self) private var help
    @State private var hovering = false
    @AccessibilityFocusState private var reading: Bool

    init(_ topic: HelpTopic) { self.topic = topic }

    var body: some View {
        let presented = help.presentation(for: topic)
        return Button { presented.wrappedValue.toggle() } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 14))
                .foregroundStyle(hovering || presented.wrappedValue ? Color.primary : Color.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(topic.label)
        .onHover { hovering = $0 }
        .popover(isPresented: presented) {
            Text(topic.text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 268, alignment: .leading)
                .padding(12)
                .accessibilityFocused($reading)
                .onAppear { reading = true }
                .onExitCommand { presented.wrappedValue = false }
        }
        .onChange(of: topic) { old, _ in help.presentation(for: old).wrappedValue = false }
        .onDisappear { presented.wrappedValue = false }
    }
}
