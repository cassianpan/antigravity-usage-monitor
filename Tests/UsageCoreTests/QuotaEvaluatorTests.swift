import Darwin
import Foundation
import XCTest
@testable import UsageCore

final class QuotaEvaluatorTests: XCTestCase {
    func testEvaluatesSafeLineAndStaleness() {
        let now = ISO8601DateParser.parse("2026-11-23T12:00:00Z")!
        let capturedAt = now.addingTimeInterval(-45 * 60) // 45m ago -> stale (> 30m)

        // 5h window resets in 2.5h -> 50% elapsed -> safe line = 0.50; used = 62% -> over pace
        let fiveHourReset = ISO8601DateParser.parse("2026-11-23T14:30:00Z")!
        // Weekly window resets in 5 days -> elapsed 2 days -> dayIndex = 3 -> safe line = 3/7 (~42.8%); used = 20% -> safe
        let weeklyReset = ISO8601DateParser.parse("2026-11-28T12:00:00Z")!

        let snapshot = StatusLineSnapshot(
            conversationId: "conv-1",
            conversationTitle: "Test",
            model: StatusLineModelInfo(id: "gemini-2.5-pro", displayName: "Gemini 2.5 Pro"),
            contextWindow: StatusLineContextWindow(
                totalInputTokens: 80_000,
                totalOutputTokens: 10_000,
                contextWindowSize: 1_000_000,
                usedPercentage: 9.0,
                remainingPercentage: 91.0
            ),
            quota: [
                "gemini-5h": StatusLineQuotaBucket(
                    remainingFraction: 0.38,
                    resetTime: ISO8601DateFormatter().string(from: fiveHourReset),
                    resetInSeconds: 9000
                ),
                "gemini-weekly": StatusLineQuotaBucket(
                    remainingFraction: 0.80,
                    resetTime: ISO8601DateFormatter().string(from: weeklyReset),
                    resetInSeconds: 5 * 86400
                ),
            ],
            agentState: "idle",
            planTier: "Pro",
            email: "dev@example.com",
            cost: StatusLineCostInfo(totalUSD: 0.42),
            capturedAt: capturedAt
        )

        let evaluator = QuotaEvaluator(staleThresholdSeconds: 30 * 60)
        let report = evaluator.evaluate(snapshot: snapshot, now: now)

        XCTAssertTrue(report.hasSnapshot)
        XCTAssertTrue(report.isStale)
        XCTAssertEqual(report.primaryFiveHour?.usedPercentageInt, 62)
        XCTAssertEqual(report.primaryFiveHour?.isOverPace, true)
        XCTAssertEqual(report.primaryFiveHour?.safeLineFraction ?? 0, 0.5, accuracy: 0.01)

        XCTAssertEqual(report.primaryWeekly?.usedPercentageInt, 20)
        XCTAssertEqual(report.primaryWeekly?.isOverPace, false)
        XCTAssertEqual(report.primaryWeekly?.safeLineFraction ?? 0, 3.0 / 7.0, accuracy: 0.01)
    }

    func testResetsLocallyAfterResetTime() {
        let now = ISO8601DateParser.parse("2026-11-23T15:00:00Z")!
        let pastReset = ISO8601DateParser.parse("2026-11-23T14:30:00Z")!

        let snapshot = StatusLineSnapshot(
            quota: [
                "gemini-5h": StatusLineQuotaBucket(
                    remainingFraction: 0.12,
                    resetTime: ISO8601DateFormatter().string(from: pastReset),
                    resetInSeconds: 0
                ),
            ],
            capturedAt: now.addingTimeInterval(-3600)
        )

        let report = QuotaEvaluator().evaluate(snapshot: snapshot, now: now)
        XCTAssertEqual(report.primaryFiveHour?.isResetElapsed, true)
        XCTAssertEqual(report.primaryFiveHour?.usedPercentageInt, 0)
        XCTAssertEqual(report.primaryFiveHour?.remainingFraction, 1.0)
        XCTAssertEqual(report.primaryFiveHour?.isOverPace, false)
    }

    func testBilingualDisplayNamesAndNaNSafety() {
        XCTAssertEqual(QuotaEvaluator.displayName(for: "gemini-5h", kind: .fiveHour), "5 小时 · Gemini")
        XCTAssertEqual(QuotaEvaluator.displayName(for: "gemini-5h", kind: .fiveHour, zh: false), "5h · Gemini")
        XCTAssertEqual(QuotaEvaluator.displayName(for: "3p-weekly", kind: .weekly), "本周 · 第三方模型")
        XCTAssertEqual(QuotaEvaluator.displayName(for: "3p-weekly", kind: .weekly, zh: false), "Weekly · 3P Models")
        XCTAssertEqual(QuotaEvaluator.displayName(for: "claude-5h", kind: .fiveHour, zh: false), "5h · Claude")

        XCTAssertEqual(QuotaEvaluator.clamp01(.nan), 0.0)
        XCTAssertEqual(QuotaEvaluator.clamp01(.infinity), 0.0)
        XCTAssertEqual(QuotaEvaluator.clamp01(-.infinity), 0.0)

        let nanBucket = QuotaBucketEvaluation(
            bucketId: "gemini-5h",
            displayName: "5h · Gemini",
            windowKind: .fiveHour,
            usedFraction: .nan,
            remainingFraction: .nan,
            safeLineFraction: .nan,
            resetTime: nil,
            remainingSecondsUntilReset: nil,
            isResetElapsed: false,
            isDisabled: false
        )
        XCTAssertEqual(nanBucket.usedPercentageInt, 0)
        XCTAssertEqual(nanBucket.remainingPercentageInt, 100)
        XCTAssertNil(nanBucket.safeLinePercentageInt)
        XCTAssertFalse(nanBucket.isOverPace)

        let infBucket = QuotaBucketEvaluation(
            bucketId: "gemini-5h",
            displayName: "5h · Gemini",
            windowKind: .fiveHour,
            usedFraction: .infinity,
            remainingFraction: -.infinity,
            safeLineFraction: .infinity,
            resetTime: nil,
            remainingSecondsUntilReset: nil,
            isResetElapsed: false,
            isDisabled: false
        )
        XCTAssertEqual(infBucket.usedPercentageInt, 0)
        XCTAssertNil(infBucket.safeLinePercentageInt)

        let now = ISO8601DateParser.parse("2026-11-23T12:00:00Z")!
        let snapshot = StatusLineSnapshot(
            quota: [
                "3p-5h": StatusLineQuotaBucket(remainingFraction: 0.4, resetInSeconds: 3600),
            ],
            capturedAt: now
        )
        let enReport = QuotaEvaluator().evaluate(snapshot: snapshot, now: now, zh: false)
        XCTAssertEqual(enReport.primaryFiveHour?.displayName, "5h · 3P Models")
    }

    func testLoadSnapshotRejectsSymlinkFIFODirectoryAndOversizedFile() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-quota-sec-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let evaluator = QuotaEvaluator()

        // 1. Valid regular file (without _captured_at -> falls back to fstat mtime)
        let validURL = tmp.appendingPathComponent("valid.json")
        try #"{"plan_tier":"Ultra","email":"u@example.com"}"#.write(to: validURL, atomically: true, encoding: .utf8)
        let loaded = evaluator.loadSnapshot(from: validURL)
        XCTAssertEqual(loaded?.planTier, "Ultra")
        XCTAssertNotNil(loaded?.capturedAt)

        // 2. Symlink must be rejected (O_NOFOLLOW)
        let symlinkURL = tmp.appendingPathComponent("link.json")
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: validURL)
        XCTAssertNil(evaluator.loadSnapshot(from: symlinkURL))

        // 3. Directory must be rejected (S_IFREG)
        XCTAssertNil(evaluator.loadSnapshot(from: tmp))

        // 4. Named pipe (FIFO) must be rejected immediately without hanging (O_NONBLOCK + S_IFREG)
        let fifoURL = tmp.appendingPathComponent("trap.fifo")
        XCTAssertEqual(mkfifo(fifoURL.path, 0o600), 0)
        XCTAssertNil(evaluator.loadSnapshot(from: fifoURL))

        // 5. File exceeding 2MB limit must be rejected
        let oversizedURL = tmp.appendingPathComponent("oversized.json")
        let hugePad = String(repeating: " ", count: Int(QuotaEvaluator.maxSnapshotBytes) + 1024)
        try ("{\"plan_tier\":\"Pro\"}\(hugePad)").write(to: oversizedURL, atomically: true, encoding: .utf8)
        XCTAssertNil(evaluator.loadSnapshot(from: oversizedURL))
    }
}
