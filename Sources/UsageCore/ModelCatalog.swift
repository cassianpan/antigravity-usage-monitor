import Foundation
import os
import Synchronization

public enum ModelCatalogValidationError: Error, LocalizedError, Sendable, Equatable {
    case payloadTooLarge(Int)
    case invalidJSON(String)
    case unsupportedVersion(Int)
    case revisionTooOld(candidate: Int, minimum: Int)
    case sameRevisionConflict(Int)
    case invalidCutoff(String)
    case insufficientRules(Int)
    case invalidRule(String)
    case invalidPrice(String)
    case invalidModelEnum(String)
    case invalidRoutingFamily(String)
    case parityCheckFailed(String)

    public var errorDescription: String? {
        switch self {
        case .payloadTooLarge(let bytes):
            return "Catalog payload too large (\(bytes) bytes)"
        case .invalidJSON(let detail):
            return "Invalid catalog JSON: \(detail)"
        case .unsupportedVersion(let version):
            return "Unsupported catalog schema version: \(version)"
        case .revisionTooOld(let candidate, let minimum):
            return "Catalog revision \(candidate) is older than minimum required \(minimum)"
        case .sameRevisionConflict(let revision):
            return "Catalog revision \(revision) conflicts with currently active catalog content"
        case .invalidCutoff(let key):
            return "Invalid cutoff timestamp for key \(key)"
        case .insufficientRules(let count):
            return "Catalog contains too few pricing rules (\(count))"
        case .invalidRule(let detail):
            return "Invalid pricing rule: \(detail)"
        case .invalidPrice(let detail):
            return "Invalid model price: \(detail)"
        case .invalidModelEnum(let detail):
            return "Invalid model enum mapping: \(detail)"
        case .invalidRoutingFamily(let detail):
            return "Invalid routing family definition: \(detail)"
        case .parityCheckFailed(let detail):
            return "Catalog parity self-check failed: \(detail)"
        }
    }
}

public struct RoutingFamilyDefinition: Codable, Sendable, Equatable {
    public let family: String
    public let label: String
    public let tierGroup: String
    public let familyRank: Int
    public let reasoningByDefault: Bool
    public let matchKeys: [String]
    public let orchestratorShortKeys: [String]?

    public init(
        family: String,
        label: String,
        tierGroup: String,
        familyRank: Int,
        reasoningByDefault: Bool,
        matchKeys: [String],
        orchestratorShortKeys: [String]? = nil
    ) {
        self.family = family
        self.label = label
        self.tierGroup = tierGroup
        self.familyRank = familyRank
        self.reasoningByDefault = reasoningByDefault
        self.matchKeys = matchKeys
        self.orchestratorShortKeys = orchestratorShortKeys
    }
}

public struct ModelCatalogDocument: Codable, Sendable, Equatable {
    public struct RuleMatch: Codable, Sendable, Equatable {
        public let anyContains: [String]?
        public let anyPrefix: [String]?
        public let allTokens: [String]?
        public let anyToken: [String]?
        public let exactOrSpacePrefix: String?
    }

    public struct PricePayload: Codable, Sendable, Equatable {
        public let inputPerMillion: Double
        public let cacheReadPerMillion: Double
        public let outputPerMillion: Double
        public let longContextThreshold: Int?
        public let longInputPerMillion: Double?
        public let longCacheReadPerMillion: Double?
        public let longOutputPerMillion: Double?
    }

    public struct Rule: Codable, Sendable, Equatable {
        public let id: String
        public let match: RuleMatch
        public let price: PricePayload?
        public let cutoff: String?
        public let priceBefore: PricePayload?
        public let priceAfter: PricePayload?
    }

    public struct ParityCase: Codable, Sendable, Equatable {
        public let model: String
        public let at: String
        public let unpriced: Bool?
        public let input: Double?
        public let cacheRead: Double?
        public let output: Double?
        public let longContextThreshold: Int?
        public let longInput: Double?
        public let longCacheRead: Double?
        public let longOutput: Double?
    }

    public let version: Int
    public let revision: Int?
    public let cutoffs: [String: String]
    public let leadingNoise: [String]
    public let trailingNoise: [String]
    public let gemini4Keywords: [String]?
    public let gemini4Codenames: [String: String]
    public let modelEnums: [String: String]
    public let routingFamilies: [RoutingFamilyDefinition]?
    public let rules: [Rule]
    public let parityCases: [ParityCase]?
}

/// Immutable compiled snapshot of `shared/pricing-catalog.json` driving pricing,
/// Gemini 4 / quota family classification, Orchestrator `modelEnums`, and routing identities.
/// Each snapshot owns its own bounded `keyCache` so hot-swapping automatically discards stale keys.
public final class CompiledModelCatalog: @unchecked Sendable {
    public static let supportedSchemaVersion = 1
    public static let maxPayloadBytes = 512 * 1024
    public static let minimumProductionRulesCount = 10
    public static let minimumProductionEnumsCount = 10
    public static let minimumProductionParityCasesCount = 10
    public static let maxAllowedRatePerMillion = 10_000.0

    struct CompiledRule: Sendable {
        let id: String
        let anyContains: [String]?
        let anyPrefix: [String]?
        let allTokens: [String]?
        let anyToken: [String]?
        let exactOrSpacePrefix: String?
        let staticPrice: ModelPrice?
        let cutoffEpoch: TimeInterval?
        let priceBefore: ModelPrice?
        let priceAfter: ModelPrice?

        func matches(key: String, tokens: Set<String>) -> Bool {
            if let anyContains, !anyContains.contains(where: { key.contains($0) }) {
                return false
            }
            if let anyPrefix, !anyPrefix.contains(where: { key.hasPrefix($0) }) {
                return false
            }
            if let allTokens, !allTokens.allSatisfy({ tokens.contains($0) }) {
                return false
            }
            if let anyToken, !anyToken.contains(where: { tokens.contains($0) }) {
                return false
            }
            if let exactOrSpacePrefix,
               key != exactOrSpacePrefix,
               !key.hasPrefix("\(exactOrSpacePrefix) ") {
                return false
            }
            return true
        }

        func resolvedPrice(at timestamp: TimeInterval) -> ModelPrice? {
            if let cutoffEpoch, let priceBefore, let priceAfter {
                return timestamp >= cutoffEpoch ? priceAfter : priceBefore
            }
            return staticPrice
        }
    }

    public let version: Int
    public let revision: Int
    public let generation: UInt64
    public let leadingNoise: Set<String>
    public let trailingNoise: Set<String>
    public let gemini4Keywords: [String]
    public let gemini4Codenames: [String: String]
    public let modelEnums: [Int: String]
    public let modelEnumValues: Set<String>
    public let routingFamiliesById: [String: RoutingFamilyDefinition]
    public let routingFamilyByMatchKey: [String: RoutingFamilyDefinition]
    public let routingFamilyByOrchestratorShortKey: [String: RoutingFamilyDefinition]
    let rules: [CompiledRule]
    public let rawData: Data
    public let canonicalData: Data

    private let keyCache = OSAllocatedUnfairLock(initialState: [String: String]())

    private static let ignorableRoutingModifiers: Set<String> = [
        "tiered", "preview", "latest", "trial", "exp", "max", "n",
    ]

    private init(
        version: Int,
        revision: Int,
        generation: UInt64,
        leadingNoise: Set<String>,
        trailingNoise: Set<String>,
        gemini4Keywords: [String],
        gemini4Codenames: [String: String],
        modelEnums: [Int: String],
        routingFamiliesById: [String: RoutingFamilyDefinition],
        routingFamilyByMatchKey: [String: RoutingFamilyDefinition],
        routingFamilyByOrchestratorShortKey: [String: RoutingFamilyDefinition],
        rules: [CompiledRule],
        rawData: Data,
        canonicalData: Data
    ) {
        self.version = version
        self.revision = revision
        self.generation = generation
        self.leadingNoise = leadingNoise
        self.trailingNoise = trailingNoise
        self.gemini4Keywords = gemini4Keywords
        self.gemini4Codenames = gemini4Codenames
        self.modelEnums = modelEnums
        self.modelEnumValues = Set(modelEnums.values)
        self.routingFamiliesById = routingFamiliesById
        self.routingFamilyByMatchKey = routingFamilyByMatchKey
        self.routingFamilyByOrchestratorShortKey = routingFamilyByOrchestratorShortKey
        self.rules = rules
        self.rawData = rawData
        self.canonicalData = canonicalData
    }

    func withGeneration(_ newGeneration: UInt64) -> CompiledModelCatalog {
        CompiledModelCatalog(
            version: version,
            revision: revision,
            generation: newGeneration,
            leadingNoise: leadingNoise,
            trailingNoise: trailingNoise,
            gemini4Keywords: gemini4Keywords,
            gemini4Codenames: gemini4Codenames,
            modelEnums: modelEnums,
            routingFamiliesById: routingFamiliesById,
            routingFamilyByMatchKey: routingFamilyByMatchKey,
            routingFamilyByOrchestratorShortKey: routingFamilyByOrchestratorShortKey,
            rules: rules,
            rawData: rawData,
            canonicalData: canonicalData
        )
    }

    // MARK: - Validation & Compilation

    public static func compile(
        from data: Data,
        minimumRevision: Int = 0,
        generation: UInt64 = 1,
        requireCompleteProductionCatalog: Bool = true,
        fallbackRoutingFamilies: [RoutingFamilyDefinition]? = nil
    ) throws -> CompiledModelCatalog {
        guard data.count <= maxPayloadBytes else {
            throw ModelCatalogValidationError.payloadTooLarge(data.count)
        }

        let doc: ModelCatalogDocument
        let canonicalData: Data
        do {
            let rawObj = try JSONSerialization.jsonObject(with: data, options: [])
            guard let rawDict = rawObj as? [String: Any] else {
                throw ModelCatalogValidationError.invalidJSON("Catalog root must be a JSON object")
            }
            for optionalKey in ["revision", "gemini4Keywords", "routingFamilies", "parityCases"] {
                if let val = rawDict[optionalKey], val is NSNull {
                    if optionalKey == "routingFamilies" {
                        throw ModelCatalogValidationError.invalidRoutingFamily("\(optionalKey) must not be null")
                    }
                    throw ModelCatalogValidationError.invalidJSON("\(optionalKey) must not be null")
                }
            }
            doc = try JSONDecoder().decode(ModelCatalogDocument.self, from: data)
            canonicalData = try JSONSerialization.data(withJSONObject: rawObj, options: [.sortedKeys])
        } catch let validationError as ModelCatalogValidationError {
            throw validationError
        } catch {
            throw ModelCatalogValidationError.invalidJSON(error.localizedDescription)
        }

        guard doc.version == supportedSchemaVersion else {
            throw ModelCatalogValidationError.unsupportedVersion(doc.version)
        }

        let rev = doc.revision ?? 0
        guard rev >= 0, rev >= minimumRevision else {
            throw ModelCatalogValidationError.revisionTooOld(candidate: rev, minimum: minimumRevision)
        }

        var cutoffEpochs: [String: TimeInterval] = [:]
        for (key, iso) in doc.cutoffs {
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty, let date = ISO8601DateParser.parse(iso) else {
                throw ModelCatalogValidationError.invalidCutoff(key)
            }
            cutoffEpochs[trimmedKey] = date.timeIntervalSince1970
        }

        if requireCompleteProductionCatalog, doc.rules.count < minimumProductionRulesCount {
            throw ModelCatalogValidationError.insufficientRules(doc.rules.count)
        }
        guard !doc.rules.isEmpty else {
            throw ModelCatalogValidationError.insufficientRules(0)
        }

        var compiledRules: [CompiledRule] = []
        compiledRules.reserveCapacity(doc.rules.count)
        for rule in doc.rules {
            let ruleId = rule.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ruleId.isEmpty else {
                throw ModelCatalogValidationError.invalidRule("empty rule id")
            }

            let anyContains = try validateNonEmptyLowercasedList(rule.match.anyContains, field: "\(ruleId).anyContains")
            let anyPrefix = try validateNonEmptyLowercasedList(rule.match.anyPrefix, field: "\(ruleId).anyPrefix")
            let allTokens = try validateNonEmptyLowercasedList(rule.match.allTokens, field: "\(ruleId).allTokens")
            let anyToken = try validateNonEmptyLowercasedList(rule.match.anyToken, field: "\(ruleId).anyToken")
            let exactOrSpacePrefix: String?
            if let rawExact = rule.match.exactOrSpacePrefix {
                let norm = rawExact.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !norm.isEmpty else {
                    throw ModelCatalogValidationError.invalidRule("\(ruleId).exactOrSpacePrefix is empty")
                }
                exactOrSpacePrefix = norm
            } else {
                exactOrSpacePrefix = nil
            }

            guard anyContains != nil || anyPrefix != nil || allTokens != nil || anyToken != nil || exactOrSpacePrefix != nil else {
                throw ModelCatalogValidationError.invalidRule("\(ruleId) has no match criteria")
            }

            if let cutoffKey = rule.cutoff {
                guard let epoch = cutoffEpochs[cutoffKey] else {
                    throw ModelCatalogValidationError.invalidCutoff("\(ruleId):\(cutoffKey)")
                }
                guard let beforePayload = rule.priceBefore, let afterPayload = rule.priceAfter else {
                    throw ModelCatalogValidationError.invalidRule("\(ruleId) missing priceBefore/priceAfter for cutoff \(cutoffKey)")
                }
                let before = try validatePrice(beforePayload, context: "\(ruleId).priceBefore")
                let after = try validatePrice(afterPayload, context: "\(ruleId).priceAfter")
                compiledRules.append(
                    CompiledRule(
                        id: ruleId,
                        anyContains: anyContains,
                        anyPrefix: anyPrefix,
                        allTokens: allTokens,
                        anyToken: anyToken,
                        exactOrSpacePrefix: exactOrSpacePrefix,
                        staticPrice: nil,
                        cutoffEpoch: epoch,
                        priceBefore: before,
                        priceAfter: after
                    )
                )
            } else {
                guard let staticPayload = rule.price else {
                    throw ModelCatalogValidationError.invalidRule("\(ruleId) missing price")
                }
                let staticPrice = try validatePrice(staticPayload, context: "\(ruleId).price")
                compiledRules.append(
                    CompiledRule(
                        id: ruleId,
                        anyContains: anyContains,
                        anyPrefix: anyPrefix,
                        allTokens: allTokens,
                        anyToken: anyToken,
                        exactOrSpacePrefix: exactOrSpacePrefix,
                        staticPrice: staticPrice,
                        cutoffEpoch: nil,
                        priceBefore: nil,
                        priceAfter: nil
                    )
                )
            }
        }

        var parsedEnums: [Int: String] = [:]
        parsedEnums.reserveCapacity(doc.modelEnums.count)
        for (rawKey, rawValue) in doc.modelEnums {
            guard let intKey = Int(rawKey), intKey > 0, String(intKey) == rawKey else {
                throw ModelCatalogValidationError.invalidModelEnum("invalid enum key \(rawKey)")
            }
            let trimmedVal = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeModelEnumValue(trimmedVal) else {
                throw ModelCatalogValidationError.invalidModelEnum("unsafe enum label for \(rawKey)")
            }
            parsedEnums[intKey] = trimmedVal
        }
        if requireCompleteProductionCatalog, parsedEnums.count < minimumProductionEnumsCount {
            throw ModelCatalogValidationError.invalidModelEnum("too few modelEnums (\(parsedEnums.count))")
        }

        var leading = Set<String>()
        for rawItem in doc.leadingNoise {
            let trimmed = rawItem.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else {
                throw ModelCatalogValidationError.invalidJSON("leadingNoise contains empty entry")
            }
            leading.insert(trimmed)
        }
        if requireCompleteProductionCatalog, leading.isEmpty {
            throw ModelCatalogValidationError.invalidJSON("leadingNoise must be non-empty")
        }

        var trailing = Set<String>()
        for rawItem in doc.trailingNoise {
            let trimmed = rawItem.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else {
                throw ModelCatalogValidationError.invalidJSON("trailingNoise contains empty entry")
            }
            trailing.insert(trimmed)
        }
        if requireCompleteProductionCatalog, trailing.isEmpty {
            throw ModelCatalogValidationError.invalidJSON("trailingNoise must be non-empty")
        }

        var codenames: [String: String] = [:]
        for (k, v) in doc.gemini4Codenames {
            let nk = k.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let nv = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !nk.isEmpty, !nv.isEmpty else {
                throw ModelCatalogValidationError.invalidJSON("gemini4Codenames contains empty key or value")
            }
            codenames[nk] = nv
        }
        if requireCompleteProductionCatalog, codenames.isEmpty {
            throw ModelCatalogValidationError.invalidJSON("gemini4Codenames must be non-empty")
        }

        let keywords: [String]
        if let explicitKeywords = doc.gemini4Keywords {
            var cleaned: [String] = []
            for rawKw in explicitKeywords {
                let kw = rawKw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !kw.isEmpty else {
                    throw ModelCatalogValidationError.invalidJSON("gemini4Keywords contains empty entry")
                }
                cleaned.append(kw)
            }
            guard !cleaned.isEmpty else {
                throw ModelCatalogValidationError.invalidJSON("gemini4Keywords must not be empty when present")
            }
            keywords = cleaned
        } else {
            var derived = Set<String>(["neon", "hydrogen", "carbon", "argon", "helium"])
            for key in codenames.keys {
                if let last = key.split(separator: " ").last, last != "trial" {
                    derived.insert(String(last))
                }
            }
            keywords = derived.sorted()
        }

        let sourceFamilies = doc.routingFamilies ?? fallbackRoutingFamilies ?? []
        if requireCompleteProductionCatalog, doc.routingFamilies != nil, sourceFamilies.isEmpty {
            throw ModelCatalogValidationError.invalidRoutingFamily("routingFamilies is empty")
        }

        var familiesById: [String: RoutingFamilyDefinition] = [:]
        var familyByMatchKey: [String: RoutingFamilyDefinition] = [:]
        var familyByShortKey: [String: RoutingFamilyDefinition] = [:]

        for fam in sourceFamilies {
            let fid = fam.family.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = fam.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let group = fam.tierGroup.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fid.isEmpty, fid.count <= 64,
                  !label.isEmpty, label.count <= 64,
                  !group.isEmpty, group.count <= 32,
                  (-10_000...10_000).contains(fam.familyRank),
                  !fam.matchKeys.isEmpty else {
                throw ModelCatalogValidationError.invalidRoutingFamily("invalid family \(fam.family)")
            }
            let normalizedKeys = fam.matchKeys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            guard normalizedKeys.allSatisfy({ !$0.isEmpty }) else {
                throw ModelCatalogValidationError.invalidRoutingFamily("empty matchKey in \(fid)")
            }
            let normalizedShortKeys = fam.orchestratorShortKeys?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            if let normalizedShortKeys, !normalizedShortKeys.allSatisfy({ !$0.isEmpty }) {
                throw ModelCatalogValidationError.invalidRoutingFamily("empty orchestratorShortKey in \(fid)")
            }
            let cleanDef = RoutingFamilyDefinition(
                family: fid,
                label: label,
                tierGroup: group,
                familyRank: fam.familyRank,
                reasoningByDefault: fam.reasoningByDefault,
                matchKeys: normalizedKeys,
                orchestratorShortKeys: normalizedShortKeys
            )
            familiesById[fid] = cleanDef
            for mk in normalizedKeys {
                familyByMatchKey[mk] = cleanDef
            }
            if let normalizedShortKeys {
                for sk in normalizedShortKeys {
                    familyByShortKey[sk] = cleanDef
                }
            }
        }

        let compiled = CompiledModelCatalog(
            version: doc.version,
            revision: rev,
            generation: generation,
            leadingNoise: leading,
            trailingNoise: trailing,
            gemini4Keywords: keywords,
            gemini4Codenames: codenames,
            modelEnums: parsedEnums,
            routingFamiliesById: familiesById,
            routingFamilyByMatchKey: familyByMatchKey,
            routingFamilyByOrchestratorShortKey: familyByShortKey,
            rules: compiledRules,
            rawData: data,
            canonicalData: canonicalData
        )

        // Built-in parity self-check: reject remote/cached catalogs whose rules disagree with their own parityCases.
        if let parityCases = doc.parityCases, !parityCases.isEmpty {
            if requireCompleteProductionCatalog, parityCases.count < minimumProductionParityCasesCount {
                throw ModelCatalogValidationError.parityCheckFailed("too few parityCases (\(parityCases.count))")
            }
            for (idx, tc) in parityCases.enumerated() {
                guard let atDate = ISO8601DateParser.parse(tc.at) else {
                    throw ModelCatalogValidationError.parityCheckFailed("case #\(idx) invalid timestamp \(tc.at)")
                }
                let actual = compiled.price(for: tc.model, at: atDate)
                if tc.unpriced == true {
                    guard actual == nil else {
                        throw ModelCatalogValidationError.parityCheckFailed("case #\(idx) (\(tc.model)) expected unpriced")
                    }
                    continue
                }
                guard let actual,
                      let expectedInput = tc.input,
                      let expectedCacheRead = tc.cacheRead,
                      let expectedOutput = tc.output else {
                    throw ModelCatalogValidationError.parityCheckFailed("case #\(idx) (\(tc.model)) missing actual or expected price")
                }
                guard abs(actual.inputPerMillion - expectedInput) < 1e-9,
                      abs(actual.cacheReadPerMillion - expectedCacheRead) < 1e-9,
                      abs(actual.outputPerMillion - expectedOutput) < 1e-9,
                      actual.longContextThreshold == tc.longContextThreshold else {
                    throw ModelCatalogValidationError.parityCheckFailed("case #\(idx) (\(tc.model)) rate mismatch")
                }
                if tc.longContextThreshold != nil {
                    guard let li = tc.longInput,
                          let lc = tc.longCacheRead,
                          let lo = tc.longOutput,
                          abs((actual.longInputPerMillion ?? -1) - li) < 1e-9,
                          abs((actual.longCacheReadPerMillion ?? -1) - lc) < 1e-9,
                          abs((actual.longOutputPerMillion ?? -1) - lo) < 1e-9 else {
                        throw ModelCatalogValidationError.parityCheckFailed("case #\(idx) (\(tc.model)) long-context rate mismatch")
                    }
                }
            }
        } else if requireCompleteProductionCatalog {
            throw ModelCatalogValidationError.parityCheckFailed("missing parityCases in production catalog")
        }

        return compiled
    }

    private static func validateNonEmptyLowercasedList(_ list: [String]?, field: String) throws -> [String]? {
        guard let list else { return nil }
        guard !list.isEmpty else {
            throw ModelCatalogValidationError.invalidRule("\(field) is empty array")
        }
        let cleaned = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard cleaned.allSatisfy({ !$0.isEmpty }) else {
            throw ModelCatalogValidationError.invalidRule("\(field) contains empty entry")
        }
        return cleaned
    }

    private static func validatePrice(_ p: ModelCatalogDocument.PricePayload, context: String) throws -> ModelPrice {
        func isValidRate(_ v: Double) -> Bool {
            v.isFinite && v >= 0.0 && v <= maxAllowedRatePerMillion
        }
        guard isValidRate(p.inputPerMillion),
              isValidRate(p.cacheReadPerMillion),
              isValidRate(p.outputPerMillion) else {
            throw ModelCatalogValidationError.invalidPrice("\(context) base rate out of range")
        }
        if let threshold = p.longContextThreshold {
            guard threshold > 0,
                  let li = p.longInputPerMillion, isValidRate(li),
                  let lc = p.longCacheReadPerMillion, isValidRate(lc),
                  let lo = p.longOutputPerMillion, isValidRate(lo) else {
                throw ModelCatalogValidationError.invalidPrice("\(context) invalid long-context tier")
            }
            return ModelPrice(
                inputPerMillion: p.inputPerMillion,
                cacheReadPerMillion: p.cacheReadPerMillion,
                outputPerMillion: p.outputPerMillion,
                longContextThreshold: threshold,
                longInputPerMillion: li,
                longCacheReadPerMillion: lc,
                longOutputPerMillion: lo
            )
        }
        guard p.longInputPerMillion == nil,
              p.longCacheReadPerMillion == nil,
              p.longOutputPerMillion == nil else {
            throw ModelCatalogValidationError.invalidPrice("\(context) long rates set without threshold")
        }
        return ModelPrice(
            inputPerMillion: p.inputPerMillion,
            cacheReadPerMillion: p.cacheReadPerMillion,
            outputPerMillion: p.outputPerMillion
        )
    }

    private static func isSafeModelEnumValue(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 64 else { return false }
        for scalar in s.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x20 || v == 0x2E || v == 0x28 || v == 0x29 || v == 0x5F || v == 0x2D
            if !ok { return false }
        }
        return true
    }

    // MARK: - Pricing & Classification Queries

    public func normalizePricingKey(_ rawModel: String) -> String {
        if let cached = keyCache.withLock({ $0[rawModel] }) {
            return cached
        }
        let computed = computeNormalizedKey(rawModel)
        keyCache.withLock { cache in
            if cache.count >= 2048 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[rawModel] = computed
        }
        return computed
    }

    private func computeNormalizedKey(_ rawModel: String) -> String {
        let trimmed = rawModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return "" }

        var tokens = trimmed
            .split(whereSeparator: { ch in
                ch == "/" || ch == "-" || ch == "_" || ch == "(" || ch == ")" || ch.isWhitespace
            })
            .map(String.init)

        while let first = tokens.first, tokens.count > 1, leadingNoise.contains(first) {
            tokens.removeFirst()
        }

        while let last = tokens.last, tokens.count > 1 {
            let isEightDigitDate = last.count == 8 && last.allSatisfy(\.isNumber)
            if isEightDigitDate || trailingNoise.contains(last) {
                tokens.removeLast()
            } else {
                break
            }
        }

        var merged: [String] = []
        var i = 0
        while i < tokens.count {
            let tok = tokens[i]
            if i + 1 < tokens.count,
               tok.allSatisfy(\.isNumber),
               tokens[i + 1].allSatisfy(\.isNumber),
               tokens[i + 1].count == 1 {
                merged.append("\(tok).\(tokens[i + 1])")
                i += 2
            } else {
                merged.append(tok)
                i += 1
            }
        }

        let joined = merged.joined(separator: " ")
        if let expanded = gemini4Codenames[joined] {
            return expanded
        }
        return joined
    }

    private func isGemini4NormalizedKey(_ key: String) -> Bool {
        if key.hasPrefix("gemini 4") || key.contains("gemini 4") {
            return true
        }
        for kw in gemini4Keywords where key.contains(kw) {
            return true
        }
        return false
    }

    public func isGemini4Model(_ rawModel: String?) -> Bool {
        guard let rawModel, !rawModel.isEmpty else { return false }
        let key = normalizePricingKey(rawModel)
        guard !key.isEmpty else { return false }
        if key.contains("claude") || key.contains("gpt") || key.hasPrefix("o1") || key.hasPrefix("o3") || key.hasPrefix("o4") {
            return false
        }
        return isGemini4NormalizedKey(key)
    }

    public func isGeminiQuotaFamily(_ rawModel: String) -> Bool {
        let key = normalizePricingKey(rawModel)
        guard !key.isEmpty else { return false }
        if key.contains("claude") || key.contains("gpt") || key.hasPrefix("o1") || key.hasPrefix("o3") || key.hasPrefix("o4") {
            return false
        }
        return key.contains("gemini") || isGemini4NormalizedKey(key)
    }

    public func price(for model: String, at date: Date = Date()) -> ModelPrice? {
        let key = normalizePricingKey(model)
        guard !key.isEmpty else { return nil }
        let tokens = Set(key.split(separator: " ").map(String.init))
        let ts = date.timeIntervalSince1970

        for rule in rules {
            if rule.matches(key: key, tokens: tokens) {
                return rule.resolvedPrice(at: ts)
            }
        }
        return nil
    }

    // MARK: - Strict Routing Identity Parsing

    public func routingFamilyLabel(for family: String) -> String? {
        routingFamiliesById[family]?.label
    }

    private static func isEightDigitDate(_ token: String) -> Bool {
        guard token.count == 8 else { return false }
        return token.unicodeScalars.allSatisfy { $0.value >= 0x30 && $0.value <= 0x39 }
    }

    private static func isStrictAllowedString(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 64 else { return false }
        for scalar in s.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x20 || v == 0x2E || v == 0x28 || v == 0x29 || v == 0x5F || v == 0x2D || v == 0x2F
            if !ok { return false }
        }
        return true
    }

    public func parseStrictModelIdentity(_ raw: String?) -> ModelIdentity {
        guard let raw else { return .unknown }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isStrictAllowedString(trimmed) else { return .unknown }

        var cleaned = trimmed.lowercased()
        for prefix in [
            "publishers/google/models/",
            "publishers/anthropic/models/",
            "publishers/openai/models/",
            "models/",
        ] {
            if cleaned.hasPrefix(prefix) {
                cleaned = String(cleaned.dropFirst(prefix.count))
                break
            }
        }
        guard !cleaned.isEmpty, !cleaned.contains("/") else { return .unknown }

        var spaced = ""
        spaced.reserveCapacity(cleaned.count)
        for ch in cleaned {
            if ch == "(" || ch == ")" || ch == "_" || ch == "-" {
                spaced.append(" ")
            } else {
                spaced.append(ch)
            }
        }
        let rawTokens = spaced.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !rawTokens.isEmpty, rawTokens.count <= 8 else { return .unknown }

        var isOrchestratorWrapper = false
        var explicitThinking = false
        var effort: ModelEffort = .unspecified
        var core: [String] = []

        var i = 0
        while i < rawTokens.count {
            let tok = rawTokens[i]
            if tok == "orchestrator" {
                isOrchestratorWrapper = true
            } else if tok == "thinking" {
                explicitThinking = true
            } else if tok == "xhigh" {
                effort = .xhigh
            } else if tok == "extra", i + 1 < rawTokens.count, rawTokens[i + 1] == "high" {
                effort = .xhigh
                i += 1
            } else if tok == "high" {
                if effort == .unspecified { effort = .high }
            } else if tok == "medium" || tok == "med" {
                if effort == .unspecified { effort = .medium }
            } else if tok == "low" {
                if effort == .unspecified { effort = .low }
            } else if tok == "minimal" {
                effort = .minimal
            } else if Self.ignorableRoutingModifiers.contains(tok) || Self.isEightDigitDate(tok) {
                // ignore known version/tier noise
            } else {
                core.append(tok)
            }
            i += 1
        }

        if core.isEmpty {
            return ModelIdentity(
                family: "unknown",
                effort: .unspecified,
                isOrchestratorWrapper: isOrchestratorWrapper,
                isReasoningModel: false,
                tierGroup: nil,
                familyRank: nil,
                baselineKey: "unknown",
                canonicalLabel: isOrchestratorWrapper ? "Orchestrator" : "Unknown"
            )
        }

        let key = core.joined(separator: " ")
        let matchedSpec: RoutingFamilyDefinition?
        if let direct = routingFamilyByMatchKey[key] {
            matchedSpec = direct
        } else if isOrchestratorWrapper, let shortMatch = routingFamilyByOrchestratorShortKey[key] {
            matchedSpec = shortMatch
        } else if isOrchestratorWrapper, key == "gemini pro" {
            return ModelIdentity(
                family: "unknown",
                effort: .unspecified,
                isOrchestratorWrapper: true,
                isReasoningModel: false,
                tierGroup: nil,
                familyRank: nil,
                baselineKey: "unknown",
                canonicalLabel: "Orchestrator"
            )
        } else {
            matchedSpec = nil
        }

        guard let spec = matchedSpec else {
            return .unknown
        }

        let isReasoning = effort != .minimal && (spec.reasoningByDefault || explicitThinking)
        let baselineKey = effort != .unspecified ? "\(spec.family):\(effort.rawValue)" : spec.family
        let canonicalLabel = isOrchestratorWrapper
            ? "\(spec.label) (Orchestrator)"
            : "\(spec.label)\(effort.displaySuffix)"
        return ModelIdentity(
            family: spec.family,
            effort: effort,
            isOrchestratorWrapper: isOrchestratorWrapper,
            isReasoningModel: isReasoning,
            tierGroup: spec.tierGroup,
            familyRank: spec.familyRank,
            baselineKey: baselineKey,
            canonicalLabel: canonicalLabel
        )
    }
}

/// Thread-safe process-wide registry of the active `CompiledModelCatalog` snapshot.
/// Starts with the compile-time embedded catalog and supports monotonic hot-swaps.
public final class ModelCatalogRegistry: Sendable {
    public static let shared = ModelCatalogRegistry()

    private struct State: Sendable {
        let embedded: CompiledModelCatalog
        let embeddedFamilies: [RoutingFamilyDefinition]
        var current: CompiledModelCatalog
        var generation: UInt64
    }

    private let state: Mutex<State>

    public init(embeddedData: Data = EmbeddedPricingCatalog.rawJSONData) {
        let compiled: CompiledModelCatalog
        do {
            compiled = try CompiledModelCatalog.compile(
                from: embeddedData,
                minimumRevision: 0,
                generation: 1,
                requireCompleteProductionCatalog: true
            )
        } catch {
            fatalError("Embedded pricing catalog failed validation: \(error)")
        }
        let families = Array(compiled.routingFamiliesById.values)
        self.state = Mutex(
            State(
                embedded: compiled,
                embeddedFamilies: families,
                current: compiled,
                generation: 1
            )
        )
    }

    public var embedded: CompiledModelCatalog {
        state.withLock { $0.embedded }
    }

    public var current: CompiledModelCatalog {
        state.withLock { $0.current }
    }

    public var currentGeneration: UInt64 {
        state.withLock { $0.generation }
    }

    /// Validates `data` against the active revision floor and atomically swaps the live catalog.
    /// Returns the newly activated snapshot (with bumped `generation`) or `nil` if the candidate
    /// has the same revision and byte-identical payload (no-op).
    @discardableResult
    public func applyCatalogData(
        _ data: Data,
        allowSameRevisionReplace: Bool = false,
        requireCompleteProductionCatalog: Bool = true
    ) throws -> CompiledModelCatalog? {
        let (minFloor, fallbackFamilies) = state.withLock { s in
            (max(s.embedded.revision, s.current.revision), s.embeddedFamilies)
        }

        let candidate = try CompiledModelCatalog.compile(
            from: data,
            minimumRevision: minFloor,
            generation: 0,
            requireCompleteProductionCatalog: requireCompleteProductionCatalog,
            fallbackRoutingFamilies: fallbackFamilies
        )

        return try state.withLock { s in
            let activeMin = max(s.embedded.revision, s.current.revision)
            if candidate.revision < activeMin {
                throw ModelCatalogValidationError.revisionTooOld(candidate: candidate.revision, minimum: activeMin)
            }
            if candidate.revision == s.current.revision {
                if candidate.canonicalData == s.current.canonicalData {
                    return nil
                }
                if !allowSameRevisionReplace {
                    throw ModelCatalogValidationError.sameRevisionConflict(candidate.revision)
                }
            }
            s.generation &+= 1
            let activated = candidate.withGeneration(s.generation)
            s.current = activated
            return activated
        }
    }

    /// Resets the live registry back to the compile-time embedded catalog (primarily for isolated tests).
    @discardableResult
    public func resetToEmbedded() -> CompiledModelCatalog {
        state.withLock { s in
            s.generation &+= 1
            let restored = s.embedded.withGeneration(s.generation)
            s.current = restored
            return restored
        }
    }
}
