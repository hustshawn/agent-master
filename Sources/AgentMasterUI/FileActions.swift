import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AgentMasterCore

/// Opening the files a session wrote: with the default app, with another app that can open it, or in Finder.
/// The agent's TUI may preview a file, but only as text in the terminal; these hand it to the Mac.
public enum FileActions {
    /// An existing file's URL; a relative path is taken from `directory`, the session's working directory.
    public static func url(for path: String, relativeTo directory: String?) -> URL? {
        let expanded = (path as NSString).expandingTildeInPath
        let url: URL
        if expanded.hasPrefix("/") {
            url = URL(fileURLWithPath: expanded)
        } else if let directory {
            url = URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
        } else {
            return nil
        }
        let standard = url.standardizedFileURL
        return FileManager.default.fileExists(atPath: standard.path) ? standard : nil
    }

    static func displayPath(_ url: URL, relativeTo directory: String?) -> String {
        guard let directory else { return url.path }
        let prefix = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL.path + "/"
        return url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count)) : url.path
    }

    public static func recentFiles(_ changes: [FileChange], relativeTo directory: String?,
                                   opened: [URL] = [], linked: [URL] = [], excluding current: URL? = nil,
                                   limit: Int = 10) -> [URL] {
        var seen = Set([current?.standardizedFileURL.path].compactMap { $0 })
        var files: [URL] = []
        func append(_ file: URL) {
            guard !file.hasDirectoryPath, seen.insert(file.standardizedFileURL.path).inserted,
                  FileManager.default.fileExists(atPath: file.path) else { return }
            files.append(file)
        }
        for file in opened + linked {
            if files.count >= limit { return files }
            append(file)
        }
        for change in changes.reversed() {
            if files.count >= limit { break }
            if let file = url(for: change.path, relativeTo: directory) { append(file) }
        }
        return files
    }

    /// The apps that can open `url`, the default one first; empty when Launch Services knows none.
    public static func apps(for url: URL) -> [URL] {
        ordered(NSWorkspace.shared.urlsForApplications(toOpen: url), default: NSWorkspace.shared.urlForApplication(toOpen: url))
    }

    static func ordered(_ apps: [URL], default defaultApp: URL?) -> [URL] {
        var seen = Set<String>()
        return ([defaultApp].compactMap { $0 } + apps).filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    static func appName(_ app: URL) -> String {
        (FileManager.default.displayName(atPath: app.path) as NSString).deletingPathExtension
    }

    public static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    // The user's .html association may be a code editor. Look up the HTTPS handler locally.
    public static func openInBrowser(_ url: URL) {
        if let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) {
            open(url, with: browser)
        } else {
            open(url)
        }
    }

    public static func open(_ url: URL, with app: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    public static func showInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public static func openFolder(_ url: URL) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
    }

    /// A file the user picks, starting in `directory`; for files the session did not write itself
    /// (made by a shell command, downloaded, or from before a relaunch).
    static func chooseFile(in directory: String?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let directory { panel.directoryURL = URL(fileURLWithPath: directory, isDirectory: true) }
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// An app the user picks to open `url` with, starting in /Applications.
    static func chooseApp(for url: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.message = "Choose an app to open \(url.lastPathComponent) with"
        panel.prompt = "Open"
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Actions for the file already selected in a menu, inspector or preview.
public struct FileMenuItems: View {
    let url: URL

    public init(url: URL) {
        self.url = url
    }

    public var body: some View {
        Button("Open Externally", systemImage: "arrow.up.forward.app") { FileActions.open(url) }
        Menu("Open With") {
            let apps = FileActions.apps(for: url)
            ForEach(Array(apps.enumerated()), id: \.offset) { index, app in
                Button(FileActions.appName(app) + (index == 0 ? " (default)" : "")) { FileActions.open(url, with: app) }
            }
            if !apps.isEmpty { Divider() }
            Button("Other…") {
                if let app = FileActions.chooseApp(for: url) { FileActions.open(url, with: app) }
            }
        }
        Button("Copy Path", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        }
        Button("Show in Finder", systemImage: "folder") { FileActions.showInFinder(url) }
    }
}

public struct OpenFilesMenu: View {
    let current: URL?
    let files: [URL]
    let directory: String
    let showPreview: Bool
    let onPreview: (URL) -> Void

    public init(current: URL?, files: [URL], directory: String, showPreview: Bool, onPreview: @escaping (URL) -> Void) {
        self.current = current
        self.files = files
        self.directory = directory
        self.showPreview = showPreview
        self.onPreview = onPreview
    }

    public var body: some View {
        Menu {
            if let current {
                Section(current.lastPathComponent) {
                    if showPreview { Button("Show Preview", systemImage: "eye") { onPreview(current) } }
                    FileMenuItems(url: current)
                }
            }
            Button("Preview File…", systemImage: "doc.badge.plus") {
                FileActions.chooseFile(in: current?.deletingLastPathComponent().path ?? directory).map(onPreview)
            }
            .keyboardShortcut("o")
            Button("Show Project Folder", systemImage: "folder") {
                FileActions.openFolder(URL(fileURLWithPath: directory, isDirectory: true))
            }
            if !files.isEmpty {
                Section("Session files") {
                    ForEach(files, id: \.self) { url in
                        Button(FileActions.displayPath(url, relativeTo: directory)) { onPreview(url) }
                    }
                }
            }
        } label: {
            Label("Files", systemImage: "folder").labelStyle(.titleAndIcon)
                .font(.system(size: 13, weight: .medium))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help(current?.path ?? "Preview a file from this session")
    }
}
