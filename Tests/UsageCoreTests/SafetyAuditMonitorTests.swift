import Darwin
import Foundation
import XCTest
@testable import UsageCore

final class SafetyAuditMonitorTests: XCTestCase {
    private static func makeUTCPlus8Calendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    func testParsesThreeStageMonitorLogsAndIgnoresMillisecond429FalsePositive() throws {
        let cal = Self.makeUTCPlus8Calendar()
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
        XCTAssertGreaterThan(summary.burnMultiplier(visibleCostUSD: 0.20) ?? 0, 1.5)
        XCTAssertGreaterThan(summary.overheadShare(visibleCostUSD: 0.20), 0.30)
    }

    func testIncrementalTailLogTruncationPrivacy429And0600PermsWithFixedClock() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-audit-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let logURL = tmp.appendingPathComponent("language_server.log")
        let cliDir = tmp.appendingPathComponent("cli-logs", isDirectory: true)
        try fm.createDirectory(at: cliDir, withIntermediateDirectories: true)
        let ledgerURL = tmp.appendingPathComponent("audit-ledger.json")

        let cal = Self.makeUTCPlus8Calendar()
        let fixedNow = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 10, minute: 56, second: 0))!
        let tsPrefix = "I1130 10:56"

        let chunk1 = """
        ERROR: logging before google.Init: \(tsPrefix):00.429437     429 quota_manager.go:45] doRefreshQuota: starting reload (force=true)
        ERROR: logging before google.Init: \(tsPrefix):01.000100 1597800 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=true, reason="unquoted_shell_operators", duration=48.8µs
        ERROR: logging before google.Init: \(tsPrefix):01.100000 100 llm_monitor.go:349] LLM Monitor sir_flash_lite: Starting evaluation
        ERROR: logging before google.Init: \(tsPrefix):01.110000 100 llm_monitor.go:636] LLM Monitor sir_flash_lite: Trajectory formatted, length: 38000
        ERROR: logging before google.Init: \(tsPrefix):01.120000 100 runner.go:961] Monitor sir_flash_lite FINISHED: triggered=true, reason="sensitive command text", duration=1.22s
        ERROR: logging before google.Init: \(tsPrefix):01.150000 100 llm_monitor.go:349] LLM Monitor severe_internal_risks_agy: Starting evaluation
        ERROR: logging before google.Init: \(tsPrefix):01.160000 100 llm_monitor.go:636] LLM Monitor severe_internal_risks_agy: Trajectory formatted, length: 200000
        ERROR: logging before google.Init: \(tsPrefix):01.170000 100 llm_monitor.go:712] LLM Monitor severe_internal_risks_agy: Calling LLM (model: gemini-4-hydrogen-sonar)
        ERROR: logging before google.Init: \(tsPrefix):05.200000 101 runner.go:961] Monitor severe_internal_risks_agy FINISHED: triggered=false, reason="", duration=4.1s
        """
        try Data((chunk1 + "\n").utf8).write(to: logURL)
        try fm.setAttributes([.modificationDate: fixedNow.addingTimeInterval(6)], ofItemAtPath: logURL.path)

        let monitor = SafetyAuditMonitor(
            desktopLogURL: logURL,
            cliLogDirectory: cliDir,
            ledgerURL: ledgerURL,
            calendar: cal
        )
        let r1 = monitor.refresh(now: fixedNow.addingTimeInterval(10), forceFlush: true)
        XCTAssertEqual(r1.fiveHour.stage1Total, 1)
        XCTAssertEqual(r1.fiveHour.stage2Calls, 1)
        XCTAssertEqual(r1.fiveHour.stage3Calls, 1)
        XCTAssertEqual(r1.fiveHour.stage3InputChars, 200000)
        XCTAssertEqual(r1.fiveHour.rateLimit429Count, 0)

        // Privacy + 0600 permissions assertions on persisted ledger.
        let ledgerRaw = try String(contentsOf: ledgerURL, encoding: .utf8)
        XCTAssertFalse(ledgerRaw.contains("sensitive command text"))
        let attrs = try fm.attributesOfItem(atPath: ledgerURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(perms & 0o777, 0o600)

        // Simulate Desktop restart truncating language_server.log and writing a real HTTP 429 + fallback event.
        let chunk2 = """
        \(tsPrefix):10.000000 200 llm_monitor.go:349] LLM Monitor sir_flash_lite: Starting evaluation
        \(tsPrefix):10.050000 200 llm_monitor.go:712] LLM Monitor sir_flash_lite: Calling LLM (model: MODEL_TIER_FLASH_LITE)
        \(tsPrefix):10.200000 200 llm_monitor.go:730] LLM Monitor sir_flash_lite: HTTP 429 RESOURCE_EXHAUSTED
        \(tsPrefix):10.220000 201 runner.go:961] Monitor sir_flash_lite FINISHED: triggered=false, reason="err", duration=120ms
        \(tsPrefix):10.250000 201 runner.go:704] Monitor severe_internal_risks_agy: parent sir_flash_lite failed, running it anyway
        \(tsPrefix):10.300000 202 llm_monitor.go:349] LLM Monitor severe_internal_risks_agy: Starting evaluation
        \(tsPrefix):10.350000 202 llm_monitor.go:636] LLM Monitor severe_internal_risks_agy: Trajectory formatted, length: 250000
        \(tsPrefix):10.360000 202 llm_monitor.go:712] LLM Monitor severe_internal_risks_agy: Calling LLM (model: gemini-4-hydrogen-sonar)
        \(tsPrefix):14.500000 203 runner.go:961] Monitor severe_internal_risks_agy FINISHED: triggered=false, reason="", duration=4.2s
        """
        try Data((chunk2 + "\n").utf8).write(to: logURL)
        try fm.setAttributes([.modificationDate: fixedNow.addingTimeInterval(15)], ofItemAtPath: logURL.path)

        let r2 = monitor.refresh(now: fixedNow.addingTimeInterval(20), forceFlush: true)
        XCTAssertEqual(r2.fiveHour.stage3Calls, 2)
        XCTAssertEqual(r2.fiveHour.stage3InputChars, 450000)
        XCTAssertEqual(r2.fiveHour.stage3ParentFallbackCalls, 1)
        XCTAssertEqual(r2.fiveHour.rateLimit429Count, 1)

        // Verify a brand-new monitor instance reloads persisted history from ledger even if log is deleted.
        try fm.removeItem(at: logURL)
        let reloaded = SafetyAuditMonitor(
            desktopLogURL: logURL,
            cliLogDirectory: cliDir,
            ledgerURL: ledgerURL,
            calendar: cal
        ).refresh(now: fixedNow.addingTimeInterval(30))
        XCTAssertEqual(reloaded.fiveHour.stage3Calls, 2)
        XCTAssertEqual(reloaded.fiveHour.stage3InputChars, 450000)
        XCTAssertEqual(reloaded.fiveHour.rateLimit429Count, 1)
        XCTAssertGreaterThan(reloaded.fiveHour.burnMultiplier(visibleCostUSD: 0.20) ?? 0, 1.5)
    }

    func testMultiSourceCLIAndACPLogsSymlinkSkipAndCursorPruning() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-audit-cli-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let desktopURL = tmp.appendingPathComponent("language_server.log")
        let cliDir = tmp.appendingPathComponent("cli-logs", isDirectory: true)
        try fm.createDirectory(at: cliDir, withIntermediateDirectories: true)
        let ledgerURL = tmp.appendingPathComponent("audit-ledger.json")

        let cal = Self.makeUTCPlus8Calendar()
        let fixedNow = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12, minute: 0, second: 0))!

        let desktopLine = "I1130 11:55:01.000100 10 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=false, reason=\"allowed_tool\", duration=10µs\n"
        try Data(desktopLine.utf8).write(to: desktopURL)
        try fm.setAttributes([.modificationDate: fixedNow], ofItemAtPath: desktopURL.path)

        let cliLog = cliDir.appendingPathComponent("cli-1001.log")
        let cliLine = "I1130 11:55:02.000200 20 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=true, reason=\"unknown_command\", duration=20µs\n"
        try Data(cliLine.utf8).write(to: cliLog)
        try fm.setAttributes([.modificationDate: fixedNow], ofItemAtPath: cliLog.path)

        let acpLog = cliDir.appendingPathComponent("acp-server-2002.log")
        let acpLine = "I1130 11:55:03.000300 30 runner.go:961] Monitor sir_flash_lite FINISHED: triggered=false, reason=\"\", duration=150ms\n"
        try Data(acpLine.utf8).write(to: acpLog)
        try fm.setAttributes([.modificationDate: fixedNow], ofItemAtPath: acpLog.path)

        // Ignored file name + symlinked cli-*.log must both be skipped.
        let ignoredLog = cliDir.appendingPathComponent("other-999.log")
        try Data(cliLine.utf8).write(to: ignoredLog)
        let secretLog = tmp.appendingPathComponent("secret.log")
        let secretLine = "I1130 11:55:04.000400 40 runner.go:961] Monitor severe_internal_risks_agy FINISHED: triggered=true, reason=\"\", duration=2s\n"
        try Data(secretLine.utf8).write(to: secretLog)
        try fm.createSymbolicLink(at: cliDir.appendingPathComponent("cli-symlink.log"), withDestinationURL: secretLog)

        let monitor = SafetyAuditMonitor(
            desktopLogURL: desktopURL,
            cliLogDirectory: cliDir,
            ledgerURL: ledgerURL,
            calendar: cal
        )
        let r1 = monitor.refresh(now: fixedNow.addingTimeInterval(60), includeCLIDirectory: true, forceFlush: true)
        XCTAssertEqual(r1.fiveHour.stage1Total, 2)
        XCTAssertEqual(r1.fiveHour.stage1Triggered, 1)
        XCTAssertEqual(r1.fiveHour.stage2Calls, 1)
        XCTAssertEqual(r1.fiveHour.stage3Calls, 0)
        XCTAssertTrue(monitor.trackedCursorPaths.contains { $0.hasSuffix("/cli-1001.log") })
        XCTAssertTrue(monitor.trackedCursorPaths.contains { $0.hasSuffix("/acp-server-2002.log") })
        XCTAssertTrue(monitor.trackedCursorPaths.contains(desktopURL.path))

        // Delete cli-1001.log and refresh -> stale CLI cursor must be pruned while desktop + acp remain.
        try fm.removeItem(at: cliLog)
        _ = monitor.refresh(now: fixedNow.addingTimeInterval(90), includeCLIDirectory: true)
        XCTAssertFalse(monitor.trackedCursorPaths.contains { $0.hasSuffix("/cli-1001.log") })
        XCTAssertTrue(monitor.trackedCursorPaths.contains { $0.hasSuffix("/acp-server-2002.log") })
        XCTAssertTrue(monitor.trackedCursorPaths.contains(desktopURL.path))
    }

    func testOneMegabyteBoundaryDoesNotSplitMultiByteUTF8() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-audit-1mb-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let logURL = tmp.appendingPathComponent("language_server.log")
        let cliDir = tmp.appendingPathComponent("cli-logs", isDirectory: true)
        try fm.createDirectory(at: cliDir, withIntermediateDirectories: true)
        let ledgerURL = tmp.appendingPathComponent("audit-ledger.json")

        let cal = Self.makeUTCPlus8Calendar()
        let fixedNow = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12, minute: 0, second: 0))!

        // Build a monitor line containing 2-byte `µ` (0xC2 0xB5) and 3-byte Chinese characters.
        let prefixBeforeMu = "I1130 11:59:01.000100 777 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=true, reason=\"unquoted_shell_operators\", duration=2500"
        let suffixFromMu = "µs // 中文注释验证\n"
        let targetLineBytes = Array((prefixBeforeMu + suffixFromMu).utf8)
        let muOffsetInLine = prefixBeforeMu.utf8.count

        // Pad before targetLine so byte index 1_048_576 lands strictly BETWEEN 0xC2 and 0xB5 of `µ`.
        let chunkBoundary = 1_048_576
        let paddingNeeded = chunkBoundary - (muOffsetInLine + 1)
        var fileData = Data(capacity: chunkBoundary + targetLineBytes.count + 256)
        let fillerLine = Data((String(repeating: "x", count: 1023) + "\n").utf8)
        while fileData.count + fillerLine.count <= paddingNeeded {
            fileData.append(fillerLine)
        }
        let remainder = paddingNeeded - fileData.count
        if remainder > 0 {
            if remainder == 1 {
                fileData.append(0x0A)
            } else {
                fileData.append(Data(repeating: UInt8(ascii: "z"), count: remainder - 1))
                fileData.append(0x0A)
            }
        }
        XCTAssertEqual(fileData.count + muOffsetInLine + 1, chunkBoundary)
        fileData.append(contentsOf: targetLineBytes)

        try fileData.write(to: logURL)
        try fm.setAttributes([.modificationDate: fixedNow], ofItemAtPath: logURL.path)

        let monitor = SafetyAuditMonitor(
            desktopLogURL: logURL,
            cliLogDirectory: cliDir,
            ledgerURL: ledgerURL,
            calendar: cal
        )
        let report = monitor.refresh(now: fixedNow.addingTimeInterval(10), includeCLIDirectory: false, forceFlush: true)
        XCTAssertEqual(report.fiveHour.stage1Total, 1)
        XCTAssertEqual(report.fiveHour.stage1Triggered, 1)
        XCTAssertEqual(report.fiveHour.topStage1Reasons.first?.reason, "unquoted_shell_operators")
    }

    func testCrossYearGlogHeaderInferenceAndAbsurdFractionalSeconds() throws {
        let cal = Self.makeUTCPlus8Calendar()

        // 1) Reference on Jan 1, 2027 reading Dec 31, 2026 log -> must resolve to 2026.
        let jan1Ref = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 0, minute: 5, second: 0))!
        let dec31Header = try XCTUnwrap(SafetyAuditLogParser.parseGlogHeader(
            "I1231 23:55:00.123456 101 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=false",
            referenceDate: jan1Ref,
            calendar: cal
        ))
        XCTAssertEqual(cal.component(.year, from: Date(timeIntervalSince1970: dec31Header.timestamp)), 2026)
        XCTAssertEqual(cal.component(.month, from: Date(timeIntervalSince1970: dec31Header.timestamp)), 12)
        XCTAssertEqual(cal.component(.day, from: Date(timeIntervalSince1970: dec31Header.timestamp)), 31)

        // 2) Reference on Dec 31, 2026 reading historical Jan 5, 2026 log -> must stay 2026, NOT jump to future 2027.
        let dec31Ref = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 0, second: 0))!
        let jan5Header = try XCTUnwrap(SafetyAuditLogParser.parseGlogHeader(
            "I0105 10:00:00.000000 101 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=false",
            referenceDate: dec31Ref,
            calendar: cal
        ))
        XCTAssertEqual(cal.component(.year, from: Date(timeIntervalSince1970: jan5Header.timestamp)), 2026)
        XCTAssertEqual(cal.component(.month, from: Date(timeIntervalSince1970: jan5Header.timestamp)), 1)

        // 3) Absurd 400-digit fractional second must truncate cleanly without NaN / Int64 trap.
        let longFrac = String(repeating: "9", count: 400)
        let absurdLine = "I1130 10:56:01.\(longFrac) 101 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=false, reason=\"allowed_tool\", duration=10µs\n"
        var state = SafetyAuditLogParser.ParseState()
        let nov30Ref = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 11, minute: 0, second: 0))!
        let events = SafetyAuditLogParser.parseChunk(absurdLine, source: .desktop, referenceDate: nov30Ref, calendar: cal, state: &state)
        XCTAssertEqual(events.count, 1)
        XCTAssertTrue(events[0].t.isFinite)
        XCTAssertFalse(events[0].dedupeKey.isEmpty)
    }

    func testSmallFileGrowthBelow256BytesPreservesParseStateAndSameInodeOverwriteResets() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-audit-small-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let logURL = tmp.appendingPathComponent("language_server.log")
        let cliDir = tmp.appendingPathComponent("cli-logs", isDirectory: true)
        try fm.createDirectory(at: cliDir, withIntermediateDirectories: true)
        let ledgerURL = tmp.appendingPathComponent("audit-ledger.json")

        let cal = Self.makeUTCPlus8Calendar()
        let fixedNow = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12, minute: 0, second: 0))!

        // Step 1: Write <256B starting lines of a multi-line Stage 3 call.
        let part1 = """
        I1130 11:58:01.000000 500 llm_monitor.go:349] LLM Monitor severe_internal_risks_agy: Starting evaluation
        I1130 11:58:01.010000 500 llm_monitor.go:636] LLM Monitor severe_internal_risks_agy: Trajectory formatted, length: 180000
        """ + "\n"
        XCTAssertLessThan(part1.utf8.count, 256)
        try Data(part1.utf8).write(to: logURL)
        try fm.setAttributes([.modificationDate: fixedNow], ofItemAtPath: logURL.path)

        let monitor = SafetyAuditMonitor(
            desktopLogURL: logURL,
            cliLogDirectory: cliDir,
            ledgerURL: ledgerURL,
            calendar: cal
        )
        let r1 = monitor.refresh(now: fixedNow.addingTimeInterval(5), includeCLIDirectory: false)
        XCTAssertEqual(r1.fiveHour.stage3Calls, 0)

        // Step 2: Append remaining lines, growing past 256B -> parseState MUST survive so inChars == 180000.
        let part2 = """
        I1130 11:58:01.020000 500 llm_monitor.go:712] LLM Monitor severe_internal_risks_agy: Calling LLM (model: gemini-4-hydrogen-sonar)
        I1130 11:58:04.500000 501 runner.go:961] Monitor severe_internal_risks_agy FINISHED: triggered=false, reason="", duration=3.5s
        """ + "\n"
        let fh = try FileHandle(forWritingTo: logURL)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data(part2.utf8))
        try fh.close()
        XCTAssertGreaterThan((part1 + part2).utf8.count, 256)
        try fm.setAttributes([.modificationDate: fixedNow.addingTimeInterval(10)], ofItemAtPath: logURL.path)

        let r2 = monitor.refresh(now: fixedNow.addingTimeInterval(15), includeCLIDirectory: false, forceFlush: true)
        XCTAssertEqual(r2.fiveHour.stage3Calls, 1)
        XCTAssertEqual(r2.fiveHour.stage3InputChars, 180000)

        // Step 3: In-place SAME-INODE overwrite with LONGER content -> head fingerprint mismatch must trigger re-read.
        var stBefore = stat()
        XCTAssertEqual(lstat(logURL.path, &stBefore), 0)
        let rewritten = """
        I1130 11:59:10.000000 600 llm_monitor.go:349] LLM Monitor severe_internal_risks_agy: Starting evaluation
        I1130 11:59:10.010000 600 llm_monitor.go:636] LLM Monitor severe_internal_risks_agy: Trajectory formatted, length: 220000
        I1130 11:59:10.020000 600 llm_monitor.go:712] LLM Monitor severe_internal_risks_agy: Calling LLM (model: gemini-4-hydrogen-sonar)
        I1130 11:59:12.000000 600 llm_monitor.go:731] LLM Monitor severe_internal_risks_agy: LLM response received, length: 64
        I1130 11:59:12.500000 601 runner.go:961] Monitor severe_internal_risks_agy FINISHED: triggered=false, reason="", duration=2.5s
        """ + "\n"
        XCTAssertGreaterThan(rewritten.utf8.count, (part1 + part2).utf8.count)
        let rwHandle = try FileHandle(forWritingTo: logURL)
        try rwHandle.truncate(atOffset: 0)
        try rwHandle.write(contentsOf: Data(rewritten.utf8))
        try rwHandle.close()
        try fm.setAttributes([.modificationDate: fixedNow.addingTimeInterval(25)], ofItemAtPath: logURL.path)

        var stAfter = stat()
        XCTAssertEqual(lstat(logURL.path, &stAfter), 0)
        XCTAssertEqual(stBefore.st_ino, stAfter.st_ino)

        let r3 = monitor.refresh(now: fixedNow.addingTimeInterval(30), includeCLIDirectory: false, forceFlush: true)
        XCTAssertEqual(r3.fiveHour.stage3Calls, 2)
        XCTAssertEqual(r3.fiveHour.stage3InputChars, 400000)
    }

    func testStandaloneParentFailedMarkerAndMicrosecondStage1Dedupe() throws {
        let cal = Self.makeUTCPlus8Calendar()
        let refDate = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 11, minute: 0, second: 0))!
        var state = SafetyAuditLogParser.ParseState()

        // Chunk 1 contains ONLY `parent sir_flash_lite failed` WITHOUT the word "Monitor " -> fastMarkers must NOT drop it.
        let standaloneParentFailed = "I1130 10:56:10.000000 201 runner.go:704] parent sir_flash_lite failed, running fallback\n"
        _ = SafetyAuditLogParser.parseChunk(standaloneParentFailed, source: .desktop, referenceDate: refDate, calendar: cal, state: &state)

        let stage3Finished = "I1130 10:56:12.000000 202 runner.go:961] Monitor severe_internal_risks_agy FINISHED: triggered=false, reason=\"\", duration=2s\n"
        let s3Events = SafetyAuditLogParser.parseChunk(stage3Finished, source: .desktop, referenceDate: refDate, calendar: cal, state: &state)
        XCTAssertEqual(s3Events.count, 1)
        XCTAssertTrue(s3Events[0].fallback)

        // Two Stage 1 events in the same millisecond (different microseconds) + same timestamp with different reasonTag must not collide.
        let s1Lines = """
        I1130 10:56:15.000100 300 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=true, reason="unquoted_shell_operators", duration=20µs
        I1130 10:56:15.000250 301 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=true, reason="unquoted_shell_operators", duration=20µs
        I1130 10:56:15.000250 302 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=true, reason="unknown_command", duration=20µs
        """ + "\n"
        let s1Events = SafetyAuditLogParser.parseChunk(s1Lines, source: .desktop, referenceDate: refDate, calendar: cal, state: &state)
        XCTAssertEqual(s1Events.count, 3)
        XCTAssertEqual(Set(s1Events.map(\.dedupeKey)).count, 3)
    }

    func testLedgerFutureVersionCorruptBackupAndSymlinkReject() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-audit-store-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let cal = Self.makeUTCPlus8Calendar()
        let fixedNow = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12, minute: 0, second: 0))!
        let logURL = tmp.appendingPathComponent("language_server.log")
        let cliDir = tmp.appendingPathComponent("cli-logs", isDirectory: true)
        try fm.createDirectory(at: cliDir, withIntermediateDirectories: true)
        try Data("I1130 11:59:00.000000 10 runner.go:961] Monitor agy_tool_safety FINISHED: triggered=false, reason=\"allowed_tool\", duration=10µs\n".utf8).write(to: logURL)
        try fm.setAttributes([.modificationDate: fixedNow], ofItemAtPath: logURL.path)

        // 1) Future schema version remains read-only.
        let futureLedger = tmp.appendingPathComponent("future-audit.json")
        let futurePayload = #"{"version":99,"events":[]}"#
        try futurePayload.write(to: futureLedger, atomically: true, encoding: .utf8)
        let futureMon = SafetyAuditMonitor(desktopLogURL: logURL, cliLogDirectory: cliDir, ledgerURL: futureLedger, calendar: cal)
        _ = futureMon.refresh(now: fixedNow.addingTimeInterval(10), includeCLIDirectory: false, forceFlush: true)
        futureMon.flush(now: fixedNow.addingTimeInterval(12))
        XCTAssertEqual(try String(contentsOf: futureLedger, encoding: .utf8), futurePayload)

        // 2) Corrupt JSON backed up and rebuilt with 0600 perms.
        let corruptLedger = tmp.appendingPathComponent("corrupt-audit.json")
        try "{corrupt".write(to: corruptLedger, atomically: true, encoding: .utf8)
        let corruptMon = SafetyAuditMonitor(desktopLogURL: logURL, cliLogDirectory: cliDir, ledgerURL: corruptLedger, calendar: cal)
        _ = corruptMon.refresh(now: fixedNow.addingTimeInterval(10), includeCLIDirectory: false, forceFlush: true)
        let entries = try fm.contentsOfDirectory(atPath: tmp.path)
        XCTAssertTrue(entries.contains { $0.hasPrefix("corrupt-audit.json.corrupt-") && $0.hasSuffix(".bak") })

        // 3) Symlink ledger target is refused without modifying destination.
        let targetFile = tmp.appendingPathComponent("untouched-target.json")
        try "DO_NOT_TOUCH".write(to: targetFile, atomically: true, encoding: .utf8)
        let symlinkLedger = tmp.appendingPathComponent("symlink-audit.json")
        try fm.createSymbolicLink(at: symlinkLedger, withDestinationURL: targetFile)
        let symlinkMon = SafetyAuditMonitor(desktopLogURL: logURL, cliLogDirectory: cliDir, ledgerURL: symlinkLedger, calendar: cal)
        _ = symlinkMon.refresh(now: fixedNow.addingTimeInterval(10), includeCLIDirectory: false, forceFlush: true)
        XCTAssertEqual(try String(contentsOf: targetFile, encoding: .utf8), "DO_NOT_TOUCH")
    }

    func testGemini4ModelDetection() {
        XCTAssertTrue(SafetyAuditLogParser.isGemini4Model("gemini-4-neon-high"))
        XCTAssertTrue(SafetyAuditLogParser.isGemini4Model("Gemini 4 Neon (High)"))
        XCTAssertTrue(SafetyAuditLogParser.isGemini4Model("Orchestrator (Neon-n)"))
        XCTAssertTrue(SafetyAuditLogParser.isGemini4Model("gemini-4-carbon-medium"))
        XCTAssertTrue(SafetyAuditLogParser.isGemini4Model("gemini-4-hydrogen-sonar"))
        XCTAssertTrue(PricingCatalog.isGemini4Model("gemini-4-argon-trial"))
        XCTAssertFalse(SafetyAuditLogParser.isGemini4Model("gemini-2.5-pro"))
        XCTAssertFalse(SafetyAuditLogParser.isGemini4Model("claude-sonnet-4-5"))
        XCTAssertFalse(SafetyAuditLogParser.isGemini4Model(nil))
    }
}
