import XCTest
import AgentMasterCore
@testable import AgentMasterBridge

final class CodexAgentTests: XCTestCase {
    private let install = FakeInstall()

    func testCodexSavedReplyLinksComeOnlyFromThisSessionsAssistantMessages() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let day = home.appendingPathComponent("sessions/2026/12/18")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        let file = day.appendingPathComponent("rollout-2026-12-18T11-00-00-\(id).jsonl")
        let rows = """
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"text":"[user](guess.md)"}]}}
        {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"text":"[打开报告](report.md)"}]}}
        {"type":"response_item","payload":{"type":"function_call_output","output":"[tool](output.md)"}}
        """
        try Data(rows.utf8).write(to: file)
        XCTAssertEqual(CodexAgent.savedReplies(id: id, transcript: nil, home: home), ["[打开报告](report.md)"])
        XCTAssertEqual(CodexAgent.savedReplies(id: id, transcript: file.path, home: home), ["[打开报告](report.md)"])
        XCTAssertTrue(CodexAgent.savedReplies(id: UUID().uuidString, transcript: nil, home: home).isEmpty)
    }

    override func tearDown() {
        install.remove()
    }

    private func args(_ values: [String: String], hookArguments: [String] = [], resumeId: String? = nil) -> [String] {
        CodexAgent().arguments(preferences: AgentPreferences(values: values), hookArguments: hookArguments, resumeId: resumeId)
    }

    // MARK: arguments

    func testFollowCodexPassesNothing() {
        XCTAssertEqual(args([:]), [])
        XCTAssertEqual(args(["model": "  "]), [])
    }

    func testModelIsPassedTrimmed() {
        XCTAssertEqual(args(["model": " gpt-5-codex "]), ["--model", "gpt-5-codex"])
    }

    func testEveryKnownSandboxAndApprovalIsPassed() {
        for mode in ["read-only", "workspace-write", "danger-full-access"] {
            XCTAssertEqual(args(["sandbox": mode]), ["--sandbox", mode], mode)
        }
        for policy in ["on-request", "never"] {
            XCTAssertEqual(args(["approval": policy]), ["--ask-for-approval", policy], policy)
        }
    }

    func testUnknownSandboxAndApprovalAreIgnored() {
        XCTAssertEqual(args(["sandbox": "yolo", "approval": "untrusted"]), [])
    }

    func testEffortIsPassedTrimmedAsAConfigOverride() {
        XCTAssertEqual(args(["effort": "high"]), ["-c", #"model_reasoning_effort="high""#])
        XCTAssertEqual(args(["effort": " none "]), ["-c", #"model_reasoning_effort="none""#], "a custom level is passed too")
        XCTAssertEqual(args(["effort": "  "]), [])
    }

    func testEveryKnownSpeedIsPassedAsAServiceTier() {
        for tier in ["default", "priority", "ultrafast"] {
            XCTAssertEqual(args(["serviceTier": tier]), ["-c", "service_tier=\"\(tier)\""], tier)
        }
        XCTAssertEqual(args(["serviceTier": "turbo"]), [], "an unknown tier follows Codex's config")
    }

    func testArgumentOrderIsFixed() {
        XCTAssertEqual(args(["approval": "never", "sandbox": "read-only", "model": "o3", "effort": "xhigh",
                             "serviceTier": "ultrafast"], hookArguments: ["H"], resumeId: "abc"),
                       ["resume", "abc", "--model", "o3", "-c", #"model_reasoning_effort="xhigh""#,
                        "-c", #"service_tier="ultrafast""#, "--sandbox", "read-only", "--ask-for-approval", "never", "H"])
    }

    // MARK: options

    func testOptionsDeclareModelEffortSpeedSandboxApprovalAndHooksInOrder() {
        let options = CodexAgent().options(environment: [:])
        XCTAssertEqual(options.map(\.id), [AgentOption.modelId, "effort", "serviceTier", "sandbox", "approval", "hooks"])
        XCTAssertEqual(options[0].kind, .choice([], allowsCustom: true))
        guard case let .choice(efforts, effortsCustom) = options[1].kind else { return XCTFail("effort is a choice") }
        XCTAssertEqual(efforts.map(\.value), ["low", "medium", "high", "xhigh", "max"])
        XCTAssertTrue(effortsCustom, "which levels exist depends on the model")
        guard case let .choice(tiers, tiersCustom) = options[2].kind else { return XCTFail("speed is a choice") }
        XCTAssertEqual(tiers.map(\.value), ["default", "priority", "ultrafast"])
        XCTAssertEqual(tiers.map(\.label), ["Standard", "Fast", "Ultrafast"])
        XCTAssertFalse(tiersCustom)
        guard case let .choice(modes, modesCustom) = options[3].kind else { return XCTFail("sandbox is a choice") }
        XCTAssertEqual(modes.map(\.value), ["read-only", "workspace-write", "danger-full-access"])
        XCTAssertFalse(modesCustom)
        guard case let .choice(policies, policiesCustom) = options[4].kind else { return XCTFail("approval is a choice") }
        XCTAssertEqual(policies.map(\.value), ["on-request", "never"])
        XCTAssertFalse(policiesCustom)
        XCTAssertEqual(options[5].kind, .toggle(default: true))
    }

    // MARK: models

    private let catalog = Data("""
        {"models": [
          {"slug": "global.openai.gpt-6.1-sol", "display_name": "GPT-6.1 Sol (Global)", "visibility": "list"},
          {"slug": "codex-auto-review", "display_name": "Auto review", "visibility": "hide"},
          {"slug": "us.openai.gpt-6-luna", "visibility": "list"}
        ]}
        """.utf8)

    func testModelChoicesAreTheModelsCodexsPickerLists() {
        XCTAssertEqual(CodexAgent.modelChoices(fromCatalog: catalog),
                       [AgentChoice(value: "global.openai.gpt-6.1-sol", label: "GPT-6.1 Sol (Global)", detail: "global.openai.gpt-6.1-sol"),
                        AgentChoice(value: "us.openai.gpt-6-luna")])
    }

    func testAnUnreadableOrEmptyCatalogGivesNoChoices() {
        XCTAssertNil(CodexAgent.modelChoices(fromCatalog: Data("not json".utf8)))
        XCTAssertNil(CodexAgent.modelChoices(fromCatalog: Data(#"{"models": []}"#.utf8)))
        XCTAssertNil(CodexAgent.modelChoices(fromCatalog: Data(#"{"models": [{"slug": "x", "visibility": "hide"}]}"#.utf8)))
    }

    func testModelChoicesComeFromCodexDebugModels() throws {
        let codex = try install.executable("codex")
        try Data("""
            #!/bin/sh
            [ "$1 $2" = "debug models" ] || exit 1
            cat <<'JSON'
            \(String(decoding: catalog, as: UTF8.self))
            JSON
            """.utf8).write(to: URL(fileURLWithPath: codex))
        XCTAssertEqual(CodexAgent().modelChoices(environment: ["AGENTMASTER_CODEX_PATH": codex])?.map(\.value),
                       ["global.openai.gpt-6.1-sol", "us.openai.gpt-6-luna"])
    }

    func testAFailingCodexGivesNoChoices() throws {
        let codex = try install.executable("codex")
        try Data("#!/bin/sh\necho '{\"models\": [{\"slug\": \"x\", \"visibility\": \"list\"}]}'\nexit 1\n".utf8)
            .write(to: URL(fileURLWithPath: codex))
        XCTAssertNil(CodexAgent().modelChoices(environment: ["AGENTMASTER_CODEX_PATH": codex]))
    }

    // MARK: hooks and resume

    func testHooksAreInjectedForEveryEventWithTheTrustBypass() {
        let args = CodexAgent.hookArguments(command: "'/A M/hook' hook")
        XCTAssertEqual(args.first, "--dangerously-bypass-hook-trust")
        let flags = stride(from: 1, to: args.count, by: 2).map { args[$0] }
        let configs = stride(from: 1, to: args.count, by: 2).map { args[$0 + 1] }
        XCTAssertEqual(Set(flags), ["-c"])
        XCTAssertEqual(configs.count, 9)
        XCTAssertFalse(configs.contains { $0.hasPrefix("hooks.PostToolUseFailure=") || $0.hasPrefix("hooks.Notification=") })
        XCTAssertTrue(configs.contains(#"hooks.SessionStart=[{hooks=[{type="command",command="'/A M/hook' hook"}]}]"#))
        XCTAssertTrue(configs.contains(
            #"hooks.PermissionRequest=[{matcher="*",hooks=[{type="command",command="'/A M/hook' hook",timeout=600}]}]"#))
        XCTAssertTrue(configs.contains(#"hooks.PostToolUse=[{matcher="*",hooks=[{type="command",command="'/A M/hook' hook"}]}]"#))
    }

    func testHooksFollowTheToggle() {
        XCTAssertTrue(CodexAgent().hooksEnabled(preferences: AgentPreferences()))
        XCTAssertFalse(CodexAgent().hooksEnabled(preferences: AgentPreferences(values: ["hooks": "false"])))
    }

    func testTomlStringEscapesQuotesAndBackslashes() {
        XCTAssertEqual(CodexAgent.tomlString(#"a "b" \c"#), #""a \"b\" \\c""#)
    }

    func testResumeIdNeedsTheTranscript() throws {
        var state = SessionState()
        state.agentSessionId = "abc"
        XCTAssertNil(CodexAgent().resumeId(from: state))
        state.transcriptPath = install.root.appendingPathComponent("gone.jsonl").path
        XCTAssertNil(CodexAgent().resumeId(from: state))
        state.transcriptPath = try install.executable("rollout.jsonl")
        XCTAssertEqual(CodexAgent().resumeId(from: state), "abc")
    }

    // MARK: launch

    func testLaunchWithoutHooksUsesTheLocatedCodexAndCleansTheEnvironment() throws {
        let codex = try install.executable("codex")
        let launch = try CodexAgent().launch(AgentLaunchRequest(
            sessionId: "S1", preferences: AgentPreferences(values: ["sandbox": "read-only", "hooks": "false"]),
            environment: ["PATH": "/usr/bin", "CLAUDECODE": "1", "AGENTMASTER_CODEX_PATH": codex],
            paths: try install.paths(withHook: false), resumeId: "abc"))
        XCTAssertEqual(launch.executable, codex)
        XCTAssertEqual(launch.args, ["resume", "abc", "--sandbox", "read-only"])
        XCTAssertEqual(launch.environment["AGENTMASTER_SESSION_ID"], "S1")
        XCTAssertEqual(launch.environment["PATH"], "/usr/bin")
        XCTAssertNil(launch.environment["CLAUDECODE"])
    }

    func testLaunchInjectsTheBundledHookHelper() throws {
        let paths = try install.paths()
        let launch = try CodexAgent().launch(AgentLaunchRequest(
            sessionId: "S1", preferences: AgentPreferences(),
            environment: ["AGENTMASTER_CODEX_PATH": try install.executable("codex")], paths: paths))
        let hook = try XCTUnwrap(paths.hookExecutable())
        XCTAssertEqual(launch.args, CodexAgent.hookArguments(command: "'\(hook)' hook"))
    }

    // MARK: dialect

    func testApplyPatchInPreToolUseBecomesAFileChange() {
        let patch = "apply_patch <<'PATCH'\n*** Begin Patch\n*** Add File: n.txt\n+hi\n*** End Patch\nPATCH"
        let pre: JSONValue = ["hook_event_name": "PreToolUse", "tool_name": "Bash", "cwd": "/p",
                              "tool_input": ["command": .string(patch)]]
        XCTAssertEqual(CodexHookDialect().fileChanges(in: pre).map(\.path), ["/p/n.txt"])
        let otherBash: JSONValue = ["hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": ["command": "ls"]]
        XCTAssertEqual(CodexHookDialect().fileChanges(in: otherBash), [])
        let post: JSONValue = ["hook_event_name": "PostToolUse", "tool_name": "Bash", "cwd": "/p",
                               "tool_input": ["command": .string(patch)]]
        XCTAssertEqual(CodexHookDialect().fileChanges(in: post), [], "only the PreToolUse carries it")
    }

    /// Recorded from codex-cli 0.158: `apply_patch` is its own tool, with the bare patch and a PostToolUse.
    func testTheApplyPatchToolIsReadOnceItApplied() {
        let patch = "*** Begin Patch\n*** Update File: /p/app.py\n@@\n def add(a, b):\n-    return a - b\n+    return a + b\n*** End Patch\n"
        let input: JSONValue = ["command": .string(patch)]
        let pre: JSONValue = ["hook_event_name": "PreToolUse", "tool_name": "apply_patch", "cwd": "/p", "tool_input": input]
        let post: JSONValue = ["hook_event_name": "PostToolUse", "tool_name": "apply_patch", "cwd": "/p", "tool_input": input,
                               "tool_response": "Exit code: 0\nWall time: 0 seconds\nOutput:\nSuccess. Updated the following files:\nM /p/app.py\n"]
        XCTAssertEqual(CodexHookDialect().fileChanges(in: pre), [], "not before it applied")
        XCTAssertEqual(CodexHookDialect().fileChanges(in: post), [FileChange(path: "/p/app.py", hunks: [
            DiffHunk(oldStart: 0, oldLines: 2, newStart: 0, newLines: 2, lines: [
                DiffLine(kind: .context, text: "def add(a, b):"),
                DiffLine(kind: .removed, text: "    return a - b"),
                DiffLine(kind: .added, text: "    return a + b"),
            ]),
        ])])
    }
}
