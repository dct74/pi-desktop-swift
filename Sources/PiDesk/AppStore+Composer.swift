import Foundation
import SwiftUI
import PiDeskCore

@MainActor
extension AppStore {
    func send() {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        // `/model deepseek-v4` and friends must never reach pi as a chat message:
        // the RPC prompt path has no notion of slash commands, so it would start a
        // run on the literal text and sit there "working".
        if runSlashCommandLine(text) { return }
        guard let controller else { return }
        let hasContent = !text.isEmpty || !pendingFiles.isEmpty || !pendingImages.isEmpty
        guard hasContent else { return }
        // pi only accepts images when a run starts; queueing is text-only.
        if isStreaming && !pendingImages.isEmpty {
            status = "Images cannot be queued while pi is running — send them when it finishes"
            return
        }

        let images = pendingImages
        let files = pendingFiles
        let composed = AttachmentLoader.composePrompt(text: text, files: files)
        composerText = ""
        pendingImages = []
        pendingFiles = []
        let wasStreaming = isStreaming
        if !wasStreaming { isStreaming = true }
        streamingText = ""
        // Through setMessages: `rows` is the cached timeline the list renders, so a
        // bare append would stay invisible until the transcript reloaded.
        setMessages(messages + [ChatMessage(id: "local-\(UUID().uuidString)", role: .user, text: composed)])
        // The transcript is about to grow: pin it or the new message sits below the fold.
        pinTranscriptToBottom()

        let steer = sendAsSteer
        Task {
            do {
                if wasStreaming {
                    try await controller.sendPromptWhileStreaming(composed, behavior: steer ? .steer : .followUp)
                    status = steer ? "Queued (steer) — delivered after the current tool calls" : "Queued (follow-up)"
                } else {
                    try await controller.sendPrompt(composed, images: images)
                }
                // Extension commands and prompt templates resolve without an agent
                // run, so no `agent_finished` ever arrives and the optimistic
                // "working" state would stick forever. Re-read what pi actually says.
                if isStreaming { await refreshState() }
            } catch {
                isStreaming = false
                status = error.localizedDescription
            }
        }
    }

    func addAttachments(urls: [URL]) {
        guard !urls.isEmpty else { return }
        var rejections: [String] = []
        for outcome in AttachmentLoader.load(urls: urls) {
            switch outcome {
            case let .image(image):
                pendingImages.append(image)
            case let .file(file):
                if !pendingFiles.contains(where: { $0.path == file.path }) {
                    pendingFiles.append(file)
                }
            case let .rejected(reason):
                rejections.append(reason)
            }
        }
        if !rejections.isEmpty {
            status = rejections.joined(separator: " · ")
        } else {
            let total = pendingImages.count + pendingFiles.count
            status = total == 0 ? status : "\(total) attachment\(total == 1 ? "" : "s") ready"
        }
    }

    func pickAttachments() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Attach files to the prompt"
        guard panel.runModal() == .OK else { return }
        addAttachments(urls: panel.urls)
    }

    func removeAttachment(id: String) {
        pendingImages.removeAll { $0.id == id }
        pendingFiles.removeAll { $0.id == id }
    }

    func abort() {
        guard let controller else { return }
        Task { try? await controller.abort() }
    }
}
