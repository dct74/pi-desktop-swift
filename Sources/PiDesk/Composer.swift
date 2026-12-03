import SwiftUI
import PiDeskCore

struct Composer: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    ZStack(alignment: .topLeading) {
                        if !store.composerHasContent && store.composerText.isEmpty {
                            Text("Message pi…")
                                .font(AppFont.ui(12.5))
                                .foregroundStyle(.tertiary)
                                .allowsHitTesting(false)
                        }
                        GrowingTextEditor(
                            text: $store.composerText,
                            onSubmit: { if !store.acceptSlashSelection() { store.send() } },
                            onHeightChange: { height in
                                if abs(store.composerHeight - height) > 0.5 { store.composerHeight = height }
                            },
                            onContentChange: { hasContent in
                                if store.composerHasContent != hasContent { store.composerHasContent = hasContent }
                            }
                        )
                        .frame(height: store.composerHeight)
                    }
                    if store.isStreaming {
                        Button {
                            store.sendAsSteer.toggle()
                        } label: {
                            Label(
                                store.sendAsSteer ? "steer: delivered after current tool calls" : "follow-up: delivered when the run ends",
                                systemImage: store.sendAsSteer ? "arrow.turn.down.right" : "tray.and.arrow.down"
                            )
                            .font(AppFont.ui(9.5))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }

            HStack(spacing: 8) {
                Button {
                    store.pickAttachments()
                } label: {
                    Image(systemName: "paperclip")
                        // HIG accessibility: macOS controls are 28 pt by default and must
                        // not go below 20 pt — a bare glyph is about 13 pt.
                        .frame(minWidth: 20, minHeight: 20)
                }
                .buttonStyle(.borderless)
                .tip("Attach files")
                // The custom tooltip is an AppKit panel, which VoiceOver never reads.
                .accessibilityLabel("Attach files")

                if store.isStreaming {
                    Button("Stop") { store.abort() }
                        .buttonStyle(.bordered)
                    Button(store.sendAsSteer ? "Steer" : "Queue") { store.send() }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button("Send") { store.send() }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            }
            .padding(10)

            if !store.pendingImages.isEmpty || !store.pendingFiles.isEmpty {
                AttachmentChips(store: store)
            }

            HStack(spacing: 10) {
                ModelMenu(store: store)
                if !store.thinkingLevels.isEmpty {
                    ThinkingMenu(store: store)
                }
                SessionMenu(store: store)
                if store.queue.total > 0 {
                    Button {
                        store.clearQueue()
                    } label: {
                        Label("\(store.queue.total) queued · clear", systemImage: "xmark.circle")
                            .font(AppFont.ui(10.5))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                    .tip("Clear queued messages")
                }
                Spacer()
                if !store.statusLine().isEmpty {
                    Text(store.statusLine())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .font(AppFont.ui(10.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

struct SlashPaletteView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(store.slashEntries.enumerated()), id: \.element.id) { index, entry in
                            SlashRow(entry: entry, selected: index == store.slashSelection) {
                                store.runSlash(entry)
                            }
                        }
                    }
                }
                .onChange(of: store.slashSelection) { _, selection in
                    let entries = store.slashEntries
                    guard entries.indices.contains(selection) else { return }
                    withAnimation(.easeOut(duration: 0.1)) {
                        proxy.scrollTo(entries[selection].id, anchor: .center)
                    }
                }
            }
            .frame(maxHeight: 240)

            HStack(spacing: 6) {
                Text("↑↓ select · ⏎ run · esc dismiss")
                    .font(AppFont.ui(9.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("\(store.slashEntries.count)")
                    .font(AppFont.ui(9.5))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .top) { Divider() }
    }
}

struct SlashRow: View {
    let entry: AppStore.SlashEntry
    let selected: Bool
    let run: () -> Void

    var body: some View {
        Button(action: run) {
            HStack(spacing: 8) {
                Text(entry.title)
                    .font(AppFont.ui(12, weight: .medium))
                    .lineLimit(1)
                if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(AppFont.ui(10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if !entry.badge.isEmpty {
                    Text(entry.badge)
                        .font(AppFont.ui(9))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.18) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(entry.id)
    }
}

struct ModelMenu: View {
    @ObservedObject var store: AppStore

    var body: some View {
        Menu {
            ForEach(store.modelsByProvider, id: \.provider) { group in
                Section(group.provider) {
                    ForEach(group.models) { model in
                        Button {
                            store.selectModel(model)
                        } label: {
                            if model.provider == store.currentProvider, model.id == store.currentModelId {
                                Label(model.name, systemImage: "checkmark")
                            } else {
                                Text(model.name)
                            }
                        }
                    }
                }
            }
            if store.models.isEmpty {
                Text("No models reported")
            }
        } label: {
            Label(
                store.currentModelId.isEmpty ? "Model" : store.currentModelId,
                systemImage: "cpu"
            )
            .font(AppFont.ui(10.5))

        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .tip("Model — current: \(store.currentModelId.isEmpty ? "unknown" : store.currentModelId)")
    }
}

struct ThinkingMenu: View {
    @ObservedObject var store: AppStore

    var body: some View {
        Menu {
            ForEach(store.thinkingLevels, id: \.self) { level in
                Button {
                    store.selectThinkingLevel(level)
                } label: {
                    if level == store.currentThinking {
                        Label(level, systemImage: "checkmark")
                    } else {
                        Text(level)
                    }
                }
            }
        } label: {
            Label(store.currentThinking.isEmpty ? "thinking" : store.currentThinking, systemImage: "brain")
                .font(AppFont.ui(10.5))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .tip("Thinking level — compact, compress, clone, fork, session tree")
    }
}

struct SessionMenu: View {
    @ObservedObject var store: AppStore

    var body: some View {
        Menu {
            Button("Compact context…") { store.compactContext() }
            Button(store.autoCompaction ? "Auto-compaction: on" : "Auto-compaction: off") {
                store.toggleAutoCompaction()
            }
            Divider()
            Button("Clone session") {
                store.cloneCurrentSession()
            }
            Button("Fork from message…") {
                store.loadForkOptions()
                store.showForkSheet = true
            }
            Divider()
            Button("Session tree…") {
                store.loadSessionTree()
                store.showTreeSheet = true
            }
        } label: {
            Label("Session", systemImage: "slider.horizontal.3")
                .font(AppFont.ui(10.5))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

/// Token, cache, context and spend figures — the Pi Desk equivalent of the TUI
/// footer's stats line.
struct UsageBar: View {
    @ObservedObject var store: AppStore

    private var left: String {
        var parts: [String] = []
        if let stats = store.stats {
            // Same as the TUI footer: zero counters are left out.
            if stats.input > 0 { parts.append("↑\(AppStore.formatTokens(stats.input))") }
            if stats.output > 0 { parts.append("↓\(AppStore.formatTokens(stats.output))") }
        }
        if let cache = store.cacheHitText { parts.append(cache) }
        if let context = store.contextText { parts.append(context) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(left)
                .foregroundStyle(contextColor)

            Spacer(minLength: 8)
            if let cost = store.sessionCostText {
                Text(cost)
                    .foregroundStyle(.orange)
            }
            if let balance = store.balance {
                Text("|")
                    .foregroundStyle(.tertiary)
                Text(DeepSeekAccount.format(balance))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .font(AppFont.ui(10.5))
        .lineLimit(1)
        // 18pt, not the composer's 12pt: the model row's HStack adds its own inset for
        // the borderless menu, and lining the first glyph up with the cpu icon needs
        // the extra 6pt.
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .tip(store.usageTooltip)
    }

    private var contextColor: Color {
        switch store.contextPercentValue ?? 0 {
        case 90...: return .red
        case 70...: return .orange
        default: return .secondary
        }
    }
}
