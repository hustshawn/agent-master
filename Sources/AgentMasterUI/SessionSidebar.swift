import SwiftUI
import AppKit
import Carbon.HIToolbox
import AgentMasterCore

public struct SessionRowModel: Identifiable, Equatable {
    public let id: String
    public let projectPath: String
    public let title: String
    public let subtitle: String
    public let status: SessionStatus
    public let glyph: AgentGlyphStyle?
    public let failed: Bool
    public let lastActivityAt: Date
    /// A turn finished while the user was not looking (ADR 0018).
    public let unseen: Bool

    public init(id: String, projectPath: String, title: String, subtitle: String = "", status: SessionStatus,
                lastActivityAt: Date, unseen: Bool = false, failed: Bool = false, glyph: AgentGlyphStyle? = nil) {
        self.id = id
        self.projectPath = projectPath
        self.title = title
        self.subtitle = subtitle
        self.status = status
        self.glyph = glyph
        self.failed = failed
        self.lastActivityAt = lastActivityAt
        self.unseen = unseen
    }
}

/// The second line of a sidebar row: what the session is doing right now.
public enum SessionSubtitle {
    public static func text(for state: SessionState) -> String {
        switch state.status {
        case .starting: return "starting"
        case .running: return joined("running", state.runningTools.last?.name)
        case .needsAttention: return joined("needs you", state.attentionMessage)
        case .idle: return joined("idle", state.usage?.modelName)
        case .ended:
            if let code = state.exitCode, code != 0 { return "failed · exit \(code)" }
            return state.exitCode == nil && state.endReason == "process_exit" ? "exited unexpectedly" : "ended"
        }
    }

    private static func joined(_ status: String, _ detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return status }
        return "\(status) · \(detail)"
    }
}

/// The row title: the user's name for the session, else its first prompt, else a placeholder.
public enum SessionTitle {
    public static func text(customName: String?, firstPrompt: String?) -> String {
        if let name = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        if let prompt = firstPrompt, !prompt.isEmpty { return prompt }
        return "New session"
    }
}

/// In-place rename of one sidebar row. Only a real change is committed, so a stray double-click
/// never freezes the placeholder or the first prompt as a custom name.
public struct RenameState: Equatable {
    public private(set) var editingId: String?
    public var draft = ""
    private var original = ""

    public init() {}

    /// A second begin on the row being edited (a double-click inside the field) keeps what was typed.
    public mutating func begin(_ id: String, title: String) {
        guard editingId != id else { return }
        editingId = id
        draft = title
        original = title
    }

    /// Ends editing. Returns the name to apply ("" clears it), or nil when nothing changed.
    public mutating func commit(_ id: String) -> String? {
        guard editingId == id else { return nil }
        editingId = nil
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == original.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : draft
    }

    public mutating func cancel() {
        editingId = nil
    }
}

public struct SessionGroup: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let rows: [SessionRowModel]
}

public enum SessionGrouping {
    public static func group(_ rows: [SessionRowModel]) -> [SessionGroup] {
        Dictionary(grouping: rows, by: \.projectPath)
            .map { path, rows in
                SessionGroup(id: path, name: (path as NSString).lastPathComponent,
                             rows: rows.sorted { $0.lastActivityAt > $1.lastActivityAt })
            }
            .sorted { $0.rows[0].lastActivityAt > $1.rows[0].lastActivityAt }
    }

    /// The row to select once `id` is closed: the next one in its project, else the previous one,
    /// else the first remaining row in display order.
    public static func selectionAfterClosing(_ id: String, in rows: [SessionRowModel]) -> String? {
        let groups = group(rows)
        if let siblings = groups.first(where: { $0.rows.contains { $0.id == id } })?.rows,
           let index = siblings.firstIndex(where: { $0.id == id }) {
            if index + 1 < siblings.count { return siblings[index + 1].id }
            if index > 0 { return siblings[index - 1].id }
        }
        return groups.flatMap(\.rows).first { $0.id != id }?.id
    }
}

/// ⌘1…⌘8 pick the first eight visible rows and ⌘9 the last one, like browser tabs.
public enum SessionShortcuts {
    /// The digit shown on each row. With more than nine rows, those past the eighth have none except the last.
    public static func digits(for visibleIds: [String]) -> [String: Int] {
        var digits: [String: Int] = [:]
        for (index, id) in visibleIds.prefix(visibleIds.count > 9 ? 8 : 9).enumerated() { digits[id] = index + 1 }
        if visibleIds.count > 9, let last = visibleIds.last { digits[last] = 9 }
        return digits
    }

    public static func id(for digit: Int, in visibleIds: [String]) -> String? {
        guard (1...9).contains(digit), !visibleIds.isEmpty else { return nil }
        if digit == 9 { return visibleIds.last }
        return digit <= visibleIds.count ? visibleIds[digit - 1] : nil
    }
}

public enum SessionTabDirection: Equatable {
    case next, previous

    public init?(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        // Shift-Tab produces a backtab character, but the hardware key stays the same.
        guard keyCode == kVK_Tab else { return nil }
        switch modifiers.intersection([.control, .shift, .command, .option, .function]) {
        case .control: self = .next
        case [.control, .shift]: self = .previous
        default: return nil
        }
    }

    public func destination(from current: String, visible: [String]) -> String? {
        guard visible.count > 1, let index = visible.firstIndex(of: current) else { return nil }
        let offset = self == .next ? 1 : visible.count - 1
        return visible[(index + offset) % visible.count]
    }
}

public struct SessionSidebar: View {
    let rows: [SessionRowModel]
    @Binding var selection: String?
    /// The project button supplies its directory. The bottom button opens the project chooser.
    let onNewSession: (String?) -> Void
    let onClose: (String) -> Void
    let onRename: (String, String) -> Void
    let onSummarize: (String) -> Void
    /// What is held with 1…9 to pick a row; ⌘ unless changed in Settings.
    let switchModifiers: Hotkey
    /// The Overview row at the top (ADR 0018); nil while it is turned off in Settings.
    let overview: SidebarOverview?
    let onShowOverview: () -> Void
    let onCycleTab: (SessionTabDirection) -> Bool
    /// Project paths whose rows are hidden; kept for this run only.
    @State private var collapsed: Set<String> = []
    @State private var rename = RenameState()
    /// Read by the key monitor, which outlives any one body evaluation, so kept as state.
    @State private var visibleIds: [String] = []
    @State private var currentSwitchModifiers = HotkeyMap.defaultSwitchModifiers
    @State private var showsShortcuts = false
    @State private var keyMonitor: Any?
    @State private var hintDelay: Task<Void, Never>?

    public init(rows: [SessionRowModel], selection: Binding<String?>,
                onNewSession: @escaping (String?) -> Void,
                onClose: @escaping (String) -> Void, onRename: @escaping (String, String) -> Void,
                onSummarize: @escaping (String) -> Void = { _ in },
                switchModifiers: Hotkey = HotkeyMap.defaultSwitchModifiers,
                overview: SidebarOverview? = nil, onShowOverview: @escaping () -> Void = {},
                onCycleTab: @escaping (SessionTabDirection) -> Bool = { _ in false }) {
        self.rows = rows
        self._selection = selection
        self.onNewSession = onNewSession
        self.onClose = onClose
        self.onRename = onRename
        self.onSummarize = onSummarize
        self.switchModifiers = switchModifiers
        self.overview = overview
        self.onShowOverview = onShowOverview
        self.onCycleTab = onCycleTab
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let overview {
                        overviewRow(overview)
                        HairLine().padding(.vertical, 8)
                    }
                    ForEach(Array(SessionGrouping.group(rows).enumerated()), id: \.element.id) { index, group in
                        if index > 0 { HairLine().padding(.vertical, 8) }
                        groupHeader(group)
                        if !collapsed.contains(group.id) {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(group.rows) { row in sessionRow(row) }
                            }
                            .padding(.leading, 8)
                            .padding(.top, 4)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)
            }
            Button { onNewSession(nil) } label: {
                Label("New Session", systemImage: "square.and.pencil").font(.system(size: 14)).foregroundStyle(Palette.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(OutlineButtonStyle())
            .help("Choose an agent, project and model")
            .padding(12)
        }
        .background(Palette.panel)
        .onChange(of: SessionGrouping.group(rows).filter { !collapsed.contains($0.id) }.flatMap { $0.rows.map(\.id) },
                  initial: true) { _, ids in visibleIds = ids }
        .onChange(of: switchModifiers, initial: true) { _, modifiers in currentSwitchModifiers = modifiers }
        .onAppear(perform: startKeyMonitor)
        .onDisappear(perform: stopKeyMonitor)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            setShortcutHints(false)   // ⌘-Tab away: the ⌘ release goes to the other app
        }
    }

    /// ⌘1…⌘9 select a visible row from anywhere in the main window, the terminal included; holding ⌘ alone
    /// shows each row's digit after a short delay, so quick ⌘C/⌘V presses don't flash the badges. ⌘ stands for
    /// whatever modifiers Settings picked.
    private func startKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            // SwiftUI names the main `Window(id: "main")` frame after its id; Settings is left alone.
            guard event.window?.frameAutosaveName == "main" else { return event }
            let held = currentSwitchModifiers.matches(event.modifierFlags)
            if event.type == .flagsChanged {
                setShortcutHints(held)
                return event
            }
            setShortcutHints(false)
            if let direction = SessionTabDirection(keyCode: event.keyCode, modifiers: event.modifierFlags),
               rename.editingId == nil, event.window?.attachedSheet == nil, onCycleTab(direction) {
                return nil
            }
            if held, let digit = Int(event.characters(byApplyingModifiers: []) ?? ""),
               let id = SessionShortcuts.id(for: digit, in: visibleIds) {
                selection = id
                return nil
            }
            return event
        }
    }

    private func stopKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        setShortcutHints(false)
    }

    private func setShortcutHints(_ show: Bool) {
        hintDelay?.cancel()
        hintDelay = nil
        guard show else { showsShortcuts = false; return }
        hintDelay = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsShortcuts = true }
        }
    }

    private func groupHeader(_ group: SessionGroup) -> some View {
        HStack(spacing: 6) {
            Button {
                if collapsed.contains(group.id) { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: collapsed.contains(group.id) ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted)
                        .frame(width: 10)
                    Image(systemName: "folder").font(.system(size: 14)).foregroundStyle(Palette.muted)
                    Text(group.name).font(MuseFont.groupTitle).foregroundStyle(Palette.text).lineLimit(1)
                    Spacer(minLength: 4)
                    if collapsed.contains(group.id) && group.rows.contains(where: \.unseen) { UnseenDot() }
                    Text("\(group.rows.count)").font(MuseFont.small).foregroundStyle(Palette.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(group.id)
            Button { onNewSession(group.id) } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.muted)
            }
            .buttonStyle(IconButtonStyle())
            .accessibilityLabel("New session in \(group.name)")
            .help("New session in \(group.name)")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
    }

    private func sessionRow(_ row: SessionRowModel) -> some View {
        let editing = rename.editingId == row.id
        // While a row is a text field its own clicks belong to the field, not to select or rename.
        return SessionRow(row: row, selected: row.id == selection && overview?.active != true, editing: editing,
                          draft: $rename.draft,
                          shortcut: showsShortcuts ? SessionShortcuts.digits(for: visibleIds)[row.id]
                              .map { currentSwitchModifiers.symbols + "\($0)" } : nil,
                          onClose: { onClose(row.id) },
                          onCommit: { commitRename(row.id) },
                          onCancel: { rename.cancel() })
            .gesture(TapGesture().onEnded { selection = row.id }, including: editing ? .subviews : .all)
            .simultaneousGesture(TapGesture(count: 2).onEnded { beginRename(row) }, including: editing ? .subviews : .all)
            .contextMenu {
                Button("Rename…") { beginRename(row) }
                Button("Summarize Session") { onSummarize(row.id) }
                Button("Close Session") { onClose(row.id) }
            }
    }

    private func overviewRow(_ overview: SidebarOverview) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "square.grid.2x2").font(.system(size: 14)).foregroundStyle(Palette.muted).frame(width: 16)
            Text("Overview").font(MuseFont.groupTitle).foregroundStyle(Palette.text)
            Spacer(minLength: 4)
            if overview.waiting > 0 {
                Text("\(overview.waiting)").font(MuseFont.small.bold()).foregroundStyle(Palette.bg)
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(Capsule().fill(Palette.accent))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 6).fill(overview.active ? Palette.selection : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: onShowOverview)
        .help(overview.shortcut.map { "Overview (\($0))" } ?? "Overview")
    }

    private func beginRename(_ row: SessionRowModel) {
        rename.begin(row.id, title: row.title)
    }

    private func commitRename(_ id: String) {
        if let name = rename.commit(id) { onRename(id, name) }
    }
}

struct SessionRow: View {
    let row: SessionRowModel
    let selected: Bool
    let editing: Bool
    @Binding var draft: String
    /// Shown in place of the close button while ⌘ is held.
    let shortcut: String?
    let onClose: () -> Void
    let onCommit: () -> Void
    let onCancel: () -> Void
    @State private var hovering = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        // The trailing button is centred, not on the title's baseline: there it stuck out above the title,
        // so a hovered row grew taller and the rows below jumped as the pointer moved.
        HStack(spacing: 8) {
            HStack(spacing: 11) {
                if let glyph = row.glyph { AgentGlyph(style: glyph, size: 18) }
                VStack(alignment: .leading, spacing: 2) {
                    if editing {
                        TextField("", text: $draft)
                            .textFieldStyle(.plain)
                            .foregroundStyle(Palette.text)
                            .focused($fieldFocused)
                            .onSubmit(onCommit)
                            .onExitCommand(perform: onCancel)
                            .onAppear { fieldFocused = true }
                            .onChange(of: fieldFocused) { _, focused in if !focused { onCommit() } }
                    } else {
                        Text(row.title).foregroundStyle(Palette.text).lineLimit(1)
                    }
                    if !row.subtitle.isEmpty {
                        Text(row.subtitle).font(MuseFont.rowSubtitle)
                            .foregroundStyle(selected ? Palette.selectedSubtitle : Palette.muted).lineLimit(1)
                            .help(row.subtitle)
                    }
                }
            }
            Spacer(minLength: 0)
            if let shortcut {
                Text(shortcut).font(MuseFont.small)
                    .foregroundStyle(selected ? Palette.text : Palette.muted)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .overlay(Capsule().stroke(selected ? Palette.text.opacity(0.6) : Palette.faint, lineWidth: 1))
            } else if row.unseen && !hovering {
                UnseenDot().help("Finished while you were away")
            } else if hovering && !editing {
                // Only there on hover, so a resting row gives its whole width to the title.
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                }
                .buttonStyle(IconButtonStyle())
                .accessibilityLabel("Close session")
                .help("Close session")
            } else {
                statusIcon.frame(width: 18)
            }
        }
        .onHover { hovering = $0 }
        .font(MuseFont.rowTitle)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 7)
            .fill(selected ? Palette.selection : hovering ? Palette.overlay.opacity(0.055) : .clear))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var statusIcon: some View {
        if row.failed {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Palette.error)
                .accessibilityLabel("Session failed")
        } else {
            switch row.status {
            case .running, .starting: Image(systemName: "circle.dotted").foregroundStyle(Palette.teal)
            case .needsAttention: Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.warning)
            case .idle: Circle().fill(Palette.muted).frame(width: 6, height: 6)
            case .ended: Image(systemName: "checkmark").foregroundStyle(Palette.success)
            }
        }
    }
}

/// The sidebar's Overview row: how many sessions wait on the user, and whether the overview is showing.
public struct SidebarOverview: Equatable {
    public let waiting: Int
    public let active: Bool
    /// The shortcut, shown in the row's tooltip.
    public let shortcut: String?

    public init(waiting: Int, active: Bool, shortcut: String?) {
        self.waiting = waiting
        self.active = active
        self.shortcut = shortcut
    }
}

/// A turn finished in a session the user has not looked at since.
struct UnseenDot: View {
    var body: some View {
        Circle().fill(Palette.accent).frame(width: 7, height: 7)
    }
}
