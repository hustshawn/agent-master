import XCTest
@testable import AgentMasterCore

final class SessionStateTests: XCTestCase {
    private let bash = ToolCall(id: "t1", name: "Bash", kind: .shell(command: "echo hi", description: nil))
    private let t0 = Date(timeIntervalSince1970: 1000)

    func testTurnLifecycle() {
        var state = SessionState()
        XCTAssertEqual(state.status, .starting)
        state.apply(.sessionStarted(agentSessionId: "s1", cwd: "/p", transcriptPath: "/t.jsonl"))
        XCTAssertEqual(state.status, .idle)
        XCTAssertEqual(state.agentSessionId, "s1")
        XCTAssertEqual(state.transcriptPath, "/t.jsonl")
        state.apply(.promptSubmitted(text: "hi"))
        XCTAssertEqual(state.status, .running)
        state.apply(.toolStarted(bash))
        XCTAssertEqual(state.runningTools, [bash])
        XCTAssertEqual(state.lastTool, bash)
        state.apply(.toolFinished(toolUseId: "t1", outcome: .success, durationMs: 5))
        XCTAssertEqual(state.runningTools, [])
        state.apply(.turnFinished(lastMessage: "done"))
        XCTAssertEqual(state.status, .idle)
        XCTAssertEqual(state.lastMessage, "done")
    }

    func testTurnFinishedClearsToolsThatNeverFinished() {
        var state = SessionState()
        state.apply(.toolStarted(bash))
        state.apply(.turnFinished(lastMessage: nil))
        XCTAssertEqual(state.runningTools, [])
        state.apply(.turnFinished(lastMessage: nil))
        XCTAssertEqual(state.status, .idle)
    }

    func testAttentionIsSetAndClearedByProgress() {
        var state = SessionState()
        state.apply(.toolStarted(bash))
        state.apply(.needsAttention(message: "Permission needed: $ echo hi"))
        XCTAssertEqual(state.status, .needsAttention)
        XCTAssertEqual(state.attentionMessage, "Permission needed: $ echo hi")
        state.apply(.toolFinished(toolUseId: "t1", outcome: .success, durationMs: nil))
        XCTAssertEqual(state.status, .running)
        XCTAssertNil(state.attentionMessage)
        state.apply(.needsAttention(message: "again"))
        state.apply(.promptSubmitted(text: "go"))
        XCTAssertEqual(state.status, .running)
        XCTAssertNil(state.attentionMessage)
    }

    func testFileChangesMergePerPathInFirstSeenOrder() {
        var state = SessionState()
        let hunkA = DiffHunk(oldStart: 1, oldLines: 1, newStart: 1, newLines: 1, lines: [DiffLine(kind: .added, text: "a")])
        let hunkB = DiffHunk(oldStart: 5, oldLines: 1, newStart: 5, newLines: 0, lines: [DiffLine(kind: .removed, text: "b")])
        state.apply(.fileChanged(FileChange(path: "/p/x", hunks: [hunkA])))
        state.apply(.fileChanged(FileChange(path: "/p/y", hunks: [hunkA])))
        state.apply(.fileChanged(FileChange(path: "/p/x", hunks: [hunkB])))
        XCTAssertEqual(state.changes.map(\.path), ["/p/x", "/p/y"])
        XCTAssertEqual(state.changes[0].hunks, [hunkA, hunkB])
    }

    func testSubagentLifecycleInAnyOrder() {
        var state = SessionState()
        state.apply(.subagentStarted(agentId: "a1", agentType: "general-purpose"), at: t0)
        state.apply(.subagentDescribed(agentId: "a1", description: "Review", agentType: nil), at: t0.addingTimeInterval(1))
        state.apply(.subagentFinished(agentId: "a1"), at: t0.addingTimeInterval(3))
        state.apply(.subagentFinished(agentId: "a1"), at: t0.addingTimeInterval(9))
        XCTAssertEqual(state.subagents, [SubagentInfo(id: "a1", type: "general-purpose", description: "Review",
                                                      startedAt: t0, finishedAt: t0.addingTimeInterval(3))])

        state.apply(.subagentDescribed(agentId: "a2", description: "Late", agentType: "Explore"), at: t0)
        state.apply(.subagentFinished(agentId: "a3"), at: t0)
        XCTAssertEqual(state.subagents[1], SubagentInfo(id: "a2", type: "Explore", description: "Late", startedAt: t0))
        XCTAssertEqual(state.subagents[2], SubagentInfo(id: "a3", type: "agent", startedAt: t0, finishedAt: t0))
    }

    func testNewClaudeSessionIdResetsPanelsButSameIdDoesNot() {
        var state = SessionState()
        state.apply(.sessionStarted(agentSessionId: "s1", cwd: "/p", transcriptPath: nil))
        state.apply(.todosChanged([TodoItem(id: "1", subject: "x", status: .pending)]))
        state.apply(.sessionStarted(agentSessionId: "s1", cwd: "/p", transcriptPath: nil))
        XCTAssertEqual(state.todos.count, 1)
        state.apply(.subagentStarted(agentId: "a", agentType: "t"))
        state.apply(.fileChanged(FileChange(path: "f", hunks: [])))
        state.apply(.sessionStarted(agentSessionId: "s2", cwd: "/p", transcriptPath: nil))
        XCTAssertEqual(state.todos, [])
        XCTAssertEqual(state.subagents, [])
        XCTAssertEqual(state.changes, [])
        XCTAssertEqual(state.agentSessionId, "s2")
        XCTAssertEqual(state.status, .idle)
    }

    func testProcessExitKeepsItsCodeEvenAfterSessionEnd() {
        var state = SessionState()
        state.apply(.sessionStarted(agentSessionId: "s1", cwd: "/p", transcriptPath: nil))
        state.apply(.sessionEnded(reason: "prompt_input_exit"))
        state.apply(.processExited(code: 0))
        XCTAssertEqual(state.status, .ended)
        XCTAssertEqual(state.endReason, "prompt_input_exit")
        XCTAssertEqual(state.exitCode, 0)

        var crashed = SessionState()
        crashed.apply(.toolStarted(bash))
        crashed.apply(.processExited(code: 1))
        XCTAssertEqual(crashed.status, .ended)
        XCTAssertEqual(crashed.endReason, "process_exit")
        XCTAssertEqual(crashed.exitCode, 1)
        XCTAssertEqual(crashed.runningTools, [])
        crashed.apply(.sessionStarted(agentSessionId: "s2", cwd: "/p", transcriptPath: nil))
        XCTAssertNil(crashed.exitCode)
    }

    func testEndedIsStickyUntilSessionStarts() {
        var state = SessionState()
        state.apply(.toolStarted(bash))
        state.apply(.sessionEnded(reason: "prompt_input_exit"))
        XCTAssertEqual(state.status, .ended)
        XCTAssertEqual(state.endReason, "prompt_input_exit")
        XCTAssertEqual(state.runningTools, [])
        state.apply(.turnFinished(lastMessage: nil))
        state.apply(.needsAttention(message: "x"))
        XCTAssertEqual(state.status, .ended)
        state.apply(.sessionStarted(agentSessionId: "s9", cwd: "/p", transcriptPath: nil))
        XCTAssertEqual(state.status, .idle)
        XCTAssertNil(state.endReason)
    }

    func testUsageAndPermissionMode() {
        var state = SessionState()
        let usage = Usage(modelName: "Haiku 4.5", contextUsedPercent: 12, inputTokens: 1, outputTokens: 2, costUSD: 0.5)
        state.apply(.usageUpdated(usage))
        state.apply(.permissionModeChanged("plan"))
        XCTAssertEqual(state.usage, usage)
        XCTAssertEqual(state.permissionMode, "plan")
    }

    func testOnlyPromptsAttentionAndFinishedTurnsMoveLastActivity() {
        var state = SessionState()
        let usage = Usage(modelName: "Haiku 4.5", contextUsedPercent: 12, inputTokens: 1, outputTokens: 2, costUSD: 0.5)
        state.apply(.sessionStarted(agentSessionId: "s1", cwd: "/p", transcriptPath: nil), at: t0)
        state.apply(.permissionModeChanged("plan"), at: t0)
        state.apply(.usageUpdated(usage), at: t0)
        XCTAssertNil(state.lastActivityAt, "a resumed session reports these on launch without anyone doing anything")
        state.apply(.promptSubmitted(text: "hi"), at: t0.addingTimeInterval(1))
        XCTAssertEqual(state.lastActivityAt, t0.addingTimeInterval(1))
        state.apply(.toolStarted(bash), at: t0.addingTimeInterval(2))
        state.apply(.toolFinished(toolUseId: "t1", outcome: .success, durationMs: 5), at: t0.addingTimeInterval(3))
        XCTAssertEqual(state.lastActivityAt, t0.addingTimeInterval(1), "tool calls do not count")
        state.apply(.needsAttention(message: "x"), at: t0.addingTimeInterval(4))
        XCTAssertEqual(state.lastActivityAt, t0.addingTimeInterval(4))
        state.apply(.turnFinished(lastMessage: nil), at: t0.addingTimeInterval(5))
        XCTAssertEqual(state.lastActivityAt, t0.addingTimeInterval(5))
        state.apply(.sessionStarted(agentSessionId: "s2", cwd: "/p", transcriptPath: nil), at: t0.addingTimeInterval(6))
        XCTAssertEqual(state.lastActivityAt, t0.addingTimeInterval(5), "a new conversation keeps it")
    }

    func testInputReadyOnlyMovesAStartingSessionToIdle() {
        var state = SessionState()
        state.apply(.inputReady)
        XCTAssertEqual(state.status, .idle)
        state.apply(.promptSubmitted(text: "hi"))
        state.apply(.inputReady)
        XCTAssertEqual(state.status, .running, "a late one changes nothing")
        XCTAssertNil(state.agentSessionId)
    }

    func testOnlyWorkingSessionsNeedCloseConfirmation() {
        XCTAssertTrue(SessionStatus.running.needsCloseConfirmation)
        XCTAssertTrue(SessionStatus.needsAttention.needsCloseConfirmation)
        XCTAssertFalse(SessionStatus.starting.needsCloseConfirmation)
        XCTAssertFalse(SessionStatus.idle.needsCloseConfirmation)
        XCTAssertFalse(SessionStatus.ended.needsCloseConfirmation)
    }

    func testFirstPromptSkipsBlankAndSlashCommandsAndKeepsTheFirst() {
        var state = SessionState()
        state.apply(.promptSubmitted(text: "   "))
        state.apply(.promptSubmitted(text: "/model"))
        XCTAssertNil(state.firstPrompt)
        XCTAssertNil(state.firstPromptText)
        state.apply(.promptSubmitted(text: "\n  fix the bug\nin add()"))
        XCTAssertEqual(state.firstPrompt, "fix the bug")
        XCTAssertEqual(state.firstPromptText, "fix the bug\nin add()", "the whole prompt, for the AI title")
        state.apply(.promptSubmitted(text: "second prompt"))
        XCTAssertEqual(state.firstPrompt, "fix the bug")
        XCTAssertEqual(state.firstPromptText, "fix the bug\nin add()")
    }

    func testTheWholeFirstPromptIsCutToItsLimit() {
        var state = SessionState()
        state.apply(.promptSubmitted(text: String(repeating: "a", count: SessionState.promptTextLimit + 10)))
        XCTAssertEqual(state.firstPromptText?.count, SessionState.promptTextLimit)
    }

    func testFirstPromptResetsOnANewConversationOnly() {
        var state = SessionState()
        state.apply(.sessionStarted(agentSessionId: "a", cwd: "/p", transcriptPath: nil))
        state.apply(.promptSubmitted(text: "hello"))
        state.apply(.sessionStarted(agentSessionId: "a", cwd: "/p", transcriptPath: nil))
        XCTAssertEqual(state.firstPrompt, "hello")
        state.apply(.sessionStarted(agentSessionId: "b", cwd: "/p", transcriptPath: nil))
        XCTAssertNil(state.firstPrompt)
        XCTAssertNil(state.firstPromptText)
    }
}
