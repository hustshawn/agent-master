import Foundation
import AgentMasterCore
import AgentMasterBridge

/// One session on the server: an agent in a pseudo-terminal, its hook translator and its reduced state.
public final class ServerSession: @unchecked Sendable {
    public let id: String
    public let agent: any AgentKind
    public let projectPath: String
    public let createdAt = Date()
    /// The id this session was resumed with; kept in the journal until SessionStart reports the live one.
    public let resumeHint: String?
    public let process: PTYProcess

    private let lock = NSLock()
    private var translator: HookTranslator
    private var _state = SessionState()
    private var _customName: String?
    /// Whether `_customName` was given in this run, by the user or the AI title. A name restored from the journal
    /// may be the first prompt itself (see `snapshot`), which must not leave the server in a webhook.
    private var nameIsOwn = false
    /// The user marked the last turn's result as reviewed; the next prompt clears it.
    private var _reviewed: Bool
    /// When the agent last did something (not counting status-line usage updates).
    private var lastActivityAt = Date()
    /// The session has had its one try at an AI title.
    private var titleClaimed = false
    /// Until the first prompt, whether the terminal shows a menu Chat cannot answer; nil from then on.
    private var startupMenu: StartupMenuWatch?
    /// Called after any change a browser should see.
    var onChange: (@Sendable () -> Void)?

    init(id: String, agent: any AgentKind, projectPath: String, resumeHint: String?, customName: String?,
         reviewed: Bool = false, process: PTYProcess) {
        self.id = id
        self.agent = agent
        self.projectPath = projectPath
        self.resumeHint = resumeHint
        self.process = process
        _customName = customName
        _reviewed = reviewed
        translator = HookTranslator(dialect: agent.hookDialect)
        startupMenu = StartupMenuWatch(promptHints: agent.promptHints)
        let (_, scrollback) = process.subscribe { [weak self] in self?.terminalOutput($0) }
        terminalOutput(scrollback)
    }

    /// The agent shows a menu at startup that only its terminal can answer; Chat must not type into it.
    public var waitingInTerminal: Bool {
        lock.lock()
        defer { lock.unlock() }
        return startupMenu?.isShowing == true
    }

    /// Keys typed in a browser's terminal, on their way to the agent.
    public func terminalInput(_ data: Data) {
        updateStartupMenu { $0.input(data) }
        process.write(data)
    }

    private func terminalOutput(_ data: Data) {
        updateStartupMenu { $0.output(data) }
    }

    private func updateStartupMenu(_ update: (inout StartupMenuWatch) -> Void) {
        lock.lock()
        let before = startupMenu
        if var watch = startupMenu {
            update(&watch)
            startupMenu = watch
        }
        let changed = startupMenu?.isShowing != before?.isShowing
        let ready = startupMenu?.isPromptReady == true && before?.isPromptReady == false && _state.status == .starting
        lock.unlock()
        if ready {
            apply([.inputReady])
        } else if changed {
            onChange?()
        }
    }

    public var reviewed: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _reviewed
        }
        set {
            lock.lock()
            _reviewed = newValue
            lock.unlock()
            onChange?()
        }
    }

    public var state: SessionState {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    /// Claims the one AI title a session gets: its first prompt and the last reply, or nil once named or claimed.
    func claimTitle() -> (prompt: String, reply: String?)? {
        lock.lock()
        defer { lock.unlock() }
        guard !titleClaimed, let prompt = SessionTitler.prompt(for: _state, customName: _customName) else { return nil }
        titleClaimed = true
        return (prompt, _state.lastMessage)
    }

    /// The AI title, unless the user named the session while it was being written.
    func setAITitle(_ title: String) {
        lock.lock()
        guard _customName == nil else { return lock.unlock() }
        _customName = title
        nameIsOwn = true
        lock.unlock()
        onChange?()
    }

    public var customName: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _customName
        }
        set {
            lock.lock()
            _customName = newValue
            nameIsOwn = newValue != nil
            lock.unlock()
            onChange?()
        }
    }

    func receive(hook payload: JSONValue) -> JSONValue? {
        lock.lock()
        let hook = translator.primaryHook(payload)
        lock.unlock()
        guard let hook else { return nil }
        apply(hook.events)
        return hook.payload
    }

    func receive(statusLine payload: JSONValue) {
        lock.lock()
        let events = translator.translate(statusLine: payload)
        lock.unlock()
        apply(events)
    }

    func processExited() {
        guard state.status != .ended else { return }
        apply([.sessionEnded(reason: "process_exit")])
    }

    /// Also for what the server itself knows of, outside the agent's hooks (a request it timed out).
    func apply(_ events: [SessionEvent]) {
        guard !events.isEmpty else { return }
        let now = Date()
        lock.lock()
        for event in events {
            _state.apply(event, at: now)
            if case .usageUpdated = event { continue }
            lastActivityAt = now
            if case .promptSubmitted = event { _reviewed = false }   // a new turn has nothing reviewed yet
            switch event {
            case .promptSubmitted, .sessionEnded: startupMenu = nil   // from here on its dialogs come with hooks
            default: break
            }
        }
        lock.unlock()
        onChange?()
    }

    /// What a webhook calls this session (ADR 0017): its rename or AI title, else its folder's name, never the
    /// first prompt, which may hold paths, logs or secrets and would go to a third party.
    var webhookName: String {
        lock.lock()
        let name = nameIsOwn ? _customName?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        lock.unlock()
        let folder = (projectPath as NSString).lastPathComponent
        let text = name.flatMap { $0.isEmpty ? nil : $0 } ?? (folder.isEmpty || folder == "/" ? "Session" : folder)
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > Self.webhookNameLimit ? String(line.prefix(Self.webhookNameLimit)) + "…" : line
    }

    static let webhookNameLimit = 60

    public var json: SessionJSON {
        lock.lock()
        let state = _state
        let customName = _customName
        let reviewed = _reviewed
        let lastActivityAt = self.lastActivityAt
        let waitingInTerminal = startupMenu?.isShowing == true
        lock.unlock()
        let label = agent.id == AgentRegistry.defaultAgent.id ? nil : agent.displayName
        return SessionJSON(
            id: id, agentId: agent.id, agentName: agent.displayName, projectPath: projectPath,
            projectName: (projectPath as NSString).lastPathComponent,
            title: RowText.title(customName: customName, firstPrompt: state.firstPrompt), customName: customName,
            subtitle: RowText.subtitle(for: state, agentName: label), status: state.status.name,
            createdAt: createdAt.timeIntervalSince1970, lastActivityAt: lastActivityAt.timeIntervalSince1970,
            reviewed: reviewed,
            hasConversation: state.firstPrompt != nil || state.lastMessage != nil || resumeHint != nil,
            waitingInTerminal: waitingInTerminal, state: StateJSON(state))
    }

    var snapshot: OpenSessionSnapshot {
        let state = self.state
        return OpenSessionSnapshot(agentId: agent.id, projectPath: projectPath, createdAt: createdAt, state: state,
                                   selected: false, fallbackResumeId: resumeHint,
                                   title: customName ?? state.firstPrompt, reviewed: reviewed ? true : nil)
    }
}
