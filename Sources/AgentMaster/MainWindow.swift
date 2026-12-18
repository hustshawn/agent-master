import SwiftUI
import AgentMasterCore
import AgentMasterUI
import TerminalKit
import AgentMasterBridge

struct MainWindow: View {
    @Bindable var model: AppModel
    @AppStorage("sidebarCollapsed") private var sidebarCollapsed = false
    @AppStorage("previewWidth") private var previewWidth = 470.0
    @AppStorage("inspectorWidth") private var inspectorWidth = 350.0
    @GestureState private var panelDrag: CGFloat = 0
    @AppStorage("sidebarWidth") private var sidebarWidth = 270.0
    @GestureState private var dragWidth: CGFloat = 0
    @AppStorage(InspectorSettings.collapsedKey) private var inspectorCollapsed = InspectorSettings.collapsedByDefault
    @AppStorage(HotkeyMap.storageKey) private var hotkeys = HotkeyMap()
    @AppStorage(GeneralSettings.overviewKey) private var overviewEnabled = true
    @State private var fork: SessionController?
    @State private var rename: SessionController?
    @State private var draft = ""

    private var width: CGFloat { min(360, max(200, sidebarWidth + dragWidth)) }

    private var toolbar: WorkspaceBar {
        WorkspaceBar(model: model, sidebarCollapsed: $sidebarCollapsed, sidebarWidth: width,
                     inspectorCollapsed: inspectorCollapsed, hotkeys: hotkeys, fork: $fork,
                     rename: Binding(get: { rename }, set: { session in
                         draft = session?.displayTitle ?? ""
                         rename = session
                     }))
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            HairLine()
            HStack(spacing: 0) {
                sidebar
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        if model.overviewShowing {
                            TimelineView(.periodic(from: .now, by: 60)) { context in
                                OverviewScreen(board: SessionOverview.board(model.overviewEntries, now: context.date),
                                               now: context.date, onOpen: { model.select($0) },
                                               onAcknowledge: model.acknowledge, onClose: model.close)
                            }
                            .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                        } else if let session = model.selected {
                            let panel = session.showsPanel(collapsed: inspectorCollapsed)
                            terminal(session)
                            if panel {
                                let size = session.preview == nil ? $inspectorWidth : $previewWidth
                                let limit = max(280, geometry.size.width - 300)
                                rightPanel(session)
                                    .frame(width: min(limit, max(280, size.wrappedValue - panelDrag)))
                                    .overlay(alignment: .leading) {
                                        resizeHandle(alignment: .leading)
                                            .gesture(DragGesture(coordinateSpace: .global)
                                                .updating($panelDrag) { value, delta, _ in delta = value.translation.width }
                                                .onEnded { size.wrappedValue = min(limit, max(280, size.wrappedValue - $0.translation.width)) })
                                    }
                            }
                        } else {
                            empty
                        }
                    }
                }
            }
            HairLine()
            statusBar
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: sidebarCollapsed ? 720 : width + 580, minHeight: 440)
        .background(Palette.bg)
        .sheet(item: $fork) { ForkSheet(model: model, source: $0) }
        .alert("Rename Session", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }),
               presenting: rename) { session in
            TextField("Session name", text: $draft)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { model.rename(session.id, to: draft) }.keyboardShortcut(.defaultAction)
        }
        .alert("AgentMaster", isPresented: Binding(get: { model.errorMessage != nil },
                                                   set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.errorMessage ?? "") }
    }

    private var sidebar: some View {
        SessionSidebar(rows: model.taskRows,
                       selection: Binding(get: { model.selected.flatMap { model.siblings(of: $0).first?.id } },
                                          set: model.selectTask),
                       onNewSession: { model.showNewSession(project: $0) },
                       onClose: model.close, onRename: { model.rename($0, to: $1) },
                       onSummarize: model.summarize, switchModifiers: hotkeys.switchModifiers,
                       overview: overviewEnabled
                           ? SidebarOverview(waiting: SessionOverview.board(model.overviewEntries, now: Date()).waiting,
                                             active: model.overviewShowing,
                                             shortcut: hotkeys.hotkey(for: AppHotkeys.showOverview)?.symbols)
                           : nil,
                       onShowOverview: { model.showingOverview = true }, onCycleTab: model.cycleTab)
            .frame(width: width)
            .overlay(alignment: .trailing) {
                resizeHandle(alignment: .trailing)
                    .gesture(DragGesture(coordinateSpace: .global)
                        .updating($dragWidth) { value, distance, _ in distance = value.translation.width }
                        .onEnded { sidebarWidth = min(360, max(200, sidebarWidth + $0.translation.width)) })
            }
            // The task and tab shortcuts also work with the sidebar hidden.
            .frame(width: sidebarCollapsed ? 0 : width, alignment: .trailing).clipped()
            .allowsHitTesting(!sidebarCollapsed).accessibilityHidden(sidebarCollapsed)
    }

    private func resizeHandle(alignment: Alignment) -> some View {
        Rectangle().fill(Palette.rule).frame(width: 1).frame(width: 7, alignment: alignment)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
    }

    private func terminal(_ session: SessionController) -> some View {
        let tabs = model.siblings(of: session)
        return VStack(spacing: 0) {
            if tabs.count > 1 {
                HStack(spacing: 10) {
                    Text(session.projectName).foregroundStyle(Palette.muted).help(session.projectPath)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Palette.muted)
                    Text(tabs.first?.displayTitle ?? session.displayTitle).fontWeight(.semibold)
                    Spacer(minLength: 0)
                    toolbar.actions(session)
                }
                .lineLimit(1).padding(.horizontal, 16).frame(height: 49)
                HairLine()
            }
            TerminalHost(session: session.terminal)
                .task(id: session.state.lastActivityAt) {
                    await session.loadDocumentLinks(codexHome: model.capturedEnvironment?["CODEX_HOME"])
                }
                .id(session.id)
                .padding(EdgeInsets(top: 8, leading: 14, bottom: 10, trailing: 0))
                .overlay(alignment: .bottom) {
                    if let card = model.decisionCard(for: session.id) {
                        DecisionOverlay(card: card, onAllow: { model.answer(card.id, .allow) },
                                        onAllowForSession: { model.answer(card.id, .allow, forSession: true) },
                                        onDeny: { model.answer(card.id, .deny(message: $0.isEmpty ? "The user denied this." : $0,
                                                                               interrupt: false)) },
                                        onAnswer: { model.answer(card.id, .answer($0)) },
                                        onTerminal: { model.answer(card.id, .handBack) })
                            .id(card.id)
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.bg)
    }

    @ViewBuilder private func rightPanel(_ session: SessionController) -> some View {
        if let preview = session.preview, !session.inspectingPreview {
            FilePreviewPanel(preview: preview, directory: session.directory,
                             onInspect: { session.inspectingPreview = true }, onClose: session.closePreview)
                .id(preview.id)
        } else {
            SidePanel(state: session.state, report: session.summary,
                      summarizeShortcut: hotkeys.hotkey(for: AppHotkeys.summarize),
                      directory: session.directory, files: session.sessionFiles, current: session.preview?.url,
                      onPreview: session.showFile,
                      onSummarize: { model.summarize(session.id) })
                .id(session.id)
        }
    }

    private var statusBar: some View {
        let board = SessionOverview.board(model.overviewEntries, now: Date())
        let count = model.taskRoots.count
        return HStack(spacing: 16) {
            if let session = model.selected, !model.overviewShowing {
                Button { FileActions.openFolder(URL(fileURLWithPath: session.projectPath)) } label: {
                    Label(session.projectName, systemImage: "folder")
                }.buttonStyle(.plain).help(session.projectPath)
                Divider().frame(height: 15)
            }
            Text(count == 1 ? "1 task" : "\(count) tasks")
            Label("\(board.doing.count) in progress", systemImage: "circle.dotted")
            if board.waiting > 0 {
                Button { model.showingOverview = true } label: {
                    Label("\(board.waiting) waiting", systemImage: "exclamationmark.circle").foregroundStyle(Palette.warning)
                }.buttonStyle(.plain).disabled(!overviewEnabled)
            }
            Spacer()
            if let session = model.selected, !model.overviewShowing {
                AgentGlyph(style: session.agent.glyph, size: 15)
                Text(session.agent.displayName)
                if session.state.usage != nil || session.state.permissionMode != nil {
                    SessionUsage(usage: session.state.usage, mode: session.state.permissionMode)
                }
                Divider().frame(height: 15)
            }
            Menu {
                AppearancePicker(selection: Binding(get: { model.appearance }, set: { mode in
                    model.appearance = mode
                    AppAppearance.saved = mode
                }))
                .pickerStyle(.inline)
            } label: {
                Image(systemName: model.appearance.icon).font(.system(size: 14)).frame(width: 26, height: 26)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Appearance").accessibilityValue(model.appearance.rawValue)
            .help("Appearance (\(model.appearance.rawValue))")
        }
        .font(.system(size: 12)).lineLimit(1).foregroundStyle(Palette.muted).padding(.horizontal, 15)
        .frame(height: 32).background(Palette.panel)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "terminal").font(.system(size: 32)).foregroundStyle(Palette.muted)
            Text("Start a session").font(.title2.weight(.semibold)).foregroundStyle(Palette.text)
            EmptyHint("Choose a project folder and an agent.")
            Button("New Session…") { model.showNewSession(project: nil) }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity).background(Palette.bg)
    }
}
