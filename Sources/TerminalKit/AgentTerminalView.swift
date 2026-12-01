import AppKit
import SwiftTerm

/// The terminal every session runs in. It handles ⌘V itself: SwiftUI disables Edit → Paste when the
/// clipboard holds only an image (a screenshot), so the shortcut would never reach the terminal.
public final class AgentTerminalView: LocalProcessTerminalView {
    /// Where relative paths in the output are resolved from: the session's project directory.
    var workingDirectory = FileManager.default.homeDirectoryForCurrentUser.path

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              event.charactersIgnoringModifiers == "v"
        else { return super.performKeyEquivalent(with: event) }
        if let bytes = Self.pasteInput(pasteboard: .general, kittyKeyboard: !getTerminal().keyboardEnhancementFlags.isEmpty) {
            send(txt: bytes)
        } else {
            paste(self)
        }
        return true
    }

    /// SwiftTerm drops the selection on every chunk of output while mouse reporting is allowed, so a running
    /// agent's spinner clears it before ⌘C. Mouse reporting is held off while something is selected; the click
    /// or key press that ends the selection turns it back on.
    public override func selectionChanged(source: Terminal) {
        super.selectionChanged(source: source)
        allowMouseReporting = !selection.active
    }

    /// Files and folders dropped from Finder are typed in as their paths, the way Terminal does it.
    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.fileURLs(on: sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.fileURLs(on: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        send(txt: Self.dropInput(for: urls, bracketedPaste: getTerminal().bracketedPasteMode))
        return true
    }

    private static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// Each path with shell metacharacters backslash-escaped and a trailing space, as Terminal types a dropped file;
    /// inside a bracketed paste when the agent turned that on, so it reads the paths as pasted rather than typed.
    static func dropInput(for urls: [URL], bracketedPaste: Bool) -> String {
        let text = urls.map { url in
            url.path.map { $0.isASCII && !($0.isLetter || $0.isNumber || "/._-+,:@%=".contains($0)) ? "\\\($0)" : "\($0)" }
                .joined()
        }.joined(separator: " ") + " "
        return bracketedPaste ? "\u{1b}[200~\(text)\u{1b}[201~" : text
    }

    /// SwiftTerm opens a clicked path with `URL(string:)`, and a URL with no scheme fails in Finder with -50.
    public override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = Self.linkURL(link, relativeTo: workingDirectory) {
            NSWorkspace.shared.open(url)
        } else {
            NSSound.beep()
        }
    }

    /// Right-clicking a path offers to show it in Finder or open it. The selection is tried first, so a bare file
    /// name SwiftTerm does not take for a path (`Package.swift`) works once double-clicked.
    public override func menu(for event: NSEvent) -> NSMenu? {
        guard let url = fileURL(at: convert(event.locationInWindow, from: nil)) else { return super.menu(for: event) }
        let menu = NSMenu()
        menu.autoenablesItems = false   // SwiftTerm's validateUserInterfaceItem disables every action it doesn't know
        for (title, action) in [("Show in Finder", #selector(showInFinder(_:))), ("Open", #selector(openFile(_:)))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = url
        }
        return menu
    }

    @objc private func showInFinder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func openFile(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    /// The existing file named by the selection, or else by the path or link under `point`.
    func fileURL(at point: NSPoint) -> URL? {
        let terminal = getTerminal()
        let frame = getOptimalFrameSize()
        let scroller = subviews.contains { $0 is NSScroller && !$0.isHidden }
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollerStyle) : 0
        let cellWidth = (frame.width - scroller) / CGFloat(terminal.cols)
        let cellHeight = frame.height / CGFloat(terminal.rows)
        let cell = Position(col: Int(point.x / cellWidth), row: Int((bounds.height - point.y) / cellHeight))
        let candidates = [selection.active ? getSelection() : nil,
                          terminal.link(at: .screen(cell), mode: .explicitAndImplicit)]
        return candidates.lazy.compactMap { $0 }
            .compactMap { Self.linkURL($0, relativeTo: self.workingDirectory) }
            .first { $0.isFileURL }
    }

    /// A URL with a scheme as is; a path as a file URL, relative to `directory`. A trailing `:line:col` or
    /// sentence punctuation is dropped when the path does not exist with it. `nil` when no such file exists.
    static func linkURL(_ link: String, relativeTo directory: String) -> URL? {
        let text = link.trimmingCharacters(in: .whitespaces)
        if let url = URL(string: text), url.scheme != nil { return url }
        let path = (text as NSString).expandingTildeInPath
        let base = URL(fileURLWithPath: directory, isDirectory: true)
        return [path, path.replacingOccurrences(of: #"(:\d+)*[.,]*$"#, with: "", options: .regularExpression)]
            .map { URL(fileURLWithPath: $0, relativeTo: base).standardizedFileURL }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Ctrl+V when the clipboard has an image and no text: Claude Code and Codex read the image from
    /// the clipboard on Ctrl+V, and Codex ignores the empty paste a text-only paste would send.
    /// `nil` means paste the text as usual.
    static func pasteInput(pasteboard: NSPasteboard, kittyKeyboard: Bool) -> String? {
        guard pasteboard.string(forType: .string) == nil,
              pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
        else { return nil }
        return kittyKeyboard ? "\u{1b}[118;5u" : "\u{16}"
    }
}
