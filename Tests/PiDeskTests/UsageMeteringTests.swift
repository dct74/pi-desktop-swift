import Foundation
import Testing
@testable import PiDeskCore

@Suite("deepseek metering")
struct DeepSeekMeteringTests {
    /// 2026-11-30 02:30 UTC = Monday 10:30 Beijing (peak).
    private let peak = Date(timeIntervalSince1970: 1_796_005_800)

    @Test("peak hours are Beijing Mon-Fri 09-12 and 14-18")
    func peakHours() {
        #expect(DeepSeekPricing.isPeakHour(peak))
        // Same day, 12:30 Beijing — midday gap is off-peak.
        #expect(!DeepSeekPricing.isPeakHour(peak.addingTimeInterval(2 * 3600)))
        // 19:00 Beijing.
        #expect(!DeepSeekPricing.isPeakHour(peak.addingTimeInterval(8.5 * 3600)))
        // Saturday 10:30 Beijing.
        #expect(!DeepSeekPricing.isPeakHour(peak.addingTimeInterval(5 * 24 * 3600)))
    }

    @Test("off-peak prices are half of peak")
    func offPeakHalves() {
        let peakPrice = DeepSeekPricing.price(modelId: "deepseek-v4-pro", now: peak)
        #expect(peakPrice.cacheMiss == 9.0)
        let off = DeepSeekPricing.price(modelId: "deepseek-v4-pro", now: peak.addingTimeInterval(2 * 3600))
        #expect(off.cacheMiss == 4.5)
        #expect(off.cacheHit == 0.15)
        #expect(off.output == 13.5)
    }

    @Test("unknown models fall back to the flash price")
    func fallbackPrice() {
        let price = DeepSeekPricing.price(modelId: "deepseek-something-new", now: peak)
        #expect(price == DeepSeekPricing.fallback)
        #expect(DeepSeekPricing.price(modelId: nil, now: peak).label == "Flash")
    }

    @Test("session cost uses cache-miss for input and cache-hit for repeats")
    func cost() {
        // 1M uncached input at 3.0 + 1M cached at 0.1 + 1M output at 9.0.
        let yuan = DeepSeekPricing.sessionCostCNY(
            input: 1_000_000, cacheRead: 1_000_000, output: 1_000_000,
            modelId: "deepseek-v4-flash", now: peak
        )
        #expect(abs(yuan - 12.1) < 0.0001)
        // Empty usage costs nothing.
        #expect(DeepSeekPricing.sessionCostCNY(input: 0, cacheRead: 0, output: 0, modelId: nil, now: peak) == 0)
    }

    @Test("only deepseek models are priced with this table")
    func modelDetection() {
        #expect(DeepSeekPricing.meters("deepseek-v4-pro"))
        #expect(!DeepSeekPricing.meters("claude-sonnet-4"))
        #expect(!DeepSeekPricing.meters(nil))
    }

    @Test("cost and balance formatting")
    func formatting() {
        #expect(DeepSeekAccount.formatCost(0.04321) == "¥0.0432")
        let balance = DeepSeekBalance(total: 366.45, granted: 0, toppedUp: 366.45, currency: "CNY", isAvailable: true)
        #expect(DeepSeekAccount.format(balance) == "¥366.45")
        #expect(DeepSeekAccount.format(nil) == "")
    }
}

@Suite("deepseek balance")
struct DeepSeekBalanceTests {
    private let payload = """
    {"is_available":true,"balance_infos":[
      {"currency":"USD","total_balance":"9.99","granted_balance":"0.00","topped_up_balance":"9.99"},
      {"currency":"CNY","total_balance":"366.45","granted_balance":"1.50","topped_up_balance":"364.95"}]}
    """

    @Test("the CNY entry wins over other currencies")
    func prefersCNY() throws {
        let balance = try #require(DeepSeekAccount.parseBalance(Data(payload.utf8)))
        #expect(balance.currency == "CNY")
        #expect(balance.total == 366.45)
        #expect(balance.granted == 1.50)
        #expect(balance.toppedUp == 364.95)
        #expect(balance.isAvailable)
        #expect(balance.symbol == "¥")
    }

    @Test("malformed or empty payloads yield nil")
    func badPayloads() {
        #expect(DeepSeekAccount.parseBalance(Data("not json".utf8)) == nil)
        #expect(DeepSeekAccount.parseBalance(Data(#"{"balance_infos":[]}"#.utf8)) == nil)
    }

    @Test("the API key comes from the environment first, then auth.json")
    func keyLookup() throws {
        #expect(DeepSeekAccount.apiKey(env: ["DEEPSEEK_API_KEY": "sk-env"]) == "sk-env")

        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let auth = dir.appendingPathComponent("auth.json")
        try Data(#"{"deepseek":{"key":"sk-file","type":"api_key"}}"#.utf8).write(to: auth)
        #expect(DeepSeekAccount.apiKey(env: [:], authPath: auth) == "sk-file")
        #expect(DeepSeekAccount.apiKey(env: [:], authPath: dir.appendingPathComponent("missing.json")) == nil)
        try? FileManager.default.removeItem(at: dir)
    }
}

@Suite("usage stats")
struct SessionStatsTests {
    @Test("get_session_stats is parsed, including a null context percentage")
    func parsesStats() {
        let data: [String: Any] = [
            "tokens": ["input": 12_000, "output": 3_400, "cacheRead": 96_000, "cacheWrite": 500, "total": 111_900],
            "cost": 0.1834,
            "contextUsage": ["tokens": 23_400, "contextWindow": 128_000, "percent": 18.28],
        ]
        let stats = ProtocolParsers.sessionStats(from: data)
        #expect(stats.input == 12_000)
        #expect(stats.output == 3_400)
        #expect(stats.promptTokens == 108_500)
        #expect(stats.contextTokens == 23_400)
        #expect(stats.contextWindow == 128_000)
        #expect(abs((stats.contextPercent ?? 0) - 18.28) < 0.001)
        let rate = try? #require(stats.cacheHitRate)
        #expect(abs((rate ?? 0) - 96_000.0 / 108_500.0) < 0.0001)
    }

    @Test("missing cache activity reports no hit rate, unknown percent is nil")
    func emptyOrUnknown() {
        let stats = ProtocolParsers.sessionStats(from: [
            "tokens": ["input": 10, "output": 5, "cacheRead": 0, "cacheWrite": 0, "total": 15],
            "cost": 0,
            "contextUsage": ["tokens": 0, "contextWindow": 128_000, "percent": NSNull()],
        ])
        #expect(stats.cacheHitRate == nil)
        #expect(stats.contextPercent == nil)
        #expect(stats.contextWindow == 128_000)
    }
}
