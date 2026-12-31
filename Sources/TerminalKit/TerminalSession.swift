import AppKit
import SwiftTerm

/// One pseudo-terminal running one process. The view outlives SwiftUI view updates, so switching
/// sessions in the UI never restarts the process.
@MainActor
public final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    public let view: AgentTerminalView
    /// With the exit code, or nil when a signal ended the process (SwiftTerm decodes the wait status).
    public var onExit: ((Int32?) -> Void)?
    public var onTitle: ((String) -> Void)?
    /// The process rang the terminal bell. Replaces SwiftTerm's default, the system beep.
    public var onBell: (() -> Void)?
    public private(set) var isRunning = false
    /// ⌘V with an image-only clipboard; see `AgentTerminalView.pasteImage(for:)`.
    private var pasteMonitor: Any?
    private var appearanceObserver: NSKeyValueObservation?

    public init(launch: TerminalLaunch) {
        view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        super.init()
        view.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        // Detached tabs still answer the CLI's background queries while another tab is visible.
        appearanceObserver = NSApplication.shared.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak view] app, _ in
            MainActor.assumeIsolated {
                if let view { TerminalPalette.apply(to: view, appearance: app.effectiveAppearance) }
            }
        }
        view.workingDirectory = launch.currentDirectory
        view.registerForDraggedTypes([.fileURL])   // files dropped from Finder; see AgentTerminalView
        view.processDelegate = self
        view.startProcess(executable: launch.executable, args: launch.args, environment: launch.environmentStrings,
                          execName: nil, currentDirectory: launch.currentDirectory)
        isRunning = true
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let view, view.pasteImage(for: event) else { return event }
            return nil
        }
    }

    deinit {
        if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
    }

    public func terminate() {
        guard isRunning else { return }
        view.terminate()
    }

    private func finished(_ exitCode: Int32?) {
        guard isRunning else { return }
        isRunning = false
        onExit?(exitCode)
    }

    nonisolated public func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    nonisolated public func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        onMain { $0.onTitle?(title) }
    }

    nonisolated public func bellRang(source: LocalProcessTerminalView, style: BellStyle) {
        guard style.playsSound else { return }
        onMain { $0.onBell?() }
    }

    nonisolated public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    nonisolated public func processTerminated(source: TerminalView, exitCode: Int32?) {
        onMain { $0.finished(exitCode) }
    }

    /// SwiftTerm calls the delegate on the main queue today; hop explicitly in case that changes.
    nonisolated private func onMain(_ body: @escaping @MainActor (TerminalSession) -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body(self) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { body(self) } }
        }
    }
}
