import AgentMasterBridge
import AgentMasterUI

/// The menu commands whose shortcuts Settings can change, with their defaults.
enum AppHotkeys {
    static let newSession = HotkeyAction(id: "newSession", title: "New Session", defaultHotkey: Hotkey("n"))
    static let newSessionInFolder = HotkeyAction(id: "newSessionInFolder", title: "New Session in Folder…",
                                                 defaultHotkey: Hotkey("n", shift: true))
    static let toggleSidebar = HotkeyAction(id: "toggleSidebar", title: "Show/Hide Sidebar",
                                             defaultHotkey: Hotkey("b", control: true))
    static let toggleInspector = HotkeyAction(id: "toggleInspector", title: "Show/Hide Right Panel",
                                              defaultHotkey: Hotkey("0", option: true))
    static let summarize = HotkeyAction(id: "summarize", title: "Summarize Session", defaultHotkey: Hotkey("s", option: true))
    /// The tab in front; a session without other tabs is its own.
    static let renameTab = HotkeyAction(id: "renameTab", title: "Rename Tab", defaultHotkey: Hotkey("r"))
    /// The sidebar row, from any of its tabs.
    static let renameSession = HotkeyAction(id: "renameSession", title: "Rename Session", defaultHotkey: Hotkey("r", shift: true))
    static let closeSession = HotkeyAction(id: "closeSession", title: "Close Session", defaultHotkey: Hotkey("w"))
    /// ⌘0, just before ⌘1…9 pick the sessions (ADR 0018).
    static let showOverview = HotkeyAction(id: "showOverview", title: "Show Overview", defaultHotkey: Hotkey("0"))

    /// Starts this agent without the new-session panel; it has a menu item only while it has a shortcut.
    static func newAgentSession(_ agent: any AgentKind) -> HotkeyAction {
        HotkeyAction(id: "newSession." + agent.id, title: "New \(agent.displayName) Session",
                     defaultHotkey: agent.shortcut.map {
                         Hotkey(String($0.key), option: $0.option, shift: $0.shift, control: $0.control)
                     })
    }

    static var all: [HotkeyAction] {
        [newSession, newSessionInFolder] + AgentRegistry.all.map(newAgentSession)
            + [showOverview, summarize, toggleSidebar, toggleInspector, renameTab, renameSession, closeSession]
    }
}
