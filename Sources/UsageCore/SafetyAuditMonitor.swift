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
        reasonTag: String? = nil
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
    }

    public var timestamp: Date {
        Date(timeIntervalSince1970: t)
    }

    /// Stable deduplication key across log re-reads / truncations (microsecond precision + Stage 1 reason tag).
    var dedupeKey: String {
        let safeT = t.isFinite ? t : 0
        let scaled = (safeT * 1_000_000.0).rounded()
        let us: Int64
        if scaled >= Double(Int64.max) {
            us = Int64.max
        } else if scaled <= Double(Int64.min) {
            us = Int64.min
        } else {
            us = Int64(scaled)
        }
        return "\(src.rawValue)|\(s.rawValue)|\(us)|\(inChars)|\(outChars)|\(durMs)|\(trig ? 1 : 0)|\(fallback ? 1 : 0)|\(rateLimited ? 1 : 0)|\(reasonTag ?? "")"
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
    public let stage2InputChars: Int
    public let stage2OutputChars: Int
    public let stage2DurationSeconds: Double

    public let stage3Calls: Int
    public let stage3Triggered: Int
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

    public let topStage1Reasons: [SafetyAuditReasonCount]

    public init(
        stage1Total: Int = 0,
        stage1Triggered: Int = 0,
        stage2Calls: Int = 0,
        stage2Triggered: Int = 0,
        stage2InputChars: Int = 0,
        stage2OutputChars: Int = 0,
        stage2DurationSeconds: Double = 0,
        stage3Calls: Int = 0,
        stage3Triggered: Int = 0,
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
        topStage1Reasons: [SafetyAuditReasonCount] = []
    ) {
        self.stage1Total = stage1Total
        self.stage1Triggered = stage1Triggered
        self.stage2Calls = stage2Calls
        self.stage2Triggered = stage2Triggered
        self.stage2InputChars = stage2InputChars
        self.stage2OutputChars = stage2OutputChars
        self.stage2DurationSeconds = stage2DurationSeconds
        self.stage3Calls = stage3Calls
        self.stage3Triggered = stage3Triggered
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

    public var stage3FalsePositiveRate: Double {
        guard stage3Calls > 0 else { return 0 }
        return Double(stage3FalsePositives) / Double(stage3Calls)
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
    /// Conservative characters-per-token factor for mixed code/JSON/log trajectory serialization (3.5–4.0 range).
    public static let charsPerToken: Double = 3.8

    /// Fallback uncached pricing when a monitor model string is unknown to `PricingCatalog`.
    public static let defaultStage2InputPerMillion: Double = 0.25
    public static let defaultStage2OutputPerMillion: Double = 1.50
    public static let defaultStage3InputPerMillion: Double = 1.50
    public static let defaultStage3OutputPerMillion: Double = 7.50

    /// Per-thread pending state while correlating multi-line monitor log sequences across incremental reads.
    public struct ParseState: Sendable {
        struct PendingCall: Sendable {
            var inputChars: Int = 0
            var outputChars: Int = 0
            var model: String? = nil
            var rateLimited: Bool = false
            var startedAt: Double = 0
        }

        var pendingStage2ByTid: [String: PendingCall] = [:]
        var pendingStage3ByTid: [String: PendingCall] = [:]
        var recentParentFallbackAt: Double = 0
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
            let isRateLimitLine = line.contains("RESOURCE_EXHAUSTED")
                || line.contains("status 429")
                || line.contains("HTTP 429")
                || line.contains("code=429")
                || line.contains("code: 429")
                || line.contains("Too Many Requests")

            guard isMonitorLine || isRateLimitLine else { continue }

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

            // 2) Parent failure forced fallback into Stage 3
            if body.contains("parent sir_flash_lite failed") {
                state.recentParentFallbackAt = ts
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
                } else if isRateLimitLine {
                    pending.rateLimited = true
                }
                state.pendingStage2ByTid[tid] = pending
                continue
            }

            if body.contains("Monitor sir_flash_lite FINISHED:") {
                let trig = body.contains("triggered=true")
                let durMs = parseDurationMs(from: body)
                let pending = popMatchingPending(&state.pendingStage2ByTid, preferredTid: tid, now: ts)
                let has429 = pending?.rateLimited == true || isRateLimitLine
                events.append(SafetyAuditEvent(
                    t: ts,
                    s: .stage2,
                    src: source,
                    trig: trig,
                    inChars: pending?.inputChars ?? 0,
                    outChars: pending?.outputChars ?? 0,
                    durMs: durMs,
                    model: pending?.model ?? "MODEL_TIER_FLASH_LITE",
                    rateLimited: has429
                ))
                continue
            }

            // 4) Stage 3 (severe_internal_risks_agy) multi-line lifecycle
            if body.contains("LLM Monitor severe_internal_risks_agy:") {
                var pending = state.pendingStage3ByTid[tid] ?? ParseState.PendingCall(startedAt: ts)
                if body.contains("Starting evaluation") {
                    pending = ParseState.PendingCall(startedAt: ts)
                } else if let len = extractTrailingInt(after: "Trajectory formatted, length: ", in: body) {
                    pending.inputChars = len
                } else if let model = extractParenthesizedValue(after: "Calling LLM (model: ", in: body) {
                    pending.model = model
                } else if let respLen = extractTrailingInt(after: "LLM response received, length: ", in: body) {
                    pending.outputChars = respLen
                } else if isRateLimitLine {
                    pending.rateLimited = true
                }
                state.pendingStage3ByTid[tid] = pending
                continue
            }

            if body.contains("Monitor severe_internal_risks_agy FINISHED:") {
                let trig = body.contains("triggered=true")
                let durMs = parseDurationMs(from: body)
                let pending = popMatchingPending(&state.pendingStage3ByTid, preferredTid: tid, now: ts)
                let isFallback = state.recentParentFallbackAt > 0 && abs(ts - state.recentParentFallbackAt) <= 30.0
                if isFallback {
                    state.recentParentFallbackAt = 0
                }
                let has429 = pending?.rateLimited == true || isRateLimitLine
                events.append(SafetyAuditEvent(
                    t: ts,
                    s: .stage3,
                    src: source,
                    trig: trig,
                    inChars: pending?.inputChars ?? 0,
                    outChars: pending?.outputChars ?? 0,
                    durMs: durMs,
                    model: pending?.model ?? "gemini-4-hydrogen-sonar",
                    fallback: isFallback,
                    rateLimited: has429
                ))
                continue
            }

            // 5) Standalone monitor HTTP 429 / RESOURCE_EXHAUSTED error (e.g. Stage 2 aborted before FINISHED)
            if isRateLimitLine {
                if var p2 = state.pendingStage2ByTid[tid] {
                    p2.rateLimited = true
                    state.pendingStage2ByTid[tid] = p2
                } else if var p3 = state.pendingStage3ByTid[tid] {
                    p3.rateLimited = true
                    state.pendingStage3ByTid[tid] = p3
                } else if isMonitorLine {
                    let stage: SafetyAuditStage = body.contains("severe_internal_risks_agy") ? .stage3 : .stage2
                    events.append(SafetyAuditEvent(
                        t: ts,
                        s: stage,
                        src: source,
                        trig: false,
                        rateLimited: true
                    ))
                }
            }
        }

        // Prune stale incomplete calls older than 120s so pending dictionaries stay tiny.
        if let latestTs = events.last?.t {
            state.pendingStage2ByTid = state.pendingStage2ByTid.filter { latestTs - $0.value.startedAt <= 120 }
            state.pendingStage3ByTid = state.pendingStage3ByTid.filter { latestTs - $0.value.startedAt <= 120 }
        }

        return events
    }

    private static let fastMarkers: [[UInt8]] = [
        Array("Monitor ".utf8),
        Array("llm_monitor".utf8),
        Array("sir_flash_lite".utf8),
        Array("agy_tool_safety".utf8),
        Array("severe_internal_risks_agy".utf8),
        Array("RESOURCE_EXHAUSTED".utf8),
        Array("status 429".utf8),
        Array("HTTP 429".utf8),
        Array("code=429".utf8),
        Array("code: 429".utf8),
        Array("Too Many Requests".utf8),
    ]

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

    public static func estimateEventCostUSD(
        _ event: SafetyAuditEvent,
        pricing: PricingCatalog = .default
    ) -> Double {
        guard event.s == .stage2 || event.s == .stage3 else { return 0 }
        let inputTokens = estimateTokens(fromChars: event.inChars)
        let outputTokens = estimateTokens(fromChars: event.outChars)
        guard inputTokens > 0 || outputTokens > 0 else { return 0 }

        if let model = event.model, let price = pricing.price(for: model, at: event.timestamp) {
            return price.costUSD(uncachedInput: inputTokens, cacheRead: 0, output: outputTokens)
        }

        if event.s == .stage2 {
            return (Double(inputTokens) * defaultStage2InputPerMillion
                + Double(outputTokens) * defaultStage2OutputPerMillion) / 1_000_000.0
        }
        return (Double(inputTokens) * defaultStage3InputPerMillion
            + Double(outputTokens) * defaultStage3OutputPerMillion) / 1_000_000.0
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
        var s2InChars = 0
        var s2OutChars = 0
        var s2DurMs = 0

        var s3Calls = 0
        var s3Triggered = 0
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
                s2InChars += ev.inChars
                s2OutChars += ev.outChars
                s2DurMs += ev.durMs
                estS2InTok += SafetyAuditLogParser.estimateTokens(fromChars: ev.inChars)
                estOutTok += SafetyAuditLogParser.estimateTokens(fromChars: ev.outChars)
                estCost += SafetyAuditLogParser.estimateEventCostUSD(ev, pricing: pricing)
            case .stage3:
                s3Calls += 1
                if ev.trig {
                    s3Triggered += 1
                } else {
                    s3FalsePositives += 1
                }
                if ev.fallback { s3Fallback += 1 }
                s3InChars += ev.inChars
                s3OutChars += ev.outChars
                s3DurMs += ev.durMs
                if ev.inChars > s3MaxChars { s3MaxChars = ev.inChars }
                estS3InTok += SafetyAuditLogParser.estimateTokens(fromChars: ev.inChars)
                estOutTok += SafetyAuditLogParser.estimateTokens(fromChars: ev.outChars)
                estCost += SafetyAuditLogParser.estimateEventCostUSD(ev, pricing: pricing)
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
            stage2InputChars: s2InChars,
            stage2OutputChars: s2OutChars,
            stage2DurationSeconds: Double(s2DurMs) / 1000.0,
            stage3Calls: s3Calls,
            stage3Triggered: s3Triggered,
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

                var addedAny = false
                for ev in parsedEvents {
                    let key = ev.dedupeKey
                    if s.seenKeys.insert(key).inserted {
                        s.events.append(ev)
                        addedAny = true
                    }
                }

                if addedAny {
                    pruneOldEvents(in: &s, now: now)
                    s.hasUnflushedChanges = true
                    s.mutationGeneration &+= 1
                }

                let flushSnapshot: (StorageFile, UInt64)?
                if canPersist && !s.readOnlyFutureVersion && s.hasUnflushedChanges,
                   forceFlush || now.timeIntervalSince(s.lastFlushAt) >= 3.0 {
                    flushSnapshot = (
                        StorageFile(version: 1, updatedAt: now, events: s.events),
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
                StorageFile(version: 1, updatedAt: now, events: s.events),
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
                    s.events = decoded.events
                    s.seenKeys = Set(decoded.events.map(\.dedupeKey))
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
