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

    func testCodexForksThroughAnEarlierTurnOnlyWhenTheChildEndsThere() throws {
        let child = UUID().uuidString.lowercased()
        let cli = try install.executable("codex")
        for (last, works) in [("turn-2", true), ("turn-3", false)] {
            try """
            #!/bin/sh
            read -r init
            echo '{"id":1,"result":{}}'
            read -r ready
            read -r request
            printf '%s' "$request" > fork-request.json
            echo '{"id":2,"result":{"thread":{"id":"\(child)"}}}'
            read -r list
            echo '{"id":3,"result":{"data":[{"id":"\(last)","status":"completed","items":[]}]}}'
            """.write(toFile: cli, atomically: false, encoding: .utf8)
            func fork() throws -> SessionFork {
                try SessionFork.prepare(agentID: "codex", sourceID: parent, transcript: nil, directory: root.path,
                                        paths: try install.paths(), environment: ["AGENTMASTER_CODEX_PATH": cli],
                                        throughTurn: "turn-2")
            }
            if works { XCTAssertEqual(try fork().id, child) } else { XCTAssertThrowsError(try fork()) }
            let request = try Data(contentsOf: root.appendingPathComponent("fork-request.json"))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
            XCTAssertEqual((json["params"] as? [String: Any])?["lastTurnId"] as? String, "turn-2")
        }
    }

    func testCodexTurnsFollowPagesAndLeaveOutTheRunningTurn() throws {
        let cli = try install.executable("codex")
        try """
        #!/bin/sh
        read -r init
        echo '{"id":1,"result":{}}'
        read -r ready
        read -r first
        echo '{"id":2,"result":{"nextCursor":"next","data":[{"id":"a","status":"completed","items":[{"type":"userMessage","content":[{"type":"text","text":"Hi"},{"type":"image"}]},{"type":"agentMessage","text":"Hello"}]}]}}'
        read -r second
        case "$second" in *'"cursor":"next"'*) ;; *) exit 1 ;; esac
        echo '{"id":3,"result":{"nextCursor":null,"data":[{"id":"b","status":"interrupted","items":[]},{"id":"c","status":"inProgress","items":[]}]}}'
        """.write(toFile: cli, atomically: false, encoding: .utf8)
        XCTAssertEqual(try SessionFork.codexTurns(of: parent, directory: root.path, environment: ["AGENTMASTER_CODEX_PATH": cli]),
                       [ForkTurn(id: "a", prompt: "Hi", reply: "Hello"), ForkTurn(id: "b", prompt: "", reply: "")])
    }

    /// Screens as Codex 0.180 draws them.
    func testTheTurnOnAScrolledUpCodexScreenIsFound() {
        let turns = [ForkTurn(id: "1", prompt: "解释一下 Envoy\n要详细", reply: "Envoy 是一个**代理**。"),
                     ForkTurn(id: "2", prompt: "继续", reply: "第二部分讲路由。"),
                     ForkTurn(id: "3", prompt: "继续", reply: "第三部分讲集群。"),
                     ForkTurn(id: "4", prompt: "Write the summary of everything above", reply: "Done.")]
        let footer = ["                 ↓ Back to bottom · esc", "─────", "› Ask Codex to do anything", "─────"]
        func found(_ rows: [String], scrolled: Bool = true) -> String? {
            ForkScreen(codex: rows + (scrolled ? footer : Array(footer.dropFirst()))).flatMap { ForkTurn.onScreen($0, turns: turns) }?.id
        }
        XCTAssertEqual(found(["› 解释一下 Envoy", "", "• Envoy 是一个代理。", "", "", "› 继续"]), "1")
        XCTAssertEqual(found(["› 继续", "", "• 第三部分讲集群。", "", "", ""]), "3", "the reply tells equal prompts apart")
        XCTAssertEqual(found(["› 继续", "  Ran ls", "", "", "› Write the summary of", "  everything above"]), "3", "so does the next prompt")
        XCTAssertNil(found(["› 继续", "  Ran ls", "", ""]), "not guessed")
        XCTAssertEqual(found(["› 解释一下 Envoy", "› Write the summary of…", "", "", "", ""]), "4")
        XCTAssertNil(found(["› 解释一下 Envoy", "", "• Envoy 是一个代理。", ""], scrolled: false), "at the bottom the fork takes everything")
        XCTAssertNil(found(["› Something else", "", "", ""]))
    }

    /// Turn 2 was rewound and sent again, turn 3 ran two tools at once, then the conversation was compacted.
    func testClaudeForkThroughATurnKeepsItsToolsAndLeavesOutRewoundTurns() throws {
        func user(_ id: String, _ parent: String?, _ text: String, _ extra: String = "") -> String {
            #"{"type":"user","uuid":"\#(id)","parentUuid":\#(parent.map { "\"\($0)\"" } ?? "null")\#(extra),"message":{"role":"user","content":"\#(text)"}}"#
        }
        func reply(_ id: String, _ parent: String, _ block: String) -> String {
            #"{"type":"assistant","uuid":"\#(id)","parentUuid":"\#(parent)","message":{"role":"assistant","content":[\#(block)]}}"#
        }
        func result(_ id: String, _ parent: String) -> String {
            #"{"type":"user","uuid":"\#(id)","parentUuid":"\#(parent)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(parent)","content":"out"}]}}"#
        }
        let lines = [
            #"{"type":"mode","mode":"normal"}"#,
            user("p1", nil, "one"), reply("a1", "p1", #"{"type":"text","text":"first"}"#),
            #"{"type":"last-prompt","leafUuid":"a1"}"#,
            user("p2x", "a1", "abandoned"), reply("a2x", "p2x", #"{"type":"text","text":"gone"}"#),
            #"{"type":"last-prompt","leafUuid":"a2x"}"#,
            user("p2", "a1", "two"), reply("a2", "p2", #"{"type":"text","text":"second"}"#),
            user("n", "a2", "<task-notification>done</task-notification>"), reply("a2b", "n", #"{"type":"text","text":"noted"}"#),
            user("p3", "a2b", "<command-message>go</command-message>\\n<command-name>/go</command-name>\\n<command-args>fast</command-args>"),
            reply("t1", "p3", #"{"type":"tool_use","id":"t1"}"#), reply("t2", "t1", #"{"type":"tool_use","id":"t2"}"#),
            result("r1", "t1"), result("r2", "t2"), reply("a3", "r2", #"{"type":"text","text":"third"}"#),
            #"{"type":"system","subtype":"compact_boundary","uuid":"c","parentUuid":null,"logicalParentUuid":"a3"}"#,
            user("s", "c", "Summary of it all", #","isCompactSummary":true"#),
            user("p4", "s", "four"), reply("a4", "p4", #"{"type":"text","text":"fourth"}"#),
        ]
        let paths = try install.paths()
        let original = root.appendingPathComponent("\(parent).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: original)
        let turns = SessionFork.claudeTurns(transcript: original.path)
        XCTAssertEqual(turns, [ForkTurn(id: "p1", prompt: "one", reply: "first"), ForkTurn(id: "p2", prompt: "two", reply: "noted"),
                               ForkTurn(id: "p3", prompt: "/go fast", reply: "third"), ForkTurn(id: "p4", prompt: "four", reply: "fourth")])
        func kept(_ turn: String) throws -> [Int] {
            let fork = try SessionFork.prepare(agentID: "claude", sourceID: parent, transcript: original.path, directory: root.path,
                                               paths: paths, environment: env, throughTurn: turn)
            let copy = try SessionFork.snapshot(paths: paths, child: fork.id, seed: XCTUnwrap(fork.seed))
            return try String(contentsOf: copy, encoding: .utf8).split(separator: "\n").map { try XCTUnwrap(lines.firstIndex(of: String($0))) }
        }
        XCTAssertEqual(try kept("p1"), [0, 1, 2, 3])
        XCTAssertEqual(try kept("p2"), [0, 1, 2, 3, 7, 8, 9, 10], "without the rewound turn")
        XCTAssertEqual(try kept("p3"), [0, 1, 2, 3] + Array(7...16), "with both tool results, before the compaction")
        XCTAssertEqual(try kept("p4"), [0, 1, 2, 3] + Array(7..<lines.count))
        XCTAssertThrowsError(try kept("p2x"))
    }

    /// Rewind → "Summarize up to here" on turn 2 keeps turns 2 and 3 as they are, below the summary of turn 1.
    func testClaudeTurnsKeptByAPartialCompactionStayInTheConversation() throws {
        let lines = [
            #"{"type":"user","uuid":"p1","parentUuid":null,"message":{"content":"one"}}"#,
            #"{"type":"user","uuid":"p2","parentUuid":"p1","message":{"content":"two"}}"#,
            #"{"type":"user","uuid":"p3","parentUuid":"p2","message":{"content":"three"}}"#,
            #"{"type":"system","uuid":"c","parentUuid":null,"logicalParentUuid":"p1","compactMetadata":{"preservedMessages":{"uuids":["p2","p3","later"]}}}"#,
            #"{"type":"user","uuid":"s","parentUuid":"c","isCompactSummary":true,"message":{"content":"Summary"}}"#,
            #"{"type":"attachment","uuid":"later","parentUuid":"p3"}"#,
            #"{"type":"user","uuid":"p4","parentUuid":"s","message":{"content":"four"}}"#,
        ]
        let history = ClaudeHistory(Data(lines.joined(separator: "\n").utf8))
        XCTAssertEqual(history.turns.map(\.id), ["p1", "p2", "p3", "p4"])
        XCTAssertEqual(history.through("p2").map { String(decoding: $0, as: UTF8.self) }, lines[...1].joined(separator: "\n") + "\n")
        XCTAssertEqual(history.through("p4").map { String(decoding: $0, as: UTF8.self) }, lines.joined(separator: "\n") + "\n")
    }

    func testClaudeForkKeepsACompactionInTheMiddleOfATurn() {
        let lines = [
            #"{"type":"user","uuid":"p1","parentUuid":null,"message":{"content":"one"}}"#,
            #"{"type":"assistant","uuid":"a1","parentUuid":"p1","message":{"content":[{"type":"text","text":"working"}]}}"#,
            #"{"type":"system","subtype":"compact_boundary","uuid":"c","parentUuid":null,"logicalParentUuid":"a1"}"#,
            #"{"type":"user","uuid":"s","parentUuid":"c","isCompactSummary":true,"message":{"content":"Summary"}}"#,
            #"{"type":"assistant","uuid":"a2","parentUuid":"s","message":{"content":[{"type":"text","text":"done"}]}}"#,
            #"{"type":"user","uuid":"p2","parentUuid":"a2","message":{"content":"two"}}"#,
        ]
        let history = ClaudeHistory(Data(lines.joined(separator: "\n").utf8))
        XCTAssertEqual(history.turns.map(\.reply), ["done", ""])
        XCTAssertEqual(history.through("p1").map { String(decoding: $0, as: UTF8.self) }, lines[...4].joined(separator: "\n") + "\n")
    }

    func testTheTurnInScrolledBackClaudeHistoryIsFound() {
        let turns = [ForkTurn(id: "1", prompt: "first", reply: "One."), ForkTurn(id: "2", prompt: "second", reply: "Two.")]
        let rows = ["❯ first", "", "⏺ One.", "", "❯ second", "", "⏺ Ran a long tool", "", "", "⏺ Two."]
        XCTAssertEqual(ForkTurn.onScreen(ForkScreen(rows: rows, middle: 8), turns: turns)?.id, "2", "its prompt can be above the screen")
        XCTAssertEqual(ForkTurn.onScreen(ForkScreen(rows: rows, middle: 3), turns: turns)?.id, "1")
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
