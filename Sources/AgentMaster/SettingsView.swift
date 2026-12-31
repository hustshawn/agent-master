import SwiftUI
import AgentMasterCore
import AgentMasterBridge
import AgentMasterUI

/// Defaults for new sessions, one page per agent. Values live in UserDefaults via AgentPreferenceStore.
struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var preferences: [String: AgentPreferences] = [:]
    @State private var selection = AgentRegistry.defaultAgent.id
    @State private var restoreSessions = true
    @State private var aiSessionTitles = true
    @State private var overview = true
    @State private var progressSummaries = true
    @State private var notifyNeedsYou = true
    @State private var notifyTurnFinished = false
    @State private var alertSound = AlertSound.saved
    @State private var rememberBranch = true
    @State private var keepPanel = true
    @State private var hotkeys = HotkeyMap()
    @State private var switchProblem: String?
    @State private var policies = GeneralSettings.policies(.standard)
    /// As typed, blank lines included; saved as the patterns without them.
    @State private var patternsText = GeneralSettings.policies(.standard).dangerousBash.patterns.joined(separator: "\n")
    private let store = AgentPreferenceStore(defaults: .standard)

    private func options(for agent: any AgentKind) -> [AgentOption] {
        var options = agent.options(environment: model.capturedEnvironment ?? [:], models: model.modelCatalog[agent.id])
        if agent is CodexAgent {
            let activity = options.firstIndex { $0.id == CodexAgent.hooksOption } ?? options.endIndex
            options.insert(CodexAgent.workspaceOption, at: activity)
        }
        return options
    }

    var body: some View {
        let environment = model.capturedEnvironment ?? ProcessInfo.processInfo.environment
        SettingsScreen(
            agents: AgentRegistry.all.map { agent in
                SettingsAgentPage(
                    id: agent.id, name: agent.displayName, glyph: agent.glyph,
                    location: agent.executable.locate(environment: environment).map(Self.abbreviatingHome),
                    missingHint: "Not found. Install \(agent.executable.name) or set \(agent.executable.overrideVariable).",
                    options: options(for: agent))
            },
            preferences: { preferences[$0] ?? store.preferences(for: $0) },
            isForcedOn: { agentId, optionId in
                AgentRegistry.agent(id: agentId)?.isForcedOn(
                    optionId: optionId, preferences: preferences[agentId] ?? store.preferences(for: agentId)) ?? false
            },
            onSet: { agentId, optionId, value in
                var prefs = preferences[agentId] ?? store.preferences(for: agentId)
                prefs.values[optionId] = value
                preferences[agentId] = prefs
            }, selection: $selection, onReset: resetPage, onCancel: close, onSave: save) {
            Section {
                AppearancePicker(selection: $model.appearance).pickerStyle(.segmented)
            }
            Section {
                Toggle(isOn: $restoreSessions) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Restore sessions on launch")
                        Text("Reopen all tabs and resume the selected session. Other sessions start when you open them.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $aiSessionTitles) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("AI session titles")
                        Text("After a session's first turn, Claude Haiku names it from the prompt and the reply. Needs Claude Code.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Overview") {
                Toggle(isOn: $overview) {
                    settingLabel("Overview",
                                 note: "At the top of the sidebar (⌘0): a board of what needs you, what is in progress and what finished unseen, across sessions.")
                }
                Toggle(isOn: $progressSummaries) {
                    settingLabel("AI task cards",
                                 note: "After each turn, Claude Haiku reads the end of the conversation and lists its tasks for the board. Needs Claude Code.")
                }
                .disabled(!overview)
            }
            Section("Notifications") {
                Toggle(isOn: $notifyNeedsYou) {
                    settingLabel("When a session needs you",
                                 note: "An approval, a question or a policy check in a session you are not looking at.")
                }
                Toggle(isOn: $notifyTurnFinished) {
                    settingLabel("When a turn finishes", note: "A banner, for a session you are not looking at.")
                }
                // Plays on a choice, not when `load` or a reset sets the value.
                Picker(selection: Binding(get: { alertSound }, set: { alertSound = $0; $0.play() })) {
                    ForEach(AlertSound.bundled, id: \.self) { Text($0.title).tag($0) }
                    Divider()
                    ForEach([AlertSound.system, .none], id: \.self) { Text($0.title).tag($0) }
                } label: {
                    settingLabel("Alert sound",
                                 note: "When a turn finishes in any session, when a session needs you, and when an agent rings the terminal bell.")
                }
            }
            Section("Tabs and panels") {
                Toggle("Remember the last tab for each task", isOn: $rememberBranch)
                Toggle("Keep the right panel open when switching tasks", isOn: $keepPanel)
            }
        } policies: {
            policySections
        } shortcuts: {
            Section("Session tabs") {
                LabeledContent("Next visible tab", value: "⌃ Tab")
                LabeledContent("Previous visible tab", value: "⌃ ⇧ Tab")
            }
            Section {
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 3) {
                        Picker("", selection: Binding(get: { hotkeys.switchModifiers }, set: setSwitchModifiers)) {
                            ForEach(HotkeyMap.switchModifierChoices, id: \.self) { Text($0.symbols + "1…9").tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        if let switchProblem {
                            Text(switchProblem).font(.caption).foregroundStyle(.orange)
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Switch to session 1…9")
                        Text("9 is the last session. Hold the modifiers to see each session's number.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(AppHotkeys.all) { action in
                    LabeledContent(action.title) {
                        HStack(spacing: 6) {
                            HotkeyRecorder(hotkey: hotkeys.hotkey(for: action),
                                           validate: { hotkeys.problem(with: $0, for: action.id, among: AppHotkeys.all) },
                                           onSet: { hotkeys.set($0, for: action.id) })
                            Button { hotkeys.reset(action.id) } label: { Image(systemName: "arrow.uturn.backward") }
                                .buttonStyle(.borderless)
                                .help("Restore \(action.defaultHotkey?.symbols ?? "no shortcut")")
                                .opacity(hotkeys.isCustomized(action.id) ? 1 : 0)
                                .disabled(!hotkeys.isCustomized(action.id))
                        }
                    }
                }
            } footer: {
                Text("Click a shortcut, then type the new one. Esc cancels, Delete removes it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: load)
        .onDisappear { model.appearance = AppAppearance.saved }
    }

    private func load() {
        model.loadModelsIfNeeded()
        let defaults = UserDefaults.standard
        selection = model.selected?.agentId ?? AgentRegistry.defaultAgent.id
        preferences = [:]
        restoreSessions = GeneralSettings.restoreSessionsOnLaunch(defaults)
        aiSessionTitles = GeneralSettings.aiSessionTitles(defaults)
        overview = GeneralSettings.overview(defaults)
        progressSummaries = defaults.object(forKey: GeneralSettings.progressSummariesKey) as? Bool ?? true
        notifyNeedsYou = GeneralSettings.notifyNeedsYou(defaults)
        notifyTurnFinished = GeneralSettings.notifyTurnFinished(defaults)
        alertSound = AlertSound.saved
        keepPanel = defaults.object(forKey: GeneralSettings.keepPanelKey) as? Bool ?? true
        rememberBranch = defaults.object(forKey: GeneralSettings.rememberBranchKey) as? Bool ?? true
        hotkeys = defaults.string(forKey: HotkeyMap.storageKey).flatMap(HotkeyMap.init(rawValue:)) ?? HotkeyMap()
        switchProblem = nil
        policies = GeneralSettings.policies(defaults)
        patternsText = policies.dangerousBash.patterns.joined(separator: "\n")
    }

    private func resetPage() {
        switch selection {
        case "general":
            model.appearance = .dark
            restoreSessions = true
            aiSessionTitles = true
            overview = true
            progressSummaries = true
            notifyNeedsYou = true
            notifyTurnFinished = false
            alertSound = .marimba
            rememberBranch = true
            keepPanel = true
        case "policies":
            policies = PolicySettings()
            patternsText = ""
        case "shortcuts":
            hotkeys = HotkeyMap()
            switchProblem = nil
        default:
            preferences[selection] = AgentPreferences()
        }
    }

    private func close() {
        model.appearance = AppAppearance.saved
        NSApp.keyWindow?.performClose(nil)
    }

    private func save() {
        AppAppearance.saved = model.appearance
        AlertSound.saved = alertSound
        for (id, prefs) in preferences {
            guard let agent = AgentRegistry.agent(id: id) else { continue }
            for option in options(for: agent) {
                store.set(prefs.values[option.id], agentId: id, optionId: option.id)
            }
        }
        let defaults = UserDefaults.standard
        defaults.set(restoreSessions, forKey: GeneralSettings.restoreSessionsOnLaunchKey)
        defaults.set(aiSessionTitles, forKey: GeneralSettings.aiSessionTitlesKey)
        defaults.set(overview, forKey: GeneralSettings.overviewKey)
        defaults.set(progressSummaries, forKey: GeneralSettings.progressSummariesKey)
        defaults.set(notifyNeedsYou, forKey: GeneralSettings.notifyNeedsYouKey)
        defaults.set(notifyTurnFinished, forKey: GeneralSettings.notifyTurnFinishedKey)
        defaults.set(rememberBranch, forKey: GeneralSettings.rememberBranchKey)
        defaults.set(keepPanel, forKey: GeneralSettings.keepPanelKey)
        defaults.set(hotkeys.rawValue, forKey: HotkeyMap.storageKey)
        GeneralSettings.setPolicies(policies, defaults)
        close()
    }

    /// The Policies page (ADR 0017): stored as one JSON value under the server's key name.
    @ViewBuilder
    private var policySections: some View {
        Section {
            policyNumber("Ask when a session costs (USD)",
                         note: "Asked once per session. Claude Code only: Codex and Kiro report no cost. The cost can lag one turn behind.",
                         value: \.cost.askAtUSD)
            policyNumber("Deny when a session costs (USD)", note: "Every tool call is denied from here on.",
                         value: \.cost.denyAtUSD)
            LabeledContent {
                PolicyNumberField(value: policies.maxToolCalls.map(Double.init)) { value in
                    updatePolicies { $0.maxToolCalls = value.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil } }
                }
            } label: {
                settingLabel("Ask after tool calls", note: "Per session; allowing lets as many more through. Blank or 0 is off.")
            }
        }
        Section {
            Toggle(isOn: Binding(get: { policies.dangerousBash.enabled },
                                 set: { value in updatePolicies { $0.dangerousBash.enabled = value } })) {
                settingLabel("Ask before dangerous commands",
                             note: "Built-in checks for rm -rf, forced pushes, git reset --hard, terraform apply, kubectl delete, DROP TABLE, curl piped to a shell and similar, plus your own patterns below. They read the command text, so eval, variables or a script get past them: a guard rail, not a sandbox. Not for Kiro, whose hooks cannot stop a call. In Codex, a call nobody answers is denied.")
            }
            TextEditor(text: $patternsText)
                .font(.system(size: 11, design: .monospaced))
                .frame(minHeight: 140)
                .onChange(of: patternsText) { _, text in
                    updatePolicies { policies in
                        policies.dangerousBash.patterns = text.split(separator: "\n")
                            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    }
                }
        } footer: {
            Text("Your own patterns: regular expressions, one per line, matched without regard to case against each command of the call. Changes apply from the next tool call.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func updatePolicies(_ change: (inout PolicySettings) -> Void) {
        change(&policies)
    }

    private func settingLabel(_ title: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// A dollar amount; blank or 0 turns the rule off.
    private func policyNumber(_ title: String, note: String, value: WritableKeyPath<PolicySettings, Double?>) -> some View {
        LabeledContent {
            PolicyNumberField(value: policies[keyPath: value]) { amount in
                updatePolicies { $0[keyPath: value] = amount }
            }
        } label: {
            settingLabel(title, note: note)
        }
    }

    private func setSwitchModifiers(_ modifiers: Hotkey) {
        switchProblem = hotkeys.problem(with: modifiers, for: HotkeyMap.switchSessionId, among: AppHotkeys.all)
        if switchProblem == nil { hotkeys.set(modifiers, for: HotkeyMap.switchSessionId) }
    }

    private static func abbreviatingHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

/// A limit on the Policies page, saved as it is typed: blank or 0 turns it off. The text is the field's own,
/// so a value it cannot read yet ("1.") stays as typed instead of snapping back to the saved number.
/// A placeholder rather than a title, since a grouped Form shows a TextField's title as a label beside it.
private struct PolicyNumberField: View {
    let onChange: (Double?) -> Void
    @State private var text: String

    init(value: Double?, onChange: @escaping (Double?) -> Void) {
        self.onChange = onChange
        _text = State(initialValue: value.map { $0.formatted(.number.grouping(.never)) } ?? "")
    }

    var body: some View {
        TextField("", text: $text, prompt: Text("Off"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 90)
            .multilineTextAlignment(.trailing)
            .onChange(of: text) { _, text in
                if let limit = PolicySettings.limit(fromText: text) { onChange(limit) }
            }
    }
}
