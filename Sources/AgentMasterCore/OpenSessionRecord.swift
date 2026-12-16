import Foundation

/// The first session in a task is its main tab. App session IDs change on relaunch.
public struct SessionTab: Codable, Equatable, Sendable {
    public let taskID: UUID
    /// Older versions marked tabs dismissed with × as hidden in the journal.
    public let hidden: Bool
    public var current: Bool
    /// Older journals don't specify an origin for tabs. Their non-main tabs were forks.
    public let startedBlank: Bool?
    /// A Claude fork without a saved turn resumes from a frozen copy of this source.
    public var seed: UUID?

    public init(taskID: UUID = UUID(), hidden: Bool = false, current: Bool = true,
                startedBlank: Bool? = nil, seed: UUID? = nil) {
        self.taskID = taskID
        self.hidden = hidden
        self.current = current
        self.startedBlank = startedBlank
        self.seed = seed
    }
}

/// One session to reopen on the next launch.
public struct OpenSessionRecord: Codable, Equatable, Sendable {
    public let agentId: String
    public let projectPath: String
    public let createdAt: Date
    public let resumeId: String
    public let selected: Bool
    /// The row title (custom name or first prompt); optional so older journals still decode.
    public let title: String?
    /// The web edition's "reviewed" mark on the last turn; nil (not reviewed) in older journals and the Mac app.
    public let reviewed: Bool?
    /// `SessionState.lastActivityAt`, so the Mac sidebar keeps its order; nil before the first turn and in older journals.
    public let lastActivityAt: Date?
    public let tab: SessionTab?

    public init(agentId: String, projectPath: String, createdAt: Date, resumeId: String, selected: Bool,
                title: String? = nil, reviewed: Bool? = nil, lastActivityAt: Date? = nil, tab: SessionTab? = nil) {
        self.agentId = agentId
        self.projectPath = projectPath
        self.createdAt = createdAt
        self.resumeId = resumeId
        self.selected = selected
        self.title = title
        self.reviewed = reviewed
        self.lastActivityAt = lastActivityAt
        self.tab = tab
    }
}
