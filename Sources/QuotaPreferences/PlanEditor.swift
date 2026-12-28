import SwiftUI
import QuotaCore

struct PlanEditor: View {
    enum Page { case details, matching, usage, colors }
    enum Prompt: Identifiable {
        case confirm(String, Bool), providerZero, error(String)
        var id: String { String(describing: self) }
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
    @State private var confirmingAutomatic = false
    @State private var saving = false
    @StateObject private var provider = ProviderSession()

    init(model: PreferencesModel, session: EditorSession, plan: Plan, stamp: EditStamp?, page: Page,
         finish: @escaping @MainActor () -> Void) {
        self.model = model
        self.bridge = model.bridge
        self.session = session
        self.original = plan
        self.stamp = stamp
        self.finish = finish
        _draft = State(initialValue: PlanDraft(plan))
        _page = State(initialValue: page)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(isNew ? tr("添加套餐", "New Plan") : original.name, systemImage: "chart.bar.xaxis")
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Picker(tr("编辑内容", "Edit"), selection: $page) {
                    Text(tr("套餐", "Details")).tag(Page.details)
                    Text(tr("节点归属", "Matching")).tag(Page.matching)
                    Text(tr("用量校准", "Usage")).tag(Page.usage)
                    Text(tr("配色", "Colors")).tag(Page.colors)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 368)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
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
        .disabled(bridge.busy || saving || (provider.preview != nil && provider.task != nil))
        .alert(item: $prompt, content: alert)
        .onAppear {
            guard model.editor === session else { return }
            session.cancelProvider = { [provider, weak model = model] in
                guard let model else { return nil }
                return provider.cancel(model)
            }
        }
        .onChange(of: page) { _, page in
            if model.editor === session, page != .usage {
                confirmingAutomatic = false
                provider.cancel(model)
            }
        }
        .onChange(of: draft) { _, draft in
            model.report(session, dirty: draft.hasChanges(from: original))
            if model.editor === session, !draft.canCheckProvider(original) { provider.cancel(model) }
        }
        .onChange(of: prompt != nil || discard || confirmingAutomatic) { _, showing in model.report(session, confirming: showing) }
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
                Toggle(tr("置顶到菜单栏", "Pin to menu bar"), isOn: $draft.plan.pinned)
                    .help(tr("菜单栏只显示排在最前的三个置顶套餐。", "The menu bar shows the first three pinned plans."))
                LabeledContent(tr("总额度", "Allowance")) {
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
                hint(UsageHelp.units)
                if isNew { hint(UsageHelp.scope) }
                hint(tr("1 GiB = 1,073,741,824 字节，1 GB = 1,000,000,000 字节。切换单位时数值会自动换算。",
                        "1 GiB = 1,073,741,824 bytes. 1 GB = 1,000,000,000 bytes. Amounts convert automatically."))
            }
            ResetSection(plan: $draft.plan, monthlyDay: $draft.plan.day)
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
        let plan = draft.value
        let unit = plan.unit
        let old = model.usage[plan.id]
        return Form {
            if let stamp, draft.canCheckProvider(original) {
                providerSection(stamp)
                    .onAppear {
                        if model.editor === session { provider.resolve(model, id: original.id, stamp: stamp) }
                    }
            } else if !isNew, draft.reading.isEmpty {
                Section(tr("服务商核对", "Check with provider")) {
                    if draft.hasChanges(from: original) {
                        hint(tr("请先保存套餐更改，再核对服务商用量。", "Save changes before checking with your provider."))
                    } else {
                        hint(tr("核对需要独立的订阅组，且不能混用前缀或手选节点。你仍可手动校准。",
                                "Checking requires one subscription source without prefixes or manually selected proxies. You can still calibrate manually."))
                    }
                }
            }
            let calibrated = old != nil && bridge.issueAt[plan.id] == nil
            AutomaticSection(bridge: bridge, plan: original, stamp: stamp, host: provider.host,
                             eligible: stamp != nil && provider.task == nil && provider.preview == nil &&
                                draft.canEnableAutomatic(original, host: provider.host, calibrated: calibrated),
                             dirty: draft.hasChanges(from: original), calibrated: calibrated,
                             resolving: provider.task != nil, previewing: provider.preview != nil,
                             confirming: $confirmingAutomatic)
            if !isNew {
                Section { AgentGuideRow(guide: .check) }
            }
            Section(tr("本期读数", "Current cycle")) {
                LabeledContent(tr("套餐", "Plan"), value: plan.name.isEmpty ? "—" : plan.name)
                LabeledContent(tr("周期", "Period"), value: cycleText)
                LabeledContent(tr("时区", "Time zone"), value: plan.timeZone)
                LabeledContent(tr("总额度", "Allowance"), value: Amount.display(plan.quota, in: unit))
                LabeledContent(changedCycle ? tr("原周期已用", "Previous cycle usage") : tr("校准前已用", "Previous usage"),
                               value: old.map { Amount.display($0, in: unit) } ?? tr("待校准", "Not calibrated"))
                if !changedCycle, !isNew {
                    let current = Cycle(plan: plan, at: Date())
                    if let date = bridge.issueAt[plan.id], current.start <= date, date < current.end {
                        LabeledContent(old == nil ? tr("检测到错过重置", "Missed reset detected")
                                       : tr("检测到计数中断", "Counter gap detected"),
                                       value: timestamp(date, plan: plan))
                    }
                    if let date = bridge.calibratedAt[plan.id], current.start <= date, date < current.end {
                        LabeledContent(tr("最近校准", "Last calibrated"), value: timestamp(date, plan: plan))
                    }
                }
            }
            Section(tr("手动校准", "Manual calibration")) {
                Picker(tr("输入方式", "Enter"), selection: Binding(get: { draft.remaining }, set: { draft.setRemaining($0) })) {
                    Text(tr("已用量", "Used")).tag(false)
                    Text(tr("剩余量", "Remaining")).tag(true)
                }.pickerStyle(.segmented)
                .help(tr("可输入本期已用量或剩余量，另一项会自动换算。", "Enter used or remaining data and the other value is calculated."))
                LabeledContent(draft.remaining ? tr("剩余量", "Remaining") : tr("已用量", "Used")) {
                    TextField(tr("最新读数", "Reading"), text: $draft.reading, prompt: Text(tr("输入数值", "Enter amount")))
                        .labelsHidden().multilineTextAlignment(.trailing).frame(width: 175)
                        .help(tr("填服务商最新读数。未知请留空，零表示确实没有使用或没有余额。", "Enter the latest provider reading. Leave unknown amounts blank. Zero is a real reading."))
                    Text(unit.rawValue)
                }
                hint(tr("1 GB 为 1,000,000,000 字节，1 GiB 为 1,073,741,824 字节。手填前请先选单位。",
                        "1 GB is 1,000,000,000 bytes. 1 GiB is 1,073,741,824 bytes. Choose the unit first."))
                if let used = draft.used {
                    LabeledContent(tr("校准后已用", "New usage"), value: Amount.display(used, in: unit))
                    LabeledContent(tr("校准后剩余", "New balance"), value: Amount.display(plan.quota - used, in: unit))
                }
                if changedCycle {
                    hint(tr("本期范围已改变。请填写新周期用量，或留空稍后校准。",
                            "Your billing period changed. Enter the new usage or leave blank to calibrate later."), warning: true)
                } else if old == nil {
                    hint(tr("可留空稍后校准。确认本期未使用时请输入 0 已用量。",
                            "Leave blank to calibrate later. To start at zero usage, explicitly enter 0 under Used."))
                } else {
                    hint(tr("留空则沿用本期用量，最高为新额度。校准只影响此套餐，不会清空 Surge 统计。",
                            "Leave blank to keep usage up to the new allowance. Only this plan changes. Surge counters stay intact."))
                }
            }
        }
        .formStyle(.grouped)
    }

    private func timestamp(_ date: Date, plan: Plan) -> String {
        let format = Date.FormatStyle(date: .abbreviated, time: .standard,
                                      timeZone: TimeZone(identifier: plan.timeZone) ?? .current)
        return date.formatted(format)
    }

    private func providerSection(_ stamp: EditStamp) -> some View {
        let id = original.id
        let unit = original.unit
        return Section(tr("服务商核对", "Check with provider")) {
            if provider.task != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(provider.host == nil ? tr("正在本机查找来源…", "Looking up source locally…")
                         : provider.preview == nil ? tr("正在读取用量…", "Fetching usage…") : tr("正在保存…", "Saving…"))
                    Spacer()
                    if provider.preview == nil {
                        Button(tr("停止", "Stop")) { provider.cancel(model) }
                    }
                }
            } else if let host = provider.host {
                LabeledContent(tr("当前订阅来源", "Current source"), value: host)
                if let preview = provider.preview {
                    LabeledContent(tr("读取时间", "Fetched"), value: preview.date.formatted(date: .abbreviated, time: .standard))
                    LabeledContent(tr("服务商已用", "Provider usage"), value: Amount.display(preview.used, in: unit))
                    if let local = provider.previous {
                        let delta = preview.used - local
                        LabeledContent(tr("与读取时本机用量之差", "Difference from local reading"),
                                       value: Amount.difference(delta, in: unit))
                    }
                    hint(UsageHelp.scope)
                    DisclosureGroup(tr("多设备用量", "Multiple devices")) { hint(UsageHelp.devices) }
                    if preview.overLimit {
                        hint(tr("服务商读数超过总额，将按额度耗尽处理。",
                                "Usage exceeds the allowance. The balance will be zero."), warning: true)
                    }
                    hint(tr("服务商计费可能延迟。保存时会加上读取后确认的本机新增流量。",
                            "Billing may lag. Verified local usage since this reading will be added when saved."))
                    HStack {
                        Button(tr("确认并校准", "Apply reading")) {
                            if preview.used == 0 { prompt = .providerZero }
                            else { provider.apply(model, id: id, finish: finish) }
                        }.buttonStyle(.borderedProminent)
                        Button(tr("放弃读数", "Discard reading")) { provider.cancel(model) }
                            .help(tr("保留原用量。已发出的请求无法撤回。", "Keep the previous usage. The request already sent cannot be recalled."))
                    }
                } else {
                    HStack {
                        hint(tr("请核对当前来源。点击后仅访问该订阅一次，不保存链接。",
                                "Check this source first. Fetch contacts it once without saving the URL."))
                        Spacer()
                        Button(tr("读取用量", "Fetch usage")) { provider.read(model, id: id) }
                            .help(tr("仅访问上方来源一次，确认前不会修改用量。", "Contact this source once. Usage changes only after you confirm."))
                    }
                }
            } else {
                HStack {
                    if let text = provider.suggestion {
                        TextSuggestion(suggestion: text, quota: original.quota, unit: unit) {
                            guard draft.reading.isEmpty, let used = text.usage(quota: original.quota) else { return }
                            draft.setRemaining(false)
                            draft.reading = Amount.text(used, factor: unit.bytes)
                        }
                    }
                    if let message = provider.message { hint(message, warning: true) }
                    Spacer()
                    Button(tr("重新核对来源", "Check source again")) { provider.resolve(model, id: id, stamp: stamp) }
                        .help(tr("从当前 Surge 配置重新识别来源，不联系服务商。", "Identify the current source locally without contacting the provider."))
                }
            }
        }
    }

    private var inputError: String? {
        if isNew, draft.staleReading() { return PlanDraft.staleMessage }
        if let error = draft.validationError { return error }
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
            } else if let error = inputError {
                Text(error).foregroundStyle(.secondary)
            } else {
                status
            }
            Spacer()
            Button(tr("取消", "Cancel")) {
                if draft.hasChanges(from: original) { discard = true } else { finish() }
            }
            .keyboardShortcut(.cancelAction)
            .discardChanges($discard, onDiscard: finish)
            if isNew && (page == .details || page == .matching) {
                Button(tr("下一步", "Next")) {
                    page = page == .matching ? .usage : .matching
                }
                .disabled(page == .details && (draft.value.name.isEmpty || draft.value.quota <= 0 || draft.plan.fixedReset?.valid == false))
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            } else {
                Button(draft.used == nil ? tr("保存", "Save") : tr("保存并校准", "Save & Calibrate")) {
                    let allowance = isNew ? nil : draft.allowanceWarning(previous: model.usage[original.id], changedCycle: changedCycle)
                    let changes = warnings(allowance: allowance)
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

    private func warnings(allowance: String?) -> [String] {
        let plan = draft.value
        var lines: [String] = []
        if !isNew {
            if let allowance { lines.append(allowance) }
            if changedCycle {
                lines.append(draft.used.map {
                    let amount = Amount.display($0, in: plan.unit)
                    return tr("本期范围已改变。请确认新周期已用量为 \(amount)。",
                              "The billing period changed. Confirm usage of \(amount) for the new cycle.")
                } ?? tr("本期范围已改变。保存后原用量将不再沿用，需要重新校准。",
                        "The billing period changed. Saving discards previous usage and requires recalibration."))
            }
            if plan.prefixes != original.prefixes || plan.groupIDs != original.groupIDs || plan.nodeIDs != original.nodeIDs {
                lines.append(tr("新归属仅影响此后的流量，不转移历史用量。", "New matches affect future traffic only. Past usage will not move."))
            }
        }
        if draft.used == 0 {
            lines.append(tr("本期已用量将清零。", "Usage for this cycle will reset to zero."))
        }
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

    private func alert(_ choice: Prompt) -> Alert {
        switch choice {
        case .confirm(let message, let allowTruncation):
            return Alert(title: Text(tr("保存「\(draft.value.name)」？", "Save “\(draft.value.name)”?")),
                         message: Text(message), primaryButton: .default(Text(tr("保存", "Save"))) { save(allowTruncation: allowTruncation) },
                         secondaryButton: .cancel(Text(tr("取消", "Cancel"))))
        case .providerZero:
            return Alert(title: Text(tr("服务商已用量为零，确认校准？", "Apply zero provider usage?")),
                         primaryButton: .destructive(Text(tr("确认校准", "Apply"))) { provider.apply(model, id: original.id, finish: finish) },
                         secondaryButton: .cancel(Text(tr("取消", "Cancel"))))
        case .error(let message):
            return Alert(title: Text(tr("未保存", "Not saved")), message: Text(message),
                         dismissButton: .default(Text(tr("好", "OK"))))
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
            } catch {
                prompt = .error(error.localizedDescription)
            }
        }
    }
}
