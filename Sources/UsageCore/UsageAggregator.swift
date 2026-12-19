import Foundation

public struct UsageAggregator: Sendable {
    private let pricing: PricingCatalog
    private let calendar: Calendar

    public init(pricing: PricingCatalog = .default, calendar: Calendar = .current) {
        self.pricing = pricing
        self.calendar = calendar
    }

    public func aggregate(
        records: [TranscriptRecord],
        conversationCount: Int,
        now: Date = Date(),
        officialFiveHourResetTime: Date? = nil,
        officialWeeklyResetTime: Date? = nil,
        billingDay: Int? = nil,
        topology: [String: ConversationTopologyNode] = [:],
        evidenceByConversationId: [String: [TurnEvidenceKey: TurnTelemetryEvidence]] = [:],
        switchSignalsByConversationId: [String: [TurnEvidenceKey: TurnSwitchSignal]] = [:],
        evidenceRevision: Int = 0,
        conversationTitles: [String: String] = [:],
        includeRoutingAnalysis: Bool = true,
        catalog: CompiledModelCatalog? = nil
    ) -> LocalUsageReport {
        // Capture a single immutable catalog snapshot for this entire aggregation pass so pricing,
        // quota family classification, key normalization, and routing analysis never tear mid-update.
        let activeCatalog = catalog ?? pricing.resolveSnapshot()
        let startOfToday = calendar.startOfDay(for: now)
        let fiveHoursAgo: Date
        if let reset5h = officialFiveHourResetTime, reset5h > now {
            fiveHoursAgo = reset5h.addingTimeInterval(-5 * 3600)
        } else {
            fiveHoursAgo = now.addingTimeInterval(-5 * 3600)
        }

        let weekSeconds: TimeInterval = 7 * 24 * 3600
        let weekStart: Date
        let weekEnd: Date
        if let reset = officialWeeklyResetTime {
            let nextReset: Date
            if reset > now {
                nextReset = reset
            } else {
                let elapsed = now.timeIntervalSince(reset)
                let rawSteps = floor(elapsed / weekSeconds) + 1.0
                let steps = rawSteps.isFinite && rawSteps >= 1.0 ? rawSteps : 1.0
                var candidate = reset.addingTimeInterval(steps * weekSeconds)
                while candidate <= now {
                    candidate = candidate.addingTimeInterval(weekSeconds)
                }
                nextReset = candidate
            }
            weekStart = nextReset.addingTimeInterval(-weekSeconds)
            weekEnd = nextReset.addingTimeInterval(-1)
        } else {
            weekStart = now.addingTimeInterval(-weekSeconds)
            weekEnd = now
        }
        let weekPeriod = makePeriodInfo(start: weekStart, end: weekEnd, now: now, fallbackTotalDays: 7)

        let monthBounds = resolveBillingMonthBounds(
            now: now,
            billingDay: billingDay,
            clockReference: officialWeeklyResetTime
        )
        let monthPeriod = monthBounds.map {
            makePeriodInfo(start: $0.start, end: $0.end, now: now, fallbackTotalDays: 30)
        }

        let todayRecords = records.filter { $0.timestamp >= startOfToday && $0.timestamp <= now }
        let fiveHourRecords = records.filter { $0.timestamp >= fiveHoursAgo && $0.timestamp <= now }
        let weekRecords = records.filter { $0.timestamp >= weekStart && $0.timestamp <= now }
        let trailing7dStart = now.addingTimeInterval(-weekSeconds)
        let trailing7dRecords = records.filter { $0.timestamp >= trailing7dStart && $0.timestamp <= now }
        let monthStartForRecords = monthBounds?.start ?? now.addingTimeInterval(-30 * 24 * 3600)
        let monthRecords = records.filter { $0.timestamp >= monthStartForRecords && $0.timestamp <= now }

        let todaySummary = summarize(todayRecords, catalog: activeCatalog)
        let fiveHourSummary = summarize(fiveHourRecords, catalog: activeCatalog)
        let weekSummary = summarize(weekRecords, catalog: activeCatalog)
        let trailing7dSummary = summarize(trailing7dRecords, catalog: activeCatalog)
        let monthSummary = summarize(monthRecords, catalog: activeCatalog)
        let allTimeSummary = summarize(records, catalog: activeCatalog)
        let earliestDate = records.map(\.timestamp).min()
        let todayByModel = summarizeByModel(todayRecords, topology: topology, catalog: activeCatalog)
        let byModel = summarizeByModel(weekRecords, topology: topology, catalog: activeCatalog)
        let monthByModel = summarizeByModel(monthRecords, topology: topology, catalog: activeCatalog)
        let dailyTrend = buildDailyTrend(records: records, now: now, days: 14, catalog: activeCatalog)
        let outputSpeed = estimateOutputSpeed(records: records, now: now, catalog: activeCatalog)

        var sessionRoutingHealth: [String: SessionRoutingHealth] = [:]
        var sessionRoutingEvents: [String: [RoutingEvent]] = [:]
        var hardAlertCandidates: [RoutingAnomalyDetector.RoutingAlertCandidate] = []
        var recentRoutingAnomalies: [RoutingAnomalyDetector.RoutingAlertCandidate] = []
        var routingSummary: DashboardRoutingSummary? = nil

        if includeRoutingAnalysis {
            let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
            let baselineIndex = RoutingAnomalyDetector.buildModelBaselineIndex(
                allRecords: records,
                nowMs: nowMs,
                evidenceByConversationId: evidenceByConversationId,
                catalog: activeCatalog
            )
            var recordsByConv: [String: [TranscriptRecord]] = [:]
            var lastUpdatedMsByConv: [String: Int64] = [:]
            for rec in records {
                recordsByConv[rec.conversationId, default: []].append(rec)
                let tsMs = Int64((rec.timestamp.timeIntervalSince1970 * 1000.0).rounded())
                if let existing = lastUpdatedMsByConv[rec.conversationId] {
                    if tsMs > existing { lastUpdatedMsByConv[rec.conversationId] = tsMs }
                } else {
                    lastUpdatedMsByConv[rec.conversationId] = tsMs
                }
            }

            sessionRoutingHealth.reserveCapacity(recordsByConv.count)
            var summaryInputs: [(conversationId: String, title: String, lastUpdatedMs: Int64, health: SessionRoutingHealth)] = []
            summaryInputs.reserveCapacity(recordsByConv.count)

            for (cid, convRecords) in recordsByConv {
                let analysis = RoutingAnomalyDetector.analyzeSessionRouting(
                    conversationId: cid,
                    records: convRecords,
                    evidenceByKey: evidenceByConversationId[cid],
                    switchSignalsByKey: switchSignalsByConversationId[cid],
                    baselineIndex: baselineIndex,
                    evidenceRevision: evidenceRevision,
                    catalog: activeCatalog
                )
                sessionRoutingHealth[cid] = analysis.health
                let rawTitle = conversationTitles[cid]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let resolvedTitle = rawTitle.isEmpty ? String(cid.prefix(8)) : rawTitle
                summaryInputs.append((
                    conversationId: cid,
                    title: resolvedTitle,
                    lastUpdatedMs: lastUpdatedMsByConv[cid] ?? 0,
                    health: analysis.health
                ))
                let recentCutoffMs = nowMs - 24 * 3600 * 1000
                var anomalyEvents: [RoutingEvent] = []
                for ev in analysis.events {
                    if ev.severity == .hard {
                        anomalyEvents.append(ev)
                        let cand = RoutingAnomalyDetector.RoutingAlertCandidate(
                            conversationId: cid,
                            title: resolvedTitle,
                            event: ev
                        )
                        hardAlertCandidates.append(cand)
                        if ev.anchorTimestampMs >= recentCutoffMs {
                            recentRoutingAnomalies.append(cand)
                        }
                    } else if ev.severity == .suspected {
                        anomalyEvents.append(ev)
                        if ev.anchorTimestampMs >= recentCutoffMs {
                            recentRoutingAnomalies.append(RoutingAnomalyDetector.RoutingAlertCandidate(
                                conversationId: cid,
                                title: resolvedTitle,
                                event: ev
                            ))
                        }
                    }
                }
                if !anomalyEvents.isEmpty {
                    sessionRoutingEvents[cid] = anomalyEvents
                }
            }
            let sortCandidates: (RoutingAnomalyDetector.RoutingAlertCandidate, RoutingAnomalyDetector.RoutingAlertCandidate) -> Bool = { lhs, rhs in
                if lhs.event.anchorTimestampMs != rhs.event.anchorTimestampMs {
                    return lhs.event.anchorTimestampMs < rhs.event.anchorTimestampMs
                }
                if lhs.conversationId != rhs.conversationId {
                    return lhs.conversationId < rhs.conversationId
                }
                return lhs.event.turnIndex < rhs.event.turnIndex
            }
            hardAlertCandidates.sort(by: sortCandidates)
            recentRoutingAnomalies.sort(by: sortCandidates)
            routingSummary = RoutingAnomalyDetector.summarizeDashboardRouting(
                sessions: summaryInputs,
                nowMs: nowMs
            )
        }

        return LocalUsageReport(
            today: todaySummary,
            fiveHour: fiveHourSummary,
            week: weekSummary,
            month: monthSummary,
            allTime: allTimeSummary,
            earliestRecordDate: earliestDate,
            weekPeriod: weekPeriod,
            monthPeriod: monthPeriod,
            outputSpeed: outputSpeed,
            byModel: byModel,
            todayByModel: todayByModel,
            monthByModel: monthByModel,
            dailyTrend: dailyTrend,
            conversationCount: conversationCount,
            updatedAt: now,
            trailing7dCostUSD: trailing7dSummary.estimatedCostUSD,
            trailing7dTokens: trailing7dSummary.totalTokens,
            routingSummary: routingSummary,
            sessionRoutingHealth: sessionRoutingHealth,
            sessionRoutingEvents: sessionRoutingEvents,
            hardRoutingAlertCandidates: hardAlertCandidates,
            recentRoutingAnomalies: recentRoutingAnomalies
        )
    }

    /// Projects monthly spend strictly by current run-rate (never scaled from weekly quota cap).
    /// During the first 3 exact elapsed days, uses trailing 7×24h daily average when available.
    public static func projectMonth(
        summary: UsageWindowSummary,
        period: BillingPeriodInfo?,
        trailing7dCostUSD: Double,
        trailing7dTokens: Int
    ) -> SpendProjection? {
        guard let period,
              period.totalDays > 0,
              period.elapsedDaysExact.isFinite,
              summary.estimatedCostUSD.isFinite else {
            return nil
        }

        let total = Double(period.totalDays)
        let elapsed = min(total, max(0.0, period.elapsedDaysExact))
        let remDays = max(0.0, total - elapsed)

        func safeTokens(_ raw: Double) -> Int {
            guard raw.isFinite else { return 0 }
            return Int(max(0.0, min(Double(Int.max / 2), raw.rounded())))
        }

        if elapsed >= 3.0 {
            guard summary.estimatedCostUSD > 0 else { return nil }
            let dailyCost = summary.estimatedCostUSD / elapsed
            let dailyTok = Double(summary.totalTokens) / elapsed
            let projCost = dailyCost * total
            let projTok = dailyTok * total
            guard projCost.isFinite else { return nil }
            return SpendProjection(
                costUSD: projCost,
                tokens: safeTokens(projTok),
                remainingCostUSD: max(0.0, projCost - summary.estimatedCostUSD),
                isRunRate: true
            )
        }

        if trailing7dCostUSD.isFinite && trailing7dCostUSD > 0 {
            let dailyCost = trailing7dCostUSD / 7.0
            let dailyTok = Double(max(0, trailing7dTokens)) / 7.0
            let projCost = summary.estimatedCostUSD + dailyCost * remDays
            let projTok = Double(summary.totalTokens) + dailyTok * remDays
            guard projCost.isFinite else { return nil }
            return SpendProjection(
                costUSD: projCost,
                tokens: safeTokens(projTok),
                remainingCostUSD: max(0.0, projCost - summary.estimatedCostUSD),
                isRunRate: true
            )
        }

        guard summary.estimatedCostUSD > 0 else { return nil }
        let denom = max(elapsed, 1.0)
        let scale = total / denom
        let projCost = summary.estimatedCostUSD * scale
        let projTok = Double(summary.totalTokens) * scale
        guard projCost.isFinite else { return nil }
        return SpendProjection(
            costUSD: projCost,
            tokens: safeTokens(projTok),
            remainingCostUSD: max(0.0, projCost - summary.estimatedCostUSD),
            isRunRate: true
        )
    }

    /// Projects weekly spend using calibrated full-week capacity when available (with remaining
    /// scaled by official remaining quota share), falling back to exact-elapsed run-rate.
    public static func projectWeek(
        summary: UsageWindowSummary,
        period: BillingPeriodInfo?,
        calibratedFullWeekCostUSD: Double?,
        calibratedFullWeekTokens: Int?,
        officialWeeklyUsedFraction: Double?,
        officialQuotaIsStale: Bool,
        officialWeeklyResetElapsed: Bool,
        calibrationWeekGeminiCostUSD: Double? = nil
    ) -> SpendProjection? {
        func safeTokens(_ raw: Double) -> Int {
            guard raw.isFinite else { return 0 }
            return Int(max(0.0, min(Double(Int.max / 2), raw.rounded())))
        }

        if let fullCost = calibratedFullWeekCostUSD, fullCost.isFinite, fullCost > 0 {
            let fullTok = max(0, calibratedFullWeekTokens ?? 0)
            let remaining: Double
            if let u = officialWeeklyUsedFraction,
               !officialQuotaIsStale,
               !officialWeeklyResetElapsed,
               u.isFinite,
               u >= 0.0,
               u <= 1.0 {
                remaining = max(0.0, (1.0 - u) * fullCost)
            } else {
                let rawGeminiSpent = calibrationWeekGeminiCostUSD ?? summary.geminiCostUSD
                let geminiSpent = rawGeminiSpent.isFinite ? max(0.0, rawGeminiSpent) : 0.0
                remaining = max(0.0, fullCost - geminiSpent)
            }
            return SpendProjection(
                costUSD: fullCost,
                tokens: fullTok,
                remainingCostUSD: remaining,
                isRunRate: false
            )
        }

        guard let period,
              period.totalDays > 0,
              period.elapsedDaysExact.isFinite,
              summary.estimatedCostUSD.isFinite,
              summary.estimatedCostUSD > 0 else {
            return nil
        }

        let total = Double(period.totalDays)
        let elapsed = min(total, max(0.0, period.elapsedDaysExact))
        let denom = max(elapsed, 1.0)
        let scale = total / denom
        let projCost = summary.estimatedCostUSD * scale
        let projTok = Double(summary.totalTokens) * scale
        guard projCost.isFinite else { return nil }
        return SpendProjection(
            costUSD: projCost,
            tokens: safeTokens(projTok),
            remainingCostUSD: max(0.0, projCost - summary.estimatedCostUSD),
            isRunRate: true
        )
    }

    private func estimateOutputSpeed(
        records: [TranscriptRecord],
        now: Date,
        catalog: CompiledModelCatalog
    ) -> OutputSpeedSnapshot {
        let oneHourAgo = now.addingTimeInterval(-3600)
        let fiveMinutesAgo = now.addingTimeInterval(-300)

        let recent = records
            .filter { $0.timestamp >= oneHourAgo && $0.timestamp <= now && $0.outputTokens > 0 }
            .sorted { $0.timestamp < $1.timestamp }

        guard let latest = recent.last else {
            return OutputSpeedSnapshot()
        }

        let lastAge = max(0, now.timeIntervalSince(latest.timestamp))
        let isActive = lastAge <= 60

        // Prefer exact streaming telemetry when >= 3 exact replies or >= 50% of recent replies carry streamingMs > 0.
        let exactRecords = recent.filter { rec in
            guard let ms = rec.streamingMs, ms > 0 else { return false }
            let rate = Double(rec.outputTokens) / (Double(ms) / 1000.0)
            return rate.isFinite && rate > 0
        }
        let meetsExactThreshold = exactRecords.count >= 3
            || (!exactRecords.isEmpty && exactRecords.count * 2 >= recent.count)

        if meetsExactThreshold {
            var exactSamples: [OutputSpeedSample] = []
            exactSamples.reserveCapacity(exactRecords.count)

            var totalTokens1h = 0.0
            var totalMs1h = 0.0
            var totalTokens5m = 0.0
            var totalMs5m = 0.0
            var ttftSum = 0.0
            var ttftCount = 0

            for (idx, rec) in exactRecords.enumerated() {
                guard let ms = rec.streamingMs, ms > 0 else { continue }
                let rate = Double(rec.outputTokens) / (Double(ms) / 1000.0)
                totalTokens1h += Double(rec.outputTokens)
                totalMs1h += Double(ms)
                if rec.timestamp >= fiveMinutesAgo {
                    totalTokens5m += Double(rec.outputTokens)
                    totalMs5m += Double(ms)
                }
                if let f = rec.ttftMs, f >= 0 {
                    ttftSum += Double(f)
                    ttftCount += 1
                }
                exactSamples.append(OutputSpeedSample(
                    id: idx,
                    timestamp: rec.timestamp,
                    tokensPerSec: rate,
                    outputTokens: rec.outputTokens,
                    modelDisplayName: PricingCatalog.displayName(for: rec.model),
                    ttftMs: rec.ttftMs,
                    isExact: true
                ))
            }

            let weighted5m: Double? = totalMs5m > 0
                ? (totalTokens5m * 1000.0 / totalMs5m)
                : nil
            let weighted1h: Double? = totalMs1h > 0
                ? (totalTokens1h * 1000.0 / totalMs1h)
                : nil
            let avgTtft: Double? = ttftCount > 0 ? (ttftSum / Double(ttftCount)) : nil
            let sparkline = Array(exactSamples.suffix(18).map(\.tokensPerSec))

            return OutputSpeedSnapshot(
                recent5mTokPerSec: weighted5m,
                recent1hTokPerSec: weighted1h,
                recent1hReplyCount: exactSamples.count,
                latestModelName: PricingCatalog.displayName(for: latest.model),
                sparkline: sparkline,
                samples: exactSamples,
                isRecentlyActive: isActive,
                lastResponseAgeSeconds: lastAge,
                isExact: true,
                averageTtftMs: avgTtft,
                exactSampleCount: exactSamples.count
            )
        }

        // Fallback: compute per-turn approximate tok/s within each conversation, then quarantine per-model MAD outliers.
        struct RawSpeedSample {
            let timestamp: Date
            let rate: Double
            let dt: TimeInterval
            let outputTokens: Int
            let modelKey: String
            let modelDisplayName: String
        }

        var rawSamples: [RawSpeedSample] = []
        let byConv = Dictionary(grouping: recent, by: \.conversationId)
        for (_, convRecords) in byConv {
            let sorted = convRecords.sorted { $0.timestamp < $1.timestamp }
            for i in 0..<sorted.count {
                let rec = sorted[i]
                let dt: TimeInterval
                if i > 0 {
                    dt = rec.timestamp.timeIntervalSince(sorted[i - 1].timestamp)
                } else {
                    dt = max(3.0, Double(rec.outputTokens) / 45.0)
                }
                guard dt >= 2.0 && dt <= 90.0 else { continue }
                let rate = Double(rec.outputTokens) / dt
                guard rate.isFinite && rate >= 1.0 && rate <= 400.0 else { continue }
                rawSamples.append(RawSpeedSample(
                    timestamp: rec.timestamp,
                    rate: rate,
                    dt: dt,
                    outputTokens: rec.outputTokens,
                    modelKey: catalog.normalizePricingKey(rec.model),
                    modelDisplayName: PricingCatalog.displayName(for: rec.model)
                ))
            }
        }

        // Per-model MAD outlier quarantine: drop spikes > max(8 * median, median + 12 * MAD) when >= 5 samples exist.
        var modelUpperBound: [String: Double] = [:]
        let groupedByModel = Dictionary(grouping: rawSamples, by: \.modelKey)
        for (modelKey, items) in groupedByModel where items.count >= 5 {
            let rates = items.map(\.rate).sorted()
            let med = Self.median(rates)
            let deviations = rates.map { abs($0 - med) }.sorted()
            let mad = Self.median(deviations)
            modelUpperBound[modelKey] = max(8.0 * med, med + 12.0 * mad)
        }

        var samples: [OutputSpeedSample] = []
        var nextId = 0
        for item in rawSamples.sorted(by: { $0.timestamp < $1.timestamp }) {
            if let bound = modelUpperBound[item.modelKey], item.rate > bound {
                continue
            }
            samples.append(OutputSpeedSample(
                id: nextId,
                timestamp: item.timestamp,
                tokensPerSec: item.rate,
                outputTokens: item.outputTokens,
                modelDisplayName: item.modelDisplayName
            ))
            nextId += 1
        }

        let samples5m = samples.filter { $0.timestamp >= fiveMinutesAgo }
        let avg5m: Double? = samples5m.isEmpty ? nil : (samples5m.map(\.tokensPerSec).reduce(0, +) / Double(samples5m.count))
        let avg1h: Double? = samples.isEmpty ? nil : (samples.map(\.tokensPerSec).reduce(0, +) / Double(samples.count))
        let sparkline = Array(samples.suffix(18).map(\.tokensPerSec))

        return OutputSpeedSnapshot(
            recent5mTokPerSec: avg5m,
            recent1hTokPerSec: avg1h,
            recent1hReplyCount: samples.count,
            latestModelName: PricingCatalog.displayName(for: latest.model),
            sparkline: sparkline,
            samples: samples,
            isRecentlyActive: isActive,
            lastResponseAgeSeconds: lastAge
        )
    }

    private func resolveBillingMonthBounds(now: Date, billingDay: Int?, clockReference: Date?) -> (start: Date, end: Date)? {
        guard let rawDay = billingDay, (1...31).contains(rawDay) else {
            return nil
        }

        let comps = calendar.dateComponents([.year, .month, .day], from: now)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1

        // Align billing clock with official weekly reset clock (matching claude-usage-monitor).
        let clock = clockReference.map { calendar.dateComponents([.hour, .minute, .second], from: $0) }
        let hour = clock?.hour ?? 0
        let minute = clock?.minute ?? 0
        let second = clock?.second ?? 0

        func clampedAnchor(year: Int, month: Int, day: Int) -> Date {
            let firstOfMonth = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? now
            let range = calendar.range(of: .day, in: .month, for: firstOfMonth) ?? 1..<29
            let clampedDay = min(day, range.count)
            return calendar.date(from: DateComponents(
                year: year,
                month: month,
                day: clampedDay,
                hour: hour,
                minute: minute,
                second: second
            )) ?? firstOfMonth
        }

        let thisMonthFirst = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? now
        let thisMonthAnchor = clampedAnchor(year: year, month: month, day: rawDay)
        if now >= thisMonthAnchor {
            let nextMonthDate = calendar.date(byAdding: .month, value: 1, to: thisMonthFirst) ?? now
            let nextComps = calendar.dateComponents([.year, .month], from: nextMonthDate)
            let nextAnchor = clampedAnchor(year: nextComps.year ?? year, month: nextComps.month ?? month, day: rawDay)
            return (thisMonthAnchor, nextAnchor.addingTimeInterval(-1))
        } else {
            let prevMonthDate = calendar.date(byAdding: .month, value: -1, to: thisMonthFirst) ?? now
            let prevComps = calendar.dateComponents([.year, .month], from: prevMonthDate)
            let prevAnchor = clampedAnchor(year: prevComps.year ?? year, month: prevComps.month ?? month, day: rawDay)
            return (prevAnchor, thisMonthAnchor.addingTimeInterval(-1))
        }
    }

    private func makePeriodInfo(start: Date, end: Date, now: Date, fallbackTotalDays: Int) -> BillingPeriodInfo {
        let safeFallback = max(1, fallbackTotalDays)
        let rawTotalSecs = end.timeIntervalSince(start) + 1
        let totalSecs = rawTotalSecs.isFinite ? max(86400, rawTotalSecs) : Double(safeFallback) * 86400.0
        let totalDays = max(1, Self.safeInt(round(totalSecs / 86400.0), fallback: safeFallback))
        let resolvedTotalDays = totalDays > 0 ? totalDays : safeFallback
        let rawElapsedSecs = now.timeIntervalSince(start)
        let elapsedSecs = rawElapsedSecs.isFinite ? max(0, rawElapsedSecs) : 0
        let currentDay = min(resolvedTotalDays, max(1, Self.safeInt(floor(elapsedSecs / 86400.0), fallback: 0) + 1))
        let elapsedDaysExact = min(Double(resolvedTotalDays), max(0.0, elapsedSecs / 86400.0))
        let rawRemainingSecs = end.timeIntervalSince(now)
        let remainingSecs = rawRemainingSecs.isFinite ? max(0, rawRemainingSecs) : 0
        let remainingDays = max(0, Self.safeInt(ceil(remainingSecs / 86400.0), fallback: 0))
        return BillingPeriodInfo(
            start: start,
            end: end,
            currentDay: currentDay,
            totalDays: resolvedTotalDays,
            remainingDays: remainingDays,
            elapsedDaysExact: elapsedDaysExact
        )
    }

    private static func safeInt(_ value: Double, fallback: Int) -> Int {
        guard value.isFinite else { return fallback }
        if value >= Double(Int.max) { return Int.max }
        if value <= Double(Int.min) { return Int.min }
        return Int(value)
    }

    private func summarize(
        _ records: [TranscriptRecord],
        catalog: CompiledModelCatalog
    ) -> UsageWindowSummary {
        var uncached = 0
        var cacheRead = 0
        var output = 0
        var thinking = 0
        var costUSD = 0.0
        var savingsUSD = 0.0
        var geminiCostUSD = 0.0
        var geminiUncached = 0
        var unpriced = Set<String>()

        for record in records {
            uncached += record.inputTokens
            cacheRead += record.cacheReadTokens
            output += record.outputTokens
            if let k = record.thinkingTokens, k > 0 {
                thinking += k
            }
            let isGemini = catalog.isGeminiQuotaFamily(record.model)
            if isGemini {
                geminiUncached += record.inputTokens
            }

            if let price = catalog.price(for: record.model, at: record.timestamp) {
                let recCost = price.costUSD(
                    uncachedInput: record.inputTokens,
                    cacheRead: record.cacheReadTokens,
                    output: record.outputTokens
                )
                costUSD += recCost
                if isGemini {
                    geminiCostUSD += recCost
                }
                savingsUSD += price.cacheSavingsUSD(
                    cacheRead: record.cacheReadTokens,
                    uncachedInput: record.inputTokens
                )
            } else {
                unpriced.insert(record.model)
            }
        }

        return UsageWindowSummary(
            uncachedInputTokens: uncached,
            cacheReadTokens: cacheRead,
            outputTokens: output,
            thinkingTokens: thinking,
            requestCount: records.count,
            estimatedCostUSD: costUSD,
            cacheSavingsUSD: savingsUSD,
            unpricedModels: unpriced.sorted(),
            geminiCostUSD: geminiCostUSD,
            geminiUncachedInputTokens: geminiUncached
        )
    }

    private func summarizeByModel(
        _ records: [TranscriptRecord],
        topology: [String: ConversationTopologyNode] = [:],
        catalog: CompiledModelCatalog
    ) -> [ModelUsageSummary] {
        struct ModeBucket {
            var tokens = 0
            var count = 0
            var costUSD = 0.0
            var anyPriced = false
            var conversationIds = Set<String>()
        }

        struct Accumulator {
            var uncached = 0
            var cacheRead = 0
            var output = 0
            var thinking = 0
            var count = 0
            var costUSD = 0.0
            var savingsUSD = 0.0
            var anyPriced = false
            var byMode: [CollaborationMode: ModeBucket] = [:]
        }

        var grouped: [String: Accumulator] = [:]
        for record in records {
            var acc = grouped[record.model] ?? Accumulator()
            acc.uncached += record.inputTokens
            acc.cacheRead += record.cacheReadTokens
            acc.output += record.outputTokens
            if let k = record.thinkingTokens, k > 0 {
                acc.thinking += k
            }
            acc.count += 1

            let mode = topology[record.conversationId]?.mode ?? .solo
            var modeBucket = acc.byMode[mode] ?? ModeBucket()
            modeBucket.tokens += record.totalTokens
            modeBucket.count += 1
            modeBucket.conversationIds.insert(record.conversationId)

            if let price = catalog.price(for: record.model, at: record.timestamp) {
                let recCost = price.costUSD(
                    uncachedInput: record.inputTokens,
                    cacheRead: record.cacheReadTokens,
                    output: record.outputTokens
                )
                acc.anyPriced = true
                acc.costUSD += recCost
                acc.savingsUSD += price.cacheSavingsUSD(
                    cacheRead: record.cacheReadTokens,
                    uncachedInput: record.inputTokens
                )
                modeBucket.anyPriced = true
                modeBucket.costUSD += recCost
            }
            acc.byMode[mode] = modeBucket
            grouped[record.model] = acc
        }

        return grouped.map { model, acc in
            let totalWeight: Double = acc.anyPriced && acc.costUSD > 0
                ? acc.costUSD
                : Double(max(1, acc.uncached + acc.cacheRead + acc.output))
            let sources: [ModelSourceShare] = acc.byMode.map { mode, b in
                let weight: Double = acc.anyPriced && acc.costUSD > 0
                    ? b.costUSD
                    : Double(b.tokens)
                let share = min(1.0, max(0.0, weight / max(1e-9, totalWeight)))
                return ModelSourceShare(
                    mode: mode,
                    share: share,
                    estimatedCostUSD: b.anyPriced ? b.costUSD : nil,
                    totalTokens: b.tokens,
                    requestCount: b.count,
                    conversationCount: b.conversationIds.count
                )
            }
            .sorted { lhs, rhs in
                if abs(lhs.share - rhs.share) > 1e-6 {
                    return lhs.share > rhs.share
                }
                if lhs.totalTokens != rhs.totalTokens {
                    return lhs.totalTokens > rhs.totalTokens
                }
                return lhs.mode.rawValue < rhs.mode.rawValue
            }

            return ModelUsageSummary(
                model: model,
                displayName: PricingCatalog.displayName(for: model),
                uncachedInputTokens: acc.uncached,
                cacheReadTokens: acc.cacheRead,
                outputTokens: acc.output,
                thinkingTokens: acc.thinking,
                requestCount: acc.count,
                estimatedCostUSD: acc.anyPriced ? acc.costUSD : nil,
                cacheSavingsUSD: acc.anyPriced ? acc.savingsUSD : nil,
                sourceBreakdown: sources
            )
        }
        .sorted { lhs, rhs in
            let lc = lhs.estimatedCostUSD ?? -1
            let rc = rhs.estimatedCostUSD ?? -1
            if abs(lc - rc) > 1e-9 {
                return lc > rc
            }
            if lhs.totalTokens != rhs.totalTokens {
                return lhs.totalTokens > rhs.totalTokens
            }
            return lhs.model < rhs.model
        }
    }

    /// Builds per-conversation objective activity summaries (today spend/turns, latest model/context,
    /// recent 1h tool counts, and child model-drift detection) for running-agent hover tips.
    public func buildSessionActivities(
        records: [TranscriptRecord],
        topology: [String: ConversationTopologyNode],
        toolActivityByConversation: [String: ConversationToolActivity],
        now: Date = Date(),
        sessionRoutingHealth: [String: SessionRoutingHealth] = [:],
        catalog: CompiledModelCatalog? = nil
    ) -> [String: SessionActivitySnapshot] {
        let activeCatalog = catalog ?? pricing.resolveSnapshot()
        let startOfToday = calendar.startOfDay(for: now)

        struct ConvAcc {
            var latestModel: String?
            var lastResponseAt: Date?
            var latestContextTokens = 0
            var todayRequestCount = 0
            var todayCostUSD = 0.0
            var modelTokens: [String: Int] = [:]
        }

        var byConv: [String: ConvAcc] = [:]
        for record in records {
            var acc = byConv[record.conversationId] ?? ConvAcc()
            if acc.lastResponseAt == nil || record.timestamp >= acc.lastResponseAt! {
                acc.lastResponseAt = record.timestamp
                if record.model.lowercased() != "unknown" {
                    acc.latestModel = record.model
                }
                acc.latestContextTokens = record.totalInputTokens
            }
            if record.timestamp >= startOfToday && record.timestamp <= now {
                acc.todayRequestCount += 1
                if let price = activeCatalog.price(for: record.model, at: record.timestamp) {
                    acc.todayCostUSD += price.costUSD(
                        uncachedInput: record.inputTokens,
                        cacheRead: record.cacheReadTokens,
                        output: record.outputTokens
                    )
                }
            }
            acc.modelTokens[record.model, default: 0] += max(1, record.totalTokens)
            byConv[record.conversationId] = acc
        }

        // Group children under each root conversation for model-drift detection.
        struct ChildGroupAcc {
            var childIds = Set<String>()
            var modeTokens: [CollaborationMode: Int] = [:]
            var modelTokens: [String: Int] = [:]
        }

        var childrenByRoot: [String: ChildGroupAcc] = [:]
        for (cid, node) in topology where node.rootConversationId != cid {
            guard let childAcc = byConv[cid] else { continue }
            var grp = childrenByRoot[node.rootConversationId] ?? ChildGroupAcc()
            grp.childIds.insert(cid)
            let totalTok = childAcc.modelTokens.values.reduce(0, +)
            grp.modeTokens[node.mode, default: 0] += max(1, totalTok)
            for (m, t) in childAcc.modelTokens {
                grp.modelTokens[m, default: 0] += t
            }
            childrenByRoot[node.rootConversationId] = grp
        }

        let allIds = Set(byConv.keys).union(toolActivityByConversation.keys).union(childrenByRoot.keys)
        var result: [String: SessionActivitySnapshot] = [:]
        result.reserveCapacity(allIds.count)

        for cid in allIds {
            let acc = byConv[cid]
            let tools = toolActivityByConversation[cid]
            let latestModel = acc?.latestModel
            let parentPrimaryModel: String? = latestModel ?? acc?.modelTokens.max(by: { $0.value < $1.value })?.key

            var childSummary: ChildModelDriftSummary? = nil
            if let grp = childrenByRoot[cid], !grp.childIds.isEmpty,
               let topChildModel = grp.modelTokens.max(by: { $0.value < $1.value })?.key {
                let topMode = grp.modeTokens.max(by: { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value < rhs.value }
                    return lhs.key.rawValue > rhs.key.rawValue
                })?.key ?? .subagent
                let drift: Bool
                if let pm = parentPrimaryModel, !pm.isEmpty, pm.lowercased() != "unknown" {
                    drift = activeCatalog.normalizePricingKey(pm) != activeCatalog.normalizePricingKey(topChildModel)
                } else {
                    drift = false
                }
                childSummary = ChildModelDriftSummary(
                    mode: topMode,
                    childCount: grp.childIds.count,
                    childPrimaryModel: topChildModel,
                    childPrimaryModelDisplayName: PricingCatalog.displayName(for: topChildModel),
                    hasModelDrift: drift
                )
            }

            result[cid] = SessionActivitySnapshot(
                conversationId: cid,
                latestModel: latestModel,
                latestModelDisplayName: latestModel.map { PricingCatalog.displayName(for: $0) },
                lastResponseAt: acc?.lastResponseAt ?? tools?.latestToolAt,
                latestToolName: tools?.latestToolName,
                latestContextTokens: acc?.latestContextTokens ?? 0,
                todayRequestCount: acc?.todayRequestCount ?? 0,
                todayCostUSD: acc?.todayCostUSD ?? 0,
                recent1hEditCount: tools?.recent1hEditCount ?? 0,
                recent1hCommandCount: tools?.recent1hCommandCount ?? 0,
                recent1hReadCount: tools?.recent1hReadCount ?? 0,
                childSummary: childSummary,
                routingHealth: sessionRoutingHealth[cid]
            )
        }
        return result
    }

    private static func median(_ sorted: [Double]) -> Double {
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) * 0.5
    }

    private func dayKey(for date: Date) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let year = max(0, comps.year ?? 0)
        let month = max(0, comps.month ?? 0)
        let day = max(0, comps.day ?? 0)
        let yStr: String
        if year >= 1000 {
            yStr = "\(year)"
        } else {
            let raw = "\(year)"
            yStr = String(repeating: "0", count: max(0, 4 - raw.count)) + raw
        }
        let mStr = month < 10 ? "0\(month)" : "\(month)"
        let dStr = day < 10 ? "0\(day)" : "\(day)"
        return "\(yStr)-\(mStr)-\(dStr)"
    }

    private func buildDailyTrend(
        records: [TranscriptRecord],
        now: Date,
        days: Int,
        catalog: CompiledModelCatalog
    ) -> [DailyUsagePoint] {
        guard days > 0 else { return [] }
        let todayStart = calendar.startOfDay(for: now)
        var dayStarts: [Date] = []
        dayStarts.reserveCapacity(days)
        for offset in stride(from: -(days - 1), through: 0, by: 1) {
            if let day = calendar.date(byAdding: .day, value: offset, to: todayStart) {
                dayStarts.append(day)
            }
        }

        guard let earliestDay = dayStarts.first else { return [] }

        struct Bucket {
            var uncached = 0
            var cacheRead = 0
            var output = 0
            var cost = 0.0
        }

        var byDayKey: [String: Bucket] = [:]
        for record in records where record.timestamp >= earliestDay && record.timestamp <= now {
            let key = dayKey(for: record.timestamp)
            var bucket = byDayKey[key] ?? Bucket()
            bucket.uncached += record.inputTokens
            bucket.cacheRead += record.cacheReadTokens
            bucket.output += record.outputTokens
            if let price = catalog.price(for: record.model, at: record.timestamp) {
                bucket.cost += price.costUSD(
                    uncachedInput: record.inputTokens,
                    cacheRead: record.cacheReadTokens,
                    output: record.outputTokens
                )
            }
            byDayKey[key] = bucket
        }

        return dayStarts.map { day in
            let key = dayKey(for: day)
            let bucket = byDayKey[key] ?? Bucket()
            return DailyUsagePoint(
                dayKey: key,
                date: day,
                uncachedInputTokens: bucket.uncached,
                cacheReadTokens: bucket.cacheRead,
                outputTokens: bucket.output,
                estimatedCostUSD: bucket.cost
            )
        }
    }
}
