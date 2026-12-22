import Foundation

/// Prepared off the main thread. The terminal always receives an independent conversation ID.
public struct SessionFork: Sendable {
    public let id: String
    public let seed: UUID?
    public private(set) var nameSyncFailed = false

    public enum Failure: LocalizedError {
        case missingHistory, unsupported, codex(String)

        public var errorDescription: String? {
            switch self {
            case .missingHistory: return "No saved conversation yet. Send a message and wait for the turn to finish."
            case .unsupported: return "This agent does not support independent fork tabs."
            case .codex(let message): return "Codex could not create a branch. \(message)"
            }
        }
    }

    public static func prepare(agentID: String, sourceID: String, transcript: String?, directory: String,
                               paths: AppPaths, environment: [String: String], name: String? = nil) throws -> SessionFork {
        guard ["claude", "codex"].contains(agentID) else { throw Failure.unsupported }
        guard let source = UUID(uuidString: sourceID) else { throw Failure.missingHistory }
        if agentID == "claude" {
            let child = UUID().uuidString.lowercased()
            let fm = FileManager.default
            guard let transcript, URL(fileURLWithPath: transcript).lastPathComponent.lowercased() == sourceID.lowercased() + ".jsonl",
                  (try? fm.attributesOfItem(atPath: transcript)[.type] as? FileAttributeType) == .typeRegular
            else { throw Failure.missingHistory }
            let url = try snapshot(paths: paths, child: child, seed: source)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try fm.copyItem(atPath: transcript, toPath: url.path)
            return SessionFork(id: child, seed: source)
        }
        return try forkCodex(source: sourceID, directory: directory, environment: environment, name: name)
    }

    static func snapshot(paths: AppPaths, child: String, seed: UUID) throws -> URL {
        guard UUID(uuidString: child) != nil else { throw Failure.missingHistory }
        return paths.supportDirectory.appendingPathComponent("forks").appendingPathComponent(child)
            .appendingPathComponent(seed.uuidString.lowercased() + ".jsonl")
    }

    public static func discardSnapshot(paths: AppPaths, child: String, seed: UUID) {
        guard let url = try? snapshot(paths: paths, child: child, seed: seed) else { return }
        _ = unlink(url.path)
        _ = rmdir(url.deletingLastPathComponent().path)
    }

    // A separate app-server process can fork an open thread. Wait for it to release the
    // child before starting the TUI, so the new ID is resumable even before its first prompt.
    private static func forkCodex(source: String, directory: String, environment: [String: String], name: String?) throws -> SessionFork {
        let agent = CodexAgent()
        guard let binary = agent.executable.locate(environment: environment) else {
            throw AgentLaunchError.notFound(agent: agent.displayName, executable: agent.executable)
        }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: binary)
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.environment = LaunchEnvironment.childEnvironment(base: environment)
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: timeout)
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            process.waitUntilExit()
            timeout.cancel()
        }
        func send(_ request: [String: Any]) throws {
            var line = try JSONSerialization.data(withJSONObject: request)
            line.append(10)
            try input.fileHandleForWriting.write(contentsOf: line)
        }
        var buffer = Data()
        func receive(_ id: Int) throws -> [String: Any] {
            while true {
                if let end = buffer.firstIndex(of: 10) {
                    let line = buffer.prefix(upTo: end)
                    buffer.removeSubrange(...end)
                    guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          message["id"] as? Int == id else { continue }
                    if let result = message["result"] as? [String: Any] { return result }
                    let error = message["error"] as? [String: Any]
                    throw Failure.codex(error?["message"] as? String ?? "Invalid server response.")
                }
                let chunk = output.fileHandleForReading.availableData
                guard !chunk.isEmpty else { throw Failure.codex("No response. Check your installed Codex version.") }
                buffer.append(chunk)
            }
        }
        try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "AgentMaster", "version": "1"]]])
        _ = try receive(1)
        try send(["method": "initialized"])
        try send(["id": 2, "method": "thread/fork", "params": ["threadId": source, "cwd": directory, "excludeTurns": true]])
        let result = try receive(2)
        guard let thread = result["thread"] as? [String: Any], let id = thread["id"] as? String,
              UUID(uuidString: id) != nil, id.lowercased() != source.lowercased() else {
            throw Failure.codex("The server did not return a new conversation ID.")
        }
        var fork = SessionFork(id: id, seed: nil)
        if let name, !name.isEmpty {
            // Codex inherits the parent title. Rename only the verified child before resuming it.
            do {
                try send(["id": 3, "method": "thread/name/set", "params": ["threadId": id, "name": name]])
                _ = try receive(3)
            } catch {
                // The child already exists. Keep it usable even on CLIs without thread/name/set.
                fork.nameSyncFailed = true
            }
        }
        return fork
    }
}
