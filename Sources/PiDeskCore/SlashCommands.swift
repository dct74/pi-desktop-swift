import Foundation

/// A `/command` offered in the composer.
///
/// `local` commands are Pi Desk actions; the others come from pi (`get_commands`)
/// and are expanded by the agent when sent as a prompt, exactly like `/name args`
/// typed in the TUI.
public struct SlashCommand: Identifiable, Hashable, Sendable {
    public enum Source: String, Sendable {
        case local
        case extensionCommand = "extension"
        case prompt
        case skill
    }

    public let name: String
    public let summary: String
    public let source: Source

    public init(name: String, summary: String, source: Source) {
        self.name = name
        self.summary = summary
        self.source = source
    }

    public var id: String { "\(source.rawValue):\(name)" }
    public var isLocal: Bool { source == .local }
    /// Prefix shown before the name in the palette.
    public var badge: String {
        switch source {
        case .local: return ""
        case .extensionCommand: return "ext"
        case .prompt: return "prompt"
        case .skill: return "skill"
        }
    }
}

public enum SlashPalette {
    /// Commands Pi Desk performs itself. pi's built-ins live in the TUI, so the
    /// ones that map to an existing action are mirrored here; the rest are left out
    /// rather than offered and then ignored.
    public static let local: [SlashCommand] = [
        SlashCommand(name: "model", summary: "Switch model", source: .local),
        SlashCommand(name: "thinking", summary: "Set thinking level", source: .local),
        SlashCommand(name: "compact", summary: "Compact the context", source: .local),
        SlashCommand(name: "fork", summary: "Fork from an earlier message", source: .local),
        SlashCommand(name: "clone", summary: "Clone this session", source: .local),
        SlashCommand(name: "tree", summary: "Navigate the session tree", source: .local),
        SlashCommand(name: "new", summary: "Start a new session", source: .local),
        SlashCommand(name: "copy", summary: "Copy the last reply", source: .local),
        SlashCommand(name: "settings", summary: "Open settings", source: .local),
        SlashCommand(name: "packages", summary: "Manage packages", source: .local),
        SlashCommand(name: "quit", summary: "Quit Pi Desk", source: .local),
    ]

    /// True while the bare command word is being typed: `/` or `/com`, not `/compact x`.
    public static func isTypingCommand(_ text: String) -> Bool {
        guard text.hasPrefix("/") else { return false }
        return !text.dropFirst().contains(where: \.isWhitespace)
    }

    /// Everything after the first space, if the composer holds `/word arg…`.
    public static func argument(_ text: String) -> String? {
        guard let space = text.firstIndex(where: \.isWhitespace) else { return nil }
        return String(text[text.index(after: space)...])
    }

    /// The command word without its slash, lowercased.
    public static func word(_ text: String) -> String {
        let body = text.hasPrefix("/") ? text.dropFirst() : text.dropFirst(0)
        return body.prefix { !$0.isWhitespace }.lowercased()
    }

    /// Resolves `/model <arg>`: `provider/id`, then `id`, then the display name.
    public static func matchModel(_ argument: String, in models: [ModelOption]) -> ModelOption? {
        let query = argument.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return nil }
        return models.first { "\($0.provider)/\($0.id)".lowercased() == query }
            ?? models.first { $0.id.lowercased() == query }
            ?? models.first { $0.name.lowercased() == query }
    }

    /// Resolves `/thinking <arg>` against the levels pi reports.
    public static func matchLevel(_ argument: String, in levels: [String]) -> String? {
        let query = argument.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return nil }
        return levels.first { $0.lowercased() == query }
    }

    /// Case-insensitive prefix match on the name, then on the summary.
    public static func filter(_ commands: [SlashCommand], typed text: String) -> [SlashCommand] {
        let query = word(text)
        guard !query.isEmpty else { return commands }
        let prefix = commands.filter { $0.name.lowercased().hasPrefix(query) }
        let rest = commands.filter {
            !$0.name.lowercased().hasPrefix(query)
                && ($0.name.lowercased().contains(query) || $0.summary.lowercased().contains(query))
        }
        return prefix + rest
    }
}
