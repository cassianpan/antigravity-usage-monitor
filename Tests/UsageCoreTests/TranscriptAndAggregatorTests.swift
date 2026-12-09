import Darwin
import Foundation
import XCTest
@testable import UsageCore

final class TranscriptAndAggregatorTests: XCTestCase {
    func testParsesValidAndSkipsInvalidLines() {
        let jsonl = """
        {"step_index":0,"type":"USER_INPUT","created_at":"2026-11-23T06:35:24Z","content":"hi"}
        {broken json line
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-11-23T06:35:49Z","model":"gemini-2.5-pro","input_tokens":7677,"cache_read_tokens":22582,"output_tokens":587}
        {"step_index":2,"type":"PLANNER_RESPONSE","created_at":"2026-11-23T06:36:10.500Z","model":"gemini-4-neon-medium","input_tokens":5000,"cache_read_tokens":30000,"output_tokens":500}
        """
        let parser = TranscriptParser()
        let records = parser.parseData(Data(jsonl.utf8), conversationId: "conv-1")

        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0].model, "gemini-2.5-pro")
        XCTAssertEqual(records[0].inputTokens, 7677)
        XCTAssertEqual(records[0].cacheReadTokens, 22582)
        XCTAssertEqual(records[0].outputTokens, 587)
        XCTAssertEqual(records[0].totalInputTokens, 30259)
        XCTAssertEqual(records[1].model, "gemini-4-neon-medium")
    }

    func testISO8601DateParserHandlesFractionalAndStandardFormats() {
        XCTAssertNotNil(ISO8601DateParser.parse("2026-11-23T06:35:24Z"))
        XCTAssertNotNil(ISO8601DateParser.parse("2026-11-23T06:36:10.500Z"))
        XCTAssertNotNil(ISO8601DateParser.parse("2026-11-28T07:34:08.83818+00:00"))
        XCTAssertNotNil(ISO8601DateParser.parse("2026-11-28T15:34:08+08:00"))
        XCTAssertNil(ISO8601DateParser.parse(""))
        XCTAssertNil(ISO8601DateParser.parse("not-a-date"))
    }

    func testIncrementalIndexTracksOffsetAndCheckpointInheritsLastKnownModel() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-index-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let logsDir = tempRoot
            .appendingPathComponent("conv-a/.system_generated/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let fileURL = logsDir.appendingPathComponent("transcript.jsonl")

        let firstLine = "{\"created_at\":\"2026-11-23T06:00:00Z\",\"model\":\"gemini-2.5-flash\",\"input_tokens\":1000,\"cache_read_tokens\":4000,\"output_tokens\":200}\n"
        XCTAssertLessThan(firstLine.utf8.count, 256)
        try firstLine.write(to: fileURL, atomically: true, encoding: .utf8)

        let index = TranscriptIndex(brainDirectory: tempRoot)
        let firstPass = index.refresh()
        XCTAssertEqual(firstPass.records.count, 1)
        XCTAssertEqual(firstPass.conversationCount, 1)

        // Append a CHECKPOINT line without `model` (growing past 256 bytes) -> must inherit `gemini-2.5-flash`.
        let secondLine = "{\"created_at\":\"2026-11-23T06:10:00Z\",\"type\":\"CHECKPOINT\",\"source\":\"SYSTEM\",\"input_tokens\":500,\"cache_read_tokens\":4500,\"output_tokens\":150}\n"
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(secondLine.utf8))
        try handle.close()

        let secondPass = index.refresh()
        XCTAssertEqual(secondPass.records.count, 2)
        XCTAssertEqual(secondPass.records[1].cacheReadTokens, 4500)
        XCTAssertEqual(secondPass.records[1].model, "gemini-2.5-flash")
    }

    func testTranscriptIndexDetectsSameInodeOverwriteInodeReplacementAndSkipsSymlinks() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("usage-index-inode-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let logsDir = tempRoot.appendingPathComponent("conv-a/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let fileURL = logsDir.appendingPathComponent("transcript.jsonl")

        // Place a symlinked transcript in another conversation -> must be skipped via O_NOFOLLOW.
        let secretURL = tempRoot.appendingPathComponent("secret.jsonl")
        let secretLine = "{\"created_at\":\"2026-11-23T06:00:00Z\",\"model\":\"gemini-4-neon-medium\",\"input_tokens\":999999,\"cache_read_tokens\":0,\"output_tokens\":1}\n"
        try secretLine.write(to: secretURL, atomically: true, encoding: .utf8)
        let symLogsDir = tempRoot.appendingPathComponent("conv-sym/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: symLogsDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symLogsDir.appendingPathComponent("transcript.jsonl"), withDestinationURL: secretURL)

        // Pass 1: initial file.
        let lineA = "{\"created_at\":\"2026-11-23T06:00:00Z\",\"model\":\"gemini-2.5-flash\",\"input_tokens\":1000,\"cache_read_tokens\":0,\"output_tokens\":100}\n"
        try lineA.write(to: fileURL, atomically: true, encoding: .utf8)

        let index = TranscriptIndex(brainDirectory: tempRoot)
        let p1 = index.refresh()
        XCTAssertEqual(p1.records.count, 1)
        XCTAssertEqual(p1.records[0].inputTokens, 1000)

        // Pass 2: SAME-INODE overwrite with LONGER content (fileSize > old byteOffset, different head prefix).
        var stBefore = stat()
        XCTAssertEqual(lstat(fileURL.path, &stBefore), 0)
        let lineB = "{\"created_at\":\"2026-11-23T07:00:00Z\",\"model\":\"gemini-4-neon-medium\",\"input_tokens\":7777,\"cache_read_tokens\":1234,\"output_tokens\":250,\"note\":\"longer-overwrite\"}\n"
        XCTAssertGreaterThan(lineB.utf8.count, lineA.utf8.count)
        let rw = try FileHandle(forWritingTo: fileURL)
        try rw.truncate(atOffset: 0)
        try rw.write(contentsOf: Data(lineB.utf8))
        try rw.close()
        // Bump mtime explicitly so fast test ticks always differ.
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_796_000_100)], ofItemAtPath: fileURL.path)

        var stAfter = stat()
        XCTAssertEqual(lstat(fileURL.path, &stAfter), 0)
        XCTAssertEqual(stBefore.st_ino, stAfter.st_ino)

        let p2 = index.refresh()
        XCTAssertEqual(p2.records.count, 1)
        XCTAssertEqual(p2.records[0].inputTokens, 7777)
        XCTAssertEqual(p2.records[0].model, "gemini-4-neon-medium")

        // Pass 3: Replace with a DIFFERENT inode via atomic write, even with identical byte size.
        let lineC = "{\"created_at\":\"2026-11-23T08:00:00Z\",\"model\":\"gemini-4-neon-medium\",\"input_tokens\":8888,\"cache_read_tokens\":1234,\"output_tokens\":250,\"note\":\"longer-overwrite\"}\n"
        XCTAssertEqual(lineC.utf8.count, lineB.utf8.count)
        let stagingURL = logsDir.appendingPathComponent("transcript.jsonl.new")
        try Data(lineC.utf8).write(to: stagingURL)
        _ = Darwin.rename(stagingURL.path, fileURL.path)

        let p3 = index.refresh()
        XCTAssertEqual(p3.records.count, 1)
        XCTAssertEqual(p3.records[0].inputTokens, 8888)
    }

    func testAggregatesWindowsBillingBoundsAndFlagsUnpricedModels() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = ISO8601DateParser.parse("2026-11-23T12:00:00Z")!

        let records: [TranscriptRecord] = [
            TranscriptRecord(
                timestamp: ISO8601DateParser.parse("2026-11-23T10:00:00Z")!,
                model: "gemini-2.5-pro",
                inputTokens: 100_000,
                cacheReadTokens: 900_000,
                outputTokens: 10_000,
                conversationId: "c1"
            ),
            TranscriptRecord(
                timestamp: ISO8601DateParser.parse("2026-11-23T11:00:00Z")!,
                model: "experimental-mystery-9b",
                inputTokens: 50_000,
                cacheReadTokens: 50_000,
                outputTokens: 5_000,
                conversationId: "c1"
            ),
            TranscriptRecord(
                timestamp: ISO8601DateParser.parse("2026-11-21T10:00:00Z")!,
                model: "claude-sonnet-4",
                inputTokens: 200_000,
                cacheReadTokens: 800_000,
                outputTokens: 20_000,
                conversationId: "c2"
            ),
        ]

        let aggregator = UsageAggregator(pricing: .default, calendar: calendar)
        let report = aggregator.aggregate(records: records, conversationCount: 2, now: now, billingDay: 31)

        XCTAssertEqual(report.today.uncachedInputTokens, 150_000)
        XCTAssertEqual(report.today.cacheReadTokens, 950_000)
        XCTAssertEqual(report.today.outputTokens, 15_000)
        XCTAssertEqual(report.today.cacheHitRate, 950_000.0 / 1_100_000.0, accuracy: 0.0001)
        XCTAssertTrue(report.today.hasUnpricedModels)
        XCTAssertEqual(report.today.unpricedModels, ["experimental-mystery-9b"])
        XCTAssertGreaterThan(report.today.estimatedCostUSD, 0)
        XCTAssertGreaterThan(report.today.cacheSavingsUSD, 0)

        XCTAssertEqual(report.week.requestCount, 3)
        XCTAssertEqual(report.byModel.count, 3)
        XCTAssertEqual(report.dailyTrend.count, 14)
        XCTAssertEqual(report.dailyTrend.first?.dayKey, "2026-11-10")
        XCTAssertEqual(report.dailyTrend.last?.dayKey, "2026-11-23")
        XCTAssertEqual(report.dailyTrend.last?.totalTokens, 1_115_000)
        XCTAssertEqual(report.monthPeriod?.totalDays, 30)
    }

    func testAggregatorElapsedDaysExactTrailing7dAndExpiredWeeklyResetStepForward() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let aggregator = UsageAggregator(pricing: .default, calendar: calendar)

        // Scenario 1: Exact elapsed days at start of Day 17 (16.0 exact) and 16.3 exact, plus trailing 7d window.
        let nowDay17Start = ISO8601DateParser.parse("2026-12-09T08:50:08Z")!
        let weeklyResetFuture = ISO8601DateParser.parse("2026-12-13T08:50:08Z")!
        let reportStart = aggregator.aggregate(
            records: [],
            conversationCount: 0,
            now: nowDay17Start,
            officialWeeklyResetTime: weeklyResetFuture,
            billingDay: 23
        )
        XCTAssertEqual(reportStart.monthPeriod?.currentDay, 17)
        XCTAssertEqual(reportStart.monthPeriod?.totalDays, 30)
        XCTAssertEqual(reportStart.monthPeriod?.elapsedDaysExact ?? -1, 16.0, accuracy: 1e-6)

        let nowDay17Mid = nowDay17Start.addingTimeInterval(0.3 * 86_400)
        let reportMid = aggregator.aggregate(
            records: [],
            conversationCount: 0,
            now: nowDay17Mid,
            officialWeeklyResetTime: weeklyResetFuture,
            billingDay: 23
        )
        XCTAssertEqual(reportMid.monthPeriod?.currentDay, 17)
        XCTAssertEqual(reportMid.monthPeriod?.elapsedDaysExact ?? -1, 16.3, accuracy: 1e-6)

        // Scenario 2: Expired officialWeeklyResetTime (<= now) must step forward by 7d multiples, NOT fall back to now - 7d.
        // Expired 1 hour ago:
        let expiredReset = ISO8601DateParser.parse("2026-12-13T08:50:08Z")!
        let now1hPast = expiredReset.addingTimeInterval(3600)
        let oldWeekRec = TranscriptRecord(
            timestamp: expiredReset.addingTimeInterval(-3600), // 1h BEFORE reset (previous cycle, still within trailing 7d)
            model: "gemini-2.5-pro",
            inputTokens: 1_000_000,
            cacheReadTokens: 0,
            outputTokens: 0,
            conversationId: "old-week"
        )
        let newWeekRec = TranscriptRecord(
            timestamp: expiredReset.addingTimeInterval(1800), // 30m AFTER reset (new cycle)
            model: "gemini-2.5-pro",
            inputTokens: 200_000,
            cacheReadTokens: 0,
            outputTokens: 0,
            conversationId: "new-week"
        )
        let tooOldRec = TranscriptRecord(
            timestamp: now1hPast.addingTimeInterval(-8 * 86_400), // 8 days ago (outside trailing 7d)
            model: "gemini-2.5-pro",
            inputTokens: 5_000_000,
            cacheReadTokens: 0,
            outputTokens: 0,
            conversationId: "too-old"
        )
        let expiredReport = aggregator.aggregate(
            records: [tooOldRec, oldWeekRec, newWeekRec],
            conversationCount: 3,
            now: now1hPast,
            officialWeeklyResetTime: expiredReset,
            billingDay: 23
        )
        XCTAssertEqual(expiredReport.weekPeriod?.start, expiredReset)
        XCTAssertEqual(expiredReport.weekPeriod?.end, expiredReset.addingTimeInterval(7 * 86_400 - 1))
        XCTAssertEqual(expiredReport.weekPeriod?.currentDay, 1)
        XCTAssertEqual(expiredReport.weekPeriod?.elapsedDaysExact ?? -1, 3600.0 / 86_400.0, accuracy: 1e-6)
        // Week summary must only contain newWeekRec (NOT oldWeekRec from before reset).
        XCTAssertEqual(expiredReport.week.requestCount, 1)
        XCTAssertEqual(expiredReport.week.uncachedInputTokens, 200_000)
        // Trailing 7d must include BOTH oldWeekRec and newWeekRec, excluding tooOldRec.
        XCTAssertEqual(expiredReport.trailing7dTokens, 1_200_000)
        XCTAssertGreaterThan(expiredReport.trailing7dCostUSD, expiredReport.week.estimatedCostUSD)

        // Expired 8 days and 2 hours ago (multi-week step forward):
        let now8dPast = expiredReset.addingTimeInterval(8 * 86_400 + 7200)
        let multiWeekReport = aggregator.aggregate(
            records: [],
            conversationCount: 0,
            now: now8dPast,
            officialWeeklyResetTime: expiredReset,
            billingDay: 23
        )
        let expectedStart = expiredReset.addingTimeInterval(7 * 86_400)
        XCTAssertEqual(multiWeekReport.weekPeriod?.start, expectedStart)
        XCTAssertEqual(multiWeekReport.weekPeriod?.end, expectedStart.addingTimeInterval(7 * 86_400 - 1))
        XCTAssertEqual(multiWeekReport.weekPeriod?.elapsedDaysExact ?? -1, (86_400.0 + 7200.0) / 86_400.0, accuracy: 1e-6)
    }

    func testMonthAndWeekProjectionRulesAndParity() throws {
        let periodStart = ISO8601DateParser.parse("2026-11-23T08:50:08Z")!
        let periodEnd = ISO8601DateParser.parse("2026-12-23T08:50:07Z")!

        // 1. Month >= 3 exact elapsed days: pure run-rate, never uses fullWeek.
        let monthPeriod163 = BillingPeriodInfo(
            start: periodStart,
            end: periodEnd,
            currentDay: 17,
            totalDays: 30,
            remainingDays: 14,
            elapsedDaysExact: 16.3
        )
        let monthSummary = UsageWindowSummary(
            uncachedInputTokens: 500_000_000,
            cacheReadTokens: 0,
            outputTokens: 0,
            requestCount: 1000,
            estimatedCostUSD: 1946.21,
            geminiCostUSD: 1900.0
        )
        let monthProj = try XCTUnwrap(UsageAggregator.projectMonth(
            summary: monthSummary,
            period: monthPeriod163,
            trailing7dCostUSD: 700.0,
            trailing7dTokens: 200_000_000
        ))
        XCTAssertTrue(monthProj.isRunRate)
        let expectedMonthCost = 1946.21 / 16.3 * 30.0
        XCTAssertEqual(monthProj.costUSD, expectedMonthCost, accuracy: 0.01)
        XCTAssertEqual(monthProj.remainingCostUSD, expectedMonthCost - 1946.21, accuracy: 0.01)

        // 2. Month < 3 days with trailing 7d history uses trailing 7d daily average.
        let monthPeriodEarly = BillingPeriodInfo(
            start: periodStart,
            end: periodEnd,
            currentDay: 1,
            totalDays: 30,
            remainingDays: 30,
            elapsedDaysExact: 0.5
        )
        let earlySummary = UsageWindowSummary(
            uncachedInputTokens: 10_000_000,
            requestCount: 10,
            estimatedCostUSD: 40.0
        )
        let earlyWithHistory = try XCTUnwrap(UsageAggregator.projectMonth(
            summary: earlySummary,
            period: monthPeriodEarly,
            trailing7dCostUSD: 700.0,
            trailing7dTokens: 70_000_000
        ))
        XCTAssertTrue(earlyWithHistory.isRunRate)
        // 40 + (700 / 7) * 29.5 = 2990
        XCTAssertEqual(earlyWithHistory.costUSD, 2990.0, accuracy: 0.01)
        XCTAssertEqual(earlyWithHistory.remainingCostUSD, 2950.0, accuracy: 0.01)

        // 3. Month < 3 days without trailing 7d history clamps denominator to 1.0 day.
        let earlyNoHistory = try XCTUnwrap(UsageAggregator.projectMonth(
            summary: earlySummary,
            period: monthPeriodEarly,
            trailing7dCostUSD: 0,
            trailing7dTokens: 0
        ))
        XCTAssertTrue(earlyNoHistory.isRunRate)
        XCTAssertEqual(earlyNoHistory.costUSD, 1200.0, accuracy: 0.01)
        XCTAssertEqual(earlyNoHistory.remainingCostUSD, 1160.0, accuracy: 0.01)

        // 4. Month without billing period returns nil.
        XCTAssertNil(UsageAggregator.projectMonth(
            summary: monthSummary,
            period: nil,
            trailing7dCostUSD: 700,
            trailing7dTokens: 70_000_000
        ))

        // 5. Week with calibrated full-week and fresh official quota uses (1 - u) * fullWeek (ignoring Claude spend).
        let weekPeriod = BillingPeriodInfo(
            start: periodStart,
            end: periodStart.addingTimeInterval(7 * 86_400 - 1),
            currentDay: 4,
            totalDays: 7,
            remainingDays: 4,
            elapsedDaysExact: 3.5
        )
        let weekSummaryMixed = UsageWindowSummary(
            uncachedInputTokens: 100_000_000,
            requestCount: 200,
            estimatedCostUSD: 600.0, // $450 Gemini + $150 Claude
            geminiCostUSD: 450.0
        )
        let weekFresh = try XCTUnwrap(UsageAggregator.projectWeek(
            summary: weekSummaryMixed,
            period: weekPeriod,
            calibratedFullWeekCostUSD: 2400.0,
            calibratedFullWeekTokens: 6_000_000_000,
            officialWeeklyUsedFraction: 0.20,
            officialQuotaIsStale: false,
            officialWeeklyResetElapsed: false
        ))
        XCTAssertFalse(weekFresh.isRunRate)
        XCTAssertEqual(weekFresh.costUSD, 2400.0, accuracy: 0.01)
        XCTAssertEqual(weekFresh.remainingCostUSD, 1920.0, accuracy: 0.01)

        // 6. Week with stale snapshot falls back to fullWeek - geminiCostUSD (still excluding Claude).
        let weekStale = try XCTUnwrap(UsageAggregator.projectWeek(
            summary: weekSummaryMixed,
            period: weekPeriod,
            calibratedFullWeekCostUSD: 2400.0,
            calibratedFullWeekTokens: 6_000_000_000,
            officialWeeklyUsedFraction: 0.20,
            officialQuotaIsStale: true,
            officialWeeklyResetElapsed: false
        ))
        XCTAssertFalse(weekStale.isRunRate)
        XCTAssertEqual(weekStale.remainingCostUSD, 1950.0, accuracy: 0.01)

        // 7. Week without calibration falls back to exact-elapsed run-rate.
        let weekFallback = try XCTUnwrap(UsageAggregator.projectWeek(
            summary: weekSummaryMixed,
            period: weekPeriod,
            calibratedFullWeekCostUSD: nil,
            calibratedFullWeekTokens: nil,
            officialWeeklyUsedFraction: nil,
            officialQuotaIsStale: true,
            officialWeeklyResetElapsed: false
        ))
        XCTAssertTrue(weekFallback.isRunRate)
        XCTAssertEqual(weekFallback.costUSD, 1200.0, accuracy: 0.01)
        XCTAssertEqual(weekFallback.remainingCostUSD, 600.0, accuracy: 0.01)
    }
}
