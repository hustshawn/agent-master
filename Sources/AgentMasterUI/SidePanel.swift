import SwiftUI
import AgentMasterCore

/// What the inspector has to show for one session: which blocks are empty.
public struct PanelSummary: Equatable {
    public let todoEmpty: Bool
    public let agentsEmpty: Bool
    public let changesEmpty: Bool

    public init(state: SessionState) {
        todoEmpty = state.todos.isEmpty
        // `main` alone is not content.
        agentsEmpty = state.subagents.isEmpty
        changesEmpty = state.changes.isEmpty
    }
}

public struct SidePanel: View {
    let state: SessionState
    let report: SummaryState
    let summarizeShortcut: Hotkey?
    let directory: String?
    let onPreview: (URL) -> Void
    let onBack: (() -> Void)?
    let onSummarize: () -> Void

    public init(state: SessionState, report: SummaryState = .none, summarizeShortcut: Hotkey? = nil,
                directory: String? = nil, onPreview: @escaping (URL) -> Void,
                onBack: (() -> Void)? = nil, onSummarize: @escaping () -> Void = {}) {
        self.state = state
        self.directory = directory ?? state.cwd
        self.onPreview = onPreview
        self.report = report
        self.summarizeShortcut = summarizeShortcut
        self.onBack = onBack
        self.onSummarize = onSummarize
    }

    public var body: some View {
        let summary = PanelSummary(state: state)
        VStack(spacing: 0) {
            HStack {
                if let onBack {
                    Button(action: onBack) { Image(systemName: "chevron.left") }
                        .buttonStyle(IconButtonStyle()).help("Return to preview")
                        .accessibilityLabel("Return to preview")
                }
                Text("Inspector").font(.system(size: 14, weight: .semibold))
                Spacer()
                if report == .none {
                    Button(action: onSummarize) {
                        Label("Summarize", systemImage: "text.alignleft")
                    }
                    .buttonStyle(OutlineButtonStyle())
                    .help(Hotkey.help("Summarize and review this session", summarizeShortcut))
                }
            }
            .padding(.horizontal, 14).frame(height: 52)
            HairLine()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if report != .none {
                        PanelSection("Summary") { SummaryPanel(summary: report, onRegenerate: onSummarize) }
                        HairLine()
                    }
                    if !summary.changesEmpty {
                        PanelSection("Changes (\(state.changes.count))") {
                            ChangesPanel(changes: state.changes, directory: directory, onPreview: onPreview)
                        }
                    }
                    if !summary.todoEmpty {
                        HairLine()
                        PanelSection("Tasks") { TodoPanel(todos: state.todos) }
                    }
                    if !summary.agentsEmpty {
                        HairLine()
                        PanelSection("Agents") {
                            AgentsPanel(subagents: state.subagents, mainActive: state.status == .running)
                        }
                    }
                    if summary.changesEmpty && summary.todoEmpty && summary.agentsEmpty && report == .none {
                        VStack(spacing: 10) {
                            Image(systemName: "doc.text.magnifyingglass").font(.title)
                            Text("Click a file path in the terminal to preview it here.")
                                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(Palette.muted).padding(24).frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.panel)
    }
}

#Preview {
    SidePanel(state: PreviewData.state, onPreview: { _ in }).frame(width: 320, height: 700).preferredColorScheme(.dark)
}

public enum InspectorSettings {
    /// UserDefaults key: whether the right panel is hidden. Survives relaunch.
    public static let collapsedKey = "panelCollapsed"
    /// The inspector is an on-demand review panel, so a fresh install starts collapsed (ADR 0007).
    public static let collapsedByDefault = true
}
