import XCTest
import AppKit
import SwiftTerm
import AgentMasterCore
@testable import TerminalKit

@MainActor
final class TerminalKitTests: XCTestCase {
    func testCodexWithoutWorkspaceUsesThePathBesideARepeatedLabel() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["one.md", "two notes.md"] { try Data().write(to: dir.appendingPathComponent(name)) }
        let view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 320))
        view.workingDirectory = dir.path
        view.fileLinks = TerminalFileLink.parse("[原文](./one.md) [原文](<./two notes.md>)", relativeTo: dir.path)
        view.feed(text: "原文 (./one.md)   原文 (./two notes.md)   原文\r\n")
        let size = view.getOptimalFrameSize()
        let dims = view.terminalStateSnapshot().dimensions
        func file(_ col: Int) -> String? {
            let point = NSPoint(x: (CGFloat(col) + 0.5) * size.width / CGFloat(dims.cols),
                                y: view.bounds.height - size.height / CGFloat(dims.rows) / 2)
            return view.fileURL(at: point)?.lastPathComponent
        }
        XCTAssertEqual(file(0), "one.md")
        XCTAssertEqual(file(19), "two notes.md")
        XCTAssertEqual(file(31), "two notes.md")
        XCTAssertNil(file(42))
    }

    func testCodexActiveDocumentRequiresAUniqueSessionFile() {
        let view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 300))
        let file = URL(fileURLWithPath: "/project/AWS-Nitro-ECS-EKS.md")
        let other = URL(fileURLWithPath: "/project/AWS-Other-EKS.md")
        view.feed(text: " chat │ notes.txt × \u{1b}[1m AWS-…KS.md × \u{1b}[0m       +  ›\r\n")
        XCTAssertEqual(view.codexDocument(in: [file]), file)
        XCTAssertNil(view.codexDocument(in: [file, other]))
        view.feed(text: "\u{1b}[H\u{1b}[2K chat │ AWS-…KS.md ×       +  ›")
        XCTAssertNil(view.codexDocument(in: [file]))
    }

    func testCodexDocumentClickUsesTheReplyTargetEvenWithMouseReporting() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("AWS-Nitro-ECS-EKS.md")
        try Data("# Report".utf8).write(to: file)
        let label = "打开 AWS Nitro Sandboxes 研究原稿.md"
        let view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 720, height: 320))
        view.workingDirectory = "/tmp"
        view.fileLinks = TerminalFileLink.parse("[\(label)](\(file.path))", relativeTo: "/tmp")
        var previews: [URL] = []
        view.onPreview = { url, _ in previews.append(url) }
        view.feed(text: "\u{1b}[?1000h\u{1b}[?1006h  \u{1b}[4;34m\(label)\u{1b}[0m   other\r\n")
        let frame = view.getOptimalFrameSize()
        let dims = view.terminalStateSnapshot().dimensions
        func event(_ kind: NSEvent.EventType, _ column: Int) throws -> NSEvent {
            let point = NSPoint(x: (CGFloat(column) + 0.5) * frame.width / CGFloat(dims.cols),
                                y: view.bounds.height - frame.height / CGFloat(dims.rows) / 2)
            return try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let down = try event(.leftMouseDown, 10)
        XCTAssertEqual(view.fileURL(at: down.locationInWindow)?.path, file.path)
        view.mouseDown(with: down)
        XCTAssertFalse(view.allowMouseReporting)
        view.mouseUp(with: try event(.leftMouseUp, 10))
        XCTAssertTrue(view.allowMouseReporting)
        view.mouseDown(with: try event(.leftMouseDown, 47))
        XCTAssertTrue(view.allowMouseReporting)
        view.mouseUp(with: try event(.leftMouseUp, 47))
        view.mouseDown(with: down)
        view.mouseDragged(with: try event(.leftMouseDragged, 18))
        view.mouseUp(with: try event(.leftMouseUp, 18))
        XCTAssertTrue(view.selectionActive)
        XCTAssertEqual(previews.map(\.path), [file.path])
    }

    func testReplyLinksKeepLocalTargetsAndSkipExamplesAndWebLinks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("A B.swift")
        try Data().write(to: file)
        let reply = """
        [Read the **code**](A%20B.swift#L19) [More](https://example.org/a.md)
        [Other](\(file.absoluteString)) [Missing](missing.md)
        `[example](A%20B.swift)` [Remote](file://remote\(file.path))
        """
        let links = TerminalFileLink.parse(reply, relativeTo: folder.path)
        XCTAssertEqual(links.map(\.label), ["Read the code", "Other"])
        XCTAssertEqual(links.map(\.url.path), [file.path, file.path])
        XCTAssertEqual(links.map(\.line), [19, nil])
    }

    func testPlainClickPreviewsLocalPathsAtTheirLineAndDraggingDoesNot() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["Sources/A.swift", "Package.swift"] {
            try Data().write(to: dir.appendingPathComponent(name))
        }
        let view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.workingDirectory = dir.path
        var previews: [String] = []
        view.onPreview = { url, line in previews.append("\(url.lastPathComponent):\(line ?? 0)") }
        view.feed(text: "see Sources/A.swift:12:3 and Package.swift:7\r\n")
        let size = view.getOptimalFrameSize()
        let dims = view.terminalStateSnapshot().dimensions
        func event(_ type: NSEvent.EventType, _ column: Int) throws -> NSEvent {
            let point = NSPoint(x: (CGFloat(column) + 0.5) * size.width / CGFloat(dims.cols),
                                y: view.bounds.height - size.height / CGFloat(dims.rows) / 2)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        for column in [8, 33, 26] {
            view.mouseDown(with: try event(.leftMouseDown, column))
            view.mouseUp(with: try event(.leftMouseUp, column))
        }
        view.mouseDown(with: try event(.leftMouseDown, 4))
        view.mouseDragged(with: try event(.leftMouseDragged, 14))
        view.mouseUp(with: try event(.leftMouseUp, 14))
        XCTAssertEqual(previews, ["A.swift:12", "Package.swift:7"])
        XCTAssertTrue(view.selectionActive)
    }

    func testFileURLWithLineAnchorPreviewsTheDecodedPath() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("测试 \(UUID()).swift")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        var previews: [String] = []
        view.onPreview = { url, line in previews.append("\(url.lastPathComponent):\(line ?? 0)") }
        let link = file.absoluteString + "#L42"
        view.requestOpenLink(source: view, request: TerminalLinkRequest(link: link, params: [:], isExplicit: true))
        XCTAssertEqual(previews, ["\(file.lastPathComponent):42"])
        XCTAssertNil(AgentTerminalView.linkURL("file://remote.example/tmp/path", relativeTo: "/tmp"))
    }

    func testClickPathsWithSpacesAndDirectoriesInRestoredOutput() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Application Support/AgentMaster Preview/sessions/old", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("test.md")
        try Data("report".utf8).write(to: file)
        for (text, target) in [(file.path, file), ("Write(\(file.path))", file),
                               (folder.path + "/", folder), (folder.absoluteString, folder),
                               ("test.md (\(file.absoluteString))", file)] {
            let view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 700, height: 360))
            var clicks: [URL] = []
            view.onPreview = { url, _ in clicks.append(url) }
            view.feed(text: text + "\r\n")
            let frame = view.getOptimalFrameSize()
            let dims = view.terminalStateSnapshot().dimensions
            for offset in [text.count - 4, text.distance(from: text.startIndex, to: try XCTUnwrap(text.range(of: "Support")).lowerBound)] {
                let point = NSPoint(x: (CGFloat(offset % dims.cols) + 0.5) * frame.width / CGFloat(dims.cols),
                                    y: view.bounds.height - (CGFloat(offset / dims.cols) + 0.5) * frame.height / CGFloat(dims.rows))
                func event(_ type: NSEvent.EventType) throws -> NSEvent {
                    try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                }
                view.mouseDown(with: try event(.leftMouseDown))
                view.mouseUp(with: try event(.leftMouseUp))
                XCTAssertEqual(view.fileURL(at: point)?.path, target.path, text)
            }
            XCTAssertEqual(clicks.map(\.path), [target.path, target.path], text)
        }
    }

    func testBasenameWithLineNumberIsNotAURLScheme() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Example-\(UUID()).swift")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let url = AgentTerminalView.linkURL(file.lastPathComponent + ":15", relativeTo: file.deletingLastPathComponent().path)
        XCTAssertEqual(url?.path, file.standardizedFileURL.path)
    }

    func testEnvironmentStringsAreSortedKeyValuePairs() {
        let launch = TerminalLaunch(executable: "/bin/sh", args: [], environment: ["B": "2", "A": "x=y"], currentDirectory: "/")
        XCTAssertEqual(launch.environmentStrings, ["A=x=y", "B=2"])
    }

    func testSelectionSurvivesOutputAndEndsWithAClick() {
        let view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.feed(text: "hello world\r\n")
        // The user selects earlier output while the agent's spinner redraws the line below it.
        view.setSelectionRange(start: Position(col: 0, row: 0), end: Position(col: 11, row: 0))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))   // mouse reporting changes on the main queue
        view.feed(text: "⠋ Working…\r")
        view.feed(text: "⠙ Working…\r")
        XCTAssertTrue(view.selectionActive)
        XCTAssertFalse(view.allowMouseReporting)
        view.selectNone()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertTrue(view.allowMouseReporting)
    }

    func testPaletteHasSixteenColorsAndMuseBackground() {
        XCTAssertEqual(TerminalPalette.ansiColors(dark: true).count, 16)
        XCTAssertEqual(TerminalPalette.ansiColors(dark: false).count, 16)
        let bg = NSColor(hex: Theme.bg).usingColorSpace(.sRGB)!
        XCTAssertEqual(bg.redComponent * 255, 0x1e, accuracy: 0.5)
        XCTAssertEqual(bg.greenComponent * 255, 0x1e, accuracy: 0.5)
        XCTAssertEqual(bg.blueComponent * 255, 0x22, accuracy: 0.5)
    }

    func testSwitchingAppearanceRecolorsExistingTerminalWithoutLosingSelection() {
        let app = NSApplication.shared
        let original = app.appearance
        defer { app.appearance = original }
        app.appearance = NSAppearance(named: .darkAqua)
        let session = TerminalSession(launch: TerminalLaunch(executable: "/bin/cat", args: [],
                                                              environment: [:], currentDirectory: "/tmp"))
        defer { session.terminate() }
        let view = session.view
        view.feed(text: "hello world")
        view.setSelectionRange(start: Position(col: 0, row: 0), end: Position(col: 5, row: 0))
        let darkText = view.nativeForegroundColor
        let darkSelection = view.selectedTextBackgroundColor
        app.appearance = NSAppearance(named: .aqua)
        XCTAssertEqual(view.nativeBackgroundColor, NSColor.white.usingColorSpace(.sRGB))
        XCTAssertNotEqual(view.nativeForegroundColor, darkText)
        XCTAssertNotEqual(view.selectedTextBackgroundColor, darkSelection)
        XCTAssertEqual(view.getSelection(), "hello")
        app.appearance = NSAppearance(named: .darkAqua)
        XCTAssertTrue(session.isRunning)
        XCTAssertEqual(view.nativeBackgroundColor, NSColor(hex: Theme.bg))
        XCTAssertEqual(view.nativeForegroundColor, darkText)
        XCTAssertEqual(view.getSelection(), "hello")
    }

    func testSessionRunsTheProcessWithEnvironmentAndDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("am-term-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.txt")

        let session = TerminalSession(launch: TerminalLaunch(
            executable: "/bin/sh",
            args: ["-c", "printf '%s|%s' \"$AM_PROBE\" \"$(pwd -P)\" > '\(out.path)'"],
            environment: ["AM_PROBE": "hello", "PATH": "/usr/bin:/bin"],
            currentDirectory: dir.path))
        XCTAssertTrue(session.isRunning)
        let exited = expectation(description: "process exited")
        session.onExit = { _ in exited.fulfill() }
        wait(for: [exited], timeout: 10)

        XCTAssertFalse(session.isRunning)
        let real = try XCTUnwrap(realpath(dir.path, nil).map { path -> String in
            defer { free(path) }
            return String(cString: path)
        })
        XCTAssertEqual(try String(contentsOf: out, encoding: .utf8), "hello|\(real)")
    }

    func testTheProcessRingingTheBellIsReported() {
        let session = TerminalSession(launch: TerminalLaunch(executable: "/bin/sh", args: ["-c", "printf '\\a'; sleep 5"],
                                                             environment: ["PATH": "/usr/bin:/bin"], currentDirectory: "/"))
        defer { session.terminate() }
        let rang = expectation(description: "bell")
        session.onBell = { rang.fulfill() }
        wait(for: [rang], timeout: 4)
    }

    func testScrolledLinesHoldTheHistoryAboveTheScreen() throws {
        let view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 320))
        let height = view.terminalStateSnapshot().dimensions.rows
        view.feed(text: (0..<(height * 3)).map { "line \($0)" }.joined(separator: "\r\n"))
        XCTAssertNil(view.scrolledLines, "at the bottom")
        view.scrollUp(lines: height)
        let lines = try XCTUnwrap(view.scrolledLines)
        XCTAssertEqual(lines.rows.first, "line 0")
        XCTAssertEqual(lines.rows.last, "line \(height * 2 - 1)")
        XCTAssertEqual(lines.middle, height + height / 2)
        view.feed(text: "\u{1b}[?1049h")
        XCTAssertNil(view.scrolledLines, "full screen")
    }

    func testExitReportsTheProcessExitStatus() {
        // SwiftTerm reports the exit code, or nil when a signal ended the process.
        for (script, expected) in [("exit 0", Int32?(0)), ("exit 3", 3), ("kill -9 $$", nil)] {
            let session = TerminalSession(launch: TerminalLaunch(executable: "/bin/sh", args: ["-c", script],
                                                                 environment: ["PATH": "/usr/bin:/bin"], currentDirectory: "/"))
            let exited = expectation(description: script)
            var code: Int32?
            session.onExit = { code = $0; exited.fulfill() }
            wait(for: [exited], timeout: 10)
            XCTAssertEqual(code, expected, script)
        }
    }

    func testPastingAnImageOnlyClipboardSendsCtrlV() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("am-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let png = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
            .representation(using: .png, properties: [:]))
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        XCTAssertEqual(AgentTerminalView.pasteInput(pasteboard: pasteboard, kittyKeyboard: false), "\u{16}")
        XCTAssertEqual(AgentTerminalView.pasteInput(pasteboard: pasteboard, kittyKeyboard: true), "\u{1b}[118;5u")

        pasteboard.setString("hello", forType: .string)
        XCTAssertNil(AgentTerminalView.pasteInput(pasteboard: pasteboard, kittyKeyboard: true))
        pasteboard.clearContents()
        pasteboard.setString("hello", forType: .string)
        XCTAssertNil(AgentTerminalView.pasteInput(pasteboard: pasteboard, kittyKeyboard: true))
    }

    func testDroppedFilesAreTypedAsEscapedPaths() {
        let urls = [URL(fileURLWithPath: "/Users/me/My Project (1)", isDirectory: true),
                    URL(fileURLWithPath: "/tmp/视频/a'b.txt")]
        XCTAssertEqual(AgentTerminalView.dropInput(for: urls, bracketedPaste: false),
                       #"/Users/me/My\ Project\ \(1\) /tmp/视频/a\'b.txt "#)
        XCTAssertEqual(AgentTerminalView.dropInput(for: [URL(fileURLWithPath: "/tmp/x")], bracketedPaste: true),
                       "\u{1b}[200~/tmp/x \u{1b}[201~")
    }

    func testClickedPathsOpenAsFilesInTheSessionDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("am-link-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Sources/Foo.swift")
        try Data().write(to: file)

        // The word under column 10 of `Edited Sources/Foo.swift:12.` at the end of a line.
        let view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.feed(text: "Edited Sources/Foo.swift:12.")
        let row = try XCTUnwrap(view.terminalStateSnapshot().visibleRows.first { $0.row == 0 })
        let detected = try XCTUnwrap(AgentTerminalView.word(in: row.text, cellWidths: row.cellWidths, col: 10))
        XCTAssertEqual(detected, "Sources/Foo.swift:12.")

        for link in [detected, "Sources/Foo.swift", "./Sources/Foo.swift:12:5", file.path, "\(file.path),"] {
            let url = try XCTUnwrap(AgentTerminalView.linkURL(link, relativeTo: dir.path), link)
            XCTAssertTrue(url.isFileURL, link)
            XCTAssertEqual(url.path, file.path, link)
        }
        XCTAssertEqual(AgentTerminalView.linkURL("Sources", relativeTo: dir.path)?.path, dir.appendingPathComponent("Sources").path)
        XCTAssertEqual(AgentTerminalView.linkURL("~/Library", relativeTo: dir.path)?.path,
                       FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path)
        XCTAssertNil(AgentTerminalView.linkURL("Sources/Missing.swift", relativeTo: dir.path))
        XCTAssertEqual(AgentTerminalView.linkURL("https://example.com/a?b=1", relativeTo: dir.path)?.absoluteString,
                       "https://example.com/a?b=1")
    }

    func testRightClickOffersTheFileUnderTheMouseOrTheSelection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("am-menu-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("Sources/A.swift").path, contents: nil)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("Package.swift").path, contents: nil)

        let view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.workingDirectory = dir.path
        view.feed(text: "see Sources/A.swift:12 and Package.swift\r\n")
        let size = view.getOptimalFrameSize()
        let dims = view.terminalStateSnapshot().dimensions
        let cell = CGSize(width: size.width / CGFloat(dims.cols), height: size.height / CGFloat(dims.rows))
        func point(col: Int) -> NSPoint { NSPoint(x: (CGFloat(col) + 0.5) * cell.width, y: view.bounds.height - cell.height / 2) }

        XCTAssertEqual(view.fileURL(at: point(col: 8))?.path, dir.appendingPathComponent("Sources/A.swift").standardizedFileURL.path)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point(col: 8), modifierFlags: [],
                                                     timestamp: 0, windowNumber: 0, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(view.menu(for: click))
        menu.update()
        XCTAssertEqual(menu.items.map(\.title), ["Show in Finder", "Open"])
        XCTAssertTrue(menu.items.allSatisfy(\.isEnabled))
        // A bare file name under the pointer, no selection needed.
        XCTAssertEqual(view.fileURL(at: point(col: 30))?.path, dir.appendingPathComponent("Package.swift").standardizedFileURL.path)
        XCTAssertNil(view.fileURL(at: point(col: 23)), "\"and\" is no file")
        // The selection comes first, wherever the pointer is.
        view.setSelectionRange(start: Position(col: 4, row: 0), end: Position(col: 19, row: 0))   // the end is exclusive
        XCTAssertEqual(view.fileURL(at: point(col: 30))?.path, dir.appendingPathComponent("Sources/A.swift").standardizedFileURL.path)
    }

    func testTheWordUnderAColumnCountsWideCharactersAsTwoCells() {
        // 改了 `Sources/A.swift`，看下  — each CJK character and the full-width comma take two cells.
        let text = "改了 `Sources/A.swift`，看下"
        let widths = text.flatMap { ch -> [Int] in ch.unicodeScalars.first!.value > 0x2E80 ? [2, 0] : [1] }
        XCTAssertEqual(AgentTerminalView.word(in: text, cellWidths: widths, col: 6), "Sources/A.swift")
        XCTAssertEqual(AgentTerminalView.word(in: text, cellWidths: widths, col: 1), "改了", "the second cell of a wide character")
        XCTAssertNil(AgentTerminalView.word(in: text, cellWidths: widths, col: 4), "a space")
        XCTAssertNil(AgentTerminalView.word(in: text, cellWidths: widths, col: 200))
    }
}
