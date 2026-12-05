import AppKit
import SwiftTerm

/// One pseudo-terminal running one process. The view outlives SwiftUI view updates, so switching
/// sessions in the UI never restarts the process.
@MainActor
public final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    public let view: AgentTerminalView
    /// With the exit status as a shell reports it (`$?`): the exit code, or 128 + the signal that killed it.
    public var onExit: ((Int32?) -> Void)?
    public var onTitle: ((String) -> Void)?
    public private(set) var isRunning = false

    public init(launch: TerminalLaunch) {
        view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        super.init()
        TerminalPalette.apply(to: view)
        view.workingDirectory = launch.currentDirectory
        view.registerForDraggedTypes([.fileURL])   // files dropped from Finder; see AgentTerminalView
        view.processDelegate = self
        view.startProcess(executable: launch.executable, args: launch.args, environment: launch.environmentStrings,
                          execName: nil, currentDirectory: launch.currentDirectory)
        isRunning = true
    }

    public func terminate() {
        guard isRunning else { return }
        view.terminate()
    }

    private func finished(_ waitStatus: Int32?) {
        guard isRunning else { return }
        isRunning = false
        onExit?(waitStatus.map(Self.exitCode(waitStatus:)))
    }

    /// SwiftTerm's forkpty path hands over `waitpid`'s raw status, where `exit 3` reads 768. Swift has no
    /// WIFEXITED/WEXITSTATUS, so this decodes the same bits.
    static func exitCode(waitStatus: Int32) -> Int32 {
        let signal = waitStatus & 0x7f
        return signal == 0 ? (waitStatus >> 8) & 0xff : 128 + signal
    }

    nonisolated public func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    nonisolated public func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        onMain { $0.onTitle?(title) }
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
