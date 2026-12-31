import Foundation
import Observation
import AgentMasterCore
import AgentMasterBridge
import AgentMasterUI
import TerminalKit

/// Restored sessions keep their sidebar and tab state without a PTY until first shown.
@MainActor
@Observable
final class SessionController: Identifiable {
    let id: String
    let agentId: String
    let projectPath: String
    let preferences: AgentPreferences
    var tab: SessionTab
    var inspectingPreview = false
    var panelHidden = false
    /// The id this session was resumed with; kept in the journal until SessionStart reports the live one.
    let resumeHint: String?
    @ObservationIgnored var onStateChange: (() -> Void)?
    let createdAt: Date
    private(set) var state = SessionState()
    /// Set by the user (Rename…), by the AI title after the first turn, or carried over from the journal when restored.
    var customName: String?
    /// The session has had its one try at an AI title.
    @ObservationIgnored var titleClaimed = false
    /// Filled in on request (Summarize Session); not kept across launches.
    var summary = SummaryState.none
    var preview: FilePreview?
    private var openedFiles: [URL] = []
    private var linkedFiles: [URL] = []

    var sessionFiles: [URL] {
        FileActions.recentFiles(state.changes, relativeTo: directory, opened: openedFiles,
                                linked: linkedFiles, excluding: preview?.url)
    }

    func loadDocumentLinks(codexHome: String?) async {
        guard let terminal, agentId == "codex", let id = conversationID else { return }
        let transcript = state.transcriptPath, last = state.lastMessage, cwd = directory
        let links = await Task.detached(priority: .userInitiated) {
            let home = codexHome.map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
            var replies = CodexAgent.savedReplies(id: id, transcript: transcript, home: home)
            if let last, replies.first != last { replies.insert(last, at: 0) }
            return replies.flatMap { TerminalFileLink.parse($0, relativeTo: cwd) }
        }.value
        guard !Task.isCancelled, conversationID == id else { return }
        terminal.view.fileLinks = links
        linkedFiles = links.map(\.url)
    }

    var directory: String {
        guard let cwd = state.cwd, cwd.hasPrefix("/") else { return projectPath }
        return cwd
    }

    /// A turn finished while the user was not looking (ADR 0018); cleared once they look. Not kept across launches.
    var unseen = false
    /// The task Haiku last named for the overview's board, after a turn; nil until it has.
    var item: BoardItem?
    /// Board cards the user marked "Got it" (their keys); the card comes back when its task changes.
    var dismissed: Set<String> = []
    private(set) var terminal: TerminalSession?
    var resumeError: String?
    @ObservationIgnored private var translator: HookTranslator

    /// `lastActivityAt` keeps a restored session's place in the sidebar.
    init(agent: any AgentKind, projectPath: String, resumeHint: String?, createdAt: Date = Date(),
         lastActivityAt: Date? = nil, tab: SessionTab, preferences: AgentPreferences) {
        self.id = UUID().uuidString
        self.agentId = agent.id
        self.createdAt = createdAt
        translator = HookTranslator(dialect: agent.hookDialect)
        self.projectPath = projectPath
        self.resumeHint = resumeHint
        self.tab = tab
        self.preferences = preferences
        state.lastActivityAt = lastActivityAt
        state.status = .idle
    }

    func start(_ launch: TerminalLaunch) {
        state.status = .starting
        let terminal = TerminalSession(launch: launch)
        self.terminal = terminal
        terminal.view.onPreview = { [weak self] url, line in
            self?.previewFile(url, line: line)
        }
        terminal.onBell = { AlertSound.saved.play() }
        // Even after SessionEnd, so a crash during shutdown still reports its exit status.
        terminal.onExit = { [weak self] code in self?.apply([.processExited(code: code)]) }
    }

    func showsPanel(collapsed: Bool) -> Bool {
        !panelHidden && (preview != nil || !collapsed)
    }

    func previewFile(_ url: URL, line: Int? = nil) {
        let file = FilePreview(url: url, line: line)
        if url.hasDirectoryPath {
            FileActions.openFolder(url)
            return
        }
        openedFiles.removeAll { $0.path == url.path }
        openedFiles.insert(url, at: 0)
        if openedFiles.count > 11 { openedFiles.removeLast() }
        if file.opensInBrowser {
            FileActions.openInBrowser(url)
        } else {
            preview = file
            inspectingPreview = false
            panelHidden = false
        }
    }

    func showFile(_ url: URL) {
        if url == preview?.url {
            inspectingPreview = false
            panelHidden = false
        } else {
            previewFile(url)
        }
    }

    func closePreview() {
        preview = nil
        inspectingPreview = false
        if let view = terminal?.view { view.window?.makeFirstResponder(view) }
    }

    @discardableResult
    func receive(hook payload: JSONValue) -> JSONValue? {
        guard let hook = translator.primaryHook(payload) else { return nil }
        apply(hook.events)
        return hook.payload
    }

    func receive(statusLine payload: JSONValue) {
        apply(translator.translate(statusLine: payload))
    }

    private func apply(_ events: [SessionEvent]) {
        let now = Date()
        let previous = conversationID
        for event in events { state.apply(event, at: now) }
        if let previous, previous != conversationID {
            terminal?.view.fileLinks = []
            linkedFiles = []
            openedFiles = []
            preview = nil
        }
        if !events.isEmpty {
            if let view = terminal?.view, view.workingDirectory != directory { view.workingDirectory = directory }
            onStateChange?()
        }
    }

    var displayTitle: String {
        SessionTitle.text(customName: customName, firstPrompt: state.firstPrompt)
    }

    var projectName: String {
        (projectPath as NSString).lastPathComponent
    }

    var agent: any AgentKind { AgentRegistry.agent(id: agentId) ?? AgentRegistry.defaultAgent }
    var conversationID: String? {
        if let id = state.agentSessionId, !id.isEmpty { return id }
        return resumeHint
    }

    var forkIssue: String? {
        guard agentId == "claude" || agentId == "codex" else {
            return "Kiro does not support independent fork tabs. Use /tangent in a Kiro V3 session."
        }
        if state.status == .needsAttention || (state.status == .running && agentId != "codex") {
            return "Finish the current turn before forking."
        }
        if agentId == "codex" && !agent.hooksEnabled(preferences: preferences) && conversationID == nil {
            return "Enable session activity in Codex settings for new sessions to allow forking."
        }
        guard conversationID.flatMap(UUID.init(uuidString:)) != nil,
              agentId != "claude" || agent.resumeId(from: state) != nil else {
            return SessionFork.Failure.missingHistory.localizedDescription
        }
        return nil
    }

    var overviewEntry: OverviewEntry {
        OverviewEntry(id: id, projectPath: projectPath, title: displayTitle,
                      agentName: AgentRegistry.agent(id: agentId)?.displayName ?? agentId, status: state.status,
                      attentionMessage: state.attentionMessage, lastMessage: state.lastMessage, exitCode: state.exitCode,
                      endReason: state.endReason,
                      lastActivityAt: state.lastActivityAt ?? createdAt, unseen: unseen, item: item, dismissed: dismissed)
    }
}
