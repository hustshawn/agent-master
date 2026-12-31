import SwiftUI
import AgentMasterUI
import AgentMasterBridge

struct WorkspaceBar: View {
    let model: AppModel
    @Binding var sidebarCollapsed: Bool
    let sidebarWidth: CGFloat
    let inspectorCollapsed: Bool
    let hotkeys: HotkeyMap
    @Binding var fork: SessionController?
    @State private var codexDocument: URL?

    var body: some View {
        HStack(spacing: 8) {
            panelButton("sidebar.left", active: !sidebarCollapsed, label: "sidebar",
                        hotkey: hotkeys.hotkey(for: AppHotkeys.toggleSidebar)) { sidebarCollapsed.toggle() }
                .padding(.trailing, 12)
                .frame(width: sidebarCollapsed ? 138 : sidebarWidth, alignment: .trailing)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .trailing) { Rectangle().fill(Palette.rule).frame(width: 1) }

            if let session = model.selected, !model.overviewShowing {
                let all = model.siblings(of: session)
                if all.count > 1 {
                    tabs(all, active: session)
                } else {
                    HStack(spacing: 8) {
                        AgentGlyph(style: session.agent.glyph, size: 17)
                        Text(session.displayTitle).lineLimit(1).font(.system(size: 14, weight: .semibold))
                    }.padding(.leading, 8).help(session.displayTitle)
                }
                HStack(spacing: 0) {
                    Menu {
                        Button("New Session Here") { Task { await model.newSessionHere(session) } }
                        Button("Fork Current Session…") { fork = session }
                    } label: { Image(systemName: "plus").frame(width: 26, height: 28) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Start a blank session here or fork the conversation").accessibilityLabel("New session or fork")

                    if all.count > 1 {
                        Menu {
                            ForEach(all) { tab in
                                Button { model.select(tab.id) } label: {
                                    Label(tabName(tab, main: tab === all.first),
                                          systemImage: tab === session ? "checkmark" : tab === all.first || tab.tab.startedBlank == true
                                              ? "terminal" : "arrow.triangle.branch")
                                }
                            }
                        } label: { Image(systemName: "chevron.down").frame(width: 24, height: 28) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help("Open tabs").accessibilityLabel("Open session tabs")
                    }
                }.fixedSize()
                Spacer(minLength: 0)
                if all.count == 1 { actions(session) }
                filesMenu(session)
            } else {
                Text(model.overviewShowing ? "Overview" : "AgentMaster").fontWeight(.semibold)
                Spacer()
                Button("New Session") { model.showNewSession(project: nil) }.buttonStyle(OutlineButtonStyle())
            }
            SettingsLink { Label("Settings", systemImage: "gearshape") }
                .labelStyle(.titleAndIcon).fixedSize().help("Settings (⌘,)")
            Divider().frame(height: 20)
            panelButton("sidebar.right", active: model.selected?.showsPanel(collapsed: inspectorCollapsed) == true
                        && !model.overviewShowing, label: "right panel",
                        hotkey: hotkeys.hotkey(for: AppHotkeys.toggleInspector)) {
                model.toggleInspector(collapsed: inspectorCollapsed)
            }
            .disabled(model.selected == nil || model.overviewShowing)
        }
        .font(.system(size: 14, weight: .medium))
        .buttonStyle(IconButtonStyle())
        .foregroundStyle(Palette.text)
        .padding(.trailing, 12)
        .frame(height: 40)
        .background(Palette.panel)
    }

    private func filesMenu(_ session: SessionController) -> some View {
        let files = session.sessionFiles
        let active = session.preview?.url ?? files.first { $0 == codexDocument }
        return OpenFilesMenu(current: active, files: files.filter { $0 != active }, directory: session.directory,
                             showPreview: session.preview == nil || session.panelHidden || session.inspectingPreview,
                             onPreview: session.showFile)
            .onHover { inside in
                if inside {
                    codexDocument = session.agentId == "codex" && session.preview == nil
                        ? session.terminal?.view.codexDocument(in: files) : nil
                }
            }
            .onChange(of: session.id) { codexDocument = nil }
    }

    private func panelButton(_ symbol: String, active: Bool, label: String, hotkey: Hotkey?,
                             action: @escaping () -> Void) -> some View {
        let text = (active ? "Hide " : "Show ") + label
        return Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16))
                .foregroundStyle(active ? Palette.accent : Palette.muted)
        }
        .background(RoundedRectangle(cornerRadius: 7).fill(active ? Palette.selection : .clear))
        .accessibilityLabel(text).help(Hotkey.help(text, hotkey))
    }

    private func tabName(_ session: SessionController, main: Bool) -> String {
        main ? "Main" : session.displayTitle
    }

    private func tabs(_ visible: [SessionController], active: SessionController) -> some View {
        let count = CGFloat(visible.count)
        let spacing: CGFloat = 3
        let gaps = (count - 1) * spacing
        let preferred: CGFloat = 180
        // Cap the strip at its natural width so the menus stay next to the last tab.
        return GeometryReader { geometry in
            let width = max(100, (geometry.size.width - gaps) / count)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: spacing) {
                        ForEach(visible) { tab in
                            tabButton(tab, main: tab === visible.first, selected: tab === active)
                                .frame(width: width)
                                .id(tab.id)
                        }
                    }
                }
                .onChange(of: active.id, initial: true) { _, id in proxy.scrollTo(id) }
                .onChange(of: geometry.size.width) { _, _ in proxy.scrollTo(active.id) }
                .onChange(of: visible.count) { _, _ in proxy.scrollTo(active.id) }
            }
        }
        .frame(maxWidth: count * preferred + gaps)
        .frame(height: 28)
    }

    private func tabButton(_ tab: SessionController, main: Bool, selected: Bool) -> some View {
        HStack(spacing: 0) {
            Button { model.select(tab.id) } label: {
                HStack(spacing: 6) {
                    if main || tab.tab.startedBlank == true {
                        AgentGlyph(style: tab.agent.glyph, size: 14)
                    } else {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(selected ? Palette.accent : Palette.muted)
                    }
                    Text(tabName(tab, main: main))
                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.9)
                        .truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    if tab.state.status == .needsAttention || tab.unseen {
                        Circle().fill(tab.unseen ? Palette.accent : .orange).frame(width: 6, height: 6)
                    }
                }
                .padding(.leading, 4).padding(.trailing, main ? 4 : 0)
                .frame(height: 28).contentShape(Rectangle())
            }
            .buttonStyle(IconButtonStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])
            if !main {
                Button { model.close(tab.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(selected ? Palette.text.opacity(0.8) : Palette.muted)
                }
                .buttonStyle(IconButtonStyle(size: 24))
                .fixedSize()
                .padding(.trailing, 2)
                .help("Close session").accessibilityLabel("Close \(tab.displayTitle)")
            }
        }
        .font(.system(size: 13, weight: selected ? .semibold : .medium))
        .foregroundStyle(selected ? Palette.text : Palette.muted)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Palette.selection : .clear))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.accent.opacity(0.2), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .help(tab.displayTitle + "\n" + tab.projectPath)
        .contextMenu { sessionMenu(tab) }
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.beginRename(tab) })
    }

    @ViewBuilder private func sessionMenu(_ session: SessionController) -> some View {
        Button("New Session Here") { Task { await model.newSessionHere(session) } }
        Button("Fork Session…") { fork = session }
        Button("Rename…") { model.beginRename(session) }
        Button("Show Folder in Finder") { FileActions.openFolder(URL(fileURLWithPath: session.directory)) }
        Button("Summarize Session") { model.summarize(session.id) }
        Divider()
        Button("Close Session") { model.close(session.id) }
    }

    func actions(_ session: SessionController) -> some View {
        HStack(spacing: 6) {
            Button { fork = session } label: {
                Label("Fork", systemImage: "arrow.triangle.branch").labelStyle(.titleAndIcon).foregroundStyle(Palette.accent)
            }
            .buttonStyle(IconButtonStyle())
            .background(RoundedRectangle(cornerRadius: 7).fill(Palette.selection.opacity(0.7)))
            .disabled(model.forking).help(session.forkIssue ?? "Fork this session")
            Menu { sessionMenu(session) } label: { Image(systemName: "ellipsis").frame(width: 24, height: 28) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Session actions")
        }.fixedSize()
    }
}

/// A sheet rather than an alert, whose text field does not take the focus when keyboard navigation is on.
struct RenameSheet: View {
    @Bindable var model: AppModel
    let session: SessionController
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.siblings(of: session).first === session ? "Rename Session" : "Rename Tab").font(.title2.bold())
            TextField("Name", text: $model.renameState.draft)
                .textFieldStyle(.roundedBorder).controlSize(.large).focused($focused)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") {
                    if let name = model.renameState.commit(session.id) { model.rename(session.id, to: name) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }.controlSize(.large)
        }
        .padding(24).frame(width: 400).background(Palette.panel)
        .defaultFocus($focused, true)
        .onAppear { focused = true }
    }
}

struct ForkSheet: View {
    let model: AppModel
    let source: SessionController
    @State private var name: String
    /// A fork can end at an earlier turn; the one on screen is picked when the terminal is scrolled up.
    @State private var turns: [ForkTurn] = []
    @State private var turnID: String?
    @State private var findingTurn = false
    @State private var turnNote: String?
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, source: SessionController) {
        self.model = model
        self.source = source
        let branches = model.siblings(of: source)
        var number = branches.count
        while branches.contains(where: { $0.displayTitle == "Branch \(number)" }) { number += 1 }
        _name = State(initialValue: "Branch \(number)")
    }

    private var branchName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func isDuplicate(_ title: String) -> Bool {
        title == "Main" || model.siblings(of: source).contains { $0.displayTitle == title }
    }

    private func loadTurns() async {
        guard source.forkIssue == nil else { return }
        let view = source.terminal?.view
        let screen = source.agentId == "codex" ? view.flatMap { ForkScreen(codex: $0.visibleLines) }
            : view?.scrolledLines.map { ForkScreen(rows: $0.rows, middle: $0.middle) }
        findingTurn = screen != nil
        do {
            turns = try await model.forkTurns(of: source)
            turnID = screen.flatMap { ForkTurn.onScreen($0, turns: turns) }?.id
            if findingTurn && turnID == nil { turnNote = "Couldn’t tell which turn is on screen. Choose one above." }
        } catch {
            turnNote = "Couldn’t list earlier turns, so this forks from the latest one."
        }
        findingTurn = false
    }

    private func turnLabel(_ index: Int) -> String {
        let turn = turns[index]
        let text = (turn.prompt.isEmpty ? turn.reply : turn.prompt).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "\(index + 1). " + (text.count > 50 ? text.prefix(50) + "…" : text)
    }

    @ViewBuilder private var turnPicker: some View {
        Text("Fork from").fontWeight(.medium)
        Picker("Fork from", selection: $turnID) {
            Text("Latest").tag(String?.none)
            Divider()
            ForEach(turns.indices.reversed(), id: \.self) { Text(turnLabel($0)).tag(String?.some(turns[$0].id)) }
        }
        .labelsHidden().disabled(turns.isEmpty)
        if findingTurn {
            Text("Finding the turn on screen…").font(.caption).foregroundStyle(Palette.muted)
        } else if let turnNote, turnID == nil {
            Text(turnNote).font(.caption).foregroundStyle(Palette.warning)
        } else if let index = turns.firstIndex(where: { $0.id == turnID }) {
            Text("Keeps the conversation up to and including turn \(index + 1) of \(turns.count). Files stay as they are now.")
                .font(.caption).foregroundStyle(Palette.muted)
        }
    }

    var body: some View {
        let duplicate = isDuplicate(branchName)
        VStack(alignment: .leading, spacing: 14) {
            Label("Fork current session", systemImage: "arrow.triangle.branch").font(.title2.bold())
            if let issue = source.forkIssue {
                Text(issue).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(source.state.status == .running
                     ? "Fork the saved history of “\(source.displayTitle)”. The original keeps running. Its pending answer won’t appear in this branch."
                     : "Continue from “\(source.displayTitle)”. Later messages stay in their own branch.")
                    .foregroundStyle(Palette.muted).lineLimit(3)
                Text("Branch name").fontWeight(.medium)
                TextField("Branch name", text: $name).textFieldStyle(.roundedBorder).controlSize(.large)
                if duplicate { Text("Choose a different branch name.").foregroundStyle(Palette.warning) }
                turnPicker
                Label(source.directory, systemImage: "folder")
                    .font(.callout).foregroundStyle(Palette.muted)
                    .lineLimit(2).truncationMode(.middle).help(source.directory)
                Text("Both sessions can edit the same files.").font(.caption).foregroundStyle(Palette.muted)
            }
            HStack {
                Spacer()
                if model.forking {
                    ProgressView().controlSize(.small)
                    Text("Creating branch…").foregroundStyle(Palette.muted)
                } else {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                if source.forkIssue == nil {
                    Button("Create Branch") {
                        // Return can activate the default button before SwiftUI refreshes its label.
                        let title = branchName
                        guard !title.isEmpty, !isDuplicate(title), !findingTurn else { return }
                        Task {
                            await model.fork(source, name: title, throughTurn: turnID)
                            dismiss()
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(branchName.isEmpty || duplicate || findingTurn)
                }
            }.controlSize(.large)
        }
        .task { await loadTurns() }
        .padding(24).frame(width: 480).disabled(model.forking).interactiveDismissDisabled(model.forking)
        .background(Palette.panel)
    }
}
