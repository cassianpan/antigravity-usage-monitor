import Darwin
import Foundation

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
        self.t = (t * 1000.0).rounded() / 1000.0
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

    /// Stable deduplication key across log re-reads / truncations.
    var dedupeKey: String {
        let ms = Int64((t * 1000.0).rounded())
        return "\(src.rawValue)|\(s.rawValue)|\(ms)|\(inChars)|\(outChars)|\(durMs)|\(trig ? 1 : 0)|\(fallback ? 1 : 0)|\(rateLimited ? 1 : 0)"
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
        guard let rawModel, !rawModel.isEmpty else { return false }
        let key = PricingCatalog.normalizePricingKey(rawModel)
        return key.hasPrefix("gemini 4")
            || key.contains("gemini 4")
            || key.contains("neon")
            || key.contains("hydrogen")
            || key.contains("carbon")
            || key.contains("argon")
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
        let refYear = calendar.component(.year, from: referenceDate)
        let refMonth = calendar.component(.month, from: referenceDate)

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

            guard let header = parseGlogHeader(line, refYear: refYear, refMonth: refMonth, calendar: calendar) else {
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
        refYear: Int,
        refMonth: Int,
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
            let fracStr = String(secParts[1])
            let denom = pow(10.0, Double(fracStr.count))
            fracSeconds = (Double(fracStr) ?? 0) / max(1.0, denom)
        } else {
            fracSeconds = 0
        }

        var year = refYear
        if month > refMonth + 1 {
            year -= 1
        } else if refMonth == 12 && month == 1 {
            year += 1
        }

        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        guard let baseDate = calendar.date(from: comps) else { return nil }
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
        return max(0, Int((totalSeconds * 1000.0).rounded()))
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
        return Int((Double(chars) / charsPerToken).rounded())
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
    private let calendar: Calendar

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
            if earliestDate == nil || d < earliestDate! {
                earliestDate = d
            }
            if ev.t >= fiveHourEpoch { fiveHourEvents.append(ev) }
            if ev.t >= todayEpoch { todayEvents.append(ev) }
            if ev.t >= weekEpoch { weekEvents.append(ev) }
            if ev.t >= monthEpoch { monthEvents.append(ev) }

            if ev.s == .stage2 || ev.s == .stage3 {
                if lastCloudAuditAt == nil || d > lastCloudAuditAt! {
                    lastCloudAuditAt = d
                }
            }
            if ev.s == .stage3 {
                if lastStage3At == nil || d > lastStage3At! {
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
public final class SafetyAuditMonitor: @unchecked Sendable {
    private struct StorageFile: Codable {
        var version: Int
        var updatedAt: Date
        var events: [SafetyAuditEvent]
    }

    private struct VersionProbe: Decodable {
        let version: Int
    }

    private struct FileCursor {
        var inode: UInt64
        var byteOffset: UInt64
        var mtimeSec: Int
        var mtimeNsec: Int
        var headFingerprint: UInt64
        var parseState: SafetyAuditLogParser.ParseState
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

    private let lock = NSLock()
    private let aggregator: SafetyAuditAggregator
    private let retentionDays: Double = 60.0

    private var cursors: [String: FileCursor] = [:]
    private var events: [SafetyAuditEvent] = []
    private var seenKeys: Set<String> = []
    private var loadedLedger = false
    private var readOnlyFutureVersion = false
    private var hasUnflushedChanges = false
    private var lastFlushAt: Date = .distantPast
    private var lastCLIDirScanAt: Date = .distantPast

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
        lock.lock()
        defer { lock.unlock() }

        let canPersist = loadLedgerIfNeeded(now: now)
        var addedAny = false

        if scanLogFile(url: desktopLogURL, source: .desktop, now: now) {
            addedAny = true
        }

        if includeCLIDirectory || now.timeIntervalSince(lastCLIDirScanAt) >= 20.0 {
            lastCLIDirScanAt = now
            if scanCLILogDirectory(now: now) {
                addedAny = true
            }
        }

        if addedAny {
            pruneOldEvents(now: now)
            hasUnflushedChanges = true
        }

        if canPersist && !readOnlyFutureVersion && hasUnflushedChanges {
            if forceFlush || now.timeIntervalSince(lastFlushAt) >= 3.0 {
                saveLedger(now: now)
            }
        }

        return aggregator.aggregate(
            events: events,
            now: now,
            officialFiveHourResetTime: officialFiveHourResetTime,
            officialWeeklyResetTime: officialWeeklyResetTime,
            billingDay: billingDay
        )
    }

    public func flush(now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard loadedLedger && !readOnlyFutureVersion && hasUnflushedChanges else { return }
        saveLedger(now: now)
    }

    private func scanCLILogDirectory(now: Date) -> Bool {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: cliLogDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }

        let cutoff = now.addingTimeInterval(-14 * 24 * 3600)
        var added = false

        for url in entries {
            let name = url.lastPathComponent
            guard name.hasSuffix(".log"),
                  (name.hasPrefix("cli-") || name.hasPrefix("acp-server-")) else {
                continue
            }
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  vals.isRegularFile == true else {
                continue
            }
            if let mtime = vals.contentModificationDate, mtime < cutoff {
                continue
            }
            if scanLogFile(url: url, source: .cli, now: now) {
                added = true
            }
        }

        return added
    }

    private func scanLogFile(url: URL, source: SafetyAuditSource, now: Date) -> Bool {
        let path = url.path
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return false }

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
            parseState: .init()
        )

        if cursor.inode == inode && cursor.byteOffset == fileSize
            && cursor.mtimeSec == mtimeSec && cursor.mtimeNsec == mtimeNsec {
            return false
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }

        let currentHeadFingerprint = Self.readHeadFingerprint(handle: handle)

        let wasRewritten = cursor.inode != inode
            || fileSize < cursor.byteOffset
            || (cursor.byteOffset > 0 && cursor.headFingerprint != currentHeadFingerprint)

        if wasRewritten {
            cursor = FileCursor(
                inode: inode,
                byteOffset: 0,
                mtimeSec: mtimeSec,
                mtimeNsec: mtimeNsec,
                headFingerprint: currentHeadFingerprint,
                parseState: .init()
            )
        }

        guard fileSize > cursor.byteOffset else {
            cursor.mtimeSec = mtimeSec
            cursor.mtimeNsec = mtimeNsec
            cursor.headFingerprint = currentHeadFingerprint
            cursors[path] = cursor
            return false
        }

        do {
            try handle.seek(toOffset: cursor.byteOffset)
        } catch {
            return false
        }

        let refDate = Date(timeIntervalSince1970: TimeInterval(mtimeSec))
        let chunkSize = 1_048_576
        var offset = cursor.byteOffset
        var parseState = cursor.parseState
        var added = false

        while offset < fileSize {
            let remaining = Int(min(UInt64(chunkSize), fileSize - offset))
            guard remaining > 0 else { break }
            guard let data = try? handle.read(upToCount: remaining), !data.isEmpty else { break }
            offset += UInt64(data.count)
            let text = String(decoding: data, as: UTF8.self)
            let parsed = SafetyAuditLogParser.parseChunk(
                text,
                source: source,
                referenceDate: refDate,
                state: &parseState
            )
            for ev in parsed {
                let key = ev.dedupeKey
                if seenKeys.insert(key).inserted {
                    events.append(ev)
                    added = true
                }
            }
        }

        cursor.byteOffset = offset
        cursor.mtimeSec = mtimeSec
        cursor.mtimeNsec = mtimeNsec
        cursor.headFingerprint = currentHeadFingerprint
        cursor.parseState = parseState
        cursors[path] = cursor
        return added
    }

    /// Computes a fast FNV-1a 64-bit hash over the first 256 bytes of a log file
    /// to detect same-inode truncations/overwrites even when the rewritten file grows larger than the old offset.
    private static func readHeadFingerprint(handle: FileHandle) -> UInt64 {
        do {
            try handle.seek(toOffset: 0)
            guard let head = try handle.read(upToCount: 256), !head.isEmpty else {
                return 0
            }
            var hash: UInt64 = 14_695_981_039_346_656_037
            for byte in head {
                hash ^= UInt64(byte)
                hash &*= 1_099_511_628_211
            }
            return hash
        } catch {
            return 0
        }
    }

    private func pruneOldEvents(now: Date) {
        let cutoff = now.timeIntervalSince1970 - retentionDays * 86_400.0
        guard events.contains(where: { $0.t < cutoff }) else { return }
        events.removeAll { $0.t < cutoff }
        seenKeys = Set(events.map(\.dedupeKey))
    }

    private func loadLedgerIfNeeded(now: Date) -> Bool {
        if loadedLedger { return true }

        var st = stat()
        if lstat(ledgerURL.path, &st) != 0 {
            if errno == ENOENT {
                loadedLedger = true
                return true
            }
            return false
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            return false
        }

        guard let data = try? Data(contentsOf: ledgerURL) else {
            return false
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(StorageFile.self, from: data) {
            if decoded.version == 1 {
                self.events = decoded.events
                self.seenKeys = Set(decoded.events.map(\.dedupeKey))
                self.loadedLedger = true
                return true
            }
            if decoded.version > 1 {
                self.readOnlyFutureVersion = true
                self.loadedLedger = true
                return false
            }
        } else if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data), probe.version > 1 {
            self.readOnlyFutureVersion = true
            self.loadedLedger = true
            return false
        }

        let backupURL = URL(fileURLWithPath: "\(ledgerURL.path).corrupt-\(Int(now.timeIntervalSince1970)).bak")
        try? FileManager.default.moveItem(at: ledgerURL, to: backupURL)
        loadedLedger = true
        return true
    }

    private func saveLedger(now: Date) {
        let payload = StorageFile(version: 1, updatedAt: now, events: events)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(payload) else { return }

        let fm = FileManager.default
        let dir = ledgerURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        var st = stat()
        if lstat(ledgerURL.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
            return
        }

        do {
            try data.write(to: ledgerURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ledgerURL.path)
            lastFlushAt = now
            hasUnflushedChanges = false
        } catch {
            // Retain dirty flag for next flush cycle.
        }
    }
}
