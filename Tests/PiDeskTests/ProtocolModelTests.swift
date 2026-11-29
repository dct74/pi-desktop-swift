import Testing
@testable import PiDeskCore

@Suite("protocol parsers")
struct ProtocolModelTests {
    @Test("models are parsed and sorted by provider then name")
    func parsesModels() {
        let data: JsonObject = [
            "models": [
                ["id": "deepseek-v4-flash", "name": "DeepSeek V4 Flash", "provider": "deepseek", "reasoning": true, "contextWindow": 1_000_000],
                ["id": "gpt-5", "name": "GPT-5", "provider": "openai", "reasoning": false],
                ["name": "no id"],
            ],
        ]
        let models = ProtocolParsers.models(from: data)
        #expect(models.count == 2)
        #expect(models.first?.provider == "deepseek")
        #expect(models.first?.hasReasoning == true)
        #expect(models.first?.contextWindow == 1_000_000)
        #expect(models.last?.id == "gpt-5")
        #expect(models.first?.stableId == "deepseek/deepseek-v4-flash")
    }

    @Test("thinking levels are read from the payload")
    func parsesThinkingLevels() {
        #expect(ProtocolParsers.thinkingLevels(from: ["levels": ["off", "low", "max"]]) == ["off", "low", "max"])
        #expect(ProtocolParsers.thinkingLevels(from: [:]).isEmpty)
    }

    @Test("queue accepts plain strings and message objects")
    func parsesQueue() {
        let data: JsonObject = [
            "steering": ["Change direction", ["message": "object form"]],
            "followUp": [["text": "text form"]],
        ]
        let queue = ProtocolParsers.queue(from: data)
        #expect(queue.steering == ["Change direction", "object form"])
        #expect(queue.followUp == ["text form"])
        #expect(queue.total == 3)
        #expect(ProtocolParsers.queue(from: [:]).total == 0)
    }

    @Test("fork options expose entry ids and single-line text")
    func parsesForkOptions() {
        let data: JsonObject = ["messages": [["entryId": "abc", "text": "line1\nline2"]]]
        let options = ProtocolParsers.forkOptions(from: data)
        #expect(options == [ForkOption(id: "abc", text: "line1 line2")])
    }

    @Test("tree rows are built from flat entries and mark the leaf")
    func buildsTreeFromEntries() {
        let data: JsonObject = [
            "leafId": "b2",
            "entries": [
                ["id": "a1", "type": "message", "message": ["role": "user", "content": "hi"]],
                ["id": "b1", "type": "thinking_level_change", "parentId": "a1", "thinkingLevel": "high"],
                ["id": "b2", "type": "model_change", "parentId": "b1", "provider": "deepseek", "modelId": "v4"],
                ["id": "x1", "type": "message", "parentId": "a1", "message": ["role": "assistant", "content": "side branch"]],
            ],
        ]
        let rows = SessionTreeBuilder.rows(from: data)
        #expect(rows.map(\.id) == ["a1", "b1", "b2", "x1"])
        #expect(rows.map(\.depth) == [0, 1, 2, 1])
        #expect(rows.map(\.isLeaf) == [false, false, true, false])
        #expect(rows[0].label == "user: hi")
        #expect(rows[1].label == "thinking → high")
        #expect(rows[2].label == "model → deepseek/v4")
    }

    @Test("labels decorate their target entry")
    func labelsDecorateEntries() {
        let rows = SessionTreeBuilder.rows(
            entries: [
                ["id": "a1", "type": "message", "message": ["role": "user", "content": "hi"]],
                ["id": "l1", "type": "label", "targetId": "a1", "label": "checkpoint"],
            ],
            leafId: "a1"
        )
        #expect(rows.count == 1)
        #expect(rows[0].label == "checkpoint · user: hi")
        #expect(rows[0].isLeaf)
    }

    @Test("orphaned entries become roots instead of vanishing")
    func orphanEntriesAreRoots() {
        let rows = SessionTreeBuilder.rows(
            entries: [["id": "a1", "type": "message", "parentId": "missing", "message": ["role": "user", "content": "x"]]],
            leafId: nil
        )
        #expect(rows.count == 1)
        #expect(rows[0].depth == 0)
    }

    @Test("a long linear chain does not recurse")
    func deepChainIsIterative() {
        var entries: [JsonObject] = [["id": "e0", "type": "message", "message": ["role": "user", "content": "start"]]]
        for index in 1..<3000 {
            entries.append(["id": "e\(index)", "type": "message", "parentId": "e\(index - 1)", "message": ["role": "assistant", "content": "step"]])
        }
        let rows = SessionTreeBuilder.rows(entries: entries, leafId: "e2999")
        #expect(rows.count == 3000)
        #expect(rows.last?.depth == 2999)
        #expect(rows.last?.isLeaf == true)
    }

}
