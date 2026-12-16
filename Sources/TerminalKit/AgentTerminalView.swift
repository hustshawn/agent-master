import AppKit
import SwiftTerm

/// The terminal every session runs in. ⌘V with only an image on the clipboard (a screenshot) is handled through
/// `pasteImage(for:)`: SwiftUI disables Edit → Paste then, so the shortcut would never reach the terminal.
public final class AgentTerminalView: LocalProcessTerminalView {
    // SwiftUI can create a host before it attaches the terminal to the window.
    // Wait for attachment and ignore queued requests from tabs that have since disappeared.
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }

    public var onPreview: ((URL, Int?) -> Void)? {
        didSet { linkHighlightMode = onPreview == nil ? .hoverWithModifier : .hover }
    }
    private var handledLink = false
    private var clickModifiers: NSEvent.ModifierFlags?

    /// Where relative paths in the output are resolved from: the session's project directory.
    public var workingDirectory = FileManager.default.homeDirectoryForCurrentUser.path {
        didSet { if workingDirectory != oldValue { invalidateLocalLinkResolution() } }
    }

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

    public override func resolveLocalLink(_ link: String, shellDirectory: URL?) -> TerminalLocalLinkResolution {
        let path = link.replacingOccurrences(of: #"(:[0-9]+){1,2}$"#, with: "", options: .regularExpression)
        let url = URL(fileURLWithPath: path, isDirectory: false,
                      relativeTo: URL(fileURLWithPath: workingDirectory, isDirectory: true))
        return link.hasPrefix("~") ? .useDefault : .file(url.standardizedFileURL)
    }

    public override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        handledLink = true
        if let flags = clickModifiers, !flags.subtracting(.command).isEmpty { return }
        guard let target = Self.destination(request.link, relativeTo: workingDirectory) else {
            // An implicit match can end at a space. Retry the visible path, never an OSC 8 label.
            handledLink = request.isExplicit
            return
        }
        if target.url.isFileURL, let onPreview {
            onPreview(target.url, target.line)
        } else if clickModifiers?.contains(.command) != false {
            // Web links and other external targets still require ⌘-click.
            request.openDefault()
        }
    }

    // SwiftTerm handles hover links, OSC 8 and drags. Bare filenames like Package.swift
    // can fall outside its link grammar, so also check the word under a plain click.
    public override func mouseUp(with event: NSEvent) {
        handledLink = false
        clickModifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        defer { clickModifiers = nil }
        super.mouseUp(with: event)
        guard let onPreview, !handledLink, event.clickCount == 1, !selectionActive,
              event.modifierFlags.intersection([.option, .shift, .control]).isEmpty,
              let word = word(at: convert(event.locationInWindow, from: nil)),
              let target = Self.destination(word, relativeTo: workingDirectory),
              target.url.isFileURL, !target.url.hasDirectoryPath || word.contains("/") else { return }
        onPreview(target.url, target.line)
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
        let candidates = [selectionActive ? getSelection() : nil, word(at: point)]
        return candidates.lazy.compactMap { $0 }
            .compactMap { Self.linkURL($0, relativeTo: self.workingDirectory) }
            .first { $0.isFileURL }
    }

    private func word(at point: NSPoint) -> String? {
        guard bounds.contains(point) else { return nil }
        let state = terminalStateSnapshot()
        let cols = state.dimensions.cols
        let frame = getOptimalFrameSize()
        let scroller = subviews.contains { $0 is NSScroller && !$0.isHidden }
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollerStyle) : 0
        let cellWidth = (frame.width - scroller) / CGFloat(cols)
        let cellHeight = frame.height / CGFloat(state.dimensions.rows)
        let col = Int(point.x / cellWidth), row = Int((bounds.height - point.y) / cellHeight)
        let rows = state.visibleRows
        guard let index = rows.firstIndex(where: { $0.row == row }) else { return nil }
        var start = index, end = index
        while start > 0 && rows[start].isWrapped { start -= 1 }
        while end + 1 < rows.count && rows[end + 1].isWrapped { end += 1 }
        return Self.word(in: rows[start...end].map(\.text).joined(),
                         cellWidths: rows[start...end].flatMap(\.cellWidths), col: (index - start) * cols + col,
                         relativeTo: workingDirectory)
    }

    /// The word at column `col` of a row: the run of characters between blanks, quotes, backticks, brackets and
    /// full-width punctuation, which output puts around paths (CJK characters stay, since paths can hold them).
    /// `cellWidths` has one entry per column: 2 for the first cell of a wide character, 0 for its second.
    static func word(in text: String, cellWidths: [Int], col: Int, relativeTo directory: String? = nil) -> String? {
        let chars = Array(text)
        guard col >= 0, col < cellWidths.count else { return nil }
        var index = 0
        for c in 0..<col where cellWidths[c] != 0 { index += 1 }
        if cellWidths[col] == 0 { index -= 1 }   // the second half of a wide character
        let stops = Set("\"'`()[]{}<>“”‘’「」『』（）【】《》，。、：；！？")
        func isStop(_ ch: Character) -> Bool { ch.isWhitespace || stops.contains(ch) }
        guard chars.indices.contains(index), !stops.contains(chars[index]) else { return nil }
        // Claude prints unquoted paths in Write(…) and on their own line. Keep spaces inside
        // an absolute path when the entire candidate resolves, including after a soft wrap.
        if let directory {
            var left = index, right = index
            while left > 0 && !stops.contains(chars[left - 1]) { left -= 1 }
            while right + 1 < chars.count && !stops.contains(chars[right + 1]) { right += 1 }
            let start = (left...index).last { i in
                (i == left || chars[i - 1].isWhitespace) &&
                (chars[i] == "/" || chars[i...].starts(with: "~/") || chars[i...].starts(with: "file://"))
            }
            if let start {
                let path = String(chars[start...right]).trimmingCharacters(in: .whitespaces)
                if path.contains(" "), Self.linkURL(path, relativeTo: directory)?.isFileURL == true { return path }
            }
        }
        guard !chars[index].isWhitespace else { return nil }
        var start = index, end = index
        while start > 0, !isStop(chars[start - 1]) { start -= 1 }
        while end + 1 < chars.count, !isStop(chars[end + 1]) { end += 1 }
        return String(chars[start...end])
    }

    /// A URL with a scheme as is; a path as a file URL, relative to `directory`. A trailing `:line:col` or
    /// sentence punctuation is dropped when the path does not exist with it. `nil` when no such file exists.
    static func linkURL(_ link: String, relativeTo directory: String) -> URL? {
        destination(link, relativeTo: directory)?.url
    }

    private static func destination(_ link: String, relativeTo directory: String) -> (url: URL, line: Int?)? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let base = URL(fileURLWithPath: directory, isDirectory: true)
        let path: String
        let parsed = URL(string: text)
        if let url = parsed, url.isFileURL {
            guard url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
            path = url.path
        } else if let url = parsed, url.scheme != nil,
                  text.range(of: #"^[^:]+:[0-9]+(:[0-9]+)?[.,:]?$"#, options: .regularExpression) == nil {
            return (url, nil)
        } else {
            path = (text as NSString).expandingTildeInPath
        }
        func existing(_ name: String) -> URL? {
            guard !name.isEmpty else { return nil }
            let file = URL(fileURLWithPath: name, relativeTo: base).standardizedFileURL
            return FileManager.default.fileExists(atPath: file.path) ? file : nil
        }
        if let file = existing(path) {
            if parsed?.isFileURL == true, let fragment = parsed?.fragment, fragment.hasPrefix("L") {
                return (file, Int(fragment.dropFirst().prefix(while: \.isNumber)))
            }
            return (file, nil)
        }
        let clean = path.replacingOccurrences(of: #"[.,:]+$"#, with: "", options: .regularExpression)
        if let suffix = clean.range(of: #"(:[0-9]+(:[0-9]+)?|#L[0-9]+)$"#, options: .regularExpression) {
            guard let file = existing(String(clean[..<suffix.lowerBound])) else { return nil }
            let digits = clean[suffix].drop(while: { !$0.isNumber }).prefix(while: \.isNumber)
            return (file, Int(digits))
        }
        return clean == path ? nil : existing(clean).map { ($0, nil) }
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
