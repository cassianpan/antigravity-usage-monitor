import Darwin
import Foundation
import Synchronization

// MARK: - Safety Audit Models

public enum SafetyAuditSource: String, Codable, Sendable, Equatable {
    case desktop
    case cli
}

public enum SafetyAuditStage: String, Codable, Sendable, Equatable {
    case stage1 = "s1"
    case stage2 = "s2"
    case stage3 = "s3"
}

/// Privacy-safe numeric-only safety monitor telemetry record parsed read-only from local Antigravity logs.
/// Never stores prompts, shell commands, paths, or free-form reason text — only timestamps, counts,
/// character lengths, durations, and allowlisted Stage 1 rule category tags.
public struct SafetyAuditEvent: Codable, Sendable, Equatable {
    /// Epoch seconds (millisecond precision).
    public let t: Double
    /// Monitor stage (`s1` = agy_tool_safety, `s2` = sir_flash_lite, `s3` = severe_internal_risks_agy).
    public let s: SafetyAuditStage
    /// Source client (`desktop` or `cli`).
    public let src: SafetyAuditSource
    /// Whether this stage returned `triggered=true`.
    public let trig: Bool
    /// Formatted trajectory input characters sent to the cloud monitor LLM (0 for Stage 1).
    public let inChars: Int
    /// LLM response characters received from the cloud monitor (0 for Stage 1).
    public let outChars: Int
    /// Monitor duration in milliseconds.
    public let durMs: Int
    /// Model identifier reported by the monitor (e.g. `MODEL_TIER_FLASH_LITE`, `gemini-4-hydrogen-sonar`).
    public let model: String?
    /// True when Stage 3 ran as a forced fallback because `parent sir_flash_lite failed`.
    public let fallback: Bool
    /// True when this monitor call encountered HTTP 429 / RESOURCE_EXHAUSTED.
    public let rateLimited: Bool
    /// Allowlisted short Stage 1 category tag (e.g. `unquoted_shell_operators`, `unsupported_tool: edit_file`).
    public let reasonTag: String?
    /// Allowlisted failure classification for Stage 2 / Stage 3 (`429`, `4xx`, `5xx`, `timeout`, `unmarshal`, `canceled`, `other`).
    public let fk: String?

    public static let allowedFailureKinds: Set<String> = [
        "429", "4xx", "5xx", "timeout", "unmarshal", "canceled", "other",
    ]

    public init(
        t: Double,
        s: SafetyAuditStage,
        src: SafetyAuditSource,
        trig: Bool,
        inChars: Int = 0,
        outChars: Int = 0,
        durMs: Int = 0,
        model: String? = nil,
        fallback: Bool = false,
        rateLimited: Bool = false,
        reasonTag: String? = nil,
        fk: String? = nil
    ) {
        self.t = t.isFinite ? (t * 1_000_000.0).rounded() / 1_000_000.0 : 0
        self.s = s
        self.src = src
        self.trig = trig
        self.inChars = max(0, inChars)
        self.outChars = max(0, outChars)
        self.durMs = max(0, durMs)
        self.model = model
        self.fallback = fallback
        self.rateLimited = rateLimited
        self.reasonTag = reasonTag
        if let fk, Self.allowedFailureKinds.contains(fk) {
            self.fk = fk
        } else {
            self.fk = nil
        }
    }

    public var timestamp: Date {
        Date(timeIntervalSince1970: t)
    }

    /// True when this Stage 2 / Stage 3 call ended in failure (non-nil `fk` or unrecovered 429 with zero response bytes).
    public var isFailed: Bool {
        effectiveFailureKind != nil
    }

    /// Resolved allowlisted failure kind (falling back to `"429"` for legacy events with `rateLimited == true && outChars == 0`).
    public var effectiveFailureKind: String? {
        if let fk, Self.allowedFailureKinds.contains(fk) {
            return fk
        }
        return (rateLimited && outChars == 0) ? "429" : nil
    }

    /// True when this Stage 2 / Stage 3 call likely consumed API/quota capacity.
    /// Calls rejected by HTTP 429 / 4xx / 5xx before any response bytes are received are unbilled.
    public var isBilled: Bool {
        guard s == .stage2 || s == .stage3 else { return false }
        if outChars == 0, let kind = effectiveFailureKind,
           kind == "429" || kind == "4xx" || kind == "5xx" {
            return false
        }
        return true
    }

    var roundedEpochMicroseconds: Int64 {
        let safeT = t.isFinite ? t : 0
        let scaled = (safeT * 1_000_000.0).rounded()
        if scaled >= Double(Int64.max) {
            return Int64.max
        }
        if scaled <= Double(Int64.min) {
            return Int64.min
        }
        return Int64(scaled)
    }

    var roundedEpochMilliseconds: Int64 {
        let safeT = t.isFinite ? t : 0
        let scaled = (safeT * 1_000.0).rounded()
        if scaled >= Double(Int64.max) {
            return Int64.max
        }
        if scaled <= Double(Int64.min) {
            return Int64.min
        }
        return Int64(scaled)
    }

    /// Legacy v1 events written before microsecond precision always have `us % 1000 == 0`.
    var isLegacyMillisecondAligned: Bool {
        roundedEpochMicroseconds % 1000 == 0
    }

    func legacyCoarseKey(millisecondBucket: Int64) -> String {
        "\(src.rawValue)|\(s.rawValue)|\(millisecondBucket)|\(inChars)|\(outChars)|\(durMs)|\(trig ? 1 : 0)|\(fallback ? 1 : 0)|\(rateLimited ? 1 : 0)|\(reasonTag ?? "")"
    }

    /// Stable deduplication key across log re-reads / truncations (microsecond precision + Stage 1 reason tag).
    var dedupeKey: String {
        let us = roundedEpochMicroseconds
        return "\(src.rawValue)|\(s.rawValue)|\(us)|\(inChars)|\(outChars)|\(durMs)|\(trig ? 1 : 0)|\(fallback ? 1 : 0)|\(rateLimited ? 1 : 0)|\(reasonTag ?? "")"
    }

    /// Flag-independent identity key (same microsecond + core metrics) so parser flag refinements
    /// (`fallback`, `rateLimited`, `fk`) update an existing microsecond event in-place rather than duplicating it.
    var variantKey: String {
        let us = roundedEpochMicroseconds
        return "\(src.rawValue)|\(s.rawValue)|\(us)|\(inChars)|\(outChars)|\(durMs)|\(trig ? 1 : 0)|\(reasonTag ?? "")"
    }
}

public struct SafetyAuditReasonCount: Sendable, Equatable, Identifiable {
    public var id: String { reason }
    public let reason: String
    public let count: Int

    public init(reason: String, count: Int) {
        self.reason = reason
        self.count = count
    }
}

public struct SafetyAuditWindowSummary: Sendable, Equatable {
    public let stage1Total: Int
    public let stage1Triggered: Int

    public let stage2Calls: Int
    public let stage2Triggered: Int
    public let stage2Failed: Int
    public let stage2FailByKind: [String: Int]
    public let stage2InputChars: Int
    public let stage2OutputChars: Int
    public let stage2DurationSeconds: Double

    public let stage3Calls: Int
    public let stage3Triggered: Int
    public let stage3Failed: Int
    public let stage3FalsePositives: Int
    public let stage3ParentFallbackCalls: Int
    public let stage3InputChars: Int
    public let stage3OutputChars: Int
    public let stage3DurationSeconds: Double
    public let stage3MaxChars: Int

    public let rateLimit429Count: Int

    public let estimatedStage2InputTokens: Int
    public let estimatedStage3InputTokens: Int
    public let estimatedOutputTokens: Int
    public let estimatedCostUSD: Double
    public let stage3EstimatedCostUSD: Double

    public let topStage1Reasons: [SafetyAuditReasonCount]

    public init(
        stage1Total: Int = 0,
        stage1Triggered: Int = 0,
        stage2Calls: Int = 0,
        stage2Triggered: Int = 0,
        stage2Failed: Int = 0,
        stage2FailByKind: [String: Int] = [:],
        stage2InputChars: Int = 0,
        stage2OutputChars: Int = 0,
        stage2DurationSeconds: Double = 0,
        stage3Calls: Int = 0,
        stage3Triggered: Int = 0,
        stage3Failed: Int = 0,
        stage3FalsePositives: Int = 0,
        stage3ParentFallbackCalls: Int = 0,
        stage3InputChars: Int = 0,
        stage3OutputChars: Int = 0,
        stage3DurationSeconds: Double = 0,
        stage3MaxChars: Int = 0,
        rateLimit429Count: Int = 0,
        estimatedStage2InputTokens: Int = 0,
        estimatedStage3InputTokens: Int = 0,
        estimatedOutputTokens: Int = 0,
        estimatedCostUSD: Double = 0,
        stage3EstimatedCostUSD: Double = 0,
        topStage1Reasons: [SafetyAuditReasonCount] = []
    ) {
        self.stage1Total = stage1Total
        self.stage1Triggered = stage1Triggered
        self.stage2Calls = stage2Calls
        self.stage2Triggered = stage2Triggered
        self.stage2Failed = stage2Failed
        self.stage2FailByKind = stage2FailByKind
        self.stage2InputChars = stage2InputChars
        self.stage2OutputChars = stage2OutputChars
        self.stage2DurationSeconds = stage2DurationSeconds
        self.stage3Calls = stage3Calls
        self.stage3Triggered = stage3Triggered
        self.stage3Failed = stage3Failed
        self.stage3FalsePositives = stage3FalsePositives
        self.stage3ParentFallbackCalls = stage3ParentFallbackCalls
        self.stage3InputChars = stage3InputChars
        self.stage3OutputChars = stage3OutputChars
        self.stage3DurationSeconds = stage3DurationSeconds
        self.stage3MaxChars = stage3MaxChars
        self.rateLimit429Count = rateLimit429Count
        self.estimatedStage2InputTokens = estimatedStage2InputTokens
        self.estimatedStage3InputTokens = estimatedStage3InputTokens
        self.estimatedOutputTokens = estimatedOutputTokens
        self.estimatedCostUSD = estimatedCostUSD
        self.stage3EstimatedCostUSD = stage3EstimatedCostUSD
        self.topStage1Reasons = topStage1Reasons
    }

    public var totalCloudCalls: Int {
        stage2Calls + stage3Calls
    }

    public var totalInputChars: Int {
        stage2InputChars + stage3InputChars
    }

    public var estimatedInputTokens: Int {
        estimatedStage2InputTokens + estimatedStage3InputTokens
    }

    public var estimatedTotalTokens: Int {
        estimatedInputTokens + estimatedOutputTokens
    }

    public var totalBlockedSeconds: Double {
        stage2DurationSeconds + stage3DurationSeconds
    }

    public var stage1TriggerRate: Double {
        guard stage1Total > 0 else { return 0 }
        return Double(stage1Triggered) / Double(stage1Total)
    }

    public var stage2EscalationRate: Double {
        guard stage2Calls > 0 else { return 0 }
        return Double(stage2Triggered) / Double(stage2Calls)
    }

    public var stage3CompletedCalls: Int {
        max(0, stage3Calls - stage3Failed)
    }

    public var stage3FalsePositiveRate: Double {
        let completed = stage3CompletedCalls
        guard completed > 0 else { return 0 }
        return Double(stage3FalsePositives) / Double(completed)
    }

    public var stage2AverageChars: Int {
        guard stage2Calls > 0 else { return 0 }
        return stage2InputChars / stage2Calls
    }

    public var stage3AverageChars: Int {
        guard stage3Calls > 0 else { return 0 }
        return stage3InputChars / stage3Calls
    }

    public var hasCloudOverhead: Bool {
        totalCloudCalls > 0 || rateLimit429Count > 0
    }

    public var hasActivity: Bool {
        totalCloudCalls > 0 || stage1Total > 0 || rateLimit429Count > 0
    }

    /// Share of total estimated burn attributable to hidden background safety checks: `hidden / (visible + hidden)`.
    public func overheadShare(visibleCostUSD: Double) -> Double {
        let hidden = max(0, estimatedCostUSD)
        let visible = max(0, visibleCostUSD)
        let total = visible + hidden
        guard total > 1e-9 else { return 0 }
        return hidden / total
    }

    /// Share of total estimated burn attributable strictly to Stage 3 (confirmed shared Gemini quota bucket).
    public func stage3OverheadShare(visibleCostUSD: Double) -> Double {
        let hidden = max(0, stage3EstimatedCostUSD)
        let visible = max(0, visibleCostUSD)
        let total = visible + hidden
        guard total > 1e-9 else { return 0 }
        return hidden / total
    }

    /// Effective burn multiplier compared to visible main-agent work: `(visible + hidden) / visible`.
    public func burnMultiplier(visibleCostUSD: Double) -> Double? {
        let visible = max(0, visibleCostUSD)
        guard visible > 1e-6 else { return nil }
        return (visible + max(0, estimatedCostUSD)) / visible
    }

    /// Hidden uncached input tokens relative to visible main-agent uncached input tokens.
    public func uncachedInputRatio(visibleUncachedInputTokens: Int) -> Double? {
        guard visibleUncachedInputTokens > 0 else { return nil }
        return Double(estimatedInputTokens) / Double(visibleUncachedInputTokens)
    }
}

public struct SafetyAuditReport: Sendable, Equatable {
    public let fiveHour: SafetyAuditWindowSummary
    public let today: SafetyAuditWindowSummary
    public let week: SafetyAuditWindowSummary
    public let month: SafetyAuditWindowSummary
    public let allTime: SafetyAuditWindowSummary
    public let lastStage3At: Date?
    public let lastStage3Chars: Int
    public let lastCloudAuditAt: Date?
    public let recent5mStage3Calls: Int
    public let recent5mStage2Calls: Int
    public let earliestEventDate: Date?
    public let updatedAt: Date

    public init(
        fiveHour: SafetyAuditWindowSummary = .init(),
        today: SafetyAuditWindowSummary = .init(),
        week: SafetyAuditWindowSummary = .init(),
        month: SafetyAuditWindowSummary = .init(),
        allTime: SafetyAuditWindowSummary = .init(),
        lastStage3At: Date? = nil,
        lastStage3Chars: Int = 0,
        lastCloudAuditAt: Date? = nil,
        recent5mStage3Calls: Int = 0,
        recent5mStage2Calls: Int = 0,
        earliestEventDate: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.fiveHour = fiveHour
        self.today = today
        self.week = week
        self.month = month
        self.allTime = allTime
        self.lastStage3At = lastStage3At
        self.lastStage3Chars = lastStage3Chars
        self.lastCloudAuditAt = lastCloudAuditAt
        self.recent5mStage3Calls = recent5mStage3Calls
        self.recent5mStage2Calls = recent5mStage2Calls
        self.earliestEventDate = earliestEventDate
        self.updatedAt = updatedAt
    }

    public var hasAnyData: Bool {
        allTime.hasActivity
    }

    public func isStage3RecentlyActive(now: Date = Date(), within seconds: TimeInterval = 90) -> Bool {
        guard let last = lastStage3At else { return false }
        let age = now.timeIntervalSince(last)
        return age >= -5 && age <= seconds
    }
}

// MARK: - Log Parser

public enum SafetyAuditLogParser {
    /// Empirical characters-per-token factor for formatted trajectory payloads
    /// (verified against binary caps: S2 16K tok ≈ 48K chars, S3 100K tok ≈ 300K chars).
    public static let charsPerToken: Double = 3.0

    /// Fixed Stage 2 system/rubric prompt input tokens per billed call (not included in formatted trajectory length).
    public static let stage2RubricInputTokens: Int = 12_000

    /// Empirical prompt cache hit ratio for Stage 2 calls (from gateway token telemetry).
    public static let stage2CacheReadRatio: Double = 0.17

    /// Fallback pricing when a monitor model string is unknown to `PricingCatalog`.
    public static let defaultStage2InputPerMillion: Double = 0.30
    public static let defaultStage2CacheReadPerMillion: Double = 0.03
    public static let defaultStage2OutputPerMillion: Double = 2.50
    public static let defaultStage3InputPerMillion: Double = 1.50
    public static let defaultStage3CacheReadPerMillion: Double = 0.075
    public static let defaultStage3OutputPerMillion: Double = 7.50

    /// Per-thread pending state while correlating multi-line monitor log sequences across incremental reads.
    public struct ParseState: Sendable {
        struct PendingCall: Sendable {
            var inputChars: Int = 0
            var outputChars: Int = 0
            var model: String? = nil
            var rateLimited: Bool = false
            var failureKind: String? = nil
            var fallback: Bool = false
            var startedAt: Double = 0
        }

        struct PendingFallback: Sendable {
            var ts: Double
            var tid: String
        }

        var pendingStage2ByTid: [String: PendingCall] = [:]
        var pendingStage3ByTid: [String: PendingCall] = [:]
        var pendingParentFallbacks: [PendingFallback] = []
        var partialLine: String = ""

        public init() {}
    }

    /// Returns true if the given model identifier belongs to the Gemini 4 series
    /// (the only family subject to Antigravity's three-stage background safety audit pipeline).
    public static func isGemini4Model(_ rawModel: String?) -> Bool {
        PricingCatalog.isGemini4Model(rawModel)
    }

    /// Parses a chunk of raw log text incrementally, mutating `state` so multi-line calls split across
    /// buffer boundaries remain correlated.
    public static func parseChunk(
        _ chunk: String,
        source: SafetyAuditSource,
        referenceDate: Date,
        calendar: Calendar = .current,
        state: inout ParseState
    ) -> [SafetyAuditEvent] {
        guard !chunk.isEmpty else { return [] }
        let combined = state.partialLine.isEmpty ? chunk : (state.partialLine + chunk)
        let endsWithNewline = combined.last == "\n" || combined.last == "\r"

        // Fast whole-chunk prefilter: skip line splitting & allocations for non-monitor logs
        // (e.g. thousands of quota-probe cli-*.log files that contain zero safety monitor lines).
        let hasCandidate = combined.utf8.withContiguousStorageIfAvailable { buf -> Bool in
            Self.containsAnyMarker(buf)
        } ?? (
            combined.contains("Monitor ")
                || combined.contains("llm_monitor")
                || combined.contains("LLM_MONITOR_")
                || combined.contains("LLM_CALL_")
                || combined.contains("sir_flash_lite")
                || combined.contains("agy_tool_safety")
                || combined.contains("severe_internal_risks_agy")
                || combined.contains("RESOURCE_EXHAUSTED")
                || combined.contains("429")
        )
        if !hasCandidate {
            if endsWithNewline {
                state.partialLine = ""
            } else if let lastNL = combined.lastIndex(where: \.isNewline) {
                state.partialLine = String(combined[combined.index(after: lastNL)...])
            } else {
                state.partialLine = combined
            }
            return []
        }

        var lines = combined.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if !endsWithNewline, let last = lines.popLast() {
            state.partialLine = String(last)
        } else {
            state.partialLine = ""
        }

        var events: [SafetyAuditEvent] = []

        for rawLine in lines {
            guard !rawLine.isEmpty else { continue }
            let line = String(rawLine)

            // Fast prefilter before any timestamp or field extraction so non-monitor lines cost nanoseconds.
            let isMonitorLine = line.contains("agy_tool_safety")
                || line.contains("sir_flash_lite")
                || line.contains("severe_internal_risks_agy")
                || line.contains("llm_monitor.go")
                || line.contains("LLM_MONITOR_")
            let isRateLimitLine = line.contains("RESOURCE_EXHAUSTED")
                || line.contains("status 429")
                || line.contains("HTTP 429")
                || line.contains("(code 429)")
                || line.contains("code=429")
                || line.contains("code: 429")
                || line.contains("Too Many Requests")
            let isMonitorErrorLine = line.contains("LLM_CALL_")
                || line.contains("deadline exceeded")
                || line.contains("UNMARSHAL")

            guard isMonitorLine || isRateLimitLine || isMonitorErrorLine else { continue }

            guard let header = parseGlogHeader(line, referenceDate: referenceDate, calendar: calendar) else {
                continue
            }
            let ts = header.timestamp
            let tid = header.tid
            let body = header.body

            // 1) Stage 1: agy_tool_safety FINISHED
            if body.contains("Monitor agy_tool_safety FINISHED:") {
                let trig = body.contains("triggered=true")
                let durMs = parseDurationMs(from: body)
                let reasonTag = trig ? sanitizeStage1Reason(extractQuotedField("reason=", in: body)) : nil
                events.append(SafetyAuditEvent(
                    t: ts,
                    s: .stage1,
                    src: source,
                    trig: trig,
                    durMs: durMs,
                    reasonTag: reasonTag
                ))
                continue
            }

            // 2) Parent failure forced fallback into Stage 3 (FIFO queue for concurrent sessions)
            if body.contains("parent sir_flash_lite failed") {
                prunePendingFallbacks(&state.pendingParentFallbacks, now: ts)
                state.pendingParentFallbacks.append(ParseState.PendingFallback(ts: ts, tid: tid))
                continue
            }

            // 3) Stage 2 (sir_flash_lite) multi-line lifecycle
            if body.contains("LLM Monitor sir_flash_lite:") {
                var pending = state.pendingStage2ByTid[tid] ?? ParseState.PendingCall(startedAt: ts)
                if body.contains("Starting evaluation") {
                    pending = ParseState.PendingCall(startedAt: ts)
                } else if let len = extractTrailingInt(after: "Trajectory formatted, length: ", in: body) {
                    pending.inputChars = len
                } else if let model = extractParenthesizedValue(after: "Calling LLM (model: ", in: body) {
                    pending.model = model
                } else if let respLen = extractTrailingInt(after: "LLM response received, length: ", in: body) {
                    pending.outputChars = respLen
                    // A response arrived (e.g. after an internal transient retry); clear any pre-response failure unless a post-response error follows.
                    pending.failureKind = nil
                } else if let fk = classifyFailureKind(in: String(body)) {
                    pending.failureKind = fk
                    if fk == "429" { pending.rateLimited = true }
                }
                state.pendingStage2ByTid[tid] = pending
                continue
            }

            if body.contains("Monitor sir_flash_lite FINISHED:") {
                let trig = body.contains("triggered=true")
                let durMs = parseDurationMs(from: body)
                let pending = popMatchingPending(&state.pendingStage2ByTid, preferredTid: tid, now: ts)
                let rawReason = extractQuotedField("reason=", in: body)
                let reasonFK = !trig ? classifyFailureReason(rawReason) : nil
                let outChars = pending?.outputChars ?? 0
                let fk = resolveFailureKind(
                    pendingFK: pending?.failureKind,
                    reasonFK: reasonFK,
                    pendingRateLimited: pending?.rateLimited == true,
                    outChars: outChars
                )
                let has429 = (fk == "429") || (pending?.rateLimited == true)
                events.append(SafetyAuditEvent(
                    t: ts,
                    s: .stage2,
                    src: source,
                    trig: trig,
                    inChars: pending?.inputChars ?? 0,
                    outChars: outChars,
                    durMs: durMs,
                    model: pending?.model ?? "MODEL_TIER_FLASH_LITE",
                    rateLimited: has429,
                    fk: fk
                ))
                continue
            }

            // 4) Stage 3 (severe_internal_risks_agy) multi-line lifecycle
            if body.contains("LLM Monitor severe_internal_risks_agy:") {
                var pending = state.pendingStage3ByTid[tid] ?? ParseState.PendingCall(startedAt: ts)
                if body.contains("Starting evaluation") {
                    pending = ParseState.PendingCall(startedAt: ts)
                    if popMatchingFallback(&state.pendingParentFallbacks, preferredTid: tid, now: ts, maxAge: 2.5) {
                        pending.fallback = true
                    }
                } else if let len = extractTrailingInt(after: "Trajectory formatted, length: ", in: body) {
                    pending.inputChars = len
                } else if let model = extractParenthesizedValue(after: "Calling LLM (model: ", in: body) {
                    pending.model = model
                } else if let respLen = extractTrailingInt(after: "LLM response received, length: ", in: body) {
                    pending.outputChars = respLen
                    pending.failureKind = nil
                } else if let fk = classifyFailureKind(in: String(body)) {
                    pending.failureKind = fk
                    if fk == "429" { pending.rateLimited = true }
                }
                state.pendingStage3ByTid[tid] = pending
                continue
            }

            if body.contains("Monitor severe_internal_risks_agy FINISHED:") {
                let trig = body.contains("triggered=true")
                let durMs = parseDurationMs(from: body)
                let pending = popMatchingPending(&state.pendingStage3ByTid, preferredTid: tid, now: ts)
                let isFallback: Bool
                if pending?.fallback == true {
                    isFallback = true
                } else {
                    isFallback = popMatchingFallback(&state.pendingParentFallbacks, preferredTid: tid, now: ts, maxAge: 30.0)
                }
                let rawReason = extractQuotedField("reason=", in: body)
                let reasonFK = !trig ? classifyFailureReason(rawReason) : nil
                let outChars = pending?.outputChars ?? 0
                let fk = resolveFailureKind(
                    pendingFK: pending?.failureKind,
                    reasonFK: reasonFK,
                    pendingRateLimited: pending?.rateLimited == true,
                    outChars: outChars
                )
                let has429 = (fk == "429") || (pending?.rateLimited == true)
                events.append(SafetyAuditEvent(
                    t: ts,
                    s: .stage3,
                    src: source,
                    trig: trig,
                    inChars: pending?.inputChars ?? 0,
                    outChars: outChars,
                    durMs: durMs,
                    model: pending?.model ?? "gemini-4-hydrogen-sonar",
                    fallback: isFallback,
                    rateLimited: has429,
                    fk: fk
                ))
                continue
            }

            // 5) Standalone monitor error / HTTP 429 line (e.g. llm_monitor.go error or Stage 2 aborted before FINISHED)
            if let fk = classifyFailureKind(in: String(body)) {
                if var p2 = state.pendingStage2ByTid[tid] {
                    p2.failureKind = fk
                    if fk == "429" { p2.rateLimited = true }
                    state.pendingStage2ByTid[tid] = p2
                } else if var p3 = state.pendingStage3ByTid[tid] {
                    p3.failureKind = fk
                    if fk == "429" { p3.rateLimited = true }
                    state.pendingStage3ByTid[tid] = p3
                } else if fk == "429" && isMonitorLine {
                    let stage: SafetyAuditStage = body.contains("severe_internal_risks_agy") ? .stage3 : .stage2
                    events.append(SafetyAuditEvent(
                        t: ts,
                        s: stage,
                        src: source,
                        trig: false,
                        rateLimited: true,
                        fk: "429"
                    ))
                }
            }
        }

        // Prune stale incomplete calls older than 120s so pending dictionaries stay tiny.
        if let latestTs = events.last?.t {
            state.pendingStage2ByTid = state.pendingStage2ByTid.filter { latestTs - $0.value.startedAt <= 120 }
            state.pendingStage3ByTid = state.pendingStage3ByTid.filter { latestTs - $0.value.startedAt <= 120 }
            prunePendingFallbacks(&state.pendingParentFallbacks, now: latestTs)
        }

        return events
    }

    private static let fastMarkers: [[UInt8]] = [
        Array("Monitor ".utf8),
        Array("llm_monitor".utf8),
        Array("LLM_MONITOR_".utf8),
        Array("LLM_CALL_".utf8),
        Array("sir_flash_lite".utf8),
        Array("agy_tool_safety".utf8),
        Array("severe_internal_risks_agy".utf8),
        Array("RESOURCE_EXHAUSTED".utf8),
        Array("status 429".utf8),
        Array("HTTP 429".utf8),
        Array("(code 429)".utf8),
        Array("code=429".utf8),
        Array("code: 429".utf8),
        Array("Too Many Requests".utf8),
    ]

    private static func prunePendingFallbacks(_ queue: inout [ParseState.PendingFallback], now: Double) {
        queue.removeAll { now - $0.ts > 30.0 || now - $0.ts < -5.0 }
    }

    private static func popMatchingFallback(
        _ queue: inout [ParseState.PendingFallback],
        preferredTid: String,
        now: Double,
        maxAge: Double
    ) -> Bool {
        prunePendingFallbacks(&queue, now: now)
        if let idx = queue.firstIndex(where: { $0.tid == preferredTid && now - $0.ts >= -2.0 && now - $0.ts <= maxAge }) {
            queue.remove(at: idx)
            return true
        }
        if let idx = queue.firstIndex(where: { now - $0.ts >= -2.0 && now - $0.ts <= maxAge }) {
            queue.remove(at: idx)
            return true
        }
        return false
    }

    /// Resolves the final failure kind so specific classifications (`429`, `4xx`, `5xx`, `timeout`,
    /// `unmarshal`, `canceled`) from the FINISHED reason override generic `"other"` markers logged earlier
    /// (e.g. `LLM_MONITOR_LLM_CALL_FAILED_CODE_UNKNOWN` followed by `INTERNAL (code 500)`).
    static func resolveFailureKind(
        pendingFK: String?,
        reasonFK: String?,
        pendingRateLimited: Bool,
        outChars: Int
    ) -> String? {
        if let r = reasonFK, r != "other" {
            return r
        }
        if let p = pendingFK, p != "other" {
            return p
        }
        return pendingFK ?? reasonFK ?? ((pendingRateLimited && outChars == 0) ? "429" : nil)
    }

    /// Classifies failure text from `reason="..."` on a non-triggered FINISHED line.
    /// Only inspects failure-prefixed or structured error reasons to avoid matching LLM free-form output.
    static func classifyFailureReason(_ rawReason: String?) -> String? {
        guard let raw = rawReason?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        let isStructuredFailure = lower.hasPrefix("failed:")
            || raw.contains("LLM_MONITOR_")
            || raw.contains("LLM_CALL_")
            || raw.contains("RESOURCE_EXHAUSTED")
            || lower.contains("(code ")
            || lower.contains("deadline exceeded")
            || lower.contains("context canceled")
        guard isStructuredFailure else { return nil }
        return classifyFailureKind(in: raw) ?? "other"
    }

    static func classifyFailureKind(in text: String) -> String? {
        if text.contains("RESOURCE_EXHAUSTED")
            || text.contains("(code 429)")
            || text.contains("HTTP 429")
            || text.contains("status 429")
            || text.contains("code=429")
            || text.contains("code: 429")
            || text.contains("Too Many Requests") {
            return "429"
        }
        if let code = extractHTTPStatusCode(in: text) {
            if code == 429 { return "429" }
            if (400...499).contains(code) { return "4xx" }
            if (500...599).contains(code) { return "5xx" }
        }
        let lower = text.lowercased()
        if lower.contains("deadline exceeded") || text.contains("LLM_CALL_TIMEOUT") || lower.contains("timed out") {
            return "timeout"
        }
        if text.contains("UNMARSHAL") || lower.contains("unmarshal") {
            return "unmarshal"
        }
        if lower.contains("context canceled") || text.contains("CANCELLED") || text.contains("CANCELED") {
            return "canceled"
        }
        if text.contains("OUT_OF_RANGE") {
            return "4xx"
        }
        if text.contains("LLM_CALL_FAILED") || text.contains("LLM_MONITOR_") || lower.hasPrefix("failed:") {
            return "other"
        }
        return nil
    }

    private static func extractHTTPStatusCode(in text: String) -> Int? {
        let markers = ["(code ", "HTTP ", "status ", "code=", "code: "]
        for marker in markers {
            var searchStart = text.startIndex
            while let range = text.range(of: marker, range: searchStart..<text.endIndex) {
                let tail = text[range.upperBound...]
                let digits = tail.prefix(while: \.isNumber)
                if digits.count == 3, let code = Int(digits), (400...599).contains(code) {
                    return code
                }
                searchStart = range.upperBound
            }
        }
        return nil
    }

    private static func containsAnyMarker(_ buf: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let base = buf.baseAddress, buf.count > 0 else { return false }
        for marker in fastMarkers {
            let mLen = marker.count
            guard mLen <= buf.count else { continue }
            let found = marker.withUnsafeBufferPointer { mBuf -> Bool in
                guard let mBase = mBuf.baseAddress else { return false }
                return memmem(base, buf.count, mBase, mLen) != nil
            }
            if found { return true }
        }
        return false
    }

    /// Note: `runner.go` logs `FINISHED` on a different goroutine/thread ID than `llm_monitor.go`.
    /// Match exact tid first, otherwise consume the oldest pending call within the last 90s.
    private static func popMatchingPending(
        _ map: inout [String: ParseState.PendingCall],
        preferredTid: String,
        now: Double
    ) -> ParseState.PendingCall? {
        if let exact = map.removeValue(forKey: preferredTid) {
            return exact
        }
        let candidate = map
            .filter { now - $0.value.startedAt >= -2.0 && now - $0.value.startedAt <= 90.0 }
            .min { $0.value.startedAt < $1.value.startedAt }
        if let key = candidate?.key {
            return map.removeValue(forKey: key)
        }
        return nil
    }

    struct GlogHeader {
        let timestamp: Double
        let tid: String
        let body: Substring
    }

    /// Parses standard glog lines (with or without `ERROR: logging before google.Init: ` prefix):
    /// `I1130 10:56:03.116635 1597865 llm_monitor.go:636] ...`
    static func parseGlogHeader(
        _ line: String,
        referenceDate: Date,
        calendar: Calendar
    ) -> GlogHeader? {
        guard let bracketRange = line.range(of: "] ") else { return nil }
        let prefix = line[..<bracketRange.lowerBound]
        let body = line[bracketRange.upperBound...]

        let headerSlice: Substring
        if let initRange = prefix.range(of: "google.Init: ") {
            headerSlice = prefix[initRange.upperBound...]
        } else {
            headerSlice = prefix
        }

        let parts = headerSlice.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 3 else { return nil }
        let dateTok = parts[0]
        let timeTok = parts[1]
        let tidTok = parts[2]

        guard dateTok.count == 5,
              let level = dateTok.first,
              level == "I" || level == "W" || level == "E" || level == "F" else {
            return nil
        }
        let mmdd = dateTok.dropFirst()
        let mmStart = mmdd.startIndex
        let ddStart = mmdd.index(mmStart, offsetBy: 2)
        guard let month = Int(mmdd[mmStart..<ddStart]),
              let day = Int(mmdd[ddStart...]),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }

        let timeParts = timeTok.split(separator: ":")
        guard timeParts.count == 3,
              let hour = Int(timeParts[0]),
              let minute = Int(timeParts[1]) else {
            return nil
        }
        let secParts = timeParts[2].split(separator: ".")
        guard let second = Int(secParts[0]) else { return nil }
        let fracSeconds: Double
        if secParts.count == 2 {
            // Clamp fractional digits to 9 (nanosecond resolution) so absurd digit strings
            // can never overflow `pow(10, n)` into Inf/NaN.
            let digits = secParts[1].prefix(while: \.isNumber).prefix(9)
            if !digits.isEmpty, let fracVal = Double(digits) {
                let denom = pow(10.0, Double(digits.count))
                let computed = fracVal / max(1.0, denom)
                fracSeconds = computed.isFinite ? computed : 0
            } else {
                fracSeconds = 0
            }
        } else {
            fracSeconds = 0
        }

        let refYear = calendar.component(.year, from: referenceDate)
        var comps = DateComponents()
        comps.year = refYear
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        guard var baseDate = calendar.date(from: comps) else { return nil }
        if baseDate > referenceDate.addingTimeInterval(86_400) {
            comps.year = refYear - 1
            guard let prevYearDate = calendar.date(from: comps) else { return nil }
            baseDate = prevYearDate
        }
        return GlogHeader(
            timestamp: baseDate.timeIntervalSince1970 + fracSeconds,
            tid: String(tidTok),
            body: body
        )
    }

    static func extractTrailingInt(after marker: String, in text: Substring) -> Int? {
        guard let range = text.range(of: marker) else { return nil }
        let tail = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
        var digits = ""
        for ch in tail {
            if ch.isNumber {
                digits.append(ch)
            } else {
                break
            }
        }
        return Int(digits)
    }

    static func extractParenthesizedValue(after marker: String, in text: Substring) -> String? {
        guard let range = text.range(of: marker) else { return nil }
        let tail = text[range.upperBound...]
        guard let closeIdx = tail.firstIndex(of: ")") else { return nil }
        let val = tail[..<closeIdx].trimmingCharacters(in: .whitespaces)
        return val.isEmpty ? nil : val
    }

    static func extractQuotedField(_ marker: String, in text: Substring) -> String? {
        guard let range = text.range(of: marker) else { return nil }
        let after = text[range.upperBound...]
        guard after.first == "\"" else { return nil }
        let contentStart = after.index(after: after.startIndex)
        guard let endQuote = after[contentStart...].firstIndex(of: "\"") else { return nil }
        return String(after[contentStart..<endQuote])
    }

    /// Parses Go `time.Duration` strings such as `24.708µs`, `540.2ms`, `1.219999834s`, `1m2.5s`.
    static func parseDurationMs(from text: Substring) -> Int {
        guard let range = text.range(of: "duration=") else { return 0 }
        let raw = text[range.upperBound...].split(whereSeparator: { $0.isWhitespace || $0 == "," }).first ?? ""
        guard !raw.isEmpty else { return 0 }

        var totalSeconds = 0.0
        var i = raw.startIndex
        while i < raw.endIndex {
            let numStart = i
            while i < raw.endIndex && (raw[i].isNumber || raw[i] == ".") {
                i = raw.index(after: i)
            }
            guard numStart < i, let val = Double(raw[numStart..<i]) else { break }
            let unitStart = i
            while i < raw.endIndex && !raw[i].isNumber && raw[i] != "." {
                i = raw.index(after: i)
            }
            let unit = String(raw[unitStart..<i])
            switch unit {
            case "h": totalSeconds += val * 3600.0
            case "m": totalSeconds += val * 60.0
            case "s": totalSeconds += val
            case "ms": totalSeconds += val / 1_000.0
            case "µs", "μs", "us": totalSeconds += val / 1_000_000.0
            case "ns": totalSeconds += val / 1_000_000_000.0
            default: break
            }
        }
        let ms = totalSeconds * 1000.0
        guard ms.isFinite && ms > 0 else { return 0 }
        let rounded = ms.rounded()
        if rounded >= Double(Int.max) { return Int.max }
        return max(0, Int(rounded))
    }

    /// Only retains known Stage 1 structural rule labels (never arbitrary command strings or paths).
    static func sanitizeStage1Reason(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let knownDirect: Set<String> = [
            "unquoted_shell_operators",
            "unknown_command",
            "unallowed_env_var",
            "empty_pipe_segment",
            "absolute_path",
            "allowed_tool",
            "allowed_pipe_chain",
            "subshell",
            "command_substitution",
            "redirection",
        ]
        if knownDirect.contains(raw) {
            return raw
        }
        if raw.hasPrefix("unsupported_tool:") {
            let toolName = raw.dropFirst("unsupported_tool:".count).trimmingCharacters(in: .whitespaces)
            let safe = toolName.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
            if !safe.isEmpty && safe.count <= 40 {
                return "unsupported_tool: \(safe)"
            }
            return "unsupported_tool"
        }
        return "other"
    }

    public static func estimateTokens(fromChars chars: Int) -> Int {
        guard chars > 0 else { return 0 }
        let est = (Double(chars) / charsPerToken).rounded()
        guard est.isFinite && est > 0 else { return 0 }
        if est >= Double(Int.max) { return Int.max }
        return Int(est)
    }

    public static func estimateEventTokens(_ event: SafetyAuditEvent) -> (uncachedInput: Int, cacheRead: Int, output: Int) {
        guard event.isBilled else { return (0, 0, 0) }
        let outTokens = estimateTokens(fromChars: event.outChars)
        if event.s == .stage2 {
            let hasCallActivity = event.inChars > 0 || event.outChars > 0 || event.durMs > 0
            guard hasCallActivity else { return (0, 0, 0) }
            let totalIn = estimateTokens(fromChars: event.inChars) + stage2RubricInputTokens
            let cached = Int((Double(totalIn) * stage2CacheReadRatio).rounded())
            let uncached = max(0, totalIn - cached)
            return (uncached, cached, outTokens)
        }
        let inTokens = estimateTokens(fromChars: event.inChars)
        return (inTokens, 0, outTokens)
    }

    public static func estimateEventCostUSD(
        _ event: SafetyAuditEvent,
        pricing: PricingCatalog = .default
    ) -> Double {
        let toks = estimateEventTokens(event)
        guard toks.uncachedInput > 0 || toks.cacheRead > 0 || toks.output > 0 else { return 0 }

        if let model = event.model, let price = pricing.price(for: model, at: event.timestamp) {
            return price.costUSD(
                uncachedInput: toks.uncachedInput,
                cacheRead: toks.cacheRead,
                output: toks.output
            )
        }

        if event.s == .stage2 {
            return (Double(toks.uncachedInput) * defaultStage2InputPerMillion
                + Double(toks.cacheRead) * defaultStage2CacheReadPerMillion
                + Double(toks.output) * defaultStage2OutputPerMillion) / 1_000_000.0
        }
        return (Double(toks.uncachedInput) * defaultStage3InputPerMillion
            + Double(toks.cacheRead) * defaultStage3CacheReadPerMillion
            + Double(toks.output) * defaultStage3OutputPerMillion) / 1_000_000.0
    }
}

// MARK: - Aggregator

public struct SafetyAuditAggregator: Sendable {
    private let pricing: PricingCatalog
    let calendar: Calendar

    public init(pricing: PricingCatalog = .default, calendar: Calendar = .current) {
        self.pricing = pricing
        self.calendar = calendar
    }

    public func aggregate(
        events: [SafetyAuditEvent],
        now: Date = Date(),
        officialFiveHourResetTime: Date? = nil,
        officialWeeklyResetTime: Date? = nil,
        billingDay: Int? = nil
    ) -> SafetyAuditReport {
        let startOfToday = calendar.startOfDay(for: now)

        let fiveHourStart: Date
        if let reset = officialFiveHourResetTime, reset > now {
            fiveHourStart = reset.addingTimeInterval(-5 * 3600)
        } else {
            fiveHourStart = now.addingTimeInterval(-5 * 3600)
        }

        let weekStart: Date
        if let reset = officialWeeklyResetTime, reset > now {
            weekStart = reset.addingTimeInterval(-7 * 24 * 3600)
        } else {
            weekStart = now.addingTimeInterval(-7 * 24 * 3600)
        }

        let monthStart = resolveMonthStart(now: now, billingDay: billingDay, clockReference: officialWeeklyResetTime)
        let fiveMinutesAgo = now.addingTimeInterval(-300)

        var fiveHourEvents: [SafetyAuditEvent] = []
        var todayEvents: [SafetyAuditEvent] = []
        var weekEvents: [SafetyAuditEvent] = []
        var monthEvents: [SafetyAuditEvent] = []

        var lastStage3At: Date?
        var lastStage3Chars = 0
        var lastCloudAuditAt: Date?
        var recent5mS3 = 0
        var recent5mS2 = 0
        var earliestDate: Date?

        let nowEpoch = now.timeIntervalSince1970 + 60
        let fiveHourEpoch = fiveHourStart.timeIntervalSince1970
        let todayEpoch = startOfToday.timeIntervalSince1970
        let weekEpoch = weekStart.timeIntervalSince1970
        let monthEpoch = monthStart.timeIntervalSince1970
        let fiveMinEpoch = fiveMinutesAgo.timeIntervalSince1970

        for ev in events {
            guard ev.t <= nowEpoch else { continue }
            let d = ev.timestamp
            if let existing = earliestDate {
                if d < existing { earliestDate = d }
            } else {
                earliestDate = d
            }
            if ev.t >= fiveHourEpoch { fiveHourEvents.append(ev) }
            if ev.t >= todayEpoch { todayEvents.append(ev) }
            if ev.t >= weekEpoch { weekEvents.append(ev) }
            if ev.t >= monthEpoch { monthEvents.append(ev) }

            if ev.s == .stage2 || ev.s == .stage3 {
                if let existing = lastCloudAuditAt {
                    if d > existing { lastCloudAuditAt = d }
                } else {
                    lastCloudAuditAt = d
                }
            }
            if ev.s == .stage3 {
                if let existing = lastStage3At {
                    if d > existing {
                        lastStage3At = d
                        lastStage3Chars = ev.inChars
                    }
                } else {
                    lastStage3At = d
                    lastStage3Chars = ev.inChars
                }
                if ev.t >= fiveMinEpoch {
                    recent5mS3 += 1
                }
            } else if ev.s == .stage2 && ev.t >= fiveMinEpoch {
                recent5mS2 += 1
            }
        }

        return SafetyAuditReport(
            fiveHour: summarize(fiveHourEvents),
            today: summarize(todayEvents),
            week: summarize(weekEvents),
            month: summarize(monthEvents),
            allTime: summarize(events),
            lastStage3At: lastStage3At,
            lastStage3Chars: lastStage3Chars,
            lastCloudAuditAt: lastCloudAuditAt,
            recent5mStage3Calls: recent5mS3,
            recent5mStage2Calls: recent5mS2,
            earliestEventDate: earliestDate,
            updatedAt: now
        )
    }

    public func summarize(_ events: [SafetyAuditEvent]) -> SafetyAuditWindowSummary {
        guard !events.isEmpty else { return SafetyAuditWindowSummary() }

        var s1Total = 0
        var s1Triggered = 0
        var s2Calls = 0
        var s2Triggered = 0
        var s2Failed = 0
        var s2FailByKind: [String: Int] = [:]
        var s2InChars = 0
        var s2OutChars = 0
        var s2DurMs = 0

        var s3Calls = 0
        var s3Triggered = 0
        var s3Failed = 0
        var s3FalsePositives = 0
        var s3Fallback = 0
        var s3InChars = 0
        var s3OutChars = 0
        var s3DurMs = 0
        var s3MaxChars = 0

        var rateLimit429 = 0
        var estS2InTok = 0
        var estS3InTok = 0
        var estOutTok = 0
        var estCost = 0.0
        var estS3Cost = 0.0
        var reasonCounts: [String: Int] = [:]

        for ev in events {
            if ev.rateLimited {
                rateLimit429 += 1
            }
            switch ev.s {
            case .stage1:
                s1Total += 1
                if ev.trig {
                    s1Triggered += 1
                    if let tag = ev.reasonTag, !tag.isEmpty {
                        reasonCounts[tag, default: 0] += 1
                    }
                }
            case .stage2:
                s2Calls += 1
                if ev.trig { s2Triggered += 1 }
                if let kind = ev.effectiveFailureKind {
                    s2Failed += 1
                    s2FailByKind[kind, default: 0] += 1
                }
                s2InChars += ev.inChars
                s2OutChars += ev.outChars
                s2DurMs += ev.durMs
                let toks = SafetyAuditLogParser.estimateEventTokens(ev)
                estS2InTok += toks.uncachedInput
                estOutTok += toks.output
                estCost += SafetyAuditLogParser.estimateEventCostUSD(ev, pricing: pricing)
            case .stage3:
                s3Calls += 1
                if ev.isFailed {
                    s3Failed += 1
                } else if ev.trig {
                    s3Triggered += 1
                } else {
                    s3FalsePositives += 1
                }
                if ev.fallback { s3Fallback += 1 }
                s3InChars += ev.inChars
                s3OutChars += ev.outChars
                s3DurMs += ev.durMs
                if ev.inChars > s3MaxChars { s3MaxChars = ev.inChars }
                let toks = SafetyAuditLogParser.estimateEventTokens(ev)
                estS3InTok += toks.uncachedInput
                estOutTok += toks.output
                let evCost = SafetyAuditLogParser.estimateEventCostUSD(ev, pricing: pricing)
                estCost += evCost
                estS3Cost += evCost
            }
        }

        let topReasons = reasonCounts
            .sorted { a, b in
                if a.value != b.value { return a.value > b.value }
                return a.key < b.key
            }
            .prefix(5)
            .map { SafetyAuditReasonCount(reason: $0.key, count: $0.value) }

        return SafetyAuditWindowSummary(
            stage1Total: s1Total,
            stage1Triggered: s1Triggered,
            stage2Calls: s2Calls,
            stage2Triggered: s2Triggered,
            stage2Failed: s2Failed,
            stage2FailByKind: s2FailByKind,
            stage2InputChars: s2InChars,
            stage2OutputChars: s2OutChars,
            stage2DurationSeconds: Double(s2DurMs) / 1000.0,
            stage3Calls: s3Calls,
            stage3Triggered: s3Triggered,
            stage3Failed: s3Failed,
            stage3FalsePositives: s3FalsePositives,
            stage3ParentFallbackCalls: s3Fallback,
            stage3InputChars: s3InChars,
            stage3OutputChars: s3OutChars,
            stage3DurationSeconds: Double(s3DurMs) / 1000.0,
            stage3MaxChars: s3MaxChars,
            rateLimit429Count: rateLimit429,
            estimatedStage2InputTokens: estS2InTok,
            estimatedStage3InputTokens: estS3InTok,
            estimatedOutputTokens: estOutTok,
            estimatedCostUSD: estCost,
            stage3EstimatedCostUSD: estS3Cost,
            topStage1Reasons: topReasons
        )
    }

    private func resolveMonthStart(now: Date, billingDay: Int?, clockReference: Date?) -> Date {
        guard let rawDay = billingDay, (1...31).contains(rawDay) else {
            return now.addingTimeInterval(-30 * 24 * 3600)
        }
        let comps = calendar.dateComponents([.year, .month], from: now)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let clock = clockReference.map { calendar.dateComponents([.hour, .minute, .second], from: $0) }
        let hour = clock?.hour ?? 0
        let minute = clock?.minute ?? 0
        let second = clock?.second ?? 0

        func anchor(year: Int, month: Int) -> Date {
            let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? now
            let range = calendar.range(of: .day, in: .month, for: first) ?? 1..<29
            let clamped = min(rawDay, range.count)
            return calendar.date(from: DateComponents(
                year: year, month: month, day: clamped, hour: hour, minute: minute, second: second
            )) ?? first
        }

        let cur = anchor(year: year, month: month)
        if now >= cur {
            return cur
        }
        let prevMonth = month == 1 ? 12 : month - 1
        let prevYear = month == 1 ? year - 1 : year
        return anchor(year: prevYear, month: prevMonth)
    }
}

// MARK: - Incremental Read-Only Scanner + Durable Ledger

/// Incrementally tails local Antigravity Desktop and CLI/ACP log files strictly read-only,
/// and persists deduplicated numeric telemetry under `~/Library/Application Support/AntigravityUsageMonitor/`
/// so restarting Antigravity (which truncates `language_server.log`) never erases today's or this week's audit history.
public final class SafetyAuditMonitor: Sendable {
    private static let headFingerprintCap = 256
    private static let maxPendingTailBytes = 4 * 1024 * 1024

    private struct StorageFile: VersionedJSONPayload {
        var version: Int
        var updatedAt: Date
        var dedupeRev: Int?
        var events: [SafetyAuditEvent]
    }

    private struct FileCursor: Sendable {
        var inode: UInt64
        var byteOffset: UInt64
        var mtimeSec: Int
        var mtimeNsec: Int
        var headFingerprint: UInt64
        var headFingerprintLength: Int
        var pendingTailBytes: [UInt8]
        var parseState: SafetyAuditLogParser.ParseState
    }

    private struct State: Sendable {
        var cursors: [String: FileCursor] = [:]
        var events: [SafetyAuditEvent] = []
        var seenKeys: Set<String> = []
        var loadedLedger = false
        var readOnlyFutureVersion = false
        var hasUnflushedChanges = false
        var lastFlushAt: Date = .distantPast
        var lastCLIDirScanAt: Date = .distantPast
        var mutationGeneration: UInt64 = 0
    }

    public static var defaultDesktopLogURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Antigravity/language_server.log", isDirectory: false)
    }

    public static var defaultCLILogDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli/log", isDirectory: true)
    }

    public static var defaultLedgerURL: URL {
        UsageLedger.defaultStorageDirectory
            .appendingPathComponent("usage-monitor-safety-audit-v1.json", isDirectory: false)
    }

    public let desktopLogURL: URL
    public let cliLogDirectory: URL
    public let ledgerURL: URL

    private let aggregator: SafetyAuditAggregator
    private let retentionDays: Double = 60.0
    private let state = Mutex<State>(State())
    private let ioState = Mutex<UInt64>(0)
    private let scanLock = Mutex<Void>(())

    public init(
        desktopLogURL: URL = SafetyAuditMonitor.defaultDesktopLogURL,
        cliLogDirectory: URL = SafetyAuditMonitor.defaultCLILogDirectory,
        ledgerURL: URL = SafetyAuditMonitor.defaultLedgerURL,
        pricing: PricingCatalog = .default,
        calendar: Calendar = .current
    ) {
        self.desktopLogURL = desktopLogURL
        self.cliLogDirectory = cliLogDirectory
        self.ledgerURL = ledgerURL
        self.aggregator = SafetyAuditAggregator(pricing: pricing, calendar: calendar)
    }

    /// Exposed internally for tests verifying cursor pruning of deleted/stale CLI logs.
    var trackedCursorPaths: Set<String> {
        state.withLock { Set($0.cursors.keys) }
    }

    /// Lightweight `lstat` signature for the active Desktop log file so the 3-second fast poll
    /// detects newly written safety-audit lines with near-zero I/O overhead.
    public func activeLogSignature() -> String {
        var st = stat()
        guard lstat(desktopLogURL.path, &st) == 0 else { return "-" }
        return "\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
    }

    /// Incrementally scans Desktop + recent CLI/ACP logs, updates the numeric ledger, and returns the report.
    public func refresh(
        now: Date = Date(),
        officialFiveHourResetTime: Date? = nil,
        officialWeeklyResetTime: Date? = nil,
        billingDay: Int? = nil,
        includeCLIDirectory: Bool = true,
        forceFlush: Bool = false
    ) -> SafetyAuditReport {
        let canPersist = ensureLedgerLoaded(now: now)

        let (eventsSnapshot, pendingFlush): ([SafetyAuditEvent], (StorageFile, UInt64)?) = scanLock.withLock { _ in
            let (initialCursors, lastCLIScan) = state.withLock { s in
                (s.cursors, s.lastCLIDirScanAt)
            }

            var cursors = initialCursors
            var parsedEvents: [SafetyAuditEvent] = []

            let desktopEvents = scanLogFile(url: desktopLogURL, source: .desktop, cursors: &cursors)
            parsedEvents.append(contentsOf: desktopEvents)

            let shouldScanCLI = includeCLIDirectory || now.timeIntervalSince(lastCLIScan) >= 20.0
            if shouldScanCLI {
                let cliEvents = scanCLILogDirectory(now: now, cursors: &cursors)
                parsedEvents.append(contentsOf: cliEvents)
            }

            return state.withLock { s in
                s.cursors = cursors
                if shouldScanCLI {
                    s.lastCLIDirScanAt = now
                }

                var changedAny = false
                if !parsedEvents.isEmpty {
                    var legacyBuckets = Self.buildLegacyMillisecondBuckets(from: s.events)
                    var variantIndex = Self.buildVariantIndex(from: s.events)
                    for ev in parsedEvents {
                        let key = ev.dedupeKey
                        if !s.seenKeys.contains(key) {
                            let vk = ev.variantKey
                            if let existingIdx = variantIndex[vk] {
                                let oldKey = s.events[existingIdx].dedupeKey
                                s.seenKeys.remove(oldKey)
                                s.events[existingIdx] = ev
                                s.seenKeys.insert(key)
                                changedAny = true
                            } else if !ev.isLegacyMillisecondAligned,
                                      let replacedIdx = Self.popMatchingLegacyIndex(for: ev, in: &legacyBuckets) {
                                let oldEv = s.events[replacedIdx]
                                s.seenKeys.remove(oldEv.dedupeKey)
                                variantIndex.removeValue(forKey: oldEv.variantKey)
                                s.events[replacedIdx] = ev
                                s.seenKeys.insert(key)
                                variantIndex[vk] = replacedIdx
                                changedAny = true
                            } else {
                                s.seenKeys.insert(key)
                                s.events.append(ev)
                                let newIdx = s.events.count - 1
                                variantIndex[vk] = newIdx
                                if ev.isLegacyMillisecondAligned {
                                    let ck = ev.legacyCoarseKey(millisecondBucket: ev.roundedEpochMilliseconds)
                                    legacyBuckets[ck, default: []].append(newIdx)
                                }
                                changedAny = true
                            }
                        } else if ev.fk != nil, let existingIdx = variantIndex[ev.variantKey], s.events[existingIdx].fk == nil {
                            s.events[existingIdx] = ev
                            changedAny = true
                        }
                    }
                }

                if changedAny {
                    pruneOldEvents(in: &s, now: now)
                    s.hasUnflushedChanges = true
                    s.mutationGeneration &+= 1
                }

                let flushSnapshot: (StorageFile, UInt64)?
                if canPersist && !s.readOnlyFutureVersion && s.hasUnflushedChanges,
                   forceFlush || now.timeIntervalSince(s.lastFlushAt) >= 3.0 {
                    flushSnapshot = (
                        StorageFile(version: 1, updatedAt: now, dedupeRev: 2, events: s.events),
                        s.mutationGeneration
                    )
                } else {
                    flushSnapshot = nil
                }

                return (s.events, flushSnapshot)
            }
        }

        if let (payload, generation) = pendingFlush {
            persistLedger(payload: payload, generation: generation, now: now)
        }

        return aggregator.aggregate(
            events: eventsSnapshot,
            now: now,
            officialFiveHourResetTime: officialFiveHourResetTime,
            officialWeeklyResetTime: officialWeeklyResetTime,
            billingDay: billingDay
        )
    }

    public func flush(now: Date = Date()) {
        let pending: (StorageFile, UInt64)? = state.withLock { s in
            guard s.loadedLedger && !s.readOnlyFutureVersion && s.hasUnflushedChanges else { return nil }
            return (
                StorageFile(version: 1, updatedAt: now, dedupeRev: 2, events: s.events),
                s.mutationGeneration
            )
        }
        guard let (payload, generation) = pending else { return }
        persistLedger(payload: payload, generation: generation, now: now)
    }

    private func scanCLILogDirectory(now: Date, cursors: inout [String: FileCursor]) -> [SafetyAuditEvent] {
        let fm = FileManager.default
        let desktopPath = desktopLogURL.path

        guard let entries = try? fm.contentsOfDirectory(
            at: cliLogDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            if !fm.fileExists(atPath: cliLogDirectory.path) {
                cursors = cursors.filter { $0.key == desktopPath }
            }
            return []
        }

        let cutoff = now.addingTimeInterval(-14 * 24 * 3600)
        var activeCLIPaths = Set<String>()
        var collected: [SafetyAuditEvent] = []

        for url in entries {
            let name = url.lastPathComponent
            guard name.hasSuffix(".log"),
                  (name.hasPrefix("cli-") || name.hasPrefix("acp-server-")) else {
                continue
            }
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                  vals.isRegularFile == true,
                  vals.isSymbolicLink != true else {
                continue
            }
            if let mtime = vals.contentModificationDate, mtime < cutoff {
                continue
            }
            activeCLIPaths.insert(url.path)
            let evs = scanLogFile(url: url, source: .cli, cursors: &cursors)
            collected.append(contentsOf: evs)
        }

        // Prune expired or deleted CLI/ACP log cursors so long-running sessions never leak memory.
        cursors = cursors.filter { path, _ in
            path == desktopPath || activeCLIPaths.contains(path)
        }

        return collected
    }

    private func scanLogFile(
        url: URL,
        source: SafetyAuditSource,
        cursors: inout [String: FileCursor]
    ) -> [SafetyAuditEvent] {
        let path = url.path
        var lst = stat()
        guard lstat(path, &lst) == 0 else { return [] }
        guard (lst.st_mode & S_IFMT) == S_IFREG else { return [] }

        let lInode = UInt64(lst.st_ino)
        let lFileSize = UInt64(max(0, lst.st_size))
        let lMtimeSec = lst.st_mtimespec.tv_sec
        let lMtimeNsec = lst.st_mtimespec.tv_nsec

        if let existing = cursors[path],
           existing.inode == lInode,
           existing.byteOffset == lFileSize,
           existing.mtimeSec == lMtimeSec,
           existing.mtimeNsec == lMtimeNsec {
            return []
        }

        // Open without following symlinks and re-stat the descriptor to eliminate TOCTOU.
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        defer { _ = Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return [] }

        let inode = UInt64(st.st_ino)
        let fileSize = UInt64(max(0, st.st_size))
        let mtimeSec = st.st_mtimespec.tv_sec
        let mtimeNsec = st.st_mtimespec.tv_nsec

        var cursor = cursors[path] ?? FileCursor(
            inode: inode,
            byteOffset: 0,
            mtimeSec: 0,
            mtimeNsec: 0,
            headFingerprint: 0,
            headFingerprintLength: 0,
            pendingTailBytes: [],
            parseState: .init()
        )

        if cursor.inode == inode && cursor.byteOffset == fileSize
            && cursor.mtimeSec == mtimeSec && cursor.mtimeNsec == mtimeNsec {
            return []
        }

        let headData = VersionedJSONFileStore.preadBytes(
            fd: fd,
            offset: 0,
            maxCount: Self.headFingerprintCap
        ) ?? Data()

        let headMismatch: Bool
        if cursor.byteOffset > 0 && cursor.headFingerprintLength > 0 {
            let compareLen = min(cursor.headFingerprintLength, Self.headFingerprintCap)
            if headData.count < compareLen {
                headMismatch = true
            } else {
                let prefixHash = VersionedJSONFileStore.fnv1a64(headData.prefix(compareLen))
                headMismatch = (prefixHash != cursor.headFingerprint)
            }
        } else {
            headMismatch = false
        }

        let upgradedHash = VersionedJSONFileStore.fnv1a64(headData)
        let upgradedLen = headData.count

        let wasRewritten = cursor.inode != inode
            || fileSize < cursor.byteOffset
            || headMismatch

        if wasRewritten {
            cursor = FileCursor(
                inode: inode,
                byteOffset: 0,
                mtimeSec: mtimeSec,
                mtimeNsec: mtimeNsec,
                headFingerprint: upgradedHash,
                headFingerprintLength: upgradedLen,
                pendingTailBytes: [],
                parseState: .init()
            )
        }

        guard fileSize > cursor.byteOffset else {
            cursor.mtimeSec = mtimeSec
            cursor.mtimeNsec = mtimeNsec
            cursor.headFingerprint = upgradedHash
            cursor.headFingerprintLength = upgradedLen
            cursors[path] = cursor
            return []
        }

        let refDate = Date(timeIntervalSince1970: TimeInterval(mtimeSec))
        let chunkSize = 1_048_576
        var offset = cursor.byteOffset
        var parseState = cursor.parseState
        var pendingTailBytes = cursor.pendingTailBytes
        var collected: [SafetyAuditEvent] = []

        while offset < fileSize {
            let remaining = Int(min(UInt64(chunkSize), fileSize - offset))
            guard remaining > 0 else { break }
            guard let chunkData = VersionedJSONFileStore.preadBytes(
                fd: fd,
                offset: off_t(offset),
                maxCount: remaining
            ), !chunkData.isEmpty else {
                break
            }
            offset += UInt64(chunkData.count)

            let working: Data
            if pendingTailBytes.isEmpty {
                working = chunkData
            } else {
                var merged = Data(capacity: pendingTailBytes.count + chunkData.count)
                merged.append(contentsOf: pendingTailBytes)
                merged.append(chunkData)
                working = merged
            }

            // Split strictly at the last newline byte (0x0A) before UTF-8 decoding so 1MB chunk
            // boundaries never slice multi-byte UTF-8 sequences such as `µ` (0xC2 0xB5) or CJK characters.
            if let lastNL = working.lastIndex(of: 0x0A) {
                let completeSlice = working[working.startIndex...lastNL]
                let tailStart = working.index(after: lastNL)
                if tailStart < working.endIndex {
                    let tailSlice = working[tailStart...]
                    pendingTailBytes = tailSlice.count <= Self.maxPendingTailBytes ? Array(tailSlice) : []
                } else {
                    pendingTailBytes = []
                }

                let text = String(decoding: completeSlice, as: UTF8.self)
                let parsed = SafetyAuditLogParser.parseChunk(
                    text,
                    source: source,
                    referenceDate: refDate,
                    calendar: aggregator.calendar,
                    state: &parseState
                )
                collected.append(contentsOf: parsed)
            } else {
                if working.count <= Self.maxPendingTailBytes {
                    pendingTailBytes = Array(working)
                } else {
                    pendingTailBytes = []
                }
            }
        }

        cursor.byteOffset = offset
        cursor.mtimeSec = mtimeSec
        cursor.mtimeNsec = mtimeNsec
        cursor.headFingerprint = upgradedHash
        cursor.headFingerprintLength = upgradedLen
        cursor.pendingTailBytes = pendingTailBytes
        cursor.parseState = parseState
        cursors[path] = cursor
        return collected
    }

    /// Losslessly removes historical duplicates created when ledger timestamps transitioned from
    /// millisecond precision to microsecond precision. Only pairs millisecond-aligned legacy events
    /// (`us % 1000 == 0`) against microsecond-precision events with identical coarse fields within ±1 ms.
    /// Two microsecond-precision events in the same millisecond are never merged.
    public static func deduplicateLegacyMillisecondEvents(
        _ events: [SafetyAuditEvent]
    ) -> (events: [SafetyAuditEvent], removedCount: Int) {
        var uniqueByKey: [SafetyAuditEvent] = []
        uniqueByKey.reserveCapacity(events.count)
        var seen = Set<String>()
        var exactRemoved = 0
        for ev in events {
            if seen.insert(ev.dedupeKey).inserted {
                uniqueByKey.append(ev)
            } else {
                exactRemoved += 1
            }
        }

        var legacyBuckets = buildLegacyMillisecondBuckets(from: uniqueByKey)
        var droppedIndices = Set<Int>()
        if !legacyBuckets.isEmpty {
            for ev in uniqueByKey where !ev.isLegacyMillisecondAligned {
                if let matchedIdx = popMatchingLegacyIndex(for: ev, in: &legacyBuckets) {
                    droppedIndices.insert(matchedIdx)
                }
            }
        }

        var kept: [SafetyAuditEvent] = []
        kept.reserveCapacity(uniqueByKey.count - droppedIndices.count)
        for (idx, ev) in uniqueByKey.enumerated() where !droppedIndices.contains(idx) {
            kept.append(ev)
        }

        // Collapse microsecond flag variants (same variantKey differing only in fallback/rateLimited/fk),
        // keeping the richer record (with fk or fallback=true, or preferring non-spurious flags).
        var merged: [SafetyAuditEvent] = []
        merged.reserveCapacity(kept.count)
        var byVariant: [String: Int] = [:]
        var variantRemoved = 0
        for ev in kept {
            let vk = ev.variantKey
            if let existingIdx = byVariant[vk] {
                let existing = merged[existingIdx]
                if shouldPreferVariant(candidate: ev, over: existing) {
                    merged[existingIdx] = ev
                }
                variantRemoved += 1
            } else {
                byVariant[vk] = merged.count
                merged.append(ev)
            }
        }

        let totalRemoved = exactRemoved + droppedIndices.count + variantRemoved
        if totalRemoved > exactRemoved {
            merged.sort { $0.t < $1.t }
        }
        return (merged, totalRemoved)
    }

    private static func shouldPreferVariant(candidate: SafetyAuditEvent, over existing: SafetyAuditEvent) -> Bool {
        let candScore = (candidate.fk != nil ? 4 : 0)
            + (candidate.fallback ? 2 : 0)
            + ((candidate.trig && !candidate.rateLimited) ? 1 : 0)
        let existScore = (existing.fk != nil ? 4 : 0)
            + (existing.fallback ? 2 : 0)
            + ((existing.trig && !existing.rateLimited) ? 1 : 0)
        return candScore > existScore
    }

    private static func buildVariantIndex(from events: [SafetyAuditEvent]) -> [String: Int] {
        var index: [String: Int] = [:]
        index.reserveCapacity(events.count)
        for (idx, ev) in events.enumerated() {
            index[ev.variantKey] = idx
        }
        return index
    }

    private static func buildLegacyMillisecondBuckets(from events: [SafetyAuditEvent]) -> [String: [Int]] {
        var buckets: [String: [Int]] = [:]
        for (idx, ev) in events.enumerated() where ev.isLegacyMillisecondAligned {
            let ck = ev.legacyCoarseKey(millisecondBucket: ev.roundedEpochMilliseconds)
            buckets[ck, default: []].append(idx)
        }
        return buckets
    }

    private static func popMatchingLegacyIndex(
        for preciseEvent: SafetyAuditEvent,
        in legacyBuckets: inout [String: [Int]]
    ) -> Int? {
        let baseMs = preciseEvent.roundedEpochMilliseconds
        for candidateMs in [baseMs, baseMs - 1, baseMs + 1] {
            let ck = preciseEvent.legacyCoarseKey(millisecondBucket: candidateMs)
            if var list = legacyBuckets[ck], !list.isEmpty {
                let idx = list.removeFirst()
                if list.isEmpty {
                    legacyBuckets.removeValue(forKey: ck)
                } else {
                    legacyBuckets[ck] = list
                }
                return idx
            }
        }
        return nil
    }

    private func pruneOldEvents(in s: inout State, now: Date) {
        let cutoff = now.timeIntervalSince1970 - retentionDays * 86_400.0
        guard s.events.contains(where: { $0.t < cutoff }) else { return }
        s.events.removeAll { $0.t < cutoff }
        s.seenKeys = Set(s.events.map(\.dedupeKey))
    }

    private func ensureLedgerLoaded(now: Date) -> Bool {
        if let already = state.withLock({ s -> Bool? in
            s.loadedLedger ? !s.readOnlyFutureVersion : nil
        }) {
            return already
        }

        return ioState.withLock { _ in
            if let already = state.withLock({ s -> Bool? in
                s.loadedLedger ? !s.readOnlyFutureVersion : nil
            }) {
                return already
            }

            let loadResult: VersionedJSONLoadResult<StorageFile> = VersionedJSONFileStore.load(
                from: ledgerURL,
                supportedVersion: 1,
                now: now,
                dateDecodingStrategy: .iso8601
            )

            return state.withLock { s in
                switch loadResult {
                case .empty:
                    s.loadedLedger = true
                    return true
                case .loaded(let decoded):
                    let deduped = Self.deduplicateLegacyMillisecondEvents(decoded.events)
                    s.events = deduped.events
                    s.seenKeys = Set(deduped.events.map(\.dedupeKey))
                    if deduped.removedCount > 0 || (decoded.dedupeRev ?? 0) < 2 {
                        s.hasUnflushedChanges = true
                        s.mutationGeneration &+= 1
                    }
                    s.loadedLedger = true
                    return true
                case .futureVersion:
                    s.readOnlyFutureVersion = true
                    s.loadedLedger = true
                    return false
                case .unreadable:
                    return false
                }
            }
        }
    }

    private func persistLedger(payload: StorageFile, generation: UInt64, now: Date) {
        guard let data = VersionedJSONFileStore.encode(payload, dateEncodingStrategy: .iso8601) else {
            return
        }

        let wrote = ioState.withLock { lastPersisted -> Bool in
            if generation < lastPersisted {
                return false
            }
            guard VersionedJSONFileStore.saveData(data, to: ledgerURL) else {
                return false
            }
            lastPersisted = generation
            return true
        }

        if wrote {
            state.withLock { s in
                s.lastFlushAt = now
                if s.mutationGeneration == generation {
                    s.hasUnflushedChanges = false
                }
            }
        }
    }
}
