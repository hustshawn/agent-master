import XCTest
import AgentMasterCore
@testable import AgentMasterBridge

final class SessionBoardTests: XCTestCase {
    private let install = FakeInstall()

    override func tearDown() {
        install.remove()
    }

    func testTheInputIsTheTaskAndTheEndOfTheConversation() {
        let entries: [TranscriptEntry] = [.user("fix the tests"), .assistant("On it"), .tool(name: "Bash", input: "swift test"),
                                          .toolResult("ok"), .assistant("Fixed; merge?")]
        XCTAssertEqual(SessionBoard.input(prompt: "fix the tests", entries: entries),
                       "TASK: fix the tests\n\nRECENT CONVERSATION:\n" + SessionSummary.conversation(entries))
        let long: [TranscriptEntry] = (0..<400).map { .assistant("message \($0) " + String(repeating: "x", count: 100)) }
        let input = SessionBoard.input(prompt: "p", entries: long)
        XCTAssertLessThanOrEqual(input.count, SessionBoard.conversationLimit + 100)
        XCTAssertTrue(input.hasSuffix(SessionSummary.conversation(long).suffix(200)), "the end of the conversation is kept")
    }

    func testTheAnswerIsParsedEvenWithTextAroundTheJSON() {
        let answer = """
            Here you go:
            ```json
            {"title": "清理 B 站旧稿件和测试资源", "status": "needs_you", "progress": "新稿件已改", "next": null,
             "asks": ["9 个旧稿件要不要改创作声明？", "  ", "手动删掉 2 个 ELB 测试资源"]}
            ```
            """
        XCTAssertEqual(SessionBoard.item(from: answer),
                       BoardItem(title: "清理 B 站旧稿件和测试资源", status: .needsYou, progress: "新稿件已改", next: nil,
                                 asks: ["9 个旧稿件要不要改创作声明？", "手动删掉 2 个 ELB 测试资源"]))
        XCTAssertEqual(SessionBoard.item(from: #"{"title": "Fix tests", "status": "done"}"#),
                       BoardItem(title: "Fix tests", status: .done, progress: nil, next: nil))
        XCTAssertNil(SessionBoard.item(from: "no json here"))
        XCTAssertNil(SessionBoard.item(from: #"{"title": "", "status": "doing"}"#))
        XCTAssertNil(SessionBoard.item(from: #"{"title": "x", "status": "unknown"}"#))
        let many = #"{"title": "t", "status": "needs_you", "asks": ["#
            + (0..<9).map { "\"q\($0)\"" }.joined(separator: ",") + "]}"
        XCTAssertEqual(SessionBoard.item(from: many)?.asks.count, SessionBoard.askLimit)
    }

    func testRunAsksHaikuWithNoToolsAndNoSavedSession() async throws {
        let claude = try install.executable("claude")
        let args = install.root.appendingPathComponent("args").path
        let input = install.root.appendingPathComponent("input").path
        try Data("""
            #!/bin/sh
            printf '%s\\n' "$@" > '\(args)'
            cat > '\(input)'
            echo '{"title": "Fix tests", "status": "doing", "progress": "2 of 3 fixed", "next": "Fix the last one"}'
            """.utf8).write(to: URL(fileURLWithPath: claude))
        let item = try await SessionBoard.run(prompt: "fix", entries: [.assistant("working")],
                                              environment: ["AGENTMASTER_CLAUDE_PATH": claude], directory: install.root)
        XCTAssertEqual(item, BoardItem(title: "Fix tests", status: .doing, progress: "2 of 3 fixed", next: "Fix the last one"))
        XCTAssertEqual(try String(contentsOfFile: args, encoding: .utf8),
                       ["-p", "--model", "haiku", "--no-session-persistence", "--tools", "", "--strict-mcp-config", "--system-prompt",
                        SessionBoard.instructions].map { $0 + "\n" }.joined())
        XCTAssertEqual(try String(contentsOfFile: input, encoding: .utf8),
                       SessionBoard.input(prompt: "fix", entries: [.assistant("working")]))
    }

    func testAnAnswerWithoutJSONFails() async throws {
        let claude = try install.executable("claude")
        try Data("#!/bin/sh\ncat > /dev/null\necho 'sorry'\n".utf8).write(to: URL(fileURLWithPath: claude))
        do {
            _ = try await SessionBoard.run(prompt: "p", entries: [], environment: ["AGENTMASTER_CLAUDE_PATH": claude],
                                           directory: install.root)
            XCTFail("no JSON is no board")
        } catch {}
    }
}
