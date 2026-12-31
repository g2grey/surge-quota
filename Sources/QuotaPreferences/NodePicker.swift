import SwiftUI
import QuotaCore

struct NodePicker: View {
    @ObservedObject var model: PreferencesModel
    @Binding var draft: PlanDraft
    @State private var showNodes = false
    @State private var search = ""
    @State private var selectedOnly = false

    private struct Item: Identifiable {
        let id: String
        let name: String
        let count: Int
    }

    private var items: [Item] {
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        for node in model.nodes {
            if showNodes {
                names[node.id] = node.name
            } else {
                for (id, name) in node.groups {
                    names[id] = name
                    counts[id, default: 0] += 1
                }
            }
        }
        let selection = showNodes ? draft.plan.nodeIDs : draft.plan.groupIDs
        let result = names.compactMap { id, name -> Item? in
            if selectedOnly && !selection.contains(id) { return nil }
            guard search.isEmpty || name.localizedCaseInsensitiveContains(search) else { return nil }
            return Item(id: id, name: name, count: counts[id, default: 0])
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var missing: Set<String> {
        showNodes ? draft.plan.nodeIDs.subtracting(model.nodes.map(\.id))
            : draft.plan.groupIDs.subtracting(model.nodes.flatMap { $0.groups.keys })
    }

    private var waitingForSample: Bool {
        !model.plans.isEmpty && model.bridge.sampleStatus == .waiting
    }

    var emptyMessage: String {
        if !model.nodes.isEmpty { return tr("没有匹配项", "No results") }
        if waitingForSample {
            return tr("首次采样成功后，这里会显示可选项。", "Choices appear after the first successful sample.")
        }
        return tr("请检查 Surge 连接后重试。", "Check the Surge connection and retry.")
    }

    private func choice(_ id: String) -> Binding<Bool> {
        let ids = showNodes ? $draft.plan.nodeIDs : $draft.plan.groupIDs
        return Binding(get: { ids.wrappedValue.contains(id) }, set: { checked in
            var changed = ids.wrappedValue
            if checked { changed.insert(id) } else { changed.remove(id) }
            ids.wrappedValue = changed
        })
    }

    var body: some View {
        let preview = MatchPreview(plan: draft.value, others: model.plans, nodes: model.nodes)
        let rows = items
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                if model.nodes.isEmpty {
                    Text(waitingForSample
                         ? tr("等待采样", "Awaiting sample") : tr("暂无可识别的节点", "No proxies available"))
                } else {
                    Text(tr("命中 \(preview.matched.count)", "Matched \(preview.matched.count)")).fontWeight(.medium)
                    Text(tr("已去重 \(preview.duplicates.count)", "Deduplicated \(preview.duplicates.count)"))
                    Text(tr("冲突 \(preview.conflicts.count)", "Conflicts \(preview.conflicts.count)"))
                        .foregroundStyle(preview.conflicts.isEmpty ? Color.secondary : Color.orange)
                    Text(tr("未归属 \(preview.unmatched.count)", "Unassigned \(preview.unmatched.count)"))
                }
                InlineHelp(.matching)
                Spacer()
            }
            .monospacedDigit()
            HStack {
                Text(tr("名称前缀", "Name prefixes"))
                TextField(tr("可选，多个前缀用逗号分隔", "Optional, separate with commas"), text: $draft.prefixes)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .help(tr("按节点名称开头匹配。完整节点请在下方手动选择。", "Match names starting with these prefixes. Select exact proxies below."))
            }
            HStack {
                Picker(tr("选择范围", "Selection"), selection: $showNodes) {
                    Text(tr("策略组", "Groups")).tag(false)
                    Text(tr("单个节点", "Proxies")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 190)
                .onChange(of: showNodes) { _, _ in search = ""; selectedOnly = false }
                .help(tr("组会跟随成员变化。手动选择的节点优先。", "Groups track membership changes. Manual selections take priority."))
                TextField(tr("搜索", "Search"), text: $search)
                    .help(tr("只筛选当前列表，不改变归属。", "Filter this list without changing any assignments."))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                Toggle(tr("仅已选", "Selected only"), isOn: $selectedOnly).toggleStyle(.checkbox)
                    .help(tr("隐藏未选的组或节点，保留全部选择。", "Hide unselected entries without changing any assignments."))
            }
            List {
                ForEach(rows) { item in
                    HStack {
                        Toggle(item.name, isOn: choice(item.id))
                            .toggleStyle(.checkbox)
                            .lineLimit(1)
                            .help(item.name)
                        Spacer()
                        notes(item, preview: preview).font(.callout)
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.bordered)
            .overlay {
                if rows.isEmpty {
                    Text(emptyMessage).foregroundStyle(.secondary)
                }
            }
            if !missing.isEmpty && !model.nodes.isEmpty {
                HStack {
                    Text(tr("有 \(missing.count) 项已选规则暂未找到", "\(missing.count) selected entries are unavailable"))
                    Spacer()
                    Button(tr("移除失效项", "Remove unavailable")) {
                        let absent = missing
                        if showNodes { draft.plan.nodeIDs.subtract(absent) }
                        else { draft.plan.groupIDs.subtract(absent) }
                    }
                    .help(tr("移除当前列表中找不到的归属规则，保存后生效。", "Drop unavailable assignments when you save this plan."))
                }
            }
            if !model.nodes.isEmpty && preview.matched.isEmpty {
                Text(tr("未匹配节点，暂不累计新流量。可先保存。", "No matching proxies. You can save now. Usage starts when a proxy matches."))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .font(.callout).foregroundStyle(.secondary)
            }
            ConnectionBar(model: model, busy: false, choosingNodes: true).padding(.horizontal, -20)
        }
        .padding(.horizontal, 20).padding(.top, 14)
    }

    @ViewBuilder
    private func notes(_ item: Item, preview: MatchPreview) -> some View {
        if !showNodes {
            Text(proxyCountText(item.count)).foregroundStyle(.secondary)
        } else if preview.conflicts.contains(item.id) {
            Label(tr("归属冲突", "Conflict"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        } else if preview.reassigned.contains(item.id) {
            Text(tr("将从其他套餐转入", "Reassigned to this plan")).foregroundStyle(.orange)
        } else if preview.matched.contains(item.id) {
            Text(tr("本套餐", "This plan")).foregroundStyle(Color.accentColor)
        } else if preview.unmatched.contains(item.id) {
            Text(tr("未归属", "Unassigned")).foregroundStyle(.secondary)
        } else if preview.elsewhere.contains(item.id) {
            Text(tr("已指定到其他套餐", "Assigned elsewhere")).foregroundStyle(.secondary)
        } else {
            Text(tr("其他套餐", "Other plan")).foregroundStyle(.secondary)
        }
    }
}
