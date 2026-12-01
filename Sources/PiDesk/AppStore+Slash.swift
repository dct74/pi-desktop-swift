import Foundation
import SwiftUI
import PiDeskCore

@MainActor
extension AppStore {
    struct SlashEntry: Identifiable {
        enum Payload {
            case command(SlashCommand)
            case model(ModelOption)
            case thinking(String)
        }

        let id: String
        /// What the row shows above the summary.
        let title: String
        let detail: String
        let badge: String
        let payload: Payload
    }

    var slashEntries: [SlashEntry] {
        let text = composerText
        guard text.hasPrefix("/"), slashDismissedFor != text else { return [] }
        let argument = SlashPalette.argument(text)?.trimmingCharacters(in: .whitespaces) ?? ""

        switch SlashPalette.word(text) {
        case "model" where !SlashPalette.isTypingCommand(text):
            return models
                .filter { argument.isEmpty || "\($0.provider)/\($0.id)".localizedCaseInsensitiveContains(argument) }
                .map {
                    SlashEntry(
                        id: "model:\($0.provider)/\($0.id)",
                        title: "\($0.provider)/\($0.id)",
                        detail: $0.name,
                        badge: "model",
                        payload: .model($0)
                    )
                }
        case "thinking" where !SlashPalette.isTypingCommand(text):
            return thinkingLevels
                .filter { argument.isEmpty || $0.localizedCaseInsensitiveContains(argument) }
                .map {
                    SlashEntry(id: "thinking:\($0)", title: $0, detail: "", badge: "thinking", payload: .thinking($0))
                }
        default:
            guard SlashPalette.isTypingCommand(text) else { return [] }
            return SlashPalette.filter(SlashPalette.local + remoteCommands, typed: text).map {
                SlashEntry(
                    id: $0.id,
                    title: "/\($0.name)",
                    detail: $0.summary,
                    badge: $0.badge,
                    payload: .command($0)
                )
            }
        }
    }

    var isSlashPaletteVisible: Bool { !slashEntries.isEmpty }

    func moveSlashSelection(_ delta: Int) {
        let count = slashEntries.count
        guard count > 0 else { return }
        slashSelection = (slashSelection + delta + count) % count
    }

    func dismissSlashPalette() {
        slashDismissedFor = composerText
        slashSelection = 0
    }

    func acceptSlashSelection() -> Bool {
        let entries = slashEntries
        guard !entries.isEmpty else { return false }
        runSlash(entries[min(slashSelection, entries.count - 1)])
        return true
    }

    func runSlash(_ entry: SlashEntry) {
        slashSelection = 0
        slashDismissedFor = nil
        switch entry.payload {
        case .model(let model):
            composerText = ""
            selectModel(model)
        case .thinking(let level):
            composerText = ""
            selectThinkingLevel(level)
        case .command(let command):
            guard command.isLocal else {
                // pi expands `/name args` itself, so hand the text over and let the
                // user add arguments before pressing Return again.
                composerText = "/\(command.name) "
                return
            }
            composerText = ""
            performLocal(command.name)
        }
    }

    /// Actions Pi Desk performs itself, shared by the palette and typed commands.
    func performLocal(_ name: String) {
        switch name {
        case "model": composerText = "/model "
        case "thinking": composerText = "/thinking "
        case "compact": compactContext()
        case "fork": loadForkOptions()
        case "clone": cloneCurrentSession()
        case "tree": loadSessionTree()
        case "new": startNewSession()
        case "copy": copyLastReply()
        case "settings": showSettings = true
        case "packages": showPackages = true
        case "quit": quit()
        default: break
        }
    }

    /// Runs `/name args` typed into the composer. Returns true when the text was one of
    /// Pi Desk's own commands and has been consumed.
    func runSlashCommandLine(_ text: String) -> Bool {
        guard text.hasPrefix("/") else { return false }
        let word = SlashPalette.word(text)
        guard SlashPalette.local.contains(where: { $0.name == word }) else { return false }
        let argument = (SlashPalette.argument(text) ?? "").trimmingCharacters(in: .whitespaces)

        switch word {
        case "model" where !argument.isEmpty:
            composerText = ""
            guard let model = SlashPalette.matchModel(argument, in: models) else {
                status = "No model matching “\(argument)” — type /model to pick one"
                return true
            }
            selectModel(model)
        case "thinking" where !argument.isEmpty:
            composerText = ""
            guard let level = SlashPalette.matchLevel(argument, in: thinkingLevels) else {
                status = "No thinking level “\(argument)” — type /thinking to pick one"
                return true
            }
            selectThinkingLevel(level)
        default:
            composerText = ""
            performLocal(word)
        }
        return true
    }

    func copyLastReply() {
        let text = messages.last { $0.role == .assistant }?.text ?? ""
        guard !text.isEmpty else {
            status = "No reply to copy"
            return
        }
        copyToPasteboard(text)
    }

    func quit() {
        ChildProcessRegistry.terminateAll()
        _exit(0)
    }
}
