import Foundation
import SwiftUI
import PiDeskCore

@MainActor
extension AppStore {
    var terminalDirectory: URL {
        if let path = currentSessionPath?.deletingLastPathComponent() {
            _ = path
        }
        if let session = sessions.first(where: { $0.path == currentSessionPath }), !session.cwd.isEmpty {
            return URL(fileURLWithPath: session.cwd)
        }
        return URL(fileURLWithPath: NSHomeDirectory())
    }

    func runTerminalCommand() {
        let command = terminalCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, !terminalRunning else { return }
        terminalCommand = ""
        appendTerminal("$ \(command)", isError: false)
        terminalRunning = true
        let directory = terminalDirectory

        Task {
            let result = await ShellRunner.runShellCommand(command, currentDirectory: directory)
            let output = result.stdout.trimmingCharacters(in: .newlines)
            let error = result.stderr.trimmingCharacters(in: .newlines)
            if !output.isEmpty { appendTerminal(output, isError: false) }
            if !error.isEmpty { appendTerminal(error, isError: true) }
            if result.timedOut {
                appendTerminal("[timed out]", isError: true)
            } else if result.status != 0 {
                appendTerminal("[exit \(result.status)]", isError: true)
            }
            terminalRunning = false
        }
    }

    func clearTerminal() {
        terminalLines.removeAll()
    }
}
