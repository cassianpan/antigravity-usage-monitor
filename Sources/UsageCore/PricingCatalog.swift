import Foundation

public struct ModelPrice: Sendable, Equatable {
    /// USD per 1,000,000 uncached input tokens.
    public let inputPerMillion: Double
    /// USD per 1,000,000 cached read tokens.
    public let cacheReadPerMillion: Double
    /// USD per 1,000,000 output tokens (thinking tokens billed at output rate).
    public let outputPerMillion: Double
    /// Optional prompt-length threshold (uncached + cacheRead) where long-context pricing kicks in.
    public let longContextThreshold: Int?
    /// Long-context USD/1M rates applied when a single request exceeds `longContextThreshold`.
    public let longInputPerMillion: Double?
    public let longCacheReadPerMillion: Double?
    public let longOutputPerMillion: Double?

    public init(
        inputPerMillion: Double,
        cacheReadPerMillion: Double,
        outputPerMillion: Double,
        longContextThreshold: Int? = nil,
        longInputPerMillion: Double? = nil,
        longCacheReadPerMillion: Double? = nil,
        longOutputPerMillion: Double? = nil
    ) {
        self.inputPerMillion = inputPerMillion
        self.cacheReadPerMillion = cacheReadPerMillion
        self.outputPerMillion = outputPerMillion
        self.longContextThreshold = longContextThreshold
        self.longInputPerMillion = longInputPerMillion
        self.longCacheReadPerMillion = longCacheReadPerMillion
        self.longOutputPerMillion = longOutputPerMillion
    }

    public func effectiveRates(requestTotalInput: Int) -> (input: Double, cacheRead: Double, output: Double) {
        if let threshold = longContextThreshold,
           requestTotalInput > threshold,
           let li = longInputPerMillion,
           let lc = longCacheReadPerMillion,
           let lo = longOutputPerMillion {
            return (li, lc, lo)
        }
        return (inputPerMillion, cacheReadPerMillion, outputPerMillion)
    }

    public func costUSD(uncachedInput: Int, cacheRead: Int, output: Int) -> Double {
        let rates = effectiveRates(requestTotalInput: uncachedInput + cacheRead)
        let inputCost = Double(uncachedInput) * rates.input / 1_000_000.0
        let cacheCost = Double(cacheRead) * rates.cacheRead / 1_000_000.0
        let outputCost = Double(output) * rates.output / 1_000_000.0
        return inputCost + cacheCost + outputCost
    }

    public func cacheSavingsUSD(cacheRead: Int, uncachedInput: Int = 0) -> Double {
        guard cacheRead > 0 else { return 0 }
        let rates = effectiveRates(requestTotalInput: uncachedInput + cacheRead)
        let savedPerMillion = max(0, rates.input - rates.cacheRead)
        return Double(cacheRead) * savedPerMillion / 1_000_000.0
    }
}

/// Pricing lookup handle backed either by the process-wide live `ModelCatalogRegistry` (`.default`)
/// or by a pinned immutable `CompiledModelCatalog` snapshot (for consistent single-pass aggregation & tests).
public struct PricingCatalog: Sendable {
    private enum Backing: Sendable {
        case live
        case fixed(CompiledModelCatalog)
    }

    public static let `default` = PricingCatalog()

    private let backing: Backing

    public init() {
        self.backing = .live
    }

    public init(catalog: CompiledModelCatalog) {
        self.backing = .fixed(catalog)
    }

    /// Captures a single immutable `CompiledModelCatalog` snapshot to keep an entire refresh/aggregation
    /// pass consistent across pricing, family classification, enum lookup, and routing analysis.
    public func resolveSnapshot() -> CompiledModelCatalog {
        switch backing {
        case .live:
            return ModelCatalogRegistry.shared.current
        case .fixed(let catalog):
            return catalog
        }
    }

    /// Normalizes model identifiers (handling `models/` prefixes, `Orchestrator (...)`, `-n`,
    /// 8-digit release dates like `20250514`, effort tiers, and hyphen/version variants)
    /// into a canonical lowercase space-separated key used for pricing lookups.
    public static func normalizePricingKey(_ rawModel: String) -> String {
        ModelCatalogRegistry.shared.current.normalizePricingKey(rawModel)
    }

    public func normalizePricingKey(_ rawModel: String) -> String {
        resolveSnapshot().normalizePricingKey(rawModel)
    }

    /// Returns true when the model belongs to the Gemini 4 series
    /// (including codename aliases such as Neon, Hydrogen, Helium, Carbon, and Argon).
    public static func isGemini4Model(_ rawModel: String?) -> Bool {
        ModelCatalogRegistry.shared.current.isGemini4Model(rawModel)
    }

    public func isGemini4Model(_ rawModel: String?) -> Bool {
        resolveSnapshot().isGemini4Model(rawModel)
    }

    /// Returns true when the model belongs to the Gemini quota bucket (excluding Claude / GPT / o-series 3P models).
    public static func isGeminiQuotaFamily(_ rawModel: String) -> Bool {
        ModelCatalogRegistry.shared.current.isGeminiQuotaFamily(rawModel)
    }

    public func isGeminiQuotaFamily(_ rawModel: String) -> Bool {
        resolveSnapshot().isGeminiQuotaFamily(rawModel)
    }

    /// Returns published API list pricing (USD / 1M tokens) at the given timestamp, or `nil` for unknown models (Decision D5).
    public func price(for model: String, at date: Date = Date()) -> ModelPrice? {
        resolveSnapshot().price(for: model, at: date)
    }

    public static func displayName(for rawModel: String) -> String {
        let trimmed = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Unknown" }
        if trimmed.contains(" ") {
            return trimmed
        }
        let parts = trimmed.split(separator: "-")
        var rendered: [String] = []
        var i = 0
        while i < parts.count {
            let part = String(parts[i])
            let lower = part.lowercased()
            if i + 1 < parts.count,
               part.allSatisfy(\.isNumber),
               parts[i + 1].allSatisfy(\.isNumber),
               parts[i + 1].count == 1 {
                rendered.append("\(part).\(parts[i + 1])")
                i += 2
            } else if lower == "gpt" {
                rendered.append("GPT")
                i += 1
            } else if lower == "xhigh" {
                rendered.append("XHigh")
                i += 1
            } else if lower.hasPrefix("o"), lower.dropFirst().allSatisfy(\.isNumber), lower.count >= 2 {
                rendered.append(lower)
                i += 1
            } else {
                rendered.append(part.prefix(1).uppercased() + part.dropFirst())
                i += 1
            }
        }
        return rendered.joined(separator: " ")
    }
}
