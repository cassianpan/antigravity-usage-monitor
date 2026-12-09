import Foundation
import SQLite3
import XCTest
@testable import UsageCore

final class UpgradeRegressionTests: XCTestCase {
    func testPricingCatalogDateEffectiveChildModelsAndLongContext() {
        let catalog = PricingCatalog.default
        let nov2026 = ISO8601DateParser.parse("2026-11-25T00:00:00Z")!
        let dec2026 = ISO8601DateParser.parse("2026-12-01T00:00:00Z")!
        let jan2027 = ISO8601DateParser.parse("2027-01-01T00:00:00Z")!

        XCTAssertEqual(catalog.price(for: "claude-opus-4-6", at: nov2026)?.inputPerMillion, 5.0)
        XCTAssertEqual(catalog.price(for: "claude-opus-4-1", at: nov2026)?.inputPerMillion, 15.0)
        XCTAssertEqual(catalog.price(for: "claude-opus-4-20250514", at: nov2026)?.inputPerMillion, 15.0)
        XCTAssertEqual(catalog.price(for: "claude-opus-4-0", at: nov2026)?.inputPerMillion, 15.0)
        XCTAssertEqual(catalog.price(for: "claude-opus-5-5", at: nov2026)?.inputPerMillion, 4.0)

        XCTAssertEqual(catalog.price(for: "gpt-4.1-mini", at: nov2026)?.inputPerMillion, 0.40)
        XCTAssertEqual(catalog.price(for: "gpt-4.1-nano", at: nov2026)?.inputPerMillion, 0.10)
        XCTAssertEqual(catalog.price(for: "gpt-5-nano", at: nov2026)?.inputPerMillion, 0.05)
        XCTAssertEqual(catalog.price(for: "o3-mini", at: nov2026)?.inputPerMillion, 1.10)
        XCTAssertEqual(catalog.price(for: "models/gemini-2.5-pro", at: nov2026)?.inputPerMillion, 1.25)

        XCTAssertEqual(catalog.price(for: "gemini-4-carbon-medium", at: nov2026)?.inputPerMillion, 2.0)
        XCTAssertEqual(catalog.price(for: "gemini-4-carbon-medium", at: dec2026)?.inputPerMillion, 4.0)
        XCTAssertEqual(catalog.price(for: "gemini-3.8-flash", at: nov2026)?.inputPerMillion, 0.75)
        XCTAssertEqual(catalog.price(for: "gemini-3.8-flash", at: jan2027)?.inputPerMillion, 1.50)

        XCTAssertEqual(catalog.price(for: "Orchestrator (Neon)", at: nov2026)?.inputPerMillion, 3.0)
        XCTAssertEqual(catalog.price(for: "Orchestrator (Neon-n)", at: nov2026)?.inputPerMillion, 3.0)
        XCTAssertTrue(PricingCatalog.isGeminiQuotaFamily("Orchestrator (Neon-n)"))
        XCTAssertTrue(PricingCatalog.isGemini4Model("Orchestrator (Neon-n)"))
        XCTAssertFalse(PricingCatalog.isGeminiQuotaFamily("claude-opus-4-6"))
        XCTAssertFalse(PricingCatalog.isGemini4Model("claude-opus-4-6"))

        let gpt54 = catalog.price(for: "gpt-5-4", at: nov2026)!
        XCTAssertEqual(gpt54.costUSD(uncachedInput: 100_000, cacheRead: 0, output: 0), 0.25, accuracy: 1e-6)
        XCTAssertEqual(gpt54.costUSD(uncachedInput: 300_000, cacheRead: 0, output: 0), 1.50, accuracy: 1e-6)
        XCTAssertEqual(gpt54.cacheSavingsUSD(cacheRead: 200_000, uncachedInput: 100_000), 0.90, accuracy: 1e-6)
    }

    func testUsageLedgerPersistenceFlushSchemaGuardCorruptBackupSymlinkSkipAnd0600Perms() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("xctest-ledger-\(UUID().uuidString)", isDirectory: true)
        let brainDir = tmp.appendingPathComponent("brain", isDirectory: true)
        let convDir = brainDir.appendingPathComponent("conv-1/.system_generated/logs", isDirectory: true)
        let ledgerURL = tmp.appendingPathComponent("ledger.json")
        try fm.createDirectory(at: convDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let fixedNow = ISO8601DateParser.parse("2026-11-25T06:05:00Z")!

        let transcriptURL = convDir.appendingPathComponent("transcript.jsonl")
        let line1 = #"{"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-11-25T06:00:00Z","model":"unknown","input_tokens":10000,"cache_read_tokens":50000,"output_tokens":1000}"# + "\n"
        try line1.write(to: transcriptURL, atomically: true, encoding: .utf8)

        // Symlinked transcript must be skipped by TranscriptIndex.
        let secretFile = tmp.appendingPathComponent("secret.jsonl")
        let secretLine = #"{"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-11-25T06:00:00Z","model":"gemini-4-neon-medium","input_tokens":999999,"cache_read_tokens":0,"output_tokens":1}"# + "\n"
        try secretLine.write(to: secretFile, atomically: true, encoding: .utf8)
        let symlinkConvDir = brainDir.appendingPathComponent("conv-symlink/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: symlinkConvDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkConvDir.appendingPathComponent("transcript.jsonl"), withDestinationURL: secretFile)

        let index = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL)
        let first = index.refresh()
        XCTAssertEqual(first.records.count, 1)
        XCTAssertEqual(first.conversationCount, 1)
        XCTAssertTrue(fm.fileExists(atPath: ledgerURL.path))

        let attrs = try fm.attributesOfItem(atPath: ledgerURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(perms & 0o777, 0o600)

        let line2 = #"{"step_index":2,"type":"PLANNER_RESPONSE","created_at":"2026-11-25T06:00:10Z","model":"gemini-4-neon-medium","input_tokens":2000,"cache_read_tokens":0,"output_tokens":200}"# + "\n"
        let fh = try FileHandle(forWritingTo: transcriptURL)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data(line2.utf8))
        try fh.close()

        let second = index.refresh()
        XCTAssertEqual(second.records.count, 2)
        XCTAssertTrue(second.records.allSatisfy { $0.model == "gemini-4-neon-medium" })
        index.flushLedger()

        try fm.removeItem(at: brainDir.appendingPathComponent("conv-1"))
        let reloaded = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL).refresh()
        XCTAssertEqual(reloaded.records.count, 2)
        XCTAssertEqual(reloaded.conversationCount, 1)
        XCTAssertEqual(reloaded.records.first?.inputTokens, 10000)

        // Future version must stay untouched.
        let futureURL = tmp.appendingPathComponent("future.json")
        let futurePayload = #"{"version":99,"conversations":{}}"#
        try futurePayload.write(to: futureURL, atomically: true, encoding: .utf8)
        let futureLedger = UsageLedger(fileURL: futureURL)
        _ = futureLedger.mergeAndPersist(liveByConversation: ["c": reloaded.records], now: fixedNow)
        futureLedger.flush(now: fixedNow)
        XCTAssertEqual(try String(contentsOf: futureURL, encoding: .utf8), futurePayload)

        // Corrupt JSON must be backed up to `.corrupt-*.bak` before rebuild.
        let corruptURL = tmp.appendingPathComponent("corrupt-ledger.json")
        try "{not valid json".write(to: corruptURL, atomically: true, encoding: .utf8)
        let corruptLedger = UsageLedger(fileURL: corruptURL)
        _ = corruptLedger.mergeAndPersist(liveByConversation: ["c": reloaded.records], now: fixedNow, forceFlush: true)
        let dirEntries = try fm.contentsOfDirectory(atPath: tmp.path)
        XCTAssertTrue(dirEntries.contains { $0.hasPrefix("corrupt-ledger.json.corrupt-") && $0.hasSuffix(".bak") })

        // Symlink ledger target must not be overwritten.
        let untouched = tmp.appendingPathComponent("untouched.json")
        try "KEEP_ME".write(to: untouched, atomically: true, encoding: .utf8)
        let symlinkLedgerURL = tmp.appendingPathComponent("symlink-ledger.json")
        try fm.createSymbolicLink(at: symlinkLedgerURL, withDestinationURL: untouched)
        let symlinkLedger = UsageLedger(fileURL: symlinkLedgerURL)
        _ = symlinkLedger.mergeAndPersist(liveByConversation: ["c": reloaded.records], now: fixedNow, forceFlush: true)
        XCTAssertEqual(try String(contentsOf: untouched, encoding: .utf8), "KEEP_ME")
    }

    func testQuotaEstimatorCalibrationSafetyPostBouncePersistenceAndRegimeShift() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("xctest-cal-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let calURL = tmp.appendingPathComponent("calibration.json")

        let thinned = QuotaEstimator.thinSamples([
            QuotaEstimator.Sample(u: 0.01, costUSD: 1, tokens: 100, requests: 1),
            QuotaEstimator.Sample(u: 0.02, costUSD: 2, tokens: 200, requests: 2),
            QuotaEstimator.Sample(u: 0.03, costUSD: 3, tokens: 300, requests: 3),
        ], limit: 2)
        XCTAssertEqual(thinned.count, 2)
        XCTAssertEqual(thinned.first?.u, 0.01)
        XCTAssertEqual(thinned.last?.u, 0.03)

        XCTAssertNil(QuotaEstimator.computeTheilSenSlope(samples: [
            QuotaEstimator.Sample(u: 0.05, costUSD: 10, tokens: 1000, requests: 1),
            QuotaEstimator.Sample(u: 0.05, costUSD: 20, tokens: 2000, requests: 2),
            QuotaEstimator.Sample(u: 0.05, costUSD: 30, tokens: 3000, requests: 3),
        ], livePoint: nil, minSpan: 0, minPairDu: 0, value: \.costUSD))

        // Unsorted samples passed directly to computeTheilSenSlope must sort by `u` ascending first.
        let unsortedSlope = QuotaEstimator.computeTheilSenSlope(samples: [
            QuotaEstimator.Sample(u: 0.05, costUSD: 130, tokens: 5_000_000, requests: 12),
            QuotaEstimator.Sample(u: 0.01, costUSD: 106, tokens: 1_000_000, requests: 3),
            QuotaEstimator.Sample(u: 0.03, costUSD: 118, tokens: 3_000_000, requests: 6),
        ], livePoint: nil, value: \.costUSD)
        XCTAssertEqual(unsortedSlope ?? 0, 600.0, accuracy: 1.0)

        let estimator = QuotaEstimator(fileURL: calURL)
        let reset1 = Date(timeIntervalSince1970: 1_800_000_000)
        _ = estimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset1, usedFraction: 0.01, spentCostUSD: 106, spentTokens: 1_000_000, requestCount: 3)
        _ = estimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset1, usedFraction: 0.03, spentCostUSD: 118, spentTokens: 3_000_000, requestCount: 6)
        let est1 = estimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset1, usedFraction: 0.05, spentCostUSD: 130, spentTokens: 5_000_000, requestCount: 12)
        XCTAssertEqual(est1?.fullCostUSD ?? 0, 600.0, accuracy: 1.0)

        _ = estimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset1, usedFraction: 0.10, spentCostUSD: 160, spentTokens: 10_000_000, requestCount: 20)
        let calAttrs = try fm.attributesOfItem(atPath: calURL.path)
        let calPerms = (calAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(calPerms & 0o777, 0o600)

        let reloaded = QuotaEstimator(fileURL: calURL)
        let reset2 = reset1.addingTimeInterval(7 * 86_400)
        let warm = reloaded.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset2, usedFraction: 0.005, spentCostUSD: 3, spentTokens: 500_000, requestCount: 2)
        XCTAssertEqual(warm?.usedPriorOnly, true)
        XCTAssertEqual(warm?.fullCostUSD ?? 0, 600.0, accuracy: 5.0)

        // Out-of-order older resetEpoch must not corrupt current cycle.
        let stale = reloaded.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset1, usedFraction: 0.50, spentCostUSD: 300, spentTokens: 30_000_000, requestCount: 50)
        XCTAssertEqual(stale?.fullCostUSD ?? 0, 600.0, accuracy: 5.0)

        // Single-point cross-device offset must stay anchored to prior (> $200).
        let crossDevice = reloaded.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset2, usedFraction: 0.21, spentCostUSD: 6, spentTokens: 600_000, requestCount: 8)
        XCTAssertEqual(crossDevice?.isBlendedWithPrior, true)
        XCTAssertGreaterThan(crossDevice?.fullCostUSD ?? 0, 200.0)

        // Mid-cycle quota bounce must persist `awaitingPostBounceSlope` across reload until a fresh 3-point slope forms.
        let bounce1 = reloaded.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset2, usedFraction: 0.05, spentCostUSD: 100, spentTokens: 10_000_000, requestCount: 10)
        XCTAssertEqual(bounce1?.usedPriorOnly, true)
        let afterRestart = QuotaEstimator(fileURL: calURL)
        let bounce2 = afterRestart.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset2, usedFraction: 0.06, spentCostUSD: 106, spentTokens: 11_000_000, requestCount: 11)
        XCTAssertEqual(bounce2?.usedPriorOnly, true)
        let bounce3 = afterRestart.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset2, usedFraction: 0.08, spentCostUSD: 118, spentTokens: 13_000_000, requestCount: 12)
        XCTAssertEqual(bounce3?.usedPriorOnly, false)
        XCTAssertEqual(bounce3?.fullCostUSD ?? 0, 600.0, accuracy: 5.0)

        // Genuine multi-point regime shift in reset3.
        let reset3 = reset2.addingTimeInterval(7 * 86_400)
        _ = afterRestart.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset3, usedFraction: 0.02, spentCostUSD: 30, spentTokens: 2_000_000, requestCount: 4)
        _ = afterRestart.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset3, usedFraction: 0.04, spentCostUSD: 60, spentTokens: 4_000_000, requestCount: 8)
        let shifted = afterRestart.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset3, usedFraction: 0.06, spentCostUSD: 90, spentTokens: 6_000_000, requestCount: 12)
        XCTAssertEqual(shifted?.isBlendedWithPrior, false)
        XCTAssertEqual(shifted?.fullCostUSD ?? 0, 1500.0, accuracy: 1.0)

        // Legacy v1 JSON without `awaitingPostBounceSlope` key must decode cleanly.
        let legacyURL = tmp.appendingPathComponent("legacy-cal.json")
        let legacyJSON = """
        {"version":1,"windows":{"legacy@test.com|weekly":{"resetEpoch":1800000000,"samples":[],"priorCostUSD":500,"priorTokens":5000000,"lastUsed":0.1,"lastRequests":10,"lastCostUSD":50,"lastTokens":500000}}}
        """
        try legacyJSON.write(to: legacyURL, atomically: true, encoding: .utf8)
        let legacyEstimator = QuotaEstimator(fileURL: legacyURL)
        let legacyWarm = legacyEstimator.observeAndEstimateWeekly(
            accountKey: "legacy@test.com",
            resetTime: reset1,
            usedFraction: 0.005,
            spentCostUSD: 2,
            spentTokens: 200_000,
            requestCount: 1
        )
        XCTAssertEqual(legacyWarm?.fullCostUSD ?? 0, 500.0, accuracy: 1.0)

        // Non-finite inputs must never trap.
        _ = legacyEstimator.observeAndEstimateWeekly(
            accountKey: "legacy@test.com",
            resetTime: reset1,
            usedFraction: .nan,
            spentCostUSD: .infinity,
            spentTokens: 0,
            requestCount: 0
        )
    }

    func testQuotaEstimatorCompositionDrift14PointRegressionAndKActRollover() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("xctest-cal-drift-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let calURL = tmp.appendingPathComponent("calibration.json")

        let resetEpoch = 1_800_000_000.0
        let resetDate = Date(timeIntervalSince1970: resetEpoch)
        // Seed prior = $1,683.16 via v1 JSON (simulating previous week archived prior).
        let seedJSON = """
        {"version":1,"windows":{"drift@test.com|weekly":{"resetEpoch":\(Int(resetEpoch)),"samples":[],"priorCostUSD":1683.16,"priorTokens":5000000000,"lastUsed":0,"lastRequests":0,"lastCostUSD":0,"lastTokens":0}}}
        """
        try seedJSON.write(to: calURL, atomically: true, encoding: .utf8)

        // Real captured 14-point afternoon dataset with model composition drift (neon-high -> neon-xhigh).
        let points: [(u: Double, cost: Double, req: Int)] = [
            (0.14519, 328.62, 4352),
            (0.15250, 331.19, 4384),
            (0.15452, 338.47, 4533),
            (0.15671, 345.89, 4637),
            (0.16035, 348.13, 4650),
            (0.16250, 362.38, 4897),
            (0.16580, 373.44, 5014),
            (0.17060, 377.86, 5053),
            (0.17291, 392.70, 5228),
            (0.17713, 395.61, 5239),
            (0.18115, 413.87, 5433),
            (0.19015, 431.04, 5598),
            (0.19380, 443.65, 5726),
            (0.19690, 451.10, 5823),
        ]

        let estimator = QuotaEstimator(fileURL: calURL)
        var lastEst: QuotaCapacityEstimate?
        let baseCapture = resetDate.addingTimeInterval(-3 * 86_400)
        for (idx, pt) in points.enumerated() {
            let tok = Int((pt.u * 6_890_000_000.0).rounded())
            lastEst = estimator.observeAndEstimateWeekly(
                accountKey: "drift@test.com",
                resetTime: resetDate,
                usedFraction: pt.u,
                spentCostUSD: pt.cost,
                spentTokens: tok,
                requestCount: pt.req,
                capturedAt: baseCapture.addingTimeInterval(Double(idx) * 600.0),
                planTier: "Ultra"
            )
        }

        let est = try XCTUnwrap(lastEst)
        // Must NOT falsely trigger regime shift despite raw Theil-Sen slope ~$2,618 (> 1.45 * $1,683.16).
        XCTAssertTrue(est.isBlendedWithPrior, "Composition drift must stay blended with prior instead of triggering regime shift")
        XCTAssertFalse(est.usedPriorOnly)
        XCTAssertGreaterThanOrEqual(est.fullCostUSD, 2300.0)
        XCTAssertLessThanOrEqual(est.fullCostUSD, 2460.0)

        // Rolling into the next week must archive k_act (~$2,457), NOT raw Theil-Sen (~$2,618).
        let nextReset = resetDate.addingTimeInterval(7 * 86_400)
        let afterRollover = estimator.observeAndEstimateWeekly(
            accountKey: "drift@test.com",
            resetTime: nextReset,
            usedFraction: 0.005,
            spentCostUSD: 10.0,
            spentTokens: 30_000_000,
            requestCount: 2,
            capturedAt: resetDate.addingTimeInterval(3600),
            planTier: "Ultra"
        )
        let rolled = try XCTUnwrap(afterRollover)
        XCTAssertTrue(rolled.usedPriorOnly)
        // 0.5 * 1683.16 + 0.5 * ~2457 ≈ 2070 (well below 0.5 * 1683.16 + 0.5 * 2618 ≈ 2150).
        XCTAssertGreaterThan(rolled.fullCostUSD, 2000.0)
        XCTAssertLessThan(rolled.fullCostUSD, 2110.0)
    }

    func testQuotaEstimatorBounceDebouncingAndZeroingReset() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("xctest-cal-bounce-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let calURL = tmp.appendingPathComponent("calibration.json")

        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        let t0 = reset.addingTimeInterval(-4 * 86_400)
        let seedJSON = """
        {"version":1,"windows":{"bounce@test.com|weekly":{"resetEpoch":\(Int(reset.timeIntervalSince1970)),"samples":[],"priorCostUSD":1000,"priorTokens":10000000,"lastUsed":0,"lastRequests":0,"lastCostUSD":0,"lastTokens":0}}}
        """
        try seedJSON.write(to: calURL, atomically: true, encoding: .utf8)

        let estimator = QuotaEstimator(fileURL: calURL)
        _ = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.10, spentCostUSD: 100, spentTokens: 1_000_000, requestCount: 10, capturedAt: t0)
        _ = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.12, spentCostUSD: 120, spentTokens: 1_200_000, requestCount: 12, capturedAt: t0.addingTimeInterval(600))
        let steady = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.15, spentCostUSD: 150, spentTokens: 1_500_000, requestCount: 15, capturedAt: t0.addingTimeInterval(1200))
        XCTAssertEqual(steady?.sampleCount, 3)

        // Single soft drop of 0.006 (within 0.005–0.02): must NOT clear samples.
        let soft1 = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.144, spentCostUSD: 151, spentTokens: 1_510_000, requestCount: 16, capturedAt: t0.addingTimeInterval(1800))
        XCTAssertEqual(soft1?.sampleCount, 3, "Single soft dip (-0.006) must not clear samples")
        XCTAssertEqual(soft1?.usedPriorOnly, false)

        // Re-evaluating the exact same snapshot (same capturedAt) must NOT confirm the bounce.
        let softSameSnap = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.144, spentCostUSD: 151, spentTokens: 1_510_000, requestCount: 16, capturedAt: t0.addingTimeInterval(1800))
        XCTAssertEqual(softSameSnap?.sampleCount, 3, "Duplicate snapshot tick must not count as second consecutive drop")

        // Recovery clears pendingBounceU so a later single dip still does not wipe samples.
        let recovered = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.155, spentCostUSD: 155, spentTokens: 1_550_000, requestCount: 17, capturedAt: t0.addingTimeInterval(2400))
        XCTAssertEqual(recovered?.sampleCount, 4)

        let softAfterRecover1 = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.149, spentCostUSD: 156, spentTokens: 1_560_000, requestCount: 18, capturedAt: t0.addingTimeInterval(3000))
        XCTAssertEqual(softAfterRecover1?.sampleCount, 4, "First soft drop after recovery must remain pending")

        // Second consecutive drop with newer capturedAt confirms bounce and resets samples to [sample].
        let softConfirmed = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.148, spentCostUSD: 157, spentTokens: 1_570_000, requestCount: 19, capturedAt: t0.addingTimeInterval(3600))
        XCTAssertEqual(softConfirmed?.sampleCount, 1, "Second consecutive soft drop must confirm bounce and reset samples")
        XCTAssertEqual(softConfirmed?.usedPriorOnly, true, "Post-bounce must hold prior until fresh multi-point slope forms")

        // Rebuild 3 points after bounce.
        _ = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.160, spentCostUSD: 169, spentTokens: 1_690_000, requestCount: 21, capturedAt: t0.addingTimeInterval(4200))
        let rebuilt = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.180, spentCostUSD: 189, spentTokens: 1_890_000, requestCount: 24, capturedAt: t0.addingTimeInterval(4800))
        XCTAssertEqual(rebuilt?.sampleCount, 3)
        XCTAssertEqual(rebuilt?.usedPriorOnly, false)

        // Hard drop (> 0.02) must reset immediately on the very first observation.
        let hardBounce = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.150, spentCostUSD: 190, spentTokens: 1_900_000, requestCount: 25, capturedAt: t0.addingTimeInterval(5400))
        XCTAssertEqual(hardBounce?.sampleCount, 1, "Hard drop (> 0.02) must reset samples immediately")
        XCTAssertEqual(hardBounce?.usedPriorOnly, true)

        // Rebuild 3 points before testing debounced `u == 0` zeroing protection.
        _ = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.165, spentCostUSD: 205, spentTokens: 2_050_000, requestCount: 27, capturedAt: t0.addingTimeInterval(6000))
        let beforeZero = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.180, spentCostUSD: 220, spentTokens: 2_200_000, requestCount: 29, capturedAt: t0.addingTimeInterval(6600))
        XCTAssertEqual(beforeZero?.sampleCount, 3)

        // Single `u == 0` glitch (e.g. snapshot missing `remainingFraction`): must NOT clear samples.
        let zeroGlitch1 = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.0, spentCostUSD: 220, spentTokens: 2_200_000, requestCount: 29, capturedAt: t0.addingTimeInterval(7200))
        XCTAssertEqual(zeroGlitch1?.sampleCount, 3, "Single u == 0 glitch must NOT clear samples")
        XCTAssertEqual(zeroGlitch1?.usedPriorOnly, true)

        // Re-evaluating the same `u == 0` snapshot (same capturedAt) must STILL not clear samples.
        let zeroSameTick = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.0, spentCostUSD: 220, spentTokens: 2_200_000, requestCount: 29, capturedAt: t0.addingTimeInterval(7200))
        XCTAssertEqual(zeroSameTick?.sampleCount, 3, "Duplicate u == 0 snapshot tick must NOT confirm zeroing")

        // Normal non-zero recovery clears pending zero state and keeps all prior samples intact.
        let zeroRecovered = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.190, spentCostUSD: 230, spentTokens: 2_300_000, requestCount: 31, capturedAt: t0.addingTimeInterval(7800))
        XCTAssertEqual(zeroRecovered?.sampleCount, 4, "Non-zero recovery after single u == 0 glitch must preserve samples")
        XCTAssertEqual(zeroRecovered?.usedPriorOnly, false)

        // Two consecutive `u == 0` observations with DISTINCT capturedAt confirm mid-cycle zeroing.
        let zeroPending = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.0, spentCostUSD: 230, spentTokens: 2_300_000, requestCount: 31, capturedAt: t0.addingTimeInterval(8400))
        XCTAssertEqual(zeroPending?.sampleCount, 4, "First u == 0 after recovery must stay pending")
        let zeroConfirmed = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.0, spentCostUSD: 230, spentTokens: 2_300_000, requestCount: 31, capturedAt: t0.addingTimeInterval(9000))
        XCTAssertEqual(zeroConfirmed?.sampleCount, 0, "Second consecutive u == 0 with distinct capturedAt must clear samples")
        XCTAssertEqual(zeroConfirmed?.usedPriorOnly, true)

        // First post-zero point must still stay on prior (awaitingPostBounceSlope == true).
        let postZero1 = estimator.observeAndEstimateWeekly(accountKey: "bounce@test.com", resetTime: reset, usedFraction: 0.02, spentCostUSD: 250, spentTokens: 2_500_000, requestCount: 33, capturedAt: t0.addingTimeInterval(9600))
        XCTAssertEqual(postZero1?.sampleCount, 1)
        XCTAssertEqual(postZero1?.usedPriorOnly, true)
    }

    func testQuotaEstimatorEarlyWeekHeavyUsageAdaptiveShiftThresholdNegativeCase() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("xctest-cal-earlyheavy-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let calURL = tmp.appendingPathComponent("calibration.json")

        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        let t0 = reset.addingTimeInterval(-6 * 86_400)
        // Prior = $1,683.16; short span = 0.035 (u: 0.015 -> 0.050) with settlement lag lifting both k_s and k_c to $2,600 (1.545x > 1.45).
        // With adaptive threshold 1.45 + 0.01/0.035 = 1.736, must NOT falsely trigger Regime Shift.
        let seedJSON = """
        {"version":1,"windows":{"heavy@test.com|weekly":{"resetEpoch":\(Int(reset.timeIntervalSince1970)),"samples":[],"priorCostUSD":1683.16,"priorTokens":5000000000,"lastUsed":0,"lastRequests":0,"lastCostUSD":0,"lastTokens":0}}}
        """
        try seedJSON.write(to: calURL, atomically: true, encoding: .utf8)

        let estimator = QuotaEstimator(fileURL: calURL)
        _ = estimator.observeAndEstimateWeekly(accountKey: "heavy@test.com", resetTime: reset, usedFraction: 0.015, spentCostUSD: 39.0, spentTokens: 110_000_000, requestCount: 4, capturedAt: t0, planTier: "Ultra")
        _ = estimator.observeAndEstimateWeekly(accountKey: "heavy@test.com", resetTime: reset, usedFraction: 0.030, spentCostUSD: 78.0, spentTokens: 220_000_000, requestCount: 8, capturedAt: t0.addingTimeInterval(600), planTier: "Ultra")
        let est = try XCTUnwrap(estimator.observeAndEstimateWeekly(accountKey: "heavy@test.com", resetTime: reset, usedFraction: 0.050, spentCostUSD: 130.0, spentTokens: 365_000_000, requestCount: 12, capturedAt: t0.addingTimeInterval(1200), planTier: "Ultra"))

        XCTAssertTrue(est.isBlendedWithPrior, "Short-span early-week 1.545x surge must stay blended under adaptive threshold 1.45 + 0.01/span")
        XCTAssertFalse(est.usedPriorOnly)
        XCTAssertLessThan(est.fullCostUSD, 2400.0)
        XCTAssertGreaterThan(est.fullCostUSD, 2150.0)
    }

    func testQuotaEstimatorOutOfOrderEarlyResetAndAnchorDrift() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("xctest-cal-anom-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let calURL = tmp.appendingPathComponent("calibration.json")

        let reset1 = Date(timeIntervalSince1970: 1_800_000_000)
        let seedJSON = """
        {"version":1,"windows":{"acct@test.com|weekly":{"resetEpoch":\(Int(reset1.timeIntervalSince1970)),"samples":[],"priorCostUSD":600,"priorTokens":6000000,"lastUsed":0,"lastRequests":0,"lastCostUSD":0,"lastTokens":0}}}
        """
        try seedJSON.write(to: calURL, atomically: true, encoding: .utf8)

        let estimator = QuotaEstimator(fileURL: calURL)
        let t1 = reset1.addingTimeInterval(-4 * 86_400)
        _ = estimator.observeAndEstimateWeekly(accountKey: "acct@test.com", resetTime: reset1, usedFraction: 0.04, spentCostUSD: 24, spentTokens: 240_000, requestCount: 5, capturedAt: t1, planTier: "Pro")
        _ = estimator.observeAndEstimateWeekly(accountKey: "acct@test.com", resetTime: reset1, usedFraction: 0.08, spentCostUSD: 48, spentTokens: 480_000, requestCount: 10, capturedAt: t1.addingTimeInterval(600), planTier: "Pro")
        let beforeAnomaly = estimator.observeAndEstimateWeekly(accountKey: "acct@test.com", resetTime: reset1, usedFraction: 0.12, spentCostUSD: 240, spentTokens: 2_400_000, requestCount: 20, capturedAt: t1.addingTimeInterval(1200), planTier: "Pro")
        XCTAssertEqual(beforeAnomaly?.sampleCount, 3)

        // Isolated out-of-order test (same planTier, older capturedAt): must be ignored without altering samples or prior.
        let outOfOrder = estimator.observeAndEstimateWeekly(accountKey: "acct@test.com", resetTime: reset1, usedFraction: 0.50, spentCostUSD: 999, spentTokens: 9_999_000, requestCount: 99, capturedAt: t1.addingTimeInterval(-60), planTier: "Pro")
        XCTAssertEqual(outOfOrder?.usedPriorOnly, true)
        XCTAssertEqual(outOfOrder?.fullCostUSD ?? 0, 600.0, accuracy: 1.0)
        XCTAssertEqual(outOfOrder?.sampleCount, 3)

        // Early reset: newer capturedAt, earlier (but still future) resetTime -> accepted, resets samples, preserves prior ($600).
        let tEarly = t1.addingTimeInterval(2400)
        let earlyReset = reset1.addingTimeInterval(-2 * 86_400)
        let afterEarly = estimator.observeAndEstimateWeekly(accountKey: "acct@test.com", resetTime: earlyReset, usedFraction: 0.01, spentCostUSD: 10, spentTokens: 100_000, requestCount: 2, capturedAt: tEarly, planTier: "pro")
        XCTAssertEqual(afterEarly?.usedPriorOnly, true, "Early reset must await post-bounce slope and return prior")
        XCTAssertEqual(afterEarly?.fullCostUSD ?? 0, 600.0, accuracy: 1.0, "Early reset must NOT overwrite historical prior")
        XCTAssertEqual(afterEarly?.sampleCount, 1)

        // Populate >= 8% usage and >= 10 requests in the earlyReset cycle, then trigger non-full-week anchor drift (< 6 days forward while capturedAt < earlyReset - 120s).
        _ = estimator.observeAndEstimateWeekly(accountKey: "acct@test.com", resetTime: earlyReset, usedFraction: 0.05, spentCostUSD: 120, spentTokens: 1_200_000, requestCount: 8, capturedAt: tEarly.addingTimeInterval(600), planTier: "pro")
        _ = estimator.observeAndEstimateWeekly(accountKey: "acct@test.com", resetTime: earlyReset, usedFraction: 0.10, spentCostUSD: 300, spentTokens: 3_000_000, requestCount: 15, capturedAt: tEarly.addingTimeInterval(1200), planTier: "pro")

        let tDrift = tEarly.addingTimeInterval(1800)
        let driftedReset = earlyReset.addingTimeInterval(3 * 86_400)
        let afterDrift = estimator.observeAndEstimateWeekly(accountKey: "acct@test.com", resetTime: driftedReset, usedFraction: 0.0, spentCostUSD: 0, spentTokens: 0, requestCount: 0, capturedAt: tDrift, planTier: "pro")
        XCTAssertEqual(afterDrift?.usedPriorOnly, true)
        XCTAssertEqual(afterDrift?.fullCostUSD ?? 0, 600.0, accuracy: 1.0, "Non-full-week anchor drift must NOT archive dirty cycle into prior")
        XCTAssertEqual(afterDrift?.sampleCount, 0)
    }

    func testQuotaEstimatorPlanTierSanitizationFallbackCompatAndUpgradeSuppression() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("xctest-cal-tier-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let calURL = tmp.appendingPathComponent("calibration.json")

        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        let t0 = reset.addingTimeInterval(-3 * 86_400)
        // Existing window with priorCostUSD == nil (no tier switch): fallbackPriorCostUSD must still seed prior.
        let seedJSON = """
        {"version":1,"windows":{"tier@test.com|weekly":{"resetEpoch":\(Int(reset.timeIntervalSince1970)),"samples":[],"lastUsed":0,"lastRequests":0,"lastCostUSD":0,"lastTokens":0}}}
        """
        try seedJSON.write(to: calURL, atomically: true, encoding: .utf8)

        let estimator = QuotaEstimator(fileURL: calURL)
        let seeded = estimator.observeAndEstimateWeekly(
            accountKey: "tier@test.com",
            resetTime: reset,
            usedFraction: 0.005,
            spentCostUSD: 3,
            spentTokens: 30_000,
            requestCount: 1,
            fallbackPriorCostUSD: 600,
            fallbackPriorTokens: 6_000_000,
            capturedAt: t0,
            planTier: "  Google   AI_Pro!! /ignored\n"
        )
        XCTAssertEqual(seeded?.usedPriorOnly, true, "Existing window without prior must still seed from fallbackPriorCostUSD")
        XCTAssertEqual(seeded?.fullCostUSD ?? 0, 600.0, accuracy: 1.0)

        // Verify persisted planTier is strictly sanitized to `[a-z0-9 _-]` and length <= 32.
        let diskText = try String(contentsOf: calURL, encoding: .utf8)
        XCTAssertTrue(diskText.contains("\"planTier\" : \"google ai_pro ignored\"") || diskText.contains("\"planTier\":\"google ai_pro ignored\""),
                      "Persisted planTier must strip punctuation/newlines and collapse spaces")
        XCTAssertFalse(diskText.contains("!!"))
        XCTAssertFalse(diskText.contains("/"))

        // Plan tier upgrade to Ultra: clears old prior and suppresses stale fallbackPriorCostUSD even across restarts.
        let upgradeStart = estimator.observeAndEstimateWeekly(
            accountKey: "tier@test.com",
            resetTime: reset,
            usedFraction: 0.005,
            spentCostUSD: 10,
            spentTokens: 100_000,
            requestCount: 1,
            fallbackPriorCostUSD: 600,
            fallbackPriorTokens: 6_000_000,
            capturedAt: t0.addingTimeInterval(600),
            planTier: "Ultra"
        )
        XCTAssertNil(upgradeStart, "Plan tier upgrade must clear old prior and enter cold start")

        let reloaded = QuotaEstimator(fileURL: calURL)
        let afterRestartStillCold = reloaded.observeAndEstimateWeekly(
            accountKey: "tier@test.com",
            resetTime: reset,
            usedFraction: 0.008,
            spentCostUSD: 16,
            spentTokens: 160_000,
            requestCount: 2,
            fallbackPriorCostUSD: 600,
            fallbackPriorTokens: 6_000_000,
            capturedAt: t0.addingTimeInterval(1200),
            planTier: "ultra"
        )
        XCTAssertNil(afterRestartStillCold, "tierResetPriorSuppressed must persist across reload so stale fallback cannot resurrect old Pro prior")

        let ultraCold = reloaded.observeAndEstimateWeekly(
            accountKey: "tier@test.com",
            resetTime: reset,
            usedFraction: 0.03,
            spentCostUSD: 60,
            spentTokens: 600_000,
            requestCount: 6,
            fallbackPriorCostUSD: 600,
            fallbackPriorTokens: 6_000_000,
            capturedAt: t0.addingTimeInterval(1800),
            planTier: "ultra"
        )
        XCTAssertEqual(ultraCold?.isBlendedWithPrior, false)
        XCTAssertEqual(ultraCold?.usedPriorOnly, false)
        XCTAssertEqual(ultraCold?.fullCostUSD ?? 0, 2000.0, accuracy: 1.0)
    }

    func testMADOutlierQuarantineDropsSpikes() {
        let agg = UsageAggregator()
        let now = ISO8601DateParser.parse("2026-11-28T10:00:00Z")!
        var recs: [TranscriptRecord] = []
        for i in 0..<6 {
            recs.append(TranscriptRecord(
                timestamp: now.addingTimeInterval(Double(-200 + i * 10)),
                model: "gemini-4-neon-medium",
                inputTokens: 1000,
                cacheReadTokens: 0,
                outputTokens: 400,
                conversationId: "c1"
            ))
        }
        recs.append(TranscriptRecord(
            timestamp: now.addingTimeInterval(-148),
            model: "gemini-4-neon-medium",
            inputTokens: 1000,
            cacheReadTokens: 0,
            outputTokens: 780,
            conversationId: "c1"
        ))
        let report = agg.aggregate(records: recs, conversationCount: 1, now: now)
        let avg = report.outputSpeed.recent5mTokPerSec ?? 0
        XCTAssertGreaterThanOrEqual(avg, 35.0)
        XCTAssertLessThanOrEqual(avg, 45.0)
    }

    func testSilentCLISyncerAuthFailureClassification() {
        let networkEOFFail = """
        I1127 16:39:24.641 keyring.go:64] keyringAuth: loaded token, expiry=2026-11-27 16:42:25 +0800 CST expired=false
        W1127 16:39:29.648 browser.go:256] token refresh failed due to network error: Post "https://oauth2.googleapis.com/token": EOF
        """
        if case .failed = SilentCLISyncer.classifyAuthProbeFailure(logText: networkEOFFail, sawAuthenticatingTimeout: true) {
            // expected
        } else {
            XCTFail("Transient network error during OAuth refresh must not return .authRequired")
        }

        let wakeTimeout = "I1126 19:03:28.164 keyring.go:64] keyringAuth: loaded token, expired=false"
        if case .failed = SilentCLISyncer.classifyAuthProbeFailure(logText: wakeTimeout, sawAuthenticatingTimeout: true) {
            // expected
        } else {
            XCTFail("Loaded keyring token timeout must not return .authRequired")
        }

        let revoked = #"E1128 browser.go:260] {"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#
        XCTAssertEqual(SilentCLISyncer.classifyAuthProbeFailure(logText: revoked, sawAuthenticatingTimeout: false), .authRequired)
        XCTAssertEqual(SilentCLISyncer.classifyAuthProbeFailure(logText: "", sawAuthenticatingTimeout: true), .authRequired)
    }

    func testRunningAgentDetectorTopLevelSubagentTimezoneLessAndBusyFallback() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("xctest-agents-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let dbURL = tmp.appendingPathComponent("conversation_summaries.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        if let db {
            defer { sqlite3_close(db) }
            let sql = """
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY,
                title TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT '',
                nesting_depth INTEGER NOT NULL DEFAULT 0,
                parent_conversation_id TEXT NOT NULL DEFAULT '',
                killed NUMERIC NOT NULL DEFAULT 0,
                last_modified_time DATETIME NOT NULL
            );
            INSERT INTO conversation_summaries VALUES ('top-1', 'Main Task A', 'CASCADE_RUN_STATUS_RUNNING', 0, '', 0, '2026-11-28 07:34:08.83818+00:00');
            INSERT INTO conversation_summaries VALUES ('sub-1', 'Subagent 1', 'CASCADE_RUN_STATUS_RUNNING', 1, 'top-1', 0, '2026-11-28 07:34:10.123456+00:00');
            INSERT INTO conversation_summaries VALUES ('sub-2', 'Nested Subagent', 'CASCADE_RUN_STATUS_RUNNING', 2, 'sub-1', 0, '2026-11-28 07:34:11.000+00:00');
            INSERT INTO conversation_summaries VALUES ('top-2', 'Main Task B', 'CASCADE_RUN_STATUS_RUNNING', 0, '', 0, '2026-11-28 07:30:00');
            INSERT INTO conversation_summaries VALUES ('corrupt-ts', 'Bad Timestamp', 'CASCADE_RUN_STATUS_RUNNING', 0, '', 0, 'not-a-timestamp');
            INSERT INTO conversation_summaries VALUES ('killed-1', 'Killed Task', 'CASCADE_RUN_STATUS_RUNNING', 0, '', 1, '2026-11-28 07:34:00+00:00');
            INSERT INTO conversation_summaries VALUES ('stale-1', 'Crash Leftover', 'CASCADE_RUN_STATUS_RUNNING', 0, '', 0, '2026-11-27 00:00:00+00:00');
            """
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        }

        // Verify timezone-less SQLite timestamp parses as UTC.
        XCTAssertNotNil(RunningAgentDetector.parseSQLiteTimestamp("2026-11-28 07:30:00"))
        XCTAssertNil(RunningAgentDetector.parseSQLiteTimestamp("not-a-timestamp"))

        let now = try XCTUnwrap(RunningAgentDetector.parseSQLiteTimestamp("2026-11-28 07:35:00.000+00:00"))
        let detector = RunningAgentDetector(
            desktopDatabaseURL: dbURL,
            cliDatabaseURL: tmp.appendingPathComponent("missing-cli.db")
        )
        let live = detector.detect(desktopProcessAlive: true, cliProcessAlive: true, now: now)
        XCTAssertEqual(live.totalCount, 2)
        XCTAssertEqual(live.desktopAgents.first(where: { $0.id == "top-1" })?.subagentCount, 2)
        XCTAssertEqual(live.desktopAgents.first(where: { $0.id == "top-2" })?.subagentCount, 0)
        XCTAssertNil(live.desktopAgents.first(where: { $0.id == "corrupt-ts" }))

        // Simulate SQLITE_BUSY by holding an EXCLUSIVE lock on another connection:
        // detector must preserve last-known agents instead of flashing empty.
        var lockDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &lockDB), SQLITE_OK)
        if let lockDB {
            defer {
                _ = sqlite3_exec(lockDB, "ROLLBACK;", nil, nil, nil)
                sqlite3_close(lockDB)
            }
            XCTAssertEqual(sqlite3_exec(lockDB, "BEGIN EXCLUSIVE;", nil, nil, nil), SQLITE_OK)
            let whileBusy = detector.detect(desktopProcessAlive: true, cliProcessAlive: true, now: now)
            XCTAssertEqual(whileBusy.totalCount, 2)
        }

        // Dead process clears cached running agents immediately.
        XCTAssertEqual(detector.detect(desktopProcessAlive: false, cliProcessAlive: false, now: now).totalCount, 0)
    }
}
