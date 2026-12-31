import AppKit
import Observation
import AgentMasterCore
import AgentMasterWire
import AgentMasterBridge
import TerminalKit
import AgentMasterUI


@MainActor
@Observable
final class AppModel {
    var appearance = AppAppearance.saved {
        didSet {
            if appearance != oldValue { NSApplication.shared.appearance = appearance.native }
        }
    }

    private(set) var sessions: [SessionController] = [] {
        didSet { persistOpenSessions() }
    }
    var selectedId: String? {
        didSet {
            markSeen()
            persistOpenSessions()
        }
    }
    /// The overview fills the main area instead of the selected session (ADR 0018). Picking a session with
    /// `select` leaves it; closing one from it, which moves the selection, does not.
    var showingOverview = false {
        didSet { markSeen() }
    }
    var errorMessage: String?
    var forking = false
    private(set) var recentProjects: [String] = []

    @ObservationIgnored private let paths = AppPaths.standard
    /// The login shell's environment once captured; Settings resolves model aliases against it.
    private(set) var capturedEnvironment: [String: String]?
    /// The models each agent's CLI lists, by agent id, once asked; until then the model can only be typed.
    private(set) var modelCatalog: [String: [AgentChoice]] = [:]
    @ObservationIgnored private var requestedModels = false

    @ObservationIgnored private let recents = RecentProjects(defaults: .standard)
    @ObservationIgnored private let preferenceStore = AgentPreferenceStore(defaults: .standard)
    @ObservationIgnored private let journal = OpenSessionJournal(fileURL: AppPaths.standard.openSessionsURL)
    /// Don't save a partial list while rebuilding the sidebar.
    @ObservationIgnored private var restoring = false
    @ObservationIgnored private var server: HookServer?
    @ObservationIgnored private let newSessionPanel = NewSessionPanel()
    @ObservationIgnored private var environmentTask: Task<[String: String], Never>?
    /// Policy checks waiting on a card; unanswered ones go back to the terminal, since the user is at this Mac
    /// (ADR 0017). Approvals and questions get no card: Claude Code draws its own prompt in the terminal while
    /// the hook waits, so they are answered at once and only post a notification.
    @ObservationIgnored let requests = ActionRequestStore(timeoutDecision: nil)
    @ObservationIgnored private let policyBook = PolicyBook()
    /// Which agent each session runs, for the hook thread, which cannot read `sessions`.
    @ObservationIgnored private let sessionAgents = SessionAgents()
    /// The open requests, for the cards; kept in step with `requests` on the main actor.
    private(set) var pendingRequests: [ActionRequestJSON] = []
    /// The session in the rename dialog, and the name typed there.
    var renaming: SessionController?
    var renameState = RenameState()
    @ObservationIgnored private let notifications = AppNotifications()

    init() {
        NSApplication.shared.appearance = appearance.native
        recentProjects = recents.paths
        // The login shell can take seconds; start it now so the first session does not wait.
        environmentTask = Task.detached {
            LaunchEnvironment.captureLoginShell() ?? ProcessInfo.processInfo.environment
        }
        do {
            try paths.prepare()
            paths.removeAllSessionDirectories()
            let requests = self.requests, policyBook = self.policyBook, sessionAgents = self.sessionAgents
            requests.onChange = { request in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.requestChanged(request) }
                }
            }
            let server = HookServer(socketPath: paths.socketPath) { message, reply in
                if message.kind == .statusline { policyBook.observe(statusLine: message.payload, sessionId: message.sessionId) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.route(message) }
                }
                guard message.kind == .request else { return }
                // On this thread, so a tool call nothing objects to is answered at once (ADR 0017).
                guard let agent = sessionAgents[message.sessionId] else { return reply(nil) }
                HookRequestRouter.route(sessionId: message.sessionId, payload: message.payload, reply: reply, agent: agent,
                                        settings: GeneralSettings.policies(.standard), policies: policyBook,
                                        requests: requests, remote: false) { _ in }
            }
            try server.start()
            self.server = server
            notifications.onOpen = { id in MainActor.assumeIsolated { self.select(id) } }
            notifications.start()
            // Coming back to the app with a finished session on screen counts as looking at it.
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                   queue: .main) { _ in MainActor.assumeIsolated { self.markSeen() } }
        } catch {
            errorMessage = "Could not start the hook server: \(error)"
        }
        if GeneralSettings.restoreSessionsOnLaunch(.standard) {
            restoreOpenSessions(journal.load())
        }
        Task { _ = await environment() }
    }

    /// Listing models invokes Codex and Kiro. The terminal doesn't need either list to resume.
    func loadModelsIfNeeded() {
        guard !requestedModels else { return }
        requestedModels = true
        Task {
            let environment = await environment()
            modelCatalog = await Task.detached(priority: .utility) {
                AgentRegistry.modelCatalog(environment: environment)
            }.value
        }
    }

    var selected: SessionController? {
        sessions.first { $0.id == selectedId }
    }

    var taskRoots: [SessionController] {
        var seen = Set<UUID>()
        return sessions.filter { seen.insert($0.tab.taskID).inserted }
    }

    func siblings(of session: SessionController) -> [SessionController] {
        sessions.filter { $0.tab.taskID == session.tab.taskID }
    }

    var taskRows: [SessionRowModel] {
        let tasks = Dictionary(grouping: sessions, by: \.tab.taskID)
        return taskRoots.map { root in
            let members = tasks[root.tab.taskID] ?? [root]
            let current = members.first(where: { $0.tab.current }) ?? root
            let status = members.contains(where: { $0.state.status == .needsAttention }) ? SessionStatus.needsAttention :
                members.contains(where: { $0.state.status == .running }) ? .running : current.state.status
            let failed = status == .ended &&
                (current.state.exitCode.map { $0 != 0 } ?? (current.state.endReason == "process_exit"))
            let detail: String
            if members.count > 1 {
                detail = current === root ? "\(members.count) tabs" : "\(current.displayTitle) · \(members.count) tabs"
            } else {
                detail = root.terminal == nil ? "Saved" : SessionSubtitle.text(for: root.state)
            }
            return SessionRowModel(id: root.id, projectPath: root.projectPath, title: root.displayTitle,
                                   subtitle: "\(root.agent.displayName) · \(detail)", status: status,
                                   lastActivityAt: members.map { $0.state.lastActivityAt ?? $0.createdAt }.max() ?? root.createdAt,
                                   unseen: members.contains(where: \.unseen), failed: failed, glyph: root.agent.glyph)
        }
    }

    func selectTask(_ id: String?) {
        guard let root = sessions.first(where: { $0.id == id }) else { return }
        let remember = UserDefaults.standard.object(forKey: GeneralSettings.rememberBranchKey) as? Bool ?? true
        let current = siblings(of: root).first { $0.tab.current }
        select(remember ? current?.id ?? root.id : root.id)
    }

    func cycleTab(_ direction: SessionTabDirection) -> Bool {
        guard !overviewShowing, let selected else { return false }
        let visible = siblings(of: selected).map(\.id)
        guard let id = direction.destination(from: selected.id, visible: visible) else { return false }
        select(id)
        return true
    }

    private func sessionChanged(_ session: SessionController) {
        // The CLI reports SessionStart before a Claude fork necessarily exists on disk.
        if let seed = session.tab.seed, let child = session.resumeHint,
           session.state.firstPrompt != nil, session.agent.resumeId(from: session.state) == child,
           let path = session.state.transcriptPath, (path as NSString).lastPathComponent == child + ".jsonl" {
            session.tab.seed = nil
            persistOpenSessions()
            if journal.load().contains(where: { $0.resumeId == child && $0.tab?.seed == nil }) {
                SessionFork.discardSnapshot(paths: paths, child: child, seed: seed)
            }
        } else {
            persistOpenSessions()
        }
    }

    func newSessionHere(_ session: SessionController) async {
        guard sessions.contains(where: { $0 === session }) else { return }
        await startSession(in: session.directory, agent: session.agent,
                           tab: SessionTab(taskID: session.tab.taskID, startedBlank: true))
    }

    /// The turns a Claude or Codex session can be forked from.
    func forkTurns(of session: SessionController) async throws -> [ForkTurn] {
        if session.agentId == "claude" {
            guard let path = session.state.transcriptPath else { return [] }
            return await Task.detached(priority: .userInitiated) { SessionFork.claudeTurns(transcript: path) }.value
        }
        guard let source = session.conversationID else { return [] }
        let directory = session.directory, base = await environment()
        return try await Task.detached(priority: .userInitiated) {
            try SessionFork.codexTurns(of: source, directory: directory, environment: base)
        }.value
    }

    /// `throughTurn` is the last turn the fork keeps; nil keeps them all.
    func fork(_ session: SessionController, name: String, throughTurn: String? = nil) async {
        guard !forking, sessions.contains(where: { $0 === session }) else { return }
        if let issue = session.forkIssue { errorMessage = issue; return }
        guard let source = session.conversationID else { return }
        forking = true
        defer { forking = false }
        let agent = session.agent, paths = self.paths, directory = session.directory
        let base = await environment(), transcript = session.state.transcriptPath
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try SessionFork.prepare(agentID: agent.id, sourceID: source, transcript: transcript,
                                        directory: directory, paths: paths, environment: base, name: name,
                                        throughTurn: throughTurn)
            }.value
            let tab = SessionTab(taskID: session.tab.taskID, seed: result.seed)
            if await startSession(in: directory, agent: agent, resumeId: result.id, title: name,
                                  tab: tab, inherited: session.preferences) == nil {
                if let seed = result.seed { SessionFork.discardSnapshot(paths: paths, child: result.id, seed: seed) }
            } else if result.nameSyncFailed {
                errorMessage = "The branch was created. Its name was saved in AgentMaster, but Codex couldn’t update its own title."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// The user picked a session (sidebar, ⌘1…9, a notification, an overview row): show its terminal.
    func select(_ id: String?) {
        if let id {
            // A notification or an Overview click can arrive after its session has closed.
            guard let session = sessions.first(where: { $0.id == id }) else { return }
            if selected?.tab.taskID != session.tab.taskID,
               UserDefaults.standard.object(forKey: GeneralSettings.keepPanelKey) as? Bool == false {
                session.panelHidden = true
            }
            for member in siblings(of: session) { member.tab.current = member === session }
        }
        selectedId = id
        showingOverview = false
    }

    /// Whether the overview is on screen; off while it is turned off in Settings.
    var overviewShowing: Bool { showingOverview && GeneralSettings.overview(.standard) }

    /// ⌘0: the overview, or back to the selected session when it is already showing.
    func toggleOverview() {
        guard GeneralSettings.overview(.standard) else { return }
        showingOverview.toggle()
    }

    var overviewEntries: [OverviewEntry] { sessions.map(\.overviewEntry) }

    /// "Got it" on a board card: for a done task the session counts as seen, so its card and sidebar dot go;
    /// any other card stays away until its task changes.
    func acknowledge(_ card: BoardCard) {
        guard let session = sessions.first(where: { $0.id == card.sessionId }) else { return }
        if card.status == .done { session.unseen = false } else { session.dismissed.insert(card.key) }
    }

    /// ⌘N: another session next to the selected one, running the same agent unless `agent` is given;
    /// the folder picker only when nothing is open.
    func newSessionInCurrentProject(agent: (any AgentKind)? = nil) {
        let agent = agent ?? AgentRegistry.agentForNewSession(selectedAgentId: selected?.agentId)
        guard let project = selected?.directory else { return chooseProjectAndStart(agent: agent) }
        start(in: project, agent: agent)
    }

    func start(in projectPath: String, agent: any AgentKind = AgentRegistry.defaultAgent) {
        Task { await startSession(in: projectPath, agent: agent) }
    }

    func chooseProjectAndStart(agent: any AgentKind = AgentRegistry.defaultAgent) {
        guard let path = chooseFolder(prompt: "Start Session") else { return }
        start(in: path, agent: agent)
    }

    func chooseFolder(prompt: String = "Choose") -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path
    }

    /// Whether the agent's binary can be found, with the same lookup Settings and the new-session panel use.
    func isInstalled(_ agent: any AgentKind) -> Bool {
        agent.executable.locate(environment: capturedEnvironment ?? ProcessInfo.processInfo.environment) != nil
    }

    /// Every agent's glyph, model choices, current default and whether it is installed, for the new-session panel.
    func newSessionAgents() -> [NewSessionAgent] {
        let environment = capturedEnvironment ?? ProcessInfo.processInfo.environment
        return AgentRegistry.all.map { agent in
            let modelOption = agent.options(environment: capturedEnvironment ?? [:], models: modelCatalog[agent.id])
                .first { $0.id == AgentOption.modelId }
            var choices: [AgentChoice] = []
            var allowsCustom = false
            if case let .choice(values, custom)? = modelOption?.kind {
                choices = values
                allowsCustom = custom
            }
            return NewSessionAgent(id: agent.id, name: agent.displayName, glyph: agent.glyph, modelChoices: choices,
                                   allowsCustomModel: allowsCustom,
                                   defaultModel: preferenceStore.preferences(for: agent.id).string(AgentOption.modelId),
                                   location: agent.executable.locate(environment: environment),
                                   missingHint: "Not found. Install \(agent.executable.name) or set \(agent.executable.overrideVariable).")
        }
    }

    /// Every ＋: the floating new-session panel, for `project` or (nil) any recent project.
    func showNewSession(project: String?) {
        loadModelsIfNeeded()
        newSessionPanel.show(NewSessionPicker(model: self, project: project, close: newSessionPanel.close))
    }

    func start(_ request: NewSessionRequest) {
        let agent = AgentRegistry.agent(id: request.agentId) ?? AgentRegistry.defaultAgent
        Task { await startSession(in: request.projectPath, agent: agent, title: request.title, model: request.model) }
    }

    /// `model` overrides the agent's default model for this launch only.
    @discardableResult
    func startSession(in projectPath: String, agent: any AgentKind = AgentRegistry.defaultAgent,
                      resumeId: String? = nil, title: String? = nil, model: String? = nil,
                      tab: SessionTab = SessionTab(), inherited: AgentPreferences? = nil) async -> String? {
        do {
            let base = await environment()
            var preferences = inherited ?? preferenceStore.preferences(for: agent.id)
            if let model { preferences.values[AgentOption.modelId] = model }
            let session = SessionController(agent: agent, projectPath: projectPath, resumeHint: resumeId,
                                            tab: tab, preferences: preferences)
            session.customName = title
            try launch(session, environment: base)
            sessions.append(session)
            select(session.id)
            recents.record(projectPath)
            recentProjects = recents.paths
            return session.id
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// SwiftUI cancels the loading view when the user switches tabs or opens Overview.
    func resumeIfNeeded(_ session: SessionController) async {
        let base = await environment()
        guard !Task.isCancelled, selected === session, !overviewShowing, session.terminal == nil else { return }
        do {
            try launch(session, environment: base)
        } catch {
            session.resumeError = error.localizedDescription
        }
    }

    private func launch(_ session: SessionController, environment: [String: String]) throws {
        let agent = session.agent
        let launch = try agent.launch(AgentLaunchRequest(
            sessionId: session.id, preferences: session.preferences, environment: environment, paths: paths,
            resumeId: session.resumeHint, projectPath: session.projectPath, forkSeed: session.tab.seed,
            forkName: session.tab.seed == nil ? nil : session.customName))
        // A saved tab or fork can carry preferences from before the last Settings change.
        let workspace = agent is CodexAgent
            ? CodexAgent.workspaceArguments(preferences: preferenceStore.preferences(for: agent.id)) : []
        // Before the agent starts, so its first hook already finds which agent it is.
        sessionAgents[session.id] = agent
        session.onStateChange = { [weak self, weak session] in
            guard let self, let session else { return }
            self.sessionChanged(session)
        }
        session.start(TerminalLaunch(executable: launch.executable, args: workspace + launch.args,
                                     environment: launch.environment, currentDirectory: session.projectPath))
    }

    /// Opens the rename dialog in the main window.
    func beginRename(_ session: SessionController) {
        renameState = RenameState()
        renameState.begin(session.id, title: session.displayTitle)
        renaming = session
    }

    /// A blank name clears the custom title, so the row falls back to the first prompt.
    func rename(_ id: String, to name: String) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        session.customName = trimmed.isEmpty ? nil : trimmed
        persistOpenSessions()
    }

    /// Summarizes and reviews a session from its transcript in the background; the result shows in the inspector.
    func summarize(_ id: String) {
        guard let session = sessions.first(where: { $0.id == id }), session.summary != .running else { return }
        select(id)
        session.panelHidden = false
        session.inspectingPreview = session.preview != nil
        UserDefaults.standard.set(false, forKey: InspectorSettings.collapsedKey)
        guard let agent = AgentRegistry.agent(id: session.agentId), let path = session.state.transcriptPath else {
            session.summary = .failed("There is no transcript yet. Send the agent a prompt first.")
            return
        }
        session.summary = .running
        let directory = paths.supportDirectory
        Task {
            let environment = await environment()
            do {
                let entries = await Task.detached { agent.transcript(at: path) }.value
                session.summary = .done(try await SessionSummary.run(entries: entries, environment: environment,
                                                                     directory: directory))
            } catch {
                session.summary = .failed(error.localizedDescription)
            }
        }
    }

    func toggleInspector(collapsed: Bool) {
        guard !overviewShowing, let session = selected else { return }
        if session.preview != nil {
            session.panelHidden.toggle()
            if session.panelHidden, let view = session.terminal?.view { view.window?.makeFirstResponder(view) }
            return
        }
        let visible = !session.panelHidden && !collapsed
        session.panelHidden = false
        UserDefaults.standard.set(visible, forKey: InspectorSettings.collapsedKey)
    }

    /// ⌘W. Returns false when there is no session, so the window closes as usual.
    func closeSelected() -> Bool {
        guard let selectedId else { return false }
        if !overviewShowing, let session = selected, session.preview != nil, !session.panelHidden {
            session.closePreview()
            return true
        }
        close(selectedId)
        return true
    }

    func close(_ id: String) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        let family = siblings(of: session)
        let closingMain = family.first === session && family.count > 1
        if session.state.status.needsCloseConfirmation || closingMain {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Close “\(session.displayTitle)”?"
            let agentName = AgentRegistry.agent(id: session.agentId)?.displayName ?? "The agent"
            let running = session.state.status.needsCloseConfirmation ? "\(agentName) is still working. " : ""
            alert.informativeText = running + (closingMain
                ? "The other tabs will stay open. The next session will become the main tab."
                : "Closing ends the process. The saved transcript will stay on disk.")
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let remaining = family.filter { $0 !== session }
        let next = remaining.first?.id ?? SessionGrouping.selectionAfterClosing(id, in: taskRows)
        sessions.removeAll { $0.id == id }
        if selectedId == id {
            let showing = showingOverview
            select(next)
            showingOverview = showing
        }
        if let seed = session.tab.seed, let child = session.resumeHint {
            SessionFork.discardSnapshot(paths: paths, child: child, seed: seed)
        }
        persistOpenSessions()
        session.terminal?.terminate()
        sessionAgents[id] = nil
        requests.expire(sessionId: id, reason: "session closed")
        notifications.remove(id: "needs-\(id)")
        notifications.remove(id: "turn-\(id)")
        policyBook.remove(sessionId: id)
        // claude reads settings.json only at startup, so it can go as soon as the process is signalled.
        paths.removeSessionDirectory(sessionId: id)
    }

    func shutdown() {
        // Terminating below marks every session ended; the journal must keep what was open.
        journal.freeze()
        // Before stopping the hook server, which would release a Codex policy check with no output: "run it".
        requests.expireAll(reason: "AgentMaster quit")
        server?.stop()
        server = nil
        sessions.forEach { $0.terminal?.terminate() }
    }

    private func persistOpenSessions() {
        guard !restoring else { return }
        journal.save(RestorePlan.records(from: sessions.map {
            OpenSessionSnapshot(agentId: $0.agentId, projectPath: $0.projectPath, createdAt: $0.createdAt,
                                state: $0.state, selected: $0.id == selectedId, fallbackResumeId: $0.resumeHint,
                                title: $0.customName ?? $0.state.firstPrompt, tab: $0.tab)
        }, agents: AgentRegistry.all))
    }

    private func restoreOpenSessions(_ records: [OpenSessionRecord]) {
        let plan = RestorePlan.make(records: records, agents: AgentRegistry.all) { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        guard !plan.isEmpty else { return }
        restoring = true
        var selected: String?
        var defaults: [String: AgentPreferences] = [:]
        sessions = plan.compactMap { record in
            guard let agent = AgentRegistry.agent(id: record.agentId) else { return nil }
            let preferences = defaults[agent.id] ?? preferenceStore.preferences(for: agent.id)
            defaults[agent.id] = preferences
            let session = SessionController(agent: agent, projectPath: record.projectPath, resumeHint: record.resumeId,
                                            createdAt: record.createdAt, lastActivityAt: record.lastActivityAt,
                                            tab: record.tab ?? SessionTab(), preferences: preferences)
            session.customName = record.title
            if record.selected { selected = session.id }
            return session
        }
        select(selected ?? sessions.first?.id)
        restoring = false
    }

    private func environment() async -> [String: String] {
        if let capturedEnvironment { return capturedEnvironment }
        let captured = await environmentTask?.value ?? ProcessInfo.processInfo.environment
        capturedEnvironment = captured
        return captured
    }

    private func route(_ message: WireMessage) {
        guard let session = sessions.first(where: { $0.id == message.sessionId }) else { return }
        switch message.kind {
        case .statusline: session.receive(statusLine: message.payload)
        case .event, .request:
            guard let payload = session.receive(hook: message.payload) else { return }
            let event = payload["hook_event_name"]?.stringValue
            let needsYouId = "needs-\(session.id)"
            // An approval or a question is answered in the terminal (see `requests`); only tell the user.
            if event == "PermissionRequest" || (event == "PreToolUse" && payload["tool_name"]?.stringValue == "AskUserQuestion") {
                let input = payload["tool_input"] ?? .null
                let body = event == "PermissionRequest"
                    ? ToolClassifier.kind(name: payload["tool_name"]?.stringValue ?? "tool", input: input).title
                    : input["questions"]?[0]?["question"]?.stringValue ?? "The agent has a question."
                notifyNeedsYou(id: needsYouId, heading: event == "PermissionRequest" ? "Approval needed" : "Question",
                               body: body, session: session)
            } else if ["PostToolUse", "UserPromptSubmit", "Stop", "SessionEnd"].contains(event) {
                notifications.remove(id: needsYouId)
            }
            // No request outlives its turn: a hook still waiting then was cancelled, or answered in the terminal.
            switch event {
            case "UserPromptSubmit":
                requests.expire(sessionId: session.id, reason: "answered in the terminal")
                session.unseen = false
            case "Stop":
                requests.expire(sessionId: session.id, reason: "turn ended")
                AlertSound.alert()   // not left to the bell: Claude Code does not ring it in this terminal
                titleIfNeeded(session)
                if !isLooking(at: session.id) { session.unseen = true }
                writeBoard(session)
                if GeneralSettings.notifyTurnFinished(.standard), !isLooking(at: session.id) {
                    notifications.post(id: "turn-\(session.id)", title: "Turn finished · \(session.displayTitle)",
                                       body: "Ready for your next message.", sessionId: session.id, sound: false)
                }
            case "SessionEnd": requests.expire(sessionId: session.id, reason: "session ended")
            default: break
            }
        }
    }

    // MARK: requests

    private func requestChanged(_ request: ActionRequestJSON) {
        pendingRequests = requests.open
        let id = "request-\(request.id)"
        guard request.status == "pending" else { return notifications.remove(id: id) }
        guard let session = sessions.first(where: { $0.id == request.sessionId }) else { return }
        notifyNeedsYou(id: id, heading: "Policy check", body: request.title, session: session)
    }

    /// Unless turned off in General settings, or the user is looking at the session.
    private func notifyNeedsYou(id: String, heading: String, body: String, session: SessionController) {
        guard GeneralSettings.notifyNeedsYou(.standard), !isLooking(at: session.id) else { return }
        notifications.post(id: id, title: "\(heading) · \(session.displayTitle)", body: body, sessionId: session.id)
    }

    /// The user has this session in front of them, so a notification would only interrupt.
    private func isLooking(at sessionId: String) -> Bool {
        NSApp.isActive && !overviewShowing && selectedId == sessionId
    }

    /// The card for the selected session's oldest open request.
    func decisionCard(for sessionId: String) -> DecisionCardModel? {
        guard let request = pendingRequests.first(where: { $0.sessionId == sessionId }) else { return nil }
        let kind: DecisionCardModel.Kind = request.kind == "policy" ? .policy : request.kind == "question" ? .question : .permission
        let questions = (request.input["questions"]?.arrayValue ?? []).map { question in
            DecisionCardModel.Question(
                text: question["question"]?.stringValue ?? "", header: question["header"]?.stringValue,
                options: (question["options"]?.arrayValue ?? []).map {
                    DecisionCardModel.Option(label: $0["label"]?.stringValue ?? "", detail: $0["description"]?.stringValue)
                })
        }
        let detail = request.input["command"]?.stringValue ?? request.input["file_path"]?.stringValue ?? ""
        // Codex takes no "ask", so handing a policy check back there would deny it.
        let agentId = sessions.first { $0.id == sessionId }?.agentId
        return DecisionCardModel(id: request.id, kind: kind, title: request.title, detail: detail, reason: request.reason,
                                 questions: questions, canHandBack: agentId == ClaudeCodeAgent().id)
    }

    /// A card's answer. One answered elsewhere first (in the terminal, or after it timed out) is just gone.
    /// Then the keyboard goes back to the session's terminal, so the user can type on without a click.
    func answer(_ requestId: String, _ decision: RemoteDecision, forSession: Bool = false) {
        let sessionId = pendingRequests.first { $0.id == requestId }?.sessionId
        _ = try? requests.answer(requestId, decision: decision, forSession: forSession)
        guard let view = sessions.first(where: { $0.id == sessionId })?.terminal?.view else { return }
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }

    /// A finished turn on screen has been seen.
    private func markSeen() {
        guard let selected, selected.unseen, isLooking(at: selected.id) else { return }
        selected.unseen = false
    }

    /// After every turn while the overview is on: Haiku names the session's task from the end of its transcript
    /// (ADR 0018). A failed or unparsable answer keeps the last one.
    private func writeBoard(_ session: SessionController) {
        guard GeneralSettings.progressSummaries(.standard), let prompt = session.state.firstPromptText,
              let agent = AgentRegistry.agent(id: session.agentId), let path = session.state.transcriptPath else { return }
        let reply = session.state.lastMessage
        let directory = paths.supportDirectory
        Task {
            let environment = await environment()
            let entries = await Task.detached { agent.transcript(at: path) }.value
            guard let item = try? await SessionBoard.run(prompt: prompt, entries: entries, environment: environment,
                                                         directory: directory),
                  session.state.lastMessage == reply   // a later turn's card is on its way
            else { return }
            session.item = item
        }
    }

    /// After a turn ends: once per session, a short AI title from its first prompt and the reply, unless it has a name.
    private func titleIfNeeded(_ session: SessionController) {
        guard GeneralSettings.aiSessionTitles(.standard), !session.titleClaimed,
              let prompt = SessionTitler.prompt(for: session.state, customName: session.customName) else { return }
        session.titleClaimed = true
        let reply = session.state.lastMessage
        let directory = paths.supportDirectory
        Task {
            let environment = await environment()
            guard let title = try? await SessionTitler.run(prompt: prompt, reply: reply, environment: environment,
                                                           directory: directory),
                  session.customName == nil else { return }
            session.customName = title
            persistOpenSessions()
        }
    }
}

/// Session id → agent, behind a lock, for the hook server's thread.
final class SessionAgents: @unchecked Sendable {
    private let lock = NSLock()
    private var agents: [String: any AgentKind] = [:]

    subscript(id: String) -> (any AgentKind)? {
        get { lock.lock(); defer { lock.unlock() }; return agents[id] }
        set { lock.lock(); agents[id] = newValue; lock.unlock() }
    }
}
