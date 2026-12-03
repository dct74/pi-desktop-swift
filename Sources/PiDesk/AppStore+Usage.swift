import Foundation
import SwiftUI
import PiDeskCore

@MainActor
extension AppStore {
    var showsUsageBar: Bool { stats != nil }

    /// Session spend in yuan for DeepSeek models (official CNY pricing), otherwise
    /// pi's own USD estimate.
    var sessionCostText: String? {
        guard let stats else { return nil }
        if DeepSeekPricing.meters(currentModelId) {
            let yuan = DeepSeekPricing.sessionCostCNY(
                input: stats.input,
                cacheRead: stats.cacheRead,
                output: stats.output,
                modelId: currentModelId
            )
            return DeepSeekAccount.formatCost(yuan)
        }
        return stats.cost > 0 ? String(format: "$%.3f", stats.cost) : nil
    }

    var contextText: String? {
        guard let stats, stats.contextWindow > 0 else { return nil }
        let auto = autoCompaction ? " (auto)" : ""
        let window = Self.formatTokens(stats.contextWindow)
        guard let percent = stats.contextPercent else { return "?/\(window)\(auto)" }
        return String(format: "%.1f%%", percent) + "/\(window)\(auto)"
    }

    /// Amber above 70%, red above 90% — the same thresholds as the TUI footer.
    var contextPercentValue: Double? { stats?.contextPercent }

    var cacheHitText: String? {
        guard let rate = stats?.cacheHitRate else { return nil }
        return String(format: "CH %.1f%%", rate * 100)
    }

    var usageTooltip: String {
        guard let stats else { return "" }
        var lines: [String] = []
        lines.append("Input \(Self.formatTokens(stats.promptTokens)) (\(Self.formatTokens(stats.cacheRead)) cached, \(Self.formatTokens(stats.cacheWrite)) written)")
        lines.append("Output \(Self.formatTokens(stats.output)) · context \(Self.formatTokens(stats.contextTokens))")
        if let cost = sessionCostText {
            let mode = DeepSeekPricing.isPeakHour() ? "peak" : "off-peak"
            lines.append(DeepSeekPricing.meters(currentModelId)
                ? "Session \(cost) at \(mode) DeepSeek prices"
                : "Session \(cost)")
        }
        if let balance {
            lines.append("Balance \(DeepSeekAccount.format(balance)) (topped up \(String(format: "%.2f", balance.toppedUp)), granted \(String(format: "%.2f", balance.granted)))")
        }
        return lines.joined(separator: "\n")
    }

    /// Pulls tokens/context from pi and, at most once a minute, the account balance.
    func refreshUsage(forceBalance: Bool = false) {
        guard let controller else { return }
        Task {
            if let fresh = try? await controller.stats() {
                stats = fresh
            }
        }
        refreshBalance(force: forceBalance)
    }

    func refreshBalance(force: Bool = false) {
        if !force, let at = balanceFetchedAt, Date().timeIntervalSince(at) < 60 { return }
        guard DeepSeekAccount.apiKey() != nil else { return }
        guard balanceTask == nil else { return }
        balanceFetchedAt = Date()
        balanceTask = Task { [weak self] in
            let fetched = await DeepSeekAccount.fetchBalance()
            await MainActor.run {
                guard let self else { return }
                if let fetched { self.balance = fetched }
                self.balanceTask = nil
            }
        }
    }

    func startUsageTimer() {
        usageTimer?.invalidate()
        // The TUI extension refreshes the balance every minute; keep the same rhythm.
        usageTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshUsage()
                // Keeps the offpeak runner away from the session that is open here.
                self?.writeSessionLease()
            }
        }
    }

    var modelsByProvider: [(provider: String, models: [ModelOption])] {
        Dictionary(grouping: models, by: \.provider)
            .map { (provider: $0.key, models: $0.value.sorted { $0.name < $1.name }) }
            .sorted { $0.provider < $1.provider }
    }

    func selectModel(_ model: ModelOption) {
        guard let controller else { return }
        Task {
            do {
                try await controller.setModel(provider: model.provider, modelId: model.id)
                await refreshState()
                status = "Model → \(model.name)"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func selectThinkingLevel(_ level: String) {
        guard let controller else { return }
        Task {
            do {
                try await controller.setThinkingLevel(level)
                await refreshState()
                status = "Thinking → \(level)"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func clearQueue() {
        guard let controller else { return }
        Task {
            do {
                let cleared = try await controller.clearQueue()
                queue = QueueSnapshot()
                status = cleared.total > 0 ? "Cleared \(cleared.total) queued message(s)" : "Queue already empty"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func compactContext() {
        guard let controller, !isStreaming else { return }
        status = "Compacting…"
        Task {
            do {
                try await controller.compact()
                status = "Context compacted"
                await reloadMessages()
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func toggleAutoCompaction() {
        guard let controller else { return }
        let next = !autoCompaction
        Task {
            do {
                try await controller.setAutoCompaction(next)
                autoCompaction = next
                status = "Auto-compaction \(next ? "on" : "off")"
            } catch {
                status = error.localizedDescription
            }
        }
    }
}
