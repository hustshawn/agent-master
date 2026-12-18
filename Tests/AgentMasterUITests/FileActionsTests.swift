import XCTest
import AgentMasterCore
@testable import AgentMasterUI

final class FileActionsTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("am-files-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("docs"), withIntermediateDirectories: true)
        for name in ["a.html", "docs/b.md", "c.txt"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data())
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testAPathIsResolvedAgainstTheSessionDirectoryAndMustExist() {
        XCTAssertEqual(FileActions.url(for: "docs/b.md", relativeTo: dir.path)?.path, dir.appendingPathComponent("docs/b.md").path)
        XCTAssertEqual(FileActions.url(for: dir.appendingPathComponent("a.html").path, relativeTo: nil)?.lastPathComponent, "a.html")
        XCTAssertNil(FileActions.url(for: "missing.md", relativeTo: dir.path))
        XCTAssertNil(FileActions.url(for: "docs/b.md", relativeTo: nil), "a relative path needs a directory")
    }

    func testRecentFilesAreTheChangedOnesThatExistNewestFirst() {
        let changes = ["a.html", "gone.md", "docs/b.md", "c.txt"].map { FileChange(path: $0, hunks: []) }
        XCTAssertEqual(FileActions.recentFiles(changes, relativeTo: dir.path).map(\.lastPathComponent), ["c.txt", "b.md", "a.html"])
        XCTAssertEqual(FileActions.recentFiles(changes, relativeTo: dir.path, limit: 2).count, 2)
    }

    func testTheDefaultAppComesFirstAndAppsAppearOnce() {
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        let chrome = URL(fileURLWithPath: "/Applications/Google Chrome.app")
        let code = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
        XCTAssertEqual(FileActions.ordered([code, chrome, safari, chrome], default: chrome), [chrome, code, safari])
        XCTAssertEqual(FileActions.ordered([code, safari], default: nil), [code, safari])
        XCTAssertEqual(FileActions.appName(chrome), "Google Chrome")
    }

    func testSessionFilesIncludeLinkedAndPreviewedFilesOnceWithoutRepeatingTheCurrentFile() {
        let current = dir.appendingPathComponent("docs/b.md")
        let opened = dir.appendingPathComponent("c.txt")
        let linked = dir.appendingPathComponent("a.html")
        let changes = ["a.html", "docs/b.md"].map { FileChange(path: $0, hunks: []) }
        let files = FileActions.recentFiles(changes, relativeTo: dir.path, opened: [opened, current],
                                            linked: [linked, opened, dir.appendingPathComponent("gone.md")], excluding: current)
        XCTAssertEqual(files.map(\.lastPathComponent), ["c.txt", "a.html"])
        XCTAssertEqual(FileActions.recentFiles([], relativeTo: dir.path, linked: [current]), [current])
    }
}
