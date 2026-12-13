import Foundation

// MARK: - Local Transcript Records

public struct TranscriptRecord: Sendable, Equatable, Codable {
    public let timestamp: Date
    public let model: String
    /// Uncached input tokens (`input_tokens` in transcript.jsonl).
    public let inputTokens: Int
    /// Cached input tokens (`cache_read_tokens` in transcript.jsonl).
    public let cacheReadTokens: Int
    /// Output tokens (`output_tokens` in transcript.jsonl, inclusive of thinking tokens).
    public let outputTokens: Int
    public let conversationId: String
    /// Optional thinking tokens enriched from `conversations/<id>.db` (`gen_metadata`), strictly `<= outputTokens`.
    public let thinkingTokens: Int?
    /// Optional time-to-first-token in milliseconds from `gen_metadata`.
    public let ttftMs: Int?
    /// Optional actual streaming generation duration in milliseconds from `gen_metadata`.
    public let streamingMs: Int?

    /// Upper bound for per-turn TTFT / streaming duration telemetry (24 hours in ms).
    public static let maxTelemetryDurationMs = 86_400_000

    public init(
        timestamp: Date,
        model: String,
        inputTokens: Int,
        cacheReadTokens: Int,
        outputTokens: Int,
        conversationId: String,
        thinkingTokens: Int? = nil,
        ttftMs: Int? = nil,
        streamingMs: Int? = nil
    ) {
        self.timestamp = timestamp
        self.model = model
        self.inputTokens = max(0, inputTokens)
        self.cacheReadTokens = max(0, cacheReadTokens)
        self.outputTokens = max(0, outputTokens)
        self.conversationId = conversationId
        if let t = thinkingTokens, t > 0, t <= self.outputTokens {
            self.thinkingTokens = t
        } else {
            self.thinkingTokens = nil
        }
        if let f = ttftMs, f >= 0, f <= Self.maxTelemetryDurationMs {
            self.ttftMs = f
        } else {
            self.ttftMs = nil
        }
        if let s = streamingMs, s > 0, s <= Self.maxTelemetryDurationMs {
            self.streamingMs = s
        } else {
            self.streamingMs = nil
        }
    }

    public var totalInputTokens: Int {
        inputTokens + cacheReadTokens
    }

    public var totalTokens: Int {
        inputTokens + cacheReadTokens + outputTokens
    }
}

// MARK: - Aggregated Local Usage

public struct UsageWindowSummary: Sendable, Equatable {
    public let uncachedInputTokens: Int
    public let cacheReadTokens: Int
    public let outputTokens: Int
    public let thinkingTokens: Int
    public let requestCount: Int
    public let estimatedCostUSD: Double
    public let cacheSavingsUSD: Double
    public let unpricedModels: [String]
    /// Estimated visible API-equivalent cost for Gemini quota-family models only (excluding Claude/GPT 3P models).
    public let geminiCostUSD: Double
    /// Visible uncached input tokens for Gemini quota-family models only.
    public let geminiUncachedInputTokens: Int

    public init(
        uncachedInputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        outputTokens: Int = 0,
        thinkingTokens: Int = 0,
        requestCount: Int = 0,
        estimatedCostUSD: Double = 0,
        cacheSavingsUSD: Double = 0,
        unpricedModels: [String] = [],
        geminiCostUSD: Double = 0,
        geminiUncachedInputTokens: Int = 0
    ) {
        self.uncachedInputTokens = uncachedInputTokens
        self.cacheReadTokens = cacheReadTokens
        self.outputTokens = outputTokens
        self.thinkingTokens = max(0, thinkingTokens)
        self.requestCount = requestCount
        self.estimatedCostUSD = estimatedCostUSD
        self.cacheSavingsUSD = cacheSavingsUSD
        self.unpricedModels = unpricedModels
        self.geminiCostUSD = geminiCostUSD
        self.geminiUncachedInputTokens = geminiUncachedInputTokens
    }

    public var totalInputTokens: Int {
        uncachedInputTokens + cacheReadTokens
    }

    public var totalTokens: Int {
        uncachedInputTokens + cacheReadTokens + outputTokens
    }

    /// Cache hit rate in [0, 1].
    public var cacheHitRate: Double {
        let denom = totalInputTokens
        guard denom > 0 else { return 0 }
        return Double(cacheReadTokens) / Double(denom)
    }

    /// Share of output tokens spent on thinking in [0, 1].
    public var thinkingShare: Double {
        guard outputTokens > 0, thinkingTokens > 0 else { return 0 }
        return min(1.0, Double(thinkingTokens) / Double(outputTokens))
    }

    public var hasUnpricedModels: Bool {
        !unpricedModels.isEmpty
    }
}

public enum CollaborationMode: String, Sendable, Equatable, Codable, Hashable, CaseIterable {
    case solo
    case swarm
    case teamwork
    case subagent

    public func displayName(zh: Bool) -> String {
        switch self {
        case .solo: return zh ? "单会话" : "Solo"
        case .swarm: return zh ? "蜂群" : "Swarm"
        case .teamwork: return "Teamwork"
        case .subagent: return zh ? "子代理" : "Subagent"
        }
    }
}

public struct RawTopologyRow: Sendable, Equatable {
    public let conversationId: String
    public let parentConversationId: String
    public let agentName: String
    public let nestingDepth: Int

    public init(
        conversationId: String,
        parentConversationId: String,
        agentName: String,
        nestingDepth: Int
    ) {
        self.conversationId = conversationId
        self.parentConversationId = parentConversationId
        self.agentName = agentName
        self.nestingDepth = nestingDepth
    }
}

public struct ConversationTopologyNode: Sendable, Equatable {
    public let conversationId: String
    public let parentConversationId: String?
    public let rootConversationId: String
    public let agentName: String
    public let nestingDepth: Int
    public let mode: CollaborationMode

    public init(
        conversationId: String,
        parentConversationId: String?,
        rootConversationId: String,
        agentName: String,
        nestingDepth: Int,
        mode: CollaborationMode
    ) {
        self.conversationId = conversationId
        self.parentConversationId = parentConversationId
        self.rootConversationId = rootConversationId
        self.agentName = agentName
        self.nestingDepth = nestingDepth
        self.mode = mode
    }
}

public enum ConversationTopologyClassifier {
    private static let builtinSubagentNames: Set<String> = [
        "browser", "research", "self", "image-generator",
    ]
    private static let maxChainDepth = 16

    public static func isTeamworkAgentName(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "teamwork" || lower.hasPrefix("teamwork_")
    }

    public static func classify(
        rows: [RawTopologyRow],
        swarmCoordinatorIds: Set<String>
    ) -> [String: ConversationTopologyNode] {
        var rowById: [String: RawTopologyRow] = [:]
        rowById.reserveCapacity(rows.count)
        for row in rows where !row.conversationId.isEmpty {
            rowById[row.conversationId] = row
        }

        var result: [String: ConversationTopologyNode] = [:]
        result.reserveCapacity(rowById.count)

        for (cid, row) in rowById {
            var chain: [String] = [cid]
            var visited: Set<String> = [cid]
            var cursor = row.parentConversationId
            var hops = 0
            while !cursor.isEmpty, hops < maxChainDepth, !visited.contains(cursor) {
                visited.insert(cursor)
                chain.append(cursor)
                hops += 1
                if let parentRow = rowById[cursor] {
                    cursor = parentRow.parentConversationId
                } else {
                    break
                }
            }

            let rootId = chain.last ?? cid
            let parentId: String? = row.parentConversationId.isEmpty ? nil : row.parentConversationId
            let lowerSelfAgent = row.agentName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            let hasTeamworkInChain = chain.contains { id in
                guard let name = rowById[id]?.agentName else { return false }
                return isTeamworkAgentName(name)
            }
            let hasSwarmAncestor = chain.dropFirst().contains { swarmCoordinatorIds.contains($0) }

            let mode: CollaborationMode
            if hasTeamworkInChain {
                mode = .teamwork
            } else if parentId == nil {
                mode = .solo
            } else if builtinSubagentNames.contains(lowerSelfAgent) {
                mode = .subagent
            } else if hasSwarmAncestor {
                mode = .swarm
            } else {
                mode = .subagent
            }

            result[cid] = ConversationTopologyNode(
                conversationId: cid,
                parentConversationId: parentId,
                rootConversationId: rootId,
                agentName: row.agentName,
                nestingDepth: row.nestingDepth,
                mode: mode
            )
        }
        return result
    }
}

public struct ModelSourceShare: Sendable, Equatable, Identifiable {
    public var id: String { mode.rawValue }
    public let mode: CollaborationMode
    public let share: Double
    public let estimatedCostUSD: Double?
    public let totalTokens: Int
    public let requestCount: Int
    public let conversationCount: Int

    public init(
        mode: CollaborationMode,
        share: Double,
        estimatedCostUSD: Double?,
        totalTokens: Int,
        requestCount: Int,
        conversationCount: Int
    ) {
        self.mode = mode
        self.share = share
        self.estimatedCostUSD = estimatedCostUSD
        self.totalTokens = totalTokens
        self.requestCount = requestCount
        self.conversationCount = conversationCount
    }
}

public struct ToolCallEvent: Sendable, Equatable {
    public let timestamp: Date
    public let name: String

    public init(timestamp: Date, name: String) {
        self.timestamp = timestamp
        self.name = name
    }
}

public struct ConversationToolActivity: Sendable, Equatable {
    public let latestToolName: String?
    public let latestToolAt: Date?
    public let recent1hEditCount: Int
    public let recent1hCommandCount: Int
    public let recent1hReadCount: Int

    public init(
        latestToolName: String? = nil,
        latestToolAt: Date? = nil,
        recent1hEditCount: Int = 0,
        recent1hCommandCount: Int = 0,
        recent1hReadCount: Int = 0
    ) {
        self.latestToolName = latestToolName
        self.latestToolAt = latestToolAt
        self.recent1hEditCount = max(0, recent1hEditCount)
        self.recent1hCommandCount = max(0, recent1hCommandCount)
        self.recent1hReadCount = max(0, recent1hReadCount)
    }

    public static let editToolNames: Set<String> = [
        "edit_file", "write_file", "replace_file_content", "multi_replace_file_content",
    ]
    public static let commandToolNames: Set<String> = [
        "run_command", "command_status", "send_command_input",
    ]
    public static let readToolNames: Set<String> = [
        "read_file", "view_file", "view_file_outline", "view_code_item", "find_by_name", "grep_search", "list_dir",
    ]

    public var totalRecent1hCount: Int {
        recent1hEditCount + recent1hCommandCount + recent1hReadCount
    }
}

public struct ChildModelDriftSummary: Sendable, Equatable {
    public let mode: CollaborationMode
    public let childCount: Int
    public let childPrimaryModel: String
    public let childPrimaryModelDisplayName: String
    public let hasModelDrift: Bool

    public init(
        mode: CollaborationMode,
        childCount: Int,
        childPrimaryModel: String,
        childPrimaryModelDisplayName: String,
        hasModelDrift: Bool
    ) {
        self.mode = mode
        self.childCount = childCount
        self.childPrimaryModel = childPrimaryModel
        self.childPrimaryModelDisplayName = childPrimaryModelDisplayName
        self.hasModelDrift = hasModelDrift
    }
}

public struct SessionActivitySnapshot: Sendable, Equatable {
    public let conversationId: String
    public let latestModel: String?
    public let latestModelDisplayName: String?
    public let lastResponseAt: Date?
    public let latestToolName: String?
    public let latestContextTokens: Int
    public let todayRequestCount: Int
    public let todayCostUSD: Double
    public let recent1hEditCount: Int
    public let recent1hCommandCount: Int
    public let recent1hReadCount: Int
    public let childSummary: ChildModelDriftSummary?
    public let routingHealth: SessionRoutingHealth?

    public init(
        conversationId: String,
        latestModel: String? = nil,
        latestModelDisplayName: String? = nil,
        lastResponseAt: Date? = nil,
        latestToolName: String? = nil,
        latestContextTokens: Int = 0,
        todayRequestCount: Int = 0,
        todayCostUSD: Double = 0,
        recent1hEditCount: Int = 0,
        recent1hCommandCount: Int = 0,
        recent1hReadCount: Int = 0,
        childSummary: ChildModelDriftSummary? = nil,
        routingHealth: SessionRoutingHealth? = nil
    ) {
        self.conversationId = conversationId
        self.latestModel = latestModel
        self.latestModelDisplayName = latestModelDisplayName
        self.lastResponseAt = lastResponseAt
        self.latestToolName = latestToolName
        self.latestContextTokens = max(0, latestContextTokens)
        self.todayRequestCount = max(0, todayRequestCount)
        self.todayCostUSD = todayCostUSD
        self.recent1hEditCount = max(0, recent1hEditCount)
        self.recent1hCommandCount = max(0, recent1hCommandCount)
        self.recent1hReadCount = max(0, recent1hReadCount)
        self.childSummary = childSummary
        self.routingHealth = routingHealth
    }

    public var hasRecentToolCounts: Bool {
        (recent1hEditCount + recent1hCommandCount + recent1hReadCount) > 0
    }
}

public struct ModelUsageSummary: Sendable, Equatable, Identifiable {
    public var id: String { model }
    public let model: String
    public let displayName: String
    public let uncachedInputTokens: Int
    public let cacheReadTokens: Int
    public let outputTokens: Int
    public let thinkingTokens: Int
    public let requestCount: Int
    public let estimatedCostUSD: Double?
    public let cacheSavingsUSD: Double?
    public let sourceBreakdown: [ModelSourceShare]

    public init(
        model: String,
        displayName: String,
        uncachedInputTokens: Int,
        cacheReadTokens: Int,
        outputTokens: Int,
        thinkingTokens: Int = 0,
        requestCount: Int,
        estimatedCostUSD: Double?,
        cacheSavingsUSD: Double?,
        sourceBreakdown: [ModelSourceShare] = []
    ) {
        self.model = model
        self.displayName = displayName
        self.uncachedInputTokens = uncachedInputTokens
        self.cacheReadTokens = cacheReadTokens
        self.outputTokens = outputTokens
        self.thinkingTokens = max(0, thinkingTokens)
        self.requestCount = requestCount
        self.estimatedCostUSD = estimatedCostUSD
        self.cacheSavingsUSD = cacheSavingsUSD
        self.sourceBreakdown = sourceBreakdown
    }

    public var hasNonSoloSources: Bool {
        sourceBreakdown.contains { $0.mode != .solo }
    }

    public var totalInputTokens: Int {
        uncachedInputTokens + cacheReadTokens
    }

    public var totalTokens: Int {
        uncachedInputTokens + cacheReadTokens + outputTokens
    }

    public var cacheHitRate: Double {
        let denom = totalInputTokens
        guard denom > 0 else { return 0 }
        return Double(cacheReadTokens) / Double(denom)
    }

    /// Share of output tokens spent on thinking in [0, 1].
    public var thinkingShare: Double {
        guard outputTokens > 0, thinkingTokens > 0 else { return 0 }
        return min(1.0, Double(thinkingTokens) / Double(outputTokens))
    }

    public var isPriced: Bool {
        estimatedCostUSD != nil
    }
}

public struct DailyUsagePoint: Sendable, Equatable, Identifiable {
    public var id: String { dayKey }
    public let dayKey: String
    public let date: Date
    public let uncachedInputTokens: Int
    public let cacheReadTokens: Int
    public let outputTokens: Int
    public let estimatedCostUSD: Double

    public init(
        dayKey: String,
        date: Date,
        uncachedInputTokens: Int,
        cacheReadTokens: Int,
        outputTokens: Int,
        estimatedCostUSD: Double
    ) {
        self.dayKey = dayKey
        self.date = date
        self.uncachedInputTokens = uncachedInputTokens
        self.cacheReadTokens = cacheReadTokens
        self.outputTokens = outputTokens
        self.estimatedCostUSD = estimatedCostUSD
    }

    public var totalTokens: Int {
        uncachedInputTokens + cacheReadTokens + outputTokens
    }
}

public struct BillingPeriodInfo: Sendable, Equatable {
    public let start: Date
    public let end: Date
    public let currentDay: Int
    public let totalDays: Int
    public let remainingDays: Int
    public let elapsedDaysExact: Double

    public init(
        start: Date,
        end: Date,
        currentDay: Int,
        totalDays: Int,
        remainingDays: Int,
        elapsedDaysExact: Double? = nil
    ) {
        self.start = start
        self.end = end
        self.currentDay = currentDay
        self.totalDays = totalDays
        self.remainingDays = remainingDays
        if let exact = elapsedDaysExact, exact.isFinite {
            self.elapsedDaysExact = min(Double(max(1, totalDays)), max(0.0, exact))
        } else {
            self.elapsedDaysExact = Double(currentDay)
        }
    }
}

public struct SpendProjection: Sendable, Equatable {
    public let costUSD: Double
    public let tokens: Int
    public let remainingCostUSD: Double
    public let isRunRate: Bool

    public init(costUSD: Double, tokens: Int, remainingCostUSD: Double, isRunRate: Bool) {
        self.costUSD = costUSD
        self.tokens = tokens
        self.remainingCostUSD = remainingCostUSD
        self.isRunRate = isRunRate
    }
}

public struct OutputSpeedSample: Sendable, Equatable, Identifiable {
    public let id: Int
    public let timestamp: Date
    public let tokensPerSec: Double
    public let outputTokens: Int
    public let modelDisplayName: String
    public let ttftMs: Int?
    public let isExact: Bool

    public init(
        id: Int,
        timestamp: Date,
        tokensPerSec: Double,
        outputTokens: Int,
        modelDisplayName: String,
        ttftMs: Int? = nil,
        isExact: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.tokensPerSec = tokensPerSec
        self.outputTokens = outputTokens
        self.modelDisplayName = modelDisplayName
        self.ttftMs = ttftMs
        self.isExact = isExact
    }
}

public struct OutputSpeedSnapshot: Sendable, Equatable {
    public let recent5mTokPerSec: Double?
    public let recent1hTokPerSec: Double?
    public let recent1hReplyCount: Int
    public let latestModelName: String?
    public let sparkline: [Double]
    public let samples: [OutputSpeedSample]
    public let isRecentlyActive: Bool
    public let lastResponseAgeSeconds: TimeInterval?
    /// True when computed from exact streaming durations (`streamingMs`) meeting the sample threshold.
    public let isExact: Bool
    /// Mean time-to-first-token (ms) across exact 1-hour streaming samples, if available.
    public let averageTtftMs: Double?
    /// Number of exact streaming samples in the 1-hour window.
    public let exactSampleCount: Int

    public init(
        recent5mTokPerSec: Double? = nil,
        recent1hTokPerSec: Double? = nil,
        recent1hReplyCount: Int = 0,
        latestModelName: String? = nil,
        sparkline: [Double] = [],
        samples: [OutputSpeedSample] = [],
        isRecentlyActive: Bool = false,
        lastResponseAgeSeconds: TimeInterval? = nil,
        isExact: Bool = false,
        averageTtftMs: Double? = nil,
        exactSampleCount: Int = 0
    ) {
        self.recent5mTokPerSec = recent5mTokPerSec
        self.recent1hTokPerSec = recent1hTokPerSec
        self.recent1hReplyCount = recent1hReplyCount
        self.latestModelName = latestModelName
        self.sparkline = sparkline
        self.samples = samples
        self.isRecentlyActive = isRecentlyActive
        self.lastResponseAgeSeconds = lastResponseAgeSeconds
        self.isExact = isExact
        self.averageTtftMs = averageTtftMs
        self.exactSampleCount = exactSampleCount
    }

    public var displayTokPerSec: Double? {
        recent5mTokPerSec ?? recent1hTokPerSec
    }
}

public struct LocalUsageReport: Sendable, Equatable {
    public let today: UsageWindowSummary
    public let fiveHour: UsageWindowSummary
    public let week: UsageWindowSummary
    public let month: UsageWindowSummary
    public let allTime: UsageWindowSummary
    public let earliestRecordDate: Date?
    public let weekPeriod: BillingPeriodInfo?
    public let monthPeriod: BillingPeriodInfo?
    public let outputSpeed: OutputSpeedSnapshot
    public let byModel: [ModelUsageSummary]
    public let todayByModel: [ModelUsageSummary]
    public let monthByModel: [ModelUsageSummary]
    public let dailyTrend: [DailyUsagePoint]
    public let conversationCount: Int
    public let updatedAt: Date
    public let trailing7dCostUSD: Double
    public let trailing7dTokens: Int
    public let routingSummary: DashboardRoutingSummary?
    public let sessionRoutingHealth: [String: SessionRoutingHealth]
    public let hardRoutingAlertCandidates: [RoutingAnomalyDetector.RoutingAlertCandidate]

    public init(
        today: UsageWindowSummary = .init(),
        fiveHour: UsageWindowSummary = .init(),
        week: UsageWindowSummary = .init(),
        month: UsageWindowSummary = .init(),
        allTime: UsageWindowSummary = .init(),
        earliestRecordDate: Date? = nil,
        weekPeriod: BillingPeriodInfo? = nil,
        monthPeriod: BillingPeriodInfo? = nil,
        outputSpeed: OutputSpeedSnapshot = .init(),
        byModel: [ModelUsageSummary] = [],
        todayByModel: [ModelUsageSummary] = [],
        monthByModel: [ModelUsageSummary] = [],
        dailyTrend: [DailyUsagePoint] = [],
        conversationCount: Int = 0,
        updatedAt: Date = Date(),
        trailing7dCostUSD: Double = 0,
        trailing7dTokens: Int = 0,
        routingSummary: DashboardRoutingSummary? = nil,
        sessionRoutingHealth: [String: SessionRoutingHealth] = [:],
        hardRoutingAlertCandidates: [RoutingAnomalyDetector.RoutingAlertCandidate] = []
    ) {
        self.today = today
        self.fiveHour = fiveHour
        self.week = week
        self.month = month
        self.allTime = allTime
        self.earliestRecordDate = earliestRecordDate
        self.weekPeriod = weekPeriod
        self.monthPeriod = monthPeriod
        self.outputSpeed = outputSpeed
        self.byModel = byModel
        self.todayByModel = todayByModel
        self.monthByModel = monthByModel
        self.dailyTrend = dailyTrend
        self.conversationCount = conversationCount
        self.updatedAt = updatedAt
        self.trailing7dCostUSD = trailing7dCostUSD
        self.trailing7dTokens = trailing7dTokens
        self.routingSummary = routingSummary
        self.sessionRoutingHealth = sessionRoutingHealth
        self.hardRoutingAlertCandidates = hardRoutingAlertCandidates
    }
}

// MARK: - Official StatusLine Snapshot

public struct StatusLineModelInfo: Sendable, Equatable, Codable {
    public let id: String?
    public let displayName: String?
    public let effort: String?

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case effort
    }

    public init(id: String? = nil, displayName: String? = nil, effort: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.effort = effort
    }
}

public struct StatusLineCurrentUsage: Sendable, Equatable, Codable {
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let cacheCreationInputTokens: Int?
    public let cacheReadInputTokens: Int?

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
    }

    public init(
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        cacheCreationInputTokens: Int? = nil,
        cacheReadInputTokens: Int? = nil
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
    }
}

public struct StatusLineContextWindow: Sendable, Equatable, Codable {
    public let totalInputTokens: Int?
    public let totalOutputTokens: Int?
    public let contextWindowSize: Int?
    public let usedPercentage: Double?
    public let remainingPercentage: Double?
    public let currentUsage: StatusLineCurrentUsage?

    enum CodingKeys: String, CodingKey {
        case totalInputTokens = "total_input_tokens"
        case totalOutputTokens = "total_output_tokens"
        case contextWindowSize = "context_window_size"
        case usedPercentage = "used_percentage"
        case remainingPercentage = "remaining_percentage"
        case currentUsage = "current_usage"
    }

    public init(
        totalInputTokens: Int? = nil,
        totalOutputTokens: Int? = nil,
        contextWindowSize: Int? = nil,
        usedPercentage: Double? = nil,
        remainingPercentage: Double? = nil,
        currentUsage: StatusLineCurrentUsage? = nil
    ) {
        self.totalInputTokens = totalInputTokens
        self.totalOutputTokens = totalOutputTokens
        self.contextWindowSize = contextWindowSize
        self.usedPercentage = usedPercentage
        self.remainingPercentage = remainingPercentage
        self.currentUsage = currentUsage
    }
}

public struct StatusLineQuotaBucket: Sendable, Equatable, Codable {
    public let remainingFraction: Double?
    public let remainingAmount: Double?
    public let resetTime: String?
    public let resetInSeconds: Int?
    public let disabled: Bool?

    enum CodingKeys: String, CodingKey {
        case remainingFraction = "remaining_fraction"
        case remainingAmount = "remaining_amount"
        case resetTime = "reset_time"
        case resetInSeconds = "reset_in_seconds"
        case disabled
    }

    public init(
        remainingFraction: Double? = nil,
        remainingAmount: Double? = nil,
        resetTime: String? = nil,
        resetInSeconds: Int? = nil,
        disabled: Bool? = nil
    ) {
        self.remainingFraction = remainingFraction
        self.remainingAmount = remainingAmount
        self.resetTime = resetTime
        self.resetInSeconds = resetInSeconds
        self.disabled = disabled
    }
}

public struct StatusLineCostInfo: Sendable, Equatable, Codable {
    public let totalUSD: Double?
    public let subagentUSD: Double?
    public let estimated: Bool?

    enum CodingKeys: String, CodingKey {
        case totalUSD = "total_usd"
        case subagentUSD = "subagent_usd"
        case estimated
    }

    public init(totalUSD: Double? = nil, subagentUSD: Double? = nil, estimated: Bool? = nil) {
        self.totalUSD = totalUSD
        self.subagentUSD = subagentUSD
        self.estimated = estimated
    }
}

public struct StatusLineSnapshot: Sendable, Equatable, Codable {
    public let conversationId: String?
    public let conversationTitle: String?
    public let model: StatusLineModelInfo?
    public let version: String?
    public let contextWindow: StatusLineContextWindow?
    public let quota: [String: StatusLineQuotaBucket]?
    public let agentState: String?
    public let planTier: String?
    public let email: String?
    public let cost: StatusLineCostInfo?
    /// Timestamp written by our bridge wrapper (or file mtime fallback).
    public let capturedAt: Date?

    enum CodingKeys: String, CodingKey {
        case conversationId = "conversation_id"
        case conversationTitle = "conversation_title"
        case model
        case version
        case contextWindow = "context_window"
        case quota
        case agentState = "agent_state"
        case planTier = "plan_tier"
        case email
        case cost
        case capturedAt = "_captured_at"
    }

    public init(
        conversationId: String? = nil,
        conversationTitle: String? = nil,
        model: StatusLineModelInfo? = nil,
        version: String? = nil,
        contextWindow: StatusLineContextWindow? = nil,
        quota: [String: StatusLineQuotaBucket]? = nil,
        agentState: String? = nil,
        planTier: String? = nil,
        email: String? = nil,
        cost: StatusLineCostInfo? = nil,
        capturedAt: Date? = nil
    ) {
        self.conversationId = conversationId
        self.conversationTitle = conversationTitle
        self.model = model
        self.version = version
        self.contextWindow = contextWindow
        self.quota = quota
        self.agentState = agentState
        self.planTier = planTier
        self.email = email
        self.cost = cost
        self.capturedAt = capturedAt
    }
}

// MARK: - Evaluated Official Quota

public enum QuotaWindowKind: String, Sendable, Equatable {
    case fiveHour
    case weekly
    case other

    public var durationSeconds: TimeInterval? {
        switch self {
        case .fiveHour: return 5 * 3600
        case .weekly: return 7 * 24 * 3600
        case .other: return nil
        }
    }
}

public struct QuotaBucketEvaluation: Sendable, Equatable, Identifiable {
    public var id: String { bucketId }
    public let bucketId: String
    public let displayName: String
    public let windowKind: QuotaWindowKind
    /// Used fraction in [0, 1]. Automatically drops to 0 when reset time has elapsed.
    public let usedFraction: Double
    /// Remaining fraction in [0, 1].
    public let remainingFraction: Double
    /// Safe pace line in [0, 1], if window duration and reset time are known.
    public let safeLineFraction: Double?
    /// True during the initial settling phase of a 5-hour window (first 10% / 30 min),
    /// where low safe lines should not trigger over-pace warnings.
    public let isPaceSettling: Bool
    public let resetTime: Date?
    public let remainingSecondsUntilReset: TimeInterval?
    public let isResetElapsed: Bool
    public let isDisabled: Bool

    public init(
        bucketId: String,
        displayName: String,
        windowKind: QuotaWindowKind,
        usedFraction: Double,
        remainingFraction: Double,
        safeLineFraction: Double?,
        isPaceSettling: Bool = false,
        resetTime: Date?,
        remainingSecondsUntilReset: TimeInterval?,
        isResetElapsed: Bool,
        isDisabled: Bool
    ) {
        self.bucketId = bucketId
        self.displayName = displayName
        self.windowKind = windowKind
        self.usedFraction = usedFraction
        self.remainingFraction = remainingFraction
        self.safeLineFraction = safeLineFraction
        self.isPaceSettling = isPaceSettling
        self.resetTime = resetTime
        self.remainingSecondsUntilReset = remainingSecondsUntilReset
        self.isResetElapsed = isResetElapsed
        self.isDisabled = isDisabled
    }

    /// Rounded down integer percentage (matching Claude Usage Monitor / official rounding).
    public var usedPercentageInt: Int {
        guard usedFraction.isFinite else { return 0 }
        return Int(floor(max(0.0, min(1.0, usedFraction)) * 100.0 + 1e-9))
    }

    public var remainingPercentageInt: Int {
        max(0, 100 - usedPercentageInt)
    }

    public var safeLinePercentageInt: Int? {
        guard let safe = safeLineFraction, safe.isFinite else { return nil }
        return Int(floor(max(0.0, min(1.0, safe)) * 100.0 + 1e-9))
    }

    public var isOverPace: Bool {
        guard !isPaceSettling, let safePct = safeLinePercentageInt, !isResetElapsed else { return false }
        return usedPercentageInt > safePct
    }
}

public struct OfficialQuotaReport: Sendable, Equatable {
    public let buckets: [QuotaBucketEvaluation]
    public let primaryFiveHour: QuotaBucketEvaluation?
    public let primaryWeekly: QuotaBucketEvaluation?
    public let snapshotCapturedAt: Date?
    public let isStale: Bool
    public let staleAgeSeconds: TimeInterval?
    public let activeModelName: String?
    public let contextWindow: StatusLineContextWindow?
    public let conversationTitle: String?
    public let agentState: String?
    public let planTier: String?
    public let email: String?
    public let sessionCostUSD: Double?

    public init(
        buckets: [QuotaBucketEvaluation] = [],
        primaryFiveHour: QuotaBucketEvaluation? = nil,
        primaryWeekly: QuotaBucketEvaluation? = nil,
        snapshotCapturedAt: Date? = nil,
        isStale: Bool = true,
        staleAgeSeconds: TimeInterval? = nil,
        activeModelName: String? = nil,
        contextWindow: StatusLineContextWindow? = nil,
        conversationTitle: String? = nil,
        agentState: String? = nil,
        planTier: String? = nil,
        email: String? = nil,
        sessionCostUSD: Double? = nil
    ) {
        self.buckets = buckets
        self.primaryFiveHour = primaryFiveHour
        self.primaryWeekly = primaryWeekly
        self.snapshotCapturedAt = snapshotCapturedAt
        self.isStale = isStale
        self.staleAgeSeconds = staleAgeSeconds
        self.activeModelName = activeModelName
        self.contextWindow = contextWindow
        self.conversationTitle = conversationTitle
        self.agentState = agentState
        self.planTier = planTier
        self.email = email
        self.sessionCostUSD = sessionCostUSD
    }

    public var hasSnapshot: Bool {
        snapshotCapturedAt != nil
    }
}
