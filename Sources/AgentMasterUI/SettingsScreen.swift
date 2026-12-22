import SwiftUI
import AgentMasterCore

/// One agent's page in Settings, built by the app from the agent registry.
public struct SettingsAgentPage: Identifiable {
    public let id: String
    public let name: String
    public let glyph: AgentGlyphStyle
    /// Where the binary was found, or nil when it was not.
    public let location: String?
    /// What to do when it was not found.
    public let missingHint: String
    public let options: [AgentOption]

    public init(id: String, name: String, glyph: AgentGlyphStyle, location: String?, missingHint: String,
                options: [AgentOption]) {
        self.id = id
        self.name = name
        self.glyph = glyph
        self.location = location
        self.missingHint = missingHint
        self.options = options
    }
}

/// Settings as a sidebar of pages: one page per agent, then General, Policies and Keyboard Shortcuts. Storage stays with the caller.
public struct SettingsScreen<General: View, Policies: View, Shortcuts: View>: View {
    let agents: [SettingsAgentPage]
    let preferences: (String) -> AgentPreferences
    let isForcedOn: (_ agentId: String, _ optionId: String) -> Bool
    let onSet: (_ agentId: String, _ optionId: String, _ value: String?) -> Void
    let general: General
    let policies: Policies
    let shortcuts: Shortcuts
    @Binding var selection: String
    let onReset: () -> Void
    let onCancel: () -> Void
    let onSave: () -> Void
    @State private var revision = 0

    public init(agents: [SettingsAgentPage], preferences: @escaping (String) -> AgentPreferences,
                isForcedOn: @escaping (String, String) -> Bool, onSet: @escaping (String, String, String?) -> Void,
                selection: Binding<String>, onReset: @escaping () -> Void, onCancel: @escaping () -> Void,
                onSave: @escaping () -> Void, @ViewBuilder general: () -> General,
                @ViewBuilder policies: () -> Policies, @ViewBuilder shortcuts: () -> Shortcuts) {
        self.agents = agents
        self.preferences = preferences
        self.isForcedOn = isForcedOn
        self.onSet = onSet
        self.general = general()
        self.policies = policies()
        self.shortcuts = shortcuts()
        _selection = selection
        self.onReset = onReset
        self.onCancel = onCancel
        self.onSave = onSave
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Palette.rule).frame(width: 1)
            VStack(spacing: 0) {
                detail.id(revision).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                HairLine()
                HStack(spacing: 10) {
                    Button { onReset(); revision += 1 } label: {
                        Label("Reset This Page", systemImage: "arrow.counterclockwise")
                    }.buttonStyle(.plain).foregroundStyle(Palette.muted)
                    Spacer()
                    Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                    Button("Save", action: onSave).keyboardShortcut(.defaultAction)
                }.controlSize(.large).padding(.horizontal, 24).frame(height: 64)
            }
        }
        .frame(minWidth: 760, idealWidth: 950, maxWidth: 1100,
               minHeight: 510, idealHeight: 680, maxHeight: 850)
        .toggleStyle(.switch)
        .background(Palette.bg)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Settings").font(.system(size: 21, weight: .semibold)).padding(.horizontal, 10).padding(.vertical, 16)
            Text("Agent defaults").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.muted)
                .padding(.horizontal, 10).padding(.vertical, 6)
            ForEach(agents) { agent in
                sidebarRow(agent.id) {
                    AgentGlyph(style: agent.glyph, size: 18)
                    Text(agent.name)
                }
            }
            HairLine().padding(.vertical, 14)
            Text("Application").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.muted)
                .padding(.horizontal, 10).padding(.vertical, 6)
            sidebarRow("general") {
                Image(systemName: "gearshape").font(.system(size: 14)).foregroundStyle(Palette.muted).frame(width: 18)
                Text("General")
            }
            sidebarRow("policies") {
                Image(systemName: "checkmark.shield").font(.system(size: 14)).foregroundStyle(Palette.muted).frame(width: 18)
                Text("Policies")
            }
            sidebarRow("shortcuts") {
                Image(systemName: "keyboard").font(.system(size: 14)).foregroundStyle(Palette.muted).frame(width: 18)
                Text("Shortcuts")
            }
            Spacer()
        }
        .padding(10)
        .frame(width: 218)
        .background(Palette.panel)
    }

    private func sidebarRow(_ id: String, @ViewBuilder content: () -> some View) -> some View {
        Button { selection = id } label: {
            HStack(spacing: 10) { content() }
                .font(.system(size: 14, weight: selection == id ? .semibold : .regular))
                .foregroundStyle(Palette.text)
                .padding(.horizontal, 12).padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7).fill(selection == id ? Palette.selection : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()   // the selection is shown already; the ring landed on the first row on open
    }

    @ViewBuilder
    private var detail: some View {
        if let agent = agents.first(where: { $0.id == selection }) {
            page(agent)
        } else if selection == "policies" {
            VStack(alignment: .leading, spacing: 0) {
                pageHeader { Image(systemName: "checkmark.shield").font(.system(size: 30)).foregroundStyle(Palette.muted) }
                    title: { "Policies" } subtitle: { Text("Checked before every tool call").foregroundStyle(Palette.muted) }
                Form { policies }.formStyle(.grouped).scrollContentBackground(.hidden)
            }
        } else if selection == "shortcuts" {
            VStack(alignment: .leading, spacing: 0) {
                pageHeader { Image(systemName: "keyboard").font(.system(size: 30)).foregroundStyle(Palette.muted) }
                    title: { "Keyboard Shortcuts" } subtitle: { Text("Menu commands and switching sessions").foregroundStyle(Palette.muted) }
                Form { shortcuts }.formStyle(.grouped).scrollContentBackground(.hidden)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                pageHeader { Image(systemName: "gearshape").font(.system(size: 30)).foregroundStyle(Palette.muted) }
                    title: { "General" } subtitle: { Text("AgentMaster itself").foregroundStyle(Palette.muted) }
                Form { general }.formStyle(.grouped).scrollContentBackground(.hidden)
            }
        }
    }

    private func optionGroups(_ agent: SettingsAgentPage) -> [(title: String, options: [AgentOption])] {
        func title(_ id: String) -> String {
            switch id {
            case "disableTUIWorkspace": return "Terminal"
            case "model", "effort", "serviceTier", "engine": return agent.id == "kiro" ? "Model and engine" : "Model and reasoning"
            case "approval", "sandbox": return "Execution and approvals"
            case "hooks": return "Session activity"
            default: return "Tool permissions"
            }
        }
        let groups = Dictionary(grouping: agent.options, by: { title($0.id) })
        var seen = Set<String>()
        return agent.options.map { title($0.id) }.filter { seen.insert($0).inserted }.map { ($0, groups[$0] ?? []) }
    }

    private func page(_ agent: SettingsAgentPage) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader { AgentGlyph(style: agent.glyph, size: 40) } title: { agent.name } subtitle: {
                if let location = agent.location {
                    Label(location, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Palette.muted)
                        .labelStyle(StatusLabelStyle(tint: Palette.success))
                } else {
                    Label(agent.missingHint, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Palette.warning)
                        .labelStyle(StatusLabelStyle(tint: Palette.warning))
                }
            }
            let prefs = preferences(agent.id)
            Form {
                ForEach(optionGroups(agent), id: \.title) { group in
                    AgentOptionsView(title: agent.name, sectionTitle: group.title, options: group.options,
                                     preferences: prefs, isForcedOn: { isForcedOn(agent.id, $0) },
                                     onSet: { onSet(agent.id, $0, $1) })
                }
                Section {
                    Text("Applies to new sessions. Running sessions keep their settings. Each new session can still pick another model.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            // Picker state lives in AgentOptionsView; a new agent gets a fresh one.
            .id(agent.id)
        }
    }

    private func pageHeader(@ViewBuilder icon: () -> some View, title: () -> String,
                            @ViewBuilder subtitle: () -> some View) -> some View {
        HStack(spacing: 14) {
            icon()
            VStack(alignment: .leading, spacing: 4) {
                Text(title()).font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.text)
                subtitle().font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 4)
    }
}

private struct StatusLabelStyle: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}
