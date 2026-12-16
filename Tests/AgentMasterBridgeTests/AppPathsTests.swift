import XCTest
@testable import AgentMasterBridge

final class AppPathsTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("am-paths-\(UUID().uuidString.prefix(8))")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func paths() -> AppPaths {
        AppPaths(supportDirectory: root.appendingPathComponent("Support Dir"),
                 bundleURL: root.appendingPathComponent("Agent Master.app"),
                 executableURL: root.appendingPathComponent("Agent Master.app/Contents/MacOS/AgentMaster"))
    }

    func testPrepareCreatesAnOwnerOnlyDirectory() throws {
        try paths().prepare()
        let attributes = try FileManager.default.attributesOfItem(atPath: paths().supportDirectory.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual(paths().socketPath, root.appendingPathComponent("Support Dir/agentmaster.sock").path)
    }

    func testWriteSettingsUsesOneDirectoryPerSession() throws {
        let url = try paths().writeSettings(Data("{}".utf8), sessionId: "S1")
        XCTAssertEqual(url.path, root.appendingPathComponent("Support Dir/sessions/S1/settings.json").path)
        XCTAssertEqual(try Data(contentsOf: url), Data("{}".utf8))
    }

    func testHookExecutablePrefersTheBundledHelper() {
        let helper = root.appendingPathComponent("Agent Master.app/Contents/Helpers/agentmaster-hook").path
        let sibling = root.appendingPathComponent("Agent Master.app/Contents/MacOS/agentmaster-hook").path
        XCTAssertEqual(paths().hookExecutable(isExecutable: { $0 == helper || $0 == sibling }), helper)
        XCTAssertEqual(paths().hookExecutable(isExecutable: { $0 == sibling }), sibling)
        XCTAssertNil(paths().hookExecutable(isExecutable: { _ in false }))
    }

    func testRemoveSessionDirectoryDeletesOnlyThatSession() throws {
        let s1 = try paths().writeSettings(Data("{}".utf8), sessionId: "S1")
        let s2 = try paths().writeSettings(Data("{}".utf8), sessionId: "S2")
        paths().removeSessionDirectory(sessionId: "S1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: s1.deletingLastPathComponent().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: s2.path))
        paths().removeSessionDirectory(sessionId: "S1")   // already gone: no-op
    }

    func testRemoveAllSessionDirectoriesDeletesBothAndIsIdempotent() throws {
        let s1 = try paths().writeSettings(Data("{}".utf8), sessionId: "S1")
        let s2 = try paths().writeSettings(Data("{}".utf8), sessionId: "S2")
        paths().removeAllSessionDirectories()
        XCTAssertFalse(FileManager.default.fileExists(atPath: s1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: s2.path))
        paths().removeAllSessionDirectories()   // already gone: no crash
    }

    func testClosingAndRestoringKeepAgentOutputsAtTheOriginalPaths() throws {
        let paths = paths()
        for id in ["closed", "restored"] {
            let settings = try paths.writeSettings(Data("{}".utf8), sessionId: id)
            let folder = paths.sessionDirectory(id)
            let output = folder.appendingPathComponent("test.md")
            let nested = folder.appendingPathComponent("site/index.html")
            try FileManager.default.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("report".utf8).write(to: output)
            try Data("page".utf8).write(to: nested)
            if id == "closed" { paths.removeSessionDirectory(sessionId: id) }
            paths.removeAllSessionDirectories()
            XCTAssertFalse(FileManager.default.fileExists(atPath: settings.path))
            XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "report")
            XCTAssertEqual(try String(contentsOf: nested, encoding: .utf8), "page")
        }
    }

    func testCleanupDoesNotFollowDirectorySymlinks() throws {
        let paths = paths()
        let real = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let settings = real.appendingPathComponent("settings.json")
        try Data("keep".utf8).write(to: settings)
        _ = try paths.writeSettings(Data(), sessionId: "other")
        try FileManager.default.createSymbolicLink(at: paths.sessionDirectory("link"), withDestinationURL: real)
        paths.removeAllSessionDirectories()
        XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), "keep")
    }

    func testOpenSessionsFileLivesInTheSupportDirectory() {
        XCTAssertEqual(paths().openSessionsURL.path, root.appendingPathComponent("Support Dir/open-sessions.json").path)
    }

    func testStandardSocketPathFitsInSunPath() {
        XCTAssertLessThan(AppPaths.standard.socketPath.utf8.count, 104)
        #if os(macOS)   // the Mac app's location; the Linux server always passes its own data directory
        XCTAssertTrue(AppPaths.standard.socketPath.hasSuffix("Application Support/AgentMaster/agentmaster.sock"))
        #endif
    }
}
