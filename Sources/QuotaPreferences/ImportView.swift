import QuotaCore
import SwiftUI

enum ImportMethod {
    case local, link

    func missingFieldHint(for selected: [ImportDraft], readable: Set<String>) -> String? {
        let missing = selected.filter { $0.draft.limit.isEmpty }
        if !missing.isEmpty {
            if self == .local && missing.allSatisfy({ readable.contains($0.id) }) {
                return tr("请读取或填写总额度", "Fetch or enter the allowance")
            }
            return tr("请填写总额度", "Enter the allowance")
        }
        if selected.contains(where: { !$0.hasReset }) {
            return tr("请设置重置周期", "Choose a reset cycle")
        }
        return nil
    }
}

struct ImportView: View {
    @ObservedObject var model: PreferencesModel
    let session: EditorSession
    let method: ImportMethod
    let manual: () -> Void
    let imported: (UUID, Int) -> Void
    let finish: @MainActor () -> Void

    @State private var input = ""
    @State private var rows = [ImportDraft]()
    @State private var initialFields = [ImportDraft.Fields]()
    @State private var discard = false
    @State private var resetting = false
    @State private var task: Task<Void, Never>?
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focusLink: Bool

    private var pendingLink: Bool { method == .link && rows.isEmpty }
    private var busy: Bool { task != nil }
    private var selected: [ImportDraft] { rows.filter(\.selected) }
    private var toRead: Set<String> {
        Set(selected.filter { $0.canFetch && !$0.fetched && reasonToSkip($0) == nil }.map(\.id))
    }
    private var selections: [ImportSelection] { selected.compactMap(\.selection) }
    private var dirty: Bool {
        !input.isEmpty || (method == .link && !rows.isEmpty) || rows.map(\.fields) != initialFields
    }

    var body: some View {
        let readable = method == .local ? toRead : []
        VStack(spacing: 0) {
            HStack {
                BackButton(title: tr("返回套餐列表", "Back to Plans"), action: cancel)
                    .disabled(saving)
                Label(method == .local ? tr("从 Surge 导入", "Import from Surge") : tr("粘贴订阅链接", "Paste Subscription Link"),
                      systemImage: method == .local ? "square.and.arrow.down" : "link").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if !rows.isEmpty {
                    Text(tr("已选 \(selected.count) / \(rows.count)", "\(selected.count) of \(rows.count) selected"))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 15)
            Divider()
            Group {
                if pendingLink {
                    linkEntry
                } else if rows.isEmpty {
                    emptyState
                } else {
                    table(readable: readable)
                }
            }.disabled(busy)
            Divider()
            footer(readable: readable)
        }
        .onAppear {
            guard model.editor === session, session.cancelImport == nil else { return }
            session.cancelImport = { [task = $task, input = $input] in
                input.wrappedValue = ""
                let pending = task.wrappedValue
                pending?.cancel()
                return pending
            }
            if method == .local { scan() } else { focusLink = true }
        }
        .onChange(of: dirty) { _, dirty in model.report(session, dirty: dirty) }
        .onChange(of: discard || resetting) { _, showing in model.report(session, confirming: showing) }
        .discardChanges($discard, onDiscard: finish)
        .onExitUnlessHelping(perform: cancel, blocked: discard || resetting || busy)
        .alert(tr("清除当前预览和输入？", "Clear this preview and edits?"), isPresented: $resetting) {
            Button(tr("继续编辑", "Keep Editing"), role: .cancel) {}
            Button(tr("清除", "Clear"), role: .destructive) {
                input = ""
                rows = []
                initialFields = []
                error = nil
                if method == .local { scan() } else { focusLink = true }
            }
        }
    }

    private var linkEntry: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(tr("请优先从 Surge 导入或手动添加", "Prefer importing from Surge or adding manually"),
                  systemImage: "lock.shield").font(.headline)
            Text(tr("链接可能含令牌，请勿分享给他人或 AI。",
                    "The link may contain a token. Never share it with anyone or an AI assistant."))
                .fixedSize(horizontal: false, vertical: true)
            SecureField(tr("粘贴 HTTPS 订阅链接", "Paste an HTTPS subscription URL"), text: $input)
                .focused($focusLink).textFieldStyle(.roundedBorder).controlSize(.large)
                .autocorrectionDisabled()
                .help(tr("粘贴不会发送请求。请先核对下方主机名。", "Pasting does not send a request. Verify the host below first."))
            if let host = SubscriptionLink.host(input) {
                LabeledContent(tr("将访问", "Destination")) {
                    Text(verbatim: host).monospaced().fixedSize(horizontal: false, vertical: true)
                }
            } else if !input.isEmpty {
                Text(tr("请输入有效的 HTTPS 订阅链接。", "Enter a valid HTTPS subscription URL.")).foregroundStyle(.orange)
            }
            Text(tr("点「读取订阅」仅请求一次。服务商可见出口 IP 和完整请求路径（含查询参数）。应用不保存链接，不修改 Surge。",
                    "Read Subscription sends one request. The provider sees your public IP, full path and query. The app does not save the link or change Surge."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            if busy {
                Text(tr("正在扫描当前 Surge 配置…", "Scanning the active Surge profile…"))
            } else {
                if let error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text(tr("未找到可独立导入的订阅。", "No separate subscriptions found."))
                }
                Button(tr("重新扫描", "Scan Again"), action: scan)
                Button(tr("手动添加…", "Add Manually…"), action: manual)
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func table(readable: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if method == .local {
                HStack(spacing: 12) {
                    Text(tr("已在本机匹配。读取时对每个所选可读来源请求一次，只补空白。",
                            "Matched locally. Fetch contacts each selected eligible source once and fills only blank fields."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(tr("读取所选额度和用量", "Fetch Allowance & Usage"), action: fetch)
                        .disabled(readable.isEmpty).fixedSize()
                        .help(tr("不保存链接。服务商读数可能延迟或不完整。", "Links are not saved. Readings may be delayed or incomplete."))
                }
            }
            HStack(spacing: 8) {
                Text(tr("套餐名称", "Plan")).padding(.leading, 24).frame(maxWidth: .infinity, alignment: .leading)
                Text(tr("总额度", "Allowance")).frame(width: 100)
                Text(tr("本期已用", "Used")).frame(width: 108)
                HStack(spacing: 2) {
                    Text(tr("单位", "Unit"))
                    InlineHelp(.units)
                }.frame(width: 71)
                Text(tr("重置周期", "Reset cycle")).frame(width: 94)
            }
            .padding(.horizontal, 10).font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach($rows) { $row in
                        rowView($row)
                    }
                }.padding(.vertical, 2)
            }
        }.padding(.horizontal, 18).padding(.vertical, 16)
    }

    private func rowView(_ binding: Binding<ImportDraft>) -> some View {
        let row = binding.wrappedValue
        let blocked = reasonToSkip(row)
        let issue = validation(row)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                if !row.needsNodeReview {
                    Toggle(row.draft.plan.name, isOn: binding.selected).labelsHidden()
                        .toggleStyle(.checkbox).disabled(!row.selected && blocked != nil)
                        .help(tr("仅勾选需要导入的来源。勾选不会发出请求。", "Choose sources to import. Selection alone sends no request."))
                }
                HStack(spacing: 8) {
                    TextField(tr("名称", "Name"), text: binding.draft.plan.name)
                        .help(tr("可修改建议名称，请勿输入链接或令牌。", "Edit the suggested label. Do not enter a URL or token."))
                        .frame(maxWidth: .infinity)
                    ImportAmountField(title: tr("总额度", "Allowance"), unit: row.draft.plan.unit, exact: binding.draft.limit)
                        .frame(width: 100)
                    ImportAmountField(title: tr("可留空", "Optional"), unit: row.draft.plan.unit, exact: binding.draft.reading)
                        .frame(width: 108)
                    Picker(tr("单位", "Unit"), selection: Binding(get: { binding.wrappedValue.draft.plan.unit },
                                                                set: { binding.wrappedValue.draft.setUnit($0) })) {
                        ForEach(VolumeUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().frame(width: 71)
                    .help(tr("切换单位只换算显示值。", "Switching units changes only the displayed amounts."))
                    ImportResetButton(row: binding).frame(width: 94)
                }.disabled((!row.selected && !row.needsNodeReview) || blocked != nil)
            }
            .padding(.leading, row.needsNodeReview ? 24 : 0)
            .textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                Text(proxyCountText(row.matched)).foregroundStyle(.secondary)
                if let problem = blocked ?? issue {
                    Text(problem).foregroundStyle(.orange)
                } else if row.failed {
                    Text(tr("读取失败，可重试或手动填写", "Read failed. Retry or enter manually.")).foregroundStyle(.orange)
                } else if row.exhausted {
                    Text(tr("已耗尽，按总额度封顶", "Allowance exhausted · usage capped")).foregroundStyle(.red)
                } else if !row.showsTextSuggestion && (row.fetched || method == .link)
                            && (row.draft.limit.isEmpty || row.draft.reading.isEmpty) {
                    Text(tr("读数不全或有歧义，请核对后手填。", "Incomplete or ambiguous reading. Verify and enter manually."))
                        .foregroundStyle(.secondary)
                } else if !row.canFetch && method == .local {
                    Text(tr("此来源不支持在线读取，请手动填写", "Enter amounts manually for this source."))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption).padding(.leading, 23)
            if let suggestion = row.suggestion, blocked == nil, row.showsTextSuggestion {
                TextSuggestion(suggestion: suggestion, quota: row.draft.value.quota, unit: row.draft.plan.unit,
                               canSetLimit: row.draft.limit.isEmpty) { binding.wrappedValue.fillText() }
            }
            if row.needsNodeReview && blocked == nil {
                Divider()
                Label {
                    Text(tr("只能按名称匹配。不同订阅可能有同名节点，请逐一核对。",
                            "Matched by name only. Other subscriptions may use the same names. Check each proxy."))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(model.nodes.filter { row.draft.plan.nodeIDs.contains($0.id) }) { node in
                        Text(verbatim: node.name).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, 22)
                Toggle(tr("我确认以上节点属于此订阅", "I confirm these proxies belong to this subscription"),
                       isOn: binding.selected).toggleStyle(.checkbox)
                    .help(tr("仅按名称匹配，请检查是否有其他订阅的同名节点。", "Check for identical names from other subscriptions before confirming."))
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
    }

    private func reasonToSkip(_ row: ImportDraft) -> String? {
        if row.matched == 0 {
            return tr("无法确认与本机节点的对应关系，请手动添加", "No reliable local match. Add manually.")
        }
        if row.needsNodeReview && !row.draft.plan.nodeIDs.isSubset(of: model.nodes.map(\.id)) {
            return tr("节点已变化，请返回并重新读取订阅", "Proxies changed. Go back and read the subscription again.")
        }
        if row.overlaps(model.plans, nodes: model.nodes) {
            return row.selected && !row.needsNodeReview
                ? tr("节点已归属其他套餐，请取消勾选", "Proxies already assigned. Deselect this row.")
                : tr("节点已归属其他套餐，已跳过", "Already assigned to another plan. Skipped.")
        }
        return nil
    }

    private func validation(_ row: ImportDraft) -> String? {
        guard row.selected else { return nil }
        if row.staleReading() { return PlanDraft.staleMessage }
        let others = selected.filter { $0.id != row.id }.map { $0.draft.value }
        if row.overlaps(others, nodes: model.nodes) {
            return tr("所选套餐节点重叠，请只选其中一个", "Overlapping proxies. Select only one plan.")
        }
        let plan = row.draft.value
        if (model.plans + others).contains(where: { $0.name.localizedCaseInsensitiveCompare(plan.name) == .orderedSame }) ||
            model.nodes.contains(where: { $0.name == plan.name }) {
            return tr("请改用不同的套餐名称", "Choose a different plan name")
        }
        if row.draft.limit.isEmpty && !plan.name.isEmpty && !plan.name.contains("://") { return nil }
        return row.draft.validationError
    }

    private func footer(readable: Set<String>) -> some View {
        HStack(spacing: 12) {
            if let error, !rows.isEmpty || pendingLink {
                Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else if !busy, let hint = method.missingFieldHint(for: selected, readable: readable) {
                Text(hint).foregroundStyle(.secondary)
            }
            Spacer()
            if busy && !saving {
                Button(tr("停止", "Stop")) { task?.cancel() }
            } else if !rows.isEmpty {
                Button(method == .link ? tr("返回重新输入", "Enter Again") : tr("重新扫描", "Rescan")) {
                    resetting = true
                }.disabled(busy)
            }
            if pendingLink {
                Button(tr("读取订阅", "Read Subscription"), action: readLink)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || SubscriptionLink.host(input) == nil)
                    .help(tr("仅向已核对的服务商请求一次订阅。", "Request the subscription once from the host you verified."))
            } else if !rows.isEmpty {
                Button(tr("导入所选套餐", "Import Selected"), action: save)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .help(tr("仅保存勾选的套餐，不更改 Surge 配置。", "Save selected plans locally without changing Surge."))
                    .disabled(busy || selected.isEmpty || selections.count != selected.count ||
                              selected.contains { reasonToSkip($0) != nil || validation($0) != nil })
            }
        }.padding(.horizontal, 20).padding(.vertical, 13)
    }

    private func cancel() {
        guard !saving else { return }
        if dirty { discard = true } else { finish() }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy, model.editor === session else { return }
        error = nil
        if saving { model.report(session, busy: true) }
        task = Task {
            defer {
                task = nil
                saving = false
                model.report(session, busy: false)
            }
            do {
                try Task.checkCancellation()
                try await operation()
            } catch {
                guard !Task.isCancelled else { return }
                // Never present network diagnostics that could contain the URL.
                self.error = model.diagnostic(error) ?? ImportDraft.message(for: error)
            }
        }
    }

    private func populate(_ sources: [ImportCandidate], at date: Date = Date()) {
        rows = sources.map { source in
            var row = ImportDraft(source, at: date)
            if reasonToSkip(row) != nil { row.selected = false }
            return row
        }
        initialFields = rows.map(\.fields)
    }

    private func scan() {
        run {
            let sources = try await model.onDiscover()
            try Task.checkCancellation()
            populate(sources)
        }
    }

    private func readLink() {
        guard SubscriptionLink.host(input) != nil else { return }
        let url = input.trimmingCharacters(in: .whitespacesAndNewlines)
        input = ""
        run {
            let started = Date()
            let sources = try await model.onReadLink(url)
            try Task.checkCancellation()
            guard !sources.isEmpty else { throw ImportError.mismatch }
            populate(sources, at: started)
        }
    }

    private func fetch() {
        let ids = toRead
        run {
            let started = Date()
            let updates = try await model.onReadUsage(ids)
            try Task.checkCancellation()
            for i in rows.indices where ids.contains(rows[i].id) {
                if let update = updates.first(where: { $0.id == rows[i].id }) {
                    rows[i].apply(update, at: started)
                } else {
                    rows[i].failed = true
                }
            }
        }
    }

    private func save() {
        let batch = selections
        guard !batch.isEmpty, batch.count == selected.count else {
            error = selected.contains { $0.staleReading() } ? PlanDraft.staleMessage
                : tr("请核对已选套餐", "Check the selected plans")
            return
        }
        saving = true
        run {
            try await model.onImport(batch)
            if !Task.isCancelled, let first = batch.first { imported(first.plan.id, batch.count) }
        }
    }
}

private struct ImportAmountField: View {
    let title: String
    let unit: VolumeUnit
    @Binding var exact: String
    @FocusState private var editing: Bool

    var body: some View {
        TextField(title, text: Binding(
            get: { editing ? exact : ImportDraft.display(exact, in: unit) },
            set: { exact = $0 }
        ))
        .focused($editing)
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .help(exact.isEmpty ? title : exact + " " + unit.rawValue)
    }
}

struct TextSuggestion: View {
    let suggestion: TextUsage
    let quota: Int64
    let unit: VolumeUnit
    var canSetLimit = false
    let fill: () -> Void

    // Show the source of the estimate in the same priority order as TextUsage.usage.
    var formula: String? {
        guard suggestion.used == nil else { return nil }
        if suggestion.upload != nil && suggestion.download != nil {
            return tr("已用 = 上传 + 下载", "Used = upload + download")
        }
        return suggestion.remaining == nil ? nil : tr("已用 = 总额 − 剩余", "Used = allowance − remaining")
    }

    var body: some View {
        let used = suggestion.usage(quota: quota)
        HStack {
            VStack(alignment: .leading) {
                Text(tr("来自订阅文字，请核对单位。", "From subscription text. Check the units."))
                if let total = suggestion.total { Text(tr("总额约 ", "Allowance ≈ ") + total.label) }
                if let value = suggestion.used { Text(tr("已用约 ", "Used ≈ ") + value.label) }
                if let up = suggestion.upload, let down = suggestion.download {
                    Text(tr("上传 ", "Uploaded ") + up.label + tr("，下载 ", ", downloaded ") + down.label)
                }
                if let left = suggestion.remaining {
                    Text(tr("剩余约 ", "Remaining ≈ ") + left.label)
                }
                if let used, let formula {
                    Text(formula + " ≈ " + Amount.display(used, in: unit))
                } else if used == nil {
                    if canSetLimit && suggestion.total == nil {
                        Text(tr("请先填写总额度。", "Enter the allowance first."))
                    } else if canSetLimit && suggestion.remaining != nil {
                        Text(tr("核对后点「填入」，本次只填总额度。", "Check the values, then click Fill in to enter just the allowance."))
                    } else {
                        Text(tr("请先核对总额度与单位。", "Verify the allowance and unit first."))
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(tr("填入", "Fill in"), action: fill)
                .disabled(used == nil && !(canSetLimit && suggestion.total != nil))
        }.font(.callout)
    }
}
