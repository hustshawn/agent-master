import AppKit
import SwiftTerm

/// Codex draws document links itself. The terminal cells contain the label, not the file URL.
public struct TerminalFileLink: Hashable, Sendable {
    public let label: String
    public let url: URL
    public let line: Int?

    public static func parse(_ reply: String, relativeTo directory: String) -> [Self] {
        guard reply.contains("["), let text = try? AttributedString(markdown: reply) else { return [] }
        return text.runs[\.link].compactMap { link, range in
            guard let link, link.isFileURL || (link.scheme == nil && link.host == nil) else { return nil }
            let path = link.isFileURL ? link.absoluteString : link.path
            guard let target = AgentTerminalView.destination(path, relativeTo: directory), target.url.isFileURL else { return nil }
            let label = String(text[range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { return nil }
            let anchor = link.fragment.flatMap { $0.hasPrefix("L") ? Int($0.dropFirst().prefix(while: \.isNumber)) : nil }
            return Self(label: label, url: target.url, line: target.line ?? anchor)
        }
    }
}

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
    public var fileLinks: [TerminalFileLink] = []
    private var pressedFile: TerminalFileLink?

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
                self.allowMouseReporting = !self.selectionActive && self.pressedFile == nil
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
        guard pressedFile == nil else { return }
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

    // Reserve both halves of a document click. Forwarding even the press lets Codex open
    // a second, text-only pane inside the PTY. SwiftTerm still handles drag selection.
    public override func mouseDown(with event: NSEvent) {
        if onPreview != nil, event.clickCount == 1, allowMouseReporting,
           event.modifierFlags.intersection([.option, .shift, .control]).isEmpty,
           let link = documentLink(at: convert(event.locationInWindow, from: nil)) {
            pressedFile = link
            allowMouseReporting = false
        }
        super.mouseDown(with: event)
    }

    // SwiftTerm handles hover links, OSC 8 and drags. Bare filenames like Package.swift
    // can fall outside its link grammar, so also check the word under a plain click.
    public override func mouseUp(with event: NSEvent) {
        handledLink = false
        clickModifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        defer { clickModifiers = nil }
        super.mouseUp(with: event)
        if let link = pressedFile {
            pressedFile = nil
            allowMouseReporting = !selectionActive
            if !selectionActive, clickModifiers?.subtracting(.command).isEmpty == true,
               link == documentLink(at: convert(event.locationInWindow, from: nil)) {
                onPreview?(link.url, link.line)
            }
            return
        }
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
        let candidates = [selectionActive ? getSelection() : nil, documentLink(at: point)?.url.path, word(at: point)]
        return candidates.lazy.compactMap { $0 }
            .compactMap { Self.linkURL($0, relativeTo: self.workingDirectory) }
            .first { $0.isFileURL }
    }

    private func gridPoint(_ point: NSPoint) -> (col: Int, row: Int)? {
        guard bounds.contains(point) else { return nil }
        guard let dimensions = terminalInputStateSnapshot()?.dimensions else { return nil }
        let frame = getOptimalFrameSize()
        let scroller = subviews.contains { $0 is NSScroller && !$0.isHidden }
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollerStyle) : 0
        let cellWidth = (frame.width - scroller) / CGFloat(dimensions.cols)
        let cellHeight = frame.height / CGFloat(dimensions.rows)
        guard cellWidth > 0, cellHeight > 0 else { return nil }
        return (Int(point.x / cellWidth), Int((bounds.height - point.y) / cellHeight))
    }

    private func documentLink(at point: NSPoint) -> TerminalFileLink? {
        guard !fileLinks.isEmpty, let (col, row) = gridPoint(point),
              let rows = terminalContentSnapshot(region: .viewport)?.rows, rows.indices.contains(row) else { return nil }
        var first = row, last = row
        while first > 0 && rows[first].isWrapped { first -= 1 }
        while last + 1 < rows.count && rows[last + 1].isWrapped { last += 1 }
        let cells = rows[first...last].flatMap(\.cells)
        let index = rows[first..<row].reduce(col) { $0 + $1.cells.count }
        func underlined(_ i: Int) -> Bool {
            let style = cells[i].attribute
            return style.style.contains(.underline) || style.underlineStyle != .none || cells[i].width == 0
        }
        guard cells.indices.contains(index) else { return nil }
        let hit = cells[index].width == 0 && index > 0 ? index - 1 : index
        if !underlined(hit) {
            return inlineDocumentLink(in: cells, at: hit)
        }
        var left = index, right = index
        while left > 0 && underlined(left - 1) { left -= 1 }
        while right + 1 < cells.count && underlined(right + 1) { right += 1 }
        let label = cells[left...right].filter { $0.width != 0 }.map(\.text).joined().trimmingCharacters(in: .whitespaces)
        let matches = Set(fileLinks.filter { $0.label == label })
        guard matches.count == 1, let match = matches.first, FileManager.default.fileExists(atPath: match.url.path) else { return nil }
        return match
    }

    // With TUI Workspace off, Codex prints "label (path)" without underlining it.
    // Require both pieces to match a known link, even when a table repeats the same label.
    private func inlineDocumentLink(in cells: [TerminalCellSnapshot], at index: Int) -> TerminalFileLink? {
        let parts = cells.map { $0.width == 0 ? "" : $0.isBlank ? " " : $0.text }
        let text = parts.joined()
        let offset = parts[..<index].reduce(0) { $0 + $1.utf16.count }
        for opening in text.ranges(of: " (") {
            let prefix = text[..<opening.lowerBound]
            guard let end = text[opening.upperBound...].firstIndex(of: ")"),
                  offset < text[..<end].utf16.count else { continue }
            let candidates = fileLinks.filter {
                prefix.hasSuffix($0.label) && offset >= prefix.utf16.count - $0.label.utf16.count
            }
            guard !candidates.isEmpty,
                  let target = Self.destination(String(text[opening.upperBound..<end]), relativeTo: workingDirectory),
                  target.url.isFileURL else { continue }
            let matches = Set(candidates.filter { $0.url.path == target.url.path && $0.line == target.line })
            if matches.count == 1 { return matches.first }
        }
        return nil
    }

    /// The text of the rows on screen, top to bottom.
    public var visibleLines: [String] { terminalContentSnapshot(region: .viewport)?.rows.map(\.text) ?? [] }

    /// While scrolled up into the scrollback: its rows down to the last one on screen, and the row at the middle of
    /// the screen. Nil at the bottom, and for an app that draws full screen and scrolls by itself.
    public var scrolledLines: (rows: [String], middle: Int)? {
        guard let screen = terminalContentSnapshot(region: .viewport), screen.bufferKind == .normal,
              screen.capturedRange.lowerBound < screen.liveTopRow,
              let content = terminalContentSnapshot(region: .rows(0..<screen.capturedRange.upperBound)) else { return nil }
        let middle = screen.capturedRange.lowerBound + screen.capturedRange.count / 2 - content.capturedRange.lowerBound
        return (content.rows.map(\.text), middle)
    }

    /// A document opened inside Codex (e.g. by keyboard) has a bold tab in its top row.
    /// Its shortened title is only a hint. Never construct a path from terminal output here.
    public func codexDocument(in files: [URL]) -> URL? {
        guard !files.isEmpty, let row = terminalContentSnapshot(region: .viewport)?.rows.first,
              row.text.contains("│"), row.text.contains("+"), row.text.contains("›"),
              let end = row.cells.lastIndex(where: { $0.text == "×" && $0.attribute.style.contains(.bold) })
        else { return nil }
        var start = end
        while start > 0 && row.cells[start - 1].attribute.style.contains(.bold) { start -= 1 }
        let title = row.cells[start..<end].filter { !$0.isBlank }.map(\.text).joined().trimmingCharacters(in: .whitespaces)
        let parts = title.components(separatedBy: "…")
        let matches = files.filter { url in
            let name = url.lastPathComponent
            return name == title || (parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty
                && name.hasPrefix(parts[0]) && name.hasSuffix(parts[1]))
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func word(at point: NSPoint) -> String? {
        guard let (col, row) = gridPoint(point) else { return nil }
        let state = terminalStateSnapshot()
        let cols = state.dimensions.cols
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

    nonisolated fileprivate static func destination(_ link: String, relativeTo directory: String) -> (url: URL, line: Int?)? {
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
