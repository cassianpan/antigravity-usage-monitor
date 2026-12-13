import Foundation

public enum ThinkingAccountingState: String, Sendable, Equatable, Codable {
    case positive
    case explicitZero = "explicit_zero"
    case unknown
}

public enum TelemetryMatchConfidence: String, Sendable, Equatable, Codable {
    case exactUnique = "exact_unique"
    case ambiguous
    case unmatched
}

public struct TurnEvidenceKey: Hashable, Sendable {
    public let timestampMs: Int64
    public let inputTokens: Int
    public let cacheReadTokens: Int
    public let outputTokens: Int

    public init(timestampMs: Int64, inputTokens: Int, cacheReadTokens: Int, outputTokens: Int) {
        self.timestampMs = timestampMs
        self.inputTokens = max(0, inputTokens)
        self.cacheReadTokens = max(0, cacheReadTokens)
        self.outputTokens = max(0, outputTokens)
    }

    public init(record: TranscriptRecord) {
        let ms = Int64((record.timestamp.timeIntervalSince1970 * 1000.0).rounded())
        self.init(
            timestampMs: ms,
            inputTokens: record.inputTokens,
            cacheReadTokens: record.cacheReadTokens,
            outputTokens: record.outputTokens
        )
    }
}

public struct TurnSwitchSignal: Sendable, Equatable {
    public let precededByUserInput: Bool
    public let hasEnterPlanMode: Bool
    public let hasExitPlanMode: Bool
    public let precededByEnterPlanMode: Bool
    public let precededByExitPlanMode: Bool

    public var isEmpty: Bool {
        !precededByUserInput
            && !hasEnterPlanMode
            && !hasExitPlanMode
            && !precededByEnterPlanMode
            && !precededByExitPlanMode
    }

    public init(
        precededByUserInput: Bool = false,
        hasEnterPlanMode: Bool = false,
        hasExitPlanMode: Bool = false,
        precededByEnterPlanMode: Bool = false,
        precededByExitPlanMode: Bool = false
    ) {
        self.precededByUserInput = precededByUserInput
        self.hasEnterPlanMode = hasEnterPlanMode
        self.hasExitPlanMode = hasExitPlanMode
        self.precededByEnterPlanMode = precededByEnterPlanMode
        self.precededByExitPlanMode = precededByExitPlanMode
    }
}

public struct TurnTelemetryEvidence: Sendable, Equatable {
    public let dbRowIdx: Int?
    public let matchConfidence: TelemetryMatchConfidence
    public let nominalModel: String
    public let thinkingState: ThinkingAccountingState
    public let thinkingTokens: Int?
    public let chatModelEnum: Int?
    public let usageModelEnum: Int?
    public let executionModelEnum: Int?
    public let rawModelId: String?
    public let displayModelName: String?

    public init(
        dbRowIdx: Int? = nil,
        matchConfidence: TelemetryMatchConfidence,
        nominalModel: String,
        thinkingState: ThinkingAccountingState,
        thinkingTokens: Int? = nil,
        chatModelEnum: Int? = nil,
        usageModelEnum: Int? = nil,
        executionModelEnum: Int? = nil,
        rawModelId: String? = nil,
        displayModelName: String? = nil
    ) {
        self.dbRowIdx = dbRowIdx
        self.matchConfidence = matchConfidence
        self.nominalModel = nominalModel
        self.thinkingState = thinkingState
        self.thinkingTokens = thinkingTokens
        self.chatModelEnum = chatModelEnum
        self.usageModelEnum = usageModelEnum
        self.executionModelEnum = executionModelEnum
        self.rawModelId = rawModelId
        self.displayModelName = displayModelName
    }
}

public enum ModelEffort: String, Sendable, Equatable, Codable {
    case xhigh
    case high
    case medium
    case low
    case minimal
    case unspecified

    public var rank: Int {
        switch self {
        case .unspecified: return 0
        case .minimal: return 1
        case .low: return 2
        case .medium: return 3
        case .high: return 4
        case .xhigh: return 5
        }
    }

    public var displaySuffix: String {
        switch self {
        case .xhigh: return " (XHigh)"
        case .high: return " (High)"
        case .medium: return " (Medium)"
        case .low: return " (Low)"
        case .minimal: return " (Minimal)"
        case .unspecified: return ""
        }
    }
}

public struct ModelIdentity: Sendable, Equatable {
    public let family: String
    public let effort: ModelEffort
    public let isOrchestratorWrapper: Bool
    public let isReasoningModel: Bool
    public let tierGroup: String?
    public let familyRank: Int?
    public let baselineKey: String
    public let canonicalLabel: String

    public static let unknown = ModelIdentity(
        family: "unknown",
        effort: .unspecified,
        isOrchestratorWrapper: false,
        isReasoningModel: false,
        tierGroup: nil,
        familyRank: nil,
        baselineKey: "unknown",
        canonicalLabel: "Unknown"
    )
}

public enum RoutingEventSeverity: String, Sendable, Equatable, Codable {
    case hard
    case suspected
    case `switch`
}

public enum RoutingEventKind: String, Sendable, Equatable, Codable {
    case modelFieldMismatch = "model_field_mismatch"
    case thinkingDropped = "thinking_dropped"
    case transientDowngradeDip = "transient_downgrade_dip"
    case telemetryDrift = "telemetry_drift"
    case modelSwitch = "model_switch"
}

public struct RoutingEvent: Sendable, Equatable, Codable {
    public let severity: RoutingEventSeverity
    public let kind: RoutingEventKind
    public let turnIndex: Int
    public let affectedTurns: [Int]
    public let anchorTimestampMs: Int64
    public let modelKey: String
    public let summaryZh: String
    public let summaryEn: String
    public let detailZh: String?
    public let detailEn: String?
    public let withCacheCliff: Bool?

    public init(
        severity: RoutingEventSeverity,
        kind: RoutingEventKind,
        turnIndex: Int,
        affectedTurns: [Int],
        anchorTimestampMs: Int64,
        modelKey: String,
        summaryZh: String,
        summaryEn: String,
        detailZh: String? = nil,
        detailEn: String? = nil,
        withCacheCliff: Bool? = nil
    ) {
        self.severity = severity
        self.kind = kind
        self.turnIndex = turnIndex
        self.affectedTurns = affectedTurns
        self.anchorTimestampMs = anchorTimestampMs
        self.modelKey = modelKey
        self.summaryZh = summaryZh
        self.summaryEn = summaryEn
        self.detailZh = detailZh
        self.detailEn = detailEn
        self.withCacheCliff = withCacheCliff
    }
}

public enum RoutingHealthStatus: String, Sendable, Equatable, Codable {
    case ok
    case suspected
    case hard
}

public struct SessionRoutingHealth: Sendable, Equatable, Codable {
    public let status: RoutingHealthStatus
    public let hardCount: Int
    public let suspectedCount: Int
    public let switchCount: Int
    public let latestAnomaly: RoutingEvent?
    public let evidenceRevision: String

    public init(
        status: RoutingHealthStatus,
        hardCount: Int,
        suspectedCount: Int,
        switchCount: Int,
        latestAnomaly: RoutingEvent? = nil,
        evidenceRevision: String = "0"
    ) {
        self.status = status
        self.hardCount = hardCount
        self.suspectedCount = suspectedCount
        self.switchCount = switchCount
        self.latestAnomaly = latestAnomaly
        self.evidenceRevision = evidenceRevision
    }
}

public struct DashboardRoutingSummary: Sendable, Equatable, Codable {
    public let status: RoutingHealthStatus
    public let hardCount: Int
    public let suspectedCount: Int
    public let affectedSessionCount: Int
    public let latestSessionId: String?
    public let latestSessionTitle: String?
    public let latestAnomaly: RoutingEvent?

    public init(
        status: RoutingHealthStatus,
        hardCount: Int,
        suspectedCount: Int,
        affectedSessionCount: Int,
        latestSessionId: String? = nil,
        latestSessionTitle: String? = nil,
        latestAnomaly: RoutingEvent? = nil
    ) {
        self.status = status
        self.hardCount = hardCount
        self.suspectedCount = suspectedCount
        self.affectedSessionCount = affectedSessionCount
        self.latestSessionId = latestSessionId
        self.latestSessionTitle = latestSessionTitle
        self.latestAnomaly = latestAnomaly
    }
}

public struct FieldMismatchMatch: Sendable, Equatable {
    public let leftSource: String
    public let leftLabel: String
    public let rightSource: String
    public let rightLabel: String
}

public enum RoutingAnomalyDetector {
    private struct FamilySpec: Sendable {
        let family: String
        let label: String
        let tierGroup: String
        let familyRank: Int
        let reasoningByDefault: Bool
    }

    private static let familySpecs: [String: FamilySpec] = [
        "gemini-4-neon": FamilySpec(family: "gemini-4-neon", label: "Gemini 4 Neon", tierGroup: "gemini", familyRank: 600, reasoningByDefault: true),
        "gemini-4-carbon": FamilySpec(family: "gemini-4-carbon", label: "Gemini 4 Carbon", tierGroup: "gemini", familyRank: 500, reasoningByDefault: true),
        "gemini-4-argon": FamilySpec(family: "gemini-4-argon", label: "Gemini 4 Argon", tierGroup: "gemini", familyRank: 450, reasoningByDefault: true),
        "gemini-4-hydrogen": FamilySpec(family: "gemini-4-hydrogen", label: "Gemini 4 Hydrogen", tierGroup: "gemini", familyRank: 400, reasoningByDefault: true),
        "gemini-3.1-pro": FamilySpec(family: "gemini-3.1-pro", label: "Gemini 3.1 Pro", tierGroup: "gemini", familyRank: 360, reasoningByDefault: true),
        "gemini-3-pro": FamilySpec(family: "gemini-3-pro", label: "Gemini 3 Pro", tierGroup: "gemini", familyRank: 350, reasoningByDefault: true),
        "gemini-2.5-pro": FamilySpec(family: "gemini-2.5-pro", label: "Gemini 2.5 Pro", tierGroup: "gemini", familyRank: 320, reasoningByDefault: true),
        "gemini-3.8-flash": FamilySpec(family: "gemini-3.8-flash", label: "Gemini 3.8 Flash", tierGroup: "gemini", familyRank: 230, reasoningByDefault: false),
        "gemini-3.7-flash": FamilySpec(family: "gemini-3.7-flash", label: "Gemini 3.7 Flash", tierGroup: "gemini", familyRank: 220, reasoningByDefault: false),
        "gemini-3.6-flash": FamilySpec(family: "gemini-3.6-flash", label: "Gemini 3.6 Flash", tierGroup: "gemini", familyRank: 210, reasoningByDefault: false),
        "gemini-3.5-flash": FamilySpec(family: "gemini-3.5-flash", label: "Gemini 3.5 Flash", tierGroup: "gemini", familyRank: 200, reasoningByDefault: false),
        "gemini-3-flash": FamilySpec(family: "gemini-3-flash", label: "Gemini 3 Flash", tierGroup: "gemini", familyRank: 190, reasoningByDefault: false),
        "gemini-2.5-flash": FamilySpec(family: "gemini-2.5-flash", label: "Gemini 2.5 Flash", tierGroup: "gemini", familyRank: 180, reasoningByDefault: false),
        "model-tier-flash": FamilySpec(family: "model-tier-flash", label: "Flash", tierGroup: "gemini", familyRank: 180, reasoningByDefault: false),
        "gemini-3.5-flash-lite": FamilySpec(family: "gemini-3.5-flash-lite", label: "Gemini 3.5 Flash Lite", tierGroup: "gemini", familyRank: 120, reasoningByDefault: false),
        "gemini-3.1-flash-lite": FamilySpec(family: "gemini-3.1-flash-lite", label: "Gemini 3.1 Flash Lite", tierGroup: "gemini", familyRank: 110, reasoningByDefault: false),
        "gemini-2.5-flash-lite": FamilySpec(family: "gemini-2.5-flash-lite", label: "Gemini 2.5 Flash Lite", tierGroup: "gemini", familyRank: 100, reasoningByDefault: false),
        "gemini-2.0-flash": FamilySpec(family: "gemini-2.0-flash", label: "Gemini 2.0 Flash", tierGroup: "gemini", familyRank: 90, reasoningByDefault: false),
        "model-tier-flash-lite": FamilySpec(family: "model-tier-flash-lite", label: "Flash Lite", tierGroup: "gemini", familyRank: 100, reasoningByDefault: false),
        "claude-opus-5.5": FamilySpec(family: "claude-opus-5.5", label: "Claude Opus 5.5", tierGroup: "claude", familyRank: 600, reasoningByDefault: true),
        "claude-opus-4.6": FamilySpec(family: "claude-opus-4.6", label: "Claude Opus 4.6", tierGroup: "claude", familyRank: 520, reasoningByDefault: true),
        "claude-opus-4.5": FamilySpec(family: "claude-opus-4.5", label: "Claude Opus 4.5", tierGroup: "claude", familyRank: 510, reasoningByDefault: false),
        "claude-opus-4": FamilySpec(family: "claude-opus-4", label: "Claude Opus 4", tierGroup: "claude", familyRank: 500, reasoningByDefault: false),
        "claude-sonnet-4.6": FamilySpec(family: "claude-sonnet-4.6", label: "Claude Sonnet 4.6", tierGroup: "claude", familyRank: 340, reasoningByDefault: false),
        "claude-sonnet-4.5": FamilySpec(family: "claude-sonnet-4.5", label: "Claude Sonnet 4.5", tierGroup: "claude", familyRank: 330, reasoningByDefault: false),
        "claude-sonnet-4": FamilySpec(family: "claude-sonnet-4", label: "Claude Sonnet 4", tierGroup: "claude", familyRank: 320, reasoningByDefault: false),
        "claude-sonnet-3.7": FamilySpec(family: "claude-sonnet-3.7", label: "Claude Sonnet 3.7", tierGroup: "claude", familyRank: 310, reasoningByDefault: false),
        "claude-sonnet-3.5": FamilySpec(family: "claude-sonnet-3.5", label: "Claude Sonnet 3.5", tierGroup: "claude", familyRank: 300, reasoningByDefault: false),
        "claude-haiku-4.5": FamilySpec(family: "claude-haiku-4.5", label: "Claude Haiku 4.5", tierGroup: "claude", familyRank: 120, reasoningByDefault: false),
        "claude-haiku-3.5": FamilySpec(family: "claude-haiku-3.5", label: "Claude Haiku 3.5", tierGroup: "claude", familyRank: 100, reasoningByDefault: false),
        "gpt-oss-120b": FamilySpec(family: "gpt-oss-120b", label: "GPT-OSS 120B", tierGroup: "openai", familyRank: 300, reasoningByDefault: false),
        "gpt-5.4": FamilySpec(family: "gpt-5.4", label: "GPT-5.4", tierGroup: "openai", familyRank: 540, reasoningByDefault: true),
        "gpt-5.3": FamilySpec(family: "gpt-5.3", label: "GPT-5.3", tierGroup: "openai", familyRank: 530, reasoningByDefault: true),
        "gpt-5.2": FamilySpec(family: "gpt-5.2", label: "GPT-5.2", tierGroup: "openai", familyRank: 520, reasoningByDefault: true),
        "gpt-5.1": FamilySpec(family: "gpt-5.1", label: "GPT-5.1", tierGroup: "openai", familyRank: 510, reasoningByDefault: true),
        "gpt-5": FamilySpec(family: "gpt-5", label: "GPT-5", tierGroup: "openai", familyRank: 500, reasoningByDefault: true),
        "gpt-4.1": FamilySpec(family: "gpt-4.1", label: "GPT-4.1", tierGroup: "openai", familyRank: 350, reasoningByDefault: false),
        "gpt-4o": FamilySpec(family: "gpt-4o", label: "GPT-4o", tierGroup: "openai", familyRank: 300, reasoningByDefault: false),
        "o3-pro": FamilySpec(family: "o3-pro", label: "o3 Pro", tierGroup: "openai", familyRank: 550, reasoningByDefault: true),
        "o3": FamilySpec(family: "o3", label: "o3", tierGroup: "openai", familyRank: 500, reasoningByDefault: true),
        "o4-mini": FamilySpec(family: "o4-mini", label: "o4-mini", tierGroup: "openai", familyRank: 360, reasoningByDefault: true),
        "o3-mini": FamilySpec(family: "o3-mini", label: "o3-mini", tierGroup: "openai", familyRank: 350, reasoningByDefault: true),
        "o1": FamilySpec(family: "o1", label: "o1", tierGroup: "openai", familyRank: 480, reasoningByDefault: true),
    ]

    private static let ignorableModifiers: Set<String> = [
        "tiered", "preview", "latest", "trial", "exp", "max", "n",
    ]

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

    private static func buildIdentity(
        spec: FamilySpec,
        effort: ModelEffort,
        isOrchestratorWrapper: Bool,
        explicitThinking: Bool
    ) -> ModelIdentity {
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

    /// Strictly parses a model identifier or display label into a canonical `ModelIdentity`.
    /// Rejects arbitrary prose sentences by requiring every token to match known model grammar.
    public static func parseStrictModelIdentity(_ raw: String?) -> ModelIdentity {
        guard let raw else { return .unknown }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isStrictAllowedString(trimmed) else { return .unknown }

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
            } else if ignorableModifiers.contains(tok) || isEightDigitDate(tok) {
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
        let specKey: String?
        switch key {
        case "gemini 4 neon": specKey = "gemini-4-neon"
        case "neon" where isOrchestratorWrapper: specKey = "gemini-4-neon"
        case "gemini 4 carbon": specKey = "gemini-4-carbon"
        case "carbon" where isOrchestratorWrapper: specKey = "gemini-4-carbon"
        case "gemini 4 argon": specKey = "gemini-4-argon"
        case "argon" where isOrchestratorWrapper: specKey = "gemini-4-argon"
        case "gemini 4 hydrogen": specKey = "gemini-4-hydrogen"
        case "hydrogen" where isOrchestratorWrapper: specKey = "gemini-4-hydrogen"
        case "gemini pro" where isOrchestratorWrapper:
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
        case "gemini 3.1 pro", "gemini 3 1 pro": specKey = "gemini-3.1-pro"
        case "gemini 3 pro": specKey = "gemini-3-pro"
        case "gemini 2.5 pro", "gemini 2 5 pro": specKey = "gemini-2.5-pro"
        case "gemini 3.8 flash", "gemini 3 8 flash": specKey = "gemini-3.8-flash"
        case "gemini 3.7 flash", "gemini 3 7 flash": specKey = "gemini-3.7-flash"
        case "gemini 3.6 flash", "gemini 3 6 flash": specKey = "gemini-3.6-flash"
        case "gemini 3.5 flash", "gemini 3 5 flash": specKey = "gemini-3.5-flash"
        case "gemini 3 flash": specKey = "gemini-3-flash"
        case "gemini 2.5 flash", "gemini 2 5 flash": specKey = "gemini-2.5-flash"
        case "gemini 3.5 flash lite", "gemini 3 5 flash lite": specKey = "gemini-3.5-flash-lite"
        case "gemini 3.1 flash lite", "gemini 3 1 flash lite": specKey = "gemini-3.1-flash-lite"
        case "gemini 2.5 flash lite", "gemini 2 5 flash lite": specKey = "gemini-2.5-flash-lite"
        case "gemini 2.0 flash", "gemini 2 0 flash": specKey = "gemini-2.0-flash"
        case "model tier flash": specKey = "model-tier-flash"
        case "model tier flash lite": specKey = "model-tier-flash-lite"
        case "claude opus 5.5", "claude opus 5 5", "claude 5.5 opus", "claude 5 5 opus": specKey = "claude-opus-5.5"
        case "claude opus 4.6", "claude opus 4 6", "claude 4.6 opus", "claude 4 6 opus": specKey = "claude-opus-4.6"
        case "claude opus 4.5", "claude opus 4 5", "claude 4.5 opus", "claude 4 5 opus": specKey = "claude-opus-4.5"
        case "claude opus 4", "claude 4 opus": specKey = "claude-opus-4"
        case "claude sonnet 4.6", "claude sonnet 4 6", "claude 4.6 sonnet", "claude 4 6 sonnet": specKey = "claude-sonnet-4.6"
        case "claude sonnet 4.5", "claude sonnet 4 5", "claude 4.5 sonnet", "claude 4 5 sonnet": specKey = "claude-sonnet-4.5"
        case "claude sonnet 4", "claude 4 sonnet": specKey = "claude-sonnet-4"
        case "claude sonnet 3.7", "claude sonnet 3 7", "claude 3.7 sonnet", "claude 3 7 sonnet": specKey = "claude-sonnet-3.7"
        case "claude sonnet 3.5", "claude sonnet 3 5", "claude 3.5 sonnet", "claude 3 5 sonnet": specKey = "claude-sonnet-3.5"
        case "claude haiku 4.5", "claude haiku 4 5", "claude 4.5 haiku", "claude 4 5 haiku": specKey = "claude-haiku-4.5"
        case "claude haiku 3.5", "claude haiku 3 5", "claude 3.5 haiku", "claude 3 5 haiku": specKey = "claude-haiku-3.5"
        case "gpt oss 120b": specKey = "gpt-oss-120b"
        case "gpt 5.4", "gpt 5 4": specKey = "gpt-5.4"
        case "gpt 5.3", "gpt 5 3", "gpt 5.3 codex": specKey = "gpt-5.3"
        case "gpt 5.2", "gpt 5 2", "gpt 5.2 codex": specKey = "gpt-5.2"
        case "gpt 5.1", "gpt 5 1", "gpt 5.1 codex": specKey = "gpt-5.1"
        case "gpt 5", "gpt 5 codex": specKey = "gpt-5"
        case "gpt 4.1", "gpt 4 1": specKey = "gpt-4.1"
        case "gpt 4o": specKey = "gpt-4o"
        case "o3 pro": specKey = "o3-pro"
        case "o3": specKey = "o3"
        case "o4 mini": specKey = "o4-mini"
        case "o3 mini": specKey = "o3-mini"
        case "o1": specKey = "o1"
        default: specKey = nil
        }

        guard let specKey, let spec = familySpecs[specKey] else {
            return .unknown
        }
        return buildIdentity(
            spec: spec,
            effort: effort,
            isOrchestratorWrapper: isOrchestratorWrapper,
            explicitThinking: explicitThinking
        )
    }

    /// Returns `1` if `from` is higher tier than `to` (downgrade), `-1` if lower (upgrade), `0` if equal/incomparable.
    public static func compareModelTier(from: ModelIdentity, to: ModelIdentity) -> Int {
        guard from.family != "unknown",
              to.family != "unknown",
              !from.isOrchestratorWrapper,
              !to.isOrchestratorWrapper,
              let gFrom = from.tierGroup,
              gFrom == to.tierGroup,
              let rFrom = from.familyRank,
              let rTo = to.familyRank else {
            return 0
        }
        if from.family != to.family {
            if rFrom > rTo { return 1 }
            if rFrom < rTo { return -1 }
            return 0
        }
        guard from.effort != .unspecified, to.effort != .unspecified else {
            return 0
        }
        if from.effort.rank > to.effort.rank { return 1 }
        if from.effort.rank < to.effort.rank { return -1 }
        return 0
    }

    public static func identitiesConflict(_ a: ModelIdentity, _ b: ModelIdentity) -> Bool {
        guard a.family != "unknown",
              b.family != "unknown",
              !a.isOrchestratorWrapper,
              !b.isOrchestratorWrapper else {
            return false
        }
        if a.family != b.family { return true }
        if a.effort != .unspecified && b.effort != .unspecified && a.effort != b.effort {
            return true
        }
        return false
    }

    public static func resolveModelIdentity(
        fromEnum enumVal: Int?,
        knownEnums: [Int: String] = ConversationTelemetryReader.knownModelEnums
    ) -> ModelIdentity {
        guard let enumVal, let label = knownEnums[enumVal] else { return .unknown }
        return parseStrictModelIdentity(label)
    }

    public static func detectFieldMismatch(
        evidence: TurnTelemetryEvidence,
        knownEnums: [Int: String] = ConversationTelemetryReader.knownModelEnums
    ) -> FieldMismatchMatch? {
        guard evidence.matchConfidence != .unmatched else { return nil }

        let chatId = resolveModelIdentity(fromEnum: evidence.chatModelEnum, knownEnums: knownEnums)
        let usageId = resolveModelIdentity(fromEnum: evidence.usageModelEnum, knownEnums: knownEnums)
        let execId = resolveModelIdentity(fromEnum: evidence.executionModelEnum, knownEnums: knownEnums)
        let rawId = parseStrictModelIdentity(evidence.rawModelId)
        let dispId = parseStrictModelIdentity(evidence.displayModelName)
        let nominalId = evidence.matchConfidence == .exactUnique
            ? parseStrictModelIdentity(evidence.nominalModel)
            : .unknown

        let isOrchestratorTurn = chatId.isOrchestratorWrapper
            || nominalId.isOrchestratorWrapper
            || dispId.isOrchestratorWrapper

        if identitiesConflict(chatId, usageId) {
            return FieldMismatchMatch(
                leftSource: "chatEnum",
                leftLabel: chatId.canonicalLabel,
                rightSource: "usageEnum",
                rightLabel: usageId.canonicalLabel
            )
        }

        if !isOrchestratorTurn
            && identitiesConflict(chatId, execId)
            && compareModelTier(from: chatId, to: execId) != -1 {
            return FieldMismatchMatch(
                leftSource: "chatEnum",
                leftLabel: chatId.canonicalLabel,
                rightSource: "execEnum",
                rightLabel: execId.canonicalLabel
            )
        }

        if identitiesConflict(rawId, dispId) {
            return FieldMismatchMatch(
                leftSource: "rawModelId",
                leftLabel: rawId.canonicalLabel,
                rightSource: "displayName",
                rightLabel: dispId.canonicalLabel
            )
        }

        if !isOrchestratorTurn {
            if identitiesConflict(rawId, chatId) {
                return FieldMismatchMatch(
                    leftSource: "rawModelId",
                    leftLabel: rawId.canonicalLabel,
                    rightSource: "chatEnum",
                    rightLabel: chatId.canonicalLabel
                )
            }
            if identitiesConflict(dispId, chatId) {
                return FieldMismatchMatch(
                    leftSource: "displayName",
                    leftLabel: dispId.canonicalLabel,
                    rightSource: "chatEnum",
                    rightLabel: chatId.canonicalLabel
                )
            }
            if identitiesConflict(rawId, usageId) {
                return FieldMismatchMatch(
                    leftSource: "rawModelId",
                    leftLabel: rawId.canonicalLabel,
                    rightSource: "usageEnum",
                    rightLabel: usageId.canonicalLabel
                )
            }
        }

        if evidence.matchConfidence == .exactUnique && !isOrchestratorTurn {
            let candidates: [(String, ModelIdentity)] = [
                ("usageEnum", usageId),
                ("chatEnum", chatId),
                ("rawModelId", rawId),
                ("displayName", dispId),
            ]
            for (src, target) in candidates {
                if identitiesConflict(nominalId, target) {
                    return FieldMismatchMatch(
                        leftSource: "transcript",
                        leftLabel: nominalId.canonicalLabel,
                        rightSource: src,
                        rightLabel: target.canonicalLabel
                    )
                }
            }
        }

        return nil
    }

    // MARK: - T2: Session Routing Anomaly Analysis & Personal Baseline Index

    public static let routingRuleVersion = 1

    private static let baselineWindowMs: Int64 = 30 * 86_400 * 1000
    private static let baselineMaxSamplesPerModel = 500
    private static let baselineMinSamples = 20
    private static let maxChainGapMs: Int64 = 30 * 60 * 1000
    private static let cacheCliffMaxGapMs: Int64 = 180 * 1000
    private static let maxRealisticTps = 2000.0
    private static let driftMaxThinkingTokens = 120
    private static let compactionMinPrevTokens = 60_000
    private static let compactionMinDropTokens = 35_000
    private static let summaryRecentWindowMs: Int64 = 24 * 3600 * 1000

    public struct ModelBaselineStats: Sendable, Equatable {
        public let thinkP25: Double?
        public let thinkP50: Double?
        public let thinkCount: Int
        public let tpsP50: Double?
        public let tpsP75: Double?
        public let tpsCount: Int
        public let ttftP25: Double?
        public let ttftP50: Double?
        public let ttftCount: Int
    }

    public struct BaselineQueryCache: Sendable {
        fileprivate var baselineKey: String = ""
        fileprivate var excludingConversationId: String = ""
        fileprivate var thinkEnd: Int = -2
        fileprivate var tpsEnd: Int = -2
        fileprivate var ttftEnd: Int = -2
        fileprivate var stats: ModelBaselineStats? = nil

        public init() {}
    }

    public struct ModelBaselineIndex: Sendable {
        fileprivate struct Sample: Sendable {
            let conversationId: String
            let timestampMs: Int64
            let value: Double
        }

        fileprivate struct Series: Sendable {
            var samples: [Sample] = []
            /// Largest index `j < i` whose `conversationId != samples[i].conversationId`, or `-1`.
            var prevOtherIdx: [Int] = []

            mutating func append(_ sample: Sample) {
                let len = samples.count
                if len == 0 {
                    prevOtherIdx.append(-1)
                } else if samples[len - 1].conversationId != sample.conversationId {
                    prevOtherIdx.append(len - 1)
                } else {
                    prevOtherIdx.append(prevOtherIdx[len - 1])
                }
                samples.append(sample)
            }

            func findEligibleEndIndex(excludingConversationId: String, beforeTimestampMs: Int64) -> Int {
                var lo = 0
                var hi = samples.count
                while lo < hi {
                    let mid = lo + ((hi - lo) >> 1)
                    if samples[mid].timestampMs < beforeTimestampMs {
                        lo = mid + 1
                    } else {
                        hi = mid
                    }
                }
                var idx = lo - 1
                if idx >= 0 && samples[idx].conversationId == excludingConversationId {
                    idx = prevOtherIdx[idx]
                }
                return idx
            }

            func collectEligibleTailValues(
                excludingConversationId: String,
                endIdx: Int,
                limit: Int
            ) -> [Double] {
                var vals: [Double] = []
                vals.reserveCapacity(min(limit, max(0, endIdx + 1)))
                var idx = endIdx
                while idx >= 0 && vals.count < limit {
                    let s = samples[idx]
                    if s.conversationId == excludingConversationId {
                        idx = prevOtherIdx[idx]
                        continue
                    }
                    vals.append(s.value)
                    idx -= 1
                }
                return vals
            }
        }

        fileprivate struct Bucket: Sendable {
            var thinkShares = Series()
            var tps = Series()
            var ttft = Series()
        }

        private static let emptyStats = ModelBaselineStats(
            thinkP25: nil, thinkP50: nil, thinkCount: 0,
            tpsP50: nil, tpsP75: nil, tpsCount: 0,
            ttftP25: nil, ttftP50: nil, ttftCount: 0
        )

        public let revision: String
        private let buckets: [String: Bucket]

        fileprivate init(revision: String, buckets: [String: Bucket]) {
            self.revision = revision
            self.buckets = buckets
        }

        public func query(
            baselineKey: String,
            excludingConversationId: String,
            beforeTimestampMs: Int64
        ) -> ModelBaselineStats {
            var unusedCache = BaselineQueryCache()
            return query(
                baselineKey: baselineKey,
                excludingConversationId: excludingConversationId,
                beforeTimestampMs: beforeTimestampMs,
                cache: &unusedCache
            )
        }

        public func query(
            baselineKey: String,
            excludingConversationId: String,
            beforeTimestampMs: Int64,
            cache: inout BaselineQueryCache
        ) -> ModelBaselineStats {
            guard let bucket = buckets[baselineKey] else {
                return Self.emptyStats
            }

            let thinkEnd = bucket.thinkShares.findEligibleEndIndex(
                excludingConversationId: excludingConversationId,
                beforeTimestampMs: beforeTimestampMs
            )
            let tpsEnd = bucket.tps.findEligibleEndIndex(
                excludingConversationId: excludingConversationId,
                beforeTimestampMs: beforeTimestampMs
            )
            let ttftEnd = bucket.ttft.findEligibleEndIndex(
                excludingConversationId: excludingConversationId,
                beforeTimestampMs: beforeTimestampMs
            )

            if let cached = cache.stats,
               cache.baselineKey == baselineKey,
               cache.excludingConversationId == excludingConversationId,
               cache.thinkEnd == thinkEnd,
               cache.tpsEnd == tpsEnd,
               cache.ttftEnd == ttftEnd {
                return cached
            }

            var thinkVals = bucket.thinkShares.collectEligibleTailValues(
                excludingConversationId: excludingConversationId,
                endIdx: thinkEnd,
                limit: RoutingAnomalyDetector.baselineMaxSamplesPerModel
            )
            var tpsVals = bucket.tps.collectEligibleTailValues(
                excludingConversationId: excludingConversationId,
                endIdx: tpsEnd,
                limit: RoutingAnomalyDetector.baselineMaxSamplesPerModel
            )
            var ttftVals = bucket.ttft.collectEligibleTailValues(
                excludingConversationId: excludingConversationId,
                endIdx: ttftEnd,
                limit: RoutingAnomalyDetector.baselineMaxSamplesPerModel
            )

            var thinkP25: Double? = nil
            var thinkP50: Double? = nil
            if thinkVals.count >= RoutingAnomalyDetector.baselineMinSamples {
                thinkVals.sort()
                thinkP25 = RoutingAnomalyDetector.nearestRankPercentile(thinkVals, 0.25)
                thinkP50 = RoutingAnomalyDetector.nearestRankPercentile(thinkVals, 0.50)
            }

            var tpsP50: Double? = nil
            var tpsP75: Double? = nil
            if tpsVals.count >= RoutingAnomalyDetector.baselineMinSamples {
                tpsVals.sort()
                tpsP50 = RoutingAnomalyDetector.nearestRankPercentile(tpsVals, 0.50)
                tpsP75 = RoutingAnomalyDetector.nearestRankPercentile(tpsVals, 0.75)
            }

            var ttftP25: Double? = nil
            var ttftP50: Double? = nil
            if ttftVals.count >= RoutingAnomalyDetector.baselineMinSamples {
                ttftVals.sort()
                ttftP25 = RoutingAnomalyDetector.nearestRankPercentile(ttftVals, 0.25)
                ttftP50 = RoutingAnomalyDetector.nearestRankPercentile(ttftVals, 0.50)
            }

            let stats = ModelBaselineStats(
                thinkP25: thinkP25, thinkP50: thinkP50, thinkCount: thinkVals.count,
                tpsP50: tpsP50, tpsP75: tpsP75, tpsCount: tpsVals.count,
                ttftP25: ttftP25, ttftP50: ttftP50, ttftCount: ttftVals.count
            )
            cache.baselineKey = baselineKey
            cache.excludingConversationId = excludingConversationId
            cache.thinkEnd = thinkEnd
            cache.tpsEnd = tpsEnd
            cache.ttftEnd = ttftEnd
            cache.stats = stats
            return stats
        }
    }

    public struct SessionRoutingAnalysis: Sendable, Equatable {
        public let health: SessionRoutingHealth
        public let events: [RoutingEvent]
        public let eventsByTurn: [Int: RoutingEvent]
    }

    public struct RoutingAlertCandidate: Sendable, Equatable {
        public let conversationId: String
        public let title: String
        public let event: RoutingEvent

        public init(conversationId: String, title: String, event: RoutingEvent) {
            self.conversationId = conversationId
            self.title = title
            self.event = event
        }
    }

    private static func timestampMs(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000.0).rounded())
    }

    private static func severityPriority(_ s: RoutingEventSeverity) -> Int {
        switch s {
        case .hard: return 3
        case .suspected: return 2
        case .switch: return 1
        }
    }

    private static func nearestRankPercentile(_ sortedAsc: [Double], _ p: Double) -> Double {
        let n = sortedAsc.count
        guard n > 0 else { return 0 }
        let idx = min(n - 1, max(0, Int(floor(Double(n - 1) * p))))
        return sortedAsc[idx]
    }

    private static func median3(_ a: Double, _ b: Double, _ c: Double) -> Double {
        if a <= b {
            if b <= c { return b }
            return a <= c ? c : a
        }
        if a <= c { return a }
        return b <= c ? c : b
    }

    private static func sortRecordsChronologically(_ records: [TranscriptRecord]) -> [TranscriptRecord] {
        records.enumerated().sorted { lhs, rhs in
            let lMs = timestampMs(lhs.element.timestamp)
            let rMs = timestampMs(rhs.element.timestamp)
            if lMs != rMs { return lMs < rMs }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func detectCompactionTurnSet(_ ordered: [TranscriptRecord]) -> Set<Int> {
        var out = Set<Int>()
        let n = ordered.count
        guard n >= 2 else { return out }
        let ctx = ordered.map { max(0, $0.inputTokens) + max(0, $0.cacheReadTokens) }
        for i in 1..<n {
            let prev = ctx[i - 1]
            let cur = ctx[i]
            let next = (i + 1 < n) ? ctx[i + 1] : cur
            if prev >= compactionMinPrevTokens,
               prev - cur >= compactionMinDropTokens,
               cur * 100 <= prev * 70,
               next * 100 <= prev * 85 {
                out.insert(i + 1)
            }
        }
        return out
    }

    private static func resolveEffectiveIdentity(
        record: TranscriptRecord,
        evidence: TurnTelemetryEvidence?,
        knownEnums: [Int: String]
    ) -> ModelIdentity {
        let fromRec = parseStrictModelIdentity(record.model)
        if fromRec.family != "unknown" && !fromRec.isOrchestratorWrapper {
            return fromRec
        }
        if let ev = evidence {
            let fromUsage = resolveModelIdentity(fromEnum: ev.usageModelEnum, knownEnums: knownEnums)
            if fromUsage.family != "unknown" && !fromUsage.isOrchestratorWrapper { return fromUsage }
            let fromChat = resolveModelIdentity(fromEnum: ev.chatModelEnum, knownEnums: knownEnums)
            if fromChat.family != "unknown" && !fromChat.isOrchestratorWrapper { return fromChat }
            let fromDisp = parseStrictModelIdentity(ev.displayModelName)
            if fromDisp.family != "unknown" && !fromDisp.isOrchestratorWrapper { return fromDisp }
            let fromRaw = parseStrictModelIdentity(ev.rawModelId)
            if fromRaw.family != "unknown" && !fromRaw.isOrchestratorWrapper { return fromRaw }
        }
        return fromRec
    }

    private static func formatFieldSourceLabel(_ source: String, zh: Bool) -> String {
        switch source {
        case "chatEnum": return zh ? "请求模型" : "Requested model"
        case "usageEnum": return zh ? "计费返回模型" : "Billed model"
        case "execEnum": return zh ? "执行模型" : "Executed model"
        case "rawModelId": return zh ? "后端模型 ID" : "Backend model ID"
        case "displayName": return zh ? "界面显示模型" : "Displayed model"
        case "transcript": return zh ? "会话日志模型" : "Transcript model"
        default: return source
        }
    }

    public static func buildFieldMismatchEvent(
        turnIndex: Int,
        timestampMs: Int64,
        mismatch: FieldMismatchMatch,
        fallbackModelKey: String
    ) -> RoutingEvent {
        let leftZh = formatFieldSourceLabel(mismatch.leftSource, zh: true)
        let rightZh = formatFieldSourceLabel(mismatch.rightSource, zh: true)
        let leftEn = formatFieldSourceLabel(mismatch.leftSource, zh: false)
        let rightEn = formatFieldSourceLabel(mismatch.rightSource, zh: false)
        return RoutingEvent(
            severity: .hard,
            kind: .modelFieldMismatch,
            turnIndex: turnIndex,
            affectedTurns: [turnIndex],
            anchorTimestampMs: timestampMs,
            modelKey: fallbackModelKey,
            summaryZh: "同轮模型不一致：\(mismatch.leftLabel) ≠ \(mismatch.rightLabel)",
            summaryEn: "Model mismatch: \(mismatch.leftLabel) ≠ \(mismatch.rightLabel)",
            detailZh: "\(leftZh)（\(mismatch.leftLabel)）与\(rightZh)（\(mismatch.rightLabel)）不一致",
            detailEn: "\(leftEn) (\(mismatch.leftLabel)) disagrees with \(rightEn) (\(mismatch.rightLabel))"
        )
    }

    public static func buildModelBaselineIndex(
        allRecords: [TranscriptRecord],
        nowMs: Int64,
        evidenceByConversationId: [String: [TurnEvidenceKey: TurnTelemetryEvidence]] = [:],
        knownEnums: [Int: String] = ConversationTelemetryReader.knownModelEnums
    ) -> ModelBaselineIndex {
        let cutoffMs = nowMs - baselineWindowMs
        var recent: [(TranscriptRecord, Int64)] = []
        recent.reserveCapacity(allRecords.count)
        for rec in allRecords {
            let ts = timestampMs(rec.timestamp)
            if ts >= cutoffMs && ts <= nowMs + 60_000 {
                recent.append((rec, ts))
            }
        }
        recent.sort { $0.1 < $1.1 }

        var buckets: [String: ModelBaselineIndex.Bucket] = [:]
        var sampleCountTotal = 0

        for (rec, ts) in recent {
            let ev = evidenceByConversationId[rec.conversationId]?[TurnEvidenceKey(record: rec)]
            let identity = resolveEffectiveIdentity(record: rec, evidence: ev, knownEnums: knownEnums)
            if identity.family == "unknown" || identity.isOrchestratorWrapper { continue }

            let outTok = max(0, rec.outputTokens)
            var bucket = buckets[identity.baselineKey] ?? ModelBaselineIndex.Bucket()

            if outTok >= 80 {
                if let tk = rec.thinkingTokens, tk > 0, tk <= outTok {
                    bucket.thinkShares.append(.init(
                        conversationId: rec.conversationId,
                        timestampMs: ts,
                        value: Double(tk) / Double(outTok)
                    ))
                    sampleCountTotal += 1
                } else if ev?.thinkingState == .explicitZero {
                    bucket.thinkShares.append(.init(
                        conversationId: rec.conversationId,
                        timestampMs: ts,
                        value: 0.0
                    ))
                    sampleCountTotal += 1
                }
            }

            if outTok >= 80, let ms = rec.streamingMs, ms >= 300 {
                let rate = Double(outTok) / (Double(ms) / 1000.0)
                if rate.isFinite && rate > 0 && rate <= maxRealisticTps {
                    bucket.tps.append(.init(
                        conversationId: rec.conversationId,
                        timestampMs: ts,
                        value: rate
                    ))
                    sampleCountTotal += 1
                }
            }

            if let f = rec.ttftMs, f >= 0 {
                bucket.ttft.append(.init(
                    conversationId: rec.conversationId,
                    timestampMs: ts,
                    value: Double(f)
                ))
                sampleCountTotal += 1
            }

            buckets[identity.baselineKey] = bucket
        }

        let rev = "v\(routingRuleVersion):m\(buckets.count):s\(sampleCountTotal)"
        return ModelBaselineIndex(revision: rev, buckets: buckets)
    }

    private static func hasCacheCliffAround(
        ordered: [TranscriptRecord],
        orderedTs: [Int64],
        compactions: Set<Int>,
        startIdx: Int
    ) -> Bool {
        guard ordered.count >= 2 else { return false }
        let lo = max(1, startIdx - 1)
        let hi = min(ordered.count - 1, startIdx + 1)
        if lo > hi { return false }
        for k in lo...hi {
            if compactions.contains(k + 1) { continue }
            let gapMs = orderedTs[k] - orderedTs[k - 1]
            if gapMs < 0 || gapMs > cacheCliffMaxGapMs { continue }
            let prev = ordered[k - 1]
            let cur = ordered[k]
            let prevCtx = max(0, prev.inputTokens) + max(0, prev.cacheReadTokens)
            let curCtx = max(0, cur.inputTokens) + max(0, cur.cacheReadTokens)
            if prevCtx < 30_000 || Double(curCtx) < Double(prevCtx) * 0.8 { continue }
            let prevHit = Double(max(0, prev.cacheReadTokens)) / Double(prevCtx)
            let curHit = Double(max(0, cur.cacheReadTokens)) / Double(curCtx)
            if prevHit >= 0.7 && curHit < 0.15 {
                return true
            }
        }
        return false
    }

    public static func analyzeSessionRouting(
        conversationId: String,
        records: [TranscriptRecord],
        evidenceByKey: [TurnEvidenceKey: TurnTelemetryEvidence]? = nil,
        switchSignalsByKey: [TurnEvidenceKey: TurnSwitchSignal]? = nil,
        baselineIndex: ModelBaselineIndex? = nil,
        knownEnums: [Int: String] = ConversationTelemetryReader.knownModelEnums,
        evidenceRevision: Int = 0
    ) -> SessionRoutingAnalysis {
        let revToken = "\(evidenceRevision)|\(baselineIndex?.revision ?? "0")"
        guard !records.isEmpty else {
            return SessionRoutingAnalysis(
                health: SessionRoutingHealth(
                    status: .ok,
                    hardCount: 0,
                    suspectedCount: 0,
                    switchCount: 0,
                    latestAnomaly: nil,
                    evidenceRevision: revToken
                ),
                events: [],
                eventsByTurn: [:]
            )
        }

        let ordered = sortRecordsChronologically(records)
        let orderedTs = ordered.map { timestampMs($0.timestamp) }
        let compactions = detectCompactionTurnSet(ordered)
        let evidences: [TurnTelemetryEvidence?] = ordered.map { rec in
            evidenceByKey?[TurnEvidenceKey(record: rec)]
        }
        let switchSignals: [TurnSwitchSignal?] = ordered.map { rec in
            switchSignalsByKey?[TurnEvidenceKey(record: rec)]
        }
        var inPlanModeBefore = [Bool](repeating: false, count: ordered.count)
        var planModeActive = false
        for i in 0..<ordered.count {
            // Apply precededByExitPlanMode before precededByEnterPlanMode so tool-only exit -> enter sequences end active.
            if switchSignals[i]?.precededByExitPlanMode == true { planModeActive = false }
            if switchSignals[i]?.precededByEnterPlanMode == true { planModeActive = true }
            inPlanModeBefore[i] = planModeActive
            if switchSignals[i]?.hasEnterPlanMode == true { planModeActive = true }
            if switchSignals[i]?.hasExitPlanMode == true { planModeActive = false }
        }
        let identities: [ModelIdentity] = ordered.enumerated().map { idx, rec in
            resolveEffectiveIdentity(record: rec, evidence: evidences[idx], knownEnums: knownEnums)
        }

        var events: [RoutingEvent] = []
        var hardTurnSet = Set<Int>()

        // 1. Hard anomaly: model_field_mismatch
        for i in 0..<ordered.count {
            guard let ev = evidences[i] else { continue }
            if let mismatch = detectFieldMismatch(evidence: ev, knownEnums: knownEnums) {
                let turnIndex = i + 1
                events.append(buildFieldMismatchEvent(
                    turnIndex: turnIndex,
                    timestampMs: orderedTs[i],
                    mismatch: mismatch,
                    fallbackModelKey: identities[i].baselineKey
                ))
                hardTurnSet.insert(turnIndex)
            }
        }

        // 2. Hard anomaly: thinking_dropped
        var zeroStreakStart = -1
        func flushZeroStreak(_ endIdx: Int) {
            guard zeroStreakStart >= 0, endIdx >= zeroStreakStart else {
                zeroStreakStart = -1
                return
            }
            let len = endIdx - zeroStreakStart + 1
            var maxOutput = 0
            for k in zeroStreakStart...endIdx {
                maxOutput = max(maxOutput, max(0, ordered[k].outputTokens))
            }
            if len >= 2 || maxOutput >= 200 {
                var affected: [Int] = []
                for k in zeroStreakStart...endIdx {
                    affected.append(k + 1)
                    hardTurnSet.insert(k + 1)
                }
                let firstOut = max(0, ordered[zeroStreakStart].outputTokens)
                // Anchor at earliest confirming turn (turn 1 if output >= 200, else turn 2).
                let confirmIdx = firstOut >= 200 ? zeroStreakStart : (zeroStreakStart + 1)
                let id = identities[zeroStreakStart]
                events.append(RoutingEvent(
                    severity: .hard,
                    kind: .thinkingDropped,
                    turnIndex: zeroStreakStart + 1,
                    affectedTurns: affected,
                    anchorTimestampMs: orderedTs[confirmIdx],
                    modelKey: id.baselineKey,
                    summaryZh: len > 1
                        ? "推理模型连续 \(len) 轮思考归零（\(id.canonicalLabel)）"
                        : "推理模型长输出思考归零（\(id.canonicalLabel)，输出 \(maxOutput) tok）",
                    summaryEn: len > 1
                        ? "Reasoning model emitted 0 thinking tokens for \(len) consecutive turns (\(id.canonicalLabel))"
                        : "Reasoning model emitted 0 thinking tokens on long reply (\(id.canonicalLabel), \(maxOutput) tok)",
                    detailZh: "本地 DB 确认思考 Token 为 0，最大输出 \(maxOutput) tok",
                    detailEn: "Local DB confirmed 0 thinking tokens (max output \(maxOutput) tok)"
                ))
            }
            zeroStreakStart = -1
        }

        for i in 0..<ordered.count {
            let rec = ordered[i]
            let id = identities[i]
            let ev = evidences[i]
            let outTok = max(0, rec.outputTokens)
            let qualifies = id.family != "unknown"
                && !id.isOrchestratorWrapper
                && id.tierGroup == "gemini"
                && id.isReasoningModel
                && id.effort != .low
                && ev?.matchConfidence == .exactUnique
                && ev?.thinkingState == .explicitZero
                && outTok >= 100
            if !qualifies {
                flushZeroStreak(i - 1)
                continue
            }
            if zeroStreakStart >= 0 {
                let gapMs = orderedTs[i] - orderedTs[i - 1]
                if identities[i - 1].family != id.family
                    || gapMs < 0
                    || gapMs > maxChainGapMs
                    || compactions.contains(i + 1) {
                    flushZeroStreak(i - 1)
                    zeroStreakStart = i
                }
            } else {
                zeroStreakStart = i
            }
        }
        flushZeroStreak(ordered.count - 1)

        // 3. Hard anomaly: transient_downgrade_dip vs neutral model_switch
        struct ModelRun {
            var startIdx: Int
            var endIdx: Int
            var identity: ModelIdentity
            var hadUnknownGapBefore: Bool
            var isDip: Bool
            var skipSwitch: Bool
        }
        var runs: [ModelRun] = []
        var sawUnknownGap = false
        for i in 0..<ordered.count {
            let id = identities[i]
            if id.family == "unknown" || id.isOrchestratorWrapper {
                sawUnknownGap = true
                continue
            }
            if !runs.isEmpty,
               !sawUnknownGap,
               runs[runs.count - 1].identity.family == id.family,
               runs[runs.count - 1].identity.effort == id.effort {
                runs[runs.count - 1].endIdx = i
            } else {
                runs.append(ModelRun(
                    startIdx: i,
                    endIdx: i,
                    identity: id,
                    hadUnknownGapBefore: sawUnknownGap,
                    isDip: false,
                    skipSwitch: false
                ))
                sawUnknownGap = false
            }
        }

        if runs.count >= 2 {
            for m in 1..<runs.count {
                let prev = runs[m - 1]
                let cur = runs[m]
                let hasNext = (m + 1) < runs.count
                let runLen = cur.endIdx - cur.startIdx + 1

                var dipWithinWindow = false
                if !cur.hadUnknownGapBefore,
                   hasNext,
                   !runs[m + 1].hadUnknownGapBefore,
                   runLen <= 2,
                   prev.identity.family == runs[m + 1].identity.family,
                   prev.identity.effort == runs[m + 1].identity.effort,
                   compareModelTier(from: prev.identity, to: cur.identity) == 1 {
                    let curStartSig = switchSignals[cur.startIdx]
                    let nextStartSig = switchSignals[runs[m + 1].startIdx]

                    let entryByUser = curStartSig?.precededByUserInput == true
                    let exitByUser = nextStartSig?.precededByUserInput == true
                    let exitByPlanMode = (nextStartSig?.precededByExitPlanMode == true)
                        || (cur.startIdx...cur.endIdx).contains { idx in
                            let sig = switchSignals[idx]
                            return sig?.hasExitPlanMode == true
                                || (idx > cur.startIdx && sig?.precededByExitPlanMode == true && !inPlanModeBefore[idx])
                        }
                    let entryByPlanMode = inPlanModeBefore[cur.startIdx]
                        || (curStartSig?.hasEnterPlanMode == true)

                    let intentionalBoundary = (entryByUser || entryByPlanMode) && (exitByUser || exitByPlanMode)
                    if !intentionalBoundary {
                        dipWithinWindow = true
                        for k in cur.startIdx...runs[m + 1].startIdx {
                            let gapMs = orderedTs[k] - orderedTs[k - 1]
                            if gapMs < 0 || gapMs > maxChainGapMs {
                                dipWithinWindow = false
                                break
                            }
                        }
                    }
                }

                if dipWithinWindow, hasNext {
                    runs[m].isDip = true
                    runs[m + 1].skipSwitch = true
                    var affected: [Int] = []
                    for k in cur.startIdx...cur.endIdx {
                        affected.append(k + 1)
                        hardTurnSet.insert(k + 1)
                    }
                    let confirmedTs = orderedTs[runs[m + 1].startIdx]
                    let turnSpan = runLen > 1 ? "\(cur.startIdx + 1)–\(cur.endIdx + 1)" : "\(cur.startIdx + 1)"
                    events.append(RoutingEvent(
                        severity: .hard,
                        kind: .transientDowngradeDip,
                        turnIndex: cur.startIdx + 1,
                        affectedTurns: affected,
                        anchorTimestampMs: confirmedTs,
                        modelKey: "\(prev.identity.baselineKey)->\(cur.identity.baselineKey)",
                        summaryZh: "突发短时回落：\(prev.identity.canonicalLabel) → \(cur.identity.canonicalLabel)（\(runLen) 轮后回切）",
                        summaryEn: "Transient downgrade dip: \(prev.identity.canonicalLabel) → \(cur.identity.canonicalLabel) (\(runLen) turn\(runLen > 1 ? "s" : ""))",
                        detailZh: "第 \(turnSpan) 轮短暂落至低档位后又切回原模型",
                        detailEn: "Briefly dropped to lower tier on turn \(turnSpan) before returning"
                    ))
                } else if !runs[m].isDip && !runs[m].skipSwitch {
                    let differs = cur.identity.family != prev.identity.family
                        || (cur.identity.effort != .unspecified
                            && prev.identity.effort != .unspecified
                            && cur.identity.effort != prev.identity.effort)
                    if differs {
                        events.append(RoutingEvent(
                            severity: .switch,
                            kind: .modelSwitch,
                            turnIndex: cur.startIdx + 1,
                            affectedTurns: [cur.startIdx + 1],
                            anchorTimestampMs: orderedTs[cur.startIdx],
                            modelKey: "\(prev.identity.baselineKey)->\(cur.identity.baselineKey)",
                            summaryZh: "会中切模型：\(prev.identity.canonicalLabel) → \(cur.identity.canonicalLabel)",
                            summaryEn: "Mid-session model switch: \(prev.identity.canonicalLabel) → \(cur.identity.canonicalLabel)"
                        ))
                    }
                }
            }
        }

        // 4. Suspected fingerprint: telemetry_drift
        if let baselineIndex {
            struct DriftTurnInfo {
                let idx: Int
                let thinkTokens: Int
                let thinkShare: Double
                let tps: Double?
                let ttft: Double?
            }
            struct DriftSummaryStats {
                let winThink: Double
                let baseThinkP50: Double
                let winTps: Double?
                let baseTpsP50: Double?
                let winTtft: Double?
                let baseTtftP50: Double?
                let speedSpiked: Bool
                let ttftDropped: Bool
            }

            func flushDriftRun(_ run: [DriftTurnInfo], identity: ModelIdentity) {
                guard run.count >= 3 else { return }
                var mergedStart = -1
                var mergedEnd = -1
                var bestStats: DriftSummaryStats? = nil

                func emitMerged() {
                    guard mergedStart >= 0, mergedEnd >= mergedStart, let stats = bestStats else {
                        mergedStart = -1
                        mergedEnd = -1
                        bestStats = nil
                        return
                    }
                    let firstInfo = run[mergedStart]
                    var affected: [Int] = []
                    for k in mergedStart...mergedEnd {
                        affected.append(run[k].idx + 1)
                    }
                    let withCliff = hasCacheCliffAround(
                        ordered: ordered,
                        orderedTs: orderedTs,
                        compactions: compactions,
                        startIdx: firstInfo.idx
                    )
                    let thinkPct = Int((stats.winThink * 100.0).rounded())
                    let baseThinkPct = Int((stats.baseThinkP50 * 100.0).rounded())
                    var detailZh = ["思考占比 \(thinkPct)%（基线 \(baseThinkPct)%）"]
                    var detailEn = ["thinking \(thinkPct)% (baseline \(baseThinkPct)%)"]
                    if stats.speedSpiked, let wt = stats.winTps, let bt = stats.baseTpsP50 {
                        detailZh.append("速度 \(Int(wt.rounded())) tok/s（基线 \(Int(bt.rounded()))）")
                        detailEn.append("speed \(Int(wt.rounded())) tok/s (baseline \(Int(bt.rounded())))")
                    }
                    if stats.ttftDropped, let wf = stats.winTtft, let bf = stats.baseTtftP50 {
                        let wStr = String(format: "%.1f", wf / 1000.0)
                        let bStr = String(format: "%.1f", bf / 1000.0)
                        detailZh.append("TTFT \(wStr)s（基线 \(bStr)s）")
                        detailEn.append("TTFT \(wStr)s (baseline \(bStr)s)")
                    }
                    if withCliff {
                        detailZh.append("伴随短间隔缓存断层")
                        detailEn.append("with short-gap cache cliff")
                    }
                    events.append(RoutingEvent(
                        severity: .suspected,
                        kind: .telemetryDrift,
                        turnIndex: firstInfo.idx + 1,
                        affectedTurns: affected,
                        anchorTimestampMs: orderedTs[firstInfo.idx],
                        modelKey: identity.baselineKey,
                        summaryZh: "疑似暗路由漂移：连续 \(affected.count) 轮偏离 \(identity.canonicalLabel) 基线",
                        summaryEn: "Suspected routing drift: \(affected.count) turns diverged from \(identity.canonicalLabel) baseline",
                        detailZh: detailZh.joined(separator: " · "),
                        detailEn: detailEn.joined(separator: " · "),
                        withCacheCliff: withCliff ? true : nil
                    ))
                    mergedStart = -1
                    mergedEnd = -1
                    bestStats = nil
                }

                var queryCache = BaselineQueryCache()
                for w in 0...(run.count - 3) {
                    let a = run[w]
                    let b = run[w + 1]
                    let c = run[w + 2]
                    let maxThink = max(a.thinkShare, max(b.thinkShare, c.thinkShare))
                    if maxThink >= 0.2
                        || a.thinkTokens >= driftMaxThinkingTokens
                        || b.thinkTokens >= driftMaxThinkingTokens
                        || c.thinkTokens >= driftMaxThinkingTokens {
                        continue
                    }

                    let baseline = baselineIndex.query(
                        baselineKey: identity.baselineKey,
                        excludingConversationId: conversationId,
                        beforeTimestampMs: orderedTs[a.idx],
                        cache: &queryCache
                    )
                    guard let thinkP25 = baseline.thinkP25, let thinkP50 = baseline.thinkP50 else { continue }
                    guard baseline.tpsP75 != nil || baseline.ttftP25 != nil else { continue }

                    let thinkThreshold = min(thinkP25 * 0.55, 0.2)
                    if !(maxThink < thinkThreshold) { continue }
                    let winThink = median3(a.thinkShare, b.thinkShare, c.thinkShare)

                    let winTps: Double?
                    if let ta = a.tps, let tb = b.tps, let tc = c.tps {
                        winTps = median3(ta, tb, tc)
                    } else {
                        winTps = nil
                    }
                    let speedSpiked = baseline.tpsP75 != nil && winTps != nil && (winTps! > baseline.tpsP75! * 1.35)

                    let winTtft: Double?
                    if let fa = a.ttft, let fb = b.ttft, let fc = c.ttft {
                        winTtft = median3(fa, fb, fc)
                    } else {
                        winTtft = nil
                    }
                    let ttftDropped = baseline.ttftP25 != nil && winTtft != nil && (winTtft! < baseline.ttftP25! * 0.6)

                    if speedSpiked || ttftDropped {
                        if mergedStart < 0 {
                            mergedStart = w
                            mergedEnd = w + 2
                            bestStats = DriftSummaryStats(
                                winThink: winThink,
                                baseThinkP50: thinkP50,
                                winTps: winTps,
                                baseTpsP50: baseline.tpsP50,
                                winTtft: winTtft,
                                baseTtftP50: baseline.ttftP50,
                                speedSpiked: speedSpiked,
                                ttftDropped: ttftDropped
                            )
                        } else if w <= mergedEnd + 1 {
                            mergedEnd = max(mergedEnd, w + 2)
                        } else {
                            emitMerged()
                            mergedStart = w
                            mergedEnd = w + 2
                            bestStats = DriftSummaryStats(
                                winThink: winThink,
                                baseThinkP50: thinkP50,
                                winTps: winTps,
                                baseTpsP50: baseline.tpsP50,
                                winTtft: winTtft,
                                baseTtftP50: baseline.ttftP50,
                                speedSpiked: speedSpiked,
                                ttftDropped: ttftDropped
                            )
                        }
                    }
                }
                emitMerged()
            }

            var curRun: [DriftTurnInfo] = []
            var curIdentity: ModelIdentity? = nil
            for i in 0..<ordered.count {
                let rec = ordered[i]
                let id = identities[i]
                let ev = evidences[i]
                let outTok = max(0, rec.outputTokens)
                let hasKnownThinking = ((rec.thinkingTokens ?? 0) > 0 && (rec.thinkingTokens ?? 0) <= outTok)
                    || ev?.thinkingState == .explicitZero
                let qualifies = !hardTurnSet.contains(i + 1)
                    && id.family != "unknown"
                    && !id.isOrchestratorWrapper
                    && id.tierGroup == "gemini"
                    && id.isReasoningModel
                    && outTok >= 80
                    && hasKnownThinking
                if !qualifies {
                    if let cid = curIdentity { flushDriftRun(curRun, identity: cid) }
                    curRun = []
                    curIdentity = nil
                    continue
                }
                if let last = curRun.last, let cid = curIdentity {
                    let gapMs = orderedTs[i] - orderedTs[last.idx]
                    if last.idx != i - 1
                        || cid.baselineKey != id.baselineKey
                        || gapMs < 0
                        || gapMs > maxChainGapMs
                        || compactions.contains(i + 1) {
                        flushDriftRun(curRun, identity: cid)
                        curRun = []
                        curIdentity = nil
                    }
                }
                let thinkTok = (rec.thinkingTokens ?? 0) > 0 ? (rec.thinkingTokens ?? 0) : 0
                let rawTps: Double? = (rec.streamingMs ?? 0) >= 300
                    ? Double(outTok) / (Double(rec.streamingMs!) / 1000.0)
                    : nil
                let tps: Double? = rawTps.flatMap { ($0.isFinite && $0 > 0 && $0 <= maxRealisticTps) ? $0 : nil }
                let ttft: Double? = (rec.ttftMs ?? -1) >= 0 ? Double(rec.ttftMs!) : nil
                curIdentity = id
                curRun.append(DriftTurnInfo(
                    idx: i,
                    thinkTokens: thinkTok,
                    thinkShare: Double(thinkTok) / Double(outTok),
                    tps: tps,
                    ttft: ttft
                ))
            }
            if let cid = curIdentity { flushDriftRun(curRun, identity: cid) }
        }

        // Sort events chronologically and map by turn (hard > suspected > switch)
        events.sort { lhs, rhs in
            if lhs.turnIndex != rhs.turnIndex { return lhs.turnIndex < rhs.turnIndex }
            return severityPriority(lhs.severity) > severityPriority(rhs.severity)
        }

        var eventsByTurn: [Int: RoutingEvent] = [:]
        var hardCount = 0
        var suspectedCount = 0
        var switchCount = 0
        var latestHard: RoutingEvent? = nil
        var latestSuspected: RoutingEvent? = nil

        for ev in events {
            switch ev.severity {
            case .hard:
                hardCount += 1
                if latestHard == nil
                    || ev.anchorTimestampMs > latestHard!.anchorTimestampMs
                    || (ev.anchorTimestampMs == latestHard!.anchorTimestampMs && ev.turnIndex >= latestHard!.turnIndex) {
                    latestHard = ev
                }
            case .suspected:
                suspectedCount += 1
                if latestSuspected == nil
                    || ev.anchorTimestampMs > latestSuspected!.anchorTimestampMs
                    || (ev.anchorTimestampMs == latestSuspected!.anchorTimestampMs && ev.turnIndex >= latestSuspected!.turnIndex) {
                    latestSuspected = ev
                }
            case .switch:
                switchCount += 1
            }

            for t in ev.affectedTurns {
                if let existing = eventsByTurn[t] {
                    if severityPriority(ev.severity) > severityPriority(existing.severity) {
                        eventsByTurn[t] = ev
                    }
                } else {
                    eventsByTurn[t] = ev
                }
            }
        }

        let status: RoutingHealthStatus = hardCount > 0 ? .hard : (suspectedCount > 0 ? .suspected : .ok)
        let latestAnomaly = latestHard ?? latestSuspected

        return SessionRoutingAnalysis(
            health: SessionRoutingHealth(
                status: status,
                hardCount: hardCount,
                suspectedCount: suspectedCount,
                switchCount: switchCount,
                latestAnomaly: latestAnomaly,
                evidenceRevision: revToken
            ),
            events: events,
            eventsByTurn: eventsByTurn
        )
    }

    public static func summarizeDashboardRouting(
        sessions: [(conversationId: String, title: String, lastUpdatedMs: Int64, health: SessionRoutingHealth)],
        nowMs: Int64
    ) -> DashboardRoutingSummary {
        let cutoffMs = nowMs - summaryRecentWindowMs
        var hardCount = 0
        var suspectedCount = 0
        var affectedSessionCount = 0
        var best: (id: String, title: String, anomaly: RoutingEvent)? = nil

        for s in sessions {
            let h = s.health
            guard h.status != .ok, s.lastUpdatedMs >= cutoffMs else { continue }
            hardCount += h.hardCount
            suspectedCount += h.suspectedCount
            affectedSessionCount += 1
            if let cand = h.latestAnomaly {
                if let cur = best {
                    let candP = severityPriority(cand.severity)
                    let curP = severityPriority(cur.anomaly.severity)
                    if candP > curP || (candP == curP && cand.anchorTimestampMs > cur.anomaly.anchorTimestampMs) {
                        best = (s.conversationId, s.title, cand)
                    }
                } else {
                    best = (s.conversationId, s.title, cand)
                }
            }
        }

        let status: RoutingHealthStatus = hardCount > 0 ? .hard : (suspectedCount > 0 ? .suspected : .ok)
        return DashboardRoutingSummary(
            status: status,
            hardCount: hardCount,
            suspectedCount: suspectedCount,
            affectedSessionCount: affectedSessionCount,
            latestSessionId: best?.id,
            latestSessionTitle: best?.title,
            latestAnomaly: best?.anomaly
        )
    }
}
