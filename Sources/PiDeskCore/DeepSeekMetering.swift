import Foundation

/// DeepSeek official pricing in CNY plus the account balance endpoint.
///
/// Ported from the `pi-open-tui` extension so the numbers in Pi Desk match what the
/// TUI footer shows: peak prices from the official table, off-peak is exactly half,
/// and the session cost is computed here rather than from pi's USD `cost` field.
public struct DeepSeekPrice: Equatable, Sendable {
    /// Yuan per 1M tokens, cache-hit input (peak).
    public let cacheHit: Double
    /// Yuan per 1M tokens, cache-miss input (peak).
    public let cacheMiss: Double
    /// Yuan per 1M tokens, output (peak).
    public let output: Double
    public let label: String
}

public enum DeepSeekPricing {
    /// Peak prices, yuan per 1M tokens.
    public static let peakPrices: [String: DeepSeekPrice] = [
        "deepseek-v4-flash": DeepSeekPrice(cacheHit: 0.10, cacheMiss: 3.0, output: 9.0, label: "Flash"),
        "deepseek-v4-flash-vision-exp": DeepSeekPrice(cacheHit: 0.10, cacheMiss: 3.0, output: 9.0, label: "Vision"),
        "deepseek-v4-pro": DeepSeekPrice(cacheHit: 0.30, cacheMiss: 9.0, output: 27.0, label: "Pro"),
    ]
    public static let fallback = DeepSeekPrice(cacheHit: 0.10, cacheMiss: 3.0, output: 9.0, label: "Flash")

    /// Beijing peak hours: Mon–Fri 09:00–12:00 and 14:00–18:00.
    public static func isPeakHour(_ now: Date = Date()) -> Bool {
        let beijing = now.addingTimeInterval(8 * 3600)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: beijing)
        let weekday = parts.weekday ?? 1 // 1 = Sunday
        if weekday == 1 || weekday == 7 { return false }
        let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return (minutes >= 9 * 60 && minutes < 12 * 60) || (minutes >= 14 * 60 && minutes < 18 * 60)
    }

    public static func price(modelId: String?, now: Date = Date()) -> DeepSeekPrice {
        let id = (modelId ?? "").lowercased()
        // Longest match wins: "deepseek-v4-flash-vision-exp" also contains
        // "deepseek-v4-flash", and the shorter key would shadow the vision row.
        let peak = peakPrices
            .filter { id.contains($0.key) }
            .max { $0.key.count < $1.key.count }?
            .value ?? fallback
        guard !isPeakHour(now) else { return peak }
        return DeepSeekPrice(
            cacheHit: peak.cacheHit / 2,
            cacheMiss: peak.cacheMiss / 2,
            output: peak.output / 2,
            label: peak.label
        )
    }

    /// Session spend in yuan. `input` is uncached input (cache-miss price),
    /// `cacheRead` the discounted repeat input.
    public static func sessionCostCNY(
        input: Int,
        cacheRead: Int,
        output: Int,
        modelId: String?,
        now: Date = Date()
    ) -> Double {
        let price = price(modelId: modelId, now: now)
        return (Double(input) * price.cacheMiss + Double(cacheRead) * price.cacheHit + Double(output) * price.output)
            / 1_000_000
    }

    /// True when the model is billed with the table above.
    public static func meters(_ modelId: String?) -> Bool {
        (modelId ?? "").lowercased().contains("deepseek")
    }
}

// MARK: - Balance

public struct DeepSeekBalance: Equatable, Sendable {
    public let total: Double
    public let granted: Double
    public let toppedUp: Double
    public let currency: String
    public let isAvailable: Bool

    public var symbol: String { currency == "CNY" ? "¥" : "$" }
}

public enum DeepSeekAccount {
    /// API key: `DEEPSEEK_API_KEY` first, then pi's stored credentials.
    public static func apiKey(
        env: [String: String] = ProcessInfo.processInfo.environment,
        authPath: URL? = nil
    ) -> String? {
        if let key = env["DEEPSEEK_API_KEY"], !key.isEmpty { return key }
        let path = authPath ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".pi/agent/auth.json")
        guard let data = try? Data(contentsOf: path),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let deepseek = root["deepseek"] as? [String: Any],
              let key = deepseek["key"] as? String,
              !key.isEmpty
        else { return nil }
        return key
    }

    /// Parses `GET /user/balance`; the CNY entry wins, otherwise the first one.
    public static func parseBalance(_ data: Data) -> DeepSeekBalance? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let infos = (root["balance_infos"] as? [[String: Any]]) ?? []
        guard let chosen = infos.first(where: { ($0["currency"] as? String) == "CNY" }) ?? infos.first
        else { return nil }
        func number(_ key: String) -> Double {
            if let text = chosen[key] as? String, let value = Double(text) { return value }
            return (chosen[key] as? Double) ?? 0
        }
        return DeepSeekBalance(
            total: number("total_balance"),
            granted: number("granted_balance"),
            toppedUp: number("topped_up_balance"),
            currency: (chosen["currency"] as? String) ?? "CNY",
            isAvailable: (root["is_available"] as? Bool) ?? true
        )
    }

    public static func format(_ balance: DeepSeekBalance?) -> String {
        guard let balance else { return "" }
        return "\(balance.symbol)\(String(format: "%.2f", balance.total))"
    }

    public static func formatCost(_ yuan: Double) -> String {
        // Four decimals: a single DeepSeek turn costs fractions of a cent.
        "¥\(String(format: "%.4f", yuan))"
    }

    /// Fetches the balance. Failures return nil: the bar simply hides the figure.
    public static func fetchBalance(
        session: URLSession = .shared,
        timeout: TimeInterval = 5
    ) async -> DeepSeekBalance? {
        guard let key = apiKey() else { return nil }
        var request = URLRequest(url: URL(string: "https://api.deepseek.com/user/balance")!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = timeout
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return parseBalance(data)
    }
}
