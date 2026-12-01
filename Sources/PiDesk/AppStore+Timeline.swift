import Foundation
import SwiftUI
import PiDeskCore

@MainActor
extension AppStore {
    var visibleRows: [TimelineRow] {
        let all = rows
        return all.count <= visibleRowCount ? all : Array(all.suffix(visibleRowCount))
    }

    var hiddenRowCount: Int {
        max(0, rows.count - visibleRowCount)
    }

    func setMessages(_ newMessages: [ChatMessage]) {
        messages = newMessages
        rows = TimelineBuilder.build(newMessages)
    }

    /// Ask the transcript to scroll to its end.
    func pinTranscriptToBottom() {
        scrollAnchorId += 1
        scrollTargetID = "bottom-\(scrollAnchorId)"
    }

    /// Keeps asking until the transcript really sits at the end.
    ///
    /// A lazy stack lays rows out a few at a time, so a single scroll request stops
    /// wherever the document happened to end at that moment — a long session needed a
    /// lot of wheel scrolling afterwards. This repeats the request until the scroll view
    /// reports the bottom, without assuming a row or screen count.
    /// `quick` is for a freshly opened session: the transcript was just replaced, so one
    /// confirmation is enough and the view is not left mid-jump waiting for three.
    func settleTranscriptAtBottom(quick: Bool = false) {
        Perf.raw("settle.start")
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            var settle = ScrollSettle(stableChecksRequired: quick ? 1 : 3)
            for _ in 0..<20 {
                if Task.isCancelled { return }
                pinTranscriptToBottom()
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let state = TranscriptProbe.shared.state else { continue }
                switch settle.next(origin: state.origin, maxY: state.maxY) {
                case .scrollAgain:
                    continue
                case .finished:
                    Perf.raw("settle.end")
                    return
                case .abandonScrolledUp, .abandonNoProgress:
                    return
                }
            }
        }
    }

    func loadEarlierRows() {
        guard hiddenRowCount > 0 else { return }
        visibleRowCount += Self.pageSize
    }

    /// Called after the list has paged so the view can re-anchor.
    func noteContentChanged() {
        pinTranscriptToBottom()
    }

    func resetPaging() {
        widgets.removeAll()
        visibleRowCount = Self.pageSize
        expandedThinking.removeAll()
        expandedWorkflows.removeAll()
        expandedToolCalls.removeAll()
    }

    func markCopied(_ blockId: String) {
        copiedBlockId = blockId
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.copiedBlockId == blockId else { return }
            self.copiedBlockId = nil
        }
    }

    func toggleThinking(_ id: String) { toggle(&expandedThinking, id) }

    func toggleWorkflow(_ id: String) { toggle(&expandedWorkflows, id) }

    func toggleToolCall(_ id: String) { toggle(&expandedToolCalls, id) }

    func toggle(_ set: inout Set<String>, _ value: String) {
        let snapshot = set
        if snapshot.contains(value) {
            set.remove(value)
        } else {
            set.insert(value)
        }
        objectWillChange.send()
    }
}
