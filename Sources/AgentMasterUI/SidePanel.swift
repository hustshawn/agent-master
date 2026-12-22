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
    let files: [URL]
    let onPreview: (URL) -> Void
    let current: URL?
    let onSummarize: () -> Void

    public init(state: SessionState, report: SummaryState = .none, summarizeShortcut: Hotkey? = nil,
                directory: String? = nil, files: [URL] = [], current: URL? = nil,
                onPreview: @escaping (URL) -> Void, onSummarize: @escaping () -> Void = {}) {
        self.state = state
        self.directory = directory ?? state.cwd
        self.files = files
        self.onPreview = onPreview
        self.report = report
        self.summarizeShortcut = summarizeShortcut
        self.current = current
        self.onSummarize = onSummarize
    }

    public var body: some View {
        let summary = PanelSummary(state: state)
        VStack(spacing: 0) {
            HStack {
                Text("Files & activity").font(.system(size: 14, weight: .semibold))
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
                    HStack {
                        Text("Session files").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button {
                            FileActions.chooseFile(in: directory).map(onPreview)
                        } label: { Label("Browse…", systemImage: "folder") }
                        .buttonStyle(IconButtonStyle()).foregroundStyle(Palette.accent)
                    }
                    .padding(.leading, 16).padding(.trailing, 10).padding(.top, 8)
                    if files.isEmpty && current == nil {
                        Text("Click a file link in the terminal or choose a file to preview.")
                            .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                    } else {
                        ForEach([current].compactMap { $0 } + files, id: \.self) { url in
                            Button { onPreview(url) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: FilePreview.isMarkdown(url) ? "doc.richtext" : "doc.text")
                                        .foregroundStyle(Palette.accent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(url.lastPathComponent).font(.system(size: 13, weight: .medium))
                                        let parent = (FileActions.displayPath(url, relativeTo: directory) as NSString).deletingLastPathComponent
                                        if !parent.isEmpty {
                                            Text(parent).font(.system(size: 11)).foregroundStyle(Palette.muted)
                                        }
                                    }.lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                    Image(systemName: url == current ? "eye" : "chevron.right")
                                        .font(.caption).foregroundStyle(url == current ? Palette.accent : Palette.muted)
                                }
                                .padding(.vertical, 6).contentShape(Rectangle())
                            }
                            .buttonStyle(IconButtonStyle()).help(url.path)
                            .background(RoundedRectangle(cornerRadius: 6).fill(url == current ? Palette.selection : .clear))
                            .contextMenu { FileMenuItems(url: url) }
                            .padding(.horizontal, 10)
                        }
                    }
                    HairLine().padding(.top, 8)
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
    /// Half the divider's hit area is on each side of the panel boundary.
    public static let dividerInset: CGFloat = 6

    /// UserDefaults key: whether the right panel is hidden. Survives relaunch.
    public static let collapsedKey = "panelCollapsed"
    /// The inspector is an on-demand review panel, so a fresh install starts collapsed (ADR 0007).
    public static let collapsedByDefault = true
}
