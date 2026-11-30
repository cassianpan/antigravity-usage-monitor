import Darwin
import Foundation

public struct QuotaEvaluator: Sendable {
    public static let maxSnapshotBytes: Int64 = 2 * 1024 * 1024
    public let staleThresholdSeconds: TimeInterval

    public init(staleThresholdSeconds: TimeInterval = 30 * 60) {
        self.staleThresholdSeconds = staleThresholdSeconds
    }

    public func loadSnapshot(from url: URL) -> StatusLineSnapshot? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard st.st_size >= 0 && st.st_size <= Self.maxSnapshotBytes else { return nil }

        var data = Data()
        if st.st_size > 0 {
            data.reserveCapacity(Int(st.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                if Int64(data.count + n) > Self.maxSnapshotBytes {
                    return nil
                }
                data.append(buffer, count: n)
            } else if n == 0 {
                break
            } else {
                if errno == EINTR { continue }
                return nil
            }
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let timestamp = try? container.decode(Double.self), timestamp.isFinite {
                return Date(timeIntervalSince1970: timestamp)
            }
            if let string = try? container.decode(String.self), let date = ISO8601DateParser.parse(string) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date format")
        }

        guard let parsed = try? decoder.decode(StatusLineSnapshot.self, from: data) else {
            return nil
        }

        if parsed.capturedAt != nil {
            return parsed
        }

        let mtime = Date(
            timeIntervalSince1970: Double(st.st_mtimespec.tv_sec)
                + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        )
        return StatusLineSnapshot(
            conversationId: parsed.conversationId,
            conversationTitle: parsed.conversationTitle,
            model: parsed.model,
            version: parsed.version,
            contextWindow: parsed.contextWindow,
            quota: parsed.quota,
            agentState: parsed.agentState,
            planTier: parsed.planTier,
            email: parsed.email,
            cost: parsed.cost,
            capturedAt: mtime
        )
    }

    public func evaluate(snapshot: StatusLineSnapshot?, now: Date = Date(), zh: Bool = true) -> OfficialQuotaReport {
        guard let snapshot else {
            return OfficialQuotaReport()
        }

        let capturedAt = snapshot.capturedAt ?? now
        let age = max(0, now.timeIntervalSince(capturedAt))
        let isStale = age > staleThresholdSeconds

        var evaluatedBuckets: [QuotaBucketEvaluation] = []
        if let quotaMap = snapshot.quota {
            for (bucketId, rawBucket) in quotaMap {
                let kind = Self.classifyWindow(bucketId: bucketId, resetInSeconds: rawBucket.resetInSeconds)
                let resetDate = Self.resolveResetDate(rawBucket: rawBucket, capturedAt: capturedAt)
                let remainingSeconds: TimeInterval?
                let isResetElapsed: Bool

                if let resetDate {
                    let delta = resetDate.timeIntervalSince(now)
                    isResetElapsed = delta <= 0
                    remainingSeconds = max(0, delta)
                } else {
                    isResetElapsed = false
                    remainingSeconds = nil
                }

                // Decision D5: When reset time elapses, drop used fraction to 0 locally.
                let rawRemaining = Self.clamp01(rawBucket.remainingFraction ?? 1.0)
                let effectiveRemaining = isResetElapsed ? 1.0 : rawRemaining
                let effectiveUsed = isResetElapsed ? 0.0 : Self.clamp01(1.0 - rawRemaining)

                let pace = Self.computeSafeLine(
                    windowKind: kind,
                    resetDate: resetDate,
                    now: now,
                    isResetElapsed: isResetElapsed
                )

                evaluatedBuckets.append(
                    QuotaBucketEvaluation(
                        bucketId: bucketId,
                        displayName: Self.displayName(for: bucketId, kind: kind, zh: zh),
                        windowKind: kind,
                        usedFraction: effectiveUsed,
                        remainingFraction: effectiveRemaining,
                        safeLineFraction: pace?.fraction,
                        isPaceSettling: pace?.settling ?? false,
                        resetTime: resetDate,
                        remainingSecondsUntilReset: remainingSeconds,
                        isResetElapsed: isResetElapsed,
                        isDisabled: rawBucket.disabled ?? false
                    )
                )
            }
        }

        evaluatedBuckets.sort { lhs, rhs in
            let order: (QuotaWindowKind) -> Int = { kind in
                switch kind {
                case .fiveHour: return 0
                case .weekly: return 1
                case .other: return 2
                }
            }
            if order(lhs.windowKind) != order(rhs.windowKind) {
                return order(lhs.windowKind) < order(rhs.windowKind)
            }
            // Prefer Gemini primary buckets ahead of 3P / other buckets.
            let lhsGemini = lhs.bucketId.lowercased().contains("gemini")
            let rhsGemini = rhs.bucketId.lowercased().contains("gemini")
            if lhsGemini != rhsGemini {
                return lhsGemini
            }
            return lhs.bucketId < rhs.bucketId
        }

        let primaryFiveHour = evaluatedBuckets.first(where: { $0.windowKind == .fiveHour && !$0.isDisabled })
            ?? evaluatedBuckets.first(where: { $0.windowKind == .fiveHour })
        let primaryWeekly = evaluatedBuckets.first(where: { $0.windowKind == .weekly && !$0.isDisabled })
            ?? evaluatedBuckets.first(where: { $0.windowKind == .weekly })

        return OfficialQuotaReport(
            buckets: evaluatedBuckets,
            primaryFiveHour: primaryFiveHour,
            primaryWeekly: primaryWeekly,
            snapshotCapturedAt: capturedAt,
            isStale: isStale,
            staleAgeSeconds: age,
            activeModelName: snapshot.model?.displayName ?? snapshot.model?.id,
            contextWindow: snapshot.contextWindow,
            conversationTitle: snapshot.conversationTitle,
            agentState: snapshot.agentState,
            planTier: snapshot.planTier,
            email: snapshot.email,
            sessionCostUSD: snapshot.cost?.totalUSD
        )
    }

    public static func classifyWindow(bucketId: String, resetInSeconds: Int?) -> QuotaWindowKind {
        let lower = bucketId.lowercased()
        if lower.contains("5h") || lower.contains("5-hour") || lower.contains("five_hour") || lower.contains("five-hour") || lower.contains("session") || lower.contains("rolling") {
            return .fiveHour
        }
        if lower.contains("week") || lower.contains("7d") || lower.contains("7-day") {
            return .weekly
        }
        if let seconds = resetInSeconds {
            if seconds > 0 && seconds <= 6 * 3600 {
                return .fiveHour
            }
            if seconds > 24 * 3600 && seconds <= 8 * 24 * 3600 {
                return .weekly
            }
        }
        return .other
    }

    /// First 10% (30 minutes) of a 5-hour window is treated as a settling phase
    /// so initial bursts do not trigger false over-pace warnings (matching claude-usage-monitor).
    public static let fiveHourSettlingShare: Double = 0.1

    public static func computeSafeLine(
        windowKind: QuotaWindowKind,
        resetDate: Date?,
        now: Date,
        isResetElapsed: Bool
    ) -> (fraction: Double, settling: Bool)? {
        guard !isResetElapsed, let resetDate, let duration = windowKind.durationSeconds else {
            return nil
        }

        let windowStart = resetDate.addingTimeInterval(-duration)
        let elapsed = now.timeIntervalSince(windowStart)
        guard elapsed >= 0 else { return (0, windowKind == .fiveHour) }

        switch windowKind {
        case .fiveHour:
            let frac = clamp01(elapsed / duration)
            let settling = elapsed < duration * fiveHourSettlingShare
            return (frac, settling)
        case .weekly:
            // Mirrors claude-usage-monitor: weekly safe line advances 1/7 per elapsed day.
            let dayIndex = min(7.0, floor(elapsed / (24 * 3600)) + 1.0)
            return (clamp01(dayIndex / 7.0), false)
        case .other:
            return nil
        }
    }

    private static func resolveResetDate(rawBucket: StatusLineQuotaBucket, capturedAt: Date) -> Date? {
        // Antigravity uses Unix epoch ("1970-01-01T00:00:00Z") with reset_in_seconds = 0
        // for inactive/unused quota buckets (e.g. 3P models not used yet in the cycle).
        let minValidTimestamp: TimeInterval = 946_684_800 // 2000-01-01T00:00:00Z
        if let resetTime = rawBucket.resetTime,
           let parsed = ISO8601DateParser.parse(resetTime),
           parsed.timeIntervalSince1970 >= minValidTimestamp {
            return parsed
        }
        if let seconds = rawBucket.resetInSeconds, seconds > 0 {
            return capturedAt.addingTimeInterval(TimeInterval(seconds))
        }
        return nil
    }

    public static func displayName(for bucketId: String, kind: QuotaWindowKind, zh: Bool = true) -> String {
        let lower = bucketId.lowercased()
        let group: String
        if lower.contains("gemini") {
            group = "Gemini"
        } else if lower.contains("3p") || lower.contains("third") {
            group = zh ? "第三方模型" : "3P Models"
        } else if lower.contains("claude") {
            group = "Claude"
        } else if lower.contains("gpt") {
            group = "GPT"
        } else {
            group = bucketId
                .replacingOccurrences(of: "-5h", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: "-weekly", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .trimmingCharacters(in: .whitespaces)
                .capitalized
        }

        switch kind {
        case .fiveHour:
            return zh ? "5 小时 · \(group)" : "5h · \(group)"
        case .weekly:
            return zh ? "本周 · \(group)" : "Weekly · \(group)"
        case .other:
            return group
        }
    }

    public static func clamp01(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return max(0.0, min(1.0, value))
    }
}
