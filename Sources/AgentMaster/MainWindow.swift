import SwiftUI
import AgentMasterCore
import AgentMasterUI
import TerminalKit
import AgentMasterBridge

struct MainWindow: View {
    @Bindable var model: AppModel
    @AppStorage(InspectorSettings.collapsedKey) private var inspectorCollapsed = InspectorSettings.collapsedByDefault
    @AppStorage(HotkeyMap.storageKey) private var hotkeys = HotkeyMap()
    /// Read here so turning it off in Settings redraws the sidebar and the main area at once.
    @AppStorage(GeneralSettings.overviewKey) private var overviewEnabled = true

    var body: some View {
        HSplitView {
            SessionSidebar(rows: model.sessions.map(\.row),
                           selection: Binding(get: { model.selectedId }, set: { model.select($0) }),
                           onNewSession: { model.showNewSession(project: $0) },
                           onClose: { model.close($0) },
                           onRename: { model.rename($0, to: $1) },
                           onSummarize: { model.summarize($0) },
                           switchModifiers: hotkeys.switchModifiers,
                           overview: overviewEnabled
                               ? SidebarOverview(waiting: SessionOverview.board(model.overviewEntries, now: Date()).waiting,
                                                 active: model.overviewShowing,
                                                 shortcut: hotkeys.hotkey(for: AppHotkeys.showOverview)?.symbols)
                               : nil,
                           onShowOverview: { model.showingOverview = true })
            .frame(minWidth: 180, idealWidth: 240, maxWidth: 360)

            if model.overviewShowing {
                // Once a minute too, so "5m ago" and the day-old cut-off move without other changes.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    OverviewScreen(board: SessionOverview.board(model.overviewEntries, now: context.date), now: context.date,
                                   onOpen: { model.select($0) }, onAcknowledge: { model.acknowledge($0) },
                                   onClose: { model.close($0) })
                }
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
            } else if let session = model.selected {
                VStack(spacing: 0) {
                    SessionHeader(project: session.projectName, session: session.displayTitle,
                                  usage: session.state.usage, mode: session.state.permissionMode,
                                  needsAttention: session.state.status == .needsAttention,
                                  inspectorCollapsed: inspectorCollapsed,
                                  inspectorShortcut: hotkeys.hotkey(for: AppHotkeys.toggleInspector),
                                  onToggleInspector: { inspectorCollapsed.toggle() })
                    // Same inset as the web edition's `.term-pane`, so the first row doesn't touch the header rule.
                    TerminalHost(session: session.terminal)
                        .id(session.id)
                        .padding(EdgeInsets(top: 6, leading: 14, bottom: 10, trailing: 0))
                        .overlay(alignment: .bottom) {
                            if let card = model.decisionCard(for: session.id) {
                                DecisionOverlay(
                                    card: card,
                                    onAllow: { model.answer(card.id, .allow) },
                                    onAllowForSession: { model.answer(card.id, .allow, forSession: true) },
                                    onDeny: { model.answer(card.id, .deny(message: $0.isEmpty ? "The user denied this." : $0,
                                                                          interrupt: false)) },
                                    onAnswer: { model.answer(card.id, .answer($0)) },
                                    onTerminal: { model.answer(card.id, .handBack) })
                                    .id(card.id)
                            }
                        }
                }
                .frame(minWidth: 520)

                if !inspectorCollapsed {
                    SidePanel(state: session.state, report: session.summary,
                              summarizeShortcut: hotkeys.hotkey(for: AppHotkeys.summarize),
                              onSummarize: { model.summarize(session.id) })
                        .frame(minWidth: 240, idealWidth: 320, maxWidth: 480)
                }
            } else {
                VStack(spacing: 12) {
                    EmptyHint("No session")
                    Button("New Session…" + (hotkeys.hotkey(for: AppHotkeys.newSession).map { "  " + $0.symbols } ?? "")) {
                        model.chooseProjectAndStart()
                    }
                        .buttonStyle(.plain)
                        .font(MuseFont.body)
                        .foregroundStyle(Palette.accent)
                }
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.bg)
            }
        }
        .background(Palette.bg)
        .alert("AgentMaster", isPresented: Binding(get: { model.errorMessage != nil },
                                                  set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}
