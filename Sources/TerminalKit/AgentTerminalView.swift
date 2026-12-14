import AppKit
import SwiftTerm

/// The terminal every session runs in. ⌘V with only an image on the clipboard (a screenshot) is handled through
/// `pasteImage(for:)`: SwiftUI disables Edit → Paste then, so the shortcut would never reach the terminal.
public final class AgentTerminalView: LocalProcessTerminalView {
    /// Where relative paths in the output are resolved from: the session's project directory.
    var workingDirectory = FileManager.default.homeDirectoryForCurrentUser.path

    /// ⌘V in this focused terminal with an image and no text on the clipboard: sends the agent's paste key and
    /// returns true. Anything else returns false and goes on as usual. SwiftTerm 1.99 no longer lets
    /// `performKeyEquivalent` be overridden, so `TerminalSession` calls this from a key-down monitor.
    func pasteImage(for event: NSEvent) -> Bool {
        guard window?.firstResponder === self, window?.isKeyWindow == true,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              event.charactersIgnoringModifiers == "v",
              let bytes = Self.pasteInput(pasteboard: .general, kittyKeyboard: !keyboardModes.kittyFlags.isEmpty)
        else { return false }
        send(txt: bytes)
        return true
    }

    /// SwiftTerm drops the selection on every chunk of output while mouse reporting is allowed, so a running
    /// agent's spinner clears it before ⌘C. Mouse reporting is held off while something is selected; the click
    /// or key press that ends the selection turns it back on. SwiftTerm calls this holding its terminal lock,
    /// maybe off the main thread, and `selectionActive` takes that lock, so it is read on the main queue after.
    public nonisolated override func selectionChanged(source: Terminal) {
        super.selectionChanged(source: source)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.allowMouseReporting = !self.selectionActive
            }
        }
    }

    /// Files and folders dropped from Finder are typed in as their paths, the way Terminal does it.
    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.fileURLs(on: sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.fileURLs(on: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        send(txt: Self.dropInput(for: urls, bracketedPaste: terminalStateSnapshot().bracketedPasteMode))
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

    /// ⌘-click. SwiftTerm checks a link against its own policy before opening it, which a path relative to the
    /// project (`Sources/A.swift:12`) does not pass; resolve the link as it was printed instead.
    public override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        if let url = Self.linkURL(request.link, relativeTo: workingDirectory) {
            NSWorkspace.shared.open(url)
        } else {
            NSSound.beep()
        }
    }

    /// Right-clicking a path offers to show it in Finder or open it. The selection is tried first, then the word
    /// under the pointer.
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

    /// The existing file named by the selection, or else by the word under `point`.
    func fileURL(at point: NSPoint) -> URL? {
        let state = terminalStateSnapshot()
        let cols = state.dimensions.cols, rows = state.dimensions.rows
        let frame = getOptimalFrameSize()
        let scroller = subviews.contains { $0 is NSScroller && !$0.isHidden }
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollerStyle) : 0
        let cellWidth = (frame.width - scroller) / CGFloat(cols)
        let cellHeight = frame.height / CGFloat(rows)
        let col = Int(point.x / cellWidth), row = Int((bounds.height - point.y) / cellHeight)
        let line = state.visibleRows.first { $0.row == row }
        let candidates = [selectionActive ? getSelection() : nil,
                          line.flatMap { Self.word(in: $0.text, cellWidths: $0.cellWidths, col: col) }]
        return candidates.lazy.compactMap { $0 }
            .compactMap { Self.linkURL($0, relativeTo: self.workingDirectory) }
            .first { $0.isFileURL }
    }

    /// The word at column `col` of a row: the run of characters between blanks, quotes, backticks, brackets and
    /// full-width punctuation, which output puts around paths (CJK characters stay, since paths can hold them).
    /// `cellWidths` has one entry per column: 2 for the first cell of a wide character, 0 for its second.
    static func word(in text: String, cellWidths: [Int], col: Int) -> String? {
        let chars = Array(text)
        guard col >= 0, col < cellWidths.count else { return nil }
        var index = 0
        for c in 0..<col where cellWidths[c] != 0 { index += 1 }
        if cellWidths[col] == 0 { index -= 1 }   // the second half of a wide character
        let stops = Set("\"'`()[]{}<>“”‘’「」『』（）【】《》，。、：；！？")
        func isStop(_ ch: Character) -> Bool { ch.isWhitespace || stops.contains(ch) }
        guard index >= 0, index < chars.count, !isStop(chars[index]) else { return nil }
        var start = index, end = index
        while start > 0, !isStop(chars[start - 1]) { start -= 1 }
        while end + 1 < chars.count, !isStop(chars[end + 1]) { end += 1 }
        return String(chars[start...end])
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
