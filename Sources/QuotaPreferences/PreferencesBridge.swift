import SwiftUI
import QuotaCore

/// Transient UI state shared by the settings window and its AppKit owner.
/// Nothing here is copied into the ledger or exposed on the CLI.
@MainActor
public final class PreferencesBridge: ObservableObject {
    @Published public var preview = false
    public enum SampleStatus { case waiting, current, stale }
    @Published public var sampleStatus: SampleStatus = .waiting
    @Published public var notices: [UUID: String] = [:]
    @Published public var checkMatching = Set<UUID>()
    @Published public var closeRequest = 0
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

    @Published public var automatic = Set<UUID>()
    @Published public var paused = Set<UUID>()
    @Published public var autoMessage: [UUID:String] = [:]
    @Published public var checkedAt: [UUID:Date] = [:]
    @Published public var adjustedAt: [UUID:Date] = [:]
    @Published public var adjustment: [UUID:Int64] = [:]
    public var onAutomatic: (UUID, EditStamp, Bool) async throws -> Void = { _, _, _ in throw CancellationError() }
    public var onPin: (UUID, Bool) async throws -> Void = { _, _ in throw CancellationError() }
    public var onCheck: () -> Void = {}
    public var onViewUpdate: (String) -> Void = { _ in }
    public var onUpdateToggle: (Bool) async throws -> Void = { _ in throw CancellationError() }

    public init() {}
}
