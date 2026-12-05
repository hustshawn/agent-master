import SwiftUI
import AgentMasterCore

/// The board of what waits on the user (ADR 0018): a summary, then the tasks that need them, those in progress
/// and those done but not looked at yet, then the other sessions. A card opens its session; "Got it" puts it away.
public struct OverviewScreen: View {
    let board: Board
    let now: Date
    let onOpen: (String) -> Void
    let onAcknowledge: (BoardCard) -> Void
    let onClose: (String) -> Void
    /// The sessions untouched for a day fold into one line until opened; kept for this run only.
    @State private var showsStale = false

    public init(board: Board, now: Date, onOpen: @escaping (String) -> Void,
                onAcknowledge: @escaping (BoardCard) -> Void, onClose: @escaping (String) -> Void) {
        self.board = board
        self.now = now
        self.onOpen = onOpen
        self.onAcknowledge = onAcknowledge
        self.onClose = onClose
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summary
                // Side by side when there is room, as on the reference board; stacked in a narrow window.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        block(.needsYou, board.needsYou).frame(minWidth: 360)
                        block(.doing, board.doing).frame(minWidth: 360)
                    }
                    VStack(spacing: 16) {
                        block(.needsYou, board.needsYou)
                        block(.doing, board.doing)
                    }
                }
                if !board.done.isEmpty { block(.done, board.done) }
                if !board.quiet.isEmpty || !board.stale.isEmpty { otherSessions }
            }
            .frame(maxWidth: 1100)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.bg)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(Self.headline(waiting: board.waiting))
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Palette.text)
            HStack(alignment: .top, spacing: 44) {
                stat(board.needsYou.count, "waiting on you")
                stat(board.doing.count, "in progress")
                stat(board.done.count, "done, not seen yet")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Panel())
    }

    private func stat(_ value: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(value)").font(.system(size: 28, weight: .semibold, design: .rounded)).foregroundStyle(Palette.text)
            Text(label).font(.system(size: 13)).foregroundStyle(Palette.muted)
        }
    }

    private func block(_ status: BoardStatus, _ cards: [BoardCard]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            BlockTitle(text: Self.blockTitle(status), color: Self.color(status))
                .padding(.bottom, 6)
            if cards.isEmpty {
                Text(Self.emptyText(status)).font(.system(size: 13)).foregroundStyle(Palette.faint).padding(.vertical, 12)
            }
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                if index > 0 { HairLine() }
                CardRow(card: card, now: now, onOpen: { onOpen(card.sessionId) },
                        onAcknowledge: card.status == .doing ? nil : { onAcknowledge(card) })
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Panel())
    }

    /// Sessions with nothing on the board: those touched today one per line, older ones folded into one line.
    private var otherSessions: some View {
        VStack(alignment: .leading, spacing: 0) {
            BlockTitle(text: "Other sessions", color: Palette.faint).padding(.bottom, 4)
            ForEach(board.quiet) { entry in
                SessionLine(entry: entry, now: now, onOpen: { onOpen(entry.id) }, onClose: { onClose(entry.id) })
            }
            if !board.stale.isEmpty {
                Button { showsStale.toggle() } label: {
                    HStack(spacing: 6) {
                        Text(showsStale ? "▾" : "▸").foregroundStyle(Palette.faint).frame(width: 10)
                        Text(Self.staleLine(board.stale.count)).foregroundStyle(Palette.muted)
                    }
                    .font(.system(size: 13))
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showsStale {
                    ForEach(board.stale) { entry in
                        SessionLine(entry: entry, now: now, onOpen: { onOpen(entry.id) }, onClose: { onClose(entry.id) })
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Panel())
    }

    static func headline(waiting: Int) -> String {
        switch waiting {
        case 0: return "Nothing needs you"
        case 1: return "1 thing needs you"
        default: return "\(waiting) things need you"
        }
    }

    static func staleLine(_ count: Int) -> String {
        count == 1 ? "1 session untouched for over a day" : "\(count) sessions untouched for over a day"
    }

    static func blockTitle(_ status: BoardStatus) -> String {
        switch status {
        case .needsYou: return "Needs you"
        case .doing: return "In progress"
        case .done: return "Done, not seen yet"
        }
    }

    static func emptyText(_ status: BoardStatus) -> String {
        switch status {
        case .needsYou: return "Nothing is waiting on you."
        case .doing: return "No session is working."
        case .done: return ""
        }
    }

    static func pill(_ status: BoardStatus) -> String {
        switch status {
        case .needsYou: return "Waiting on you"
        case .doing: return "In progress"
        case .done: return "Done"
        }
    }

    static func color(_ status: BoardStatus) -> Color {
        switch status {
        case .needsYou: return Palette.warning
        case .doing: return Palette.teal
        case .done: return Palette.success
        }
    }

    static let ago: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()
}

/// A block's rounded panel.
private struct Panel: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(Color.white.opacity(0.03))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}

private struct BlockTitle: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 3, height: 16)
            Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
        }
    }
}

private struct CardRow: View {
    let card: BoardCard
    let now: Date
    let onOpen: () -> Void
    /// "Got it", for cards that ask nothing more of the user once seen; nil for work in progress.
    let onAcknowledge: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(card.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let onAcknowledge {
                    Button(action: onAcknowledge) {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                    }
                    .buttonStyle(IconButtonStyle())
                    .help(card.status == .done ? "Got it: mark the session as seen" : "Got it: nothing to do for now")
                    .opacity(hovering ? 1 : 0)
                }
                Text(OverviewScreen.pill(card.status))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OverviewScreen.color(card.status))
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .overlay(Capsule().stroke(OverviewScreen.color(card.status).opacity(0.7), lineWidth: 1))
                    .fixedSize()
            }
            if !card.asks.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(card.asks.enumerated()), id: \.offset) { _, ask in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•").foregroundStyle(OverviewScreen.color(card.status))
                            Text(ask).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.system(size: 13))
                .padding(.vertical, 2)
            }
            if let progress = card.progress {
                Text(progress).font(.system(size: 13)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let next = card.next {
                (Text("Next  ").foregroundStyle(Palette.faint) + Text(next).foregroundStyle(Palette.muted))
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text([card.projectName, card.sessionTitle == card.title ? nil : card.sessionTitle, card.agentName,
                  OverviewScreen.ago.localizedString(for: card.lastActivityAt, relativeTo: now)].compactMap { $0 }
                    .joined(separator: "  ·  "))
                .font(.system(size: 11)).foregroundStyle(Palette.faint).lineLimit(1)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Color.white.opacity(0.04) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onOpen)
        .help("Open this session")
        .padding(.horizontal, -8)
    }
}

/// One compact line for a session with nothing on the board.
private struct SessionLine: View {
    let entry: OverviewEntry
    let now: Date
    let onOpen: () -> Void
    let onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Text(entry.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
            Text([entry.projectName, entry.agentName].joined(separator: "  ·  "))
                .font(.system(size: 11)).foregroundStyle(Palette.faint).lineLimit(1)
            Spacer(minLength: 8)
            Text(OverviewScreen.ago.localizedString(for: entry.lastActivityAt, relativeTo: now))
                .font(.system(size: 11)).foregroundStyle(Palette.faint).fixedSize()
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
            }
            .buttonStyle(IconButtonStyle())
            .help("Close session")
            .opacity(hovering ? 1 : 0)
        }
        .padding(.vertical, 3)
        .padding(.leading, 16)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onOpen)
    }
}
