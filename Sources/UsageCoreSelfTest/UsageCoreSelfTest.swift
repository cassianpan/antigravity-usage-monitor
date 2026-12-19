import Darwin
import Foundation
import os
import SQLite3
import Synchronization
import UsageCore

@MainActor
private final class TestRunner {
    var passed = 0
    var failed = 0

    func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL [\(file):\(line)] \(message)\n", stderr)
        }
    }

    func runCase(_ name: String, _ block: () throws -> Void) {
        do {
            try block()
            print("  ✓ \(name)")
        } catch {
            failed += 1
            fputs("  ✗ \(name) threw error: \(error)\n", stderr)
        }
    }
}

@main
struct UsageCoreSelfTest {
    static func main() {
        let cliArgs = Array(CommandLine.arguments.dropFirst())
        if let first = cliArgs.first {
            if first == AgySyncWrapper.flag {
                Darwin.exit(AgySyncWrapper.run(arguments: Array(cliArgs.dropFirst())))
            }
            if first == CLILoginSupervisor.flag {
                Darwin.exit(CLILoginSupervisor.run(arguments: Array(cliArgs.dropFirst())))
            }
            if first == "--smoke-telemetry", cliArgs.count >= 2 {
                Darwin.exit(runTelemetrySmoke(rootPath: cliArgs[1]))
            }
        }

        MainActor.assumeIsolated {
            runAllTests()
        }
    }

    private static func runTelemetrySmoke(rootPath: String) -> Int32 {
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        let brainDir = root.appendingPathComponent("brain", isDirectory: true)
        let convDir = root.appendingPathComponent("conversations", isDirectory: true)
        let ledgerURL = root.appendingPathComponent("smoke-ledger.json", isDirectory: false)

        let t0 = Date()
        let index = TranscriptIndex(
            brainDirectory: brainDir,
            ledgerURL: ledgerURL,
            conversationsDirectory: convDir
        )
        let cold = index.refresh()
        let coldMs = Date().timeIntervalSince(t0) * 1000.0

        let t1 = Date()
        _ = index.refresh()
        let hotMs = Date().timeIntervalSince(t1) * 1000.0

        // Compute per-conversation DB match rate on conversations that have both transcript records and a DB file.
        let reader = ConversationTelemetryReader(conversationsDirectory: convDir)
        let byConv = Dictionary(grouping: cold.records, by: \.conversationId)
        var convWithDB = 0
        var totalRecordsWithDB = 0
        var matchedRecords = 0
        var invalidThinkingCount = 0
        var withThinking = 0
        var withStreaming = 0
        var unpricedModels = Set<String>()
        let pricing = PricingCatalog.default

        for (cid, recs) in byConv {
            if case .loaded(let rows, _, _) = reader.readGenMetadata(for: cid), !rows.isEmpty {
                convWithDB += 1
                totalRecordsWithDB += recs.count
                let enriched = ConversationTelemetryReader.enrichRecords(recs, with: rows, pricing: pricing, resolveModels: true)
                matchedRecords += enriched.matchedCount
                for rec in enriched.records {
                    if let k = rec.thinkingTokens {
                        withThinking += 1
                        if k > rec.outputTokens { invalidThinkingCount += 1 }
                    }
                    if rec.streamingMs != nil { withStreaming += 1 }
                    if pricing.price(for: rec.model, at: rec.timestamp) == nil {
                        unpricedModels.insert(rec.model)
                    }
                }
            }
        }

        let matchRatePct = totalRecordsWithDB > 0
            ? (Double(matchedRecords) / Double(totalRecordsWithDB)) * 100.0
            : 0.0

        print(String(format: "SMOKE_STATS conversations=%d convWithDB=%d recordsInDBConvs=%d matched=%d matchRate=%.2f%% invalidThinking=%d withThinking=%d withStreaming=%d unpricedAfterEnrich=%d coldMs=%.1f hotMs=%.1f",
                     cold.conversationCount, convWithDB, totalRecordsWithDB, matchedRecords, matchRatePct,
                     invalidThinkingCount, withThinking, withStreaming, unpricedModels.count, coldMs, hotMs))
        return (invalidThinkingCount == 0 && (totalRecordsWithDB == 0 || matchRatePct >= 95.0)) ? 0 : 1
    }

    @MainActor
    private static func runAllTests() {
        let runner = TestRunner()
        func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
            runner.check(condition(), message, file: file, line: line)
        }
        func runCase(_ name: String, _ block: () throws -> Void) {
            runner.runCase(name, block)
        }
        print("Running UsageCoreSelfTest (CommandLineTools-compatible test suite)...")

        runCase("S1: TranscriptParser parses valid lines and skips corrupted/non-token lines") {
            let jsonl = """
            {"step_index":0,"type":"USER_INPUT","created_at":"2026-11-23T06:35:24Z","content":"hi"}
            {broken json line
            {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-11-23T06:35:49Z","model":"gemini-2.5-pro","input_tokens":7677,"cache_read_tokens":22582,"output_tokens":587}
            {"step_index":2,"type":"PLANNER_RESPONSE","created_at":"2026-11-23T06:36:10.500Z","model":"gemini-4-neon-medium","input_tokens":5000,"cache_read_tokens":30000,"output_tokens":500}
            """
            let records = TranscriptParser().parseData(Data(jsonl.utf8), conversationId: "conv-1")
            check(records.count == 2, "Expected 2 valid records, got \(records.count)")
            check(records[0].totalInputTokens == 30259, "Expected totalInputTokens 30259")
            check(records[1].model == "gemini-4-neon-medium", "Expected second model gemini-4-neon-medium")
        }

        runCase("S1: TranscriptIndex incremental cursor reads appended lines without duplication") {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("usage-selftest-index-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempRoot) }

            let logsDir = tempRoot.appendingPathComponent("conv-a/.system_generated/logs", isDirectory: true)
            try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
            let fileURL = logsDir.appendingPathComponent("transcript.jsonl")

            let l1 = "{\"created_at\":\"2026-11-23T06:00:00Z\",\"model\":\"gemini-2.5-flash\",\"input_tokens\":1000,\"cache_read_tokens\":4000,\"output_tokens\":200}\n"
            try l1.write(to: fileURL, atomically: true, encoding: .utf8)

            let index = TranscriptIndex(brainDirectory: tempRoot)
            let p1 = index.refresh()
            check(p1.records.count == 1 && p1.conversationCount == 1, "Pass 1 count mismatch")

            let l2 = "{\"created_at\":\"2026-11-23T06:10:00Z\",\"type\":\"CHECKPOINT\",\"source\":\"SYSTEM\",\"input_tokens\":500,\"cache_read_tokens\":4500,\"output_tokens\":150}\n"
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(l2.utf8))
            try handle.close()

            let p2 = index.refresh()
            check(p2.records.count == 2 && p2.records[1].cacheReadTokens == 4500, "Pass 2 incremental append mismatch")
            check(p2.records[1].model == "gemini-2.5-flash", "CHECKPOINT without model should inherit conversation's lastKnownModel, got \(p2.records[1].model)")
        }

        runCase("S1: UsageAggregator computes cache hit rate, 14d trend, and flags unpriced models (D5)") {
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

            let report = UsageAggregator(pricing: .default, calendar: calendar)
                .aggregate(records: records, conversationCount: 2, now: now)

            check(report.today.uncachedInputTokens == 150_000, "Today uncached input mismatch")
            check(report.today.cacheReadTokens == 950_000, "Today cache read mismatch")
            check(abs(report.today.cacheHitRate - (950_000.0 / 1_100_000.0)) < 0.0001, "Cache hit rate mismatch")
            check(report.today.hasUnpricedModels == true, "Must flag unpriced model")
            check(report.today.unpricedModels == ["experimental-mystery-9b"], "Unpriced model list mismatch")
            check(report.dailyTrend.count == 14, "Expected 14-day trend")
            check(report.dailyTrend.last?.totalTokens == 1_115_000, "Last day total tokens mismatch")
        }

        runCase("S2: QuotaEvaluator computes Safe Line, staleness, and auto-resets after reset_time (D5)") {
            let now = ISO8601DateParser.parse("2026-11-23T12:00:00Z")!
            let capturedAt = now.addingTimeInterval(-45 * 60)
            let fiveHourReset = ISO8601DateParser.parse("2026-11-23T14:30:00Z")!
            let weeklyReset = ISO8601DateParser.parse("2026-11-28T12:00:00Z")!

            let snapshot = StatusLineSnapshot(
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
                planTier: "Pro",
                capturedAt: capturedAt
            )

            let report = QuotaEvaluator(staleThresholdSeconds: 30 * 60).evaluate(snapshot: snapshot, now: now)
            check(report.isStale == true, "45m snapshot should be stale")
            check(report.primaryFiveHour?.usedPercentageInt == 62, "5h used % should be 62")
            check(report.primaryFiveHour?.isOverPace == true, "5h should be over pace")
            check(report.primaryWeekly?.usedPercentageInt == 20, "Weekly used % should be 20")
            check(report.primaryWeekly?.isOverPace == false, "Weekly should be under pace")

            // Past reset_time -> auto zero
            let pastSnapshot = StatusLineSnapshot(
                quota: [
                    "gemini-5h": StatusLineQuotaBucket(
                        remainingFraction: 0.12,
                        resetTime: ISO8601DateFormatter().string(from: now.addingTimeInterval(-600)),
                        resetInSeconds: 0
                    ),
                ],
                capturedAt: now.addingTimeInterval(-3600)
            )
            let pastReport = QuotaEvaluator().evaluate(snapshot: pastSnapshot, now: now)
            check(pastReport.primaryFiveHour?.isResetElapsed == true, "Should mark reset elapsed")
            check(pastReport.primaryFiveHour?.usedPercentageInt == 0, "Should drop to 0% locally")

            // Inactive bucket with Unix epoch 1970-01-01 should NOT be marked as elapsed reset
            let inactiveSnapshot = StatusLineSnapshot(
                quota: [
                    "3p-5h": StatusLineQuotaBucket(
                        remainingFraction: 1.0,
                        resetTime: "1970-01-01T00:00:00Z",
                        resetInSeconds: 0
                    ),
                ],
                capturedAt: now
            )
            let inactiveReport = QuotaEvaluator().evaluate(snapshot: inactiveSnapshot, now: now)
            check(inactiveReport.primaryFiveHour?.resetTime == nil, "Epoch reset_time should normalize to nil")
            check(inactiveReport.primaryFiveHour?.isResetElapsed == false, "Unused bucket must not be marked reset elapsed")
            check(inactiveReport.primaryFiveHour?.remainingPercentageInt == 100, "Remaining % must equal 100 - used %")

            // First 10% (30 min) of 5-hour window is settling -> 1% usage must NOT trigger over-pace warning
            let settlingSnapshot = StatusLineSnapshot(
                quota: [
                    "gemini-5h": StatusLineQuotaBucket(
                        remainingFraction: 0.985,
                        resetTime: ISO8601DateFormatter().string(from: now.addingTimeInterval(5 * 3600 - 60)),
                        resetInSeconds: 17940
                    ),
                ],
                capturedAt: now
            )
            let settlingReport = QuotaEvaluator().evaluate(snapshot: settlingSnapshot, now: now)
            check(settlingReport.primaryFiveHour?.usedPercentageInt == 1, "Expected 1% used")
            check(settlingReport.primaryFiveHour?.isPaceSettling == true, "First 30 min of 5h window should be settling")
            check(settlingReport.primaryFiveHour?.isOverPace == false, "Settling window must not trigger over-pace")
        }

        runCase("S3: StatusLineBridgeInstaller direct install, script execution, and clean uninstall (D3)") {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agy-selftest-direct-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

            let settingsURL = tempDir.appendingPathComponent("settings.json")
            try "{\"verbosity\": \"medium\"}\n".write(to: settingsURL, atomically: true, encoding: .utf8)

            let installer = StatusLineBridgeInstaller(cliConfigDirectory: tempDir)
            let installed = try installer.install()
            check(installed == .installedDirect, "Expected installedDirect")
            check(FileManager.default.fileExists(atPath: installer.backupSettingsURL.path), "Backup must exist")

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [installer.bridgeScriptURL.path]
            let inPipe = Pipe()
            process.standardInput = inPipe
            try process.run()
            inPipe.fileHandleForWriting.write(Data("{\"plan_tier\":\"Pro\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.9}}}".utf8))
            try inPipe.fileHandleForWriting.close()
            process.waitUntilExit()
            check(process.terminationStatus == 0, "Bridge script exit 0")

            let loaded = QuotaEvaluator().loadSnapshot(from: installer.snapshotURL)
            check(loaded?.planTier == "Pro", "Snapshot planTier mismatch")

            try installer.uninstall()
            check(installer.status() == .notInstalled(existingCommand: nil), "Expected uninstalled")
            let restoredJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
            check(restoredJSON?["verbosity"] as? String == "medium", "Unrelated setting preserved")
            check(restoredJSON?["statusLine"] == nil, "statusLine removed")
        }

        runCase("S3: StatusLineBridgeInstaller chains existing custom script and restores exact config (D3)") {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agy-selftest-chain-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

            let customScript = tempDir.appendingPathComponent("my-custom.sh")
            try "#!/bin/sh\ncat >/dev/null\necho 'CUSTOM_STATUS_OK'\n".write(to: customScript, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: customScript.path)

            let settingsURL = tempDir.appendingPathComponent("settings.json")
            let initial: [String: Any] = [
                "statusLine": [
                    "type": "command",
                    "command": customScript.path,
                    "padding": 1,
                    "stack_with_default": false,
                ]
            ]
            try JSONSerialization.data(withJSONObject: initial, options: [.prettyPrinted]).write(to: settingsURL)

            let installer = StatusLineBridgeInstaller(cliConfigDirectory: tempDir)
            let installed = try installer.install()
            check(installed == .installedChained(originalCommand: customScript.path), "Expected chained install")

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [installer.bridgeScriptURL.path]
            let inPipe = Pipe()
            let outPipe = Pipe()
            process.standardInput = inPipe
            process.standardOutput = outPipe
            try process.run()
            inPipe.fileHandleForWriting.write(Data("{\"email\":\"test@example.com\"}".utf8))
            try inPipe.fileHandleForWriting.close()
            process.waitUntilExit()

            let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            check(process.terminationStatus == 0 && out == "CUSTOM_STATUS_OK", "Chained stdout must be forwarded")
            check(QuotaEvaluator().loadSnapshot(from: installer.snapshotURL)?.email == "test@example.com", "Chained snapshot saved")

            try installer.uninstall()
            let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
            let sl = restored?["statusLine"] as? [String: Any]
            check(sl?["command"] as? String == customScript.path && sl?["padding"] as? Int == 1, "Exact original statusLine restored")
        }

        runCase("S4: AppVersionComparator & UpdateChecker parse release assets and verify SHA-256") {
            check(AppVersionComparator.isNewer("v0.1.3", than: "0.1.2") == true, "0.1.3 > 0.1.2")
            check(AppVersionComparator.isNewer("v0.2.0", than: "0.1.9") == true, "0.2.0 > 0.1.9")
            check(AppVersionComparator.isNewer("1.0.0", than: "0.9.9") == true, "1.0.0 > 0.9.9")
            check(AppVersionComparator.isNewer("v0.1.3", than: "0.1.3") == false, "0.1.3 == 0.1.3")
            check(AppVersionComparator.isNewer("v0.1.2", than: "0.1.3") == false, "0.1.2 < 0.1.3")
            check(AppVersionComparator.isNewer("v0.1.3-beta.1", than: "0.1.2") == true, "Pre-release suffix stripped")

            let sampleJSON = """
            {
              "tag_name": "v0.1.4",
              "html_url": "https://github.com/cassianpan/antigravity-usage-monitor/releases/tag/v0.1.4",
              "body": "## What's New\\n- In-app updater",
              "assets": [
                {"name": "AntigravityUsageMonitor-0.1.4-macOS-arm64.dmg", "browser_download_url": "https://github.com/cassianpan/antigravity-usage-monitor/releases/download/v0.1.4/app.dmg"},
                {"name": "AntigravityUsageMonitor-0.1.4-macOS-arm64.zip", "browser_download_url": "https://github.com/cassianpan/antigravity-usage-monitor/releases/download/v0.1.4/app.zip"},
                {"name": "SHA256SUMS.txt", "browser_download_url": "https://github.com/cassianpan/antigravity-usage-monitor/releases/download/v0.1.4/SHA256SUMS.txt"}
              ]
            }
            """
            let res = try UpdateChecker.decodeGitHubRelease(Data(sampleJSON.utf8), currentVersion: "0.1.3")
            if case .updateAvailable(let info) = res {
                check(info.version == "0.1.4", "Expected 0.1.4")
                check(info.zipURL?.absoluteString == "https://github.com/cassianpan/antigravity-usage-monitor/releases/download/v0.1.4/app.zip", "Expected macOS zip asset URL")
                check(info.checksumsURL?.absoluteString == "https://github.com/cassianpan/antigravity-usage-monitor/releases/download/v0.1.4/SHA256SUMS.txt", "Expected SHA256SUMS.txt URL")
                check(info.releaseNotes.contains("In-app updater"), "Expected release notes body")
            } else {
                check(false, "Expected .updateAvailable")
            }

            let untrustedJSON = """
            {
              "tag_name": "v0.1.4",
              "html_url": "https://github.com/cassianpan/antigravity-usage-monitor/releases/tag/v0.1.4",
              "assets": [
                {"name": "AntigravityUsageMonitor-0.1.4-macOS-arm64.zip", "browser_download_url": "https://example.com/evil.zip"},
                {"name": "SHA256SUMS.txt", "browser_download_url": "http://github.com/insecure/SHA256SUMS.txt"}
              ]
            }
            """
            do {
                _ = try UpdateChecker.decodeGitHubRelease(Data(untrustedJSON.utf8), currentVersion: "0.1.3")
                check(false, "Untrusted asset host must throw UpdateCheckerError.untrustedURL")
            } catch UpdateCheckerError.untrustedURL {
                check(true, "Untrusted asset host rejected with untrustedURL")
            }

            let payload = Data("hello-antigravity".utf8)
            let expected = UpdateChecker.sha256Hex(of: payload)
            let sumsText = """
            aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  AntigravityUsageMonitor-0.1.4-macOS-arm64.dmg
            \(expected)  AntigravityUsageMonitor-0.1.4-macOS-arm64.zip
            """
            let parsed = UpdateChecker.parseSHA256(from: sumsText, matchingFileName: "AntigravityUsageMonitor-0.1.4-macOS-arm64.zip")
            check(parsed == expected, "SHA256SUMS parser must match exact zip filename")
            check(UpdateChecker.parseSHA256(from: sumsText, matchingFileName: "missing.zip", requireFileNameMatch: true) == nil, "Missing filename in SHA256SUMS must return nil")
            check(UpdateChecker.parseSHA256(from: "not-a-valid-hash  app.zip", matchingFileName: "app.zip") == nil, "Non-64-hex hash must be rejected")
            check(UpdateChecker.verifySHA256(data: payload, expectedHex: expected) == true, "SHA-256 verify must succeed")
            check(UpdateChecker.verifySHA256(data: Data("tampered".utf8), expectedHex: expected) == false, "SHA-256 verify must reject tampered data")
        }

        runner.runCase("ProcessControl: writeMergedSettings preserves user fields") {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("aum-test-merge-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: dir) }

            let userSettings = dir.appendingPathComponent("user-settings.json")
            try #"{"modelProvider":"custom","trustedWorkspaces":["/tmp"],"statusLine":{"command":"old"}}"#.write(
                to: userSettings, atomically: true, encoding: .utf8
            )
            let probeScript = dir.appendingPathComponent("probe.sh")
            let mergedURL = try CLIProbeSupport.writeMergedSettings(
                probeScriptURL: probeScript,
                into: dir,
                userSettingsURL: userSettings
            )
            let data = try Data(contentsOf: mergedURL)
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            check(obj?["modelProvider"] as? String == "custom", "Merged settings must preserve user modelProvider")
            let sl = obj?["statusLine"] as? [String: Any]
            check(sl?["command"] as? String == probeScript.path, "Merged settings must override statusLine.command")
        }

        runner.runCase("ProcessControl: AgySyncWrapper kills SIGHUP/SIGTERM-ignoring child on pipe EOF") {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("aum-test-wrapper-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: dir) }

            let pidFile = dir.appendingPathComponent("child.pid")
            let mockAgy = dir.appendingPathComponent("mock-agy.sh")
            let script = """
            #!/bin/sh
            trap '' HUP TERM
            echo $$ > '\(pidFile.path)'
            sleep 60
            """
            try script.write(to: mockAgy, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockAgy.path)

            let settingsFile = dir.appendingPathComponent("settings.json")
            try "{}".write(to: settingsFile, atomically: true, encoding: .utf8)

            var masterFD: Int32 = -1
            var slaveFD: Int32 = -1
            check(openpty(&masterFD, &slaveFD, nil, nil, nil) == 0, "openpty must succeed")
            var wdPipe: [Int32] = [-1, -1]
            var pidPipe: [Int32] = [-1, -1]
            check(pipe(&wdPipe) == 0 && pipe(&pidPipe) == 0, "pipes must succeed")

            let selfExec = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
            let wrapperPID = try PosixSpawn.spawn(
                PosixSpawn.Options(
                    executable: selfExec,
                    arguments: [
                        AgySyncWrapper.flag,
                        "--agy", mockAgy.path,
                        "--settings", settingsFile.path,
                        "--cwd", dir.path,
                        "--timeout", "10",
                        "--watchdog-fd", "3",
                        "--pid-fd", "4",
                    ],
                    dup2Map: [
                        (slaveFD, STDIN_FILENO),
                        (slaveFD, STDOUT_FILENO),
                        (slaveFD, STDERR_FILENO),
                        (wdPipe[0], 3),
                        (pidPipe[1], 4),
                    ],
                    setProcessGroup: true,
                    closeOnExecDefault: true
                )
            )
            _ = close(slaveFD); _ = close(wdPipe[0]); _ = close(pidPipe[1])

            var buf = [UInt8](repeating: 0, count: 64)
            let n = read(pidPipe[0], &buf, buf.count)
            _ = close(pidPipe[0])
            let childPID = pid_t(String(decoding: buf[0..<max(0, n)], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
            check(childPID > 0, "Wrapper must report child PID")

            // Wait briefly for mock script to enter trap + sleep.
            let waitStart = Date()
            while !fm.fileExists(atPath: pidFile.path) && Date().timeIntervalSince(waitStart) < 2.0 {
                usleep(20_000)
            }
            check(kill(childPID, 0) == 0, "Mock agy child must be alive before parent EOF")

            // Simulate parent SIGKILL by closing watchdog write FD without writing "G".
            _ = close(wdPipe[1])

            var st: Int32 = 0
            let killDeadline = Date().addingTimeInterval(1.5)
            var wrapperExited = false
            while Date() < killDeadline {
                if waitpid(wrapperPID, &st, WNOHANG) == wrapperPID {
                    wrapperExited = true
                    break
                }
                usleep(20_000)
            }
            _ = close(masterFD)

            let childDead = (kill(childPID, 0) != 0 && errno == ESRCH)
            check(wrapperExited, "Wrapper must exit promptly after parent pipe EOF")
            check(childDead, "SIGHUP/SIGTERM-ignoring child must be killed within 1.5s of pipe EOF")
        }

        runner.runCase("ProcessControl: CLILoginSupervisor kills SIGHUP-ignoring child on Terminal close (POLLHUP)") {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("aum-test-login-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: dir) }

            let pidFile = dir.appendingPathComponent("login-child.pid")
            let mockAgy = dir.appendingPathComponent("mock-login-agy.sh")
            let script = """
            #!/bin/sh
            trap '' HUP TERM
            echo $$ > '\(pidFile.path)'
            sleep 60
            """
            try script.write(to: mockAgy, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockAgy.path)

            var masterFD: Int32 = -1
            var slaveFD: Int32 = -1
            check(openpty(&masterFD, &slaveFD, nil, nil, nil) == 0, "openpty must succeed")

            let selfExec = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
            let snapOut = dir.appendingPathComponent("snap.json")
            let helperPID = try PosixSpawn.spawn(
                PosixSpawn.Options(
                    executable: selfExec,
                    arguments: [
                        CLILoginSupervisor.flag,
                        "--snapshot", snapOut.path,
                        "--lang", "zh",
                        "--agy", mockAgy.path,
                    ],
                    dup2Map: [
                        (slaveFD, STDIN_FILENO),
                        (slaveFD, STDOUT_FILENO),
                        (slaveFD, STDERR_FILENO),
                    ],
                    setProcessGroup: true,
                    closeOnExecDefault: true
                )
            )
            _ = close(slaveFD)

            // Wait for mock agy child to start and write its PID.
            let waitStart = Date()
            var mockPID: pid_t = -1
            while Date().timeIntervalSince(waitStart) < 2.5 {
                if let raw = try? String(contentsOf: pidFile, encoding: .utf8),
                   let parsed = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                   parsed > 0 {
                    mockPID = parsed
                    break
                }
                usleep(30_000)
            }
            check(mockPID > 0 && kill(mockPID, 0) == 0, "Mock login agy must be running before Terminal close")

            // Simulate user clicking red X on Terminal window by closing masterFD.
            _ = close(masterFD)

            var st: Int32 = 0
            let deadline = Date().addingTimeInterval(1.5)
            var helperExited = false
            while Date() < deadline {
                if waitpid(helperPID, &st, WNOHANG) == helperPID {
                    helperExited = true
                    break
                }
                usleep(25_000)
            }
            if !helperExited {
                _ = kill(helperPID, SIGKILL)
                _ = waitpid(helperPID, &st, 0)
            }
            if mockPID > 0 && kill(mockPID, 0) == 0 {
                _ = kill(mockPID, SIGKILL)
                check(false, "Mock login agy survived Terminal close")
            } else {
                check(true, "Mock login agy killed immediately on Terminal close")
            }
            check(helperExited, "CLILoginSupervisor must exit promptly on Terminal close")
        }

        runner.runCase("Formatting: USD/CNY grouped formatting and FXRates parser") {
            check(DisplayCurrency.allCases == [.usd, .cny], "Expected USD and CNY display currencies")
            check(UsageFormatter.money(1234.56, currency: .usd, ratePerUSD: 1.0) == "$1,234.56", "USD grouped formatting")
            check(UsageFormatter.money(100, currency: .cny, ratePerUSD: 7.2) == "¥720.00", "CNY conversion formatting")
            check(UsageFormatter.money(2000, currency: .cny, ratePerUSD: 7.2) == "¥14,400", "Amounts >= 10,000 omit decimals")

            let fxJSON = Data(#"{"amount":1.0,"base":"USD","date":"2026-11-24","rates":{"CNY":7.21,"EUR":0.93}}"#.utf8)
            let rates = try FXRates.perUSD(fromFrankfurter: fxJSON)
            check(rates["USD"] == 1.0, "FXRates must include USD=1.0")
            check(rates["CNY"] == 7.21 && rates["EUR"] == 0.93, "FXRates must parse Frankfurter payload")

            let shares = UsageFormatter.apportionedShares([50.0, 30.0, 20.0])
            check(shares == ["50%", "30%", "20%"], "Clean integer shares omit decimal")
            let tenths = UsageFormatter.apportionLargestRemainder([1.0, 1.0, 1.0], total: 1000)
            check(tenths.reduce(0, +) == 1000, "Apportioned tenths must sum to 1000 (100.0%)")
            let splitMoney = UsageFormatter.apportionedMoney(totalUSD: 10.0, partsUSD: [3.333, 3.333, 3.334], currency: .usd, ratePerUSD: 1.0)
            check(splitMoney == ["$3.33", "$3.33", "$3.34"], "Apportioned money must sum exactly to displayed total")
        }

        runner.runCase("PricingCatalog: 2026/2027 date-effective pricing, Opus 4.6/5.5, child models, aliases, and long-context step-up") {
            let catalog = PricingCatalog.default
            let iso = ISO8601DateFormatter()
            let nov2026 = iso.date(from: "2026-11-25T00:00:00Z")!
            let dec2026 = iso.date(from: "2026-12-01T00:00:00Z")!
            let jan2027 = iso.date(from: "2027-01-01T00:00:00Z")!

            let opus46 = catalog.price(for: "claude-opus-4-6", at: nov2026)
            check(opus46?.inputPerMillion == 5.0 && opus46?.outputPerMillion == 25.0, "Claude Opus 4.6 must be $5/$25")
            let opus41 = catalog.price(for: "claude-opus-4-1", at: nov2026)
            check(opus41?.inputPerMillion == 15.0 && opus41?.outputPerMillion == 75.0, "Legacy Claude Opus 4.1 must remain $15/$75")
            let opus4Dated = catalog.price(for: "claude-opus-4-20250514", at: nov2026)
            check(opus4Dated?.inputPerMillion == 15.0 && opus4Dated?.outputPerMillion == 75.0, "Dated Claude Opus 4 must remain $15/$75")
            let opus40 = catalog.price(for: "claude-opus-4-0", at: nov2026)
            check(opus40?.inputPerMillion == 15.0 && opus40?.outputPerMillion == 75.0, "Claude Opus 4.0 must remain $15/$75")
            let opus55 = catalog.price(for: "claude-opus-5-5", at: nov2026)
            check(opus55?.inputPerMillion == 4.0 && opus55?.outputPerMillion == 20.0, "Claude Opus 5.5 must be $4/$20")

            check(catalog.price(for: "gpt-4.1-mini", at: nov2026)?.inputPerMillion == 0.40, "gpt-4.1-mini must not match gpt-4.1 parent price")
            check(catalog.price(for: "gpt-4.1-nano", at: nov2026)?.inputPerMillion == 0.10, "gpt-4.1-nano must be $0.10/1M")
            check(catalog.price(for: "gpt-5-nano", at: nov2026)?.inputPerMillion == 0.05, "gpt-5-nano must be $0.05/1M")
            check(catalog.price(for: "o3-mini", at: nov2026)?.inputPerMillion == 1.10, "o3-mini must be $1.10/1M")
            check(catalog.price(for: "models/gemini-2.5-pro", at: nov2026)?.inputPerMillion == 1.25, "models/ prefix must strip cleanly")

            let carbonNov = catalog.price(for: "gemini-4-carbon-medium", at: nov2026)
            let carbonDec = catalog.price(for: "gemini-4-carbon-medium", at: dec2026)
            check(carbonNov?.inputPerMillion == 2.0 && carbonNov?.outputPerMillion == 10.0, "Gemini 4 Carbon intro price before Dec 1")
            check(carbonDec?.inputPerMillion == 4.0 && carbonDec?.outputPerMillion == 20.0, "Gemini 4 Carbon price steps up on Dec 1")

            let flashNov = catalog.price(for: "gemini-3.8-flash", at: nov2026)
            let flashJan = catalog.price(for: "gemini-3.8-flash", at: jan2027)
            check(flashNov?.inputPerMillion == 0.75 && flashNov?.outputPerMillion == 3.75, "Gemini 3.8 Flash intro price before Jan 1, 2027")
            check(flashJan?.inputPerMillion == 1.50 && flashJan?.outputPerMillion == 7.50, "Gemini 3.8 Flash price steps up on Jan 1, 2027")

            let orchNeon = catalog.price(for: "Orchestrator (Neon)", at: nov2026)
            let orchNeonN = catalog.price(for: "Orchestrator (Neon-n)", at: nov2026)
            check(orchNeon?.inputPerMillion == 3.0 && orchNeon?.outputPerMillion == 15.0, "Orchestrator (Neon) must resolve to Gemini 4 Neon")
            check(orchNeonN?.inputPerMillion == 3.0 && orchNeonN?.outputPerMillion == 15.0, "Orchestrator (Neon-n) must resolve to Gemini 4 Neon")
            check(PricingCatalog.isGeminiQuotaFamily("Orchestrator (Neon-n)"), "Orchestrator (Neon-n) belongs to Gemini quota family")
            check(!PricingCatalog.isGeminiQuotaFamily("claude-opus-4-6"), "Claude Opus does not belong to Gemini quota family")

            let gpt54 = catalog.price(for: "gpt-5-4", at: nov2026)!
            let shortCost = gpt54.costUSD(uncachedInput: 100_000, cacheRead: 0, output: 0)
            let longCost = gpt54.costUSD(uncachedInput: 300_000, cacheRead: 0, output: 0)
            let longSavings = gpt54.cacheSavingsUSD(cacheRead: 200_000, uncachedInput: 100_000)
            check(abs(shortCost - 0.25) < 1e-6, "GPT 5.4 <=272K input must bill at $2.50/1M")
            check(abs(longCost - 1.50) < 1e-6, "GPT 5.4 >272K input must step up to $5.00/1M")
            check(abs(longSavings - 0.90) < 1e-6, "GPT 5.4 >272K cache savings must use stepped-up input rate ($5.00 - $0.50 = $4.50/1M)")
        }

        runner.runCase("UsageLedger & TranscriptIndex: deletion survival, throttle flush, schema guard, corrupt backup, backfill, symlink skip") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-test-ledger-\(UUID().uuidString)", isDirectory: true)
            let brainDir = tmp.appendingPathComponent("brain", isDirectory: true)
            let convDir = brainDir.appendingPathComponent("conv-deleted-test/.system_generated/logs", isDirectory: true)
            let ledgerURL = tmp.appendingPathComponent("ledger.json")
            try fm.createDirectory(at: convDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let transcriptURL = convDir.appendingPathComponent("transcript.jsonl")
            let line1 = #"{"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-11-25T06:00:00Z","model":"unknown","input_tokens":10000,"cache_read_tokens":50000,"output_tokens":1000}"# + "\n"
            try line1.write(to: transcriptURL, atomically: true, encoding: .utf8)

            // Also place a symlinked transcript that must be ignored by TranscriptIndex.
            let secretFile = tmp.appendingPathComponent("secret.jsonl")
            let secretLine = #"{"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-11-25T06:00:00Z","model":"gemini-4-neon-medium","input_tokens":999999,"cache_read_tokens":0,"output_tokens":1}"# + "\n"
            try secretLine.write(to: secretFile, atomically: true, encoding: .utf8)
            let symlinkConvDir = brainDir.appendingPathComponent("conv-symlink/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: symlinkConvDir, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: symlinkConvDir.appendingPathComponent("transcript.jsonl"), withDestinationURL: secretFile)

            let index = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL)
            let first = index.refresh()
            check(first.records.count == 1 && first.conversationCount == 1, "Initial scan must load 1 record and skip symlink")
            check(fm.fileExists(atPath: ledgerURL.path), "Ledger file must be flushed to disk")

            let attrs = try fm.attributesOfItem(atPath: ledgerURL.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            check((perms & 0o777) == 0o600, "Ledger file must have 0600 permissions (got \(String(perms & 0o777, radix: 8)))")

            // Append second line within < 2s throttle window with real model -> must backfill unknown AND flush cleanly on flushLedger().
            let line2 = #"{"step_index":2,"type":"PLANNER_RESPONSE","created_at":"2026-11-25T06:00:10Z","model":"gemini-4-neon-medium","input_tokens":2000,"cache_read_tokens":0,"output_tokens":200}"# + "\n"
            let fh = try FileHandle(forWritingTo: transcriptURL)
            try fh.seekToEnd()
            try fh.write(contentsOf: Data(line2.utf8))
            try fh.close()

            let second = index.refresh()
            check(second.records.count == 2, "Incremental refresh must read appended record")
            check(second.records.allSatisfy { $0.model == "gemini-4-neon-medium" }, "Incremental refresh must backfill leading unknown model")
            index.flushLedger()

            // Delete the conversation directory and reload from a brand new TranscriptIndex instance.
            try fm.removeItem(at: brainDir.appendingPathComponent("conv-deleted-test"))
            let reloaded = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL)
            let afterDelete = reloaded.refresh()
            check(afterDelete.records.count == 2 && afterDelete.conversationCount == 1, "Throttled update flushed before delete must survive reload")
            check(afterDelete.records.first?.inputTokens == 10000, "Preserved ledger record must retain exact token counts")

            // Future schema version protection: version 99 must not be overwritten.
            let futureURL = tmp.appendingPathComponent("future-ledger.json")
            let futurePayload = #"{"version":99,"conversations":{}}"#
            try futurePayload.write(to: futureURL, atomically: true, encoding: .utf8)
            let futureLedger = UsageLedger(fileURL: futureURL)
            _ = futureLedger.mergeAndPersist(liveByConversation: ["c1": afterDelete.records], now: Date())
            futureLedger.flush()
            let futureAfter = try String(contentsOf: futureURL, encoding: .utf8)
            check(futureAfter == futurePayload, "Future ledger schema version must remain read-only on disk")

            // Corrupt JSON backup protection.
            let corruptURL = tmp.appendingPathComponent("corrupt-ledger.json")
            try "{not valid json".write(to: corruptURL, atomically: true, encoding: .utf8)
            let corruptLedger = UsageLedger(fileURL: corruptURL)
            _ = corruptLedger.mergeAndPersist(liveByConversation: ["c1": afterDelete.records], now: Date())
            let dirEntries = (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? []
            check(dirEntries.contains(where: { $0.hasPrefix("corrupt-ledger.json.corrupt-") && $0.hasSuffix(".bak") }), "Corrupt ledger must be backed up before rebuild")
        }

        runner.runCase("QuotaEstimator: Theil-Sen slope, persistence, thinning, stale-reset guard, and multi-point regime-shift") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-test-cal-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }
            let calURL = tmp.appendingPathComponent("calibration.json")

            // Edge cases: thinSamples(limit: 2) and minPairDu <= 0 must never crash or yield inf.
            let tinySamples = [
                QuotaEstimator.Sample(u: 0.01, costUSD: 1, tokens: 100, requests: 1),
                QuotaEstimator.Sample(u: 0.02, costUSD: 2, tokens: 200, requests: 2),
                QuotaEstimator.Sample(u: 0.03, costUSD: 3, tokens: 300, requests: 3),
            ]
            let thinned2 = QuotaEstimator.thinSamples(tinySamples, limit: 2)
            check(thinned2.count == 2 && thinned2.first?.u == 0.01 && thinned2.last?.u == 0.03, "thinSamples(limit: 2) must safely preserve endpoints")
            let zeroDuSamples = [
                QuotaEstimator.Sample(u: 0.05, costUSD: 10, tokens: 1000, requests: 1),
                QuotaEstimator.Sample(u: 0.05, costUSD: 20, tokens: 2000, requests: 2),
                QuotaEstimator.Sample(u: 0.05, costUSD: 30, tokens: 3000, requests: 3),
            ]
            check(QuotaEstimator.computeTheilSenSlope(samples: zeroDuSamples, livePoint: nil, minSpan: 0, minPairDu: 0, value: \.costUSD) == nil, "Zero du pairs must never produce +inf")

            let estimator = QuotaEstimator(fileURL: calURL)
            let reset1 = Date(timeIntervalSince1970: 1_800_000_000)

            // Cross-device offset = +$100, true local slope = $600 per 100% quota.
            _ = estimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset1, usedFraction: 0.01, spentCostUSD: 106, spentTokens: 1_000_000, requestCount: 3)
            _ = estimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset1, usedFraction: 0.03, spentCostUSD: 118, spentTokens: 3_000_000, requestCount: 6)
            let est1 = estimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset1, usedFraction: 0.05, spentCostUSD: 130, spentTokens: 5_000_000, requestCount: 12)
            check(est1 != nil, "Should produce estimate once >= 3 samples spanning >= 2%")
            check(abs((est1?.fullCostUSD ?? 0) - 600.0) < 1.0, "Theil-Sen slope must recover $600 full capacity despite $100 offset")

            // Advance to >= 8% then roll into next weekly cycle to populate prior & verify disk persistence + 0600 perms.
            _ = estimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset1, usedFraction: 0.10, spentCostUSD: 160, spentTokens: 10_000_000, requestCount: 20)
            let calAttrs = try fm.attributesOfItem(atPath: calURL.path)
            let calPerms = (calAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            check((calPerms & 0o777) == 0o600, "Calibration file must have 0600 permissions")

            let reloadedEstimator = QuotaEstimator(fileURL: calURL)
            let reset2 = reset1.addingTimeInterval(7 * 86_400)
            let warmStart = reloadedEstimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset2, usedFraction: 0.005, spentCostUSD: 3, spentTokens: 500_000, requestCount: 2)
            check(warmStart?.usedPriorOnly == true && abs((warmStart?.fullCostUSD ?? 0) - 600.0) < 5.0, "Reloaded estimator must preserve prior ~$600 across restarts")

            // Stale out-of-order older resetEpoch must be ignored (no backward cycle roll).
            let staleCall = reloadedEstimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset1, usedFraction: 0.50, spentCostUSD: 300, spentTokens: 30_000_000, requestCount: 50)
            check(staleCall == nil || abs((staleCall?.fullCostUSD ?? 0) - 600.0) < 5.0, "Out-of-order older resetEpoch must not corrupt current cycle")

            // Single-point cross-device offset in reset2 (u = 0.21, local cost = $6) must NOT falsely trigger regime shift.
            let crossDeviceSingle = reloadedEstimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset2, usedFraction: 0.21, spentCostUSD: 6, spentTokens: 600_000, requestCount: 8)
            check(crossDeviceSingle?.isBlendedWithPrior == true && (crossDeviceSingle?.fullCostUSD ?? 0) > 200.0, "Single-point cross-device offset must stay anchored to prior, not collapse to $28")

            // Genuine multi-point regime shift in reset3: official quota doubles to $1,500 full capacity (ratio 2.5x > 1.45x).
            let reset3 = reset2.addingTimeInterval(7 * 86_400)
            _ = reloadedEstimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset3, usedFraction: 0.02, spentCostUSD: 30, spentTokens: 2_000_000, requestCount: 4)
            _ = reloadedEstimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset3, usedFraction: 0.04, spentCostUSD: 60, spentTokens: 4_000_000, requestCount: 8)
            let shifted = reloadedEstimator.observeAndEstimateWeekly(accountKey: "a@test.com", resetTime: reset3, usedFraction: 0.06, spentCostUSD: 90, spentTokens: 6_000_000, requestCount: 12)
            check(shifted?.isBlendedWithPrior == false && abs((shifted?.fullCostUSD ?? 0) - 1500.0) < 1.0, "Multi-point regime shift >1.45x must bypass stale prior")
        }

        runner.runCase("StatusLineBridgeInstaller: hardened script exits 0 even if chained command fails and sets 0600 snapshot") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-test-bridge-fail-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let failingCustom = tmp.appendingPathComponent("failing.sh")
            try "#!/bin/sh\ncat >/dev/null\necho 'PARTIAL_OUT'\nexit 42\n".write(to: failingCustom, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failingCustom.path)

            let settings: [String: Any] = ["statusLine": ["type": "command", "command": failingCustom.path]]
            let settingsData = try JSONSerialization.data(withJSONObject: settings)
            try settingsData.write(to: tmp.appendingPathComponent("settings.json"))

            let installer = StatusLineBridgeInstaller(cliConfigDirectory: tmp)
            _ = try installer.install()

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = [installer.bridgeScriptURL.path]
            let inPipe = Pipe()
            let outPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = outPipe
            try proc.run()
            inPipe.fileHandleForWriting.write(Data(#"{"email":"safe@test.com"}"#.utf8))
            try inPipe.fileHandleForWriting.close()
            proc.waitUntilExit()

            let outText = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            check(proc.terminationStatus == 0, "Bridge script must always exit 0 even when chained command fails")
            check(outText == "PARTIAL_OUT", "Chained command must still receive stdin and produce stdout")
            check(QuotaEvaluator().loadSnapshot(from: installer.snapshotURL)?.email == "safe@test.com", "Snapshot must be atomically written")
            let snapAttrs = try fm.attributesOfItem(atPath: installer.snapshotURL.path)
            let snapPerms = (snapAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            check((snapPerms & 0o777) == 0o600, "Snapshot created by bridge script must have 0600 permissions")
        }

        runner.runCase("UsageAggregator: MAD outlier quarantine drops bursty TPS spikes") {
            let agg = UsageAggregator()
            let now = Date()
            var recs: [TranscriptRecord] = []
            // 6 normal turns: 400 output tokens / 10s = 40 tok/s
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
            // 1 absurd outlier turn: 780 output tokens / 2s = 390 tok/s (> 8 * 40 = 320)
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
            check(avg >= 35.0 && avg <= 45.0, "MAD quarantine must exclude 390 tok/s spike and keep ~40 tok/s average (got \(avg))")
        }

        runner.runCase("SilentCLISyncer: classifies transient OAuth network errors vs genuine auth revocation") {
            let networkEOFFail = """
            I1127 16:39:24.641 keyring.go:64] keyringAuth: loaded token, expiry=2026-11-27 16:42:25 +0800 CST expired=false
            W1127 16:39:29.648 browser.go:256] token refresh failed due to network error: Post "https://oauth2.googleapis.com/token": EOF
            W1127 16:39:29.648 keyring.go:74] keyringAuth: token validation failed due to network error (token may still be valid)
            """
            if case .failed = SilentCLISyncer.classifyAuthProbeFailure(logText: networkEOFFail, sawAuthenticatingTimeout: true) {
                check(true, "Network EOF during OAuth refresh must be treated as transient failure, not authRequired")
            } else {
                check(false, "Network EOF during OAuth refresh falsely returned authRequired")
            }

            let wakeTimeoutLog = """
            I1126 19:03:28.164 keyring.go:64] keyringAuth: loaded token, expiry=2026-11-26 19:03:34 +0800 CST expired=false
            """
            if case .failed = SilentCLISyncer.classifyAuthProbeFailure(logText: wakeTimeoutLog, sawAuthenticatingTimeout: true) {
                check(true, "Loaded keyring token timing out on wake must not falsely claim logged out")
            } else {
                check(false, "Loaded keyring token timeout falsely returned authRequired")
            }

            let revokedLog = """
            I1128 08:00:01.000 keyring.go:64] keyringAuth: loaded token, expiry=2026-11-28 07:00:00 +0800 CST expired=true
            E1128 08:00:02.000 browser.go:260] oauth2: cannot fetch token: 400 Bad Request {"error":"invalid_grant","error_description":"Token has been expired or revoked."}
            """
            check(
                SilentCLISyncer.classifyAuthProbeFailure(logText: revokedLog, sawAuthenticatingTimeout: false) == .authRequired,
                "Definitive invalid_grant revocation must return authRequired"
            )

            check(
                SilentCLISyncer.classifyAuthProbeFailure(logText: "", sawAuthenticatingTimeout: true) == .authRequired,
                "Authenticating timeout with no keyring token must return authRequired"
            )
        }

        runner.runCase("RunningAgentDetector: counts top-level running agents, aggregates nested subagents, filters stale/killed/dead") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-test-agents-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let dbURL = tmp.appendingPathComponent("conversation_summaries.db")
            var db: OpaquePointer?
            check(sqlite3_open(dbURL.path, &db) == SQLITE_OK && db != nil, "Should open temp sqlite DB")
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
                INSERT INTO conversation_summaries VALUES ('top-2', 'Main Task B', 'CASCADE_RUN_STATUS_RUNNING', 0, '', 0, '2026-11-28 07:30:00+00:00');
                INSERT INTO conversation_summaries VALUES ('killed-1', 'Killed Task', 'CASCADE_RUN_STATUS_RUNNING', 0, '', 1, '2026-11-28 07:34:00+00:00');
                INSERT INTO conversation_summaries VALUES ('idle-1', 'Idle Task', 'CASCADE_RUN_STATUS_IDLE', 0, '', 0, '2026-11-28 07:34:00+00:00');
                INSERT INTO conversation_summaries VALUES ('stale-1', 'Crash Leftover', 'CASCADE_RUN_STATUS_RUNNING', 0, '', 0, '2026-11-27 00:00:00+00:00');
                """
                check(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "Should populate temp sqlite DB")
            }

            let now = RunningAgentDetector.parseSQLiteTimestamp("2026-11-28 07:35:00.000+00:00")!
            let detector = RunningAgentDetector(
                desktopDatabaseURL: dbURL,
                cliDatabaseURL: tmp.appendingPathComponent("missing-cli.db")
            )

            let live = detector.detect(desktopProcessAlive: true, cliProcessAlive: true, now: now)
            check(live.desktopCount == 2 && live.cliCount == 0 && live.totalCount == 2, "Must count only 2 fresh top-level running agents (got \(live.totalCount))")
            let top1 = live.desktopAgents.first(where: { $0.id == "top-1" })
            check(top1?.title == "Main Task A" && top1?.subagentCount == 2, "Multi-level subagents must roll up to top-1 (got \(top1?.subagentCount ?? -1))")
            let top2 = live.desktopAgents.first(where: { $0.id == "top-2" })
            check(top2?.subagentCount == 0, "top-2 must have 0 subagents")

            let dead = detector.detect(desktopProcessAlive: false, cliProcessAlive: false, now: now)
            check(dead.totalCount == 0, "Dead host process must suppress stale DB rows")
        }

        runner.runCase("S5: Bilingual formatting, NaN safety, and VersionedJSONFileStore guards") {
            check(UsageFormatter.countdown(2 * 3600 + 34 * 60, zh: true) == "2小时 34分", "ZH countdown")
            check(UsageFormatter.countdown(2 * 3600 + 34 * 60, zh: false) == "2h 34m", "EN countdown")
            check(UsageFormatter.relativeAge(5 * 60, zh: false) == "5m ago", "EN relativeAge")
            check(UsageFormatter.countdown(.nan, zh: false) == "resetting", "NaN countdown safe")
            check(UsageFormatter.relativeAge(.infinity, zh: false) == "just now", "Infinite relativeAge safe")
            check(QuotaEvaluator.displayName(for: "gemini-5h", kind: .fiveHour, zh: false) == "5h · Gemini", "EN bucket displayName")
            check(QuotaEvaluator.displayName(for: "3p-weekly", kind: .weekly, zh: false) == "Weekly · 3P Models", "EN 3P displayName")

            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-selftest-store-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let target = tmp.appendingPathComponent("target.json")
            try Data("{\"version\":1,\"updatedAt\":0,\"conversations\":{}}".utf8).write(to: target)
            let link = tmp.appendingPathComponent("link.json")
            try fm.createSymbolicLink(at: link, withDestinationURL: target)

            let symLedger = UsageLedger(fileURL: link)
            _ = symLedger.mergeAndPersist(
                liveByConversation: [
                    "sym-test": [
                        TranscriptRecord(
                            timestamp: Date(),
                            model: "gemini-3-flash",
                            inputTokens: 100,
                            cacheReadTokens: 0,
                            outputTokens: 10,
                            conversationId: "sym-test"
                        )
                    ]
                ],
                forceFlush: true
            )
            let targetAfter = try String(contentsOf: target, encoding: .utf8)
            check(targetAfter == "{\"version\":1,\"updatedAt\":0,\"conversations\":{}}", "Symlink ledger must NOT overwrite link target")

            let corruptURL = tmp.appendingPathComponent("corrupt.json")
            try Data("{broken json".utf8).write(to: corruptURL)
            let corruptLedger = UsageLedger(fileURL: corruptURL)
            _ = corruptLedger.mergeAndPersist(liveByConversation: [:], forceFlush: true)
            let files = (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? []
            check(files.contains(where: { $0.hasPrefix("corrupt.json.corrupt-") }), "Corrupt backup file created")
        }

        runner.runCase("S6: PricingCatalog matches all parityCases in shared/pricing-catalog.json") {
            struct SharedCatalog: Decodable {
                struct ParityCase: Decodable {
                    let model: String
                    let at: String
                    let unpriced: Bool?
                    let input: Double?
                    let cacheRead: Double?
                    let output: Double?
                    let longContextThreshold: Int?
                    let longInput: Double?
                    let longCacheRead: Double?
                    let longOutput: Double?
                }
                let version: Int
                let modelEnums: [String: String]
                let parityCases: [ParityCase]
            }

            let fileBased = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("shared/pricing-catalog.json", isDirectory: false)
            let catalogURL = FileManager.default.fileExists(atPath: fileBased.path)
                ? fileBased
                : URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                    .appendingPathComponent("shared/pricing-catalog.json", isDirectory: false)

            check(FileManager.default.fileExists(atPath: catalogURL.path), "shared/pricing-catalog.json must exist at \(catalogURL.path)")
            let data = try Data(contentsOf: catalogURL)
            check(
                EmbeddedPricingCatalog.rawJSONData == data,
                "EmbeddedPricingCatalog.swift must stay byte-identical to shared/pricing-catalog.json"
            )
            let shared = try JSONDecoder().decode(SharedCatalog.self, from: data)
            check(shared.version == 1 && shared.parityCases.count >= 25, "Expected >= 25 parity cases in shared/pricing-catalog.json")

            var sharedEnums: [Int: String] = [:]
            for (k, v) in shared.modelEnums {
                if let intKey = Int(k) {
                    sharedEnums[intKey] = v
                }
            }
            check(
                ConversationTelemetryReader.knownModelEnums == sharedEnums,
                "Swift ConversationTelemetryReader.knownModelEnums must match shared/pricing-catalog.json modelEnums 1-to-1"
            )

            let catalog = PricingCatalog.default
            for (idx, item) in shared.parityCases.enumerated() {
                guard let date = ISO8601DateParser.parse(item.at) else {
                    check(false, "Parity case #\(idx) has invalid ISO8601 date \(item.at)")
                    continue
                }
                let actual = catalog.price(for: item.model, at: date)
                if item.unpriced == true {
                    check(actual == nil, "Parity case #\(idx) (\(item.model)) must be unpriced")
                    continue
                }
                guard let price = actual else {
                    check(false, "Parity case #\(idx) (\(item.model) @ \(item.at)) returned nil")
                    continue
                }
                check(abs(price.inputPerMillion - (item.input ?? -1)) < 1e-9, "Parity #\(idx) (\(item.model)) input mismatch")
                check(abs(price.cacheReadPerMillion - (item.cacheRead ?? -1)) < 1e-9, "Parity #\(idx) (\(item.model)) cacheRead mismatch")
                check(abs(price.outputPerMillion - (item.output ?? -1)) < 1e-9, "Parity #\(idx) (\(item.model)) output mismatch")
                check(price.longContextThreshold == item.longContextThreshold, "Parity #\(idx) (\(item.model)) longContextThreshold mismatch")
                if item.longContextThreshold != nil {
                    check(abs((price.longInputPerMillion ?? -1) - (item.longInput ?? -2)) < 1e-9, "Parity #\(idx) (\(item.model)) longInput mismatch")
                    check(abs((price.longCacheReadPerMillion ?? -1) - (item.longCacheRead ?? -2)) < 1e-9, "Parity #\(idx) (\(item.model)) longCacheRead mismatch")
                    check(abs((price.longOutputPerMillion ?? -1) - (item.longOutput ?? -2)) < 1e-9, "Parity #\(idx) (\(item.model)) longOutput mismatch")
                } else {
                    check(price.longInputPerMillion == nil && price.longCacheReadPerMillion == nil && price.longOutputPerMillion == nil, "Parity #\(idx) (\(item.model)) unexpected long rates")
                }
            }
        }

        runner.runCase("S7: AntigravityPluginInstaller install, atomic update, permissions, symlink guard, and uninstall") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-selftest-plugin-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            func buildMockBundle(at root: URL, version: String, marker: String) throws {
                try fm.createDirectory(at: root.appendingPathComponent("dist", isDirectory: true), withIntermediateDirectories: true)
                try fm.createDirectory(at: root.appendingPathComponent("assets", isDirectory: true), withIntermediateDirectories: true)
                try fm.createDirectory(at: root.appendingPathComponent("skills/usage-monitor", isDirectory: true), withIntermediateDirectories: true)
                try "{\"name\":\"antigravity-usage-monitor\",\"version\":\"\(version)\"}\n"
                    .write(to: root.appendingPathComponent("plugin.json"), atomically: true, encoding: .utf8)
                try "{\"mcpServers\":{\"usage\":{\"command\":\"node\",\"args\":[\"${PLUGIN_ROOT}/dist/server.mjs\"]}}}\n"
                    .write(to: root.appendingPathComponent("mcp_config.json"), atomically: true, encoding: .utf8)
                try marker.write(to: root.appendingPathComponent("dist/server.mjs"), atomically: true, encoding: .utf8)
                try "<!doctype html><html></html>\n".write(to: root.appendingPathComponent("dist/app.html"), atomically: true, encoding: .utf8)
                try "<svg></svg>\n".write(to: root.appendingPathComponent("assets/logo.svg"), atomically: true, encoding: .utf8)
                try "# Skill\n".write(to: root.appendingPathComponent("skills/usage-monitor/SKILL.md"), atomically: true, encoding: .utf8)
            }

            let pluginsDir = tmp.appendingPathComponent(".gemini/config/plugins", isDirectory: true)
            let targetDir = pluginsDir.appendingPathComponent("antigravity-usage-monitor", isDirectory: true)
            let bundleV1 = tmp.appendingPathComponent("bundle-v1", isDirectory: true)
            let bundleV2 = tmp.appendingPathComponent("bundle-v2", isDirectory: true)
            try buildMockBundle(at: bundleV1, version: "0.2.0", marker: "// v0.2.0")
            try buildMockBundle(at: bundleV2, version: "0.2.1", marker: "// v0.2.1")

            let inst1 = AntigravityPluginInstaller(installDirectory: targetDir, bundledSourceDirectory: bundleV1)
            let s0 = inst1.status()
            check(!s0.isInstalled && s0.isBundledAvailable && s0.bundledVersion == "0.2.0" && !s0.needsUpdate, "Initial plugin status mismatch")

            try inst1.installOrUpdate()
            let s1 = inst1.status()
            check(s1.isInstalled && s1.installedVersion == "0.2.0" && !s1.needsUpdate, "Post-install status mismatch")

            let parentPerms = (try fm.attributesOfItem(atPath: pluginsDir.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
            let targetPerms = (try fm.attributesOfItem(atPath: targetDir.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
            check((parentPerms & 0o777) == 0o700 && (targetPerms & 0o777) == 0o700, "Plugin parent & target directories must be 0700")

            let inst2 = AntigravityPluginInstaller(installDirectory: targetDir, bundledSourceDirectory: bundleV2)
            let s2Before = inst2.status()
            check(s2Before.isInstalled && s2Before.needsUpdate && s2Before.bundledVersion == "0.2.1", "Should detect bundled update 0.2.0 -> 0.2.1")
            try inst2.installOrUpdate()
            let s2After = inst2.status()
            check(s2After.isInstalled && s2After.installedVersion == "0.2.1" && !s2After.needsUpdate, "Post-update status mismatch")
            let updatedServer = try String(contentsOf: targetDir.appendingPathComponent("dist/server.mjs"), encoding: .utf8)
            check(updatedServer == "// v0.2.1", "Updated server.mjs content mismatch")

            // Sibling plugin and sibling data must survive uninstall while own plugin_data is wiped
            let sibling = pluginsDir.appendingPathComponent("other-plugin", isDirectory: true)
            let ownPluginData = tmp.appendingPathComponent(".gemini/antigravity/plugin_data/antigravity-usage-monitor", isDirectory: true)
            let siblingPluginData = tmp.appendingPathComponent(".gemini/antigravity/plugin_data/other-plugin", isDirectory: true)
            try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
            try fm.createDirectory(at: ownPluginData, withIntermediateDirectories: true)
            try fm.createDirectory(at: siblingPluginData, withIntermediateDirectories: true)
            try "{}".write(to: ownPluginData.appendingPathComponent("preferences.json"), atomically: true, encoding: .utf8)
            try "keep".write(to: siblingPluginData.appendingPathComponent("keep.json"), atomically: true, encoding: .utf8)

            try inst2.uninstall()
            check(
                !inst2.status().isInstalled
                    && !fm.fileExists(atPath: ownPluginData.path)
                    && fm.fileExists(atPath: sibling.path)
                    && fm.fileExists(atPath: siblingPluginData.path),
                "Uninstall must remove target plugin and own plugin_data while keeping siblings"
            )

            // Symlink attack rejection
            let decoy = tmp.appendingPathComponent("decoy", isDirectory: true)
            try fm.createDirectory(at: decoy, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: targetDir, withDestinationURL: decoy)
            var rejectedInstall = false
            do {
                try inst2.installOrUpdate()
            } catch AntigravityPluginInstallerError.symlinkRejected {
                rejectedInstall = true
            }
            check(rejectedInstall, "installOrUpdate must reject symlink target")

            var rejectedUninstall = false
            do {
                try inst2.uninstall()
            } catch AntigravityPluginInstallerError.symlinkRejected {
                rejectedUninstall = true
            }
            check(rejectedUninstall && fm.fileExists(atPath: decoy.path), "uninstall must reject symlink target without touching decoy")
            try fm.removeItem(at: targetDir)

            // Deterministic fnm/mise SemVer descending detection, v18 rejection, ephemeral fnm_multishells skip, mcp_config injection & stale path check
            let fakeHome = tmp.appendingPathComponent("fake-home", isDirectory: true)
            let fnmV9 = fakeHome.appendingPathComponent(".local/share/fnm/node-versions/v9.11.2/installation/bin/node")
            let fnmV18 = fakeHome.appendingPathComponent(".local/share/fnm/node-versions/v18.20.4/installation/bin/node")
            let fnmV26 = fakeHome.appendingPathComponent(".local/share/fnm/node-versions/v26.8.2/installation/bin/node")
            let ephemeralDir = fakeHome.appendingPathComponent(".local/state/fnm_multishells/99999_123/bin", isDirectory: true)
            let ephemeralNode = ephemeralDir.appendingPathComponent("node")
            try fm.createDirectory(at: fnmV9.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: fnmV18.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: fnmV26.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: ephemeralDir, withIntermediateDirectories: true)
            try "#!/bin/sh\necho v9.11.2\n".write(to: fnmV9, atomically: true, encoding: .utf8)
            try "#!/bin/sh\necho v18.20.4\n".write(to: fnmV18, atomically: true, encoding: .utf8)
            try "#!/bin/sh\necho v26.8.2\n".write(to: fnmV26, atomically: true, encoding: .utf8)
            try "#!/bin/sh\necho v26.8.2\n".write(to: ephemeralNode, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fnmV9.path)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fnmV18.path)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fnmV26.path)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ephemeralNode.path)

            // Unconditional deterministic assertions with systemSearchPaths: [] (independent of host Homebrew)
            let detected = AntigravityPluginInstaller.locateNodeBinary(
                environmentPath: ephemeralDir.path,
                homeDirectory: fakeHome,
                systemSearchPaths: []
            )
            check(detected?.path == fnmV26.path, "locateNodeBinary must skip ephemeral fnm_multishells and pick v26.8.2 over v18/v9 (got \(detected?.path ?? "nil"))")

            // Node < 20 only must be rejected
            let oldOnlyHome = tmp.appendingPathComponent("old-home", isDirectory: true)
            let oldNode = oldOnlyHome.appendingPathComponent(".nvm/versions/node/v18.20.4/bin/node")
            try fm.createDirectory(at: oldNode.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "#!/bin/sh\necho v18.20.4\n".write(to: oldNode, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: oldNode.path)
            let rejectedOld = AntigravityPluginInstaller.locateNodeBinary(
                environmentPath: "",
                homeDirectory: oldOnlyHome,
                systemSearchPaths: []
            )
            check(rejectedOld == nil, "locateNodeBinary must reject Node.js < 20 (got \(rejectedOld?.path ?? "nil"))")

            // Verify installOrUpdate injects absolute node path via mcp_config.json and detects stale path after removal
            let boundTarget = pluginsDir.appendingPathComponent("antigravity-usage-monitor", isDirectory: true)
            let instBound = AntigravityPluginInstaller(
                installDirectory: boundTarget,
                bundledSourceDirectory: bundleV1
            )
            try instBound.installOrUpdate()
            // Re-run over existing target to exercise single-syscall RENAME_SWAP path
            let instBoundV2 = AntigravityPluginInstaller(
                installDirectory: boundTarget,
                bundledSourceDirectory: bundleV2
            )
            try instBoundV2.installOrUpdate()
            let boundStatus = instBoundV2.status()
            check(boundStatus.installedVersion == "0.2.1" && !boundStatus.configuredNodeBroken, "RENAME_SWAP upgrade must succeed with valid node binding")
            // Simulate user uninstalling the bound Node binary by writing a dead path into mcp_config.json
            let deadCfg = "{\"mcpServers\":{\"usage\":{\"command\":\"/nonexistent/old/node\",\"args\":[\"${PLUGIN_ROOT}/dist/server.mjs\"]}}}\n"
            try deadCfg.write(to: boundTarget.appendingPathComponent("mcp_config.json"), atomically: true, encoding: .utf8)
            let brokenStatus = instBoundV2.status()
            check(brokenStatus.configuredNodePath == "/nonexistent/old/node" && brokenStatus.configuredNodeBroken, "status() must flag deleted absolute Node path as broken")
        }

        runner.runCase("S7b: AntigravityPluginInstaller.reloadPluginViaCLI state guards, recovery, and PosixSpawn subprocess limits") {
            let fakeAgy = URL(fileURLWithPath: "/opt/homebrew/bin/agy")
            let installDir = URL(fileURLWithPath: "/tmp/.gemini/config/plugins/antigravity-usage-monitor", isDirectory: true)
            let installer = AntigravityPluginInstaller(installDirectory: installDir, bundledSourceDirectory: nil)

            // 1. Existing enabled plugin -> list, disable, sleep, enable -> .reloaded
            let trace1 = OSAllocatedUnfairLock(initialState: [String]())
            let res1 = installer.reloadPluginViaCLI(
                wasInstalled: true,
                pauseSeconds: 0.5,
                agyLocator: { fakeAgy },
                cliRunner: { _, args, _ in
                    trace1.withLock { $0.append(args.joined(separator: " ")) }
                    if args == ["plugin", "list", "--json"] {
                        return AntigravityCLICommandOutput(
                            exitCode: 0,
                            stdout: Data("[{\"name\":\"antigravity-usage-monitor\",\"enabled\":true}]".utf8)
                        )
                    }
                    return AntigravityCLICommandOutput(exitCode: 0)
                },
                sleepOperation: { sec in
                    trace1.withLock { $0.append("sleep:\(sec)") }
                }
            )
            check(res1 == .reloaded, "Update of enabled plugin must return .reloaded")
            let steps1 = trace1.withLock { $0 }
            check(
                steps1 == [
                    "plugin list --json",
                    "plugin disable antigravity-usage-monitor",
                    "sleep:0.5",
                    "plugin enable antigravity-usage-monitor",
                ],
                "Reload sequence mismatch: \(steps1)"
            )

            // 2. Explicitly disabled plugin stays disabled on update
            let traceDisabled = OSAllocatedUnfairLock(initialState: [String]())
            let resDisabled = installer.reloadPluginViaCLI(
                wasInstalled: true,
                pauseSeconds: 0.5,
                agyLocator: { fakeAgy },
                cliRunner: { _, args, _ in
                    traceDisabled.withLock { $0.append(args.joined(separator: " ")) }
                    return AntigravityCLICommandOutput(
                        exitCode: 0,
                        stdout: Data("[{\"name\":\"antigravity-usage-monitor\",\"enabled\":false}]".utf8)
                    )
                },
                sleepOperation: { _ in traceDisabled.withLock { $0.append("sleep") } }
            )
            check(resDisabled == .skippedDisabled, "Disabled plugin must return .skippedDisabled")
            check(traceDisabled.withLock { $0 } == ["plugin list --json"], "Disabled plugin must never invoke disable/enable")

            // 3. Unknown list state (timeout / bad JSON / missing entry) preserves original state without toggling
            let traceUnknown = OSAllocatedUnfairLock(initialState: [String]())
            let resUnknown = installer.reloadPluginViaCLI(
                wasInstalled: true,
                pauseSeconds: 0,
                agyLocator: { fakeAgy },
                cliRunner: { _, args, _ in
                    traceUnknown.withLock { $0.append(args.joined(separator: " ")) }
                    return AntigravityCLICommandOutput(exitCode: 0, stdout: Data("{invalid".utf8))
                },
                sleepOperation: { _ in }
            )
            if case .failed = resUnknown {
                check(true, "Unknown plugin state returned .failed")
            } else {
                check(false, "Unknown plugin state must return .failed, got \(resUnknown)")
            }
            check(traceUnknown.withLock { $0 } == ["plugin list --json"], "Unknown list state must not toggle plugin")

            // 4. Fresh install calls enable directly -> .enabled
            let traceFresh = OSAllocatedUnfairLock(initialState: [String]())
            let resFresh = installer.reloadPluginViaCLI(
                wasInstalled: false,
                pauseSeconds: 0.5,
                agyLocator: { fakeAgy },
                cliRunner: { _, args, _ in
                    traceFresh.withLock { $0.append(args.joined(separator: " ")) }
                    return AntigravityCLICommandOutput(exitCode: 0)
                },
                sleepOperation: { _ in traceFresh.withLock { $0.append("sleep") } }
            )
            check(resFresh == .enabled, "Fresh install must return .enabled")
            check(
                traceFresh.withLock { $0 } == ["plugin enable antigravity-usage-monitor"],
                "Fresh install must call enable directly"
            )

            // 5. Missing agy binary degrades gracefully to .cliUnavailable
            let resMissing = installer.reloadPluginViaCLI(
                wasInstalled: true,
                agyLocator: { nil },
                cliRunner: { _, _, _ in AntigravityCLICommandOutput(exitCode: 0) },
                sleepOperation: { _ in }
            )
            check(resMissing == .cliUnavailable, "Missing agy binary must return .cliUnavailable")

            // 6. Disable failure must NOT claim .reloaded (safety enable runs and returns .failed)
            let resDisableFail = installer.reloadPluginViaCLI(
                wasInstalled: true,
                pauseSeconds: 0,
                agyLocator: { fakeAgy },
                cliRunner: { _, args, _ in
                    if args == ["plugin", "list", "--json"] {
                        return AntigravityCLICommandOutput(
                            exitCode: 0,
                            stdout: Data("[{\"name\":\"antigravity-usage-monitor\",\"enabled\":true}]".utf8)
                        )
                    }
                    if args == ["plugin", "disable", "antigravity-usage-monitor"] {
                        return AntigravityCLICommandOutput(exitCode: 1, stderr: "busy")
                    }
                    return AntigravityCLICommandOutput(exitCode: 0)
                },
                sleepOperation: { _ in }
            )
            check(resDisableFail == .failed("disable failed: busy"), "Failed disable must return .failed, got \(resDisableFail)")

            // 7. Disable succeeds, first enable fails, bounded retry succeeds -> .reloaded
            let enableAttempts = OSAllocatedUnfairLock(initialState: 0)
            let resRetryOK = installer.reloadPluginViaCLI(
                wasInstalled: true,
                pauseSeconds: 0,
                agyLocator: { fakeAgy },
                cliRunner: { _, args, _ in
                    if args == ["plugin", "list", "--json"] {
                        return AntigravityCLICommandOutput(
                            exitCode: 0,
                            stdout: Data("[{\"name\":\"antigravity-usage-monitor\",\"enabled\":true}]".utf8)
                        )
                    }
                    if args == ["plugin", "enable", "antigravity-usage-monitor"] {
                        let n = enableAttempts.withLock { count -> Int in
                            count += 1
                            return count
                        }
                        return n == 1
                            ? AntigravityCLICommandOutput(exitCode: 1, stderr: "transient")
                            : AntigravityCLICommandOutput(exitCode: 0)
                    }
                    return AntigravityCLICommandOutput(exitCode: 0)
                },
                sleepOperation: { _ in }
            )
            check(resRetryOK == .reloaded && enableAttempts.withLock { $0 } == 2, "Bounded retry after disable must recover to .reloaded")

            // 8. Disable succeeds, both enable attempts fail -> .disabledPendingReenable
            let resStranded = installer.reloadPluginViaCLI(
                wasInstalled: true,
                pauseSeconds: 0,
                agyLocator: { fakeAgy },
                cliRunner: { _, args, _ in
                    if args == ["plugin", "list", "--json"] {
                        return AntigravityCLICommandOutput(
                            exitCode: 0,
                            stdout: Data("[{\"name\":\"antigravity-usage-monitor\",\"enabled\":true}]".utf8)
                        )
                    }
                    if args == ["plugin", "enable", "antigravity-usage-monitor"] {
                        return AntigravityCLICommandOutput(exitCode: 1, stderr: "enable denied")
                    }
                    return AntigravityCLICommandOutput(exitCode: 0)
                },
                sleepOperation: { _ in }
            )
            check(resStranded == .disabledPendingReenable("enable denied"), "Failed enable after disable must return .disabledPendingReenable")

            // 9. Real subprocess tests for runCLICommand: large dual-pipe output, SIGTERM-ignoring timeout, and descendant holding pipe
            let dualOut = AntigravityPluginInstaller.runCLICommand(
                executablePath: "/bin/sh",
                arguments: ["-c", "python3 -c 'import sys; sys.stdout.write(\"A\"*150000); sys.stdout.flush(); sys.stderr.write(\"B\"*150000); sys.stderr.flush()'"],
                timeoutSeconds: 5.0
            )
            check(dualOut.exitCode == 0 && dualOut.stdout.count == 150_000 && dualOut.stderr.utf8.count == 150_000, "runCLICommand must drain >128KB dual pipes without deadlock")

            let termStart = DispatchTime.now().uptimeNanoseconds
            let termOut = AntigravityPluginInstaller.runCLICommand(
                executablePath: "/bin/sh",
                arguments: ["-c", "trap '' TERM; sleep 20"],
                timeoutSeconds: 0.4
            )
            let termElapsedMs = (DispatchTime.now().uptimeNanoseconds - termStart) / 1_000_000
            check(termOut.exitCode == -1 && termElapsedMs < 2500, "runCLICommand must SIGKILL SIGTERM-ignoring child promptly (elapsed=\(termElapsedMs)ms)")

            let descStart = DispatchTime.now().uptimeNanoseconds
            let descOut = AntigravityPluginInstaller.runCLICommand(
                executablePath: "/bin/sh",
                arguments: ["-c", "(sleep 2) & echo ok"],
                timeoutSeconds: 4.0
            )
            let descElapsedMs = (DispatchTime.now().uptimeNanoseconds - descStart) / 1_000_000
            let descStdout = String(data: descOut.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            check(descOut.exitCode == 0 && descStdout == "ok" && descElapsedMs < 1200, "runCLICommand must not block on descendant holding pipes (elapsed=\(descElapsedMs)ms, out=\(descStdout))")
        }

        // MARK: - ConversationTelemetry T1 Tests (Synthetic Fixtures Only)

        func pbVarint(_ value: UInt64) -> Data {
            var v = value
            var out = Data()
            while true {
                var b = UInt8(v & 0x7F)
                v >>= 7
                if v != 0 {
                    b |= 0x80
                    out.append(b)
                } else {
                    out.append(b)
                    break
                }
            }
            return out
        }
        func pbFieldVarint(_ field: UInt64, _ value: UInt64) -> Data {
            pbVarint((field << 3) | 0) + pbVarint(value)
        }
        func pbFieldBytes(_ field: UInt64, _ payload: Data) -> Data {
            pbVarint((field << 3) | 2) + pbVarint(UInt64(payload.count)) + payload
        }
        func pbDuration(ms: Int) -> Data {
            var d = Data()
            let sec = Int64(ms / 1000)
            let nanos = Int64((ms % 1000) * 1_000_000)
            if sec != 0 { d.append(pbFieldVarint(1, UInt64(bitPattern: sec))) }
            if nanos != 0 { d.append(pbFieldVarint(2, UInt64(bitPattern: nanos))) }
            return d
        }
        func syntheticGenBlob(
            modelEnum: Int? = 1532,
            modelName19: String? = "gemini-4-neon",
            modelName21: String? = "Gemini 4 Neon (High)",
            executionModelEnum: Int? = nil,
            input: Int,
            cache: Int,
            output: Int,
            thinking: Int = 0,
            ttftMs: Int? = nil,
            streamingMs: Int? = nil
        ) -> Data {
            var usage = Data()
            if input > 0 { usage.append(pbFieldVarint(2, UInt64(input))) }
            if output > 0 { usage.append(pbFieldVarint(3, UInt64(output))) }
            if cache > 0 { usage.append(pbFieldVarint(5, UInt64(cache))) }
            if thinking > 0 { usage.append(pbFieldVarint(9, UInt64(thinking))) }
            var chat = Data()
            if let modelEnum { chat.append(pbFieldVarint(3, UInt64(modelEnum))) }
            chat.append(pbFieldBytes(4, usage))
            if let ttftMs { chat.append(pbFieldBytes(11, pbDuration(ms: ttftMs))) }
            if let streamingMs { chat.append(pbFieldBytes(12, pbDuration(ms: streamingMs))) }
            if let modelName19 { chat.append(pbFieldBytes(19, Data(modelName19.utf8))) }
            if let modelName21 { chat.append(pbFieldBytes(21, Data(modelName21.utf8))) }
            var gen = pbFieldBytes(1, chat)
            if let executionModelEnum {
                let pe = pbFieldVarint(1, UInt64(executionModelEnum))
                let pc = pbFieldBytes(60, pe)
                gen.append(pbFieldBytes(3, pc))
            }
            return gen
        }
        func writeSyntheticConvDB(at url: URL, genRows: [Data]) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var db: OpaquePointer?
            check(sqlite3_open(url.path, &db) == SQLITE_OK && db != nil, "Open synthetic conv db")
            guard let db else { return }
            defer { sqlite3_close(db) }
            check(sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);", nil, nil, nil) == SQLITE_OK, "Create gen_metadata")
            var stmt: OpaquePointer?
            check(sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO gen_metadata (idx, data, size) VALUES (?, ?, ?);", -1, &stmt, nil) == SQLITE_OK, "Prepare insert")
            defer { sqlite3_finalize(stmt) }
            for (idx, blob) in genRows.enumerated() {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_int(stmt, 1, Int32(idx))
                _ = blob.withUnsafeBytes { raw in
                    sqlite3_bind_blob(stmt, 2, raw.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
                sqlite3_bind_int(stmt, 3, Int32(blob.count))
                check(sqlite3_step(stmt) == SQLITE_DONE, "Insert gen_metadata row \(idx)")
            }
        }
        func writeSyntheticTranscript(brainDir: URL, cid: String, lines: [String]) throws {
            let dir = brainDir.appendingPathComponent(cid, isDirectory: true).appendingPathComponent(".system_generated/logs", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
        }

        runner.runCase("ConversationTelemetry T1: decodes thinkingTokens, enforces thinking<=output, monotonic ledger merge, DB-only re-enrichment, fallback parity") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-selftest-conv-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let brainDir = tmp.appendingPathComponent("brain", isDirectory: true)
            let convDir = tmp.appendingPathComponent("conversations", isDirectory: true)
            let ledgerURL = tmp.appendingPathComponent("ledger.json")
            let cid = "conv-t1"

            let l1 = #"{"created_at":"2026-12-02T02:50:23Z","model":"gemini-4-neon-high","input_tokens":2000,"cache_read_tokens":20000,"output_tokens":1000}"#
            let l2 = #"{"created_at":"2026-12-02T02:50:40Z","model":"gemini-4-neon-high","input_tokens":3000,"cache_read_tokens":25000,"output_tokens":500}"#
            try writeSyntheticTranscript(brainDir: brainDir, cid: cid, lines: [l1, l2])
            try writeSyntheticConvDB(at: convDir.appendingPathComponent("\(cid).db"), genRows: [
                syntheticGenBlob(input: 2000, cache: 20000, output: 1000, thinking: 400, ttftMs: 1200, streamingMs: 5000),
                syntheticGenBlob(input: 999, cache: 0, output: 10, thinking: 5),
                syntheticGenBlob(input: 3000, cache: 25000, output: 500, thinking: 600, ttftMs: 800, streamingMs: 2500),
            ])

            let idx = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
            let s1 = idx.refresh()
            idx.flushLedger()
            check(s1.records.count == 2, "Should parse 2 records")
            check(s1.records[0].thinkingTokens == 400 && s1.records[0].streamingMs == 5000 && s1.records[0].ttftMs == 1200, "Row 0 must carry enriched fields")
            check(s1.records[1].thinkingTokens == nil && s1.records[1].streamingMs == 2500, "Row 1 thinking>output must be dropped while keeping valid streamingMs")

            let now = ISO8601DateParser.parse("2026-12-02T02:51:00Z")!
            let rep = UsageAggregator().aggregate(records: s1.records, conversationCount: s1.conversationCount, now: now)
            check(rep.today.thinkingTokens == 400, "Window thinkingTokens should be 400")
            check(abs(rep.today.thinkingShare - (400.0 / 1500.0)) < 1e-9, "Window thinkingShare should be 400/1500")
            check(rep.todayByModel.first?.thinkingTokens == 400, "Model thinkingTokens should be 400")

            // Growth + missing DB must NOT downgrade row 0
            try fm.removeItem(at: convDir.appendingPathComponent("\(cid).db"))
            let l3 = #"{"created_at":"2026-12-02T02:51:10Z","model":"gemini-4-neon-high","input_tokens":1000,"cache_read_tokens":10000,"output_tokens":200}"#
            try writeSyntheticTranscript(brainDir: brainDir, cid: cid, lines: [l1, l2, l3])
            let idx2 = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
            let s2 = idx2.refresh()
            idx2.flushLedger()
            check(s2.records.count == 3 && s2.records[0].thinkingTokens == 400 && s2.records[0].streamingMs == 5000, "Monotonic merge on growth must preserve prior enriched fields")

            // Short scan must NOT truncate persisted tail
            try writeSyntheticTranscript(brainDir: brainDir, cid: cid, lines: [l1])
            let idx3 = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
            let s3 = idx3.refresh()
            check(s3.records.count == 3 && s3.records[0].thinkingTokens == 400, "Short scan must not truncate persisted tail records")

            // DB-only late update must trigger re-enrichment
            let lateCid = "conv-late"
            try writeSyntheticTranscript(brainDir: brainDir, cid: lateCid, lines: [l1])
            let lateIdx = TranscriptIndex(brainDirectory: brainDir, ledgerURL: tmp.appendingPathComponent("late-ledger.json"), conversationsDirectory: convDir)
            let lr1 = lateIdx.refresh()
            check(lr1.records.first(where: { $0.conversationId == lateCid })?.thinkingTokens == nil, "Before DB arrives, thinkingTokens is nil")
            try writeSyntheticConvDB(at: convDir.appendingPathComponent("\(lateCid).db"), genRows: [
                syntheticGenBlob(input: 2000, cache: 20000, output: 1000, thinking: 333, ttftMs: 500, streamingMs: 2000),
            ])
            let lr2 = lateIdx.refresh()
            check(lr2.records.first(where: { $0.conversationId == lateCid })?.thinkingTokens == 333, "Late DB arrival must trigger re-enrichment even when transcript is unchanged")
        }

        runner.runCase("ConversationTelemetry T2: exact streaming tok/s & TTFT threshold fallback, Level<=2 Orchestrator split pricing, Gemini denominator & non-Orchestrator immutability") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-selftest-t2-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let brainDir = tmp.appendingPathComponent("brain", isDirectory: true)
            let convDir = tmp.appendingPathComponent("conversations", isDirectory: true)
            let ledgerURL = tmp.appendingPathComponent("t2-ledger.json")

            // 1) Non-Orchestrator Level 3 model must NEVER be rewritten even when DB modelName uses a display format.
            let nonOrchCid = "conv-non-orch"
            try writeSyntheticTranscript(brainDir: brainDir, cid: nonOrchCid, lines: [
                #"{"created_at":"2026-12-02T02:55:00Z","model":"gemini-4-neon-high","input_tokens":1000,"cache_read_tokens":9000,"output_tokens":500}"#,
            ])
            try writeSyntheticConvDB(at: convDir.appendingPathComponent("\(nonOrchCid).db"), genRows: [
                syntheticGenBlob(modelEnum: 1532, modelName19: "gemini-4-neon", modelName21: "Gemini 4 Neon (High)", input: 1000, cache: 9000, output: 500, thinking: 100, ttftMs: 1000, streamingMs: 5000),
            ])

            // 2) Orchestrator (Neon) with DB resolving execution step to Gemini 4 Hydrogen (High) & another to Claude Opus 5.5 (High),
            //    plus an unpriced DB model name that must keep Orchestrator (Neon) priced, plus bare Orchestrator with unknown enum staying unpriced.
            let orchCid = "conv-orch"
            try writeSyntheticTranscript(brainDir: brainDir, cid: orchCid, lines: [
                #"{"created_at":"2026-12-02T02:56:00Z","model":"Orchestrator (Neon)","input_tokens":1000000,"cache_read_tokens":0,"output_tokens":0}"#,
                #"{"created_at":"2026-12-02T02:56:20Z","model":"Orchestrator (Neon)","input_tokens":1000000,"cache_read_tokens":0,"output_tokens":0}"#,
                #"{"created_at":"2026-12-02T02:56:40Z","model":"Orchestrator (Neon)","input_tokens":100000,"cache_read_tokens":0,"output_tokens":1000}"#,
                #"{"created_at":"2026-12-02T02:57:00Z","model":"Orchestrator","input_tokens":50000,"cache_read_tokens":0,"output_tokens":500}"#,
            ])
            try writeSyntheticConvDB(at: convDir.appendingPathComponent("\(orchCid).db"), genRows: [
                syntheticGenBlob(modelEnum: 1525, modelName19: nil, modelName21: nil, executionModelEnum: 1525, input: 1000000, cache: 0, output: 0, ttftMs: 1200, streamingMs: 4000),
                syntheticGenBlob(modelEnum: 1402, modelName19: "claude-opus-5-5", modelName21: "Claude Opus 5.5 (High)", executionModelEnum: 1402, input: 1000000, cache: 0, output: 0, ttftMs: 1800, streamingMs: 6000),
                syntheticGenBlob(modelEnum: 99999, modelName19: "mystery-future-model", modelName21: "Mystery Future Model", input: 100000, cache: 0, output: 1000, ttftMs: 900, streamingMs: 10000),
                syntheticGenBlob(modelEnum: 99998, modelName19: "Orchestrator", modelName21: "Orchestrator", input: 50000, cache: 0, output: 500, ttftMs: 1100, streamingMs: 5000),
            ])

            let idx = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
            let scan = idx.refresh()
            idx.flushLedger()

            let nonOrchRec = scan.records.first(where: { $0.conversationId == nonOrchCid })
            check(nonOrchRec?.model == "gemini-4-neon-high", "Non-Orchestrator Level 3 model must stay 'gemini-4-neon-high' (got \(nonOrchRec?.model ?? "nil"))")

            let orchRecs = scan.records.filter { $0.conversationId == orchCid }.sorted { $0.timestamp < $1.timestamp }
            check(orchRecs.count == 4, "Expected 4 orchestrator records")
            check(orchRecs[0].model == "Gemini 4 Hydrogen (High)", "Row 0 should resolve to Hydrogen (got \(orchRecs[0].model))")
            check(orchRecs[1].model == "Claude Opus 5.5 (High)", "Row 1 should resolve to Claude Opus 5.5 (got \(orchRecs[1].model))")
            check(orchRecs[2].model == "Orchestrator (Neon)", "Row 2 unpriced candidate must keep priced Orchestrator (Neon) (got \(orchRecs[2].model))")
            check(orchRecs[3].model == "Orchestrator", "Row 3 bare Orchestrator with unknown enum must stay unpriced Orchestrator (got \(orchRecs[3].model))")

            // Fallback scan when DB vanishes must NOT revert Hydrogen / Claude back to Orchestrator (Neon)
            try fm.removeItem(at: convDir.appendingPathComponent("\(orchCid).db"))
            let idxFallback = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
            let fbScan = idxFallback.refresh()
            let fbOrch = fbScan.records.filter { $0.conversationId == orchCid }.sorted { $0.timestamp < $1.timestamp }
            check(fbOrch[0].model == "Gemini 4 Hydrogen (High)" && fbOrch[1].model == "Claude Opus 5.5 (High)", "Fallback scan without DB must not downgrade resolved Orchestrator child models")

            // Verify Gemini family denominator: Row 0 Hydrogen ($1.50) + Row 2 Neon ($0.30 + $0.015) are Gemini; Row 1 Claude ($4.00) is NOT Gemini; Row 3 bare Orchestrator is unpriced & NOT Gemini
            let now = ISO8601DateParser.parse("2026-12-02T03:00:00Z")!
            let orchReport = UsageAggregator().aggregate(records: orchRecs, conversationCount: 1, now: now)
            check(abs(orchReport.today.geminiCostUSD - (1.50 + 0.30 + 0.015)) < 1e-6, "Gemini denominator cost must reflect Hydrogen + Neon only (got \(orchReport.today.geminiCostUSD))")
            check(orchReport.today.geminiUncachedInputTokens == 1_100_000, "Gemini uncached input must be 1,100,000 (got \(orchReport.today.geminiUncachedInputTokens))")
            check(orchReport.today.unpricedModels == ["Orchestrator"], "Bare Orchestrator must stay flagged as unpriced")

            // Exact streaming speed + TTFT threshold verification:
            // 3 exact records with outputTokens = 500 + 1000 + 500 = 2000, streamingMs = 5000 + 10000 + 5000 = 20000ms => exact 100.0 tok/s, avg TTFT = (1000+900+1100)/3 = 1000ms
            let speedReport = UsageAggregator().aggregate(records: scan.records, conversationCount: scan.conversationCount, now: now)
            check(speedReport.outputSpeed.isExact == true, "3 exact streaming samples must enable exact output speed mode")
            check(abs((speedReport.outputSpeed.recent1hTokPerSec ?? 0) - 100.0) < 0.01, "Weighted streaming speed should be 100.0 tok/s (got \(speedReport.outputSpeed.recent1hTokPerSec ?? -1))")
            check(abs((speedReport.outputSpeed.averageTtftMs ?? 0) - 1000.0) < 0.1, "Average TTFT should be 1000ms (got \(speedReport.outputSpeed.averageTtftMs ?? -1))")

            // Below threshold (1 exact sample out of 5 total output replies -> 20% < 50% and count 1 < 3) must fall back to approximate mode
            var mixedRecs: [TranscriptRecord] = [
                TranscriptRecord(timestamp: now.addingTimeInterval(-100), model: "gemini-4-neon-high", inputTokens: 100, cacheReadTokens: 0, outputTokens: 500, conversationId: "mix", streamingMs: 5000),
            ]
            for i in 1...4 {
                mixedRecs.append(TranscriptRecord(timestamp: now.addingTimeInterval(Double(-100 + i * 10)), model: "gemini-4-neon-high", inputTokens: 100, cacheReadTokens: 0, outputTokens: 300, conversationId: "mix"))
            }
            let mixedReport = UsageAggregator().aggregate(records: mixedRecs, conversationCount: 1, now: now)
            check(mixedReport.outputSpeed.isExact == false, "1/5 exact samples must fall back to approximate mode")
        }

        runner.runCase("ConversationTelemetry Hardening: overflow k/f/s no-trap, untrusted modelName rejected, symlink/corrupt fallback, transientFailure backoff") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-selftest-hardening-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            // 1) Extreme/overflow t, k, f, s values (1e300, 1e306, 5e18, 1e30, -1e30) must NEVER trap or produce non-finite t,
            // must drop only invalid optional fields, allow re-persistence, and never overflow UsageAggregator output speed sums.
            let overflowJSON = """
            {
              "version": 1,
              "updatedAt": "2026-12-02T03:00:00Z",
              "conversations": {
                "conv-overflow": [
                  {"t": 1796179823, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50, "k": 1e30, "f": -1e30, "s": 1e25},
                  {"t": 1796179824, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50, "k": 999, "f": -10, "s": 0},
                  {"t": 1e300, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50},
                  {"t": 1e306, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50},
                  {"t": 1796179825, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50, "f": 5000000000000000000, "s": 5000000000000000000},
                  {"t": 1796179826, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50, "f": 5000000000000000000, "s": 5000000000000000000}
                ]
              }
            }
            """
            let overflowLedgerURL = tmp.appendingPathComponent("overflow-ledger.json")
            try overflowJSON.write(to: overflowLedgerURL, atomically: true, encoding: .utf8)
            let overflowLedger = UsageLedger(fileURL: overflowLedgerURL)
            let loadedOverflow = overflowLedger.mergeAndPersist(liveByConversation: [:])
            check(loadedOverflow.records.count == 6, "Overflow optional/timestamp fields must keep all 6 base entries intact")
            check(loadedOverflow.records.allSatisfy { $0.thinkingTokens == nil && $0.ttftMs == nil && $0.streamingMs == nil }, "All invalid/overflow/above-24h optional fields must be dropped")
            check(loadedOverflow.records.allSatisfy { $0.timestamp.timeIntervalSince1970.isFinite }, "Normalized timestamps must always stay finite")
            // Merging back against live entries with sameIdentity + 1 new entry and flushing must neither trap nor fail JSON encoding.
            var nextLive = loadedOverflow.records
            nextLive.append(TranscriptRecord(timestamp: Date(timeIntervalSince1970: 1_796_179_830), model: "gemini-4-neon-high", inputTokens: 100, cacheReadTokens: 200, outputTokens: 50, conversationId: "conv-overflow"))
            let mergedAgain = overflowLedger.mergeAndPersist(liveByConversation: ["conv-overflow": nextLive])
            overflowLedger.flush()
            check(mergedAgain.records.count == 7, "Re-merging normalized entries via sameIdentity must not trap")
            let reEncodedRaw = try String(contentsOf: overflowLedgerURL, encoding: .utf8)
            check(reEncodedRaw.contains("1796179830"), "Ledger with extreme t must still persist valid JSON after normalization")
            // Aggregating same-hour records with maximum valid 24h streamingMs must never overflow.
            let aggNow = Date(timeIntervalSince1970: 1_796_180_000)
            let maxValidRecs = [
                TranscriptRecord(timestamp: aggNow.addingTimeInterval(-120), model: "gemini-4-neon-high", inputTokens: 100, cacheReadTokens: 0, outputTokens: 1000, conversationId: "c-max", ttftMs: 86_400_000, streamingMs: 86_400_000),
                TranscriptRecord(timestamp: aggNow.addingTimeInterval(-60), model: "gemini-4-neon-high", inputTokens: 100, cacheReadTokens: 0, outputTokens: 1000, conversationId: "c-max", ttftMs: 86_400_000, streamingMs: 86_400_000),
                TranscriptRecord(timestamp: aggNow.addingTimeInterval(-30), model: "gemini-4-neon-high", inputTokens: 100, cacheReadTokens: 0, outputTokens: 1000, conversationId: "c-max", ttftMs: 86_400_000, streamingMs: 86_400_000),
            ]
            let aggReport = UsageAggregator().aggregate(records: maxValidRecs, conversationCount: 1, now: aggNow)
            check(aggReport.outputSpeed.isExact == true && (aggReport.outputSpeed.recent1hTokPerSec ?? 0).isFinite, "Aggregator exact speed must remain finite at max duration")

            // 2) Untrusted DB modelName (prompt text with newline, >64 chars, or arbitrary unpriced text) must NEVER replace bare Orchestrator or unknown.
            let brainDir = tmp.appendingPathComponent("brain", isDirectory: true)
            let convDir = tmp.appendingPathComponent("conversations", isDirectory: true)
            let ledgerURL = tmp.appendingPathComponent("privacy-ledger.json")
            try writeSyntheticTranscript(brainDir: brainDir, cid: "conv-untrusted", lines: [
                #"{"created_at":"2026-12-02T02:50:00Z","model":"Orchestrator","input_tokens":1000,"cache_read_tokens":0,"output_tokens":200}"#,
                #"{"created_at":"2026-12-02T02:52:00Z","model":"Orchestrator","input_tokens":1200,"cache_read_tokens":0,"output_tokens":200}"#,
            ])
            try writeSyntheticConvDB(at: convDir.appendingPathComponent("conv-untrusted.db"), genRows: [
                syntheticGenBlob(modelEnum: nil, modelName19: nil, modelName21: "SECRET_PROMPT_TEXT\nLINE2", input: 1000, cache: 0, output: 200, thinking: 50),
                syntheticGenBlob(modelEnum: 1525, modelName19: nil, modelName21: "user prompt with /path/secret", input: 1200, cache: 0, output: 200, thinking: 50),
            ])
            try writeSyntheticTranscript(brainDir: brainDir, cid: "conv-untrusted-unknown", lines: [
                #"{"created_at":"2026-12-02T02:51:00Z","model":"unknown","input_tokens":1100,"cache_read_tokens":0,"output_tokens":200}"#,
            ])
            try writeSyntheticConvDB(at: convDir.appendingPathComponent("conv-untrusted-unknown.db"), genRows: [
                syntheticGenBlob(modelEnum: nil, modelName19: nil, modelName21: String(repeating: "a", count: 80), input: 1100, cache: 0, output: 200, thinking: 50),
            ])
            let privacyIdx = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
            let pScan = privacyIdx.refresh()
            privacyIdx.flushLedger()
            let pRecs = pScan.records.filter { $0.conversationId == "conv-untrusted" }.sorted { $0.timestamp < $1.timestamp }
            let uRec = pScan.records.first(where: { $0.conversationId == "conv-untrusted-unknown" })
            check(pRecs.count == 2, "Expected 2 records in conv-untrusted")
            check(pRecs[0].model == "Orchestrator", "Newline/secret prompt text must not replace bare Orchestrator (got \(pRecs[0].model))")
            check(uRec?.model == "unknown", "Overlong >64 char text must not replace unknown (got \(uRec?.model ?? "nil"))")
            check(pRecs[1].model == "Gemini 4 Hydrogen (High)", "Untrusted modelName should be ignored and fall through to known modelEnum 1525 (got \(pRecs[1].model))")
            let persistedRaw = try String(contentsOf: ledgerURL, encoding: .utf8)
            check(!persistedRaw.contains("SECRET_PROMPT_TEXT") && !persistedRaw.contains("/path/secret"), "Ledger must never persist untrusted prompt/path strings")

            // 3) Symlink DB refusal & corrupt DB backoff (persistent failure stops retrying after 3 attempts until signature changes).
            try writeSyntheticTranscript(brainDir: brainDir, cid: "conv-sym", lines: [
                #"{"created_at":"2026-12-02T02:50:00Z","model":"gemini-4-neon-high","input_tokens":500,"cache_read_tokens":0,"output_tokens":100}"#,
            ])
            let targetDB = tmp.appendingPathComponent("real-target.db")
            try writeSyntheticConvDB(at: targetDB, genRows: [syntheticGenBlob(input: 500, cache: 0, output: 100, thinking: 40)])
            try fm.createSymbolicLink(at: convDir.appendingPathComponent("conv-sym.db"), withDestinationURL: targetDB)

            try writeSyntheticTranscript(brainDir: brainDir, cid: "conv-broken-db", lines: [
                #"{"created_at":"2026-12-02T02:50:00Z","model":"gemini-4-neon-high","input_tokens":600,"cache_read_tokens":0,"output_tokens":100}"#,
            ])
            let brokenDB = convDir.appendingPathComponent("conv-broken-db.db")
            try Data("NOT_A_VALID_SQLITE_HEADER".utf8).write(to: brokenDB)

            let guardIdx = TranscriptIndex(brainDirectory: brainDir, ledgerURL: tmp.appendingPathComponent("guard-ledger.json"), conversationsDirectory: convDir)
            let g1 = guardIdx.refresh()
            check(g1.records.first(where: { $0.conversationId == "conv-sym" })?.thinkingTokens == nil, "Symlink DB must be refused")
            check(g1.records.first(where: { $0.conversationId == "conv-broken-db" })?.thinkingTokens == nil, "Corrupt SQLite file must degrade safely")
            // Trigger 3 consecutive failures so backoff parks on the broken signature, then replace with valid DB (new signature) -> must recover!
            _ = guardIdx.refresh()
            _ = guardIdx.refresh()
            _ = guardIdx.refresh()
            try fm.removeItem(at: brokenDB)
            try writeSyntheticConvDB(at: brokenDB, genRows: [syntheticGenBlob(input: 600, cache: 0, output: 100, thinking: 45)])
            let gRecovered = guardIdx.refresh()
            check(gRecovered.records.first(where: { $0.conversationId == "conv-broken-db" })?.thinkingTokens == 45, "Replacing broken DB with a new signature must reset backoff and enrich")

            // Multi-source desktop + CLI scan with paired telemetry DBs & missing-source resilience
            let multiRoot = tmp.appendingPathComponent("multi-source", isDirectory: true)
            let dBrain = multiRoot.appendingPathComponent("desktop/brain", isDirectory: true)
            let dConvs = multiRoot.appendingPathComponent("desktop/conversations", isDirectory: true)
            let cBrain = multiRoot.appendingPathComponent("cli/brain", isDirectory: true)
            let cConvs = multiRoot.appendingPathComponent("cli/conversations", isDirectory: true)
            let missingBrain = multiRoot.appendingPathComponent("missing/brain", isDirectory: true)
            let multiLedger = multiRoot.appendingPathComponent("multi-ledger.json", isDirectory: false)
            try writeSyntheticTranscript(brainDir: dBrain, cid: "conv-desktop", lines: [
                #"{"created_at":"2026-12-02T03:10:00Z","model":"gemini-4-neon-high","input_tokens":1200,"cache_read_tokens":4000,"output_tokens":200}"#,
            ])
            try writeSyntheticConvDB(at: dConvs.appendingPathComponent("conv-desktop.db"), genRows: [
                syntheticGenBlob(input: 1200, cache: 4000, output: 200, thinking: 60, ttftMs: 500, streamingMs: 2000),
            ])
            try writeSyntheticTranscript(brainDir: cBrain, cid: "conv-cli", lines: [
                #"{"created_at":"2026-12-02T03:11:00Z","model":"Orchestrator (Neon)","input_tokens":2500,"cache_read_tokens":9000,"output_tokens":400}"#,
            ])
            try writeSyntheticConvDB(at: cConvs.appendingPathComponent("conv-cli.db"), genRows: [
                syntheticGenBlob(modelEnum: 1532, modelName21: "Gemini 4 Neon (High)", input: 2500, cache: 9000, output: 400, thinking: 150, ttftMs: 800, streamingMs: 3200),
            ])
            let multiIdx = TranscriptIndex(
                sources: [
                    TranscriptSource(brainDirectory: dBrain, conversationsDirectory: dConvs),
                    TranscriptSource(brainDirectory: cBrain, conversationsDirectory: cConvs),
                    TranscriptSource(brainDirectory: missingBrain, conversationsDirectory: nil),
                ],
                ledgerURL: multiLedger
            )
            let multiScan = multiIdx.refresh()
            multiIdx.flushLedger()
            check(multiScan.conversationCount == 2 && multiScan.records.count == 2, "Multi-source scan merges desktop + CLI conversations while ignoring missing source")
            let dRec = multiScan.records.first(where: { $0.conversationId == "conv-desktop" })
            let cRec = multiScan.records.first(where: { $0.conversationId == "conv-cli" })
            check(dRec?.thinkingTokens == 60 && dRec?.streamingMs == 2000, "Desktop conversation enriches from desktop conversations DB")
            check(cRec?.model == "Gemini 4 Neon (High)" && cRec?.thinkingTokens == 150 && cRec?.streamingMs == 3200, "CLI conversation enriches from CLI conversations DB")
            let defaults = TranscriptIndex.defaultSources
            check(defaults.count == 2
                && defaults[0].brainDirectory.standardizedFileURL == TranscriptIndex.defaultBrainDirectory.standardizedFileURL
                && defaults[1].brainDirectory.standardizedFileURL == TranscriptIndex.defaultCLIBrainDirectory.standardizedFileURL
                && defaults[1].conversationsDirectory?.standardizedFileURL == ConversationTelemetryReader.defaultCLIConversationsDirectory.standardizedFileURL,
                "TranscriptIndex.defaultSources includes paired desktop and CLI directories")
        }

        runCase("QuotaEstimator v2: 14-point composition drift regression, k_act rollover, legacy v1 JSON, and cross-restart bounce") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-test-drift-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }
            let calURL = tmp.appendingPathComponent("calibration.json")

            let resetEpoch = 1_800_000_000.0
            let resetDate = Date(timeIntervalSince1970: resetEpoch)
            let seedJSON = """
            {"version":1,"windows":{"drift@test.com|weekly":{"resetEpoch":\(Int(resetEpoch)),"samples":[],"priorCostUSD":1683.16,"priorTokens":5000000000,"lastUsed":0,"lastRequests":0,"lastCostUSD":0,"lastTokens":0}}}
            """
            try seedJSON.write(to: calURL, atomically: true, encoding: .utf8)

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
            check(lastEst?.isBlendedWithPrior == true, "14-point composition drift must stay blended with prior (no false regime shift)")
            check(lastEst?.usedPriorOnly == false, "14-point drift estimate must not be prior-only")
            check((lastEst?.fullCostUSD ?? 0) >= 2300.0 && (lastEst?.fullCostUSD ?? 0) <= 2460.0,
                  "14-point drift estimate must fall in $2,300..$2,460, got \(lastEst?.fullCostUSD ?? -1)")

            let nextReset = resetDate.addingTimeInterval(7 * 86_400)
            let rolled = estimator.observeAndEstimateWeekly(
                accountKey: "drift@test.com",
                resetTime: nextReset,
                usedFraction: 0.005,
                spentCostUSD: 10.0,
                spentTokens: 30_000_000,
                requestCount: 2,
                capturedAt: resetDate.addingTimeInterval(3600),
                planTier: "Ultra"
            )
            check(rolled?.usedPriorOnly == true, "Early next week should return archived prior")
            check((rolled?.fullCostUSD ?? 0) > 2000.0 && (rolled?.fullCostUSD ?? 0) < 2110.0,
                  "Rollover must archive k_act rather than raw Theil-Sen, got \(rolled?.fullCostUSD ?? -1)")

            // Legacy v1 JSON without new optional keys decodes cleanly + post-bounce persists across reload.
            let legacyURL = tmp.appendingPathComponent("legacy.json")
            let legacyJSON = """
            {"version":1,"windows":{"legacy@test.com|weekly":{"resetEpoch":\(Int(resetEpoch)),"samples":[{"u":0.21,"costUSD":6,"tokens":600000,"requests":8}],"priorCostUSD":600,"priorTokens":6000000,"lastUsed":0.21,"lastRequests":8,"lastCostUSD":6,"lastTokens":600000}}}
            """
            try legacyJSON.write(to: legacyURL, atomically: true, encoding: .utf8)
            let leg1 = QuotaEstimator(fileURL: legacyURL)
            let b1 = leg1.observeAndEstimateWeekly(accountKey: "legacy@test.com", resetTime: resetDate, usedFraction: 0.05, spentCostUSD: 100, spentTokens: 10_000_000, requestCount: 10)
            check(b1?.usedPriorOnly == true, "Hard bounce from 0.21 -> 0.05 must return prior only")
            let leg2 = QuotaEstimator(fileURL: legacyURL)
            let b2 = leg2.observeAndEstimateWeekly(accountKey: "legacy@test.com", resetTime: resetDate, usedFraction: 0.06, spentCostUSD: 106, spentTokens: 11_000_000, requestCount: 11)
            check(b2?.usedPriorOnly == true, "Post-bounce protection must persist across restart")
            let b3 = leg2.observeAndEstimateWeekly(accountKey: "legacy@test.com", resetTime: resetDate, usedFraction: 0.08, spentCostUSD: 118, spentTokens: 13_000_000, requestCount: 12)
            check(b3?.usedPriorOnly == false && abs((b3?.fullCostUSD ?? 0) - 600.0) < 5.0, "Post-bounce 3-point slope must recover $600")
        }

        runCase("QuotaEstimator v2: bounce debouncing, zeroing, early reset, anchor drift, out-of-order, and planTier upgrade") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-test-bounce-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }
            let calURL = tmp.appendingPathComponent("calibration.json")

            let reset = Date(timeIntervalSince1970: 1_800_000_000)
            let t0 = reset.addingTimeInterval(-4 * 86_400)
            let seedJSON = """
            {"version":1,"windows":{"b@test.com|weekly":{"resetEpoch":\(Int(reset.timeIntervalSince1970)),"samples":[],"priorCostUSD":1000,"priorTokens":10000000,"lastUsed":0,"lastRequests":0,"lastCostUSD":0,"lastTokens":0}}}
            """
            try seedJSON.write(to: calURL, atomically: true, encoding: .utf8)

            let est = QuotaEstimator(fileURL: calURL)
            _ = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.10, spentCostUSD: 100, spentTokens: 1_000_000, requestCount: 10, capturedAt: t0, planTier: "  Pro ")
            _ = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.12, spentCostUSD: 120, spentTokens: 1_200_000, requestCount: 12, capturedAt: t0.addingTimeInterval(600), planTier: "Pro")
            let s3 = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.15, spentCostUSD: 150, spentTokens: 1_500_000, requestCount: 15, capturedAt: t0.addingTimeInterval(1200), planTier: "Pro")
            check(s3?.sampleCount == 3, "Expected 3 samples before soft dip")

            // Single soft drop (-0.006) + duplicate snapshot tick must NOT clear samples.
            let soft1 = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.144, spentCostUSD: 151, spentTokens: 1_510_000, requestCount: 16, capturedAt: t0.addingTimeInterval(1800), planTier: "Pro")
            check(soft1?.sampleCount == 3 && soft1?.usedPriorOnly == false, "Single soft dip must not clear samples")
            let softDup = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.144, spentCostUSD: 151, spentTokens: 1_510_000, requestCount: 16, capturedAt: t0.addingTimeInterval(1800), planTier: "Pro")
            check(softDup?.sampleCount == 3, "Same capturedAt tick must not confirm pending soft bounce")

            // Second consecutive drop with newer capturedAt confirms bounce.
            let soft2 = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.143, spentCostUSD: 152, spentTokens: 1_520_000, requestCount: 17, capturedAt: t0.addingTimeInterval(2400), planTier: "Pro")
            check(soft2?.sampleCount == 1 && soft2?.usedPriorOnly == true, "Second consecutive soft drop must reset samples")

            // Hard drop (> 0.02) resets immediately, and `u == 0` requires two distinct capturedAt observations.
            _ = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.18, spentCostUSD: 189, spentTokens: 1_890_000, requestCount: 20, capturedAt: t0.addingTimeInterval(3000), planTier: "Pro")
            let hard = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.15, spentCostUSD: 190, spentTokens: 1_900_000, requestCount: 21, capturedAt: t0.addingTimeInterval(3600), planTier: "Pro")
            check(hard?.sampleCount == 1 && hard?.usedPriorOnly == true, "Hard drop (> 0.02) must reset immediately")

            _ = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.165, spentCostUSD: 205, spentTokens: 2_050_000, requestCount: 23, capturedAt: t0.addingTimeInterval(4200), planTier: "Pro")
            let preZero = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.18, spentCostUSD: 220, spentTokens: 2_200_000, requestCount: 25, capturedAt: t0.addingTimeInterval(4800), planTier: "Pro")
            check(preZero?.sampleCount == 3, "Expected 3 samples before zeroing glitch test")

            // Single u == 0 glitch + duplicate tick must NOT clear samples; recovery preserves them.
            let zGlitch = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.0, spentCostUSD: 220, spentTokens: 2_200_000, requestCount: 25, capturedAt: t0.addingTimeInterval(5400), planTier: "Pro")
            check(zGlitch?.sampleCount == 3 && zGlitch?.usedPriorOnly == true, "Single u == 0 glitch must NOT clear samples")
            let zDup = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.0, spentCostUSD: 220, spentTokens: 2_200_000, requestCount: 25, capturedAt: t0.addingTimeInterval(5400), planTier: "Pro")
            check(zDup?.sampleCount == 3, "Duplicate u == 0 tick must NOT confirm zeroing")
            let zRecover = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.19, spentCostUSD: 230, spentTokens: 2_300_000, requestCount: 27, capturedAt: t0.addingTimeInterval(6000), planTier: "Pro")
            check(zRecover?.sampleCount == 4 && zRecover?.usedPriorOnly == false, "Non-zero recovery after single u == 0 must preserve samples")

            // Two consecutive u == 0 with distinct capturedAt confirm zeroing.
            let zPend = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.0, spentCostUSD: 230, spentTokens: 2_300_000, requestCount: 27, capturedAt: t0.addingTimeInterval(6600), planTier: "Pro")
            check(zPend?.sampleCount == 4, "First u == 0 after recovery must stay pending")
            let zConfirm = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.0, spentCostUSD: 230, spentTokens: 2_300_000, requestCount: 27, capturedAt: t0.addingTimeInterval(7200), planTier: "Pro")
            check(zConfirm?.sampleCount == 0 && zConfirm?.usedPriorOnly == true, "Second consecutive u == 0 with distinct capturedAt must clear samples")

            // Isolated out-of-order older capturedAt (same planTier) ignored.
            let ooo = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: reset, usedFraction: 0.50, spentCostUSD: 999, spentTokens: 9_999_000, requestCount: 99, capturedAt: t0.addingTimeInterval(-60), planTier: "Pro")
            check(ooo?.usedPriorOnly == true && abs((ooo?.fullCostUSD ?? 0) - 1000.0) < 1.0 && ooo?.sampleCount == 0, "Out-of-order snapshot must be ignored")

            // Early reset preserves prior ($1000) and resets samples.
            let tEarly = t0.addingTimeInterval(7800)
            let earlyReset = reset.addingTimeInterval(-2 * 86_400)
            let early = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: earlyReset, usedFraction: 0.01, spentCostUSD: 10, spentTokens: 100_000, requestCount: 2, capturedAt: tEarly, planTier: "pro")
            check(early?.usedPriorOnly == true && abs((early?.fullCostUSD ?? 0) - 1000.0) < 1.0 && early?.sampleCount == 1,
                  "Early reset must preserve prior and restart sampling")

            // Populate high usage then trigger non-full-week anchor drift (< 6d forward while before reset): must NOT archive into prior.
            _ = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: earlyReset, usedFraction: 0.06, spentCostUSD: 200, spentTokens: 2_000_000, requestCount: 10, capturedAt: tEarly.addingTimeInterval(600), planTier: "pro")
            _ = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: earlyReset, usedFraction: 0.12, spentCostUSD: 500, spentTokens: 5_000_000, requestCount: 20, capturedAt: tEarly.addingTimeInterval(1200), planTier: "pro")
            let driftedReset = earlyReset.addingTimeInterval(3 * 86_400)
            let drift = est.observeAndEstimateWeekly(accountKey: "b@test.com", resetTime: driftedReset, usedFraction: 0.0, spentCostUSD: 0, spentTokens: 0, requestCount: 0, capturedAt: tEarly.addingTimeInterval(1800), planTier: "pro")
            check(drift?.usedPriorOnly == true && abs((drift?.fullCostUSD ?? 0) - 1000.0) < 1.0 && drift?.sampleCount == 0,
                  "Non-full-week anchor drift (< 6d) must not corrupt historical prior")
        }

        runCase("QuotaEstimator v2: early-week heavy usage adaptive shift threshold, planTier sanitization, and fallback compatibility") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-test-tier-heavy-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            // 1. Adaptive Regime Shift threshold: prior $1,683.16, span = 0.035, 1.545x surge ($2,600) must NOT trigger shift (threshold = 1.45 + 0.01/0.035 ≈ 1.736).
            let heavyURL = tmp.appendingPathComponent("heavy.json")
            let reset = Date(timeIntervalSince1970: 1_800_000_000)
            let t0 = reset.addingTimeInterval(-6 * 86_400)
            let heavySeed = """
            {"version":1,"windows":{"heavy@test.com|weekly":{"resetEpoch":\(Int(reset.timeIntervalSince1970)),"samples":[],"priorCostUSD":1683.16,"priorTokens":5000000000,"lastUsed":0,"lastRequests":0,"lastCostUSD":0,"lastTokens":0}}}
            """
            try heavySeed.write(to: heavyURL, atomically: true, encoding: .utf8)
            let heavyEst = QuotaEstimator(fileURL: heavyURL)
            _ = heavyEst.observeAndEstimateWeekly(accountKey: "heavy@test.com", resetTime: reset, usedFraction: 0.015, spentCostUSD: 39.0, spentTokens: 110_000_000, requestCount: 4, capturedAt: t0, planTier: "Ultra")
            _ = heavyEst.observeAndEstimateWeekly(accountKey: "heavy@test.com", resetTime: reset, usedFraction: 0.030, spentCostUSD: 78.0, spentTokens: 220_000_000, requestCount: 8, capturedAt: t0.addingTimeInterval(600), planTier: "Ultra")
            let heavyRes = heavyEst.observeAndEstimateWeekly(accountKey: "heavy@test.com", resetTime: reset, usedFraction: 0.050, spentCostUSD: 130.0, spentTokens: 365_000_000, requestCount: 12, capturedAt: t0.addingTimeInterval(1200), planTier: "Ultra")
            check(heavyRes?.isBlendedWithPrior == true && heavyRes?.usedPriorOnly == false, "Short-span early-week 1.545x surge must stay blended under adaptive threshold")
            check((heavyRes?.fullCostUSD ?? 0) > 2150.0 && (heavyRes?.fullCostUSD ?? 0) < 2400.0, "Adaptive-threshold blended estimate should stay near $2,294, got \(heavyRes?.fullCostUSD ?? -1)")

            // 2. Existing window fallback prior compatibility + planTier sanitization + upgrade suppression across reload.
            let tierURL = tmp.appendingPathComponent("tier.json")
            let tierSeed = """
            {"version":1,"windows":{"tier@test.com|weekly":{"resetEpoch":\(Int(reset.timeIntervalSince1970)),"samples":[],"lastUsed":0,"lastRequests":0,"lastCostUSD":0,"lastTokens":0}}}
            """
            try tierSeed.write(to: tierURL, atomically: true, encoding: .utf8)
            let tierEst = QuotaEstimator(fileURL: tierURL)
            let seeded = tierEst.observeAndEstimateWeekly(accountKey: "tier@test.com", resetTime: reset, usedFraction: 0.005, spentCostUSD: 3, spentTokens: 30_000, requestCount: 1, fallbackPriorCostUSD: 600, fallbackPriorTokens: 6_000_000, capturedAt: t0, planTier: "  Google   AI_Pro!! /ignored\n")
            check(seeded?.usedPriorOnly == true && abs((seeded?.fullCostUSD ?? 0) - 600.0) < 1.0, "Existing window without prior must still seed from fallbackPriorCostUSD")
            let diskJSON = try String(contentsOf: tierURL, encoding: .utf8)
            check(diskJSON.contains("google ai_pro ignored") && !diskJSON.contains("!!") && !diskJSON.contains("/"),
                  "Persisted planTier must sanitize to [a-z0-9 _-] <= 32 chars")

            let upgradeStart = tierEst.observeAndEstimateWeekly(accountKey: "tier@test.com", resetTime: reset, usedFraction: 0.005, spentCostUSD: 10, spentTokens: 100_000, requestCount: 1, fallbackPriorCostUSD: 600, fallbackPriorTokens: 6_000_000, capturedAt: t0.addingTimeInterval(600), planTier: "Ultra")
            check(upgradeStart == nil, "Plan tier upgrade must clear prior and enter cold start")

            let reloadedTier = QuotaEstimator(fileURL: tierURL)
            let stillCold = reloadedTier.observeAndEstimateWeekly(accountKey: "tier@test.com", resetTime: reset, usedFraction: 0.008, spentCostUSD: 16, spentTokens: 160_000, requestCount: 2, fallbackPriorCostUSD: 600, fallbackPriorTokens: 6_000_000, capturedAt: t0.addingTimeInterval(1200), planTier: "ultra")
            check(stillCold == nil, "tierResetPriorSuppressed must persist across reload so fallback cannot resurrect old tier prior")

            let ultraCold = reloadedTier.observeAndEstimateWeekly(accountKey: "tier@test.com", resetTime: reset, usedFraction: 0.03, spentCostUSD: 60, spentTokens: 600_000, requestCount: 6, fallbackPriorCostUSD: 600, fallbackPriorTokens: 6_000_000, capturedAt: t0.addingTimeInterval(1800), planTier: "ultra")
            check(ultraCold?.isBlendedWithPrior == false && abs((ultraCold?.fullCostUSD ?? 0) - 2000.0) < 1.0,
                  "Ultra cold-start must compute new tier capacity ($2,000)")
        }

        runCase("UsageAggregator v2: elapsedDaysExact, trailing7d, expired weekly reset stepping, and month/week projections") {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            let agg = UsageAggregator(pricing: .default, calendar: calendar)

            let day17Start = ISO8601DateParser.parse("2026-12-09T08:50:08Z")!
            let futureReset = ISO8601DateParser.parse("2026-12-13T08:50:08Z")!
            let rStart = agg.aggregate(records: [], conversationCount: 0, now: day17Start, officialWeeklyResetTime: futureReset, billingDay: 23)
            check(rStart.monthPeriod?.currentDay == 17 && abs((rStart.monthPeriod?.elapsedDaysExact ?? -1) - 16.0) < 1e-6,
                  "Day 17 start must have currentDay=17 and elapsedDaysExact=16.0")

            // Expired weekly reset steps forward by 7d multiples instead of falling back to now - 7d.
            let expiredReset = ISO8601DateParser.parse("2026-12-13T08:50:08Z")!
            let now1hPast = expiredReset.addingTimeInterval(3600)
            let oldWeekRec = TranscriptRecord(timestamp: expiredReset.addingTimeInterval(-3600), model: "gemini-2.5-pro", inputTokens: 1_000_000, cacheReadTokens: 0, outputTokens: 0, conversationId: "old")
            let newWeekRec = TranscriptRecord(timestamp: expiredReset.addingTimeInterval(1800), model: "gemini-2.5-pro", inputTokens: 200_000, cacheReadTokens: 0, outputTokens: 0, conversationId: "new")
            let tooOldRec = TranscriptRecord(timestamp: now1hPast.addingTimeInterval(-8 * 86_400), model: "gemini-2.5-pro", inputTokens: 5_000_000, cacheReadTokens: 0, outputTokens: 0, conversationId: "old8d")
            let expReport = agg.aggregate(records: [tooOldRec, oldWeekRec, newWeekRec], conversationCount: 3, now: now1hPast, officialWeeklyResetTime: expiredReset, billingDay: 23)
            check(expReport.weekPeriod?.start == expiredReset, "Expired weekly reset must step forward to [reset, reset+7d-1]")
            check(expReport.week.requestCount == 1 && expReport.week.uncachedInputTokens == 200_000, "New week must exclude pre-reset record")
            check(expReport.trailing7dTokens == 1_200_000 && expReport.trailing7dCostUSD > expReport.week.estimatedCostUSD,
                  "Trailing 7d must sum all records within [now-7d, now]")

            let now8dPast = expiredReset.addingTimeInterval(8 * 86_400 + 7200)
            let exp8d = agg.aggregate(records: [], conversationCount: 0, now: now8dPast, officialWeeklyResetTime: expiredReset, billingDay: 23)
            check(exp8d.weekPeriod?.start == expiredReset.addingTimeInterval(7 * 86_400), "Multi-week expired reset must step by integer multiples of 7d")

            // Month run-rate projection & early-month trailing 7d daily average.
            let pStart = ISO8601DateParser.parse("2026-11-23T08:50:08Z")!
            let pEnd = ISO8601DateParser.parse("2026-12-23T08:50:07Z")!
            let mp163 = BillingPeriodInfo(start: pStart, end: pEnd, currentDay: 17, totalDays: 30, remainingDays: 14, elapsedDaysExact: 16.3)
            let ms = UsageWindowSummary(uncachedInputTokens: 500_000_000, requestCount: 1000, estimatedCostUSD: 1946.21, geminiCostUSD: 1900.0)
            let mProj = UsageAggregator.projectMonth(summary: ms, period: mp163, trailing7dCostUSD: 700, trailing7dTokens: 200_000_000)
            check(mProj?.isRunRate == true && abs((mProj?.costUSD ?? 0) - (1946.21 / 16.3 * 30.0)) < 0.01, "Month >= 3d must extrapolate with exact elapsedDaysExact")

            let mpEarly = BillingPeriodInfo(start: pStart, end: pEnd, currentDay: 1, totalDays: 30, remainingDays: 30, elapsedDaysExact: 0.5)
            let es = UsageWindowSummary(uncachedInputTokens: 10_000_000, requestCount: 10, estimatedCostUSD: 40.0)
            let mEarly = UsageAggregator.projectMonth(summary: es, period: mpEarly, trailing7dCostUSD: 700, trailing7dTokens: 70_000_000)
            check(mEarly?.isRunRate == true && abs((mEarly?.costUSD ?? 0) - 2990.0) < 0.01 && abs((mEarly?.remainingCostUSD ?? 0) - 2950.0) < 0.01,
                  "Month < 3d with trailing7d must use trailing 7d daily average")

            // Week calibrated projection uses (1 - u) * fullWeek when fresh, ignoring Claude spend, and falls back to fullWeek - geminiCostUSD when stale.
            let wp = BillingPeriodInfo(start: pStart, end: pStart.addingTimeInterval(7 * 86_400 - 1), currentDay: 4, totalDays: 7, remainingDays: 4, elapsedDaysExact: 3.5)
            let wsMixed = UsageWindowSummary(uncachedInputTokens: 100_000_000, requestCount: 200, estimatedCostUSD: 600.0, geminiCostUSD: 450.0)
            let wFresh = UsageAggregator.projectWeek(summary: wsMixed, period: wp, calibratedFullWeekCostUSD: 2400, calibratedFullWeekTokens: 6_000_000_000, officialWeeklyUsedFraction: 0.20, officialQuotaIsStale: false, officialWeeklyResetElapsed: false)
            check(wFresh?.isRunRate == false && abs((wFresh?.remainingCostUSD ?? 0) - 1920.0) < 0.01, "Fresh week remaining must equal (1 - u) * fullWeek")
            let wStale = UsageAggregator.projectWeek(summary: wsMixed, period: wp, calibratedFullWeekCostUSD: 2400, calibratedFullWeekTokens: 6_000_000_000, officialWeeklyUsedFraction: 0.20, officialQuotaIsStale: true, officialWeeklyResetElapsed: false)
            check(wStale?.isRunRate == false && abs((wStale?.remainingCostUSD ?? 0) - 1950.0) < 0.01, "Stale week remaining must fall back to fullWeek - geminiCostUSD")
            let wCalibOverride = UsageAggregator.projectWeek(summary: wsMixed, period: wp, calibratedFullWeekCostUSD: 2400, calibratedFullWeekTokens: 6_000_000_000, officialWeeklyUsedFraction: 0.20, officialQuotaIsStale: true, officialWeeklyResetElapsed: false, calibrationWeekGeminiCostUSD: 300.0)
            check(wCalibOverride?.isRunRate == false && abs((wCalibOverride?.remainingCostUSD ?? 0) - 2100.0) < 0.01, "Stale week remaining must subtract calibrationWeekGeminiCostUSD when excluding external accounts")
            let wRunRate = UsageAggregator.projectWeek(summary: wsMixed, period: wp, calibratedFullWeekCostUSD: nil, calibratedFullWeekTokens: nil, officialWeeklyUsedFraction: nil, officialQuotaIsStale: true, officialWeeklyResetElapsed: false)
            check(wRunRate?.isRunRate == true && abs((wRunRate?.costUSD ?? 0) - 1200.0) < 0.01, "Uncalibrated week must fall back to exact-elapsed run-rate")
        }

        runCase("Collaboration topology, model source attribution, drift detection, and tool activity") {
            // 1. Pure classifier: Teamwork 3-level tree, Swarm workers, builtin subagents, cycle guard.
            let rawNodes: [RawTopologyRow] = [
                RawTopologyRow(conversationId: "root-tw", parentConversationId: "", agentName: "", nestingDepth: 0),
                RawTopologyRow(conversationId: "tw-entry", parentConversationId: "root-tw", agentName: "teamwork", nestingDepth: 1),
                RawTopologyRow(conversationId: "tw-orch", parentConversationId: "tw-entry", agentName: "teamwork_orchestrator", nestingDepth: 2),
                RawTopologyRow(conversationId: "tw-impl", parentConversationId: "tw-orch", agentName: "teamwork_implementer", nestingDepth: 3),
                RawTopologyRow(conversationId: "root-sw", parentConversationId: "", agentName: "", nestingDepth: 0),
                RawTopologyRow(conversationId: "sw-worker", parentConversationId: "root-sw", agentName: "editor-canvas", nestingDepth: 1),
                RawTopologyRow(conversationId: "sw-browser", parentConversationId: "root-sw", agentName: "browser", nestingDepth: 1),
                RawTopologyRow(conversationId: "plain-sub", parentConversationId: "root-solo", agentName: "custom-helper", nestingDepth: 1),
                RawTopologyRow(conversationId: "root-solo", parentConversationId: "", agentName: "", nestingDepth: 0),
                // Cycle guard negative case
                RawTopologyRow(conversationId: "cyc-a", parentConversationId: "cyc-b", agentName: "loop", nestingDepth: 1),
                RawTopologyRow(conversationId: "cyc-b", parentConversationId: "cyc-a", agentName: "loop", nestingDepth: 1),
            ]
            let topo = ConversationTopologyClassifier.classify(
                rows: rawNodes,
                swarmCoordinatorIds: ["root-sw"]
            )
            check(topo["root-tw"]?.mode == .solo && topo["root-tw"]?.rootConversationId == "root-tw", "Top-level root must classify as solo")
            check(topo["tw-entry"]?.mode == .teamwork && topo["tw-entry"]?.rootConversationId == "root-tw", "Teamwork entry must classify as teamwork and point to root-tw")
            check(topo["tw-impl"]?.mode == .teamwork && topo["tw-impl"]?.rootConversationId == "root-tw", "3-level teamwork child must inherit teamwork and roll up to root-tw")
            check(topo["sw-worker"]?.mode == .swarm && topo["sw-worker"]?.rootConversationId == "root-sw", "Worker under swarm.json coordinator must classify as swarm")
            check(topo["sw-browser"]?.mode == .subagent && topo["sw-browser"]?.rootConversationId == "root-sw", "Builtin browser child even under swarm coordinator must classify as subagent")
            check(topo["plain-sub"]?.mode == .subagent && topo["plain-sub"]?.rootConversationId == "root-solo", "Child without swarm.json coordinator must classify as subagent")
            check(topo["cyc-a"] != nil && topo["cyc-b"] != nil, "Cyclic parent pointers must terminate cleanly without infinite loop")

            // 2. SQLite schema fallback & real SQLite topology load
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-test-collab-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let missingDetector = RunningAgentDetector(
                desktopDatabaseURL: tmp.appendingPathComponent("missing-desktop.db"),
                cliDatabaseURL: tmp.appendingPathComponent("missing-cli.db")
            )
            check(missingDetector.loadTopology(brainDirectories: [tmp]).isEmpty, "Missing DB must safely return empty topology")

            // Create SQLite DB with conversation_summaries + swarm.json marker on root-sw
            let dbURL = tmp.appendingPathComponent("conversation_summaries.db")
            var db: OpaquePointer?
            check(sqlite3_open(dbURL.path, &db) == SQLITE_OK, "Open test topology DB")
            let schemaSQL = """
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY,
                title TEXT NOT NULL DEFAULT '',
                nesting_depth INTEGER NOT NULL DEFAULT 0,
                parent_conversation_id TEXT NOT NULL DEFAULT '',
                agent_name TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT '',
                killed INTEGER NOT NULL DEFAULT 0,
                last_modified_time TEXT NOT NULL DEFAULT ''
            );
            INSERT INTO conversation_summaries VALUES ('root-sw','Swarm Root',0,'','','CASCADE_RUN_STATUS_IDLE',0,'2026-12-12 08:00:00Z');
            INSERT INTO conversation_summaries VALUES ('sw-worker','Worker 1',1,'root-sw','editor-canvas','CASCADE_RUN_STATUS_IDLE',0,'2026-12-12 08:05:00Z');
            INSERT INTO conversation_summaries VALUES ('root-tw','TW Root',0,'','','CASCADE_RUN_STATUS_IDLE',0,'2026-12-12 08:00:00Z');
            INSERT INTO conversation_summaries VALUES ('tw-entry','TW',1,'root-tw','teamwork','CASCADE_RUN_STATUS_IDLE',0,'2026-12-12 08:01:00Z');
            INSERT INTO conversation_summaries VALUES ('tw-impl','Impl',2,'tw-entry','teamwork_implementer','CASCADE_RUN_STATUS_IDLE',0,'2026-12-12 08:02:00Z');
            """
            check(sqlite3_exec(db, schemaSQL, nil, nil, nil) == SQLITE_OK, "Seed test topology DB")
            sqlite3_close(db)

            let brainDir = tmp.appendingPathComponent("brain", isDirectory: true)
            let swarmMarkerDir = brainDir.appendingPathComponent("root-sw/.system_generated/swarm", isDirectory: true)
            try fm.createDirectory(at: swarmMarkerDir, withIntermediateDirectories: true)
            try "{\"version\":1}".write(to: swarmMarkerDir.appendingPathComponent("swarm.json"), atomically: true, encoding: .utf8)

            let dbDetector = RunningAgentDetector(
                desktopDatabaseURL: dbURL,
                cliDatabaseURL: tmp.appendingPathComponent("missing-cli.db")
            )
            let loadedTopo = dbDetector.loadTopology(brainDirectories: [brainDir])
            check(loadedTopo["sw-worker"]?.mode == .swarm && loadedTopo["tw-impl"]?.mode == .teamwork,
                  "SQLite loadTopology must resolve swarm.json marker and multi-level teamwork")

            // 3. TranscriptParser & TranscriptIndex tool name extraction (enum-only, 1h window)
            let logsDir = brainDir.appendingPathComponent("root-tw/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
            let now = ISO8601DateParser.parse("2026-12-12T10:00:00Z")!
            let jsonl = """
            {"created_at":"2026-12-12T08:00:00Z","model":"gemini-4-carbon-high","input_tokens":1000,"cache_read_tokens":9000,"output_tokens":200,"tool_calls":[{"name":"edit_file","args":{"secret":"never-read"}}]}
            {"created_at":"2026-12-12T09:30:00Z","model":"gemini-4-carbon-high","input_tokens":1000,"cache_read_tokens":19000,"output_tokens":300,"tool_calls":[{"name":"read_file"},{"name":"edit_file"},{"name":"run_command"}]}
            {"created_at":"2026-12-12T09:50:00Z","model":"gemini-4-carbon-high","input_tokens":2000,"cache_read_tokens":28000,"output_tokens":400,"tool_calls":[{"name":"manage_task"}]}
            """
            try (jsonl + "\n").write(to: logsDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

            let idx = TranscriptIndex(sources: [TranscriptSource(brainDirectory: brainDir)])
            let (scannedRecords, _) = idx.refresh()
            check(scannedRecords.count == 3, "TranscriptIndex must scan all 3 turns")
            let toolSnap = idx.toolActivitySnapshot(now: now)
            let rootTool = toolSnap["root-tw"]
            check(rootTool?.latestToolName == "manage_task", "Latest tool name must be manage_task")
            check(rootTool?.recent1hEditCount == 1 && rootTool?.recent1hCommandCount == 1 && rootTool?.recent1hReadCount == 1,
                  "1h tool counts must exclude 2h-old edit_file and count only recent edit/command/read")

            // 4. UsageAggregator model source attribution & session activity with drift detection
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            let agg = UsageAggregator(pricing: .default, calendar: calendar)
            let records: [TranscriptRecord] = [
                // root-tw uses Carbon High; its teamwork children use Hydrogen High (drift!)
                TranscriptRecord(timestamp: now.addingTimeInterval(-600), model: "gemini-4-carbon-high", inputTokens: 100_000, cacheReadTokens: 900_000, outputTokens: 10_000, conversationId: "root-tw"),
                TranscriptRecord(timestamp: now.addingTimeInterval(-500), model: "gemini-4-hydrogen-tiered-high", inputTokens: 900_000, cacheReadTokens: 9_000_000, outputTokens: 100_000, conversationId: "tw-impl"),
                TranscriptRecord(timestamp: now.addingTimeInterval(-400), model: "gemini-4-hydrogen-tiered-high", inputTokens: 100_000, cacheReadTokens: 0, outputTokens: 0, conversationId: "sw-browser"),
                // root-sw and its swarm worker both use Neon XHigh (no drift)
                TranscriptRecord(timestamp: now.addingTimeInterval(-300), model: "gemini-4-neon-xhigh", inputTokens: 200_000, cacheReadTokens: 0, outputTokens: 0, conversationId: "root-sw"),
                TranscriptRecord(timestamp: now.addingTimeInterval(-200), model: "gemini-4-neon-xhigh", inputTokens: 400_000, cacheReadTokens: 0, outputTokens: 0, conversationId: "sw-worker"),
            ]
            let report = agg.aggregate(records: records, conversationCount: 5, now: now, topology: topo)
            let hyd = report.todayByModel.first { $0.model == "gemini-4-hydrogen-tiered-high" }
            check(hyd?.hasNonSoloSources == true, "Hydrogen model must flag non-solo sources")
            check(hyd?.sourceBreakdown.first?.mode == .teamwork && (hyd?.sourceBreakdown.first?.share ?? 0) > 0.90,
                  "Hydrogen top source must be teamwork (>90%)")
            check(hyd?.sourceBreakdown.count == 2 && hyd?.sourceBreakdown.last?.mode == .subagent,
                  "Hydrogen second source must be subagent")

            let carbon = report.todayByModel.first { $0.model == "gemini-4-carbon-high" }
            check(carbon?.hasNonSoloSources == false && carbon?.sourceBreakdown.first?.mode == .solo,
                  "Pure solo model must have hasNonSoloSources == false")

            let activities = agg.buildSessionActivities(
                records: records,
                topology: topo,
                toolActivityByConversation: toolSnap,
                now: now
            )
            let twAct = activities["root-tw"]
            check(twAct?.latestToolName == "manage_task" && twAct?.latestContextTokens == 1_000_000,
                  "Session activity must include latestToolName and latestContextTokens")
            check(twAct?.childSummary?.mode == .teamwork && twAct?.childSummary?.hasModelDrift == true,
                  "Carbon root with Hydrogen teamwork child must flag hasModelDrift == true")

            let swAct = activities["root-sw"]
            check(swAct?.childSummary?.mode == .swarm && swAct?.childSummary?.hasModelDrift == false,
                  "Neon root with Neon swarm worker must have hasModelDrift == false")
        }

        runCase("Routing Anomaly T1: shared parity fixtures, wire thinkingState, and ledger-surviving evidence overlay") {
            struct RoutingFixtures: Decodable {
                struct IdentityCase: Decodable {
                    let input: String
                    let family: String
                    let effort: String
                    let isOrchestratorWrapper: Bool
                    let isReasoningModel: Bool
                    let tierGroup: String?
                }
                struct TierCompareCase: Decodable {
                    let from: String
                    let to: String
                    let expected: Int
                }
                struct FieldMismatchCase: Decodable {
                    let name: String
                    let nominalModel: String
                    let matchConfidence: String
                    let chatModelEnum: Int?
                    let usageModelEnum: Int?
                    let executionModelEnum: Int?
                    let rawModelId: String?
                    let displayModelName: String?
                    let expectConflict: Bool
                }
                let version: Int
                let identityCases: [IdentityCase]
                let tierCompareCases: [TierCompareCase]
                let fieldMismatchCases: [FieldMismatchCase]
            }

            let fileBased = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("shared/routing-anomaly-fixtures.json", isDirectory: false)
            let fixtureURL = FileManager.default.fileExists(atPath: fileBased.path)
                ? fileBased
                : URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                    .appendingPathComponent("shared/routing-anomaly-fixtures.json", isDirectory: false)
            let data = try Data(contentsOf: fixtureURL)
            let fixtures = try JSONDecoder().decode(RoutingFixtures.self, from: data)
            check(fixtures.version == 1 && !fixtures.identityCases.isEmpty, "Loaded shared routing-anomaly-fixtures.json")

            for c in fixtures.identityCases {
                let id = RoutingAnomalyDetector.parseStrictModelIdentity(c.input)
                check(id.family == c.family, "Swift identity family mismatch for \(c.input): got \(id.family)")
                check(id.effort.rawValue == c.effort, "Swift identity effort mismatch for \(c.input): got \(id.effort.rawValue)")
                check(id.isOrchestratorWrapper == c.isOrchestratorWrapper, "Swift orch mismatch for \(c.input)")
                check(id.isReasoningModel == c.isReasoningModel, "Swift reasoning mismatch for \(c.input)")
                check(id.tierGroup == c.tierGroup, "Swift tierGroup mismatch for \(c.input)")
            }

            for c in fixtures.tierCompareCases {
                let got = RoutingAnomalyDetector.compareModelTier(
                    from: RoutingAnomalyDetector.parseStrictModelIdentity(c.from),
                    to: RoutingAnomalyDetector.parseStrictModelIdentity(c.to)
                )
                check(got == c.expected, "Swift tierCompare \(c.from) vs \(c.to): got \(got), expected \(c.expected)")
            }

            for c in fixtures.fieldMismatchCases {
                let conf = TelemetryMatchConfidence(rawValue: c.matchConfidence) ?? .unmatched
                let ev = TurnTelemetryEvidence(
                    matchConfidence: conf,
                    nominalModel: c.nominalModel,
                    thinkingState: .positive,
                    chatModelEnum: c.chatModelEnum,
                    usageModelEnum: c.usageModelEnum,
                    executionModelEnum: c.executionModelEnum,
                    rawModelId: c.rawModelId,
                    displayModelName: c.displayModelName
                )
                let match = RoutingAnomalyDetector.detectFieldMismatch(evidence: ev)
                check((match != nil) == c.expectConflict, "Swift fieldMismatch failed: \(c.name)")
            }

            // Strict privacy guard rejects prose sentence containing model name
            let ts = ISO8601DateParser.parse("2026-12-13T08:00:00Z")!
            check(!ConversationTelemetryReader.isTrustedModelNameCandidate("Please use Gemini 4 Neon today", at: ts),
                  "Prose sentence containing model name must be rejected")
            check(ConversationTelemetryReader.isTrustedModelNameCandidate("Gemini 4 Neon (XHigh)", at: ts),
                  "Valid canonical model name must be accepted")

            // Local protobuf helper for wire thinkingState & synthetic DB test
            func encVarint(_ val: Int) -> Data {
                var v = UInt64(bitPattern: Int64(val))
                var out = Data()
                while true {
                    let b = UInt8(v & 0x7F)
                    v >>= 7
                    if v != 0 { out.append(b | 0x80) } else { out.append(b); break }
                }
                return out
            }
            func pbV(_ field: Int, _ val: Int) -> Data { encVarint((field << 3) | 0) + encVarint(val) }
            func pbB(_ field: Int, _ payload: Data) -> Data { encVarint((field << 3) | 2) + encVarint(payload.count) + payload }
            func synthBlob(
                chatEnum: Int? = nil,
                usageEnum: Int? = nil,
                rawId: String? = nil,
                dispName: String? = nil,
                input: Int,
                cache: Int,
                output: Int,
                thinking: Int? = nil,
                reply: Int? = nil
            ) -> Data {
                var u = Data()
                if let usageEnum { u += pbV(1, usageEnum) }
                if input > 0 { u += pbV(2, input) }
                if output > 0 { u += pbV(3, output) }
                if cache > 0 { u += pbV(5, cache) }
                if let thinking { u += pbV(9, thinking) }
                if let reply { u += pbV(10, reply) }
                var c = Data()
                if let chatEnum { c += pbV(3, chatEnum) }
                c += pbB(4, u)
                if let rawId { c += pbB(19, Data(rawId.utf8)) }
                if let dispName { c += pbB(21, Data(dispName.utf8)) }
                return pbB(1, c)
            }

            let posRow = ConversationTelemetryReader.decodeGenerationRow(
                synthBlob(chatEnum: 1535, usageEnum: 1535, input: 1000, cache: 5000, output: 300, thinking: 120, reply: 180),
                idx: 0
            )
            check(posRow?.thinkingState == .positive && posRow?.thinkingTokens == 120 && posRow?.usageModelEnum == 1535 && posRow?.idx == 0,
                  "Swift positive thinkingState decode")
            let zeroF9 = ConversationTelemetryReader.decodeGenerationRow(
                synthBlob(chatEnum: 1535, usageEnum: 1535, input: 1000, cache: 5000, output: 300, thinking: 0, reply: 300),
                idx: 1
            )
            check(zeroF9?.thinkingState == .explicitZero && zeroF9?.thinkingTokens == nil, "Swift explicitZero via f9=0")
            let zeroOmit = ConversationTelemetryReader.decodeGenerationRow(
                synthBlob(chatEnum: 1535, usageEnum: 1535, input: 1000, cache: 5000, output: 300, reply: 300),
                idx: 2
            )
            check(zeroOmit?.thinkingState == .explicitZero, "Swift explicitZero via proto3 omit + f10==f3")
            let unknownRow = ConversationTelemetryReader.decodeGenerationRow(
                synthBlob(chatEnum: 1535, usageEnum: 1535, input: 1000, cache: 5000, output: 300),
                idx: 3
            )
            check(unknownRow?.thinkingState == .unknown, "Swift unknown thinkingState when f9/f10 absent")

            // End-to-end TranscriptIndex + UsageLedger v1 overlay + DB-only update + DB removal
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-swift-t1-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let brainDir = tmp.appendingPathComponent("brain", isDirectory: true)
            let convDir = tmp.appendingPathComponent("conversations", isDirectory: true)
            let ledgerURL = tmp.appendingPathComponent("ledger.json")
            let cid = "conv-swift-t1"
            let logsDir = brainDir.appendingPathComponent("\(cid)/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: convDir, withIntermediateDirectories: true)
            let line = "{\"created_at\":\"2026-12-13T08:00:00.000Z\",\"model\":\"gemini-4-neon-xhigh\",\"input_tokens\":4000,\"cache_read_tokens\":40000,\"output_tokens\":500}\n"
            try line.write(to: logsDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

            func writeDB(_ blobs: [Data]) {
                let dbPath = convDir.appendingPathComponent("\(cid).db").path
                var db: OpaquePointer?
                sqlite3_open(dbPath, &db)
                sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER); DELETE FROM gen_metadata;", nil, nil, nil)
                var stmt: OpaquePointer?
                sqlite3_prepare_v2(db, "INSERT INTO gen_metadata (idx, data, size) VALUES (?, ?, ?);", -1, &stmt, nil)
                for (i, blob) in blobs.enumerated() {
                    sqlite3_reset(stmt)
                    sqlite3_bind_int64(stmt, 1, Int64(i))
                    blob.withUnsafeBytes { raw in
                        _ = sqlite3_bind_blob(stmt, 2, raw.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    }
                    sqlite3_bind_int64(stmt, 3, Int64(blob.count))
                    sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
                sqlite3_close(db)
            }

            writeDB([synthBlob(chatEnum: 1535, usageEnum: 1535, rawId: "gemini-4-neon", dispName: "Gemini 4 Neon (XHigh)", input: 4000, cache: 40000, output: 500, thinking: 250, reply: 250)])
            let index = TranscriptIndex(
                sources: [TranscriptSource(brainDirectory: brainDir, conversationsDirectory: convDir)],
                ledgerURL: ledgerURL
            )
            let (recs1, _) = index.refresh()
            check(recs1.count == 1, "Swift T1 scan1 returned 1 record")
            let key = TurnEvidenceKey(record: recs1[0])
            let snap1 = index.telemetryEvidenceSnapshot()
            let ev1 = snap1.byConversationId[cid]?[key]
            check(ev1 != nil && ev1?.matchConfidence == .exactUnique && RoutingAnomalyDetector.detectFieldMismatch(evidence: ev1!) == nil,
                  "Swift T1 evidence survives UsageLedger v1 rebuild cleanly")

            // Verify persisted UsageLedger JSON strictly keeps v1 fields only
            let ledgerJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: ledgerURL)) as? [String: Any]
            let convArr = (ledgerJSON?["conversations"] as? [String: [[String: Any]]])?[cid]
            let entryKeys = Set(convArr?.first?.keys.map { $0 } ?? [])
            check(entryKeys.isSubset(of: ["t", "m", "i", "c", "o", "k", "f", "s"]),
                  "Swift UsageLedger v1 JSON must not persist extra evidence fields")

            // DB-only update introducing chatEnum 1535 vs usageEnum 1533 mismatch
            writeDB([synthBlob(chatEnum: 1535, usageEnum: 1533, rawId: "gemini-4-neon", dispName: "Gemini 4 Neon (XHigh)", input: 4000, cache: 40000, output: 500, thinking: 250, reply: 250)])
            let future = Date().addingTimeInterval(2.0)
            try fm.setAttributes([.modificationDate: future], ofItemAtPath: convDir.appendingPathComponent("\(cid).db").path)
            _ = index.refresh()
            let snap2 = index.telemetryEvidenceSnapshot()
            check(snap2.revision > snap1.revision, "Swift DB-only update must bump evidenceRevision")
            let ev2 = snap2.byConversationId[cid]?[key]
            let conflict = ev2.flatMap { RoutingAnomalyDetector.detectFieldMismatch(evidence: $0) }
            check(conflict?.leftSource == "chatEnum" && conflict?.rightSource == "usageEnum",
                  "Swift DB-only mismatch detected after ledger rebuild")

            // DB deletion clears evidence
            try fm.removeItem(at: convDir.appendingPathComponent("\(cid).db"))
            _ = index.refresh()
            let snap3 = index.telemetryEvidenceSnapshot()
            check(snap3.revision > snap2.revision && snap3.byConversationId[cid] == nil,
                  "Swift DB removal must clear evidence and bump revision")
        }

        runCase("Routing Anomaly T2: shared 14 sessionCases parity, negative boundaries, and UsageAggregator wiring") {
            struct SessionFixtures: Decodable {
                struct TurnInput: Decodable {
                    let offsetSec: Double
                    let model: String
                    let input: Int
                    let cache: Int
                    let output: Int
                    let thinking: Int?
                    let ttftMs: Int?
                    let streamingMs: Int?
                    let thinkingState: String?
                    let matchConfidence: String?
                    let precededByUserInput: Bool?
                    let hasEnterPlanMode: Bool?
                    let hasExitPlanMode: Bool?
                    let precededByEnterPlanMode: Bool?
                    let precededByExitPlanMode: Bool?
                }
                struct SessionCase: Decodable {
                    let name: String
                    let baselineCount: Int
                    let baselineInFuture: Bool?
                    let turns: [TurnInput]
                    let expectStatus: String
                    let expectKinds: [String]
                    let expectHardCount: Int
                    let expectSuspectedCount: Int
                    let expectSwitchCount: Int
                    let expectWithCacheCliff: Bool?
                    let expectAnchorOffsetSec: Double?
                }
                let sessionCases: [SessionCase]
            }

            let fileBased = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("shared/routing-anomaly-fixtures.json", isDirectory: false)
            let fixtureURL = FileManager.default.fileExists(atPath: fileBased.path)
                ? fileBased
                : URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                    .appendingPathComponent("shared/routing-anomaly-fixtures.json", isDirectory: false)
            let fixtures = try JSONDecoder().decode(SessionFixtures.self, from: Data(contentsOf: fixtureURL))
            check(fixtures.sessionCases.count >= 14, "Loaded all 14 T2 sessionCases from shared fixtures")

            let baseDate = ISO8601DateParser.parse("2026-12-13T10:00:00.000Z")!
            let baseMs = Int64((baseDate.timeIntervalSince1970 * 1000.0).rounded())
            let nowMs = baseMs + 3600 * 1000

            for c in fixtures.sessionCases {
                var allRecords: [TranscriptRecord] = []
                var allEv: [String: [TurnEvidenceKey: TurnTelemetryEvidence]] = [:]

                if c.baselineCount > 0 {
                    var baseEv: [TurnEvidenceKey: TurnTelemetryEvidence] = [:]
                    let inFuture = c.baselineInFuture ?? false
                    for i in 0..<c.baselineCount {
                        let offsetSec: Double = inFuture
                            ? Double((i + 1) * 60 + 300)
                            : -Double((c.baselineCount - i + 5) * 60)
                        let rec = TranscriptRecord(
                            timestamp: baseDate.addingTimeInterval(offsetSec),
                            model: "gemini-4-neon-xhigh",
                            inputTokens: 2000,
                            cacheReadTokens: 45000,
                            outputTokens: 300,
                            conversationId: "baseline-conv",
                            thinkingTokens: 150,
                            ttftMs: 5000,
                            streamingMs: 1500
                        )
                        allRecords.append(rec)
                        baseEv[TurnEvidenceKey(record: rec)] = TurnTelemetryEvidence(
                            matchConfidence: .exactUnique,
                            nominalModel: rec.model,
                            thinkingState: .positive
                        )
                    }
                    allEv["baseline-conv"] = baseEv
                }

                var sessionRecs: [TranscriptRecord] = []
                var sessionEv: [TurnEvidenceKey: TurnTelemetryEvidence] = [:]
                var sessionSignals: [TurnEvidenceKey: TurnSwitchSignal] = [:]
                for t in c.turns {
                    let rec = TranscriptRecord(
                        timestamp: baseDate.addingTimeInterval(t.offsetSec),
                        model: t.model,
                        inputTokens: t.input,
                        cacheReadTokens: t.cache,
                        outputTokens: t.output,
                        conversationId: "target-conv",
                        thinkingTokens: t.thinking,
                        ttftMs: t.ttftMs,
                        streamingMs: t.streamingMs
                    )
                    sessionRecs.append(rec)
                    allRecords.append(rec)
                    let evKey = TurnEvidenceKey(record: rec)
                    sessionEv[evKey] = TurnTelemetryEvidence(
                        matchConfidence: TelemetryMatchConfidence(rawValue: t.matchConfidence ?? "exact_unique") ?? .exactUnique,
                        nominalModel: rec.model,
                        thinkingState: ThinkingAccountingState(rawValue: t.thinkingState ?? "unknown") ?? .unknown
                    )
                    let preceded = t.precededByUserInput ?? false
                    let enterPlan = t.hasEnterPlanMode ?? false
                    let exitPlan = t.hasExitPlanMode ?? false
                    let precededEnter = t.precededByEnterPlanMode ?? false
                    let precededExit = t.precededByExitPlanMode ?? false
                    if preceded || enterPlan || exitPlan || precededEnter || precededExit {
                        sessionSignals[evKey] = TurnSwitchSignal(
                            precededByUserInput: preceded,
                            hasEnterPlanMode: enterPlan,
                            hasExitPlanMode: exitPlan,
                            precededByEnterPlanMode: precededEnter,
                            precededByExitPlanMode: precededExit
                        )
                    }
                }
                allEv["target-conv"] = sessionEv

                let queryNowMs = (c.baselineInFuture ?? false) ? (nowMs + 10 * 3600 * 1000) : nowMs
                let baselineIndex = RoutingAnomalyDetector.buildModelBaselineIndex(
                    allRecords: allRecords,
                    nowMs: queryNowMs,
                    evidenceByConversationId: allEv
                )
                let analysis = RoutingAnomalyDetector.analyzeSessionRouting(
                    conversationId: "target-conv",
                    records: sessionRecs,
                    evidenceByKey: sessionEv,
                    switchSignalsByKey: sessionSignals.isEmpty ? nil : sessionSignals,
                    baselineIndex: baselineIndex,
                    evidenceRevision: 1
                )

                check(analysis.health.status.rawValue == c.expectStatus,
                      "Swift T2 status mismatch [\(c.name)]: got \(analysis.health.status.rawValue), expected \(c.expectStatus)")
                check(analysis.health.hardCount == c.expectHardCount,
                      "Swift T2 hardCount mismatch [\(c.name)]: got \(analysis.health.hardCount), expected \(c.expectHardCount)")
                check(analysis.health.suspectedCount == c.expectSuspectedCount,
                      "Swift T2 suspectedCount mismatch [\(c.name)]: got \(analysis.health.suspectedCount), expected \(c.expectSuspectedCount)")
                check(analysis.health.switchCount == c.expectSwitchCount,
                      "Swift T2 switchCount mismatch [\(c.name)]: got \(analysis.health.switchCount), expected \(c.expectSwitchCount)")
                let gotKinds = analysis.events.map(\.kind.rawValue)
                check(gotKinds == c.expectKinds,
                      "Swift T2 kinds mismatch [\(c.name)]: got \(gotKinds), expected \(c.expectKinds)")
                if let expectCliff = c.expectWithCacheCliff {
                    check((analysis.events.first?.withCacheCliff ?? false) == expectCliff,
                          "Swift T2 withCacheCliff mismatch [\(c.name)]")
                }
                if let expectAnchorOffset = c.expectAnchorOffsetSec {
                    let expectedMs = baseMs + Int64((expectAnchorOffset * 1000.0).rounded())
                    check(analysis.events.first?.anchorTimestampMs == expectedMs,
                          "Swift T2 anchorTimestampMs mismatch [\(c.name)]: got \(String(describing: analysis.events.first?.anchorTimestampMs)), expected \(expectedMs)")
                }
            }

            // >500 recent samples from the current conversation must NOT evict external baseline samples
            var selfHeavyRecords: [TranscriptRecord] = []
            var selfHeavyEv: [String: [TurnEvidenceKey: TurnTelemetryEvidence]] = [:]
            var extEv: [TurnEvidenceKey: TurnTelemetryEvidence] = [:]
            for i in 0..<25 {
                let rec = TranscriptRecord(
                    timestamp: baseDate.addingTimeInterval(-Double((700 - i) * 60)),
                    model: "gemini-4-neon-xhigh",
                    inputTokens: 2000,
                    cacheReadTokens: 45000,
                    outputTokens: 300,
                    conversationId: "ext-base",
                    thinkingTokens: 150,
                    ttftMs: 5000,
                    streamingMs: 1500
                )
                selfHeavyRecords.append(rec)
                extEv[TurnEvidenceKey(record: rec)] = TurnTelemetryEvidence(
                    matchConfidence: .exactUnique,
                    nominalModel: rec.model,
                    thinkingState: .positive
                )
            }
            selfHeavyEv["ext-base"] = extEv

            var longSelfTurns: [TranscriptRecord] = []
            var longSelfEv: [TurnEvidenceKey: TurnTelemetryEvidence] = [:]
            for i in 0..<550 {
                let rec = TranscriptRecord(
                    timestamp: baseDate.addingTimeInterval(-Double((560 - i) * 30)),
                    model: "gemini-4-neon-xhigh",
                    inputTokens: 2000,
                    cacheReadTokens: 50000,
                    outputTokens: 300,
                    conversationId: "long-self",
                    thinkingTokens: 150,
                    ttftMs: 5000,
                    streamingMs: 1500
                )
                longSelfTurns.append(rec)
                selfHeavyRecords.append(rec)
                longSelfEv[TurnEvidenceKey(record: rec)] = TurnTelemetryEvidence(
                    matchConfidence: .exactUnique,
                    nominalModel: rec.model,
                    thinkingState: .positive
                )
            }
            for i in 0..<3 {
                let rec = TranscriptRecord(
                    timestamp: baseDate.addingTimeInterval(Double(i * 30)),
                    model: "gemini-4-neon-xhigh",
                    inputTokens: 2000,
                    cacheReadTokens: 50000,
                    outputTokens: 360,
                    conversationId: "long-self",
                    thinkingTokens: 24,
                    ttftMs: 1500,
                    streamingMs: 1000
                )
                longSelfTurns.append(rec)
                selfHeavyRecords.append(rec)
                longSelfEv[TurnEvidenceKey(record: rec)] = TurnTelemetryEvidence(
                    matchConfidence: .exactUnique,
                    nominalModel: rec.model,
                    thinkingState: .positive
                )
            }
            selfHeavyEv["long-self"] = longSelfEv

            let selfHeavyBaseline = RoutingAnomalyDetector.buildModelBaselineIndex(
                allRecords: selfHeavyRecords,
                nowMs: baseMs + 120_000,
                evidenceByConversationId: selfHeavyEv
            )
            let selfHeavyAnalysis = RoutingAnomalyDetector.analyzeSessionRouting(
                conversationId: "long-self",
                records: longSelfTurns,
                evidenceByKey: longSelfEv,
                baselineIndex: selfHeavyBaseline
            )
            check(selfHeavyAnalysis.health.status == .suspected && selfHeavyAnalysis.health.suspectedCount == 1,
                  "Swift baseline cap after eligibility filter preserves drift detection in >500-turn sessions")

            // UsageAggregator wiring: routingSummary + sessionRoutingHealth + hardRoutingAlertCandidates + SessionActivitySnapshot
            let agg = UsageAggregator()
            let r1 = TranscriptRecord(
                timestamp: baseDate,
                model: "gemini-4-neon-xhigh",
                inputTokens: 3000,
                cacheReadTokens: 30000,
                outputTokens: 300,
                conversationId: "agg-conv",
                thinkingTokens: 150
            )
            let r2 = TranscriptRecord(
                timestamp: baseDate.addingTimeInterval(60),
                model: "gemini-4-neon-xhigh",
                inputTokens: 3100,
                cacheReadTokens: 31000,
                outputTokens: 260,
                conversationId: "agg-conv"
            )
            let evMap: [String: [TurnEvidenceKey: TurnTelemetryEvidence]] = [
                "agg-conv": [
                    TurnEvidenceKey(record: r1): TurnTelemetryEvidence(
                        matchConfidence: .exactUnique,
                        nominalModel: r1.model,
                        thinkingState: .positive
                    ),
                    TurnEvidenceKey(record: r2): TurnTelemetryEvidence(
                        matchConfidence: .exactUnique,
                        nominalModel: r2.model,
                        thinkingState: .explicitZero
                    ),
                ],
            ]
            let report = agg.aggregate(
                records: [r1, r2],
                conversationCount: 1,
                now: baseDate.addingTimeInterval(300),
                evidenceByConversationId: evMap,
                evidenceRevision: 7,
                conversationTitles: ["agg-conv": "Routing Probe"]
            )
            check(report.routingSummary?.status == .hard && report.routingSummary?.hardCount == 1,
                  "Swift UsageAggregator populates routingSummary with hardCount == 1")
            check(report.routingSummary?.latestSessionTitle == "Routing Probe",
                  "Swift UsageAggregator propagates conversation title to routingSummary")
            check(report.hardRoutingAlertCandidates.count == 1 && report.hardRoutingAlertCandidates[0].event.kind == .thinkingDropped,
                  "Swift UsageAggregator exposes hardRoutingAlertCandidates for notifications")
            let activities = agg.buildSessionActivities(
                records: [r1, r2],
                topology: [:],
                toolActivityByConversation: [:],
                now: baseDate.addingTimeInterval(300),
                sessionRoutingHealth: report.sessionRoutingHealth
            )
            check(activities["agg-conv"]?.routingHealth?.status == .hard,
                  "Swift buildSessionActivities attaches routingHealth to SessionActivitySnapshot")
        }

        runCase("Routing Anomaly T3: RoutingAlertEvaluator TTL dedup (>120 burst, watermark, 15m window, rewrite stability)") {
            let now = ISO8601DateParser.parse("2026-12-13T12:00:00.000Z")!
            let nowEpoch = now.timeIntervalSince1970
            let nowMs = Int64((nowEpoch * 1000.0).rounded())
            let watermark = nowEpoch - 600 // enabled 10 minutes ago

            func makeCandidate(
                cid: String,
                severity: RoutingEventSeverity,
                kind: RoutingEventKind,
                turnIndex: Int,
                ageSec: Double,
                modelKey: String = "gemini-4-neon:xhigh"
            ) -> RoutingAnomalyDetector.RoutingAlertCandidate {
                let tsMs = nowMs - Int64((ageSec * 1000.0).rounded())
                return RoutingAnomalyDetector.RoutingAlertCandidate(
                    conversationId: cid,
                    title: "Session \(cid)",
                    event: RoutingEvent(
                        severity: severity,
                        kind: kind,
                        turnIndex: turnIndex,
                        affectedTurns: [turnIndex],
                        anchorTimestampMs: tsMs,
                        modelKey: modelKey,
                        summaryZh: "摘要",
                        summaryEn: "Summary"
                    )
                )
            }

            // 1. Fresh hard anomaly fires once; suspected & switch NEVER fire; >15m & pre-watermark suppressed
            let freshHard = makeCandidate(cid: "c1", severity: .hard, kind: .thinkingDropped, turnIndex: 5, ageSec: 60)
            let preWatermarkHard = makeCandidate(cid: "c2", severity: .hard, kind: .thinkingDropped, turnIndex: 2, ageSec: 700)
            let staleHard = makeCandidate(cid: "c3", severity: .hard, kind: .modelFieldMismatch, turnIndex: 1, ageSec: 1200)
            let suspected = makeCandidate(cid: "c4", severity: .suspected, kind: .telemetryDrift, turnIndex: 3, ageSec: 30)
            let switchEv = makeCandidate(cid: "c5", severity: .switch, kind: .modelSwitch, turnIndex: 4, ageSec: 20)

            let r1 = RoutingAlertEvaluator.evaluate(
                candidates: [freshHard, preWatermarkHard, staleHard, suspected, switchEv],
                sentAtByKey: [:],
                enabled: true,
                enabledWatermarkEpoch: watermark,
                now: now
            )
            check(r1.toSend.count == 1 && r1.toSend[0].conversationId == "c1",
                  "Only fresh post-watermark hard anomaly triggers notification")

            // 2. Transcript rewrite shifts turnIndex (5 -> 12) but anchorTimestampMs/modelKey stay same -> deduped!
            let rewrittenHard = makeCandidate(cid: "c1", severity: .hard, kind: .thinkingDropped, turnIndex: 12, ageSec: 60)
            let r2 = RoutingAlertEvaluator.evaluate(
                candidates: [rewrittenHard],
                sentAtByKey: r1.updatedSentAtByKey,
                enabled: true,
                enabledWatermarkEpoch: watermark,
                now: now.addingTimeInterval(5)
            )
            check(r2.toSend.isEmpty, "Transcript rewrite shifting turnIndex must NOT re-fire deduped alert")

            // 3. >120 burst events within 48h must NOT evict earlier keys (no 120-key FIFO eviction)
            var burstMap = r1.updatedSentAtByKey
            for i in 0..<150 {
                let c = makeCandidate(cid: "burst-\(i)", severity: .hard, kind: .modelFieldMismatch, turnIndex: 1, ageSec: Double(10 + (i % 100)))
                let key = RoutingAlertEvaluator.dedupKey(conversationId: c.conversationId, event: c.event)
                burstMap[key] = nowEpoch - 120
            }
            let r3 = RoutingAlertEvaluator.evaluate(
                candidates: [freshHard],
                sentAtByKey: burstMap,
                enabled: true,
                enabledWatermarkEpoch: watermark,
                now: now.addingTimeInterval(10)
            )
            check(r3.toSend.isEmpty && r3.updatedSentAtByKey.count == 151,
                  ">120 burst entries within 48h must NOT evict earlier routing alert keys")

            // 4. Entries older than 48h are pruned cleanly
            var expiredMap = burstMap
            expiredMap["expired-old-key"] = nowEpoch - (49 * 3600)
            let r4 = RoutingAlertEvaluator.evaluate(
                candidates: [],
                sentAtByKey: expiredMap,
                enabled: true,
                enabledWatermarkEpoch: watermark,
                now: now
            )
            check(r4.updatedSentAtByKey["expired-old-key"] == nil && r4.updatedSentAtByKey.count == 151,
                  "Keys older than 48h TTL must be pruned while keeping recent entries")

            // 5. Disabled toggle suppresses all notifications while still pruning expired keys
            let r5 = RoutingAlertEvaluator.evaluate(
                candidates: [freshHard],
                sentAtByKey: ["expired-old-key": nowEpoch - (50 * 3600)],
                enabled: false,
                enabledWatermarkEpoch: watermark,
                now: now
            )
            check(r5.toSend.isEmpty && r5.updatedSentAtByKey.isEmpty,
                  "Disabled routing alerts must suppress notifications and still prune expired keys")

            // 6. Toggle off -> on advances watermark so earlier anomalies do not replay
            let newWatermark = nowEpoch
            let r6 = RoutingAlertEvaluator.evaluate(
                candidates: [freshHard],
                sentAtByKey: [:],
                enabled: true,
                enabledWatermarkEpoch: newWatermark,
                now: now.addingTimeInterval(5)
            )
            check(r6.toSend.isEmpty, "Re-enabling routing alerts advances watermark and suppresses prior anomalies")
        }

        runner.runCase("Routing Anomaly T4: intentional USER_INPUT and Plan Mode switch suppression, incremental cursor, and UsageAggregator") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory
                .appendingPathComponent("selftest-routing-guard-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let cid = "plan-and-manual-switch"
            let logsDir = tmp.appendingPathComponent("\(cid)/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
            let transcriptURL = logsDir.appendingPathComponent("transcript.jsonl")

            // Poll 1: initial turn + trailing USER_INPUT line with newline so pendingUserInput must survive across polls.
            let poll1 = """
            {"created_at":"2026-12-13T10:00:00.000Z","model":"gemini-4-neon-high","input_tokens":3000,"cache_read_tokens":30000,"output_tokens":300}
            {"type":"USER_INPUT","source":"USER_EXPLICIT","created_at":"2026-12-13T10:00:15.000Z"}

            """
            try poll1.write(to: transcriptURL, atomically: true, encoding: .utf8)

            let index = TranscriptIndex(brainDirectory: tmp)
            let now1 = ISO8601DateParser.parse("2026-12-13T10:00:16.000Z")!
            let scan1 = index.refreshDetailed(now: now1)!
            check(scan1.records.count == 1, "Poll 1 parses initial record cleanly before pending USER_INPUT turn")

            // Poll 2: append user-switched turns + Plan Mode enter/exit turns + SYSTEM_MESSAGE approval turn.
            let poll2Append = """
            {"created_at":"2026-12-13T10:00:20.000Z","model":"gemini-4-carbon-high","input_tokens":35000,"cache_read_tokens":0,"output_tokens":280}
            {"type":"USER_INPUT","source":"USER_EXPLICIT","created_at":"2026-12-13T10:00:35.000Z"}
            {"created_at":"2026-12-13T10:00:40.000Z","model":"gemini-4-neon-high","input_tokens":38000,"cache_read_tokens":0,"output_tokens":310}
            {"created_at":"2026-12-13T10:01:00.000Z","model":"gemini-4-neon-high","input_tokens":2000,"cache_read_tokens":37000,"output_tokens":260,"tool_calls":[{"name":"enter_plan_mode"}]}
            {"created_at":"2026-12-13T10:01:20.000Z","model":"gemini-4-carbon-high","input_tokens":40000,"cache_read_tokens":0,"output_tokens":240}
            {"created_at":"2026-12-13T10:01:40.000Z","model":"gemini-4-carbon-high","input_tokens":2100,"cache_read_tokens":39000,"output_tokens":220,"tool_calls":[{"function":{"name":"exit_plan_mode"}}]}
            {"type":"SYSTEM_MESSAGE","source":"SYSTEM","created_at":"2026-12-13T10:01:55.000Z"}
            {"created_at":"2026-12-13T10:02:00.000Z","model":"gemini-4-neon-high","input_tokens":41000,"cache_read_tokens":0,"output_tokens":320}

            """
            let fh = try FileHandle(forWritingTo: transcriptURL)
            try fh.seekToEnd()
            try fh.write(contentsOf: Data(poll2Append.utf8))
            try fh.close()

            let now2 = ISO8601DateParser.parse("2026-12-13T10:02:10.000Z")!
            let scan2 = index.refreshDetailed(now: now2)!
            let signals = index.turnSwitchSignalsSnapshot()
            let evidenceSnapshot = index.telemetryEvidenceSnapshot()
            check(scan2.records.count == 7, "Poll 2 incrementally parses all 7 transcript turns")
            check(signals[cid]?.count == 4, "TurnSwitchSignals captures poll-spanning USER_INPUT, same-poll USER_INPUT, enter_plan_mode, and exit_plan_mode")

            let agg = UsageAggregator()
            let suppressedReport = agg.aggregate(
                records: scan2.records,
                conversationCount: scan2.conversationCount,
                now: now2,
                evidenceByConversationId: evidenceSnapshot.byConversationId,
                switchSignalsByConversationId: signals,
                evidenceRevision: evidenceSnapshot.revision
            )
            check(suppressedReport.routingSummary?.status == .ok && suppressedReport.routingSummary?.hardCount == 0,
                  "Swift UsageAggregator suppresses intentional USER_INPUT and Plan Mode transient dips")
            check(suppressedReport.sessionRoutingHealth[cid]?.switchCount == 4,
                  "Swift suppressed intentional dips are emitted as 4 neutral model_switch events")

            let baselineWithoutSignals = agg.aggregate(
                records: scan2.records,
                conversationCount: scan2.conversationCount,
                now: now2,
                evidenceByConversationId: evidenceSnapshot.byConversationId,
                switchSignalsByConversationId: [:],
                evidenceRevision: evidenceSnapshot.revision
            )
            check(baselineWithoutSignals.routingSummary?.hardCount == 2,
                  "Without switchSignals, those same 2 short dips trigger hard transient_downgrade_dip alerts")

            // Poll 3: append silent mid-tool-loop 1-turn carbon dip -> must still trigger hard alert.
            let poll3Append = """
            {"created_at":"2026-12-13T10:02:20.000Z","model":"gemini-4-carbon-high","input_tokens":42000,"cache_read_tokens":0,"output_tokens":250}
            {"created_at":"2026-12-13T10:02:40.000Z","model":"gemini-4-neon-high","input_tokens":43000,"cache_read_tokens":0,"output_tokens":310}

            """
            let fh3 = try FileHandle(forWritingTo: transcriptURL)
            try fh3.seekToEnd()
            try fh3.write(contentsOf: Data(poll3Append.utf8))
            try fh3.close()

            let now3 = ISO8601DateParser.parse("2026-12-13T10:02:50.000Z")!
            let scan3 = index.refreshDetailed(now: now3)!
            let hardReport = agg.aggregate(
                records: scan3.records,
                conversationCount: scan3.conversationCount,
                now: now3,
                evidenceByConversationId: index.telemetryEvidenceSnapshot().byConversationId,
                switchSignalsByConversationId: index.turnSwitchSignalsSnapshot(),
                evidenceRevision: index.telemetryEvidenceSnapshot().revision
            )
            check(hardReport.routingSummary?.status == .hard && hardReport.routingSummary?.hardCount == 1,
                  "Silent mid-loop 1-turn downgrade still raises hard alert even after earlier intentional switches")

            // Poll 4 (new session): tool-only Plan Mode lines (with & without created_at) spanning incremental refreshes
            let toolOnlyId = "tool-only-plan-mode"
            let toolLogs = tmp.appendingPathComponent("\(toolOnlyId)/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: toolLogs, withIntermediateDirectories: true)
            let toolURL = toolLogs.appendingPathComponent("transcript.jsonl")
            try """
            {"created_at":"2026-12-13T11:00:00.000Z","model":"gemini-4-neon-high","input_tokens":3000,"cache_read_tokens":30000,"output_tokens":300}
            {"type":"TOOL_USE","tool_calls":[{"name":"enter_plan_mode"}]}

            """.write(to: toolURL, atomically: true, encoding: .utf8)
            _ = index.refreshDetailed(now: ISO8601DateParser.parse("2026-12-13T11:00:10.000Z")!)

            let toolHandle1 = try FileHandle(forWritingTo: toolURL)
            try toolHandle1.seekToEnd()
            try toolHandle1.write(contentsOf: Data("""
            {"created_at":"2026-12-13T11:00:20.000Z","model":"gemini-4-carbon-high","input_tokens":35000,"cache_read_tokens":0,"output_tokens":280}
            {"type":"TOOL_USE","created_at":"2026-12-13T11:00:35.000Z","tool_calls":[{"name":"exit_plan_mode"}]}

            """.utf8))
            try toolHandle1.close()
            _ = index.refreshDetailed(now: ISO8601DateParser.parse("2026-12-13T11:00:40.000Z")!)

            let toolHandle2 = try FileHandle(forWritingTo: toolURL)
            try toolHandle2.seekToEnd()
            try toolHandle2.write(contentsOf: Data("""
            {"created_at":"2026-12-13T11:00:50.000Z","model":"gemini-4-neon-high","input_tokens":39000,"cache_read_tokens":0,"output_tokens":320}

            """.utf8))
            try toolHandle2.close()
            let toolNow = ISO8601DateParser.parse("2026-12-13T11:01:00.000Z")!
            let toolScan = index.refreshDetailed(now: toolNow)!
            let toolOnlyRecords = toolScan.records.filter { $0.conversationId == toolOnlyId }
            let toolReport = agg.aggregate(
                records: toolOnlyRecords,
                conversationCount: 1,
                now: toolNow,
                switchSignalsByConversationId: index.turnSwitchSignalsSnapshot()
            )
            check(toolReport.routingSummary?.status == .ok
                    && toolReport.routingSummary?.hardCount == 0
                    && toolReport.sessionRoutingHealth[toolOnlyId]?.switchCount == 2,
                  "Tool-only enter_plan_mode/exit_plan_mode across refreshes suppress false transient dip")

            // Poll 5 (new session): token-bearing CHECKPOINT records preserve pending USER_INPUT across incremental polls
            let ckptId = "checkpoint-user-switch"
            let ckptLogs = tmp.appendingPathComponent("\(ckptId)/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: ckptLogs, withIntermediateDirectories: true)
            let ckptURL = ckptLogs.appendingPathComponent("transcript.jsonl")
            try """
            {"created_at":"2026-12-13T11:10:00.000Z","type":"PLANNER_RESPONSE","source":"MODEL","model":"gemini-4-neon-high","input_tokens":3000,"cache_read_tokens":30000,"output_tokens":300}
            {"type":"USER_INPUT","source":"USER_EXPLICIT","created_at":"2026-12-13T11:10:10.000Z"}

            """.write(to: ckptURL, atomically: true, encoding: .utf8)
            _ = index.refreshDetailed(now: ISO8601DateParser.parse("2026-12-13T11:10:15.000Z")!)

            let ckptHandle = try FileHandle(forWritingTo: ckptURL)
            try ckptHandle.seekToEnd()
            try ckptHandle.write(contentsOf: Data("""
            {"created_at":"2026-12-13T11:10:20.000Z","type":"CHECKPOINT","source":"SYSTEM","input_tokens":500,"cache_read_tokens":4500,"output_tokens":150}
            {"created_at":"2026-12-13T11:10:30.000Z","type":"PLANNER_RESPONSE","source":"MODEL","model":"gemini-4-carbon-high","input_tokens":35000,"cache_read_tokens":0,"output_tokens":280}
            {"type":"USER_INPUT","source":"USER_EXPLICIT","created_at":"2026-12-13T11:10:40.000Z"}
            {"created_at":"2026-12-13T11:10:50.000Z","type":"CHECKPOINT","source":"SYSTEM","input_tokens":400,"cache_read_tokens":5000,"output_tokens":120}
            {"created_at":"2026-12-13T11:11:00.000Z","type":"PLANNER_RESPONSE","source":"MODEL","model":"gemini-4-neon-high","input_tokens":39000,"cache_read_tokens":0,"output_tokens":320}

            """.utf8))
            try ckptHandle.close()
            let ckptNow = ISO8601DateParser.parse("2026-12-13T11:11:10.000Z")!
            let ckptScan = index.refreshDetailed(now: ckptNow)!
            let ckptRecords = ckptScan.records.filter { $0.conversationId == ckptId }
            let ckptReport = agg.aggregate(
                records: ckptRecords,
                conversationCount: 1,
                now: ckptNow,
                switchSignalsByConversationId: index.turnSwitchSignalsSnapshot()
            )
            check(ckptRecords.count == 5
                    && ckptReport.routingSummary?.status == .ok
                    && ckptReport.routingSummary?.hardCount == 0
                    && ckptReport.sessionRoutingHealth[ckptId]?.switchCount == 2,
                  "CHECKPOINT accounting records preserve token counts without consuming pending USER_INPUT switch signal")

            // Poll 6: Round 2 Codex cases — CHECKPOINT naming new model + ordered exit_plan_mode -> enter_plan_mode
            let ckptNamedId = "checkpoint-named-model"
            let ckptNamedLogs = tmp.appendingPathComponent("\(ckptNamedId)/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: ckptNamedLogs, withIntermediateDirectories: true)
            let ckptNamedURL = ckptNamedLogs.appendingPathComponent("transcript.jsonl")
            try """
            {"created_at":"2026-12-13T11:20:00.000Z","type":"PLANNER_RESPONSE","source":"MODEL","model":"gemini-4-neon-high","input_tokens":3000,"cache_read_tokens":30000,"output_tokens":300}
            {"type":"USER_INPUT","source":"USER_EXPLICIT","created_at":"2026-12-13T11:20:10.000Z"}
            {"created_at":"2026-12-13T11:20:20.000Z","type":"CHECKPOINT","source":"SYSTEM","model":"gemini-4-carbon-high","input_tokens":500,"cache_read_tokens":4500,"output_tokens":150}
            {"created_at":"2026-12-13T11:20:30.000Z","type":"PLANNER_RESPONSE","source":"MODEL","model":"gemini-4-carbon-high","input_tokens":35000,"cache_read_tokens":0,"output_tokens":280}
            {"type":"USER_INPUT","source":"USER_EXPLICIT","created_at":"2026-12-13T11:20:40.000Z"}
            {"created_at":"2026-12-13T11:20:50.000Z","type":"CHECKPOINT","source":"SYSTEM","model":"gemini-4-neon-high","input_tokens":400,"cache_read_tokens":5000,"output_tokens":120}
            {"created_at":"2026-12-13T11:21:00.000Z","type":"PLANNER_RESPONSE","source":"MODEL","model":"gemini-4-neon-high","input_tokens":39000,"cache_read_tokens":0,"output_tokens":320}

            """.write(to: ckptNamedURL, atomically: true, encoding: .utf8)

            let orderedPlanId = "ordered-exit-then-enter"
            let orderedPlanLogs = tmp.appendingPathComponent("\(orderedPlanId)/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: orderedPlanLogs, withIntermediateDirectories: true)
            let orderedPlanURL = orderedPlanLogs.appendingPathComponent("transcript.jsonl")
            try """
            {"type":"TOOL_USE","tool_calls":[{"name":"exit_plan_mode"}]}
            {"type":"TOOL_USE","tool_calls":[{"name":"enter_plan_mode"}]}
            {"created_at":"2026-12-13T11:25:00.000Z","model":"gemini-4-neon-high","input_tokens":3000,"cache_read_tokens":30000,"output_tokens":300}
            {"created_at":"2026-12-13T11:25:20.000Z","model":"gemini-4-carbon-high","input_tokens":35000,"cache_read_tokens":0,"output_tokens":280,"tool_calls":[{"name":"exit_plan_mode"}]}
            {"created_at":"2026-12-13T11:25:40.000Z","model":"gemini-4-neon-high","input_tokens":39000,"cache_read_tokens":0,"output_tokens":320}

            """.write(to: orderedPlanURL, atomically: true, encoding: .utf8)

            let orderedCancelledId = "ordered-enter-then-exit"
            let orderedCancelledLogs = tmp.appendingPathComponent("\(orderedCancelledId)/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: orderedCancelledLogs, withIntermediateDirectories: true)
            let orderedCancelledURL = orderedCancelledLogs.appendingPathComponent("transcript.jsonl")
            try """
            {"type":"TOOL_USE","tool_calls":[{"name":"enter_plan_mode"}]}
            {"type":"TOOL_USE","tool_calls":[{"name":"exit_plan_mode"}]}
            {"created_at":"2026-12-13T11:26:00.000Z","model":"gemini-4-neon-high","input_tokens":3000,"cache_read_tokens":30000,"output_tokens":300}
            {"created_at":"2026-12-13T11:26:20.000Z","model":"gemini-4-carbon-high","input_tokens":35000,"cache_read_tokens":0,"output_tokens":280,"tool_calls":[{"name":"exit_plan_mode"}]}
            {"created_at":"2026-12-13T11:26:40.000Z","model":"gemini-4-neon-high","input_tokens":39000,"cache_read_tokens":0,"output_tokens":320}

            """.write(to: orderedCancelledURL, atomically: true, encoding: .utf8)

            let r2Now = ISO8601DateParser.parse("2026-12-13T11:27:00.000Z")!
            let r2Scan = index.refreshDetailed(now: r2Now)!
            let r2Signals = index.turnSwitchSignalsSnapshot()

            let ckptNamedReport = agg.aggregate(
                records: r2Scan.records.filter { $0.conversationId == ckptNamedId },
                conversationCount: 1,
                now: r2Now,
                switchSignalsByConversationId: r2Signals
            )
            check(ckptNamedReport.routingSummary?.status == .ok
                    && ckptNamedReport.routingSummary?.hardCount == 0
                    && ckptNamedReport.sessionRoutingHealth[ckptNamedId]?.switchCount == 2,
                  "CHECKPOINT explicitly naming the new model stays aligned with USER_INPUT run boundaries")

            let orderedPlanReport = agg.aggregate(
                records: r2Scan.records.filter { $0.conversationId == orderedPlanId },
                conversationCount: 1,
                now: r2Now,
                switchSignalsByConversationId: r2Signals
            )
            check(orderedPlanReport.routingSummary?.status == .ok
                    && orderedPlanReport.routingSummary?.hardCount == 0
                    && orderedPlanReport.sessionRoutingHealth[orderedPlanId]?.switchCount == 2,
                  "Tool-only exit_plan_mode followed by enter_plan_mode keeps Plan Mode active into subsequent switch")

            let orderedCancelledReport = agg.aggregate(
                records: r2Scan.records.filter { $0.conversationId == orderedCancelledId },
                conversationCount: 1,
                now: r2Now,
                switchSignalsByConversationId: r2Signals
            )
            check(orderedCancelledReport.routingSummary?.status == .hard
                    && orderedCancelledReport.routingSummary?.hardCount == 1,
                  "Tool-only enter_plan_mode followed by exit_plan_mode clears active state before later switch")

            // Poll 7: Round 3 Codex cases — tool-only exit before final B turn & cancelled response enter before B
            let toolExitBeforeFinalBId = "tool-only-exit-before-final-b"
            let tebLogs = tmp.appendingPathComponent("\(toolExitBeforeFinalBId)/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: tebLogs, withIntermediateDirectories: true)
            try """
            {"created_at":"2026-12-13T11:30:00.000Z","model":"gemini-4-neon-high","input_tokens":3000,"cache_read_tokens":30000,"output_tokens":300,"tool_calls":[{"name":"enter_plan_mode"}]}
            {"created_at":"2026-12-13T11:30:10.000Z","model":"gemini-4-carbon-high","input_tokens":35000,"cache_read_tokens":0,"output_tokens":280}
            {"type":"TOOL_USE","tool_calls":[{"name":"exit_plan_mode"}]}
            {"created_at":"2026-12-13T11:30:20.000Z","model":"gemini-4-carbon-high","input_tokens":2000,"cache_read_tokens":36000,"output_tokens":240}
            {"created_at":"2026-12-13T11:30:30.000Z","model":"gemini-4-neon-high","input_tokens":39000,"cache_read_tokens":0,"output_tokens":320}

            """.write(to: tebLogs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

            let cancelledPrevEnterId = "prev-enter-cancelled-by-tool-exit"
            let cpeLogs = tmp.appendingPathComponent("\(cancelledPrevEnterId)/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: cpeLogs, withIntermediateDirectories: true)
            try """
            {"created_at":"2026-12-13T11:31:00.000Z","model":"gemini-4-neon-high","input_tokens":3000,"cache_read_tokens":30000,"output_tokens":300,"tool_calls":[{"name":"enter_plan_mode"}]}
            {"type":"TOOL_USE","tool_calls":[{"name":"exit_plan_mode"}]}
            {"created_at":"2026-12-13T11:31:10.000Z","model":"gemini-4-carbon-high","input_tokens":35000,"cache_read_tokens":0,"output_tokens":280}
            {"type":"USER_INPUT","source":"USER_EXPLICIT"}
            {"created_at":"2026-12-13T11:31:20.000Z","model":"gemini-4-neon-high","input_tokens":39000,"cache_read_tokens":0,"output_tokens":320}

            """.write(to: cpeLogs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

            let r3Now = ISO8601DateParser.parse("2026-12-13T11:32:00.000Z")!
            let r3Scan = index.refreshDetailed(now: r3Now)!
            let r3Signals = index.turnSwitchSignalsSnapshot()

            let tebReport = agg.aggregate(
                records: r3Scan.records.filter { $0.conversationId == toolExitBeforeFinalBId },
                conversationCount: 1,
                now: r3Now,
                switchSignalsByConversationId: r3Signals
            )
            check(tebReport.routingSummary?.status == .ok
                    && tebReport.routingSummary?.hardCount == 0
                    && tebReport.sessionRoutingHealth[toolExitBeforeFinalBId]?.switchCount == 2,
                  "Tool-only exit_plan_mode preceding final lower-tier turn keeps A -> B -> B -> A neutral")

            let cpeReport = agg.aggregate(
                records: r3Scan.records.filter { $0.conversationId == cancelledPrevEnterId },
                conversationCount: 1,
                now: r3Now,
                switchSignalsByConversationId: r3Signals
            )
            check(cpeReport.routingSummary?.status == .hard
                    && cpeReport.routingSummary?.hardCount == 1,
                  "Tool-only exit_plan_mode cancels previous turn enter_plan_mode even when return is USER_INPUT")
        }

        runner.runCase("Routing Anomaly T5: suspected target model matching, cross-family collapse, contradiction & ambiguity guards") {
            let baseDate = ISO8601DateParser.parse("2026-12-10T00:00:00Z")!
            let eventDate = ISO8601DateParser.parse("2026-12-12T10:00:00Z")!
            func makeRec(
                cid: String,
                date: Date,
                model: String,
                outputTokens: Int,
                thinkingTokens: Int,
                tps: Double,
                ttftMs: Int
            ) -> TranscriptRecord {
                TranscriptRecord(
                    timestamp: date,
                    model: model,
                    inputTokens: 2000,
                    cacheReadTokens: 48_000,
                    outputTokens: outputTokens,
                    conversationId: cid,
                    thinkingTokens: thinkingTokens,
                    ttftMs: ttftMs,
                    streamingMs: Int((Double(outputTokens) / tps * 1000.0).rounded())
                )
            }

            // 1. Cross-family match: Neon XHigh -> Hydrogen (High & XHigh collapse to "Gemini 4 Hydrogen")
            var hist1: [TranscriptRecord] = []
            for i in 0..<25 {
                let jitter = Double((i % 5) - 2)
                let d = baseDate.addingTimeInterval(Double(i) * 60.0)
                hist1.append(makeRec(cid: "hist-neon", date: d, model: "gemini-4-neon-xhigh", outputTokens: 400, thinkingTokens: 200, tps: 180.0 + jitter * 8.0, ttftMs: 6000 + Int(jitter) * 200))
                hist1.append(makeRec(cid: "hist-h-hi", date: d, model: "gemini-4-hydrogen-high", outputTokens: 400, thinkingTokens: 160, tps: 360.0 + jitter * 15.0, ttftMs: 4000 + Int(jitter) * 150))
                hist1.append(makeRec(cid: "hist-h-xh", date: d, model: "gemini-4-hydrogen-xhigh", outputTokens: 400, thinkingTokens: 180, tps: 355.0 + jitter * 15.0, ttftMs: 3900 + Int(jitter) * 150))
            }
            let idx1 = RoutingAnomalyDetector.buildModelBaselineIndex(
                allRecords: hist1,
                nowMs: Int64((eventDate.addingTimeInterval(3600).timeIntervalSince1970 * 1000.0).rounded())
            )

            let hitTurns = (0..<3).map { k in
                makeRec(cid: "target-hit", date: eventDate.addingTimeInterval(Double(k) * 30.0), model: "gemini-4-neon-xhigh", outputTokens: 400, thinkingTokens: 32, tps: 360.0, ttftMs: 4100)
            }
            let hitRes = RoutingAnomalyDetector.analyzeSessionRouting(
                conversationId: "target-hit",
                records: hitTurns,
                baselineIndex: idx1
            )
            check(hitRes.events.count == 1
                    && hitRes.events[0].suspectedTargetModel == "Gemini 4 Hydrogen"
                    && hitRes.events[0].summaryZh.contains("表现接近 Gemini 4 Hydrogen")
                    && hitRes.events[0].summaryEn.contains("behaved like Gemini 4 Hydrogen"),
                  "Cross-family match labels Gemini 4 Hydrogen without false effort precision")

            // 2a. Out-of-envelope speed (sustained >= 1000ms stream) -> silent
            let overshootTurns = (0..<3).map { k in
                makeRec(cid: "target-over", date: eventDate.addingTimeInterval(Double(k) * 30.0), model: "gemini-4-neon-xhigh", outputTokens: 1500, thinkingTokens: 90, tps: 1200.0, ttftMs: 4100)
            }
            let overshootRes = RoutingAnomalyDetector.analyzeSessionRouting(
                conversationId: "target-over",
                records: overshootTurns,
                baselineIndex: idx1
            )
            check(overshootRes.events.count == 1 && overshootRes.events[0].suspectedTargetModel == nil,
                  "Speed far above candidate P90 leaves suspectedTargetModel nil")

            // 2b. Contradictory TTFT -> silent
            let slowTtftTurns = (0..<3).map { k in
                makeRec(cid: "target-slow-ttft", date: eventDate.addingTimeInterval(Double(k) * 30.0), model: "gemini-4-neon-xhigh", outputTokens: 400, thinkingTokens: 32, tps: 360.0, ttftMs: 25_000)
            }
            let slowTtftRes = RoutingAnomalyDetector.analyzeSessionRouting(
                conversationId: "target-slow-ttft",
                records: slowTtftTurns,
                baselineIndex: idx1
            )
            check(slowTtftRes.events.count == 1 && slowTtftRes.events[0].suspectedTargetModel == nil,
                  "Contradictory slow TTFT leaves suspectedTargetModel nil")

            // 3. Future-only lower-tier samples & cross-tier (Claude) must not match
            var histFuture: [TranscriptRecord] = []
            for i in 0..<25 {
                let d = baseDate.addingTimeInterval(Double(i) * 60.0)
                let df = eventDate.addingTimeInterval(3600.0 + Double(i) * 60.0)
                histFuture.append(makeRec(cid: "hist-neon", date: d, model: "gemini-4-neon-xhigh", outputTokens: 400, thinkingTokens: 200, tps: 180.0, ttftMs: 6000))
                histFuture.append(makeRec(cid: "hist-claude", date: d, model: "claude-haiku-4.5", outputTokens: 400, thinkingTokens: 40, tps: 360.0, ttftMs: 4000))
                histFuture.append(makeRec(cid: "hist-h-future", date: df, model: "gemini-4-hydrogen-high", outputTokens: 400, thinkingTokens: 160, tps: 360.0, ttftMs: 4000))
            }
            let idxFuture = RoutingAnomalyDetector.buildModelBaselineIndex(
                allRecords: histFuture,
                nowMs: Int64((eventDate.addingTimeInterval(7200).timeIntervalSince1970 * 1000.0).rounded())
            )
            let futureTurns = (0..<3).map { k in
                makeRec(cid: "target-future", date: eventDate.addingTimeInterval(Double(k) * 30.0), model: "gemini-4-neon-xhigh", outputTokens: 400, thinkingTokens: 32, tps: 360.0, ttftMs: 4100)
            }
            let futureRes = RoutingAnomalyDetector.analyzeSessionRouting(
                conversationId: "target-future",
                records: futureTurns,
                baselineIndex: idxFuture
            )
            check(futureRes.events.count == 1 && futureRes.events[0].suspectedTargetModel == nil,
                  "Future-only lower-tier samples and cross-tier models never match")

            // 4. Ambiguous tie between two distinct lower-tier families -> silent
            var histTie: [TranscriptRecord] = []
            for i in 0..<25 {
                let jitter = Double((i % 5) - 2)
                let d = baseDate.addingTimeInterval(Double(i) * 60.0)
                histTie.append(makeRec(cid: "hist-neon", date: d, model: "gemini-4-neon-xhigh", outputTokens: 400, thinkingTokens: 200, tps: 180.0 + jitter * 8.0, ttftMs: 6000 + Int(jitter) * 200))
                histTie.append(makeRec(cid: "hist-h", date: d, model: "gemini-4-hydrogen-high", outputTokens: 400, thinkingTokens: 60, tps: 360.0 + jitter * 10.0, ttftMs: 4000 + Int(jitter) * 120))
                histTie.append(makeRec(cid: "hist-f", date: d, model: "gemini-3.5-flash", outputTokens: 400, thinkingTokens: 60, tps: 362.0 + jitter * 10.0, ttftMs: 4020 + Int(jitter) * 120))
            }
            let idxTie = RoutingAnomalyDetector.buildModelBaselineIndex(
                allRecords: histTie,
                nowMs: Int64((eventDate.addingTimeInterval(3600).timeIntervalSince1970 * 1000.0).rounded())
            )
            let tieTurns = (0..<3).map { k in
                makeRec(cid: "target-tie", date: eventDate.addingTimeInterval(Double(k) * 30.0), model: "gemini-4-neon-xhigh", outputTokens: 400, thinkingTokens: 32, tps: 360.0, ttftMs: 4100)
            }
            let tieRes = RoutingAnomalyDetector.analyzeSessionRouting(
                conversationId: "target-tie",
                records: tieTurns,
                baselineIndex: idxTie
            )
            check(tieRes.events.count == 1 && tieRes.events[0].suspectedTargetModel == nil,
                  "Ambiguous tie between two lower-tier families leaves suspectedTargetModel nil")

            // 5. Same-family lower effort retains explicit effort label
            var histEffort: [TranscriptRecord] = []
            for i in 0..<25 {
                let jitter = Double((i % 5) - 2)
                let d = baseDate.addingTimeInterval(Double(i) * 60.0)
                histEffort.append(makeRec(cid: "hist-neon-xh", date: d, model: "gemini-4-neon-xhigh", outputTokens: 400, thinkingTokens: 200, tps: 180.0 + jitter * 8.0, ttftMs: 6000 + Int(jitter) * 200))
                histEffort.append(makeRec(cid: "hist-neon-lo", date: d, model: "gemini-4-neon-low", outputTokens: 400, thinkingTokens: 40, tps: 340.0 + jitter * 12.0, ttftMs: 3200 + Int(jitter) * 120))
            }
            let idxEffort = RoutingAnomalyDetector.buildModelBaselineIndex(
                allRecords: histEffort,
                nowMs: Int64((eventDate.addingTimeInterval(3600).timeIntervalSince1970 * 1000.0).rounded())
            )
            let effortTurns = (0..<3).map { k in
                makeRec(cid: "target-effort", date: eventDate.addingTimeInterval(Double(k) * 30.0), model: "gemini-4-neon-xhigh", outputTokens: 400, thinkingTokens: 32, tps: 340.0, ttftMs: 3300)
            }
            let effortRes = RoutingAnomalyDetector.analyzeSessionRouting(
                conversationId: "target-effort",
                records: effortTurns,
                baselineIndex: idxEffort
            )
            check(effortRes.events.count == 1
                    && effortRes.events[0].suspectedTargetModel == "Gemini 4 Neon (Low)"
                    && effortRes.events[0].summaryZh.contains("表现接近 Gemini 4 Neon (Low)"),
                  "Same-family effort downgrade keeps explicit effort label")
        }

        runner.runCase("Routing Anomaly T6: event-key unread 24h summary, late-confirmed drift survival, and unread session projection") {
            let nowMs: Int64 = 1_797_300_000_000
            let tOld: Int64 = nowMs - 26 * 3600 * 1000 // > 24h old
            let t1: Int64 = nowMs - 3600 * 1000 // earlier hard
            let t2: Int64 = nowMs - 1800 * 1000 // later suspected
            let t3: Int64 = nowMs - 2400 * 1000 // unseen late-confirmed event with earlier timestamp than t2

            let oldEv = RoutingEvent(
                severity: .hard, kind: .thinkingDropped, turnIndex: 1, affectedTurns: [1],
                anchorTimestampMs: tOld, modelKey: "gemini-4-neon:xhigh",
                summaryZh: "old", summaryEn: "old"
            )
            let hardEv = RoutingEvent(
                severity: .hard, kind: .modelFieldMismatch, turnIndex: 2, affectedTurns: [2],
                anchorTimestampMs: t1, modelKey: "gemini-4-neon:xhigh",
                summaryZh: "hard", summaryEn: "hard"
            )
            let suspEv = RoutingEvent(
                severity: .suspected, kind: .telemetryDrift, turnIndex: 5, affectedTurns: [5, 6, 7],
                anchorTimestampMs: t2, modelKey: "gemini-4-neon:xhigh",
                summaryZh: "suspected", summaryEn: "suspected"
            )
            let lateConfirmedEv = RoutingEvent(
                severity: .suspected, kind: .telemetryDrift, turnIndex: 9, affectedTurns: [9, 10, 11],
                anchorTimestampMs: t3, modelKey: "gemini-4-neon:xhigh",
                summaryZh: "late-confirmed", summaryEn: "late-confirmed"
            )

            let cands = [
                RoutingAnomalyDetector.RoutingAlertCandidate(conversationId: "s-old", title: "Old", event: oldEv),
                RoutingAnomalyDetector.RoutingAlertCandidate(conversationId: "s-a", title: "Session A", event: hardEv),
                RoutingAnomalyDetector.RoutingAlertCandidate(conversationId: "s-b", title: "Session B", event: suspEv),
            ]

            let initial = RoutingAnomalyDetector.unreadDashboardRoutingSummary(
                candidates: cands,
                readEventKeys: [],
                nowMs: nowMs
            )
            check(initial.summary.status == .hard
                    && initial.summary.hardCount == 1
                    && initial.summary.suspectedCount == 1
                    && initial.summary.affectedSessionCount == 2
                    && initial.summary.latestAnomaly?.anchorTimestampMs == t1
                    && initial.unreadEventKeys.count == 2,
                  "Unread 24h summary excludes >24h events, prioritizes hard latest, and collects exact unread event keys")

            // Clicking header pill acknowledges initial.unreadEventKeys -> completely hidden
            let readSet = Set(initial.unreadEventKeys)
            let afterRead = RoutingAnomalyDetector.unreadDashboardRoutingSummary(
                candidates: cands,
                readEventKeys: readSet,
                nowMs: nowMs
            )
            check(afterRead.summary.status == .ok
                    && afterRead.summary.hardCount == 0
                    && afterRead.summary.suspectedCount == 0
                    && afterRead.unreadEventKeys.isEmpty,
                  "Acknowledging unreadEventKeys clears both earlier hard and later suspected items")

            // Unseen late-confirmed event (even with timestamp t3 < t2!) stays unread because its key is not acknowledged
            let resurfaced = RoutingAnomalyDetector.unreadDashboardRoutingSummary(
                candidates: cands + [
                    RoutingAnomalyDetector.RoutingAlertCandidate(conversationId: "s-c", title: "Session C", event: lateConfirmedEv)
                ],
                readEventKeys: readSet,
                nowMs: nowMs
            )
            check(resurfaced.summary.status == .suspected
                    && resurfaced.summary.hardCount == 0
                    && resurfaced.summary.suspectedCount == 1
                    && resurfaced.summary.latestAnomaly?.anchorTimestampMs == t3,
                  "Unseen late-confirmed event survives prior acknowledgements even with an earlier timestamp")

            // Finding 2 regression: unreadSessionRoutingHealth must NOT resurrect acknowledged hard event when newer suspected is unread
            let hardOnlyKey = RoutingAnomalyDetector.eventKey(conversationId: "s-mix", event: hardEv)
            let projected = RoutingAnomalyDetector.unreadSessionRoutingHealth(
                conversationId: "s-mix",
                events: [hardEv, suspEv],
                readEventKeys: [hardOnlyKey]
            )
            check(projected?.status == .suspected
                    && projected?.hardCount == 0
                    && projected?.suspectedCount == 1
                    && projected?.latestAnomaly?.kind == .telemetryDrift,
                  "Unread session projection downgrades status to .suspected and hides acknowledged hard anomaly")

            let allAck = RoutingAnomalyDetector.unreadSessionRoutingHealth(
                conversationId: "s-mix",
                events: [oldEv, hardEv, suspEv],
                readEventKeys: [
                    hardOnlyKey,
                    RoutingAnomalyDetector.eventKey(conversationId: "s-mix", event: suspEv),
                ],
                cutoffMs: nowMs - RoutingAnomalyDetector.summaryRecentWindowMs
            )
            check(allAck == nil, "Unread session projection excludes >24h anomalies and returns nil once all 24h anomalies are acknowledged")

            // Verify telemetry_drift anchors at the 3rd confirming turn (not the 1st turn) and stays stable when extended to 4 turns
            let baseDate = ISO8601DateParser.parse("2026-12-10T00:00:00Z")!
            let dStart = ISO8601DateParser.parse("2026-12-12T10:00:00Z")!
            var hist: [TranscriptRecord] = []
            for i in 0..<25 {
                hist.append(TranscriptRecord(
                    timestamp: baseDate.addingTimeInterval(Double(i) * 60.0),
                    model: "gemini-4-neon-xhigh",
                    inputTokens: 2000,
                    cacheReadTokens: 48_000,
                    outputTokens: 400,
                    conversationId: "h-anchor",
                    thinkingTokens: 200,
                    ttftMs: 6000,
                    streamingMs: 2222
                ))
            }
            let bIdx = RoutingAnomalyDetector.buildModelBaselineIndex(
                allRecords: hist,
                nowMs: Int64((dStart.addingTimeInterval(3600).timeIntervalSince1970 * 1000.0).rounded())
            )
            let dTurns3 = [0.0, 30.0, 90.0].map { off in
                TranscriptRecord(
                    timestamp: dStart.addingTimeInterval(off),
                    model: "gemini-4-neon-xhigh",
                    inputTokens: 2000,
                    cacheReadTokens: 48_000,
                    outputTokens: 500,
                    conversationId: "s-drift-anchor",
                    thinkingTokens: 35,
                    ttftMs: 2000,
                    streamingMs: 1190
                )
            }
            let r3 = RoutingAnomalyDetector.analyzeSessionRouting(
                conversationId: "s-drift-anchor",
                records: dTurns3,
                baselineIndex: bIdx
            )
            let expectedConfirmMs = Int64((dStart.addingTimeInterval(90.0).timeIntervalSince1970 * 1000.0).rounded())
            check(r3.events.count == 1 && r3.events[0].anchorTimestampMs == expectedConfirmMs,
                  "Swift telemetry_drift anchors at the 3rd confirming turn")
            let dTurns4 = dTurns3 + [
                TranscriptRecord(
                    timestamp: dStart.addingTimeInterval(120.0),
                    model: "gemini-4-neon-xhigh",
                    inputTokens: 2000,
                    cacheReadTokens: 48_000,
                    outputTokens: 500,
                    conversationId: "s-drift-anchor",
                    thinkingTokens: 35,
                    ttftMs: 2000,
                    streamingMs: 1190
                )
            ]
            let r4 = RoutingAnomalyDetector.analyzeSessionRouting(
                conversationId: "s-drift-anchor",
                records: dTurns4,
                baselineIndex: bIdx
            )
            check(r4.events.count == 1 && r4.events[0].anchorTimestampMs == expectedConfirmMs,
                  "Extending a drift run to 4 turns keeps the same confirmation anchor and eventKey")

            // Verify short-stream (< 1000ms) turns are excluded from TPS baseline so burst inflation cannot mask genuine drift
            var pollutedHist: [TranscriptRecord] = []
            for i in 0..<25 {
                let d = baseDate.addingTimeInterval(Double(i) * 120.0)
                pollutedHist.append(TranscriptRecord(
                    timestamp: d,
                    model: "gemini-4-neon-xhigh",
                    inputTokens: 2000,
                    cacheReadTokens: 48_000,
                    outputTokens: 400,
                    conversationId: "h-clean",
                    thinkingTokens: 200,
                    ttftMs: 5000,
                    streamingMs: 2000 // 200 tok/s
                ))
                pollutedHist.append(TranscriptRecord(
                    timestamp: d.addingTimeInterval(30.0),
                    model: "gemini-4-neon-xhigh",
                    inputTokens: 2000,
                    cacheReadTokens: 48_000,
                    outputTokens: 300,
                    conversationId: "h-short-burst",
                    thinkingTokens: 150,
                    ttftMs: 5000,
                    streamingMs: 500 // 600 tok/s short-stream inflation -> must be excluded from TPS baseline
                ))
            }
            let cleanIdx = RoutingAnomalyDetector.buildModelBaselineIndex(
                allRecords: pollutedHist,
                nowMs: Int64((dStart.addingTimeInterval(3600).timeIntervalSince1970 * 1000.0).rounded())
            )
            let queried = cleanIdx.query(
                baselineKey: "gemini-4-neon:xhigh",
                excludingConversationId: "s-tps-only",
                beforeTimestampMs: Int64((dStart.timeIntervalSince1970 * 1000.0).rounded())
            )
            check(queried.tpsCount == 25 && (queried.tpsP75 ?? 0) == 200.0 && queried.thinkCount == 50,
                  "Short-stream (< 1000ms) history turns are excluded from TPS baseline while still contributing thinking baseline")
            let tpsOnlyDriftTurns = [0.0, 30.0, 60.0].map { off in
                TranscriptRecord(
                    timestamp: dStart.addingTimeInterval(off),
                    model: "gemini-4-neon-xhigh",
                    inputTokens: 2000,
                    cacheReadTokens: 48_000,
                    outputTokens: 400,
                    conversationId: "s-tps-only",
                    thinkingTokens: 28,
                    ttftMs: 4900,
                    streamingMs: 1111 // ~360 tok/s > 200 * 1.35 = 270
                )
            }
            let tpsOnlyRes = RoutingAnomalyDetector.analyzeSessionRouting(
                conversationId: "s-tps-only",
                records: tpsOnlyDriftTurns,
                baselineIndex: cleanIdx
            )
            check(tpsOnlyRes.events.count == 1 && tpsOnlyRes.events[0].kind == .telemetryDrift,
                  "Unpolluted TPS baseline detects sustained 360 tok/s drift despite historical short-stream bursts")
        }

        runner.runCase("ExternalSourceStore: lifecycle, symlink ancestor rejection, 0600 perms, futureVersion read-only") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory
                .appendingPathComponent("selftest-ext-sources-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let configURL = tmp.appendingPathComponent("app-support/usage-monitor-sources-v1.json")
            let defaultDesktopRoot = tmp.appendingPathComponent("default-desktop", isDirectory: true)
            let defaultCLIRoot = tmp.appendingPathComponent("default-cli", isDirectory: true)
            try fm.createDirectory(at: defaultDesktopRoot, withIntermediateDirectories: true)
            try fm.createDirectory(at: defaultCLIRoot, withIntermediateDirectories: true)

            let t3Root = tmp.appendingPathComponent("t3/hash1/antigravity-acp", isDirectory: true)
            try fm.createDirectory(at: t3Root.appendingPathComponent("brain", isDirectory: true), withIntermediateDirectories: true)

            let store = ExternalSourceStore(
                fileURL: configURL,
                excludedDefaultRoots: [defaultDesktopRoot, defaultCLIRoot]
            )
            check(store.enabledSources().isEmpty && store.snapshot().sources.isEmpty, "Fresh ExternalSourceStore is empty")

            let fixedNow = ISO8601DateParser.parse("2026-12-13T09:00:00Z")!
            let discovered = store.registerDiscovered(
                rootPath: t3Root.path,
                label: "T3 Code",
                discoveredBy: "t3code",
                now: fixedNow
            )
            check(discovered?.status == .enabled && discovered?.includeInQuotaCalibration == false,
                  "Discovered source is silently enabled and excluded from quota calibration by default")
            check(store.enabledSources().count == 1 && store.enabledSources().first?.label == "T3 Code",
                  "Silently discovered source appears in enabledSources immediately")
            check(store.rename(id: discovered?.id ?? "", label: "T3 Code (Work)", now: fixedNow), "Rename discovered source")

            let attrs = try fm.attributesOfItem(atPath: configURL.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            check((perms & 0o777) == 0o600, "Sources config file must have 0600 permissions")

            let reloaded = ExternalSourceStore(
                fileURL: configURL,
                excludedDefaultRoots: [defaultDesktopRoot, defaultCLIRoot]
            )
            check(reloaded.enabledSources().count == 1 && reloaded.enabledSources().first?.label == "T3 Code (Work)",
                  "Reloaded store preserves silently discovered sources")

            let entryId = discovered?.id ?? ""
            check(reloaded.setQuotaCalibration(id: entryId, included: true, now: fixedNow), "Quota calibration toggles on")
            check(reloaded.enabledSources().first?.includeInQuotaCalibration == true, "Quota calibration flag updates")
            check(reloaded.setEnabled(id: entryId, enabled: false, now: fixedNow) && reloaded.enabledSources().isEmpty,
                  "Disabling source removes it from enabledSources")
            check(reloaded.registerDiscovered(rootPath: t3Root.path, label: "T3 Code", discoveredBy: "t3code", now: fixedNow) == nil,
                  "Re-discovering disabled source must not re-enable it")

            let acpRoot = tmp.appendingPathComponent("custom-acp", isDirectory: true)
            try fm.createDirectory(at: acpRoot.appendingPathComponent("brain", isDirectory: true), withIntermediateDirectories: true)
            let discovered2 = reloaded.registerDiscovered(rootPath: acpRoot.path, label: "Custom ACP", discoveredBy: "agy-process", now: fixedNow)
            check(discovered2 != nil && reloaded.remove(id: discovered2?.id ?? "", now: fixedNow),
                  "Removing discovered source succeeds")
            check(reloaded.registerDiscovered(rootPath: acpRoot.path, label: "Custom ACP", discoveredBy: "agy-process", now: fixedNow) == nil,
                  "Removed path suppressed from future silent discovery")

            let manualRes = reloaded.addOrUpdateManual(rootPath: acpRoot.path, label: "Custom ACP", includeInQuotaCalibration: false, now: fixedNow)
            if case .added(let m) = manualRes {
                check(m.status == .enabled && m.id == discovered2?.id, "Manual add overrides ignored state and preserves deterministic ID")
            } else {
                check(false, "Expected .added from manual add over ignored path")
            }

            if case .rejected = reloaded.addOrUpdateManual(rootPath: defaultCLIRoot.path, label: "CLI", now: fixedNow) {
                check(true, "Rejects default CLI root")
            } else {
                check(false, "Must reject default CLI root")
            }
            if case .rejected = reloaded.addOrUpdateManual(rootPath: "relative/path", label: "Rel", now: fixedNow) {
                check(true, "Rejects relative path")
            } else {
                check(false, "Must reject relative path")
            }

            let realTarget = tmp.appendingPathComponent("real-target", isDirectory: true)
            try fm.createDirectory(at: realTarget.appendingPathComponent("nested-acp", isDirectory: true), withIntermediateDirectories: true)
            let symlinkParent = tmp.appendingPathComponent("sym-parent", isDirectory: true)
            try fm.createSymbolicLink(at: symlinkParent, withDestinationURL: realTarget)
            let nestedUnderSym = symlinkParent.appendingPathComponent("nested-acp", isDirectory: true)
            if case .rejected = reloaded.addOrUpdateManual(rootPath: symlinkParent.path, label: "Sym", now: fixedNow) {
                check(true, "Rejects direct symlink rootPath")
            } else {
                check(false, "Must reject direct symlink rootPath")
            }
            if case .rejected = reloaded.addOrUpdateManual(rootPath: nestedUnderSym.path, label: "NestedSym", now: fixedNow) {
                check(true, "Rejects rootPath with symlinked ancestor")
            } else {
                check(false, "Must reject rootPath with symlinked ancestor")
            }

            let symConfigParent = tmp.appendingPathComponent("sym-config-parent", isDirectory: true)
            try fm.createSymbolicLink(at: symConfigParent, withDestinationURL: realTarget)
            let symConfigURL = symConfigParent.appendingPathComponent("sub/usage-monitor-sources-v1.json")
            let symStore = ExternalSourceStore(fileURL: symConfigURL, excludedDefaultRoots: [])
            if case .rejected = symStore.addOrUpdateManual(rootPath: t3Root.path, label: "ShouldFail", now: fixedNow) {
                check(true, "Refuses persisting config under symlinked parent directory")
            } else {
                check(false, "Must refuse persisting config under symlinked parent directory")
            }
            check(!fm.fileExists(atPath: realTarget.appendingPathComponent("sub/usage-monitor-sources-v1.json").path),
                  "Config file must never be written through symlinked parent")

            let futureURL = tmp.appendingPathComponent("future-sources.json")
            let futurePayload = #"{"version":99,"updatedAt":"2026-12-13T09:00:00Z","sources":[],"ignoredPaths":[]}"#
            try futurePayload.write(to: futureURL, atomically: true, encoding: .utf8)
            let futureStore = ExternalSourceStore(fileURL: futureURL, excludedDefaultRoots: [])
            check(futureStore.snapshot().isReadOnlyFutureVersion, "Future version flagged read-only")
            check(futureStore.registerDiscovered(rootPath: t3Root.path, label: "T3", discoveredBy: "t3code", now: fixedNow) == nil,
                  "Future version store refuses mutations")
            let actualFuture = try String(contentsOf: futureURL, encoding: .utf8)
            check(actualFuture == futurePayload,
                  "Future version file untouched on disk")

            let corruptURL = tmp.appendingPathComponent("corrupt-sources.json")
            try "{not valid".write(to: corruptURL, atomically: true, encoding: .utf8)
            let corruptStore = ExternalSourceStore(fileURL: corruptURL, excludedDefaultRoots: [])
            _ = corruptStore.addOrUpdateManual(rootPath: t3Root.path, label: "T3", now: fixedNow)
            let files = try fm.contentsOfDirectory(atPath: tmp.path)
            check(files.contains { $0.hasPrefix("corrupt-sources.json.corrupt-") && $0.hasSuffix(".bak") },
                  "Corrupt sources config backed up before rebuild")

            // Temporarily unavailable configured source stays preserved across reload & unrelated mutation
            let offlineCfgURL = tmp.appendingPathComponent("offline-sources.json")
            let offlineDirA = tmp.appendingPathComponent("offline-dir-a", isDirectory: true)
            let offlineDirB = tmp.appendingPathComponent("offline-dir-b", isDirectory: true)
            try fm.createDirectory(at: offlineDirA, withIntermediateDirectories: true)
            try fm.createDirectory(at: offlineDirB, withIntermediateDirectories: true)
            let offlineStore1 = ExternalSourceStore(fileURL: offlineCfgURL, excludedDefaultRoots: [])
            _ = offlineStore1.addOrUpdateManual(rootPath: offlineDirA.path, label: "Offline Drive", includeInQuotaCalibration: false, now: fixedNow)
            let resB = offlineStore1.addOrUpdateManual(rootPath: offlineDirB.path, label: "Local B", includeInQuotaCalibration: false, now: fixedNow)
            guard case .added(let entryB) = resB else { fatalError("Expected added B") }

            try fm.removeItem(at: offlineDirA)
            let offlineStore2 = ExternalSourceStore(fileURL: offlineCfgURL, excludedDefaultRoots: [])
            check(offlineStore2.snapshot().sources.contains(where: { $0.label == "Offline Drive" && $0.status == .enabled }),
                  "Temporarily missing configured directory stays preserved on load")
            check(offlineStore2.setEnabled(id: entryB.id, enabled: false, now: fixedNow), "Mutating unrelated source succeeds")

            let offlineStore3 = ExternalSourceStore(fileURL: offlineCfgURL, excludedDefaultRoots: [])
            check(offlineStore3.snapshot().sources.contains(where: { $0.label == "Offline Drive" && $0.status == .enabled }),
                  "Temporarily missing source survives unrelated persist on disk")
            try fm.createDirectory(at: offlineDirA, withIntermediateDirectories: true)
            check(offlineStore3.enabledSources().contains(where: { $0.label == "Offline Drive" }),
                  "Restored directory resumes enabled scan immediately")

            // 11. Legacy `.pending` entry migrates to `.enabled` on disk immediately, and legacy UUID survives remove + manual re-add
            let legacyDir = tmp.appendingPathComponent("legacy-uuid-dir", isDirectory: true)
            try fm.createDirectory(at: legacyDir.appendingPathComponent("brain", isDirectory: true), withIntermediateDirectories: true)
            let legacyCanon = PathSafety.canonicalSystemPrefixPath(legacyDir.path)!
            let legacyFileURL = tmp.appendingPathComponent("legacy-sources.json")
            let legacyRaw = """
            {"version":1,"updatedAt":"2026-12-13T09:00:00Z","sources":[{"id":"legacy-uuid-999","label":"Legacy T3","rootPath":"\(legacyCanon)","status":"pending","origin":"discovered","discoveredBy":"t3code","includeInQuotaCalibration":false,"createdAt":"2026-12-13T09:00:00Z","updatedAt":"2026-12-13T09:00:00Z"}],"ignoredPaths":[]}
            """
            try legacyRaw.write(to: legacyFileURL, atomically: true, encoding: .utf8)
            let legacyStore = ExternalSourceStore(fileURL: legacyFileURL, excludedDefaultRoots: [])
            let loadedLegacy = legacyStore.snapshot(now: fixedNow)
            check(loadedLegacy.sources.first?.status == .enabled, "Legacy pending entry promotes to enabled")
            let rawAfterLoad = try String(contentsOf: legacyFileURL, encoding: .utf8)
            check(!rawAfterLoad.contains("\"pending\"") && rawAfterLoad.contains("\"enabled\""),
                  "Pending->enabled migration must persist immediately to shared config JSON")

            check(legacyStore.remove(id: "legacy-uuid-999", suppressRediscovery: true, now: fixedNow),
                  "Removes legacy UUID source")
            let restoredLegacyRes = legacyStore.addOrUpdateManual(
                rootPath: legacyDir.path,
                label: "Legacy T3",
                includeInQuotaCalibration: false,
                now: fixedNow
            )
            if case .added(let restoredLegacy) = restoredLegacyRes {
                check(restoredLegacy.id == "legacy-uuid-999",
                      "Manually re-adding removed legacy UUID root preserves original ID for archived attribution")
            } else {
                check(false, "Expected .added when re-adding removed legacy UUID root")
            }
        }

        runner.runCase("ExternalSourceDiscovery: agy CLI argument parsing, 4-state preflight, limits, and T3 Code probe") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory
                .appendingPathComponent("selftest-discovery-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let home = tmp.appendingPathComponent("home", isDirectory: true)
            try fm.createDirectory(at: home, withIntermediateDirectories: true)
            let defaultCLI = PathSafety.canonicalSystemPrefixPath(home.appendingPathComponent(".gemini/antigravity-cli").path)!
            let defaultDesktop = PathSafety.canonicalSystemPrefixPath(home.appendingPathComponent(".gemini/antigravity").path)!

            // 1. CLI argument parsing edge cases
            let t3Data = ExternalSourceDiscovery.parseAgyArguments(
                ["/usr/local/bin/agy", "acp", "--gemini-dir", "/Users/alice/.t3/userdata/providers/antigravity/h1", "--app-data-dir=antigravity-acp"],
                homeDirectory: "/Users/alice",
                excludedDefaultRoots: [defaultCLI, defaultDesktop]
            )
            check(t3Data?.rootPath == "/Users/alice/.t3/userdata/providers/antigravity/h1/antigravity-acp" && t3Data?.label == "T3 Code",
                  "Parses T3 Code --gemini-dir and --app-data-dir=...")

            // Relative --gemini-dir resolves against homeDirectory, spaces preserved, last duplicate flag wins, -- stops flags
            let spaceArgs = [
                "agy", "acp",
                "--gemini-dir", "./old-gem",
                "--gemini-dir", "./my space gem",
                "--app-data-dir", "acp sub",
                "--",
                "--gemini-dir", "/should-ignore-after-dashdash",
            ]
            let relParsed = ExternalSourceDiscovery.parseAgyArguments(
                spaceArgs,
                homeDirectory: home.path,
                excludedDefaultRoots: [defaultCLI, defaultDesktop]
            )
            let expectedRel = PathSafety.canonicalSystemPrefixPath(home.appendingPathComponent("my space gem/acp sub").path)
            check(relParsed?.rootPath == expectedRel,
                  "Resolves relative --gemini-dir under homeDirectory, keeps last duplicate, stops at --")

            // Default ~/.gemini/antigravity-cli must be excluded (returns nil)
            let defaultParsed = ExternalSourceDiscovery.parseAgyArguments(
                ["agy", "acp", "--gemini-dir", ".gemini", "--app-data-dir", "antigravity-cli"],
                homeDirectory: home.path,
                excludedDefaultRoots: [defaultCLI, defaultDesktop]
            )
            check(defaultParsed == nil, "Default CLI dir must be excluded")

            // Empty flag value or silent-sync probe must be rejected
            let emptyParsed = ExternalSourceDiscovery.parseAgyArguments(
                ["agy", "acp", "--gemini-dir", ""],
                homeDirectory: home.path,
                excludedDefaultRoots: [defaultCLI, defaultDesktop]
            )
            check(emptyParsed == nil, "Empty --gemini-dir must be rejected without guessing")

            let probeParsed = ExternalSourceDiscovery.parseAgyArguments(
                ["agy", "--settings", "/tmp/agy-silent-sync-123/settings.json"],
                homeDirectory: home.path,
                excludedDefaultRoots: [defaultCLI, defaultDesktop]
            )
            check(probeParsed == nil, "Silent sync probe args must be ignored")

            // 2. 4-state directory preflight
            // 2a. Empty valid T3 Code layout (brain + conversation_summaries.db, 0 transcripts)
            let t3EmptyRoot = home.appendingPathComponent(".t3/userdata/providers/antigravity/hash-empty/antigravity-acp", isDirectory: true)
            try fm.createDirectory(at: t3EmptyRoot.appendingPathComponent("brain", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: t3EmptyRoot.appendingPathComponent("conversations", isDirectory: true), withIntermediateDirectories: true)
            try Data().write(to: t3EmptyRoot.appendingPathComponent("conversation_summaries.db"))

            let emptyInsp = ExternalSourceDiscovery.inspectDirectory(atPath: t3EmptyRoot.path)
            if case .foundEmptyStructure(let candidates, let hitLimit) = emptyInsp {
                check(candidates.count == 1 && candidates[0].transcriptCount == 0 && !hitLimit,
                      "Empty T3 layout must report .foundEmptyStructure")
            } else {
                check(false, "Expected .foundEmptyStructure for empty T3 dir")
            }

            // 2b. Selecting .../brain directly must lift to parent root and report .foundWithData when transcripts exist
            let t3RichRoot = home.appendingPathComponent(".t3/userdata/providers/antigravity/hash-rich/antigravity-acp", isDirectory: true)
            let richLogs = t3RichRoot.appendingPathComponent("brain/conv-1/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: richLogs, withIntermediateDirectories: true)
            try fm.createDirectory(at: t3RichRoot.appendingPathComponent("conversations", isDirectory: true), withIntermediateDirectories: true)
            try "{\"created_at\":\"2026-12-13T09:00:00Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":10,\"output_tokens\":5}\n"
                .write(to: richLogs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

            let liftedInsp = ExternalSourceDiscovery.inspectDirectory(atPath: t3RichRoot.appendingPathComponent("brain").path)
            if case .foundWithData(let candidates, _) = liftedInsp {
                let canonRich = PathSafety.canonicalSystemPrefixPath(t3RichRoot.path)
                check(candidates.count == 1 && candidates[0].rootPath == canonRich && candidates[0].transcriptCount == 1,
                      "Selecting brain subdir lifts to parent root and reports transcriptCount == 1")
            } else {
                check(false, "Expected .foundWithData when selecting brain dir directly")
            }

            // 2c. Random directory (even containing an unrelated folder named `brain`) must report .notDataDirectory
            let fakeDir = tmp.appendingPathComponent("unrelated-project", isDirectory: true)
            try fm.createDirectory(at: fakeDir.appendingPathComponent("brain/notes", isDirectory: true), withIntermediateDirectories: true)
            if case .notDataDirectory = ExternalSourceDiscovery.inspectDirectory(atPath: fakeDir.path) {
                check(true, "Unrelated dir with empty brain folder returns .notDataDirectory")
            } else {
                check(false, "Expected .notDataDirectory for unrelated dir")
            }

            // 2d. Depth / entry limit must report .scanLimitReached instead of .notDataDirectory
            let deepDir = tmp.appendingPathComponent("too-deep", isDirectory: true)
            let level5 = deepDir.appendingPathComponent("l1/l2/l3/l4/l5/antigravity-acp", isDirectory: true)
            try fm.createDirectory(at: level5.appendingPathComponent("brain/c1/.system_generated/logs", isDirectory: true), withIntermediateDirectories: true)
            try "{\"created_at\":\"2026-12-13T09:00:00Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":10,\"output_tokens\":5}\n"
                .write(to: level5.appendingPathComponent("brain/c1/.system_generated/logs/transcript.jsonl"), atomically: true, encoding: .utf8)
            if case .scanLimitReached = ExternalSourceDiscovery.inspectDirectory(atPath: deepDir.path, maxDepth: 4, maxVisitedDirectories: 300) {
                check(true, "Exceeding depth 4 without match returns .scanLimitReached")
            } else {
                check(false, "Expected .scanLimitReached when target is deeper than maxDepth")
            }

            // 2e. Symlinked intermediate directory inside picked root must not be traversed
            let secretHost = tmp.appendingPathComponent("secret-host", isDirectory: true)
            let secretLogs = secretHost.appendingPathComponent("antigravity-acp/brain/c-sec/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: secretLogs, withIntermediateDirectories: true)
            try "{\"created_at\":\"2026-12-13T09:00:00Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":10,\"output_tokens\":5}\n"
                .write(to: secretLogs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
            let safeContainer = tmp.appendingPathComponent("safe-container", isDirectory: true)
            try fm.createDirectory(at: safeContainer, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: safeContainer.appendingPathComponent("linked-child"), withDestinationURL: secretHost)
            if case .notDataDirectory = ExternalSourceDiscovery.inspectDirectory(atPath: safeContainer.path) {
                check(true, "Symlinked child directory skipped during inspection")
            } else {
                check(false, "Symlinked child directory must not be traversed")
            }

            // 3. T3 Code known-tool discovery finds both hash-empty and hash-rich, skipping symlinks
            let discovered = ExternalSourceDiscovery.discoverKnownSources(
                homeDirectory: home.path,
                excludedDefaultPaths: [defaultCLI, defaultDesktop]
            )
            check(discovered.count == 2, "Discovers both empty and data-bearing T3 Code ACP directories")
            check(discovered.allSatisfy { $0.label == "T3 Code" && $0.discoveredBy == "t3code" },
                  "Labels T3 Code discoveries cleanly")
        }

        runner.runCase("TranscriptIndex multi-source: zero pre-confirm ledger writes, empty->populated T3, symlink intermediate skip, calibration isolation, stale gen guard") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory
                .appendingPathComponent("selftest-multisource-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let desktopRoot = tmp.appendingPathComponent("desktop", isDirectory: true)
            let desktopBrain = desktopRoot.appendingPathComponent("brain", isDirectory: true)
            let desktopConvLogs = desktopBrain.appendingPathComponent("desk-1/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: desktopConvLogs, withIntermediateDirectories: true)
            try "{\"created_at\":\"2026-12-13T08:00:00Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":100000,\"cache_read_tokens\":0,\"output_tokens\":1000}\n"
                .write(to: desktopConvLogs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

            let t3Root = tmp.appendingPathComponent("t3/hash/antigravity-acp", isDirectory: true)
            let t3Brain = t3Root.appendingPathComponent("brain", isDirectory: true)
            let t3Convs = t3Root.appendingPathComponent("conversations", isDirectory: true)
            try fm.createDirectory(at: t3Brain, withIntermediateDirectories: true)
            try fm.createDirectory(at: t3Convs, withIntermediateDirectories: true)

            let sourcesConfigURL = tmp.appendingPathComponent("app-support/usage-monitor-sources-v1.json")
            let ledgerURL = tmp.appendingPathComponent("app-support/usage-monitor-ledger-v1.json")
            let sourceStore = ExternalSourceStore(
                fileURL: sourcesConfigURL,
                excludedDefaultRoots: [desktopRoot]
            )

            let defaultSrc = TranscriptSource(
                brainDirectory: desktopBrain,
                conversationsDirectory: nil,
                sourceId: "desktop",
                sourceKind: .desktop,
                displayLabel: nil,
                includeInQuotaCalibration: true
            )

            // 1. Register T3 Code silently as enabled (initially empty, includeInQuotaCalibration = false)
            let discoveredT3 = sourceStore.registerDiscovered(rootPath: t3Root.path, label: "T3 Code", discoveredBy: "t3code")!
            let index = TranscriptIndex(sources: [defaultSrc], ledgerURL: ledgerURL)
            let beforeRes = index.refreshDetailed()!
            check(beforeRes.records.count == 1 && beforeRes.records.first?.conversationId == "desk-1",
                  "Initial scan contains desktop record")
            index.flushLedger()

            let updatedGen = index.updateSources([defaultSrc] + sourceStore.enabledSources().map { $0.toTranscriptSource() })
            check(updatedGen > beforeRes.sourceGeneration, "updateSources increments sourceGeneration")

            let emptyPass = index.refreshDetailed()!
            check(emptyPass.records.count == 1, "Empty silently enabled T3 Code dir yields only existing desktop record initially")

            // Stale generation guard: expectedSourceGeneration mismatch must abort without reading/writing
            let staleAttempt = index.refreshDetailed(expectedSourceGeneration: beforeRes.sourceGeneration)
            check(staleAttempt == nil, "Stale sourceGeneration refresh must return nil")

            // Write T3 conversation later (simulating first prompt in previously empty T3 dir) + symlinked sibling intermediate dir
            let t3Logs = t3Brain.appendingPathComponent("t3-conv-1/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: t3Logs, withIntermediateDirectories: true)
            try "{\"created_at\":\"2026-12-13T09:00:00Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":500000,\"cache_read_tokens\":0,\"output_tokens\":2000}\n"
                .write(to: t3Logs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

            // Intermediate symlink inside brain/<cid>/.system_generated -> must be skipped
            let secretDir = tmp.appendingPathComponent("secret-logs", isDirectory: true)
            try fm.createDirectory(at: secretDir, withIntermediateDirectories: true)
            try "{\"created_at\":\"2026-12-13T09:05:00Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":9999999,\"cache_read_tokens\":0,\"output_tokens\":1}\n"
                .write(to: secretDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
            let symConv = t3Brain.appendingPathComponent("t3-sym", isDirectory: true)
            try fm.createDirectory(at: symConv, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: symConv.appendingPathComponent(".system_generated"), withDestinationURL: tmp)
            // Also symlink logs directly
            let symConv2 = t3Brain.appendingPathComponent("t3-sym2/.system_generated", isDirectory: true)
            try fm.createDirectory(at: symConv2, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: symConv2.appendingPathComponent("logs"), withDestinationURL: secretDir)

            let populatedPass = index.refreshDetailed()!
            check(populatedPass.records.count == 2,
                  "Populated T3 dir picked up automatically while symlinked intermediate dirs skipped")
            check(populatedPass.sourcesByConversationId["t3-conv-1"]?.kind == .external
                  && populatedPass.sourcesByConversationId["t3-conv-1"]?.label == "T3 Code",
                  "Attribution preserves external source kind and T3 Code label")
            check(populatedPass.calibrationEligibleRecords.count == 1
                  && populatedPass.calibrationEligibleRecords.first?.conversationId == "desk-1",
                  "External source with includeInQuotaCalibration=false excluded from calibrationEligibleRecords even for same model")

            // 3. Disable T3 source and delete T3 folder from disk: excluded immediately from stats/calibration, while ledger retains backup so re-enabling restores it
            index.flushLedger()
            check(sourceStore.setEnabled(id: discoveredT3.id, enabled: false), "Disable T3 source")
            try fm.removeItem(at: t3Brain.appendingPathComponent("t3-conv-1"))
            let reloadedIndex = TranscriptIndex(
                sources: [defaultSrc] + sourceStore.enabledSources().map { $0.toTranscriptSource() },
                ledgerURL: ledgerURL
            )
            let afterDisable = reloadedIndex.refreshDetailed()!
            check(afterDisable.records.count == 1 && afterDisable.records.first?.conversationId == "desk-1",
                  "Disabled external source records immediately excluded from totals and session list")
            check(afterDisable.calibrationEligibleRecords.count == 1
                  && afterDisable.calibrationEligibleRecords.first?.conversationId == "desk-1",
                  "Disabled external records excluded from quota calibration")
            check(afterDisable.sourcesByConversationId["t3-conv-1"] == nil,
                  "Disabled external source omitted from active attribution")

            // Re-enabling recovers archived external records from UsageLedger without rescanning deleted disk folder
            check(sourceStore.setEnabled(id: discoveredT3.id, enabled: true), "Re-enable T3 source")
            _ = reloadedIndex.updateSources([defaultSrc] + sourceStore.enabledSources().map { $0.toTranscriptSource() })
            let afterReenable = reloadedIndex.refreshDetailed()!
            check(afterReenable.records.count == 2,
                  "Re-enabling external source restores archived records from UsageLedger")
            check(afterReenable.sourcesByConversationId["t3-conv-1"]?.kind == .external
                  && afterReenable.sourcesByConversationId["t3-conv-1"]?.label == "T3 Code",
                  "Re-enabled external source restores attribution and label")

            // Replacing an active external root with a symlink at runtime must immediately exclude archived records
            try fm.removeItem(at: t3Root)
            try fm.createSymbolicLink(at: t3Root, withDestinationURL: secretDir)
            let afterSymlink = reloadedIndex.refreshDetailed()!
            check(afterSymlink.records.count == 1 && afterSymlink.records.first?.conversationId == "desk-1",
                  "Runtime symlink replacement excludes archived external records immediately without restart")
            check(afterSymlink.sourcesByConversationId["t3-conv-1"] == nil,
                  "Runtime symlink replacement hides attribution for unsafe root")
        }

        runner.runCase("RunningAgentDetector multi-source: per-source process liveness isolation, sourceLabel, and external topology") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory
                .appendingPathComponent("selftest-ext-agents-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let desktopDB = tmp.appendingPathComponent("desktop/conversation_summaries.db")
            let cliDB = tmp.appendingPathComponent("cli/conversation_summaries.db")
            let t3DB = tmp.appendingPathComponent("t3/antigravity-acp/conversation_summaries.db")
            let t3Brain = tmp.appendingPathComponent("t3/antigravity-acp/brain", isDirectory: true)
            try fm.createDirectory(at: desktopDB.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: cliDB.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: t3DB.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: t3Brain, withIntermediateDirectories: true)

            func createSummaryDB(at url: URL, rows: [(id: String, title: String, status: String, depth: Int, parent: String, agent: String, mtime: String)]) throws {
                var db: OpaquePointer?
                guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else { return }
                defer { sqlite3_close(db) }
                let ddl = """
                CREATE TABLE conversation_summaries (
                    conversation_id TEXT PRIMARY KEY,
                    title TEXT,
                    status TEXT,
                    killed INTEGER,
                    nesting_depth INTEGER,
                    parent_conversation_id TEXT,
                    agent_name TEXT,
                    last_modified_time TEXT
                );
                """
                sqlite3_exec(db, ddl, nil, nil, nil)
                for r in rows {
                    let sql = "INSERT INTO conversation_summaries VALUES ('\(r.id)', '\(r.title)', '\(r.status)', 0, \(r.depth), '\(r.parent)', '\(r.agent)', '\(r.mtime)');"
                    sqlite3_exec(db, sql, nil, nil, nil)
                }
            }

            try createSummaryDB(at: cliDB, rows: [
                ("cli-root", "Default CLI Task", "CASCADE_RUN_STATUS_RUNNING", 0, "", "", "2026-12-13 09:50:00.000+00:00"),
            ])
            try createSummaryDB(at: t3DB, rows: [
                ("t3-root", "T3 Code Feature", "CASCADE_RUN_STATUS_RUNNING", 0, "", "", "2026-12-13 09:52:00.000+00:00"),
                ("t3-sub", "Researcher", "CASCADE_RUN_STATUS_RUNNING", 1, "t3-root", "research", "2026-12-13 09:53:00.000+00:00"),
            ])

            let now = RunningAgentDetector.parseSQLiteTimestamp("2026-12-13 09:55:00.000+00:00")!
            let detector = RunningAgentDetector(desktopDatabaseURL: desktopDB, cliDatabaseURL: cliDB)

            // 1. T3 ACP alive, default CLI dead -> only T3 agent shown, default CLI agent must NOT leak as alive
            let extSpec = ExternalAgentDatabaseSpec(
                sourceId: "ext-t3",
                label: "T3 Code",
                databaseURL: t3DB,
                processAlive: true
            )
            let summary1 = detector.detect(
                desktopProcessAlive: false,
                cliProcessAlive: false,
                externalSources: [extSpec],
                now: now
            )
            check(summary1.desktopCount == 0 && summary1.cliCount == 0 && summary1.externalCount == 1 && summary1.totalCount == 1,
                  "Only alive external source reports running agents")
            check(summary1.externalAgents.first?.sourceId == "ext-t3"
                  && summary1.externalAgents.first?.sourceLabel == "T3 Code"
                  && summary1.externalAgents.first?.subagentCount == 1,
                  "External agent preserves sourceId, sourceLabel, and subagentCount")

            // 2. T3 ACP exits while default CLI becomes alive -> T3 clears immediately, CLI appears
            let extDead = ExternalAgentDatabaseSpec(
                sourceId: "ext-t3",
                label: "T3 Code",
                databaseURL: t3DB,
                processAlive: false
            )
            let summary2 = detector.detect(
                desktopProcessAlive: false,
                cliProcessAlive: true,
                externalSources: [extDead],
                now: now
            )
            check(summary2.externalCount == 0 && summary2.cliCount == 1 && summary2.totalCount == 1,
                  "Dead external ACP clears immediately even when default CLI process is alive")

            // 3. Topology includes external DB
            let topo = detector.loadTopology(brainDirectories: [t3Brain], additionalDatabaseURLs: [t3DB])
            check(topo["t3-sub"]?.mode == .subagent && topo["t3-sub"]?.rootConversationId == "t3-root",
                  "loadTopology classifies subagent hierarchy from external conversation_summaries.db")
        }

        runCase("Topology T1 (S1): shared topology-merge-fixtures parity (dedupe, graph root, evidence mode, mirror)") {
            struct SharedTopologyFixtures: Decodable {
                struct RawRowInput: Decodable {
                    let conversationId: String
                    let parentConversationId: String
                    let agentName: String
                    let nestingDepth: Int
                }
                struct ExpectedRawRow: Decodable {
                    let parentConversationId: String
                    let agentName: String
                    let nestingDepth: Int
                }
                struct DedupeCase: Decodable {
                    let name: String
                    let dbs: [[RawRowInput]]
                    let expected: [String: ExpectedRawRow]
                }
                struct ExpectedEntry: Decodable {
                    let parentConversationId: String?
                    let rootConversationId: String
                    let nestingDepth: Int
                    let mode: String
                    let isBuiltinSubagent: Bool
                }
                struct ResolveCase: Decodable {
                    let name: String
                    let liveRows: [RawRowInput]
                    let swarmCoordinatorIds: [String]
                    let persisted: [String: PersistedTopologyEntry]
                    let expected: [String: ExpectedEntry]
                    let expectedLiveOnly: [String: ExpectedEntry]?
                }
                struct MirrorCase: Decodable {
                    let name: String
                    let local: [String: PersistedTopologyEntry]
                    let mirror: [String: PersistedTopologyEntry]
                    let expected: [String: ExpectedEntry]
                }
                let version: Int
                let dedupeCases: [DedupeCase]
                let resolveCases: [ResolveCase]
                let mirrorCases: [MirrorCase]
            }

            let fileBased = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("shared/topology-merge-fixtures.json", isDirectory: false)
            let fixtureURL = FileManager.default.fileExists(atPath: fileBased.path)
                ? fileBased
                : URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                    .appendingPathComponent("shared/topology-merge-fixtures.json", isDirectory: false)
            let fixtures = try JSONDecoder().decode(SharedTopologyFixtures.self, from: Data(contentsOf: fixtureURL))
            check(fixtures.version == 1 && !fixtures.dedupeCases.isEmpty && !fixtures.resolveCases.isEmpty && !fixtures.mirrorCases.isEmpty,
                  "Loaded shared/topology-merge-fixtures.json")

            for dc in fixtures.dedupeCases {
                let dbLists = dc.dbs.map { list in
                    list.map {
                        RawTopologyRow(
                            conversationId: $0.conversationId,
                            parentConversationId: $0.parentConversationId,
                            agentName: $0.agentName,
                            nestingDepth: $0.nestingDepth
                        )
                    }
                }
                let merged = ConversationTopologyClassifier.mergeRawRows(dbLists)
                let byId = Dictionary(uniqueKeysWithValues: merged.map { ($0.conversationId, $0) })
                check(byId.count == dc.expected.count, "dedupe[\(dc.name)] count mismatch")
                for (cid, exp) in dc.expected {
                    let got = byId[cid]
                    check(got?.parentConversationId == exp.parentConversationId
                          && got?.agentName == exp.agentName
                          && got?.nestingDepth == exp.nestingDepth,
                          "dedupe[\(dc.name)] mismatch for \(cid): got \(String(describing: got))")
                }
            }

            for rc in fixtures.resolveCases {
                let liveRows = rc.liveRows.map {
                    RawTopologyRow(
                        conversationId: $0.conversationId,
                        parentConversationId: $0.parentConversationId,
                        agentName: $0.agentName,
                        nestingDepth: $0.nestingDepth
                    )
                }
                let resolved = ConversationTopologyClassifier.resolveMerged(
                    liveRows: liveRows,
                    swarmCoordinatorIds: Set(rc.swarmCoordinatorIds),
                    persisted: rc.persisted
                )
                for (cid, exp) in rc.expected {
                    let node = resolved.nodes[cid]
                    let p = resolved.persistedEntries[cid]
                    check(node?.parentConversationId == exp.parentConversationId
                          && node?.rootConversationId == exp.rootConversationId
                          && node?.nestingDepth == exp.nestingDepth
                          && node?.mode.rawValue == exp.mode
                          && node?.isBuiltinSubagent == exp.isBuiltinSubagent,
                          "resolve[\(rc.name)] node mismatch for \(cid): got \(String(describing: node))")
                    check(p?.parentConversationId == exp.parentConversationId
                          && p?.rootConversationId == exp.rootConversationId
                          && p?.nestingDepth == exp.nestingDepth
                          && p?.mode.rawValue == exp.mode
                          && p?.isBuiltinSubagent == exp.isBuiltinSubagent,
                          "resolve[\(rc.name)] persisted mismatch for \(cid): got \(String(describing: p))")
                }
                if let liveOnly = rc.expectedLiveOnly {
                    for (cid, exp) in liveOnly {
                        let node = resolved.nodes[cid]
                        check(node?.mode.rawValue == exp.mode && node?.rootConversationId == exp.rootConversationId,
                              "resolve[\(rc.name)] live-only node mismatch for \(cid)")
                        check(resolved.persistedEntries[cid] == nil,
                              "resolve[\(rc.name)] trivial solo root \(cid) must not be persisted")
                    }
                }
            }

            for mc in fixtures.mirrorCases {
                let merged = ConversationTopologyClassifier.mergeMirror(local: mc.local, mirror: mc.mirror)
                for (cid, exp) in mc.expected {
                    let got = merged[cid]
                    check(got?.parentConversationId == exp.parentConversationId
                          && got?.rootConversationId == exp.rootConversationId
                          && got?.nestingDepth == exp.nestingDepth
                          && got?.mode.rawValue == exp.mode
                          && got?.isBuiltinSubagent == exp.isBuiltinSubagent,
                          "mirror[\(mc.name)] mismatch for \(cid): got \(String(describing: got))")
                }
            }
        }

        runCase("Topology T1 (S2): SQLite busy/mid-step fallback, -journal symlink guard, WAL/rollback/swarm signature cache, persistence & closeAndFlush") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-test-topo-s2-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let brainDir = tmp.appendingPathComponent("brain", isDirectory: true)
            try fm.createDirectory(at: brainDir, withIntermediateDirectories: true)
            let db1 = tmp.appendingPathComponent("desktop1.db")
            let db2 = tmp.appendingPathComponent("desktop2.db")
            let missingCli = tmp.appendingPathComponent("missing-cli.db")

            @MainActor
            func createSummariesDB(at url: URL, includeAgentName: Bool, rows: [(String, String, String, Int)], walMode: Bool = false) {
                var db: OpaquePointer?
                check(sqlite3_open(url.path, &db) == SQLITE_OK, "Open DB \(url.lastPathComponent)")
                if walMode {
                    _ = sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil)
                }
                let createSQL = includeAgentName
                    ? """
                    CREATE TABLE IF NOT EXISTS conversation_summaries (
                        conversation_id TEXT PRIMARY KEY,
                        title TEXT NOT NULL DEFAULT '',
                        nesting_depth INTEGER NOT NULL DEFAULT 0,
                        parent_conversation_id TEXT NOT NULL DEFAULT '',
                        agent_name TEXT NOT NULL DEFAULT '',
                        status TEXT NOT NULL DEFAULT '',
                        killed INTEGER NOT NULL DEFAULT 0,
                        last_modified_time TEXT NOT NULL DEFAULT ''
                    );
                    """
                    : """
                    CREATE TABLE IF NOT EXISTS conversation_summaries (
                        conversation_id TEXT PRIMARY KEY,
                        title TEXT NOT NULL DEFAULT '',
                        nesting_depth INTEGER NOT NULL DEFAULT 0,
                        parent_conversation_id TEXT NOT NULL DEFAULT '',
                        status TEXT NOT NULL DEFAULT '',
                        killed INTEGER NOT NULL DEFAULT 0,
                        last_modified_time TEXT NOT NULL DEFAULT ''
                    );
                    """
                check(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK, "Create schema \(url.lastPathComponent)")
                for (cid, parent, agent, depth) in rows {
                    let insertSQL = includeAgentName
                        ? "INSERT OR REPLACE INTO conversation_summaries VALUES ('\(cid)','T',\(depth),'\(parent)','\(agent)','CASCADE_RUN_STATUS_IDLE',0,'2026-12-14 01:00:00Z');"
                        : "INSERT OR REPLACE INTO conversation_summaries VALUES ('\(cid)','T',\(depth),'\(parent)','CASCADE_RUN_STATUS_IDLE',0,'2026-12-14 01:00:00Z');"
                    check(sqlite3_exec(db, insertSQL, nil, nil, nil) == SQLITE_OK, "Insert row \(cid)")
                }
                sqlite3_close(db)
            }

            // 1. Multi-desktop DB merge + optional agent_name column compatibility
            createSummariesDB(at: db1, includeAgentName: false, rows: [
                ("root-sw", "", "", 0),
                ("sw-w", "root-sw", "", 1),
            ], walMode: true)
            createSummariesDB(at: db2, includeAgentName: true, rows: [
                ("sw-w", "root-sw", "editor-canvas", 1),
                ("sw-b", "root-sw", "browser", 1),
            ])

            let storeURL = tmp.appendingPathComponent("usage-monitor-topology-v1.json")
            let store = ConversationTopologyStore(fileURL: storeURL)
            let detector = RunningAgentDetector(desktopDatabaseURLs: [db1, db2], cliDatabaseURL: missingCli)

            let now1 = ISO8601DateParser.parse("2026-12-14T02:00:00Z")!
            let topo1 = detector.loadAndPersistTopology(brainDirectories: [brainDir], store: store, now: now1, forceFlush: true)
            check(topo1["sw-w"]?.mode == .subagent && topo1["sw-b"]?.isBuiltinSubagent == true,
                  "Initial load merges both desktop DBs (even when db1 lacks agent_name) and marks builtin browser")

            // 2. Adding swarm.json WITHOUT modifying DB still upgrades sw-w to swarm while keeping sw-b as builtin subagent
            let swarmDir = brainDir.appendingPathComponent("root-sw/.system_generated/swarm", isDirectory: true)
            try fm.createDirectory(at: swarmDir, withIntermediateDirectories: true)
            try "{\"version\":1}".write(to: swarmDir.appendingPathComponent("swarm.json"), atomically: true, encoding: .utf8)

            let topo2 = detector.loadAndPersistTopology(brainDirectories: [brainDir], store: store, now: now1.addingTimeInterval(5), forceFlush: true)
            check(topo2["sw-w"]?.mode == .swarm && topo2["sw-b"]?.mode == .subagent && topo2["sw-b"]?.isBuiltinSubagent == true,
                  "Adding swarm.json upgrades non-builtin worker immediately even with unchanged DB signature while keeping browser subagent")

            // Verify persisted JSON does NOT contain agentName / title / paths
            let rawJSON = try String(contentsOf: storeURL, encoding: .utf8)
            check(!rawJSON.contains("editor-canvas") && !rawJSON.contains("browser") && !rawJSON.contains(tmp.path),
                  "Persisted topology JSON must never contain agentName or filesystem paths")
            check(!rawJSON.contains("\"root-sw\":{\"rootConversationId\":\"root-sw\""),
                  "Trivial solo root must not be persisted in topology store")

            // 3. BEGIN EXCLUSIVE lock on db1 & db2: must fall back to cached rows and NOT drop swarm/subagent, and recover after unlock with same signature
            var lock1: OpaquePointer?
            var lock2: OpaquePointer?
            check(sqlite3_open(db1.path, &lock1) == SQLITE_OK && sqlite3_exec(lock1, "BEGIN EXCLUSIVE;", nil, nil, nil) == SQLITE_OK, "Acquire EXCLUSIVE lock on db1")
            check(sqlite3_open(db2.path, &lock2) == SQLITE_OK && sqlite3_exec(lock2, "BEGIN EXCLUSIVE;", nil, nil, nil) == SQLITE_OK, "Acquire EXCLUSIVE lock on db2")

            // Fresh detector with empty in-memory row cache hitting EXCLUSIVE lock must NOT advance signature,
            // and persisted store still serves archived/known topology seamlessly!
            let coldDetector = RunningAgentDetector(desktopDatabaseURLs: [db1, db2], cliDatabaseURL: missingCli)
            let reloadedStore = ConversationTopologyStore(fileURL: storeURL)
            let lockedColdTopo = coldDetector.loadAndPersistTopology(brainDirectories: [brainDir], store: reloadedStore, now: now1.addingTimeInterval(10))
            check(lockedColdTopo["sw-w"]?.mode == .swarm && lockedColdTopo["sw-b"]?.mode == .subagent,
                  "Cold start hitting SQLITE_BUSY serves persisted topology without losing sources")

            // Warm detector also retains in-memory rows during busy lock
            let lockedWarmTopo = detector.loadAndPersistTopology(brainDirectories: [brainDir], store: store, now: now1.addingTimeInterval(10))
            check(lockedWarmTopo["sw-w"]?.mode == .swarm, "Warm detector keeps cached rows on SQLITE_BUSY")

            // Release locks WITHOUT changing DB file signature -> coldDetector must retry and read live rows!
            _ = sqlite3_exec(lock1, "ROLLBACK;", nil, nil, nil)
            _ = sqlite3_exec(lock2, "ROLLBACK;", nil, nil, nil)
            sqlite3_close(lock1)
            sqlite3_close(lock2)

            let unlockedRows = coldDetector.loadTopologyRows()
            check(unlockedRows.contains(where: { $0.conversationId == "sw-w" && $0.agentName == "editor-canvas" }),
                  "Busy failure must not advance signature; unlocking with unchanged signature retries and loads live rows")

            // 4. Mid-step failure & schema probe failure via injected rowReader must NEVER pollute cache or persisted disk
            let readerCounter = Mutex<Int>(0)
            let failingDetector = RunningAgentDetector(
                desktopDatabaseURLs: [db2],
                cliDatabaseURL: missingCli,
                topologyRowReader: { url in
                    let call = readerCounter.withLock { c -> Int in
                        c += 1
                        return c
                    }
                    if call == 1 {
                        return .busy
                    }
                    return RunningAgentDetector.queryTopologyRowsDefault(at: url)
                }
            )
            let midFailStoreURL = tmp.appendingPathComponent("midfail-topology.json")
            let midFailStore = ConversationTopologyStore(fileURL: midFailStoreURL)
            let firstBusy = failingDetector.loadAndPersistTopology(brainDirectories: [brainDir], store: midFailStore, now: now1, forceFlush: true)
            check(firstBusy.isEmpty, "Initial .busy without prior cache returns empty without polluting cache")
            let secondRecovered = failingDetector.loadAndPersistTopology(brainDirectories: [brainDir], store: midFailStore, now: now1.addingTimeInterval(1), forceFlush: true)
            check(secondRecovered["sw-w"]?.mode == .swarm && secondRecovered["sw-b"]?.isBuiltinSubagent == true,
                  "After .busy on unchanged DB signature, next call retries and succeeds")

            // 5. -journal symlink guard + ancestor symlink guard
            let journalTarget = tmp.appendingPathComponent("secret-target.txt")
            try "secret".write(to: journalTarget, atomically: true, encoding: .utf8)
            let journalDB = tmp.appendingPathComponent("journal-test.db")
            createSummariesDB(at: journalDB, includeAgentName: true, rows: [("j-sub", "j-root", "w", 1)])
            check(PathSafety.isDatabasePathSymlinkFree(atPath: journalDB.path) == true, "Clean DB passes symlink check")
            let journalSymlink = URL(fileURLWithPath: journalDB.path + "-journal")
            try fm.createSymbolicLink(at: journalSymlink, withDestinationURL: journalTarget)
            check(PathSafety.isDatabasePathSymlinkFree(atPath: journalDB.path) == false,
                  "DB with symlink -journal sidecar must be rejected by PathSafety.isDatabasePathSymlinkFree")
            check(PathSafety.databaseFileSignature(atPath: journalDB.path) == nil,
                  "databaseFileSignature must return nil when -journal is a symlink")
            try fm.removeItem(at: journalSymlink)

            // Ancestor directory symlink must also be rejected
            let symDir = tmp.appendingPathComponent("sym-dir")
            try fm.createSymbolicLink(at: symDir, withDestinationURL: tmp)
            check(PathSafety.isDatabasePathSymlinkFree(atPath: symDir.appendingPathComponent("journal-test.db").path) == false,
                  "DB under symlink ancestor directory must be rejected")

            // 6. Future version read-only guard
            let futureURL = tmp.appendingPathComponent("future-topology.json")
            let futurePayload = "{\"version\":99,\"updatedAt\":\"2026-12-14T00:00:00Z\",\"conversations\":{}}\n"
            try futurePayload.write(to: futureURL, atomically: true, encoding: .utf8)
            let futureStore = ConversationTopologyStore(fileURL: futureURL)
            _ = futureStore.mergeAndPersist(
                liveRows: [RawTopologyRow(conversationId: "f-sub", parentConversationId: "f-root", agentName: "w", nestingDepth: 1)],
                swarmCoordinatorIds: [],
                now: now1,
                forceFlush: true
            )
            let afterFutureRaw = try String(contentsOf: futureURL, encoding: .utf8)
            check(afterFutureRaw == futurePayload,
                  "Future schema version topology file must remain strictly read-only")

            // 7. closeAndFlush shutdown barrier: concurrent/post-close merges must not mutate or write disk
            let barrierURL = tmp.appendingPathComponent("barrier-topology.json")
            let barrierStore = ConversationTopologyStore(fileURL: barrierURL)
            _ = barrierStore.mergeAndPersist(
                liveRows: [RawTopologyRow(conversationId: "b-1", parentConversationId: "b-root", agentName: "w", nestingDepth: 1)],
                swarmCoordinatorIds: [],
                now: now1,
                forceFlush: false
            )
            let barrierGroup = DispatchGroup()
            for i in 0..<8 {
                barrierGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { barrierGroup.leave() }
                    for j in 0..<25 {
                        _ = barrierStore.mergeAndPersist(
                            liveRows: [RawTopologyRow(conversationId: "b-conc-\(i)-\(j)", parentConversationId: "b-root", agentName: "w", nestingDepth: 1)],
                            swarmCoordinatorIds: [],
                            now: now1.addingTimeInterval(Double(j) * 0.2),
                            forceFlush: (j % 5 == 0)
                        )
                    }
                }
            }
            barrierStore.closeAndFlush(now: now1.addingTimeInterval(5))
            let closedSnapshotRaw = try String(contentsOf: barrierURL, encoding: .utf8)
            barrierGroup.wait()
            let afterConcurrentRaw = try String(contentsOf: barrierURL, encoding: .utf8)
            check(closedSnapshotRaw.contains("b-1"), "closeAndFlush must flush pending dirty topology synchronously")
            check(afterConcurrentRaw == closedSnapshotRaw,
                  "Concurrent detached mergeAndPersist threads must never write to disk after closeAndFlush returns")
            _ = barrierStore.mergeAndPersist(
                liveRows: [RawTopologyRow(conversationId: "b-late", parentConversationId: "b-root", agentName: "w", nestingDepth: 1)],
                swarmCoordinatorIds: [],
                now: now1.addingTimeInterval(20),
                forceFlush: true
            )
            let afterLateMergeRaw = try String(contentsOf: barrierURL, encoding: .utf8)
            check(!afterLateMergeRaw.contains("b-late") && afterLateMergeRaw == closedSnapshotRaw,
                  "Post-closeAndFlush mergeAndPersist must be a no-op and never overwrite disk")

            // 7b. Mid-step SQLite corruption must return .unavailable rather than partial rows
            let corruptDB = tmp.appendingPathComponent("midstep-corrupt.db")
            var bigRows: [(String, String, String, Int)] = []
            for idx in 0..<180 {
                bigRows.append(("big-\(idx)-\(String(repeating: "x", count: 40))", "big-root", "worker", 1))
            }
            createSummariesDB(at: corruptDB, includeAgentName: true, rows: bigRows, walMode: false)
            var corruptData = try Data(contentsOf: corruptDB)
            check(corruptData.count >= 8192, "Corrupt test DB spans multiple SQLite pages")
            let tailStart = corruptData.count - 4096
            corruptData.replaceSubrange(tailStart..<corruptData.count, with: Data(repeating: 0xFF, count: 4096))
            try corruptData.write(to: corruptDB, options: .atomic)
            check(RunningAgentDetector.queryTopologyRowsDefault(at: corruptDB) == .unavailable,
                  "Mid-step SQLITE_CORRUPT failure must return .unavailable instead of partial rows")

            // 8. Empty table success, WAL checkpoint, rollback journal update, and schema-missing DB (.unavailable)
            let emptyDB = tmp.appendingPathComponent("empty-wal.db")
            createSummariesDB(at: emptyDB, includeAgentName: true, rows: [], walMode: true)
            let lifecycleDetector = RunningAgentDetector(desktopDatabaseURLs: [emptyDB], cliDatabaseURL: missingCli)
            check(lifecycleDetector.loadTopologyRows().isEmpty, "Empty valid table returns empty rows cleanly")
            // Insert a row in WAL mode + checkpoint -> signature must invalidate and pick up new row
            var wdb: OpaquePointer?
            check(sqlite3_open(emptyDB.path, &wdb) == SQLITE_OK, "Open WAL DB for insert")
            check(sqlite3_exec(wdb, "INSERT INTO conversation_summaries VALUES ('w-sub','T',1,'w-root','helper','CASCADE_RUN_STATUS_IDLE',0,'2026-12-14 01:05:00Z');", nil, nil, nil) == SQLITE_OK, "Insert WAL row")
            _ = sqlite3_exec(wdb, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil)
            sqlite3_close(wdb)
            let afterWalRows = lifecycleDetector.loadTopologyRows()
            check(afterWalRows.contains(where: { $0.conversationId == "w-sub" && $0.parentConversationId == "w-root" }),
                  "WAL insert + checkpoint invalidates cached signature and loads new topology row")

            // Schema-missing DB (lacks parent_conversation_id) must return .unavailable without crashing
            let badSchemaDB = tmp.appendingPathComponent("bad-schema.db")
            var bdb: OpaquePointer?
            check(sqlite3_open(badSchemaDB.path, &bdb) == SQLITE_OK, "Open bad schema DB")
            check(sqlite3_exec(bdb, "CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY);", nil, nil, nil) == SQLITE_OK, "Create partial schema")
            sqlite3_close(bdb)
            check(RunningAgentDetector.queryTopologyRowsDefault(at: badSchemaDB) == .unavailable,
                  "DB missing required topology columns must return .unavailable")

            // Rollback journal mode update: verify in-place write invalidates cache
            let rbDB = tmp.appendingPathComponent("rollback.db")
            createSummariesDB(at: rbDB, includeAgentName: true, rows: [("rb-1", "rb-root", "w", 1)], walMode: false)
            let rbDetector = RunningAgentDetector(desktopDatabaseURLs: [rbDB], cliDatabaseURL: missingCli)
            check(rbDetector.loadTopologyRows().count == 1, "Initial rollback DB read returns 1 row")
            var rdb: OpaquePointer?
            check(sqlite3_open(rbDB.path, &rdb) == SQLITE_OK, "Open rollback DB for second insert")
            check(sqlite3_exec(rdb, "PRAGMA journal_mode=DELETE; INSERT INTO conversation_summaries VALUES ('rb-2','T',1,'rb-root','browser','CASCADE_RUN_STATUS_IDLE',0,'2026-12-14 01:10:00Z');", nil, nil, nil) == SQLITE_OK, "Insert second rollback row")
            sqlite3_close(rdb)
            let rbRows2 = rbDetector.loadTopologyRows()
            check(rbRows2.contains(where: { $0.conversationId == "rb-2" && $0.agentName == "browser" }),
                  "Rollback journal write invalidates cached signature and loads new row")

            // 9. Duplicate desktop DB status reconciliation: newer IDLE/killed or tie in primary DB overrides stale RUNNING in legacy DB
            let primaryDesktopDB = tmp.appendingPathComponent("primary-desktop.db")
            let legacyDesktopDB = tmp.appendingPathComponent("legacy-desktop.db")
            @MainActor func createStatusDB(at url: URL, entries: [(String, String, String, Int, Int, String, String)]) {
                var db: OpaquePointer?
                check(sqlite3_open(url.path, &db) == SQLITE_OK, "Open status DB \(url.lastPathComponent)")
                let sql = """
                CREATE TABLE conversation_summaries (
                    conversation_id TEXT PRIMARY KEY,
                    title TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL DEFAULT '',
                    killed INTEGER NOT NULL DEFAULT 0,
                    nesting_depth INTEGER NOT NULL DEFAULT 0,
                    parent_conversation_id TEXT NOT NULL DEFAULT '',
                    last_modified_time TEXT NOT NULL DEFAULT ''
                );
                """
                check(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "Create status table")
                for (cid, title, status, killed, depth, parent, ts) in entries {
                    let ins = "INSERT INTO conversation_summaries VALUES ('\(cid)','\(title)','\(status)',\(killed),\(depth),'\(parent)','\(ts)');"
                    check(sqlite3_exec(db, ins, nil, nil, nil) == SQLITE_OK, "Insert status row \(cid)")
                }
                sqlite3_close(db)
            }
            createStatusDB(at: primaryDesktopDB, entries: [
                ("same-idle", "current", "CASCADE_RUN_STATUS_IDLE", 0, 0, "", "2026-12-14 01:59:00Z"),
                ("same-killed", "killed", "CASCADE_RUN_STATUS_RUNNING", 1, 0, "", "2026-12-14 01:58:00Z"),
                ("same-tie", "tie-primary", "CASCADE_RUN_STATUS_IDLE", 0, 0, "", "2026-12-14 01:30:00.100000+00:00"),
                ("subsec-running", "old-idle-subsec", "CASCADE_RUN_STATUS_IDLE", 0, 0, "", "2026-12-14 01:30:00.100000+00:00"),
                ("subsec-idle", "old-run-subsec", "CASCADE_RUN_STATUS_RUNNING", 0, 0, "", "2026-12-14 01:30:00.100000+00:00"),
                ("still-running", "old-idle", "CASCADE_RUN_STATUS_IDLE", 0, 0, "", "2026-12-14 01:10:00Z"),
            ])
            createStatusDB(at: legacyDesktopDB, entries: [
                ("same-idle", "stale", "CASCADE_RUN_STATUS_RUNNING", 0, 0, "", "2026-12-14 01:00:00Z"),
                ("same-killed", "stale-live", "CASCADE_RUN_STATUS_RUNNING", 0, 0, "", "2026-12-14 01:00:00Z"),
                ("same-tie", "tie-legacy", "CASCADE_RUN_STATUS_RUNNING", 0, 0, "", "2026-12-14 01:30:00.100000+00:00"),
                ("subsec-running", "new-run-subsec", "CASCADE_RUN_STATUS_RUNNING", 0, 0, "", "2026-12-14 01:30:00.100005+00:00"),
                ("subsec-idle", "new-idle-subsec", "CASCADE_RUN_STATUS_IDLE", 0, 0, "", "2026-12-14 01:30:00.900000+00:00"),
                ("still-running", "active-legacy", "CASCADE_RUN_STATUS_RUNNING", 0, 0, "", "2026-12-14 01:55:00Z"),
            ])
            let reconDetector = RunningAgentDetector(
                desktopDatabaseURLs: [primaryDesktopDB, legacyDesktopDB],
                cliDatabaseURL: missingCli
            )
            let reconSummary = reconDetector.detect(
                desktopProcessAlive: true,
                cliProcessAlive: false,
                now: now1
            )
            check(reconSummary.desktopAgents.map(\.id) == ["still-running", "subsec-running"],
                  "Duplicate desktop DB reconciliation preserves microsecond precision and lets newer IDLE/killed or exact tie in primary override stale RUNNING")
            check(reconSummary.desktopAgents.first?.title == "active-legacy"
                    && reconSummary.desktopAgents.last?.title == "new-run-subsec",
                  "Reconciled running agents use newer titles")
        }

        runner.runCase("CLI Runner Classifier, Menu Bar Runner Reconciliation, Mirrored CLI Dedup, and Derived Type-22 Parent Folding") {
            // 1. CLIRunnerClassifier pure parsing (headless detection + caller label from script/app chain)
            check(CLIRunnerClassifier.isHeadlessAgyArguments(["/Users/u/.local/bin/agy", "--model", "claude-opus-5-5-high", "-p", "review prompt"]),
                  "-p flag classifies agy as headless runner without inspecting prompt")
            check(CLIRunnerClassifier.isHeadlessAgyArguments(["agy", "--print-timeout=900s", "--print", "hi"]),
                  "--print classifies agy as headless runner")
            check(CLIRunnerClassifier.isHeadlessAgyArguments(["agy", "acp", "--gemini-dir", "/tmp/x"]),
                  "acp subcommand classifies agy as headless runner")
            check(!CLIRunnerClassifier.isHeadlessAgyArguments(["agy", "--model", "acp"]),
                  "Flag value 'acp' after --model must not be misread as acp subcommand")
            check(!CLIRunnerClassifier.isHeadlessAgyArguments(["agy", "--", "-p"]),
                  "Flags after -- must not trigger headless classification")
            check(!CLIRunnerClassifier.isHeadlessAgyArguments(["agy"]),
                  "Bare interactive agy REPL must not be treated as headless runner")

            check(CLIRunnerClassifier.callerLabelFromScriptPath("/Users/u/.gemini/config/skills/task-review/scripts/run-agy-review.sh") == "task-review",
                  "Skill script path resolves to skill folder name")
            check(CLIRunnerClassifier.callerLabelFromScriptPath("/tmp/scripts/my-review.sh") == "my-review.sh",
                  "Plain script path resolves to script basename")

            let skillChain: [CLIRunnerClassifier.AncestorProcess] = [
                .init(executablePath: "/bin/bash", ucomm: "bash", arguments: ["bash", "/Users/u/.gemini/config/skills/task-review/scripts/run-agy-review.sh", "--repo", "/tmp/ledge-app"]),
                .init(executablePath: "/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper.app/Contents/MacOS/Antigravity Helper", ucomm: "Antigravity Helper", arguments: []),
            ]
            check(CLIRunnerClassifier.callerLabelFromAncestorChain(skillChain) == "task-review",
                  "Ancestor chain prioritizes concrete skill script over host app")

            let desktopTerminalChain: [CLIRunnerClassifier.AncestorProcess] = [
                .init(executablePath: "/bin/zsh", ucomm: "zsh", arguments: ["-zsh"]),
                .init(executablePath: "/Applications/Antigravity.app/Contents/MacOS/Antigravity", ucomm: "Antigravity", arguments: []),
            ]
            check(CLIRunnerClassifier.callerLabelFromAncestorChain(desktopTerminalChain) == "Antigravity",
                  "Interactive shell under Antigravity.app resolves to Antigravity")

            let inlineShellChain: [CLIRunnerClassifier.AncestorProcess] = [
                .init(executablePath: "/bin/zsh", ucomm: "zsh", arguments: ["zsh", "-c", "agy -p hello"]),
                .init(executablePath: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", ucomm: "Terminal", arguments: []),
            ]
            check(CLIRunnerClassifier.callerLabelFromAncestorChain(inlineShellChain) == "Terminal",
                  "Inline -c shell falls through to Terminal app without leaking inline command text")

            // Regression (Round 2 P1): combined inline-command flags (-xc, -cx, -ilc, -s, node -pe, python3 -uc) must never leak prompt text as script/caller
            for badArgs in [
                ["bash", "-xc", "agy -p confidential.sh"],
                ["bash", "-cx", "agy -p confidential.sh"],
                ["zsh", "-ilc", "agy -p confidential.sh"],
                ["bash", "-s", "confidential.sh"],
                ["bash", "-cagy -p confidential.sh"],
            ] {
                let badChain: [CLIRunnerClassifier.AncestorProcess] = [
                    .init(executablePath: "/bin/bash", ucomm: "bash", arguments: badArgs),
                    .init(executablePath: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", ucomm: "Terminal", arguments: []),
                ]
                check(CLIRunnerClassifier.callerLabelFromAncestorChain(badChain) == "Terminal",
                      "Combined shell inline flag \(badArgs[1]) must fall through to Terminal without leaking command payload")
            }
            let badNodeChain: [CLIRunnerClassifier.AncestorProcess] = [
                .init(executablePath: "/usr/local/bin/node", ucomm: "node", arguments: ["node", "-pe", "run('secret.js')"]),
            ]
            check(CLIRunnerClassifier.callerLabelFromAncestorChain(badNodeChain) == nil,
                  "node -pe inline command must never leak payload as caller")
            let badPythonChain: [CLIRunnerClassifier.AncestorProcess] = [
                .init(executablePath: "/usr/bin/python3", ucomm: "python3", arguments: ["python3", "-uc", "run('secret.py')"]),
            ]
            check(CLIRunnerClassifier.callerLabelFromAncestorChain(badPythonChain) == nil,
                  "python3 -uc inline command must never leak payload as caller")
            let badPythonAttachedChain: [CLIRunnerClassifier.AncestorProcess] = [
                .init(executablePath: "/usr/bin/python3", ucomm: "python3", arguments: ["python3", "-ucprint(1)", "confidential.py"]),
            ]
            check(CLIRunnerClassifier.callerLabelFromAncestorChain(badPythonAttachedChain) == nil,
                  "python3 -ucprint(1) attached inline payload fails closed and never exposes confidential.py")
            let perlDashLChain: [CLIRunnerClassifier.AncestorProcess] = [
                .init(executablePath: "/usr/bin/perl", ucomm: "perl", arguments: ["perl", "-l", "/tmp/review.pl", "confidential.py"]),
            ]
            check(CLIRunnerClassifier.callerLabelFromAncestorChain(perlDashLChain) == "review.pl",
                  "perl -l does not consume script path and never leaks trailing arg")
            let rubyDashLChain: [CLIRunnerClassifier.AncestorProcess] = [
                .init(executablePath: "/usr/bin/ruby", ucomm: "ruby", arguments: ["ruby", "-l", "/tmp/review.rb", "confidential.py"]),
            ]
            check(CLIRunnerClassifier.callerLabelFromAncestorChain(rubyDashLChain) == "review.rb",
                  "ruby -l does not consume script path and never leaks trailing arg")
            let osascriptDashLChain: [CLIRunnerClassifier.AncestorProcess] = [
                .init(executablePath: "/usr/bin/osascript", ucomm: "osascript", arguments: ["osascript", "-l", "JavaScript", "/tmp/review.scpt"]),
            ]
            check(CLIRunnerClassifier.callerLabelFromAncestorChain(osascriptDashLChain) == "review.scpt",
                  "osascript -l consumes language name and extracts script label")
            let euoPipefailChain: [CLIRunnerClassifier.AncestorProcess] = [
                .init(executablePath: "/bin/bash", ucomm: "bash", arguments: ["bash", "-euo", "pipefail", "/Users/u/.gemini/config/skills/task-review/scripts/run-agy-review.sh"]),
            ]
            check(CLIRunnerClassifier.callerLabelFromAncestorChain(euoPipefailChain) == "task-review",
                  "bash -euo pipefail skips option value and still extracts skill script label")

            check(CLIRunnerClassifier.formatCLISourceDetail(callerLabel: "task-review", workingDirectory: "ledge-app", zh: true) == "来源：CLI · task-review（ledge-app）",
                  "CLI source detail combines caller and repo basename in Chinese")

            // 2. RunningAgentDetector: desktop DB mirrored CLI exclusion + headless runner synthesis + idle interactive non-synthesis + loadKnownTitles
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("aum-cli-runner-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let desktopDB = tmp.appendingPathComponent("desktop.db")
            let cliDB = tmp.appendingPathComponent("cli.db")
            @MainActor
            func createSummaryDBWithSource(at url: URL, rows: [(String, String, String, Int, Int, String, String, String)]) {
                var db: OpaquePointer?
                check(sqlite3_open(url.path, &db) == SQLITE_OK, "Open summary DB \(url.lastPathComponent)")
                let sql = """
                CREATE TABLE conversation_summaries (
                    conversation_id TEXT PRIMARY KEY,
                    title TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL DEFAULT '',
                    killed INTEGER NOT NULL DEFAULT 0,
                    nesting_depth INTEGER NOT NULL DEFAULT 0,
                    parent_conversation_id TEXT NOT NULL DEFAULT '',
                    source TEXT NOT NULL DEFAULT '',
                    last_modified_time TEXT NOT NULL DEFAULT ''
                );
                """
                check(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "Create summary schema")
                for (cid, title, status, killed, depth, parent, src, ts) in rows {
                    let ins = "INSERT INTO conversation_summaries VALUES ('\(cid)','\(title)','\(status)',\(killed),\(depth),'\(parent)','\(src)','\(ts)');"
                    check(sqlite3_exec(db, ins, nil, nil, nil) == SQLITE_OK, "Insert summary row \(cid)")
                }
                sqlite3_close(db)
            }

            let now = ISO8601DateParser.parse("2026-12-16T06:20:00Z")!
            let rootUUID = "2e47ae9f-1111-4111-8111-111111111111"
            let derivedUUID = "0b08aab7-2222-4222-8222-222222222222"
            let cliUUID = "8b9b7296-3333-4333-8333-333333333333"

            createSummaryDBWithSource(at: desktopDB, rows: [
                (rootUUID, "Deep Research 规划", "CASCADE_RUN_STATUS_IDLE", 0, 0, "", "", "2026-12-16 06:15:00Z"),
                // Mirrored CLI row in Desktop DB must NOT be counted as Desktop running agent
                (cliUUID, "", "CASCADE_RUN_STATUS_RUNNING", 0, 0, "", "CORTEX_TRAJECTORY_SOURCE_CLI", "2026-12-16 06:19:00Z"),
            ])
            createSummaryDBWithSource(at: cliDB, rows: [
                // CLI DB hasn't flipped to RUNNING yet (or is idle) while headless runner is executing
                (cliUUID, "", "CASCADE_RUN_STATUS_IDLE", 0, 0, "", "", "2026-12-16 06:18:00Z"),
            ])

            let det = RunningAgentDetector(desktopDatabaseURLs: [desktopDB], cliDatabaseURL: cliDB)
            let idleInteractive = ActiveCLIRunnerDescriptor(pid: 101, callerLabel: "Terminal", workingDirectory: "repo-a", isHeadlessRunner: false, startedAt: now)
            let sumIdleOnly = det.detect(desktopProcessAlive: true, cliProcessAlive: true, cliRunners: [idleInteractive], now: now)
            check(sumIdleOnly.desktopCount == 0 && sumIdleOnly.cliCount == 0 && sumIdleOnly.totalCount == 0,
                  "Mirrored CLI row in desktop DB is excluded from desktopCount and idle interactive agy does not fabricate running count")

            let headlessRunner = ActiveCLIRunnerDescriptor(pid: 202, callerLabel: "task-review", workingDirectory: "ledge-app", isHeadlessRunner: true, startedAt: now.addingTimeInterval(-60))
            let sumHeadless = det.detect(desktopProcessAlive: true, cliProcessAlive: true, cliRunners: [idleInteractive, headlessRunner], now: now)
            check(sumHeadless.desktopCount == 0 && sumHeadless.cliCount == 1 && sumHeadless.totalCount == 1
                    && sumHeadless.cliAgents.first?.id == "cli-runner-202"
                    && sumHeadless.cliAgents.first?.sourceLabel == "task-review"
                    && sumHeadless.cliAgents.first?.workingDirectory == "ledge-app",
                  "Live headless agy runner is synthesized into menu bar running count with caller and cwd when DB is not yet RUNNING")

            // Once CLI DB reports RUNNING, enrich that real DB row with caller/cwd without double-counting
            let cliDBRunning = tmp.appendingPathComponent("cli-running.db")
            createSummaryDBWithSource(at: cliDBRunning, rows: [
                (cliUUID, "", "CASCADE_RUN_STATUS_RUNNING", 0, 0, "", "", "2026-12-16 06:19:30Z"),
            ])
            let detRunning = RunningAgentDetector(desktopDatabaseURLs: [desktopDB], cliDatabaseURL: cliDBRunning)
            let sumEnriched = detRunning.detect(desktopProcessAlive: true, cliProcessAlive: true, cliRunners: [headlessRunner], now: now)
            check(sumEnriched.cliCount == 1
                    && sumEnriched.cliAgents.first?.id == cliUUID
                    && sumEnriched.cliAgents.first?.sourceLabel == "task-review"
                    && sumEnriched.cliAgents.first?.workingDirectory == "ledge-app",
                  "DB-reported CLI agent is enriched with live runner caller/cwd without double-counting")

            // Regression (Finding 2): Interactive RUNNING DB session + newly started headless runner (not yet in DB) must yield cliCount == 2
            let freshHeadless = ActiveCLIRunnerDescriptor(pid: 303, callerLabel: "task-review", workingDirectory: "ledge-app", isHeadlessRunner: true, startedAt: now)
            let sumInteractiveAndHeadless = detRunning.detect(
                desktopProcessAlive: true,
                cliProcessAlive: true,
                cliRunners: [idleInteractive, freshHeadless],
                now: now
            )
            check(sumInteractiveAndHeadless.cliCount == 2
                    && sumInteractiveAndHeadless.cliAgents.contains(where: { $0.id == cliUUID })
                    && sumInteractiveAndHeadless.cliAgents.contains(where: { $0.id == "cli-runner-303" }),
                  "Interactive RUNNING DB session must not swallow a newly started headless runner (cliCount == 2)")

            // Regression (Findings 3 & 6): Multiple runners without verified conversationId must not swap or propagate mismatched/partial labels
            let cliUUID2 = "9c9c7296-4444-4444-8444-444444444444"
            let cliDBTwo = tmp.appendingPathComponent("cli-two.db")
            createSummaryDBWithSource(at: cliDBTwo, rows: [
                (cliUUID, "", "CASCADE_RUN_STATUS_RUNNING", 0, 0, "", "", "2026-12-16 06:19:40Z"),
                (cliUUID2, "", "CASCADE_RUN_STATUS_RUNNING", 0, 0, "", "", "2026-12-16 06:19:50Z"),
            ])
            let detTwo = RunningAgentDetector(desktopDatabaseURLs: [desktopDB], cliDatabaseURL: cliDBTwo)
            let unverifiedA = ActiveCLIRunnerDescriptor(pid: 401, callerLabel: "task-review", workingDirectory: "repo-a", isHeadlessRunner: true, startedAt: now.addingTimeInterval(-30))
            let unverifiedB = ActiveCLIRunnerDescriptor(pid: 402, callerLabel: "Terminal", workingDirectory: "repo-b", isHeadlessRunner: true, startedAt: now.addingTimeInterval(-40))
            let sumUnverifiedMismatch = detTwo.detect(desktopProcessAlive: true, cliProcessAlive: true, cliRunners: [unverifiedA, unverifiedB], now: now)
            check(sumUnverifiedMismatch.cliCount == 2
                    && sumUnverifiedMismatch.cliAgents.allSatisfy { $0.sourceLabel == nil && $0.workingDirectory == nil },
                  "Unverified multi-runner mismatch must not pair labels by array index")

            // Regression (Round 2 P2): process-row attribution must NOT duplicate unverified DB sessions across sibling runner rows
            let attrUnverified = RunningAgentDetector.attributeCLIAgentsToProcesses(
                agents: sumUnverifiedMismatch.cliAgents,
                runners: [unverifiedA, unverifiedB]
            )
            check(attrUnverified.agentsByPID[401] == nil
                    && attrUnverified.agentsByPID[402] == nil
                    && attrUnverified.unattributedAgents.count == 2,
                  "Multiple unverified sibling runners keep unattributed DB agents at source level instead of duplicating across rows")

            let unverifiedUnknown = ActiveCLIRunnerDescriptor(pid: 403, callerLabel: nil, workingDirectory: nil, isHeadlessRunner: true, startedAt: now.addingTimeInterval(-40))
            let sumPartialUnresolved = detTwo.detect(desktopProcessAlive: true, cliProcessAlive: true, cliRunners: [unverifiedA, unverifiedUnknown], now: now)
            check(sumPartialUnresolved.cliCount == 2
                    && sumPartialUnresolved.cliAgents.allSatisfy { $0.sourceLabel == nil && $0.workingDirectory == nil },
                  "Unresolved sibling runner must block propagating another runner's label globally")

            // With verified conversationIds (reverse timestamp order), each DB agent pairs to its exact runner
            let verifiedA = ActiveCLIRunnerDescriptor(pid: 401, callerLabel: "task-review", workingDirectory: "repo-a", conversationId: cliUUID, isHeadlessRunner: true, startedAt: now.addingTimeInterval(-30))
            let verifiedB = ActiveCLIRunnerDescriptor(pid: 402, callerLabel: "Terminal", workingDirectory: "repo-b", conversationId: cliUUID2, isHeadlessRunner: true, startedAt: now.addingTimeInterval(-40))
            let sumVerifiedPair = detTwo.detect(desktopProcessAlive: true, cliProcessAlive: true, cliRunners: [verifiedA, verifiedB], now: now)
            let paired1 = sumVerifiedPair.cliAgents.first(where: { $0.id == cliUUID })
            let paired2 = sumVerifiedPair.cliAgents.first(where: { $0.id == cliUUID2 })
            check(sumVerifiedPair.cliCount == 2
                    && paired1?.sourceLabel == "task-review" && paired1?.workingDirectory == "repo-a"
                    && paired2?.sourceLabel == "Terminal" && paired2?.workingDirectory == "repo-b",
                  "Verified conversationId links pair each DB agent to its exact runner regardless of start/mod order")

            let attrVerified = RunningAgentDetector.attributeCLIAgentsToProcesses(
                agents: sumVerifiedPair.cliAgents,
                runners: [verifiedA, verifiedB]
            )
            check(attrVerified.agentsByPID[401]?.map(\.id) == [cliUUID]
                    && attrVerified.agentsByPID[402]?.map(\.id) == [cliUUID2]
                    && attrVerified.unattributedAgents.isEmpty,
                  "Verified conversationIds attribute each DB agent to its exact process row with zero unattributed remainder")

            // Mixed: one verified runner + one synthetic cli-runner-<pid> + one unverified sibling
            let syntheticAgent = RunningAgentInfo(id: "cli-runner-402", title: "Terminal", source: .cli, sourceId: "cli")
            let attrMixed = RunningAgentDetector.attributeCLIAgentsToProcesses(
                agents: [paired1!, syntheticAgent],
                runners: [verifiedA, unverifiedB]
            )
            check(attrMixed.agentsByPID[401]?.map(\.id) == [cliUUID]
                    && attrMixed.agentsByPID[402]?.map(\.id) == ["cli-runner-402"]
                    && attrMixed.unattributedAgents.isEmpty,
                  "Synthetic cli-runner-<pid> binds strictly to its own PID while verified DB agent binds to its verified PID")

            let knownTitles = detRunning.loadKnownTitles()
            check(knownTitles[rootUUID] == "Deep Research 规划",
                  "loadKnownTitles returns real titles even for idle conversations")

            // 3. Derived trajectory_type = 22 -> parent_references field 6 folding into parent root
            func pbVarint(_ v: UInt64) -> Data {
                var n = v; var out = Data()
                while true {
                    let b = UInt8(n & 0x7F); n >>= 7
                    if n != 0 { out.append(b | 0x80) } else { out.append(b); break }
                }
                return out
            }
            func pbBytes(_ f: UInt64, _ payload: Data) -> Data {
                pbVarint((f << 3) | 2) + pbVarint(UInt64(payload.count)) + payload
            }
            let validRefBlob = pbBytes(6, Data(rootUUID.utf8))
            check(ConversationTelemetryReader.decodeDerivedParentCascadeId(validRefBlob) == rootUUID,
                  "decodeDerivedParentCascadeId extracts canonical UUID from field 6")
            check(ConversationTelemetryReader.decodeDerivedParentCascadeId(pbBytes(6, Data("not-a-uuid".utf8))) == nil,
                  "decodeDerivedParentCascadeId rejects non-UUID bytes")

            let brainDir = tmp.appendingPathComponent("brain", isDirectory: true)
            let convsDir = tmp.appendingPathComponent("conversations", isDirectory: true)
            try fm.createDirectory(at: brainDir.appendingPathComponent("\(derivedUUID)/.system_generated/logs", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: convsDir, withIntermediateDirectories: true)
            let tLine = "{\"created_at\":\"2026-12-16T06:16:00Z\",\"model\":\"gemini-4-neon-xhigh\",\"input_tokens\":1000,\"cache_read_tokens\":10000,\"output_tokens\":200}\n"
            try tLine.write(to: brainDir.appendingPathComponent("\(derivedUUID)/.system_generated/logs/transcript.jsonl"), atomically: true, encoding: .utf8)

            let derivedDB = convsDir.appendingPathComponent("\(derivedUUID).db")
            var ddb: OpaquePointer?
            check(sqlite3_open(derivedDB.path, &ddb) == SQLITE_OK, "Create derived conv DB")
            check(sqlite3_exec(ddb, """
                CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);
                CREATE TABLE trajectory_meta (trajectory_id TEXT, cascade_id TEXT, trajectory_type INTEGER, source INTEGER);
                CREATE TABLE parent_references (idx INTEGER PRIMARY KEY, data BLOB);
                INSERT INTO trajectory_meta VALUES ('traj-1', '\(derivedUUID)', 22, 1);
            """, nil, nil, nil) == SQLITE_OK, "Init derived conv DB tables")
            var pStmt: OpaquePointer?
            check(sqlite3_prepare_v2(ddb, "INSERT INTO parent_references (idx, data) VALUES (0, ?);", -1, &pStmt, nil) == SQLITE_OK, "Prepare parent_ref insert")
            validRefBlob.withUnsafeBytes { raw in
                _ = sqlite3_bind_blob(pStmt, 1, raw.baseAddress, Int32(validRefBlob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            check(sqlite3_step(pStmt) == SQLITE_DONE, "Insert derived parent_ref")
            sqlite3_finalize(pStmt)
            sqlite3_close(ddb)

            let idx = TranscriptIndex(sources: [TranscriptSource(brainDirectory: brainDir, conversationsDirectory: convsDir)])
            _ = idx.refresh()
            let derivedParents = idx.derivedParentSnapshot()
            check(derivedParents[derivedUUID] == rootUUID,
                  "TranscriptIndex captures derived trajectory_type=22 parent cascade ID")
            let topoStore = ConversationTopologyStore(fileURL: tmp.appendingPathComponent("topo.json"))
            let topo = detRunning.loadAndPersistTopology(
                brainDirectories: [brainDir],
                store: topoStore,
                derivedParentByConversationId: derivedParents,
                now: now,
                forceFlush: true
            )
            check(topo[derivedUUID]?.parentConversationId == rootUUID
                    && topo[derivedUUID]?.rootConversationId == rootUUID
                    && topo[derivedUUID]?.nestingDepth == 1,
                  "Derived type-22 trajectory folds under its titled root conversation in persisted topology")

            // Regression (Finding 1): Existing DB row with empty parent_conversation_id must still be backfilled by derived parent,
            // while an existing non-empty parent_conversation_id must be preserved untouched.
            let emptyParentDerivedUUID = "1c1c1c1c-5555-4555-8555-555555555555"
            let fixedParentUUID = "2d2d2d2d-6666-4666-8666-666666666666"
            let existingParentChildUUID = "3e3e3e3e-7777-4777-8777-777777777777"
            let desktopDBWithEmptyParent = tmp.appendingPathComponent("desktop-empty-parent.db")
            createSummaryDBWithSource(at: desktopDBWithEmptyParent, rows: [
                (rootUUID, "Deep Research 规划", "CASCADE_RUN_STATUS_IDLE", 0, 0, "", "", "2026-12-16 06:15:00Z"),
                (fixedParentUUID, "Existing Parent", "CASCADE_RUN_STATUS_IDLE", 0, 0, "", "", "2026-12-16 06:15:00Z"),
                (emptyParentDerivedUUID, "", "CASCADE_RUN_STATUS_IDLE", 0, 0, "", "", "2026-12-16 06:16:00Z"),
                (existingParentChildUUID, "", "CASCADE_RUN_STATUS_IDLE", 0, 1, fixedParentUUID, "", "2026-12-16 06:16:00Z"),
            ])
            let detBackfill = RunningAgentDetector(desktopDatabaseURLs: [desktopDBWithEmptyParent], cliDatabaseURL: cliDB)
            let topoStoreBackfill = ConversationTopologyStore(fileURL: tmp.appendingPathComponent("topo-backfill.json"))
            let topoBackfill = detBackfill.loadAndPersistTopology(
                brainDirectories: [brainDir],
                store: topoStoreBackfill,
                derivedParentByConversationId: [
                    emptyParentDerivedUUID: rootUUID,
                    existingParentChildUUID: rootUUID,
                ],
                now: now,
                forceFlush: true
            )
            check(topoBackfill[emptyParentDerivedUUID]?.parentConversationId == rootUUID
                    && topoBackfill[emptyParentDerivedUUID]?.rootConversationId == rootUUID
                    && topoBackfill[emptyParentDerivedUUID]?.nestingDepth == 1,
                  "Existing summary row with empty parent_conversation_id is backfilled from derived parent")
            check(topoBackfill[existingParentChildUUID]?.parentConversationId == fixedParentUUID
                    && topoBackfill[existingParentChildUUID]?.rootConversationId == fixedParentUUID,
                  "Existing summary row with non-empty parent_conversation_id is preserved over derived parent")
        }

        runner.runCase("Dynamic Catalog T1 (S1): Helium, no-4 aliases, fail-closed validation, pinned snapshot, enum correction, and evidenceRevision") {
            let now = Date(timeIntervalSince1970: 1_797_646_800) // 2026-12-19
            let active = ModelCatalogRegistry.shared.current

            // 1. Gemini Helium & no-4 aliases
            check(PricingCatalog.isGemini4Model("gemini-helium-xhigh"), "gemini-helium-xhigh is Gemini 4 family")
            check(PricingCatalog.isGeminiQuotaFamily("gemini-helium-xhigh"), "gemini-helium-xhigh is Gemini quota family")
            check(PricingCatalog.isGemini4Model("Gemini Neon (XHigh)"), "no-4 Gemini Neon is Gemini 4 family")
            check(ConversationTelemetryReader.knownModelEnums[1559] == "Gemini Helium (XHigh)", "enum 1559 resolves to Gemini Helium (XHigh)")
            let heliumId = RoutingAnomalyDetector.parseStrictModelIdentity("gemini-helium-xhigh")
            let carbonId = RoutingAnomalyDetector.parseStrictModelIdentity("Gemini Carbon (High)")
            let hydrogenId = RoutingAnomalyDetector.parseStrictModelIdentity("Gemini Hydrogen (High)")
            check(heliumId.family == "gemini-4-helium" && heliumId.effort == .xhigh && heliumId.familyRank == 420,
                  "Helium routing identity parsed from shared catalog")
            check(RoutingAnomalyDetector.compareModelTier(from: carbonId, to: heliumId) == 1
                    && RoutingAnomalyDetector.compareModelTier(from: heliumId, to: hydrogenId) == 1,
                  "Helium ranks below Carbon and above Hydrogen")

            // 2. Fail-closed negative guards
            let oversized = Data(repeating: 0x20, count: CompiledModelCatalog.maxPayloadBytes + 1)
            do {
                _ = try CompiledModelCatalog.compile(from: oversized)
                check(false, "Oversized catalog payload must be rejected")
            } catch let err as ModelCatalogValidationError {
                if case .payloadTooLarge = err { check(true, "Oversized rejected") } else { check(false, "Expected payloadTooLarge, got \(err)") }
            }

            do {
                _ = try CompiledModelCatalog.compile(from: Data("{not-json".utf8))
                check(false, "Corrupt JSON must be rejected")
            } catch let err as ModelCatalogValidationError {
                if case .invalidJSON = err { check(true, "Corrupt JSON rejected") } else { check(false, "Expected invalidJSON, got \(err)") }
            }

            func mutateCatalogJSON(_ mutate: (inout [String: Any]) -> Void) throws -> Data {
                var obj = try JSONSerialization.jsonObject(with: EmbeddedPricingCatalog.rawJSONData) as! [String: Any]
                mutate(&obj)
                return try JSONSerialization.data(withJSONObject: obj)
            }

            // Future schema version > 1
            let futureVerData = try mutateCatalogJSON { $0["version"] = 2 }
            do {
                _ = try CompiledModelCatalog.compile(from: futureVerData)
                check(false, "Future version 2 must be rejected")
            } catch let err as ModelCatalogValidationError {
                check(err == .unsupportedVersion(2), "Expected unsupportedVersion(2), got \(err)")
            }

            // Revision downgrade < embedded
            let oldRevData = try mutateCatalogJSON { $0["revision"] = active.revision - 1 }
            do {
                _ = try CompiledModelCatalog.compile(from: oldRevData, minimumRevision: active.revision)
                check(false, "Lower revision must be rejected")
            } catch let err as ModelCatalogValidationError {
                if case .revisionTooOld = err { check(true, "Lower revision rejected") } else { check(false, "Expected revisionTooOld, got \(err)") }
            }

            // Negative rate
            let negRateData = try mutateCatalogJSON { obj in
                var rules = obj["rules"] as! [[String: Any]]
                var r0 = rules[0]
                var price = r0["price"] as! [String: Any]
                price["inputPerMillion"] = -1.0
                r0["price"] = price
                rules[0] = r0
                obj["rules"] = rules
            }
            do {
                _ = try CompiledModelCatalog.compile(from: negRateData)
                check(false, "Negative rate must be rejected")
            } catch let err as ModelCatalogValidationError {
                if case .invalidPrice = err { check(true, "Negative rate rejected") } else { check(false, "Expected invalidPrice, got \(err)") }
            }

            // Unsafe modelEnum value
            let badEnumData = try mutateCatalogJSON { obj in
                var enums = obj["modelEnums"] as! [String: Any]
                enums["9999"] = "Bad\nModel;Inject"
                obj["modelEnums"] = enums
            }
            do {
                _ = try CompiledModelCatalog.compile(from: badEnumData)
                check(false, "Unsafe modelEnum must be rejected")
            } catch let err as ModelCatalogValidationError {
                if case .invalidModelEnum = err { check(true, "Unsafe modelEnum rejected") } else { check(false, "Expected invalidModelEnum, got \(err)") }
            }

            // Parity self-check failure (tampered Helium price disagrees with parityCases)
            let tamperedRateData = try mutateCatalogJSON { obj in
                var rules = obj["rules"] as! [[String: Any]]
                for idx in rules.indices where (rules[idx]["id"] as? String) == "gemini-4-helium" {
                    var price = rules[idx]["price"] as! [String: Any]
                    price["inputPerMillion"] = 9.99
                    rules[idx]["price"] = price
                }
                obj["rules"] = rules
            }
            do {
                _ = try CompiledModelCatalog.compile(from: tamperedRateData)
                check(false, "Tampered price contradicting parityCases must be rejected")
            } catch let err as ModelCatalogValidationError {
                if case .parityCheckFailed = err { check(true, "Parity mismatch rejected") } else { check(false, "Expected parityCheckFailed, got \(err)") }
            }

            // Missing or empty required normalization fields must be rejected fail-closed (Finding 5 parity)
            let missingTrailing = try mutateCatalogJSON { $0.removeValue(forKey: "trailingNoise") }
            do {
                _ = try CompiledModelCatalog.compile(from: missingTrailing)
                check(false, "Missing trailingNoise must be rejected")
            } catch let err as ModelCatalogValidationError {
                if case .invalidJSON = err { check(true, "Missing trailingNoise rejected") } else { check(false, "Expected invalidJSON, got \(err)") }
            }
            let emptyLeading = try mutateCatalogJSON { $0["leadingNoise"] = [] }
            do {
                _ = try CompiledModelCatalog.compile(from: emptyLeading)
                check(false, "Empty leadingNoise must be rejected in production catalog")
            } catch let err as ModelCatalogValidationError {
                if case .invalidJSON = err { check(true, "Empty leadingNoise rejected") } else { check(false, "Expected invalidJSON, got \(err)") }
            }
            let emptyCodenames = try mutateCatalogJSON { $0["gemini4Codenames"] = [:] }
            do {
                _ = try CompiledModelCatalog.compile(from: emptyCodenames)
                check(false, "Empty gemini4Codenames must be rejected in production catalog")
            } catch let err as ModelCatalogValidationError {
                if case .invalidJSON = err { check(true, "Empty gemini4Codenames rejected") } else { check(false, "Expected invalidJSON, got \(err)") }
            }
            let emptyKeywords = try mutateCatalogJSON { $0["gemini4Keywords"] = ["  "] }
            do {
                _ = try CompiledModelCatalog.compile(from: emptyKeywords)
                check(false, "Whitespace-only gemini4Keywords must be rejected")
            } catch let err as ModelCatalogValidationError {
                if case .invalidJSON = err { check(true, "Invalid gemini4Keywords rejected") } else { check(false, "Expected invalidJSON, got \(err)") }
            }
            let nullKeywords = try mutateCatalogJSON { $0["gemini4Keywords"] = NSNull() }
            do {
                _ = try CompiledModelCatalog.compile(from: nullKeywords)
                check(false, "Explicit null gemini4Keywords must be rejected identically to Plugin")
            } catch let err as ModelCatalogValidationError {
                if case .invalidJSON = err { check(true, "Explicit null gemini4Keywords rejected") } else { check(false, "Expected invalidJSON, got \(err)") }
            }
            let nullRevision = try mutateCatalogJSON { $0["revision"] = NSNull() }
            do {
                _ = try CompiledModelCatalog.compile(from: nullRevision)
                check(false, "Explicit null revision must be rejected identically to Plugin")
            } catch let err as ModelCatalogValidationError {
                if case .invalidJSON = err { check(true, "Explicit null revision rejected") } else { check(false, "Expected invalidJSON, got \(err)") }
            }
            // Missing optional gemini4Keywords (key omitted, not null) must still derive defaults cleanly
            let omittedKeywords = try mutateCatalogJSON { $0.removeValue(forKey: "gemini4Keywords") }
            let compiledOmittedKeywords = try CompiledModelCatalog.compile(from: omittedKeywords)
            check(compiledOmittedKeywords.gemini4Keywords.contains("helium"),
                  "Omitted gemini4Keywords derives defaults cleanly while explicit null is rejected")

            // 3. Hot-swap, pinned snapshot consistency, enum correction re-enrichment, and evidenceRevision bump
            let registry = ModelCatalogRegistry()
            let snapV2 = registry.current
            let v3Data = try mutateCatalogJSON { obj in
                obj["revision"] = snapV2.revision + 1
                var keywords = obj["gemini4Keywords"] as! [String]
                keywords.append("krypton")
                obj["gemini4Keywords"] = keywords
                var codenames = obj["gemini4Codenames"] as! [String: Any]
                codenames["krypton"] = "gemini 4 krypton"
                codenames["gemini krypton"] = "gemini 4 krypton"
                obj["gemini4Codenames"] = codenames
                var enums = obj["modelEnums"] as! [String: Any]
                enums["1559"] = "Gemini Krypton (XHigh)"
                obj["modelEnums"] = enums
                var families = obj["routingFamilies"] as! [[String: Any]]
                families.append([
                    "family": "gemini-4-krypton",
                    "label": "Gemini Krypton",
                    "tierGroup": "gemini",
                    "familyRank": 430,
                    "reasoningByDefault": true,
                    "matchKeys": ["gemini 4 krypton", "gemini krypton"],
                    "orchestratorShortKeys": ["krypton"],
                ])
                obj["routingFamilies"] = families
                var rules = obj["rules"] as! [[String: Any]]
                rules.insert([
                    "id": "gemini-4-krypton",
                    "match": ["anyContains": ["gemini 4 krypton", "gemini krypton"]],
                    "price": ["inputPerMillion": 2.5, "cacheReadPerMillion": 0.125, "outputPerMillion": 12.5],
                ], at: 0)
                obj["rules"] = rules
                var cases = obj["parityCases"] as! [[String: Any]]
                cases.append([
                    "model": "gemini-krypton-xhigh",
                    "at": "2026-12-19T00:00:00Z",
                    "input": 2.5,
                    "cacheRead": 0.125,
                    "output": 12.5,
                ])
                obj["parityCases"] = cases
            }

            let snapV3 = try registry.applyCatalogData(v3Data)
            check(snapV3 != nil && snapV3!.revision == snapV2.revision + 1 && snapV3!.generation > snapV2.generation,
                  "Registry hot-swaps valid higher revision and bumps generation")

            // Pinned snapshot prevents tearing: v2 snapshot still treats krypton as unpriced & non-Gemini4 even after registry moved to v3
            let kryptonRec = TranscriptRecord(
                timestamp: now,
                model: "gemini-krypton-xhigh",
                inputTokens: 1_000_000,
                cacheReadTokens: 0,
                outputTokens: 0,
                conversationId: "conv-krypton"
            )
            let agg = UsageAggregator(pricing: PricingCatalog(catalog: snapV2))
            let repV2 = agg.aggregate(records: [kryptonRec], conversationCount: 1, now: now, catalog: snapV2)
            let repV3 = agg.aggregate(records: [kryptonRec], conversationCount: 1, now: now, catalog: snapV3!)
            check(repV2.today.hasUnpricedModels && repV2.today.estimatedCostUSD == 0,
                  "Pinned v2 snapshot keeps krypton unpriced without tearing")
            check(!repV3.today.hasUnpricedModels && abs(repV3.today.estimatedCostUSD - 2.5) < 1e-9 && abs(repV3.today.geminiCostUSD - 2.5) < 1e-9,
                  "v3 snapshot prices krypton and counts it in Gemini quota bucket")

            // Routing evidenceRevision incorporates catalog generation
            let revV2 = repV2.sessionRoutingHealth["conv-krypton"]?.evidenceRevision ?? ""
            let revV3 = repV3.sessionRoutingHealth["conv-krypton"]?.evidenceRevision ?? ""
            check(revV2.contains("|c\(snapV2.generation)") && revV3.contains("|c\(snapV3!.generation)") && revV2 != revV3,
                  "Routing evidenceRevision bumps with catalog generation")

            // Orchestrator enum correction re-enrichment via nominalModels (Finding 2)
            let orchRec = TranscriptRecord(
                timestamp: now,
                model: "Orchestrator",
                inputTokens: 1000,
                cacheReadTokens: 2000,
                outputTokens: 300,
                conversationId: "conv-orch-fix"
            )
            let genRow = ConversationGenMetadataRow(
                idx: 0,
                inputTokens: 1000,
                cacheReadTokens: 2000,
                outputTokens: 300,
                thinkingTokens: 100,
                thinkingState: .positive,
                modelEnum: 1559
            )
            let enrichedV2 = ConversationTelemetryReader.enrichRecordsWithEvidence(
                [orchRec],
                with: [genRow],
                pricing: PricingCatalog(catalog: snapV2),
                resolveModels: true,
                nominalModels: ["Orchestrator"]
            )
            check(enrichedV2.records[0].model == "Gemini Helium (XHigh)",
                  "v2 resolves enum 1559 for Orchestrator to Gemini Helium (XHigh)")
            // Pass already-enriched records with original nominalModels under v3 -> must update to corrected mapping
            let enrichedV3 = ConversationTelemetryReader.enrichRecordsWithEvidence(
                enrichedV2.records,
                with: [genRow],
                pricing: PricingCatalog(catalog: snapV3!),
                resolveModels: true,
                nominalModels: ["Orchestrator"]
            )
            check(enrichedV3.records[0].model == "Gemini Krypton (XHigh)",
                  "v3 re-resolves previously enriched Orchestrator via nominalModels when enum mapping changes")

            // Original concrete Level 3 model must stay immutable even if DB enum disagrees
            let concreteRec = TranscriptRecord(
                timestamp: now,
                model: "gemini-4-neon-xhigh",
                inputTokens: 1000,
                cacheReadTokens: 2000,
                outputTokens: 300,
                conversationId: "conv-concrete"
            )
            let enrichedConcrete = ConversationTelemetryReader.enrichRecordsWithEvidence(
                [concreteRec],
                with: [genRow],
                pricing: PricingCatalog(catalog: snapV3!),
                resolveModels: true,
                nominalModels: ["gemini-4-neon-xhigh"]
            )
            check(enrichedConcrete.records[0].model == "gemini-4-neon-xhigh",
                  "Original concrete Level 3 model remains protected during re-enrichment")

            // Priced->unpriced protection on nominal re-resolution (Finding 1):
            // If enum 1559 is later mapped to an unpriced Level 3 name, already-priced Gemini Helium must NOT be overwritten.
            let v4UnpricedEnumData = try mutateCatalogJSON { obj in
                obj["revision"] = snapV3!.revision + 1
                var enums = obj["modelEnums"] as! [String: Any]
                enums["1559"] = "Gemini UnpricedFuture (XHigh)"
                obj["modelEnums"] = enums
            }
            let snapV4Unpriced = try registry.applyCatalogData(v4UnpricedEnumData)!
            let enrichedProtected = ConversationTelemetryReader.enrichRecordsWithEvidence(
                enrichedV2.records,
                with: [genRow],
                pricing: PricingCatalog(catalog: snapV4Unpriced),
                resolveModels: true,
                nominalModels: ["Orchestrator"]
            )
            check(enrichedProtected.records[0].model == "Gemini Helium (XHigh)",
                  "Nominal re-enrichment must never downgrade an already-priced Level 3 model to an unpriced candidate")
        }

        runner.runCase("Dynamic Catalog T3 (S2/S3): PricingCatalogUpdater allowlist, ETag/304, backoff, symlink/futureVersion safety, single-flight, and live TranscriptIndex re-enrichment") {
            func awaitSync<T: Sendable>(_ op: @escaping @Sendable () async -> T) -> T {
                let sem = DispatchSemaphore(value: 0)
                let box = Mutex<T?>(nil)
                Task.detached {
                    let value = await op()
                    box.withLock { $0 = value }
                    sem.signal()
                }
                sem.wait()
                return box.withLock { $0! }
            }

            func mutateCatalogJSON(_ mutate: (inout [String: Any]) -> Void) throws -> Data {
                var obj = try JSONSerialization.jsonObject(with: EmbeddedPricingCatalog.rawJSONData) as! [String: Any]
                mutate(&obj)
                return try JSONSerialization.data(withJSONObject: obj)
            }

            func makeCatalogData(revision: Int, enum1888Label: String, xenonIncluded: Bool) throws -> Data {
                try mutateCatalogJSON { obj in
                    obj["revision"] = revision
                    var keywords = obj["gemini4Keywords"] as! [String]
                    keywords.append("krypton")
                    if xenonIncluded { keywords.append("xenon") }
                    obj["gemini4Keywords"] = keywords

                    var codenames = obj["gemini4Codenames"] as! [String: Any]
                    codenames["krypton"] = "gemini 4 krypton"
                    codenames["gemini krypton"] = "gemini 4 krypton"
                    if xenonIncluded {
                        codenames["xenon"] = "gemini 4 xenon"
                        codenames["gemini xenon"] = "gemini 4 xenon"
                    }
                    obj["gemini4Codenames"] = codenames

                    var enums = obj["modelEnums"] as! [String: Any]
                    enums["1888"] = enum1888Label
                    obj["modelEnums"] = enums

                    var families = obj["routingFamilies"] as! [[String: Any]]
                    families.append([
                        "family": "gemini-4-krypton",
                        "label": "Gemini Krypton",
                        "tierGroup": "gemini",
                        "familyRank": 430,
                        "reasoningByDefault": true,
                        "matchKeys": ["gemini 4 krypton", "gemini krypton"],
                        "orchestratorShortKeys": ["krypton"],
                    ])
                    if xenonIncluded {
                        families.append([
                            "family": "gemini-4-xenon",
                            "label": "Gemini Xenon",
                            "tierGroup": "gemini",
                            "familyRank": 440,
                            "reasoningByDefault": true,
                            "matchKeys": ["gemini 4 xenon", "gemini xenon"],
                            "orchestratorShortKeys": ["xenon"],
                        ])
                    }
                    obj["routingFamilies"] = families

                    var rules = obj["rules"] as! [[String: Any]]
                    rules.insert([
                        "id": "gemini-4-krypton",
                        "match": ["anyContains": ["gemini 4 krypton", "gemini krypton"]],
                        "price": ["inputPerMillion": 2.5, "cacheReadPerMillion": 0.125, "outputPerMillion": 12.5],
                    ], at: 0)
                    if xenonIncluded {
                        rules.insert([
                            "id": "gemini-4-xenon",
                            "match": ["anyContains": ["gemini 4 xenon", "gemini xenon"]],
                            "price": ["inputPerMillion": 3.0, "cacheReadPerMillion": 0.15, "outputPerMillion": 15.0],
                        ], at: 0)
                    }
                    obj["rules"] = rules
                }
            }

            // 1. Trusted URL & redirect allowlist
            check(PricingCatalogUpdater.isTrustedCatalogURL(PricingCatalogUpdater.defaultSourceURL),
                  "Default raw.githubusercontent.com HTTPS URL is trusted")
            check(!PricingCatalogUpdater.isTrustedCatalogURL(URL(string: "http://raw.githubusercontent.com/a/b")!),
                  "Plain HTTP rejected")
            check(!PricingCatalogUpdater.isTrustedCatalogURL(URL(string: "https://evil.example.com/pricing.json")!),
                  "Untrusted host rejected")
            check(!PricingCatalogUpdater.isTrustedCatalogURL(URL(string: "https://user@raw.githubusercontent.com/a/b")!),
                  "URL with userinfo rejected")
            check(!PricingCatalogUpdater.isTrustedCatalogURL(URL(string: "https://raw.githubusercontent.com:8443/a/b")!),
                  "Non-443 port rejected")
            check(PricingCatalogUpdater.shouldFollowRedirect(to: PricingCatalogUpdater.defaultSourceURL, hopCount: 2),
                  "Trusted redirect under hop limit allowed")
            check(!PricingCatalogUpdater.shouldFollowRedirect(to: PricingCatalogUpdater.defaultSourceURL, hopCount: 3),
                  "Redirect exceeding maxRedirects rejected")
            check(!PricingCatalogUpdater.shouldFollowRedirect(to: URL(string: "https://attacker.test/x")!, hopCount: 0),
                  "Redirect to untrusted host rejected")

            let untrustedRejected = awaitSync {
                do {
                    _ = try await PricingCatalogUpdater.defaultFetchTransport(
                        url: URL(string: "https://evil.example.com/pricing.json")!,
                        etag: nil,
                        timeout: 2.0
                    )
                    return false
                } catch let err as PricingCatalogFetchError {
                    if case .untrustedURL = err { return true }
                    return false
                } catch {
                    return false
                }
            }
            check(untrustedRejected, "defaultFetchTransport rejects untrusted URL before network I/O")

            let fm = FileManager.default
            let tmp = fm.temporaryDirectory
                .appendingPathComponent("selftest-catalog-t3-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            let baseRev = ModelCatalogRegistry().embedded.revision
            let revNextData = try makeCatalogData(revision: baseRev + 1, enum1888Label: "Gemini Krypton (XHigh)", xenonIncluded: false)
            let revFixData = try makeCatalogData(revision: baseRev + 2, enum1888Label: "Gemini Xenon (XHigh)", xenonIncluded: true)

            // 2. 200 hot-update -> 0600 cache -> TTL skip -> 304 ETag preserve -> restart recovery
            let cacheURL = tmp.appendingPathComponent("cache/usage-monitor-pricing-catalog-v1.json")
            let reg1 = ModelCatalogRegistry()
            let t0 = Date(timeIntervalSince1970: 1_797_700_000)

            let mockCalls = Mutex<[(etag: String?, response: CatalogHTTPResponse)]>([])
            let nextResponse = Mutex<CatalogHTTPResponse>(
                CatalogHTTPResponse(statusCode: 200, data: revNextData, etag: "\"etag-rev-next\"")
            )
            let updater1 = PricingCatalogUpdater(
                cacheURL: cacheURL,
                registry: reg1,
                transport: { _, etag, _ in
                    let resp = nextResponse.withLock { $0 }
                    mockCalls.withLock { $0.append((etag, resp)) }
                    return resp
                }
            )

            let updated1 = awaitSync { await updater1.refreshIfStale(now: t0) }
            check(updated1, "Initial 200 higher revision hot-updates registry")
            check(reg1.current.revision == baseRev + 1 && reg1.current.modelEnums[1888] == "Gemini Krypton (XHigh)",
                  "Registry activated new revision and model enum")

            // Verify 0600 permissions on cache file
            var cacheSt = stat()
            check(Darwin.lstat(cacheURL.path, &cacheSt) == 0 && (cacheSt.st_mode & 0o777) == 0o600,
                  "Pricing catalog cache file written atomically with 0600 permissions")

            // Within 12h TTL: must skip transport
            let skippedTTL = awaitSync { await updater1.refreshIfStale(now: t0.addingTimeInterval(3600)) }
            check(!skippedTTL && mockCalls.withLock { $0.count } == 1,
                  "Refresh within 12h TTL skips network transport")

            // After 12h TTL: sends If-None-Match and handles 304 Not Modified
            nextResponse.withLock { $0 = CatalogHTTPResponse(statusCode: 304, data: Data(), etag: "\"etag-rev-next\"") }
            let after304 = awaitSync { await updater1.refreshIfStale(now: t0.addingTimeInterval(13 * 3600)) }
            check(!after304 && mockCalls.withLock { $0.count } == 2 && mockCalls.withLock { $0.last?.etag } == "\"etag-rev-next\"",
                  "304 sends cached ETag and keeps catalog unchanged")

            // Immediately after 304: TTL reset so 1h later skips again
            let skippedAfter304 = awaitSync { await updater1.refreshIfStale(now: t0.addingTimeInterval(14 * 3600)) }
            check(!skippedAfter304 && mockCalls.withLock { $0.count } == 2,
                  "304 refreshes TTL timestamp")

            // Restart recovery: brand new registry loads revNext from disk cache synchronously
            let regRestart = ModelCatalogRegistry()
            let updaterRestart = PricingCatalogUpdater(cacheURL: cacheURL, registry: regRestart)
            let loadedFromDisk = updaterRestart.loadCachedCatalogIfNewer(now: t0.addingTimeInterval(14 * 3600))
            check(loadedFromDisk && regRestart.current.revision == baseRev + 1 && regRestart.current.modelEnums[1888] == "Gemini Krypton (XHigh)",
                  "Cold restart restores newer revision synchronously from disk cache")

            // 2b. Same-revision conflicting remote payload must NOT overwrite cache or ETag (Finding 2)
            let revConflictData = try makeCatalogData(revision: baseRev + 1, enum1888Label: "Gemini Conflict (XHigh)", xenonIncluded: false)
            nextResponse.withLock {
                $0 = CatalogHTTPResponse(statusCode: 200, data: revConflictData, etag: "\"etag-conflict\"")
            }
            let conflictApplied = awaitSync { await updater1.refreshIfStale(force: true, now: t0.addingTimeInterval(26 * 3600)) }
            check(!conflictApplied && reg1.current.modelEnums[1888] == "Gemini Krypton (XHigh)",
                  "Same-revision conflicting payload rejected in memory")
            let regRestartAfterConflict = ModelCatalogRegistry()
            let updaterAfterConflict = PricingCatalogUpdater(cacheURL: cacheURL, registry: regRestartAfterConflict)
            check(updaterAfterConflict.loadCachedCatalogIfNewer(now: t0.addingTimeInterval(27 * 3600))
                  && regRestartAfterConflict.current.modelEnums[1888] == "Gemini Krypton (XHigh)",
                  "Same-revision conflicting payload never poisoned disk cache across restart")

            // Same-revision canonically identical payload (different formatting/whitespace) succeeds as no-op and updates ETag
            let prettyRevNextObj = try JSONSerialization.jsonObject(with: revNextData)
            let prettyRevNextData = try JSONSerialization.data(withJSONObject: prettyRevNextObj, options: [.prettyPrinted])
            nextResponse.withLock {
                $0 = CatalogHTTPResponse(statusCode: 200, data: prettyRevNextData, etag: "\"etag-rev-next-pretty\"")
            }
            let sameCanonicalNoop = awaitSync { await updater1.refreshIfStale(force: true, now: t0.addingTimeInterval(28 * 3600)) }
            check(!sameCanonicalNoop && reg1.current.modelEnums[1888] == "Gemini Krypton (XHigh)",
                  "Same-revision canonically identical payload is a safe no-op")
            nextResponse.withLock { $0 = CatalogHTTPResponse(statusCode: 304, data: Data(), etag: "\"etag-rev-next-pretty\"") }
            _ = awaitSync { await updater1.refreshIfStale(force: true, now: t0.addingTimeInterval(29 * 3600)) }
            check(mockCalls.withLock { $0.last?.etag } == "\"etag-rev-next-pretty\"",
                  "Same-revision canonically identical no-op updates cached ETag")

            // 3. Stale disk cache (revision < embedded) loses to newer embedded catalog
            let staleCacheURL = tmp.appendingPathComponent("stale-cache.json")
            let oldRevData = try mutateCatalogJSON { $0["revision"] = max(0, baseRev - 1) }
            let staleEnv = PricingCatalogCacheEnvelope(
                version: 1,
                revision: max(0, baseRev - 1),
                fetchedAt: t0,
                etag: "\"etag-old\"",
                sourceURL: PricingCatalogUpdater.defaultSourceURL.absoluteString,
                catalogJSON: String(data: oldRevData, encoding: .utf8)!
            )
            let staleEncoder = JSONEncoder()
            staleEncoder.dateEncodingStrategy = .iso8601
            try staleEncoder.encode(staleEnv).write(to: staleCacheURL)
            let regEmbeddedWins = ModelCatalogRegistry()
            let updaterStale = PricingCatalogUpdater(cacheURL: staleCacheURL, registry: regEmbeddedWins)
            check(!updaterStale.loadCachedCatalogIfNewer(now: t0) && regEmbeddedWins.current.revision == baseRev,
                  "Newer embedded catalog beats stale disk cache")

            // 4. Fail-closed remote rejection + 15m failure backoff
            let backoffCacheURL = tmp.appendingPathComponent("backoff-cache.json")
            let regBackoff = ModelCatalogRegistry()
            let failCallCount = Mutex<Int>(0)
            let failUpdater = PricingCatalogUpdater(
                cacheURL: backoffCacheURL,
                registry: regBackoff,
                transport: { _, _, _ in
                    failCallCount.withLock { $0 += 1 }
                    return CatalogHTTPResponse(statusCode: 200, data: Data("{corrupt".utf8), etag: nil)
                }
            )
            check(!awaitSync { await failUpdater.refreshIfStale(now: t0) }, "Corrupt remote payload rejected")
            check(regBackoff.current.revision == baseRev && !fm.fileExists(atPath: backoffCacheURL.path),
                  "Corrupt remote payload leaves registry and disk untouched")
            check(!awaitSync { await failUpdater.refreshIfStale(now: t0.addingTimeInterval(5 * 60)) },
                  "Failure within 15m backoff skips transport")
            check(failCallCount.withLock { $0 } == 1, "Backoff prevented extra call at +5m")
            check(!awaitSync { await failUpdater.refreshIfStale(now: t0.addingTimeInterval(16 * 60)) },
                  "After 15m backoff retries transport")
            check(failCallCount.withLock { $0 } == 2, "Retry occurred after 15m backoff elapsed")

            // 5. Symlink cache refusal & futureVersion read-only preservation
            let victimURL = tmp.appendingPathComponent("victim.txt")
            try "DO-NOT-TOUCH".write(to: victimURL, atomically: true, encoding: .utf8)
            let symCacheURL = tmp.appendingPathComponent("sym-cache.json")
            try fm.createSymbolicLink(at: symCacheURL, withDestinationURL: victimURL)
            let regSym = ModelCatalogRegistry()
            let symUpdater = PricingCatalogUpdater(
                cacheURL: symCacheURL,
                registry: regSym,
                transport: { _, _, _ in CatalogHTTPResponse(statusCode: 200, data: revNextData, etag: "\"e\"") }
            )
            check(!symUpdater.loadCachedCatalogIfNewer(now: t0), "Symlink cache refused on load")
            check(awaitSync { await symUpdater.refreshIfStale(now: t0) } && regSym.current.revision == baseRev + 1,
                  "Symlink cache still allows safe in-memory update")
            let victimAfter = try String(contentsOf: victimURL, encoding: .utf8)
            check(victimAfter == "DO-NOT-TOUCH",
                  "Symlink cache target never overwritten")

            let futureCacheURL = tmp.appendingPathComponent("future-cache.json")
            let futurePayload = #"{"version":99,"revision":999,"fetchedAt":"2026-12-20T00:00:00Z","sourceURL":"https://raw.githubusercontent.com/x","catalogJSON":"{}"}"#
            try futurePayload.write(to: futureCacheURL, atomically: true, encoding: .utf8)
            let regFuture = ModelCatalogRegistry()
            let futureUpdater = PricingCatalogUpdater(
                cacheURL: futureCacheURL,
                registry: regFuture,
                transport: { _, _, _ in CatalogHTTPResponse(statusCode: 200, data: revNextData, etag: "\"e\"") }
            )
            check(!futureUpdater.loadCachedCatalogIfNewer(now: t0), "Future-version cache returns false on load")
            check(awaitSync { await futureUpdater.refreshIfStale(now: t0) } && regFuture.current.revision == baseRev + 1,
                  "Future-version disk cache allows in-memory update")
            let futureAfter = try String(contentsOf: futureCacheURL, encoding: .utf8)
            check(futureAfter == futurePayload,
                  "Future-version cache file preserved read-only on disk")

            // 6. Single-flight guard: concurrent refreshes invoke transport once
            let sfCalls = Mutex<Int>(0)
            let regSF = ModelCatalogRegistry()
            let sfUpdater = PricingCatalogUpdater(
                cacheURL: tmp.appendingPathComponent("sf-cache.json"),
                registry: regSF,
                transport: { _, _, _ in
                    sfCalls.withLock { $0 += 1 }
                    try? await Task.sleep(for: .milliseconds(80))
                    return CatalogHTTPResponse(statusCode: 200, data: revNextData, etag: "\"sf\"")
                }
            )
            let sfResults = awaitSync {
                async let a = sfUpdater.refreshIfStale(now: t0)
                async let b = sfUpdater.refreshIfStale(now: t0)
                return await [a, b]
            }
            check(sfCalls.withLock { $0 } == 1 && sfResults.filter { $0 }.count == 1,
                  "Single-flight allows only one concurrent network fetch")

            // 7. End-to-end TranscriptIndex + UsageLedger + UsageAggregator re-enrichment on catalog hot-swap
            let e2eDir = tmp.appendingPathComponent("e2e", isDirectory: true)
            let brainDir = e2eDir.appendingPathComponent("brain", isDirectory: true)
            let convDir = e2eDir.appendingPathComponent("conversations", isDirectory: true)
            let ledgerURL = e2eDir.appendingPathComponent("ledger.json")
            let cid = "conv-t3-hotupdate"
            let logsDir = brainDir.appendingPathComponent("\(cid)/.system_generated/logs", isDirectory: true)
            try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: convDir, withIntermediateDirectories: true)

            let ts1 = "2026-12-20T08:00:00Z"
            let ts2 = "2026-12-20T08:01:00Z"
            let transcriptContent = """
            {"created_at":"\(ts1)","model":"Orchestrator","input_tokens":100000,"cache_read_tokens":200000,"output_tokens":5000}
            {"created_at":"\(ts2)","model":"gemini-krypton-xhigh","input_tokens":1000000,"cache_read_tokens":0,"output_tokens":0}
            """ + "\n"
            try transcriptContent.write(to: logsDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

            // Build synthetic SQLite gen_metadata with enum 1888 for turn 1 & turn 2
            func encVarint(_ val: UInt64) -> [UInt8] {
                var v = val
                var out: [UInt8] = []
                while true {
                    let b = UInt8(v & 0x7F)
                    v >>= 7
                    if v != 0 { out.append(b | 0x80) } else { out.append(b); break }
                }
                return out
            }
            func pbV(_ field: UInt64, _ val: UInt64) -> [UInt8] { encVarint((field << 3) | 0) + encVarint(val) }
            func pbB(_ field: UInt64, _ bytes: [UInt8]) -> [UInt8] { encVarint((field << 3) | 2) + encVarint(UInt64(bytes.count)) + bytes }
            func genRowBlob(enumId: UInt64, input: UInt64, cache: UInt64, output: UInt64) -> Data {
                let usage = pbV(1, enumId) + pbV(2, input) + pbV(3, output) + (cache > 0 ? pbV(5, cache) : []) + pbV(9, 100)
                let chat = pbV(3, enumId) + pbB(4, usage)
                return Data(pbB(1, chat))
            }

            let dbPath = convDir.appendingPathComponent("\(cid).db")
            var db: OpaquePointer?
            check(sqlite3_open(dbPath.path, &db) == SQLITE_OK, "Open T3 e2e conversation DB")
            check(sqlite3_exec(db, "CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);", nil, nil, nil) == SQLITE_OK, "Create gen_metadata")
            let blobs = [
                genRowBlob(enumId: 1888, input: 100_000, cache: 200_000, output: 5_000),
                genRowBlob(enumId: 1888, input: 1_000_000, cache: 0, output: 0),
            ]
            for (idx, blob) in blobs.enumerated() {
                var stmt: OpaquePointer?
                check(sqlite3_prepare_v2(db, "INSERT INTO gen_metadata (idx, data, size) VALUES (?, ?, ?);", -1, &stmt, nil) == SQLITE_OK, "Prepare gen row")
                sqlite3_bind_int(stmt, 1, Int32(idx))
                blob.withUnsafeBytes { raw in
                    _ = sqlite3_bind_blob(stmt, 2, raw.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
                sqlite3_bind_int(stmt, 3, Int32(blob.count))
                check(sqlite3_step(stmt) == SQLITE_DONE, "Insert gen row")
                sqlite3_finalize(stmt)
            }
            sqlite3_close(db)

            let e2eReg = ModelCatalogRegistry()
            let e2eNow = ISO8601DateParser.parse("2026-12-20T08:05:00Z")!
            let e2eIndex = TranscriptIndex(
                sources: [TranscriptSource(brainDirectory: brainDir, conversationsDirectory: convDir)],
                ledgerURL: ledgerURL
            )
            let e2eAgg = UsageAggregator()

            // Pass 1 (embedded rev): enum 1888 unknown -> Turn 1 stays Orchestrator, Turn 2 unpriced
            let snap1 = e2eReg.current
            let scan1 = e2eIndex.refreshDetailed(now: e2eNow, catalog: snap1)!
            let ev1 = e2eIndex.telemetryEvidenceSnapshot()
            let rep1 = e2eAgg.aggregate(
                records: scan1.records,
                conversationCount: scan1.conversationCount,
                now: e2eNow,
                evidenceByConversationId: ev1.byConversationId,
                evidenceRevision: ev1.revision,
                catalog: snap1
            )
            check(scan1.records.contains { $0.model == "Orchestrator" }, "Pass 1 keeps Orchestrator when enum 1888 unknown")
            check(rep1.today.hasUnpricedModels, "Pass 1 reports unpriced models for unknown Krypton")
            let revToken1 = rep1.sessionRoutingHealth[cid]?.evidenceRevision ?? ""

            // Pass 2: hot-update to rev+1 (WITHOUT modifying transcript or DB files!)
            let snap2 = try e2eReg.applyCatalogData(revNextData)!
            let scan2 = e2eIndex.refreshDetailed(now: e2eNow.addingTimeInterval(5), catalog: snap2)!
            let ev2 = e2eIndex.telemetryEvidenceSnapshot()
            let rep2 = e2eAgg.aggregate(
                records: scan2.records,
                conversationCount: scan2.conversationCount,
                now: e2eNow.addingTimeInterval(5),
                evidenceByConversationId: ev2.byConversationId,
                evidenceRevision: ev2.revision,
                catalog: snap2
            )
            let turn1Pass2 = scan2.records.first { $0.inputTokens == 100_000 }
            let turn2Pass2 = scan2.records.first { $0.inputTokens == 1_000_000 }
            check(turn1Pass2?.model == "Gemini Krypton (XHigh)",
                  "Pass 2 re-enriches Orchestrator via unchanged DB when catalogGeneration advances")
            check(turn2Pass2?.model == "gemini-krypton-xhigh",
                  "Pass 2 preserves original Level 3 transcript model")
            check(!rep2.today.hasUnpricedModels && rep2.today.estimatedCostUSD > 2.5,
                  "Pass 2 eliminates unpriced warning and prices both turns")
            let revToken2 = rep2.sessionRoutingHealth[cid]?.evidenceRevision ?? ""
            check(revToken2 != revToken1 && revToken2.contains("|c\(snap2.generation)"),
                  "Pass 2 bumps routing evidenceRevision with new catalog generation")

            // Pass 3: hot-update to rev+2 correcting enum 1888 -> Gemini Xenon (XHigh) (still unchanged DB & transcript!)
            let snap3 = try e2eReg.applyCatalogData(revFixData)!
            let scan3 = e2eIndex.refreshDetailed(now: e2eNow.addingTimeInterval(10), catalog: snap3)!
            e2eIndex.flushLedger()
            let turn1Pass3 = scan3.records.first { $0.inputTokens == 100_000 }
            let turn2Pass3 = scan3.records.first { $0.inputTokens == 1_000_000 }
            check(turn1Pass3?.model == "Gemini Xenon (XHigh)",
                  "Pass 3 re-resolves Orchestrator turn from nominalModels to corrected enum mapping")
            check(turn2Pass3?.model == "gemini-krypton-xhigh",
                  "Pass 3 never overwrites original concrete Level 3 model")

            // Verify persisted ledger contains corrected Gemini Xenon (XHigh)
            let ledgerReload = UsageLedger(fileURL: ledgerURL).mergeAndPersist(liveByConversation: [:], now: e2eNow)
            check(ledgerReload.records.contains { $0.inputTokens == 100_000 && $0.model == "Gemini Xenon (XHigh)" },
                  "Persisted UsageLedger reflects corrected Orchestrator model via monotonic merge")
        }

        print("Summary: \(runner.passed) assertions passed, \(runner.failed) failed.")
        if runner.failed > 0 {
            exit(1)
        }
    }
}
