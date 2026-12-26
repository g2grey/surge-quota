import SwiftUI
import QuotaCore

/// Transient UI state shared by the settings window and its AppKit owner.
/// Nothing here is copied into the ledger or exposed on the CLI.
@MainActor
public final class PreferencesBridge: ObservableObject {
    @Published public var dirty = false
    @Published public var busy = false
    @Published public var confirming = false
    @Published public var hint: String?
    @Published public var feedback: CalibrationFeedback?
    @Published public var calibratedAt: [UUID:Date] = [:]
    @Published public var issueAt: [UUID:Date] = [:]
    @Published public var checking = false
    @Published public var updatePaused = false
    @Published public var updateMessage: String?
    @Published public var manualVersion: String?

    public var onPin: (UUID, Bool) async throws -> Void = { _, _ in throw CancellationError() }
    public var onCheck: () -> Void = {}
    public var onViewUpdate: (String) -> Void = { _ in }
    public var onUpdateToggle: (Bool) async throws -> Void = { _ in throw CancellationError() }

    public init() {}
}
