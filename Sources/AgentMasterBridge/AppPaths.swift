import Foundation

public struct AppPaths {
    public let supportDirectory: URL
    public let bundleURL: URL
    public let executableURL: URL
    let storesBrowserAttachments: Bool

    public init(supportDirectory: URL, bundleURL: URL, executableURL: URL, storesBrowserAttachments: Bool = false) {
        self.supportDirectory = supportDirectory
        self.bundleURL = bundleURL
        self.executableURL = executableURL
        self.storesBrowserAttachments = storesBrowserAttachments
    }

    public static var standard: AppPaths {
        // Keep the preview's hook socket and journal separate without overriding the user's home.
        let preview = Bundle.main.bundleIdentifier == "com.agentmaster.preview"
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(preview ? "AgentMaster Preview" : "AgentMaster")
        return AppPaths(supportDirectory: support, bundleURL: Bundle.main.bundleURL,
                        executableURL: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    }

    public var socketPath: String {
        supportDirectory.appendingPathComponent("agentmaster.sock").path
    }

    public var openSessionsURL: URL {
        supportDirectory.appendingPathComponent("open-sessions.json")
    }

    public func prepare() throws {
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDirectory.path)
    }

    public func writeSettings(_ data: Data, sessionId: String) throws -> URL {
        let directory = sessionDirectory(sessionId)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("settings.json")
        try data.write(to: url, options: .atomic)
        return url
    }

    public func removeSessionDirectory(sessionId: String) {
        let directory = sessionDirectory(sessionId)
        if storesBrowserAttachments {
            try? FileManager.default.removeItem(at: directory)
            return
        }
        // Older Mac builds passed this folder to Claude as a workspace. Only unlink hook files,
        // never follow a directory symlink, and let rmdir leave any remaining output in place.
        guard isDirectory(directory.deletingLastPathComponent()), isDirectory(directory) else { return }
        _ = unlink(directory.appendingPathComponent("settings.json").path)
        let kiro = directory.appendingPathComponent(KiroAgent.agentFolder)
        if isDirectory(kiro) {
            let config = kiro.appendingPathComponent("\(KiroAgent.agentName).json")
            _ = unlink(config.path)
            _ = unlink(config.path + ".bak")
            _ = rmdir(kiro.path)
        }
        _ = rmdir(directory.path)
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
    }

    public func removeAllSessionDirectories() {
        let root = supportDirectory.appendingPathComponent("sessions")
        if storesBrowserAttachments {
            try? FileManager.default.removeItem(at: root)
            return
        }
        guard isDirectory(root), let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in names { removeSessionDirectory(sessionId: name) }
        _ = rmdir(root.path)
    }

    public func sessionDirectory(_ sessionId: String) -> URL {
        supportDirectory.appendingPathComponent("sessions").appendingPathComponent(sessionId)
    }

    /// `.app/Contents/Helpers/agentmaster-hook` when bundled; next to the executable under `swift run`.
    public func hookExecutable(isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        [
            bundleURL.appendingPathComponent("Contents/Helpers/agentmaster-hook").path,
            executableURL.deletingLastPathComponent().appendingPathComponent("agentmaster-hook").path,
        ].first(where: isExecutable)
    }
}
