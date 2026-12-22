import Foundation
import AgentMasterCore

/// OpenAI Codex CLI, run as its interactive TUI. Its hooks take Claude-shaped payloads; they are injected
/// per session with `-c hooks.<Event>=…`, which Codex only runs with its hook-trust check bypassed.
public struct CodexAgent: AgentKind {
    public static let modelOption = AgentOption.modelId
    public static let effortOption = "effort"
    public static let serviceTierOption = "serviceTier"
    public static let sandboxOption = "sandbox"
    public static let approvalOption = "approval"
    public static let hooksOption = "hooks"
    /// Only the Mac app has a native document pane alongside the CLI.
    public static let workspaceOption = AgentOption(
        id: "disableTUIWorkspace", title: "Disable TUI Workspace", kind: .toggle(default: true),
        note: "Use AgentMaster’s preview without Codex’s own side panels. Codex runs without its shared background server while this is on.")

    public static func workspaceArguments(preferences: AgentPreferences) -> [String] {
        // A shared daemon with Workspace enabled would prompt to restart and change other clients.
        preferences.bool(workspaceOption.id, default: true) ? ["--no-daemon", "--disable", "tui_workspace"] : []
    }

    /// The values `codex --sandbox` accepts.
    public static let sandboxModes = ["read-only", "workspace-write", "danger-full-access"]
    /// The values `codex --ask-for-approval` accepts (0.154 rejects `untrusted` and `on-failure`).
    public static let approvalPolicies = ["on-request", "never"]
    /// Common `model_reasoning_effort` levels; which ones a model takes varies, and codex sends any value on as is.
    public static let efforts = ["low", "medium", "high", "xhigh", "max"]
    /// `service_tier` values: `default` is the standard speed, the others are the models' Fast and Ultrafast tiers.
    public static let serviceTiers = ["default", "priority", "ultrafast"]

    public let id = "codex"
    public let displayName = "Codex"
    public let executable = ExecutableSpec(name: "codex", overrideVariable: "AGENTMASTER_CODEX_PATH")
    public let glyph = AgentGlyphStyle.terminalPrompt
    public let shortcut: AgentShortcut? = AgentShortcut(key: "n", option: true)
    public var supportsResume: Bool { true }
    public var hookDialect: any HookDialect { CodexHookDialect() }
    /// The interactive TUI reports SessionStart only with the first message (codex 0.166).
    public var promptHints: [String] { ["Ask Codex to do anything", "? for shortcuts"] }

    public init() {}

    /// Its transcript's own names (codex 0.166): commands go through `exec_command`, edits through `apply_patch`,
    /// whose input is the bare patch.
    public func toolKind(name: String, input: JSONValue) -> ToolKind {
        switch name {
        case "exec_command":
            return .shell(command: Self.command(input["cmd"]), description: nil)
        case "apply_patch":
            for line in (input.stringValue ?? "").split(separator: "\n") {
                if line.hasPrefix("*** Update File: ") { return .edit(path: String(line.dropFirst(17))) }
                if line.hasPrefix("*** Add File: ") { return .write(path: String(line.dropFirst(14))) }
            }
            return .other(name: name)
        case "view_image":
            return .read(path: input["path"]?.stringValue ?? "")
        default:
            return ToolClassifier.kind(name: name, input: input)
        }
    }

    /// A command as a string, or as an argument list where `bash -lc <script>` is just the script.
    private static func command(_ value: JSONValue?) -> String {
        if let command = value?.stringValue { return command }
        let parts = value?.arrayValue?.compactMap(\.stringValue) ?? []
        if parts.count == 3, ["-c", "-lc"].contains(parts[1]) { return parts[2] }
        return parts.joined(separator: " ")
    }

    public func options(environment: [String: String]) -> [AgentOption] {
        [
            AgentOption(id: Self.modelOption, title: "Default model", kind: .choice([], allowsCustom: true)),
            AgentOption(id: Self.effortOption, title: "Default reasoning effort", kind: .choice(
                Self.efforts.map { AgentChoice(value: $0) }, allowsCustom: true),
                        note: "Levels depend on the model. Codex does not check them: one the model lacks fails every turn."),
            AgentOption(id: Self.serviceTierOption, title: "Default speed", kind: .choice(
                Self.serviceTiers.map { AgentChoice(value: $0, label: Self.labels[$0]) }, allowsCustom: false),
                        note: "Tiers depend on the model. Codex leaves out one the model lacks, with a warning."),
            AgentOption(id: Self.sandboxOption, title: "Default sandbox", kind: .choice(
                Self.sandboxModes.map { AgentChoice(value: $0, label: Self.labels[$0]) }, allowsCustom: false)),
            AgentOption(id: Self.approvalOption, title: "Default approval policy", kind: .choice(
                Self.approvalPolicies.map { AgentChoice(value: $0, label: Self.labels[$0]) }, allowsCustom: false)),
            // Codex runs only hooks the user has trusted in its own UI, and there is no way to trust one
            // from the command line, so AgentMaster's hooks need the bypass flag.
            AgentOption(id: Self.hooksOption, title: "Show session activity in panels", kind: .toggle(default: true),
                        note: "Bypasses Codex hook trust, so hooks from a project's own Codex config also run without asking."),
        ]
    }

    /// The models Codex's own picker offers for the configured provider, from `codex debug models`.
    public func modelChoices(environment: [String: String]) -> [AgentChoice]? {
        guard let binary = executable.locate(environment: environment),
              let output = CommandOutput.run(binary, arguments: ["debug", "models"], environment: environment, timeout: 10)
        else { return nil }
        return Self.modelChoices(fromCatalog: output)
    }

    /// The catalog's `visibility: list` models (codex 0.166): the display name, with the id as the detail.
    static func modelChoices(fromCatalog data: Data) -> [AgentChoice]? {
        let models = (try? JSONValue.parse(data))?["models"]?.arrayValue ?? []
        let choices = models.compactMap { model -> AgentChoice? in
            guard model["visibility"]?.stringValue == "list", let slug = model["slug"]?.stringValue else { return nil }
            guard let name = model["display_name"]?.stringValue else { return AgentChoice(value: slug) }
            return AgentChoice(value: slug, label: name, detail: slug)
        }
        return choices.isEmpty ? nil : choices
    }

    static let labels = [
        "read-only": "Read only", "workspace-write": "Workspace write", "danger-full-access": "Full access (no sandbox)",
        "on-request": "On request", "never": "Never ask",
        "default": "Standard", "priority": "Fast", "ultrafast": "Ultrafast",
    ]

    public func transcript(at path: String) -> [TranscriptEntry] {
        FileManager.default.contents(atPath: path).map(TranscriptParser.codex) ?? []
    }

    /// A resumed TUI can display links before its first SessionStart hook. Only read this
    /// conversation's recent replies, leaving tool output and user-supplied examples out.
    public static func savedReplies(id: String, transcript: String?, home: URL) -> [String] {
        guard UUID(uuidString: id) != nil else { return [] }
        let suffix = "-\(id.lowercased()).jsonl"
        let file: URL?
        if let transcript, transcript.hasSuffix(suffix) {
            file = URL(fileURLWithPath: transcript)
        } else {
            let files = FileManager.default.enumerator(at: home.appendingPathComponent("sessions"),
                                                        includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            file = files?.lazy.compactMap { $0 as? URL }.first { $0.lastPathComponent.hasSuffix(suffix) }
        }
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let limit = 4 * 1024 * 1024
        let data: Data
        do {
            let size = try handle.seekToEnd()
            try handle.seek(toOffset: size > limit ? size - UInt64(limit) : 0)
            data = try handle.read(upToCount: limit) ?? Data()
        } catch { return [] }
        return data.split(separator: 10).reversed().compactMap { row in
            guard row.contains(UInt8(ascii: "[")), row.range(of: Data("\"assistant\"".utf8)) != nil,
                  case .assistant(let text) = TranscriptParser.codex(row).first, text.contains("[") else { return nil }
            return text
        }
    }

    public func hooksEnabled(preferences: AgentPreferences) -> Bool {
        preferences.bool(Self.hooksOption, default: true)
    }

    /// Codex's PreToolUse takes only "deny" (ADR 0017): an "allow" without
    /// `updatedInput`, or "ask", counts as a failed hook and the call runs. So an allow is an empty answer,
    /// which leaves Codex's own approval in place, and a hand-back denies: nobody confirmed the call.
    public func policyHookOutput(_ reply: PolicyReply) -> String?? {
        switch reply {
        case .allow:
            return .some(nil)
        case .deny(let reason), .handBack(let reason):
            return ClaudeCodeAgent.encode(["hookEventName": "PreToolUse", "permissionDecision": "deny",
                                           "permissionDecisionReason": .string(reason)])
        }
    }

    public func hookArguments(for plan: HookPlan) throws -> [String] {
        Self.hookArguments(command: plan.command)
    }

    /// Claude Code events Codex has no hook for; Codex refuses to start on an unknown `hooks.*` key.
    static let unsupportedHookEvents: Set<String> = ["PostToolUseFailure", "Notification"]

    static func hookArguments(command: String) -> [String] {
        var args = ["--dangerously-bypass-hook-trust"]
        for event in HookPlan.events where !unsupportedHookEvents.contains(event.name) {
            var hook = "type=\"command\",command=\(tomlString(command))"
            if let timeout = event.timeout { hook += ",timeout=\(timeout)" }
            let matcher = event.matcher.map { "matcher=\(tomlString($0))," } ?? ""
            args += ["-c", "hooks.\(event.name)=[{\(matcher)hooks=[{\(hook)}]}]"]
        }
        return args
    }

    public func arguments(preferences: AgentPreferences, hookArguments: [String], resumeId: String?) -> [String] {
        var args: [String] = []
        if let resumeId { args += ["resume", resumeId] }
        if let model = preferences.string(Self.modelOption) { args += ["--model", model] }
        if let effort = preferences.string(Self.effortOption) { args += ["-c", "model_reasoning_effort=\(Self.tomlString(effort))"] }
        if let tier = preferences.string(Self.serviceTierOption), Self.serviceTiers.contains(tier) {
            args += ["-c", "service_tier=\(Self.tomlString(tier))"]
        }
        // An unknown value would make codex refuse to start; follow its own config instead.
        if let sandbox = preferences.string(Self.sandboxOption), Self.sandboxModes.contains(sandbox) {
            args += ["--sandbox", sandbox]
        }
        if let approval = preferences.string(Self.approvalOption), Self.approvalPolicies.contains(approval) {
            args += ["--ask-for-approval", approval]
        }
        return args + hookArguments
    }

    /// A TOML basic string, which is how `-c key=value` values are parsed.
    static func tomlString(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// Codex's payloads already match Claude's, except for how edits are reported:
/// - 0.154 runs `apply_patch <<'PATCH' …` through Bash and sends no PostToolUse, so the PreToolUse command is read.
/// - 0.158 has its own `apply_patch` tool whose input is the bare patch, with a PostToolUse once it applied.
public struct CodexHookDialect: HookDialect {
    public init() {}

    /// Temporary /side threads fork without a transcript. Saved side chats have a
    /// distinct thread_source in their rollout. A normal Codex fork also says "fork".
    static func isSideChat(_ payload: JSONValue, id: String) -> Bool {
        guard let path = payload["transcript_path"]?.stringValue, !path.isEmpty else {
            return payload["hook_event_name"]?.stringValue == "SessionStart" && payload["source"]?.stringValue == "fork"
        }
        guard path.hasSuffix("-\(id).jsonl"),
              (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeRegular,
              let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return false }
        defer { try? file.close() }
        guard let chunk = try? file.read(upToCount: 256 * 1024),
              let meta = try? JSONValue.parse(chunk.prefix { $0 != 10 }),
              meta["type"]?.stringValue == "session_meta", meta["payload"]?["id"]?.stringValue == id else { return false }
        return meta["payload"]?["thread_source"]?.stringValue == "tui_side_chat"
    }

    public func fileChanges(in payload: JSONValue) -> [FileChange] {
        guard let command = payload["tool_input"]?["command"]?.stringValue else { return [] }
        let event = payload["hook_event_name"]?.stringValue
        switch payload["tool_name"]?.stringValue {
        case "Bash" where event == "PreToolUse" && command.hasPrefix("apply_patch"):
            break
        case "apply_patch" where event == "PostToolUse":
            break
        default:
            return []
        }
        return PatchParser.changes(fromApplyPatch: command, cwd: payload["cwd"]?.stringValue)
    }
}
