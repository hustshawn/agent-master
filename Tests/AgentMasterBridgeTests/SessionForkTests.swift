import Foundation
import XCTest
import AgentMasterCore
@testable import AgentMasterBridge

final class SessionForkTests: XCTestCase {
    private let install = FakeInstall()
    private var root: URL { install.root }
    private let parent = UUID().uuidString.lowercased()
    private let env = ["PATH": "/usr/bin:/bin"]

    override func tearDown() { install.remove() }

    func testClaudeForkKeepsAPointInTimeSnapshotUntilTheChildHasHistory() throws {
        let paths = try install.paths()
        let original = root.appendingPathComponent("\(parent).jsonl")
        try Data("shared".utf8).write(to: original)
        let fork = try SessionFork.prepare(agentID: "claude", sourceID: parent, transcript: original.path,
                                           directory: root.path, paths: paths, environment: env)
        XCTAssertNotEqual(fork.id, parent)
        let seed = try XCTUnwrap(fork.seed)
        let source = try SessionFork.snapshot(paths: paths, child: fork.id, seed: seed)
        try Data("later".utf8).write(to: original)
        XCTAssertEqual(try Data(contentsOf: source), Data("shared".utf8))
        paths.removeAllSessionDirectories()
        let launch = try ClaudeCodeAgent().launch(AgentLaunchRequest(
            sessionId: "app-child", preferences: AgentPreferences(),
            environment: ["AGENTMASTER_CLAUDE_PATH": try install.executable("claude")],
            paths: paths, resumeId: fork.id, forkSeed: seed, forkName: "Case prep · 复习"))
        XCTAssertTrue(launch.args.suffix(7).elementsEqual(["--resume", source.path, "--fork-session", "--session-id", fork.id,
                                                         "--name", "Case prep · 复习"]))
        XCTAssertFalse(launch.args.contains(parent))
        XCTAssertEqual(launch.environment["AGENTMASTER_SESSION_ID"], "app-child")
        SessionFork.discardSnapshot(paths: paths, child: fork.id, seed: seed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    func testCodexRequestsAnIndependentThreadAndLaunchesItByID() throws {
        let paths = try install.paths()
        let child = UUID().uuidString.lowercased()
        let name = "Concept Clarify · 客户演示 \"第二版\""
        let cli = try install.executable("codex")
        try """
        #!/bin/sh
        test "$1" = app-server || exit 1
        read -r init
        echo '{"id":1,"result":{}}'
        read -r ready
        read -r request
        printf '%s' "$request" > fork-request.json
        echo '{"method":"thread/started","params":{}}'
        echo '{"id":2,"result":{"thread":{"id":"\(child)","forkedFromId":"\(parent)"}}}'
        read -r rename
        printf '%s' "$rename" > name-request.json
        echo '{"id":3,"result":{}}'
        """.write(toFile: cli, atomically: false, encoding: .utf8)
        let environment = ["AGENTMASTER_CODEX_PATH": cli]
        let fork = try SessionFork.prepare(agentID: "codex", sourceID: parent, transcript: nil,
                                           directory: root.path, paths: paths, environment: environment, name: name)
        XCTAssertEqual(fork.id, child)
        XCTAssertFalse(fork.nameSyncFailed)
        let rename = try Data(contentsOf: root.appendingPathComponent("name-request.json"))
        let update = try XCTUnwrap(JSONSerialization.jsonObject(with: rename) as? [String: Any])
        XCTAssertEqual(update["method"] as? String, "thread/name/set")
        XCTAssertEqual(update["params"] as? [String: String], ["threadId": child, "name": name])
        let request = try Data(contentsOf: root.appendingPathComponent("fork-request.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
        XCTAssertEqual(json["method"] as? String, "thread/fork")
        XCTAssertEqual((json["params"] as? [String: Any])?["cwd"] as? String, root.path)
        XCTAssertEqual((json["params"] as? [String: Any])?["threadId"] as? String, parent)
        let launch = try CodexAgent().launch(AgentLaunchRequest(sessionId: "B", preferences: AgentPreferences(),
                                                                 environment: environment, paths: paths, resumeId: fork.id))
        XCTAssertEqual(Array(launch.args.prefix(2)), ["resume", child])
        XCTAssertFalse(launch.args.contains(parent))
    }

    func testCodexKeepsTheChildIfTheCLIRejectsItsName() throws {
        let child = UUID().uuidString.lowercased()
        let cli = try install.executable("codex")
        try """
        #!/bin/sh
        read -r init
        echo '{"id":1,"result":{}}'
        read -r ready
        read -r request
        echo '{"id":2,"result":{"thread":{"id":"\(child)"}}}'
        read -r rename
        echo '{"id":3,"error":{"message":"Unknown method"}}'
        """.write(toFile: cli, atomically: false, encoding: .utf8)
        let fork = try SessionFork.prepare(agentID: "codex", sourceID: parent, transcript: nil,
                                           directory: root.path, paths: try install.paths(),
                                           environment: ["AGENTMASTER_CODEX_PATH": cli], name: "New branch")
        XCTAssertEqual(fork.id, child)
        XCTAssertTrue(fork.nameSyncFailed)
    }

    func testUnsupportedAgentsAndInvalidIDsCannotFork() throws {
        let paths = try install.paths()
        for (id, source) in [("kiro", parent), ("claude", ""), ("codex", "--last")] {
            XCTAssertThrowsError(try SessionFork.prepare(agentID: id, sourceID: source, transcript: nil,
                directory: root.path, paths: paths, environment: env))
        }
    }

    func testCodexNeverResumesTheParentWhenForkFails() throws {
        let paths = try install.paths()
        let cli = try install.executable("codex")
        for reply in [#"{"error":{"message":"Source unavailable"}}"#,
                      #"{"result":{"thread":{"id":"\#(parent)"}}}"#] {
            let message = #"{"id":2,"# + reply.dropFirst()
            try """
            #!/bin/sh
            read -r init
            echo '{"id":1,"result":{}}'
            read -r ready
            read -r request
            echo '\(message)'
            """.write(toFile: cli, atomically: false, encoding: .utf8)
            XCTAssertThrowsError(try SessionFork.prepare(agentID: "codex", sourceID: parent, transcript: nil,
                directory: root.path, paths: paths, environment: ["AGENTMASTER_CODEX_PATH": cli])) { error in
                if case SessionFork.Failure.codex = error { return }
                XCTFail("Expected a Codex fork error, got \(error)")
            }
        }
    }

    func testForkInOrdinaryDirectoryKeepsFilesAndUsesNoGit() throws {
        let paths = try install.paths()
        let directory = root.appendingPathComponent("Ordinary folder")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("notes.md")
        try Data("current edits".utf8).write(to: file)
        let source = root.appendingPathComponent("\(parent).jsonl")
        try Data("history".utf8).write(to: source)
        let fork = try SessionFork.prepare(agentID: "claude", sourceID: parent, transcript: source.path,
                                          directory: directory.path, paths: paths, environment: [:])
        XCTAssertNotEqual(fork.id, parent)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["notes.md"])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "current edits")
    }

    func testOldTabsKeepTheirOriginalDirectoryAndBlankTabsKeepTheirOrigin() throws {
        let taskID = UUID()
        let old = """
        {"agentId":"claude","projectPath":"/tmp/old-folder","createdAt":0,"resumeId":"prior","selected":true,
         "tab":{"taskID":"\(taskID.uuidString)","hidden":false,"current":true,"worktree":true}}
        """
        let restored = try JSONDecoder().decode(OpenSessionRecord.self, from: Data(old.utf8))
        XCTAssertEqual(restored.tab?.taskID, taskID)
        XCTAssertEqual(restored.projectPath, "/tmp/old-folder")
        XCTAssertNil(restored.tab?.startedBlank)
        let fresh = SessionTab(taskID: taskID, startedBlank: true)
        XCTAssertNil(fresh.seed)
        XCTAssertEqual(try JSONDecoder().decode(SessionTab.self, from: JSONEncoder().encode(fresh)), fresh)
    }

    func testTaskMembershipAndHiddenBranchesSurviveAnOldJournalUpgrade() throws {
        let legacy = OpenSessionRecord(agentId: "claude", projectPath: "/tmp", createdAt: .now, resumeId: parent, selected: true)
        let data = try JSONEncoder().encode(legacy)
        XCTAssertNil(try JSONDecoder().decode(OpenSessionRecord.self, from: data).tab)
        let tab = SessionTab(taskID: UUID(), hidden: true, current: false, seed: UUID())
        let snapshot = OpenSessionSnapshot(agentId: "claude", projectPath: "/tmp", createdAt: .now, state: SessionState(),
                                             selected: false, fallbackResumeId: parent, title: "Other", tab: tab)
        let records = RestorePlan.records(from: [snapshot], agents: AgentRegistry.all)
        let journal = OpenSessionJournal(fileURL: root.appendingPathComponent("journal.json"))
        journal.save([legacy] + records)
        XCTAssertEqual(journal.load().last?.tab, tab)
    }
}
