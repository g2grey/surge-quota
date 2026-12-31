import SwiftUI
import QuotaCore

struct PlanEditor: View {
    enum Page { case details, matching, usage, colors }
    enum Prompt {
        case confirm(String, Bool), providerZero, error(String), abandonPreview, switchMethod, clearReading
    }

    @ObservedObject var model: PreferencesModel
    @ObservedObject private var bridge: PreferencesBridge
    let session: EditorSession
    let original: Plan
    let stamp: EditStamp?
    var isNew: Bool { stamp == nil }
    let finish: @MainActor () -> Void
    @State private var draft: PlanDraft
    @State private var page: Page
    @State private var prompt: Prompt?
    @State private var discard = false
    let backTitle: String
    let target: SettingsTarget
    @State private var checking: Bool
    @State private var guide = false
    @State private var includeReading = false
    @State private var conflictUsage: Int64?
    @State private var fallback: String?
    @State private var initialLookup = true
    @FocusState private var focused: Bool
    private var isSheet: Bool { !isNew && page == .usage }
    @State private var saving = false
    @StateObject private var provider = ProviderSession()

    init(model: PreferencesModel, session: EditorSession, plan: Plan, stamp: EditStamp?, page: Page,
         backTitle: String = "", target: SettingsTarget = .resume,
         finish: @escaping @MainActor () -> Void) {
        self.model = model
        self.bridge = model.bridge
        self.session = session
        self.original = plan
        self.stamp = stamp
        self.finish = finish
        self.backTitle = backTitle
        self.target = target
        _checking = State(initialValue: target.prefersProvider(plan))
        _draft = State(initialValue: PlanDraft(plan))
        _page = State(initialValue: page)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if bridge.paused.contains(original.id) {
                Text(StopAutomatic.warning).font(.callout).foregroundStyle(.orange).padding(6)
            }
            if isSheet, let hint = bridge.hint {
                Text(hint).font(.callout).padding(6)
            }
            switch page {
            case .details:
                details
            case .matching:
                NodePicker(model: model, draft: $draft)
                    .onAppear { if model.editor === session, model.nodes.isEmpty { model.onRetry() } }
            case .usage:
                calibration
            case .colors:
                Form {
                    AppearanceSection(plan: $draft.plan, options: model.options)
                }.formStyle(.grouped)
            }
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(bridge.busy || saving || (provider.preview != nil && provider.task != nil))
        .alert(promptTitle, isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }),
               presenting: prompt, actions: promptActions) { choice in
            switch choice {
            case .confirm(let message, _), .error(let message): Text(message)
            default: EmptyView()
            }
        }
        .onAppear {
            guard model.editor === session else { return }
            session.cancelProvider = { [provider, weak model = model] in
                guard let model else { return nil }
                return provider.cancel(model)
            }
        }
        .onChange(of: bridge.closeRequest) { _, _ in if isSheet { leave() } }
        .onExitUnlessHelping(perform: leave, blocked: prompt != nil || discard || guide || bridge.confirming)
        .discardChanges($discard, onDiscard: finish)
        .onChange(of: page) { _, page in
            if model.editor === session, page != .usage {
                provider.cancel(model)
            }
        }
        .onChange(of: draft) { _, draft in
            model.report(session, dirty: draft.hasChanges(from: original))
            if model.editor === session, !draft.canCheckProvider(original) { provider.cancel(model) }
        }
        .onChange(of: prompt != nil || discard) { _, showing in model.report(session, confirming: showing) }
    }

    private var title: String {
        switch page {
        case .details: tr("基本信息与周期", "Details & Reset")
        case .matching: tr("节点归属", "Matching")
        case .usage: isNew ? tr("初始用量", "Starting Usage") : tr("校准用量", "Adjust Usage")
        case .colors: tr("配色", "Colors")
        }
    }

    private var header: some View {
        HStack {
            if !isSheet {
                BackButton(title: isNew && page != .details ? tr("上一步", "Previous") : backTitle) {
                    if isNew && page != .details { page = page == .usage ? .matching : .details }
                    else { leave() }
                }
            }
            if isNew {
                let step = page == .details ? 1 : page == .matching ? 2 : 3
                Text(tr("添加套餐 · 第 \(step) 步，共 3 步", "New Plan · Step \(step) of 3")).foregroundStyle(.secondary)
            }
            if !isSheet { Spacer() }
            Text(title).font(.headline).fixedSize()
            if !isNew {
                Text(original.name).lineLimit(1).help(original.name)
                if isSheet { Spacer() }
                StopAutomatic(model: model, bridge: bridge, plan: original, reading: provider.task != nil)
            }
        }.padding(.horizontal, 18).padding(.vertical, 13)
    }

    private func leave() {
        guard !saving, !bridge.busy, !bridge.confirming, model.editor === session else { return }
        if provider.preview != nil { prompt = .abandonPreview }
        else if draft.hasChanges(from: original) { discard = true }
        else { finish() }
    }

    private var details: some View {
        Form {
            Section(tr("套餐信息", "Plan")) {
                TextField(tr("名称", "Name"), text: $draft.plan.name, prompt: Text(tr("自定义名称", "Plan name")))
                    .help(tr("仅用于本机识别套餐，请勿填写链接或凭据。", "Use a local label. Never enter links or credentials."))
                TextField(tr("菜单栏简称", "Menu label"), text: $draft.plan.shortName,
                          prompt: Text(tr("可选，显示前 6 个字符", "Optional, first 6 characters")))
                    .help(tr("优先显示在菜单栏，最多六个字符。", "Overrides the menu bar label, up to six characters."))
                if conflictingLabel {
                    hint(tr("简称与其他套餐重复，请调整以便在菜单栏中区分。",
                            "Another plan uses this label. Choose a distinct one for the menu bar."), warning: true)
                }
                HStack(spacing: 4) {
                    Text(tr("总额度", "Allowance"))
                    InlineHelp(.allowance)
                    Spacer()
                    TextField(tr("额度数值", "Amount"), text: $draft.limit, prompt: Text("0"))
                        .labelsHidden().multilineTextAlignment(.trailing).frame(width: 165)
                        .help(tr("服务商每个计费周期提供的总流量。", "The full allowance for each billing cycle."))
                    Picker(tr("单位", "Unit"), selection: Binding(get: { draft.plan.unit }, set: { draft.setUnit($0) })) {
                        Text("GiB").tag(VolumeUnit.gib)
                        Text("GB").tag(VolumeUnit.gb)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 115)
                    .help(tr("切换单位换算数值，保持原有字节数。", "Convert units without changing the byte count."))
                }
            }
            ResetSection(plan: $draft.plan, monthlyDay: $draft.plan.day)
            if !isNew && (changedCycle || original.quota != draft.value.quota || includeReading || !draft.reading.isEmpty) {
                Section {
                    if let conflictUsage, !changedCycle {
                        LabeledContent(tr("最新已用", "Latest usage"), value: Amount.display(conflictUsage, in: draft.plan.unit))
                    }
                    Toggle(changedCycle ? tr("填写新周期用量", "Enter new cycle usage") : tr("同时更新本期用量", "Also adjust usage"),
                           isOn: Binding(get: { includeReading }, set: { value in
                        if !value && !draft.reading.isEmpty { prompt = .clearReading }
                        else { includeReading = value }
                    }))
                    if includeReading { readingFields }
                    else if changedCycle { hint(tr("稍后校准，保存后显示待校准。", "Adjust later. Usage will be uncalibrated.")) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func hint(_ text: String, warning: Bool = false) -> some View {
        Text(text).font(.callout).foregroundStyle(warning ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var conflictingLabel: Bool {
        let key = QuotaText.label(draft.value, style: model.options.style)
        return !key.isEmpty && model.plans.contains {
            $0.id != original.id && QuotaText.label($0, style: model.options.style)
                .localizedCaseInsensitiveCompare(key) == .orderedSame
        }
    }

    private var changedCycle: Bool {
        let now = Date()
        return !isNew && Cycle(plan: original, at: now) != Cycle(plan: draft.value, at: now)
    }

    private var cycleText: String {
        let plan = draft.value
        let cycle = Cycle(plan: plan, at: Date())
        guard cycle.start < cycle.end else { return "—" }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: plan.timeZone)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "\(formatter.string(from: cycle.start)) – \(formatter.string(from: cycle.end))"
    }

    private var calibration: some View {
        Form {
            if isNew {
                Section(tr("确认套餐", "Review plan")) {
                    LabeledContent(tr("套餐", "Plan"), value: draft.value.name)
                    LabeledContent(tr("总额度", "Allowance"), value: Amount.display(draft.value.quota, in: draft.plan.unit))
                    Text(cycleText + " · " + draft.plan.timeZone)
                }
            } else {
                let amount = model.usage[original.id].map { Amount.display($0, in: original.unit) } ?? tr("待校准", "Not calibrated")
                let context = cycleText + " · " + original.timeZone + "\n" + UsageHelp.local
                let label = bridge.sampleStatus == .current || model.usage[original.id] == nil
                    ? tr("当前已用", "Current usage") : tr("上次记录", "Last recorded")
                HStack(spacing: 4) {
                    Text(label)
                    InlineHelp(.usage)
                    Spacer()
                    Text(amount + " / " + Amount.display(original.quota, in: original.unit))
                        .monospacedDigit()
                        .help(context)
                        .accessibilityHint(context)
                }
                Picker(tr("校准方式", "Method"), selection: Binding(get: { checking }, set: switchMode)) {
                    Text(tr("服务商核对", "Check with Provider")).tag(true)
                    Text(tr("手动填写", "Enter Manually")).tag(false)
                }.pickerStyle(.segmented)
                .help(tr("服务商核对先在本机查找来源，点「读取用量」才会联网。",
                         "The source is checked locally. Only Fetch usage contacts your provider."))
            }
            if checking, let stamp {
                if draft.canCheckProvider(original) {
                    providerSection(stamp)
                        .onAppear {
                            if model.editor === session, provider.message == nil, provider.suggestion == nil {
                                provider.resolve(model, id: original.id, stamp: stamp)
                            }
                        }
                } else {
                    Text(tr("需要独立订阅组，当前套餐可手动校准。", "A separate subscription group is required. Enter usage manually."))
                    manualButton
                }
            } else {
                Section {
                    readingFields
                    if isSheet, draft.reading.isEmpty {
                        hint(tr("按服务商读数填写，未知请勿填 0。",
                                "Enter your provider’s reading. Don’t enter 0 for an unknown amount."))
                    } else if let error = inputError, isSheet { hint(error, warning: true) }
                    if let fallback { hint(fallback, warning: true) }
                    if isNew && draft.reading.isEmpty {
                        hint(tr("可留空，稍后校准。未知请勿填 0。", "Leave blank to adjust later. Don’t enter 0 for an unknown amount."))
                    }
                }
                .onAppear { focused = true }
            }
        }
        .formStyle(.grouped)
        .onChange(of: provider.host) { _, host in if host != nil { initialLookup = false } }
        .onChange(of: provider.message) { _, message in
            guard case .more = target, initialLookup, let message, checking, provider.host == nil else { return }
            fallback = message
            switchMode(false)
        }
    }

    private var manualButton: some View {
        Button(tr("改为手动填写", "Enter Manually")) { switchMode(false) }
    }

    private func switchMode(_ next: Bool) {
        guard next != checking, !bridge.busy else { return }
        if !draft.reading.isEmpty || provider.preview != nil { prompt = .switchMethod; return }
        changeMethod(next)
    }

    private func changeMethod(_ next: Bool) {
        initialLookup = false
        provider.cancel(model)
        model.report(session, preview: false)
        draft.reading = ""
        if next { fallback = nil }
        checking = next
    }

    @ViewBuilder private var readingFields: some View {
        let unit = draft.plan.unit
        let plan = draft.value
        Picker(tr("输入方式", "Enter"), selection: Binding(get: { draft.remaining }, set: { draft.setRemaining($0) })) {
            Text(tr("已用量", "Used")).tag(false)
            Text(tr("剩余量", "Remaining")).tag(true)
        }.pickerStyle(.segmented)
        .help(tr("可输入本期已用量或剩余量，另一项会自动换算。", "Enter used or remaining data and the other value is calculated."))
        LabeledContent(draft.remaining ? tr("剩余量", "Remaining") : tr("已用量", "Used")) {
            TextField(tr("最新读数", "Reading"), text: $draft.reading, prompt: Text(tr("输入数值", "Enter amount")))
                .focused($focused).labelsHidden().multilineTextAlignment(.trailing).frame(width: 175)
                .help(draft.remaining
                      ? tr("填 0 表示本期额度已用尽。", "Enter 0 only if no data remains.")
                      : tr("填 0 表示本期尚未使用。", "Enter 0 only if no data has been used this cycle."))
            Text(unit.rawValue)
        }
        if let used = draft.used {
            LabeledContent(tr("校准后剩余", "New balance"), value: Amount.display(plan.quota - used, in: unit))
            LabeledContent(tr("校准后已用", "New usage"), value: Amount.display(used, in: unit))
        }
    }

    private func providerSection(_ stamp: EditStamp) -> some View {
        let id = original.id
        let unit = original.unit
        return Section {
            if provider.task != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(provider.host == nil ? tr("正在本机查找来源…", "Looking up source locally…")
                         : provider.preview == nil ? tr("正在读取用量…", "Fetching usage…") : tr("正在保存…", "Saving…"))
                    Spacer()
                    if provider.preview == nil {
                        Button(tr("停止", "Stop")) {
                            initialLookup = false
                            provider.cancel(model)
                        }
                    }
                }
                if bridge.automatic.contains(id), provider.preview == nil {
                    hint(StopAutomatic.stopFirst)
                }
            } else if let host = provider.host {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent(tr("当前订阅来源", "Current source")) {
                        Text(verbatim: host).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if let preview = provider.preview {
                        LabeledContent(tr("读取时间", "Fetched"), value: preview.date.formatted(date: .abbreviated, time: .standard))
                    }
                }
                if let preview = provider.preview {
                    if let local = provider.previous {
                        HStack(alignment: .top, spacing: 12) {
                            reading(tr("服务商已用", "Provider usage"), Amount.display(preview.used, in: unit))
                            reading(tr("读取时本机已用", "Local usage at fetch"), Amount.display(local, in: unit))
                            reading(tr("与本机之差", "Difference"), Amount.difference(preview.used - local, in: unit))
                        }
                    } else {
                        LabeledContent(tr("服务商已用", "Provider usage"), value: Amount.display(preview.used, in: unit))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        if preview.overLimit {
                            hint(tr("服务商读数超过总额，将按额度耗尽处理。",
                                    "Usage exceeds the allowance. The balance will be zero."), warning: true)
                        }
                        hint(tr("服务商计费可能延迟，也可能包含其他设备用量。确认时会补计读取后可核实的本机新增流量。",
                                "Billing may lag or include other devices. Applying adds verified local usage since this reading."))
                    }
                    HStack {
                        Button(tr("确认并校准", "Apply reading")) {
                            if preview.used == 0 { prompt = .providerZero }
                            else { provider.apply(model, id: id, finish: finish) }
                        }.buttonStyle(.borderedProminent)
                        Button(tr("放弃读数", "Discard reading")) { prompt = .abandonPreview }
                            .help(tr("保留原用量。已发出的请求无法撤回。", "Keep the previous usage. The request already sent cannot be recalled."))
                    }
                } else {
                    HStack {
                        hint(tr("请核对来源。仅读取一次，服务商可见出口 IP 和请求路径（含查询参数）。",
                                "Verify the host. One request exposes your public IP, path and query to the provider."))
                        Spacer()
                        Button(tr("读取用量", "Fetch usage")) { provider.read(model, id: id) }
                            .help(tr("仅访问上方来源一次，确认前不会修改用量。", "Contact this source once. Usage changes only after you confirm."))
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if let text = provider.suggestion {
                        TextSuggestion(suggestion: text, quota: original.quota, unit: unit) {
                            guard draft.reading.isEmpty, let used = text.usage(quota: original.quota) else { return }
                            changeMethod(false)
                            draft.setRemaining(false)
                            draft.reading = Amount.text(used, factor: unit.bytes)
                        }
                    }
                    if let message = provider.message { hint(message, warning: true) }
                    manualButton
                    Button(tr("重新核对来源", "Check source again")) { provider.resolve(model, id: id, stamp: stamp) }
                        .help(tr("从当前 Surge 配置重新识别来源，不联系服务商。", "Identify the current source locally without contacting the provider."))
                }
            }
        }
    }

    private func reading(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var inputError: String? {
        if isNew, page == .details { return draft.basicsError }
        if isNew, page == .matching {
            var match = draft
            match.reading = ""
            return match.validationError ?? prefixError
        }
        if draft.readingCycleChanged { return tr("周期已调整，请清空并重新填写用量。", "Cycle changed. Clear and re-enter usage.") }
        if draft.staleReading() { return PlanDraft.staleMessage }
        if includeReading && draft.reading.isEmpty { return tr("请填写用量", "Enter usage") }
        if let error = draft.validationError { return error }
        return isNew || page == .matching ? prefixError : nil
    }

    private var prefixError: String? {
        let names = Set(model.nodes.map(\.name))
        if draft.value.prefixes.contains(where: names.contains) {
            return tr("完整节点名请改用手动选择", "Select exact node names in Matching instead")
        }
        return nil
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if saving {
                ProgressView().controlSize(.small)
                Text(tr("正在保存…", "Saving…"))
            } else if let error = inputError, !isSheet {
                Text(error).foregroundStyle(.orange).font(.callout)
            } else if isNew && page == .usage {
                status
            }
            if isSheet {
                Button(tr("AI 助手指引…", "AI Guide…")) { guide = true }
                    .help(tr("查看并复制核对指引，不会自动发送数据。", "View and copy the usage guide. No data is sent."))
                    .popover(isPresented: $guide) { AgentGuideRow(guide: .check).frame(width: 390).padding() }
            }
            Spacer()
            if isSheet || (isNew && page != .details) {
                Button(isSheet ? tr("取消", "Cancel") : tr("取消添加", "Cancel Setup"), action: leave)
            }
            if isNew && (page == .details || page == .matching) {
                Button(tr("下一步", "Next")) {
                    page = page == .matching ? .usage : .matching
                }
                .disabled(inputError != nil)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            } else if !checking {
                Button(saveTitle) {
                    let allowance = isNew ? nil : draft.allowanceWarning(previous: conflictUsage ?? model.usage[original.id], changedCycle: changedCycle)
                    let changes = Self.warnings(draft: draft, original: original, page: page, isNew: isNew,
                                                model: model, changedCycle: changedCycle, allowance: allowance)
                    if changes.isEmpty { save(allowTruncation: false) }
                    else { prompt = .confirm(changes.joined(separator: "\n\n"), allowance != nil) }
                }
                .disabled(inputError != nil || (!isNew && !draft.hasChanges(from: original)))
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
    }

    private var saveTitle: String {
        if isNew { return tr("添加套餐", "Add Plan") }
        if isSheet { return tr("确认校准", "Adjust Usage") }
        return draft.used == nil ? tr("保存", "Save") : tr("保存并校准", "Save & Calibrate")
    }

    private var status: some View {
        let match = MatchPreview(plan: draft.value, others: model.plans, nodes: model.nodes)
        return HStack(spacing: 8) {
            Image(systemName: "network")
            Text(tr("\(match.matched.count) 个节点", "\(match.matched.count) matched"))
            if !match.conflicts.isEmpty {
                Text(tr("\(match.conflicts.count) 个冲突", "\(match.conflicts.count) conflicts"))
                    .foregroundStyle(.orange)
            }
        }
        .font(.callout).foregroundStyle(.secondary)
    }

    static func warnings(draft: PlanDraft, original: Plan, page: Page, isNew: Bool,
                         model: PreferencesModel, changedCycle: Bool, allowance: String?) -> [String] {
        let plan = draft.value
        var lines: [String] = []
        if !isNew {
            if let allowance { lines.append(allowance) }
            if changedCycle && (model.usage[original.id] != nil || draft.used != nil) {
                lines.append(draft.used.map {
                    let amount = Amount.display($0, in: plan.unit)
                    return tr("本期范围已改变。请确认新周期已用量为 \(amount)。",
                              "The billing period changed. Confirm usage of \(amount) for the new cycle.")
                } ?? tr("本期范围已改变。保存后原用量将不再沿用，需要重新校准。",
                        "The billing period changed. Saving discards previous usage and requires recalibration."))
            }
            if plan.prefixes != original.prefixes || plan.groupIDs != original.groupIDs || plan.nodeIDs != original.nodeIDs {
                if model.bridge.automatic.contains(plan.id) {
                    lines.append(tr("更改归属将关闭自动校准。", "Changing matching will turn off automatic adjustments."))
                }
                lines.append(tr("新归属仅影响此后的流量，不转移历史用量。", "New matches affect future traffic only. Past usage will not move."))
            }
        }
        if draft.used == 0 {
            lines.append(tr("本期已用量将清零。", "Usage for this cycle will reset to zero."))
        }
        guard isNew || page == .matching else { return lines }
        let match = MatchPreview(plan: plan, others: model.plans, nodes: model.nodes)
        if match.matched.isEmpty {
            lines.append(tr("当前没有匹配节点。匹配成功前无法记录新增用量。",
                            "No proxies match right now. New traffic cannot be counted until one matches."))
        }
        if !match.conflicts.isEmpty {
            lines.append(tr("存在归属冲突。冲突的节点暂不计量。", "Conflicting proxies will not be counted until resolved."))
        }
        if !match.reassigned.isEmpty {
            lines.append(tr("手动指定的 \(match.reassigned.count) 个节点今后归入此套餐，其他套餐将不再计入这些节点的新流量。",
                            "\(match.reassigned.count) manually selected proxies will count towards this plan instead of their previous plan."))
        }
        return lines
    }

    private var promptTitle: String {
        switch prompt {
        case .confirm: tr("保存「\(draft.value.name)」？", "Save “\(draft.value.name)”?")
        case .providerZero: tr("服务商已用量为零，确认校准？", "Apply zero provider usage?")
        case .error: tr("未保存", "Not saved")
        case .abandonPreview, .switchMethod, .clearReading:
            provider.preview != nil
                ? tr("放弃本次读数？本机用量不会改变。", "Discard this reading? Local usage will not change.")
                : tr("放弃已输入的用量？", "Discard entered usage?")
        case nil: ""
        }
    }

    @ViewBuilder private func promptActions(_ choice: Prompt) -> some View {
        switch choice {
        case .confirm, .providerZero:
            Button(tr("取消", "Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            if case .confirm(_, let allowTruncation) = choice {
                Button(saveTitle, role: .destructive) { save(allowTruncation: allowTruncation) }
            } else {
                Button(tr("确认校准", "Apply"), role: .destructive) {
                    provider.apply(model, id: original.id, finish: finish)
                }
            }
        case .abandonPreview, .switchMethod, .clearReading:
            Button(provider.preview == nil ? tr("继续编辑", "Keep Editing") : tr("继续核对", "Keep Reviewing"),
                   role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button(tr("放弃", "Discard"), role: .destructive) {
                switch choice {
                case .abandonPreview: finish()
                case .switchMethod: changeMethod(!checking)
                case .clearReading: draft.reading = ""; includeReading = false
                default: break
                }
            }
        case .error:
            Button(tr("好", "OK"), role: .cancel) {}
        }
    }

    private func save(allowTruncation: Bool) {
        guard !saving, model.editor === session else { return }
        if let error = inputError { prompt = .error(error); return }
        provider.cancel(model)
        saving = true
        model.report(session, busy: true)
        let plan = draft.value
        let used = draft.used
        Task {
            defer {
                saving = false
                model.report(session, busy: false)
            }
            do {
                try await model.onSave(plan, used, stamp, allowTruncation)
                finish()
            } catch let conflict as AllowanceConflict {
                conflictUsage = conflict.used
                prompt = .error(draft.allowanceWarning(previous: conflict.used, changedCycle: false)
                    ?? tr("用量已变化，请重新确认。", "Usage changed. Review again."))
            } catch {
                prompt = .error(error.localizedDescription)
            }
        }
    }
}
