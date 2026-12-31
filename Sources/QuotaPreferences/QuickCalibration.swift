import QuotaCore
import SwiftUI

struct QuickDraft {
    private var input: PlanDraft
    let stamp: EditStamp
    var confirmZero = false
    var saving = false
    var closed = false

    init(plan: Plan, stamp: EditStamp) {
        input = PlanDraft(plan)
        self.stamp = stamp
    }

    var plan: Plan { input.plan }
    var used: Int64? { input.used }
    var reading: String {
        get { input.reading }
        set { confirmZero = false; input.reading = newValue }
    }
    var remaining: Bool {
        get { input.remaining }
        set { confirmZero = false; input.setRemaining(newValue) }
    }
}

extension PreferencesModel {
    public var quick: UUID? { quickDraft?.plan.id }
    public var quickSaving: Bool { quickDraft?.saving == true }
    public var quickDirty: Bool { quickDraft?.reading.isEmpty == false }

    public func beginQuick(_ plan: Plan) {
        guard !isEditing, quick == nil, !bridge.busy, !bridge.confirming else { return }
        quickError = nil
        onInteraction()
        quickDraft = QuickDraft(plan: plan, stamp: stamp(plan))
    }

    public func closeQuick() {
        // A submitted write runs to completion even if AppKit dismisses the popover.
        if quickSaving { quickDraft?.closed = true }
        else { quickDraft = nil; quickError = nil }
    }

    @discardableResult
    func submitQuick() -> Task<Void, Never>? {
        guard let draft = quickDraft, !draft.saving, !isEditing, let used = draft.used else { return nil }
        if used == 0 && !draft.confirmZero {
            quickDraft?.confirmZero = true
            return nil
        }
        quickDraft?.saving = true
        quickError = nil
        return Task {
            do {
                try await onSave(draft.plan, used, draft.stamp, false)
                quickDraft = nil
            } catch {
                if quickDraft?.closed == true { quickDraft = nil }
                else {
                    quickDraft?.saving = false
                    quickDraft?.confirmZero = false
                }
                quickError = error.localizedDescription
            }
        }
    }
}

public struct QuickCalibration: View {
    @ObservedObject private var model: PreferencesModel
    private let more: () -> Void
    @FocusState private var focused: Bool

    public init(model: PreferencesModel, more: @escaping () -> Void) {
        self.model = model
        self.more = more
    }

    public var body: some View {
        if let draft = model.quickDraft {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Picker(tr("输入方式", "Enter"), selection: Binding(
                        get: { model.quickDraft?.remaining ?? false },
                        set: { model.quickDraft?.remaining = $0; model.quickError = nil }
                    )) {
                        Text(tr("已用", "Used")).tag(false)
                        Text(tr("剩余", "Remaining")).tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    .help(tr("填写一项，另一项自动换算。", "Enter one value to calculate the other."))
                    TextField(tr("最新读数", "Reading"), text: Binding(
                        get: { model.quickDraft?.reading ?? "" },
                        set: { model.quickDraft?.reading = $0; model.quickError = nil }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .focused($focused)
                    .help(draft.remaining ? tr("剩余量为 0 表示额度已耗尽。", "Zero remaining means the allowance is depleted.")
                                           : tr("已用量为 0 表示本期尚未使用。", "Zero used means no usage this cycle."))
                    Text(draft.plan.unit.rawValue)
                }
                if draft.saving {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(tr("正在保存，关闭面板后仍会完成", "Saving continues if you close this panel"))
                    }
                } else {
                    if let error = model.quickError {
                        Text(error).foregroundStyle(.orange)
                    } else if draft.confirmZero {
                        Text(tr("确认将本期已用量清零？", "Reset this cycle’s usage to zero?")).foregroundStyle(.orange)
                    } else if let used = draft.used {
                        Text(draft.remaining ? tr("已用 ", "Used ") + Amount.display(used, in: draft.plan.unit)
                             : tr("剩余 ", "Left ") + Amount.display(draft.plan.quota - used, in: draft.plan.unit))
                            .foregroundStyle(.secondary)
                    } else if !draft.reading.isEmpty {
                        Text(tr("请输入 0 到总额之间的数值", "Enter a number between zero and your allowance"))
                            .foregroundStyle(.orange)
                    }
                    HStack {
                        // The window owner handles unsaved input for all settings entry points.
                        Button(tr("更多校准方式…", "More options…"), action: more).buttonStyle(.link)
                            .help(tr("在设置中核对服务商用量或手动填写", "Check provider usage or enter a reading in Settings"))
                        Spacer()
                        Button(tr("取消", "Cancel")) { model.closeQuick() }
                            .keyboardShortcut(.cancelAction)
                        Button(draft.confirmZero ? tr("确认清零", "Reset to zero") : tr("保存", "Save")) {
                            model.submitQuick()
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(draft.used == nil)
                    }
                }
            }
            .onAppear { focused = true }
            .disabled(draft.saving)
            .font(.callout)
            .padding(.horizontal, 18)
            .padding(.bottom, 14)
        }
    }
}
