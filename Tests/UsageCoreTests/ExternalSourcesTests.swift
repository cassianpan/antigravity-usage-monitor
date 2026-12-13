import Darwin
import Foundation
import SQLite3
import XCTest
@testable import UsageCore

final class ExternalSourcesTests: XCTestCase {
    func testExternalSourceStoreLifecycleSymlinkSafetyAndFutureVersionGuard() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
            .appendingPathComponent("xctest-ext-sources-\(UUID().uuidString)", isDirectory: true)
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

        // 1. Fresh store is empty.
        XCTAssertTrue(store.enabledSources().isEmpty)
        XCTAssertTrue(store.snapshot().sources.isEmpty)

        // 2. Registering discovered source silently creates `.enabled` entry with calibration off.
        let fixedNow = ISO8601DateParser.parse("2026-12-13T09:00:00Z")!
        let discovered = store.registerDiscovered(
            rootPath: t3Root.path,
            label: "T3 Code",
            discoveredBy: "t3code",
            now: fixedNow
        )
        XCTAssertNotNil(discovered)
        XCTAssertEqual(discovered?.status, .enabled)
        XCTAssertEqual(discovered?.includeInQuotaCalibration, false)
        XCTAssertEqual(store.enabledSources().count, 1)
        XCTAssertEqual(store.enabledSources().first?.label, "T3 Code")
        XCTAssertTrue(store.rename(id: discovered!.id, label: "T3 Code (Work)", now: fixedNow))

        let attrs = try fm.attributesOfItem(atPath: configURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(perms & 0o777, 0o600)

        // 4. Reloading from disk preserves state.
        let reloaded = ExternalSourceStore(
            fileURL: configURL,
            excludedDefaultRoots: [defaultDesktopRoot, defaultCLIRoot]
        )
        XCTAssertEqual(reloaded.enabledSources().count, 1)
        XCTAssertEqual(reloaded.enabledSources().first?.label, "T3 Code (Work)")

        // 5. Toggle enabled & quota calibration.
        let entryId = discovered!.id
        XCTAssertTrue(reloaded.setQuotaCalibration(id: entryId, included: true, now: fixedNow))
        XCTAssertEqual(reloaded.enabledSources().first?.includeInQuotaCalibration, true)
        XCTAssertTrue(reloaded.setEnabled(id: entryId, enabled: false, now: fixedNow))
        XCTAssertTrue(reloaded.enabledSources().isEmpty)

        // Re-discovering a disabled/existing path must NOT re-enable it.
        XCTAssertNil(reloaded.registerDiscovered(rootPath: t3Root.path, label: "T3 Code", discoveredBy: "t3code", now: fixedNow))

        // 6. Removing a second discovered source suppresses future auto-discovery, unless manually added (preserving deterministic ID).
        let acpRoot = tmp.appendingPathComponent("custom-acp", isDirectory: true)
        try fm.createDirectory(at: acpRoot.appendingPathComponent("brain", isDirectory: true), withIntermediateDirectories: true)
        let discovered2 = reloaded.registerDiscovered(rootPath: acpRoot.path, label: "Custom ACP", discoveredBy: "agy-process", now: fixedNow)
        XCTAssertNotNil(discovered2)
        XCTAssertTrue(reloaded.remove(id: discovered2!.id, now: fixedNow))
        XCTAssertNil(reloaded.registerDiscovered(rootPath: acpRoot.path, label: "Custom ACP", discoveredBy: "agy-process", now: fixedNow))

        // Manual add overrides ignored list and preserves deterministic ID.
        let manualRes = reloaded.addOrUpdateManual(rootPath: acpRoot.path, label: "Custom ACP", includeInQuotaCalibration: false, now: fixedNow)
        guard case .added(let manualEntry) = manualRes else {
            return XCTFail("Expected manual add to override ignored path")
        }
        XCTAssertEqual(manualEntry.status, .enabled)
        XCTAssertEqual(manualEntry.id, discovered2?.id)

        // 7. Reject default roots & relative paths.
        if case .rejected = reloaded.addOrUpdateManual(rootPath: defaultCLIRoot.path, label: "CLI", now: fixedNow) {} else {
            XCTFail("Must reject default CLI root")
        }
        if case .rejected = reloaded.addOrUpdateManual(rootPath: "relative/path", label: "Rel", now: fixedNow) {} else {
            XCTFail("Must reject relative path")
        }

        // 8. Reject symlink targets AND symlinked ancestor directories (both on rootPath and config file ancestors).
        let realTarget = tmp.appendingPathComponent("real-target", isDirectory: true)
        try fm.createDirectory(at: realTarget, withIntermediateDirectories: true)
        let symlinkParent = tmp.appendingPathComponent("sym-parent", isDirectory: true)
        try fm.createSymbolicLink(at: symlinkParent, withDestinationURL: realTarget)
        let nestedUnderSymlink = symlinkParent.appendingPathComponent("nested-acp", isDirectory: true)
        try fm.createDirectory(at: realTarget.appendingPathComponent("nested-acp", isDirectory: true), withIntermediateDirectories: true)

        if case .rejected = reloaded.addOrUpdateManual(rootPath: symlinkParent.path, label: "Sym", now: fixedNow) {} else {
            XCTFail("Must reject direct symlink rootPath")
        }
        if case .rejected = reloaded.addOrUpdateManual(rootPath: nestedUnderSymlink.path, label: "NestedSym", now: fixedNow) {} else {
            XCTFail("Must reject rootPath with symlinked ancestor")
        }

        // Config file with symlinked ancestor directory must refuse writes (read-only / unreadable).
        let symConfigParent = tmp.appendingPathComponent("sym-config-parent", isDirectory: true)
        try fm.createSymbolicLink(at: symConfigParent, withDestinationURL: realTarget)
        let symConfigURL = symConfigParent.appendingPathComponent("sub/usage-monitor-sources-v1.json")
        let symStore = ExternalSourceStore(fileURL: symConfigURL, excludedDefaultRoots: [])
        if case .rejected = symStore.addOrUpdateManual(rootPath: t3Root.path, label: "ShouldFail", now: fixedNow) {} else {
            XCTFail("Must refuse persisting config under a symlinked parent directory")
        }
        XCTAssertFalse(fm.fileExists(atPath: realTarget.appendingPathComponent("sub/usage-monitor-sources-v1.json").path))

        // 9. Future schema version must stay untouched on disk.
        let futureURL = tmp.appendingPathComponent("future-sources.json")
        let futurePayload = #"{"version":99,"updatedAt":"2026-12-13T09:00:00Z","sources":[],"ignoredPaths":[]}"#
        try futurePayload.write(to: futureURL, atomically: true, encoding: .utf8)
        let futureStore = ExternalSourceStore(fileURL: futureURL, excludedDefaultRoots: [])
        XCTAssertTrue(futureStore.snapshot().isReadOnlyFutureVersion)
        XCTAssertNil(futureStore.registerDiscovered(rootPath: t3Root.path, label: "T3", discoveredBy: "t3code", now: fixedNow))
        XCTAssertEqual(try String(contentsOf: futureURL, encoding: .utf8), futurePayload)

        // 10. Corrupt JSON must be backed up before rebuilding.
        let corruptURL = tmp.appendingPathComponent("corrupt-sources.json")
        try "{not valid".write(to: corruptURL, atomically: true, encoding: .utf8)
        let corruptStore = ExternalSourceStore(fileURL: corruptURL, excludedDefaultRoots: [])
        _ = corruptStore.addOrUpdateManual(rootPath: t3Root.path, label: "T3", now: fixedNow)
        let files = try fm.contentsOfDirectory(atPath: tmp.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("corrupt-sources.json.corrupt-") && $0.hasSuffix(".bak") })

        // 11. Temporarily unavailable configured directory stays preserved across reload & unrelated mutation
        let offlineCfgURL = tmp.appendingPathComponent("offline-sources.json")
        let offlineDirA = tmp.appendingPathComponent("offline-dir-a", isDirectory: true)
        let offlineDirB = tmp.appendingPathComponent("offline-dir-b", isDirectory: true)
        try fm.createDirectory(at: offlineDirA, withIntermediateDirectories: true)
        try fm.createDirectory(at: offlineDirB, withIntermediateDirectories: true)
        let offlineStore1 = ExternalSourceStore(fileURL: offlineCfgURL, excludedDefaultRoots: [])
        _ = offlineStore1.addOrUpdateManual(rootPath: offlineDirA.path, label: "Offline Drive", includeInQuotaCalibration: false, now: fixedNow)
        let resB = offlineStore1.addOrUpdateManual(rootPath: offlineDirB.path, label: "Local B", includeInQuotaCalibration: false, now: fixedNow)
        guard case .added(let entryB) = resB else {
            return XCTFail("Expected added entry B")
        }

        try fm.removeItem(at: offlineDirA)
        let offlineStore2 = ExternalSourceStore(fileURL: offlineCfgURL, excludedDefaultRoots: [])
        XCTAssertTrue(offlineStore2.snapshot().sources.contains { $0.label == "Offline Drive" && $0.status == .enabled })
        XCTAssertTrue(offlineStore2.setEnabled(id: entryB.id, enabled: false, now: fixedNow))

        let offlineStore3 = ExternalSourceStore(fileURL: offlineCfgURL, excludedDefaultRoots: [])
        XCTAssertTrue(offlineStore3.snapshot().sources.contains { $0.label == "Offline Drive" && $0.status == .enabled })
        try fm.createDirectory(at: offlineDirA, withIntermediateDirectories: true)
        XCTAssertTrue(offlineStore3.enabledSources().contains { $0.label == "Offline Drive" })

        // 11b. Legacy `.pending` entry persists `.enabled` on load, and removing + manually re-adding a legacy UUID root preserves original ID
        let legacyDir = tmp.appendingPathComponent("legacy-uuid-dir", isDirectory: true)
        try fm.createDirectory(at: legacyDir.appendingPathComponent("brain", isDirectory: true), withIntermediateDirectories: true)
        let legacyCanon = PathSafety.canonicalSystemPrefixPath(legacyDir.path)!
        let legacyFileURL = tmp.appendingPathComponent("legacy-sources.json")
        let legacyRaw = """
        {"version":1,"updatedAt":"2026-12-13T09:00:00Z","sources":[{"id":"legacy-uuid-999","label":"Legacy T3","rootPath":"\(legacyCanon)","status":"pending","origin":"discovered","discoveredBy":"t3code","includeInQuotaCalibration":false,"createdAt":"2026-12-13T09:00:00Z","updatedAt":"2026-12-13T09:00:00Z"}],"ignoredPaths":[]}
        """
        try legacyRaw.write(to: legacyFileURL, atomically: true, encoding: .utf8)
        let legacyStore = ExternalSourceStore(fileURL: legacyFileURL, excludedDefaultRoots: [])
        XCTAssertEqual(legacyStore.snapshot(now: fixedNow).sources.first?.status, .enabled)
        let rawAfterLoad = try String(contentsOf: legacyFileURL, encoding: .utf8)
        XCTAssertFalse(rawAfterLoad.contains("\"pending\""))
        XCTAssertTrue(rawAfterLoad.contains("\"enabled\""))

        XCTAssertTrue(legacyStore.remove(id: "legacy-uuid-999", suppressRediscovery: true, now: fixedNow))
        let restoredLegacyRes = legacyStore.addOrUpdateManual(
            rootPath: legacyDir.path,
            label: "Legacy T3",
            includeInQuotaCalibration: false,
            now: fixedNow
        )
        guard case .added(let restoredLegacy) = restoredLegacyRes else {
            return XCTFail("Expected .added when re-adding removed legacy UUID root")
        }
        XCTAssertEqual(restoredLegacy.id, "legacy-uuid-999")

        // 12. Weekly stale fallback uses calibrationWeekGeminiCostUSD when provided
        let pStart = fixedNow.addingTimeInterval(-3.5 * 86_400)
        let wp = BillingPeriodInfo(start: pStart, end: pStart.addingTimeInterval(7 * 86_400 - 1), currentDay: 4, totalDays: 7, remainingDays: 4, elapsedDaysExact: 3.5)
        let wsMixed = UsageWindowSummary(uncachedInputTokens: 100_000_000, requestCount: 200, estimatedCostUSD: 600.0, geminiCostUSD: 450.0)
        let wCalib = UsageAggregator.projectWeek(
            summary: wsMixed,
            period: wp,
            calibratedFullWeekCostUSD: 2400,
            calibratedFullWeekTokens: 6_000_000_000,
            officialWeeklyUsedFraction: 0.20,
            officialQuotaIsStale: true,
            officialWeeklyResetElapsed: false,
            calibrationWeekGeminiCostUSD: 300.0
        )
        XCTAssertEqual(wCalib?.remainingCostUSD ?? -1, 2100.0, accuracy: 0.01)
    }

    func testExternalSourceDiscoveryArgsAndFourStatePreflight() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
            .appendingPathComponent("xctest-discovery-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let home = tmp.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let defaultCLI = PathSafety.canonicalSystemPrefixPath(home.appendingPathComponent(".gemini/antigravity-cli").path)!
        let defaultDesktop = PathSafety.canonicalSystemPrefixPath(home.appendingPathComponent(".gemini/antigravity").path)!

        let t3Data = ExternalSourceDiscovery.parseAgyArguments(
            ["/usr/local/bin/agy", "acp", "--gemini-dir", "/Users/alice/.t3/userdata/providers/antigravity/h1", "--app-data-dir=antigravity-acp"],
            homeDirectory: "/Users/alice",
            excludedDefaultRoots: [defaultCLI, defaultDesktop]
        )
        XCTAssertEqual(t3Data?.rootPath, "/Users/alice/.t3/userdata/providers/antigravity/h1/antigravity-acp")
        XCTAssertEqual(t3Data?.label, "T3 Code")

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
        XCTAssertEqual(relParsed?.rootPath, expectedRel)

        XCTAssertNil(ExternalSourceDiscovery.parseAgyArguments(
            ["agy", "acp", "--gemini-dir", ".gemini", "--app-data-dir", "antigravity-cli"],
            homeDirectory: home.path,
            excludedDefaultRoots: [defaultCLI, defaultDesktop]
        ))
        XCTAssertNil(ExternalSourceDiscovery.parseAgyArguments(
            ["agy", "acp", "--gemini-dir", ""],
            homeDirectory: home.path,
            excludedDefaultRoots: [defaultCLI, defaultDesktop]
        ))
        XCTAssertNil(ExternalSourceDiscovery.parseAgyArguments(
            ["agy", "--settings", "/tmp/agy-silent-sync-123/settings.json"],
            homeDirectory: home.path,
            excludedDefaultRoots: [defaultCLI, defaultDesktop]
        ))

        let t3EmptyRoot = home.appendingPathComponent(".t3/userdata/providers/antigravity/hash-empty/antigravity-acp", isDirectory: true)
        try fm.createDirectory(at: t3EmptyRoot.appendingPathComponent("brain", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: t3EmptyRoot.appendingPathComponent("conversations", isDirectory: true), withIntermediateDirectories: true)
        try Data().write(to: t3EmptyRoot.appendingPathComponent("conversation_summaries.db"))

        let emptyInsp = ExternalSourceDiscovery.inspectDirectory(atPath: t3EmptyRoot.path)
        guard case .foundEmptyStructure(let emptyCandidates, let hitLimit) = emptyInsp else {
            return XCTFail("Expected .foundEmptyStructure for empty T3 dir")
        }
        XCTAssertEqual(emptyCandidates.count, 1)
        XCTAssertEqual(emptyCandidates.first?.transcriptCount, 0)
        XCTAssertFalse(hitLimit)

        let t3RichRoot = home.appendingPathComponent(".t3/userdata/providers/antigravity/hash-rich/antigravity-acp", isDirectory: true)
        let richLogs = t3RichRoot.appendingPathComponent("brain/conv-1/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: richLogs, withIntermediateDirectories: true)
        try fm.createDirectory(at: t3RichRoot.appendingPathComponent("conversations", isDirectory: true), withIntermediateDirectories: true)
        try "{\"created_at\":\"2026-12-13T09:00:00Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":10,\"output_tokens\":5}\n"
            .write(to: richLogs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let liftedInsp = ExternalSourceDiscovery.inspectDirectory(atPath: t3RichRoot.appendingPathComponent("brain").path)
        guard case .foundWithData(let richCandidates, _) = liftedInsp else {
            return XCTFail("Expected .foundWithData when selecting brain dir directly")
        }
        XCTAssertEqual(richCandidates.count, 1)
        XCTAssertEqual(richCandidates.first?.rootPath, PathSafety.canonicalSystemPrefixPath(t3RichRoot.path))
        XCTAssertEqual(richCandidates.first?.transcriptCount, 1)

        let fakeDir = tmp.appendingPathComponent("unrelated-project", isDirectory: true)
        try fm.createDirectory(at: fakeDir.appendingPathComponent("brain/notes", isDirectory: true), withIntermediateDirectories: true)
        if case .notDataDirectory = ExternalSourceDiscovery.inspectDirectory(atPath: fakeDir.path) {} else {
            XCTFail("Expected .notDataDirectory for unrelated dir")
        }

        let deepDir = tmp.appendingPathComponent("too-deep", isDirectory: true)
        let level5 = deepDir.appendingPathComponent("l1/l2/l3/l4/l5/antigravity-acp", isDirectory: true)
        try fm.createDirectory(at: level5.appendingPathComponent("brain/c1/.system_generated/logs", isDirectory: true), withIntermediateDirectories: true)
        try "{\"created_at\":\"2026-12-13T09:00:00Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":10,\"output_tokens\":5}\n"
            .write(to: level5.appendingPathComponent("brain/c1/.system_generated/logs/transcript.jsonl"), atomically: true, encoding: .utf8)
        if case .scanLimitReached = ExternalSourceDiscovery.inspectDirectory(atPath: deepDir.path, maxDepth: 4, maxVisitedDirectories: 300) {} else {
            XCTFail("Expected .scanLimitReached when exceeding depth 4")
        }

        let secretHost = tmp.appendingPathComponent("secret-host", isDirectory: true)
        let secretLogs = secretHost.appendingPathComponent("antigravity-acp/brain/c-sec/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: secretLogs, withIntermediateDirectories: true)
        try "{\"created_at\":\"2026-12-13T09:00:00Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":10,\"output_tokens\":5}\n"
            .write(to: secretLogs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
        let safeContainer = tmp.appendingPathComponent("safe-container", isDirectory: true)
        try fm.createDirectory(at: safeContainer, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: safeContainer.appendingPathComponent("linked-child"), withDestinationURL: secretHost)
        if case .notDataDirectory = ExternalSourceDiscovery.inspectDirectory(atPath: safeContainer.path) {} else {
            XCTFail("Symlinked child directory must not be traversed")
        }

        let discovered = ExternalSourceDiscovery.discoverKnownSources(
            homeDirectory: home.path,
            excludedDefaultPaths: [defaultCLI, defaultDesktop]
        )
        XCTAssertEqual(discovered.count, 2)
        XCTAssertTrue(discovered.allSatisfy { $0.label == "T3 Code" && $0.discoveredBy == "t3code" })
    }

    func testTranscriptIndexMultiSourceCalibrationAndGenerationGuard() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
            .appendingPathComponent("xctest-multisource-\(UUID().uuidString)", isDirectory: true)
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
        let sourceStore = ExternalSourceStore(fileURL: sourcesConfigURL, excludedDefaultRoots: [desktopRoot])

        let defaultSrc = TranscriptSource(
            brainDirectory: desktopBrain,
            conversationsDirectory: nil,
            sourceId: "desktop",
            sourceKind: .desktop,
            displayLabel: nil,
            includeInQuotaCalibration: true
        )

        let discoveredT3 = try XCTUnwrap(sourceStore.registerDiscovered(rootPath: t3Root.path, label: "T3 Code", discoveredBy: "t3code"))
        let index = TranscriptIndex(sources: [defaultSrc], ledgerURL: ledgerURL)
        let beforeRes = try XCTUnwrap(index.refreshDetailed())
        XCTAssertEqual(beforeRes.records.count, 1)
        XCTAssertEqual(beforeRes.records.first?.conversationId, "desk-1")
        index.flushLedger()

        let updatedGen = index.updateSources([defaultSrc] + sourceStore.enabledSources().map { $0.toTranscriptSource() })
        XCTAssertGreaterThan(updatedGen, beforeRes.sourceGeneration)

        XCTAssertNil(index.refreshDetailed(expectedSourceGeneration: beforeRes.sourceGeneration))

        let t3Logs = t3Brain.appendingPathComponent("t3-conv-1/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: t3Logs, withIntermediateDirectories: true)
        try "{\"created_at\":\"2026-12-13T09:00:00Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":500000,\"cache_read_tokens\":0,\"output_tokens\":2000}\n"
            .write(to: t3Logs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let secretDir = tmp.appendingPathComponent("secret-logs", isDirectory: true)
        try fm.createDirectory(at: secretDir, withIntermediateDirectories: true)
        try "{\"created_at\":\"2026-12-13T09:05:00Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":9999999,\"cache_read_tokens\":0,\"output_tokens\":1}\n"
            .write(to: secretDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
        let symConv = t3Brain.appendingPathComponent("t3-sym", isDirectory: true)
        try fm.createDirectory(at: symConv, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symConv.appendingPathComponent(".system_generated"), withDestinationURL: tmp)
        let symConv2 = t3Brain.appendingPathComponent("t3-sym2/.system_generated", isDirectory: true)
        try fm.createDirectory(at: symConv2, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symConv2.appendingPathComponent("logs"), withDestinationURL: secretDir)

        let populatedPass = try XCTUnwrap(index.refreshDetailed())
        XCTAssertEqual(populatedPass.records.count, 2)
        XCTAssertEqual(populatedPass.sourcesByConversationId["t3-conv-1"]?.kind, .external)
        XCTAssertEqual(populatedPass.sourcesByConversationId["t3-conv-1"]?.label, "T3 Code")
        XCTAssertEqual(populatedPass.calibrationEligibleRecords.count, 1)
        XCTAssertEqual(populatedPass.calibrationEligibleRecords.first?.conversationId, "desk-1")

        index.flushLedger()
        XCTAssertTrue(sourceStore.setEnabled(id: discoveredT3.id, enabled: false))
        try fm.removeItem(at: t3Brain.appendingPathComponent("t3-conv-1"))

        let reloadedIndex = TranscriptIndex(
            sources: [defaultSrc] + sourceStore.enabledSources().map { $0.toTranscriptSource() },
            ledgerURL: ledgerURL
        )
        let afterDisable = try XCTUnwrap(reloadedIndex.refreshDetailed())
        XCTAssertEqual(afterDisable.records.count, 1)
        XCTAssertEqual(afterDisable.records.first?.conversationId, "desk-1")
        XCTAssertEqual(afterDisable.calibrationEligibleRecords.count, 1)
        XCTAssertNil(afterDisable.sourcesByConversationId["t3-conv-1"])

        XCTAssertTrue(sourceStore.setEnabled(id: discoveredT3.id, enabled: true))
        _ = reloadedIndex.updateSources([defaultSrc] + sourceStore.enabledSources().map { $0.toTranscriptSource() })
        let afterReenable = try XCTUnwrap(reloadedIndex.refreshDetailed())
        XCTAssertEqual(afterReenable.records.count, 2)
        XCTAssertEqual(afterReenable.sourcesByConversationId["t3-conv-1"]?.kind, .external)
        XCTAssertEqual(afterReenable.sourcesByConversationId["t3-conv-1"]?.label, "T3 Code")
    }

    func testRunningAgentDetectorMultiSourceIsolationAndTopology() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
            .appendingPathComponent("xctest-ext-agents-\(UUID().uuidString)", isDirectory: true)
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

        func createSummaryDB(at url: URL, rows: [(id: String, title: String, status: String, depth: Int, parent: String, agent: String, mtime: String)]) {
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

        createSummaryDB(at: cliDB, rows: [
            ("cli-root", "Default CLI Task", "CASCADE_RUN_STATUS_RUNNING", 0, "", "", "2026-12-13 09:50:00.000+00:00"),
        ])
        createSummaryDB(at: t3DB, rows: [
            ("t3-root", "T3 Code Feature", "CASCADE_RUN_STATUS_RUNNING", 0, "", "", "2026-12-13 09:52:00.000+00:00"),
            ("t3-sub", "Researcher", "CASCADE_RUN_STATUS_RUNNING", 1, "t3-root", "research", "2026-12-13 09:53:00.000+00:00"),
        ])

        let now = try XCTUnwrap(RunningAgentDetector.parseSQLiteTimestamp("2026-12-13 09:55:00.000+00:00"))
        let detector = RunningAgentDetector(desktopDatabaseURL: desktopDB, cliDatabaseURL: cliDB)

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
        XCTAssertEqual(summary1.desktopCount, 0)
        XCTAssertEqual(summary1.cliCount, 0)
        XCTAssertEqual(summary1.externalCount, 1)
        XCTAssertEqual(summary1.totalCount, 1)
        XCTAssertEqual(summary1.externalAgents.first?.sourceId, "ext-t3")
        XCTAssertEqual(summary1.externalAgents.first?.sourceLabel, "T3 Code")
        XCTAssertEqual(summary1.externalAgents.first?.subagentCount, 1)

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
        XCTAssertEqual(summary2.externalCount, 0)
        XCTAssertEqual(summary2.cliCount, 1)
        XCTAssertEqual(summary2.totalCount, 1)

        let topo = detector.loadTopology(brainDirectories: [t3Brain], additionalDatabaseURLs: [t3DB])
        XCTAssertEqual(topo["t3-sub"]?.mode, .subagent)
        XCTAssertEqual(topo["t3-sub"]?.rootConversationId, "t3-root")
    }
}
