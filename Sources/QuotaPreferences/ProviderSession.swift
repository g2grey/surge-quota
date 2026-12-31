import QuotaCore
import SwiftUI

/// Only the fields needed for a human decision cross into the editor.
public struct ProviderPreview: Sendable {
    let used: Int64
    let overLimit: Bool
    let date: Date
    let localUsed: Int64?

    public init(used: Int64, overLimit: Bool, date: Date, localUsed: Int64? = nil) {
        self.used = used
        self.overLimit = overLimit
        self.date = date
        self.localUsed = localUsed
    }
}

extension PlanDraft {
    func canCheckProvider(_ original: Plan) -> Bool {
        !original.groupIDs.isEmpty && original.nodeIDs.isEmpty && original.prefixes.isEmpty
            && value == original && reading.isEmpty
    }
}

/// Resolving a host is local. Only the Read button may enter the network phase.
@MainActor
final class ProviderSession: ObservableObject {
    @Published private(set) var suggestion: TextUsage?
    @Published private(set) var host: String?
    @Published private(set) var preview: ProviderPreview?
    @Published private(set) var message: String?
    @Published private(set) var task: Task<Void, Never>?
    private(set) var previous: Int64?
    private weak var owner: EditorSession?

    func resolve(_ model: PreferencesModel, id: UUID, stamp: EditStamp) {
        guard host == nil, task == nil else { return }
        run(model) {
            let host = try await model.onProviderHost(id, stamp)
            try Task.checkCancellation()
            self.host = host
        }
    }

    func read(_ model: PreferencesModel, id: UUID) {
        guard host != nil, task == nil, preview == nil else { return }
        run(model) {
            let reading = try await model.onProviderRead(id)
            try Task.checkCancellation()
            self.previous = reading.localUsed
            self.preview = reading
        }
    }

    func apply(_ model: PreferencesModel, id: UUID, finish: @escaping () -> Void) {
        guard preview != nil, task == nil else { return }
        run(model, submitting: true) {
            try await model.onProviderApply(id)
            try Task.checkCancellation()
            model.onProviderClear()
            self.preview = nil
            self.host = nil
            finish()
        }
    }

    private func run(_ model: PreferencesModel, submitting: Bool = false,
                     operation: @escaping @MainActor () async throws -> Void) {
        let session = model.editor
        owner = session
        if submitting, let session { model.report(session, busy: true) }
        suggestion = nil
        message = nil
        task = Task {
            defer {
                if let session, !Task.isCancelled {
                    model.report(session, busy: submitting ? false : nil, preview: preview != nil)
                }
            }
            do {
                try Task.checkCancellation()
                try await operation()
            } catch {
                guard !Task.isCancelled else { return }
                model.onProviderClear()
                host = nil
                preview = nil
                if let text = error as? TextUsage { suggestion = text }
                else { message = error.localizedDescription }
            }
            if !Task.isCancelled { task = nil }
        }
    }

    @discardableResult
    func cancel(_ model: PreferencesModel) -> Task<Void, Never>? {
        let pending = task
        pending?.cancel()
        if host != nil || pending != nil { model.onProviderClear() }
        task = nil
        host = nil
        preview = nil
        previous = nil
        if let owner { model.report(owner, preview: false) }
        owner = nil
        suggestion = nil
        message = nil
        return pending
    }
}
