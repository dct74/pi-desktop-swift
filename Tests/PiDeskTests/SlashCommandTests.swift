import Foundation
import Testing
@testable import PiDeskCore

@Suite("slash palette")
struct SlashPaletteTests {
    @Test("a bare command word opens the palette, an argument closes it")
    func typingDetection() {
        #expect(SlashPalette.isTypingCommand("/"))
        #expect(SlashPalette.isTypingCommand("/com"))
        #expect(!SlashPalette.isTypingCommand("/compact now"))
        #expect(!SlashPalette.isTypingCommand("hello /compact"))
    }

    @Test("word and argument split at the first space")
    func wordAndArgument() {
        #expect(SlashPalette.word("/Model") == "model")
        #expect(SlashPalette.argument("/model openai/gpt-5") == "openai/gpt-5")
        #expect(SlashPalette.argument("/model") == nil)
    }

    @Test("prefix matches come before substring matches")
    func filtering() {
        let commands = [
            SlashCommand(name: "compact", summary: "Compact the context", source: .local),
            SlashCommand(name: "model", summary: "Switch model", source: .local),
            SlashCommand(name: "decompile", summary: "unrelated", source: .prompt),
        ]
        let matches = SlashPalette.filter(commands, typed: "/com")
        #expect(matches.first?.name == "compact")
        #expect(matches.map(\.name).contains("decompile"))
        #expect(!matches.map(\.name).contains("model"))
        #expect(SlashPalette.filter(commands, typed: "/").count == 3)
    }

    @Test("empty query keeps every command")
    func emptyQuery() {
        #expect(SlashPalette.filter(SlashPalette.local, typed: "/").count == SlashPalette.local.count)
    }

    @Test("local commands do not collide with pi's own names in the badge")
    func badges() {
        #expect(SlashCommand(name: "compact", summary: "", source: .local).badge == "")
        #expect(SlashCommand(name: "x", summary: "", source: .skill).badge == "skill")
        #expect(SlashCommand(name: "x", summary: "", source: .extensionCommand).badge == "ext")
    }
}

@Suite("slash commands from pi")
struct RemoteCommandTests {
    @Test("get_commands is parsed into commands, unknown sources fall back to extension")
    func parsesCommands() async throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fake-pi.py")
        guard FileManager.default.fileExists(atPath: script.path) else { return }

        let client = RpcClient(
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            baseArguments: [],
            extraArguments: [script.path]
        )
        let controller = PiSessionController(client: client)
        try controller.start()
        defer { controller.stop() }

        let commands = try await controller.commands()
        #expect(commands.contains { $0.name == "review" && $0.source == .prompt })
        #expect(commands.contains { $0.name == "skill:creatorskill" && $0.source == .skill })
        #expect(commands.allSatisfy { !$0.isLocal })
    }
}

@Suite("slash command arguments")
struct SlashArgumentTests {
    private let models = [
        ModelOption(provider: "deepseek", id: "deepseek-v4-flash", name: "DeepSeek V4 Flash",
                    hasReasoning: false, contextWindow: 1_000_000),
        ModelOption(provider: "anthropic", id: "claude-sonnet-4", name: "Sonnet",
                    hasReasoning: true, contextWindow: 200_000),
    ]

    @Test("a model is matched by provider/id, then id, then name")
    func matchModel() {
        #expect(SlashPalette.matchModel("anthropic/claude-sonnet-4", in: models)?.id == "claude-sonnet-4")
        #expect(SlashPalette.matchModel("deepseek-v4-flash", in: models)?.provider == "deepseek")
        #expect(SlashPalette.matchModel("sonnet", in: models)?.id == "claude-sonnet-4")
        #expect(SlashPalette.matchModel("ANTHROPIC/CLAUDE-SONNET-4", in: models)?.id == "claude-sonnet-4")
        #expect(SlashPalette.matchModel("nope", in: models) == nil)
        #expect(SlashPalette.matchModel("   ", in: models) == nil)
    }

    @Test("thinking levels match case-insensitively")
    func matchLevel() {
        #expect(SlashPalette.matchLevel("High", in: ["off", "low", "high"]) == "high")
        #expect(SlashPalette.matchLevel("max", in: ["off", "low", "high"]) == nil)
        #expect(SlashPalette.matchLevel("", in: ["off"]) == nil)
    }

    @Test("typed command lines split into the word and its argument")
    func splitsTypedLine() {
        let text = "/model anthropic/claude-sonnet-4"
        #expect(SlashPalette.word(text) == "model")
        #expect(SlashPalette.argument(text) == "anthropic/claude-sonnet-4")
        #expect(SlashPalette.local.contains { $0.name == SlashPalette.word(text) })
    }
}
