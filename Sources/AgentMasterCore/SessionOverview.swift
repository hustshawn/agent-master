import Foundation

/// Where a session's task stands, as Haiku reads it from the transcript (ADR 0018).
public enum BoardStatus: String, Codable, Sendable {
    case needsYou = "needs_you", doing, done
}

/// What a session is about: the one thing Haiku names after each turn.
public struct BoardItem: Equatable, Codable, Sendable {
    public let title: String
    public let status: BoardStatus
    public let progress: String?
    public let next: String?
    /// What the user has to answer, decide or do, when the task waits on them.
    public let asks: [String]

    public init(title: String, status: BoardStatus, progress: String?, next: String?, asks: [String] = []) {
        self.title = title
        self.status = status
        self.progress = progress
        self.next = next
        self.asks = asks
    }
}

/// One session as the board sees it. `unseen`, `item` and `dismissed` come from the app: whether a turn finished
/// while the user was not looking, the task Haiku last named for it (nil until it has), and the cards the user
/// marked "Got it" (their `key`s).
public struct OverviewEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let projectPath: String
    public let title: String
    public let agentName: String
    public let status: SessionStatus
    public let attentionMessage: String?
    public let lastMessage: String?
    public let exitCode: Int32?
    /// Why it ended: a SessionEnd reason, or "process_exit" when the process went first.
    public let endReason: String?
    public let lastActivityAt: Date
    public let unseen: Bool
    public let item: BoardItem?
    public let dismissed: Set<String>

    public init(id: String, projectPath: String, title: String, agentName: String, status: SessionStatus,
                attentionMessage: String?, lastMessage: String?, exitCode: Int32?, endReason: String? = nil,
                lastActivityAt: Date, unseen: Bool, item: BoardItem?, dismissed: Set<String> = []) {
        self.id = id
        self.projectPath = projectPath
        self.title = title
        self.agentName = agentName
        self.status = status
        self.attentionMessage = attentionMessage
        self.lastMessage = lastMessage
        self.exitCode = exitCode
        self.endReason = endReason
        self.lastActivityAt = lastActivityAt
        self.unseen = unseen
        self.item = item
        self.dismissed = dismissed
    }

    public var projectName: String { (projectPath as NSString).lastPathComponent }
}

/// A session's card on the board: its task, in the column of its most urgent state.
public struct BoardCard: Identifiable, Equatable, Sendable {
    public let sessionId: String
    public let projectPath: String
    public let sessionTitle: String
    public let agentName: String
    public let lastActivityAt: Date
    public let title: String
    public let status: BoardStatus
    public let progress: String?
    public let next: String?
    public let asks: [String]

    public var id: String { sessionId }
    public var projectName: String { (projectPath as NSString).lastPathComponent }
    /// What "Got it" remembers: the same task asking the same in the same state stays away; any change shows it.
    public var key: String { "\(status.rawValue):\(title):\(asks.joined(separator: "|"))" }
}

public struct Board: Equatable, Sendable {
    public let needsYou: [BoardCard]
    public let doing: [BoardCard]
    public let done: [BoardCard]
    /// Idle sessions touched within the day with nothing on the board.
    public let quiet: [OverviewEntry]
    /// Idle sessions untouched for a day, listed apart so they can be picked up again or closed.
    public let stale: [OverviewEntry]

    /// What the headline and the sidebar badge count: sessions, not questions.
    public var waiting: Int { needsYou.count }
}

public enum SessionOverview {
    /// An idle session untouched this long is listed as stale.
    public static let staleAfter: TimeInterval = 24 * 60 * 60

    public static func isStale(_ entry: OverviewEntry, now: Date) -> Bool {
        entry.status == .idle && !entry.unseen && now.timeIntervalSince(entry.lastActivityAt) >= staleAfter
    }

    /// The session's one card, or nil when it puts nothing on the board or the user put its card away.
    /// A working session always shows.
    public static func card(for entry: OverviewEntry, now: Date) -> BoardCard? {
        func make(_ status: BoardStatus, title: String? = nil, progress: String?, next: String? = nil,
                  asks: [String] = []) -> BoardCard {
            BoardCard(sessionId: entry.id, projectPath: entry.projectPath, sessionTitle: entry.title,
                      agentName: entry.agentName, lastActivityAt: entry.lastActivityAt,
                      title: title ?? entry.item?.title ?? entry.title, status: status,
                      progress: progress, next: next, asks: asks)
        }
        let item = entry.item
        let card: BoardCard?
        switch entry.status {
        case .ended:
            // A non-zero exit, or a process gone without a code (a signal) before the agent said it was ending.
            if let code = entry.exitCode, code != 0 {
                card = make(.needsYou, progress: firstLine(entry.lastMessage), asks: ["Exited with code \(code)"])
            } else if entry.exitCode == nil && entry.endReason == "process_exit" {
                card = make(.needsYou, progress: firstLine(entry.lastMessage), asks: ["Exited unexpectedly"])
            } else {
                return nil
            }
        case .needsAttention:
            card = make(.needsYou, progress: item?.progress, asks: [entry.attentionMessage ?? "Needs you"])
        case .running, .starting:
            // A new turn answers whatever the last one asked.
            return make(.doing, progress: item?.progress ?? "Working", next: item?.next)
        case .idle:
            if isStale(entry, now: now) { return nil }
            if let item {
                card = item.status == .done && !entry.unseen
                    ? nil : make(item.status, progress: item.progress, next: item.next, asks: item.asks)
            } else {
                card = entry.unseen ? make(.done, progress: firstLine(entry.lastMessage)) : nil
            }
        }
        guard let card, !entry.dismissed.contains(card.key) else { return nil }
        return card
    }

    /// Every session's card in its column, latest activity first, and the sessions with none apart.
    public static func board(_ entries: [OverviewEntry], now: Date) -> Board {
        let sorted = entries.sorted { $0.lastActivityAt > $1.lastActivityAt }
        let cards = sorted.compactMap { card(for: $0, now: now) }
        let carded = Set(cards.map(\.sessionId))
        return Board(needsYou: cards.filter { $0.status == .needsYou },
                     doing: cards.filter { $0.status == .doing },
                     done: cards.filter { $0.status == .done },
                     quiet: sorted.filter { $0.status == .idle && !carded.contains($0.id) && !isStale($0, now: now) },
                     stale: sorted.filter { isStale($0, now: now) })
    }

    static func firstLine(_ text: String?) -> String? {
        text?.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }
}
