import SwiftUI
import AgentMasterBridge
import AgentMasterUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare SwiftPM executable (`swift run AgentMaster`).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Serves Finder's right-click "Open in AgentMaster" (NSServices in Info.plist); the update makes
        // the system pick the item up even when the app was not launched from /Applications.
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    /// A lone `Window` scene quits the app when closed, which would kill every running claude session.
    /// Keep running; the window is reopened from the Dock or the Window menu.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Folders dropped on the Dock icon, or `open -a AgentMaster <folder>`.
    func application(_ application: NSApplication, open urls: [URL]) {
        showNewSession(inFirstFolderOf: urls)
    }

    /// The "Open in AgentMaster" service on folders selected in Finder.
    @objc func openInAgentMaster(_ pasteboard: NSPasteboard, userData: String?,
                                 error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        showNewSession(inFirstFolderOf: urls ?? [])
    }

    /// The new-session panel, set to the first folder.
    private func showNewSession(inFirstFolderOf urls: [URL]) {
        guard let folder = urls.first(where: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true })
        else { return }
        MainActor.assumeIsolated { model.showNewSession(project: folder.path) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model.shutdown() }
    }
}

@main
struct AgentMasterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage("sidebarCollapsed") private var sidebarCollapsed = false
    @AppStorage(InspectorSettings.collapsedKey) private var inspectorCollapsed = InspectorSettings.collapsedByDefault
    @AppStorage(HotkeyMap.storageKey) private var hotkeys = HotkeyMap()
    @AppStorage(GeneralSettings.overviewKey) private var overviewEnabled = true

    var body: some Scene {
        // A single Window, not a WindowGroup: there is one terminal NSView per session, and a second
        // window (tab bar "+", state restoration) would reparent it away from the first.
        Window("AgentMaster", id: "main") {
            MainWindow(model: delegate.model)
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Session") { delegate.model.newSessionInCurrentProject() }
                    .keyboardShortcut(hotkeys.hotkey(for: AppHotkeys.newSession)?.keyboardShortcut)
                Button("New Session in Folder…") { delegate.model.chooseProjectAndStart() }
                    .keyboardShortcut(hotkeys.hotkey(for: AppHotkeys.newSessionInFolder)?.keyboardShortcut)
                // Agents with a shortcut get their own menu item, which skips the new-session panel.
                ForEach(AgentRegistry.all.indices, id: \.self) { index in
                    let agent = AgentRegistry.all[index]
                    if let hotkey = hotkeys.hotkey(for: AppHotkeys.newAgentSession(agent)) {
                        Button("New \(agent.displayName) Session") { delegate.model.newSessionInCurrentProject(agent: agent) }
                            .keyboardShortcut(hotkey.keyboardShortcut)
                            .disabled(!delegate.model.isInstalled(agent))
                    }
                }
            }
            CommandGroup(after: .sidebar) {
                Button(delegate.model.overviewShowing ? "Hide Overview" : "Show Overview") { delegate.model.toggleOverview() }
                    .keyboardShortcut(hotkeys.hotkey(for: AppHotkeys.showOverview)?.keyboardShortcut)
                    .disabled(!overviewEnabled)
                Button(sidebarCollapsed ? "Show Sidebar" : "Hide Sidebar") { sidebarCollapsed.toggle() }
                    .keyboardShortcut(hotkeys.hotkey(for: AppHotkeys.toggleSidebar)?.keyboardShortcut)
                let visible = delegate.model.selected?.showsPanel(collapsed: inspectorCollapsed) == true
                Button(visible ? "Hide Right Panel" : "Show Right Panel") {
                    delegate.model.toggleInspector(collapsed: inspectorCollapsed)
                }
                .keyboardShortcut(hotkeys.hotkey(for: AppHotkeys.toggleInspector)?.keyboardShortcut)
                .disabled(delegate.model.overviewShowing || delegate.model.selected == nil)
                Button("Summarize Session") { delegate.model.selectedId.map(delegate.model.summarize) }
                    .keyboardShortcut(hotkeys.hotkey(for: AppHotkeys.summarize)?.keyboardShortcut)
                    .disabled(delegate.model.selectedId == nil)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Rename Tab…") { rename { $0 } }
                    .keyboardShortcut(hotkeys.hotkey(for: AppHotkeys.renameTab)?.keyboardShortcut)
                    .disabled(delegate.model.overviewShowing || delegate.model.selected == nil)
                Button("Rename Session…") { rename { delegate.model.siblings(of: $0).first } }
                    .keyboardShortcut(hotkeys.hotkey(for: AppHotkeys.renameSession)?.keyboardShortcut)
                    .disabled(delegate.model.overviewShowing || delegate.model.selected == nil)
                Divider()
                // In the main window ⌘W closes the preview first, then the session.
                // SwiftUI autosaves the `Window(id: "main")` frame under the scene id.
                Button("Close") {
                    let inMain = NSApp.keyWindow?.frameAutosaveName == "main"
                    if !(inMain && delegate.model.closeSelected()) { NSApp.keyWindow?.performClose(nil) }
                }
                .keyboardShortcut(hotkeys.hotkey(for: AppHotkeys.closeSession)?.keyboardShortcut)
            }
        }

        Settings {
            SettingsView(model: delegate.model)
        }
        .defaultSize(width: 950, height: 680)
    }

    /// Only from the main window itself: not over a sheet or dialog on it, nor from Settings.
    private func rename(_ target: (SessionController) -> SessionController?) {
        guard NSApp.keyWindow?.frameAutosaveName == "main",
              let session = delegate.model.selected.flatMap(target) else { return }
        delegate.model.beginRename(session)
    }
}
