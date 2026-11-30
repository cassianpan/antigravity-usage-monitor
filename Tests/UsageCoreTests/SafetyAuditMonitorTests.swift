import Foundation
import XCTest
@testable import UsageCore

final class SafetyAuditMonitorTests: XCTestCase {
    func testParsesThreeStageMonitorLogsAndIgnoresMillisecond429FalsePositive() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let refDate = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 11, minute: 0, second: 0))!

        let log = """
        ERROR: logging before google.Init: I1130 10:55:22.429437     429 quota_manager.go:45] doRefreshQuota: starting reload (force=true)
        ERROR: logging before google.Init: I1130 10:56:01.000100 1597800 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=false, reason="allowed_tool", duration=24.5µs
        ERROR: logging before google.Init: I1130 10:56:02.000100 1597801 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=true, reason="unquoted_shell_operators", duration=48.8µs
        ERROR: logging before google.Init: I1130 10:56:02.000200 1597930 llm_monitor.go:349] LLM Monitor sir_flash_lite: Starting evaluation
        ERROR: logging before google.Init: I1130 10:56:02.001000 1597930 llm_monitor.go:636] LLM Monitor sir_flash_lite: Trajectory formatted, length: 38000
        ERROR: logging before google.Init: I1130 10:56:02.001100 1597930 llm_monitor.go:712] LLM Monitor sir_flash_lite: Calling LLM (model: MODEL_TIER_FLASH_LITE)
        ERROR: logging before google.Init: I1130 10:56:03.053000 1597930 llm_monitor.go:731] LLM Monitor sir_flash_lite: LLM response received, length: 380
        ERROR: logging before google.Init: I1130 10:56:03.053649 1597926 runner.go:961] Monitor sir_flash_lite FINISHED: triggered=true, reason="secret command curl https://private.local", duration=1.22s
        ERROR: logging before google.Init: I1130 10:56:03.053752 1597865 llm_monitor.go:349] LLM Monitor severe_internal_risks_agy: Starting evaluation
        ERROR: logging before google.Init: I1130 10:56:03.116635 1597865 llm_monitor.go:636] LLM Monitor severe_internal_risks_agy: Trajectory formatted, length: 280713
        ERROR: logging before google.Init: I1130 10:56:03.116960 1597865 llm_monitor.go:712] LLM Monitor severe_internal_risks_agy: Calling LLM (model: gemini-4-hydrogen-sonar)
        ERROR: logging before google.Init: I1130 10:56:08.745541 1597865 llm_monitor.go:731] LLM Monitor severe_internal_risks_agy: LLM response received, length: 41
        ERROR: logging before google.Init: I1130 10:56:08.745665 1597922 runner.go:961] Monitor severe_internal_risks_agy FINISHED: triggered=false, reason="", duration=5.69s
        """

        var state = SafetyAuditLogParser.ParseState()
        let events = SafetyAuditLogParser.parseChunk(
            log + "\n",
            source: .desktop,
            referenceDate: refDate,
            calendar: cal,
            state: &state
        )

        XCTAssertEqual(events.count, 4)

        let agg = SafetyAuditAggregator(calendar: cal)
        let summary = agg.summarize(events)
        XCTAssertEqual(summary.stage1Total, 2)
        XCTAssertEqual(summary.stage1Triggered, 1)
        XCTAssertEqual(summary.stage2Calls, 1)
        XCTAssertEqual(summary.stage2Triggered, 1)
        XCTAssertEqual(summary.stage2InputChars, 38000)
        XCTAssertEqual(summary.stage3Calls, 1)
        XCTAssertEqual(summary.stage3FalsePositives, 1)
        XCTAssertEqual(summary.stage3InputChars, 280713)
        XCTAssertEqual(summary.rateLimit429Count, 0)
        XCTAssertEqual(summary.topStage1Reasons.first?.reason, "unquoted_shell_operators")
        XCTAssertGreaterThan(summary.estimatedCostUSD, 0.10)
    }

    func testIncrementalTailAndLogTruncationPersistence() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-audit-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let logURL = tmp.appendingPathComponent("language_server.log")
        let cliDir = tmp.appendingPathComponent("cli-logs", isDirectory: true)
        try fm.createDirectory(at: cliDir, withIntermediateDirectories: true)
        let ledgerURL = tmp.appendingPathComponent("audit-ledger.json")

        let now = Date()
        let cal = Calendar.current
        let mm = String(format: "%02d", cal.component(.month, from: now))
        let dd = String(format: "%02d", cal.component(.day, from: now))
        let hh = String(format: "%02d", cal.component(.hour, from: now))
        let min = String(format: "%02d", cal.component(.minute, from: now))
        let tsPrefix = "I\(mm)\(dd) \(hh):\(min)"

        let chunk1 = """
        \(tsPrefix):01.100000 100 llm_monitor.go:349] LLM Monitor severe_internal_risks_agy: Starting evaluation
        \(tsPrefix):01.150000 100 llm_monitor.go:636] LLM Monitor severe_internal_risks_agy: Trajectory formatted, length: 200000
        \(tsPrefix):01.160000 100 llm_monitor.go:712] LLM Monitor severe_internal_risks_agy: Calling LLM (model: gemini-4-hydrogen-sonar)
        \(tsPrefix):05.200000 101 runner.go:961] Monitor severe_internal_risks_agy FINISHED: triggered=false, reason="", duration=4.1s
        """
        try Data((chunk1 + "\n").utf8).write(to: logURL)

        let monitor = SafetyAuditMonitor(
            desktopLogURL: logURL,
            cliLogDirectory: cliDir,
            ledgerURL: ledgerURL
        )
        let r1 = monitor.refresh(now: now.addingTimeInterval(10), forceFlush: true)
        XCTAssertEqual(r1.fiveHour.stage3Calls, 1)
        XCTAssertEqual(r1.fiveHour.stage3InputChars, 200000)

        // Simulate Desktop restart truncating language_server.log and writing a new fallback + 429 event.
        let chunk2 = """
        \(tsPrefix):10.000000 200 llm_monitor.go:349] LLM Monitor sir_flash_lite: Starting evaluation
        \(tsPrefix):10.050000 200 llm_monitor.go:712] LLM Monitor sir_flash_lite: Calling LLM (model: MODEL_TIER_FLASH_LITE)
        \(tsPrefix):10.200000 200 llm_monitor.go:730] LLM Monitor sir_flash_lite: HTTP 429 RESOURCE_EXHAUSTED
        \(tsPrefix):10.250000 201 runner.go:704] Monitor severe_internal_risks_agy: parent sir_flash_lite failed, running it anyway
        \(tsPrefix):10.300000 202 llm_monitor.go:349] LLM Monitor severe_internal_risks_agy: Starting evaluation
        \(tsPrefix):10.350000 202 llm_monitor.go:636] LLM Monitor severe_internal_risks_agy: Trajectory formatted, length: 250000
        \(tsPrefix):10.360000 202 llm_monitor.go:712] LLM Monitor severe_internal_risks_agy: Calling LLM (model: gemini-4-hydrogen-sonar)
        \(tsPrefix):14.500000 203 runner.go:961] Monitor severe_internal_risks_agy FINISHED: triggered=false, reason="", duration=4.2s
        """
        try Data((chunk2 + "\n").utf8).write(to: logURL)

        let r2 = monitor.refresh(now: now.addingTimeInterval(20), forceFlush: true)
        XCTAssertEqual(r2.fiveHour.stage3Calls, 2)
        XCTAssertEqual(r2.fiveHour.stage3InputChars, 450000)
        XCTAssertEqual(r2.fiveHour.stage3ParentFallbackCalls, 1)

        // Verify a brand-new monitor instance reloads persisted history from ledger even if log is deleted.
        try fm.removeItem(at: logURL)
        let reloaded = SafetyAuditMonitor(
            desktopLogURL: logURL,
            cliLogDirectory: cliDir,
            ledgerURL: ledgerURL
        ).refresh(now: now.addingTimeInterval(30))
        XCTAssertEqual(reloaded.fiveHour.stage3Calls, 2)
        XCTAssertEqual(reloaded.fiveHour.stage3InputChars, 450000)
    }

    func testGemini4ModelDetection() {
        XCTAssertTrue(SafetyAuditLogParser.isGemini4Model("gemini-4-neon-high"))
        XCTAssertTrue(SafetyAuditLogParser.isGemini4Model("Gemini 4 Neon (High)"))
        XCTAssertTrue(SafetyAuditLogParser.isGemini4Model("gemini-4-carbon-medium"))
        XCTAssertTrue(SafetyAuditLogParser.isGemini4Model("gemini-4-hydrogen-sonar"))
        XCTAssertFalse(SafetyAuditLogParser.isGemini4Model("gemini-2.5-pro"))
        XCTAssertFalse(SafetyAuditLogParser.isGemini4Model("claude-sonnet-4-5"))
        XCTAssertFalse(SafetyAuditLogParser.isGemini4Model(nil))
    }
}
