import Testing
@testable import PiDeskCore

@Suite("message parsing")
struct MessageParserTests {
    @Test("text, thinking and tool calls are extracted")
    func parsesBlocks() {
        let raw: [JsonObject] = [
            ["role": "user", "content": [["type": "text", "text": "list files"]]],
            [
                "role": "assistant",
                "content": [
                    ["type": "thinking", "thinking": "hmm"],
                    ["type": "text", "text": "on it"],
                    ["type": "toolCall", "id": "call-1", "name": "bash", "arguments": ["command": "ls"]],
                ],
            ],
            ["role": "toolResult", "toolName": "bash", "content": [["type": "text", "text": "a.txt"]], "isError": false],
        ]

        let messages = MessageParser.parse(raw)
        #expect(messages.count == 3)
        #expect(messages[0].text == "list files")
        #expect(messages[1].text == "on it")
        #expect(messages[1].thinking == "hmm")
        #expect(messages[1].toolCalls.first?.name == "bash")
        #expect(messages[1].toolCalls.first?.arguments == #"{"command":"ls"}"#)
        #expect(messages[2].role == .toolResult)
        #expect(messages[2].toolName == "bash")
        #expect(messages[2].isError == false)
    }

    @Test("string content is accepted and unknown roles are skipped")
    func stringContentAndUnknownRoles() {
        let raw: [JsonObject] = [
            ["role": "system", "content": "system note"],
            ["role": "wizard", "content": "ignored"],
        ]
        let messages = MessageParser.parse(raw)
        #expect(messages.count == 1)
        #expect(messages[0].role == .system)
        #expect(messages[0].text == "system note")
    }
}
