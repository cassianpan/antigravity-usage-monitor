import Darwin
import Foundation
import SQLite3
import XCTest
@testable import UsageCore

final class ConversationTelemetryTests: XCTestCase {
    // MARK: - Synthetic Protobuf & SQLite Builders (Zero Real User Data)

    private func encodeVarint(_ value: UInt64) -> Data {
        var v = value
        var out = Data()
        while true {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 {
                byte |= 0x80
                out.append(byte)
            } else {
                out.append(byte)
                break
            }
        }
        return out
    }

    private func encodeFieldVarint(field: UInt64, value: UInt64) -> Data {
        var d = encodeVarint((field << 3) | 0)
        d.append(encodeVarint(value))
        return d
    }

    private func encodeFieldBytes(field: UInt64, payload: Data) -> Data {
        var d = encodeVarint((field << 3) | 2)
        d.append(encodeVarint(UInt64(payload.count)))
        d.append(payload)
        return d
    }

    private func encodeFieldString(field: UInt64, string: String) -> Data {
        encodeFieldBytes(field: field, payload: Data(string.utf8))
    }

    private func encodeDuration(seconds: Int64, nanos: Int64) -> Data {
        var d = Data()
        if seconds != 0 {
            d.append(encodeFieldVarint(field: 1, value: UInt64(bitPattern: seconds)))
        }
        if nanos != 0 {
            d.append(encodeFieldVarint(field: 2, value: UInt64(bitPattern: nanos)))
        }
        return d
    }

    private func buildGenMetadataBlob(
        modelEnum: Int? = 1532,
        modelName19: String? = "gemini-4-neon",
        modelName21: String? = "Gemini 4 Neon (High)",
        executionModelEnum: Int? = nil,
        inputTokens: Int,
        cacheReadTokens: Int,
        outputTokens: Int,
        thinkingTokens: Int = 0,
        ttftMs: Int? = nil,
        streamingMs: Int? = nil
    ) -> Data {
        var usage = Data()
        if inputTokens > 0 { usage.append(encodeFieldVarint(field: 2, value: UInt64(inputTokens))) }
        if outputTokens > 0 { usage.append(encodeFieldVarint(field: 3, value: UInt64(outputTokens))) }
        if cacheReadTokens > 0 { usage.append(encodeFieldVarint(field: 5, value: UInt64(cacheReadTokens))) }
        if thinkingTokens > 0 { usage.append(encodeFieldVarint(field: 9, value: UInt64(thinkingTokens))) }

        var chat = Data()
        if let modelEnum { chat.append(encodeFieldVarint(field: 3, value: UInt64(modelEnum))) }
        chat.append(encodeFieldBytes(field: 4, payload: usage))
        if let ttftMs {
            let sec = Int64(ttftMs / 1000)
            let nanos = Int64((ttftMs % 1000) * 1_000_000)
            chat.append(encodeFieldBytes(field: 11, payload: encodeDuration(seconds: sec, nanos: nanos)))
        }
        if let streamingMs {
            let sec = Int64(streamingMs / 1000)
            let nanos = Int64((streamingMs % 1000) * 1_000_000)
            chat.append(encodeFieldBytes(field: 12, payload: encodeDuration(seconds: sec, nanos: nanos)))
        }
        if let modelName19 { chat.append(encodeFieldString(field: 19, string: modelName19)) }
        if let modelName21 { chat.append(encodeFieldString(field: 21, string: modelName21)) }

        var generation = encodeFieldBytes(field: 1, payload: chat)
        if let executionModelEnum {
            let planExec = encodeFieldVarint(field: 1, value: UInt64(executionModelEnum))
            let plannerConfig = encodeFieldBytes(field: 60, payload: planExec)
            generation.append(encodeFieldBytes(field: 3, payload: plannerConfig))
        }
        return generation
    }

    private func createConversationDB(at url: URL, genRows: [Data]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let createSQL = "CREATE TABLE IF NOT EXISTS gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);"
        XCTAssertEqual(sqlite3_exec(db, createSQL, nil, nil, nil), SQLITE_OK)

        let insertSQL = "INSERT OR REPLACE INTO gen_metadata (idx, data, size) VALUES (?, ?, ?);"
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }

        for (idx, blob) in genRows.enumerated() {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_int(stmt, 1, Int32(idx))
            _ = blob.withUnsafeBytes { raw in
                sqlite3_bind_blob(stmt, 2, raw.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            sqlite3_bind_int(stmt, 3, Int32(blob.count))
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }
    }

    private func writeTranscript(brainDir: URL, conversationId: String, lines: [String]) throws -> URL {
        let logsDir = brainDir
            .appendingPathComponent(conversationId, isDirectory: true)
            .appendingPathComponent(".system_generated/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let url = logsDir.appendingPathComponent("transcript.jsonl", isDirectory: false)
        let content = lines.joined(separator: "\n") + "\n"
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func makeTempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aum-conv-telemetry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    // MARK: - T1 Tests (Seam S1 & S2)

    func testDecodeGenMetadataAndEnrichThinkingTokensEndToEnd() throws {
        let root = try makeTempRoot()
        let brainDir = root.appendingPathComponent("brain", isDirectory: true)
        let convDir = root.appendingPathComponent("conversations", isDirectory: true)
        let ledgerURL = root.appendingPathComponent("ledger.json", isDirectory: false)
        let cid = "conv-thinking-1"

        _ = try writeTranscript(brainDir: brainDir, conversationId: cid, lines: [
            #"{"created_at":"2026-12-02T02:50:23Z","model":"gemini-4-neon-high","input_tokens":2000,"cache_read_tokens":20000,"output_tokens":1000}"#,
            #"{"created_at":"2026-12-02T02:50:40Z","model":"gemini-4-neon-high","input_tokens":3000,"cache_read_tokens":25000,"output_tokens":500}"#,
        ])

        // Include an extra unmatched retry row in DB between the two transcript records to test forward-window matching,
        // plus an invalid thinking > output row that must drop thinkingTokens while preserving valid rows.
        try createConversationDB(at: convDir.appendingPathComponent("\(cid).db"), genRows: [
            buildGenMetadataBlob(inputTokens: 2000, cacheReadTokens: 20000, outputTokens: 1000, thinkingTokens: 400, ttftMs: 1200, streamingMs: 5000),
            buildGenMetadataBlob(inputTokens: 999, cacheReadTokens: 0, outputTokens: 10, thinkingTokens: 5),
            buildGenMetadataBlob(inputTokens: 3000, cacheReadTokens: 25000, outputTokens: 500, thinkingTokens: 600, ttftMs: 800, streamingMs: 2500),
        ])

        let index = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
        let scanned = index.refresh()
        XCTAssertEqual(scanned.records.count, 2)
        XCTAssertEqual(scanned.records[0].thinkingTokens, 400)
        XCTAssertEqual(scanned.records[0].ttftMs, 1200)
        XCTAssertEqual(scanned.records[0].streamingMs, 5000)
        // thinkingTokens=600 > outputTokens=500 must be dropped
        XCTAssertNil(scanned.records[1].thinkingTokens)
        XCTAssertEqual(scanned.records[1].ttftMs, 800)
        XCTAssertEqual(scanned.records[1].streamingMs, 2500)

        let now = ISO8601DateParser.parse("2026-12-02T02:51:00Z")!
        let report = UsageAggregator().aggregate(records: scanned.records, conversationCount: scanned.conversationCount, now: now)
        XCTAssertEqual(report.today.thinkingTokens, 400)
        XCTAssertEqual(report.today.outputTokens, 1500)
        XCTAssertEqual(report.today.thinkingShare, 400.0 / 1500.0, accuracy: 1e-9)
        XCTAssertEqual(report.todayByModel.first?.thinkingTokens, 400)
        XCTAssertEqual(report.todayByModel.first?.thinkingShare ?? 0, 400.0 / 1500.0, accuracy: 1e-9)
    }

    func testFallbackOnMissingSymlinkOrCorruptDBPreservesBaselineExactly() throws {
        let root = try makeTempRoot()
        let brainDir = root.appendingPathComponent("brain", isDirectory: true)
        let convDir = root.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: convDir, withIntermediateDirectories: true)

        let line = #"{"created_at":"2026-12-02T02:50:23Z","model":"gemini-4-neon-high","input_tokens":1000,"cache_read_tokens":10000,"output_tokens":200}"#
        _ = try writeTranscript(brainDir: brainDir, conversationId: "conv-missing", lines: [line])
        _ = try writeTranscript(brainDir: brainDir, conversationId: "conv-corrupt", lines: [line])
        _ = try writeTranscript(brainDir: brainDir, conversationId: "conv-symlink", lines: [line])

        // Corrupt protobuf blob
        try createConversationDB(at: convDir.appendingPathComponent("conv-corrupt.db"), genRows: [Data([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])])

        // Symlinked DB must be refused
        let realTarget = root.appendingPathComponent("real-target.db")
        try createConversationDB(at: realTarget, genRows: [
            buildGenMetadataBlob(inputTokens: 1000, cacheReadTokens: 10000, outputTokens: 200, thinkingTokens: 90),
        ])
        try FileManager.default.createSymbolicLink(at: convDir.appendingPathComponent("conv-symlink.db"), withDestinationURL: realTarget)

        let baselineIndex = TranscriptIndex(brainDirectory: brainDir, conversationsDirectory: nil)
        let baseline = baselineIndex.refresh()

        let enhancedIndex = TranscriptIndex(brainDirectory: brainDir, conversationsDirectory: convDir)
        let enhanced = enhancedIndex.refresh()

        let now = ISO8601DateParser.parse("2026-12-02T02:55:00Z")!
        let baseReport = UsageAggregator().aggregate(records: baseline.records, conversationCount: baseline.conversationCount, now: now)
        let enhReport = UsageAggregator().aggregate(records: enhanced.records, conversationCount: enhanced.conversationCount, now: now)

        XCTAssertEqual(enhReport.today.totalTokens, baseReport.today.totalTokens)
        XCTAssertEqual(enhReport.today.estimatedCostUSD, baseReport.today.estimatedCostUSD, accuracy: 1e-12)
        XCTAssertEqual(enhReport.today.thinkingTokens, 0)
    }

    func testLedgerMonotonicMergeOnGrowthShortScanAndCorruptOptionalFields() throws {
        let root = try makeTempRoot()
        let brainDir = root.appendingPathComponent("brain", isDirectory: true)
        let convDir = root.appendingPathComponent("conversations", isDirectory: true)
        let ledgerURL = root.appendingPathComponent("ledger.json", isDirectory: false)
        let cid = "conv-monotonic"

        let line1 = #"{"created_at":"2026-12-02T02:50:23Z","model":"gemini-4-neon-high","input_tokens":1000,"cache_read_tokens":5000,"output_tokens":400}"#
        let line2 = #"{"created_at":"2026-12-02T02:51:00Z","model":"gemini-4-neon-high","input_tokens":1200,"cache_read_tokens":6000,"output_tokens":600}"#
        _ = try writeTranscript(brainDir: brainDir, conversationId: cid, lines: [line1])
        let dbURL = convDir.appendingPathComponent("\(cid).db")
        try createConversationDB(at: dbURL, genRows: [
            buildGenMetadataBlob(inputTokens: 1000, cacheReadTokens: 5000, outputTokens: 400, thinkingTokens: 150, ttftMs: 900, streamingMs: 3000),
        ])

        let index1 = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
        let r1 = index1.refresh()
        index1.flushLedger()
        XCTAssertEqual(r1.records.first?.thinkingTokens, 150)

        // Conversation grows to 2 lines while DB is unavailable (removed) -> row 0 MUST NOT downgrade!
        try FileManager.default.removeItem(at: dbURL)
        _ = try writeTranscript(brainDir: brainDir, conversationId: cid, lines: [line1, line2])
        let index2 = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
        let r2 = index2.refresh()
        index2.flushLedger()
        XCTAssertEqual(r2.records.count, 2)
        XCTAssertEqual(r2.records[0].thinkingTokens, 150, "Existing thinkingTokens must survive conversation growth when DB is absent")
        XCTAssertEqual(r2.records[0].streamingMs, 3000)
        XCTAssertNil(r2.records[1].thinkingTokens)

        // Short scan (truncated back to 1 line with different thinkingTokens) MUST NOT drop row 1!
        _ = try writeTranscript(brainDir: brainDir, conversationId: cid, lines: [line1])
        let index3 = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
        let r3 = index3.refresh()
        XCTAssertEqual(r3.records.count, 2, "Short prefix scan must not truncate persisted tail records")
        XCTAssertEqual(r3.records[0].thinkingTokens, 150)

        // Corrupt/overflow optional fields & extreme timestamps (1e300, 1e306, 5e18, 1e30, -1e30, k > o)
        // must drop only invalid optional fields, normalize extreme t safely, and never trap on sameIdentity or persistence.
        let malformedJSON = """
        {
          "version": 1,
          "updatedAt": "2026-12-02T03:00:00Z",
          "conversations": {
            "conv-bad-opt": [
              {"t": 1796179823, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50, "k": 999, "f": -10, "s": 0},
              {"t": 1796179824, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50, "k": 1e30, "f": -1e30, "s": 1e25},
              {"t": 1e300, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50},
              {"t": 1e306, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50},
              {"t": 1796179825, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50, "f": 5000000000000000000, "s": 5000000000000000000},
              {"t": 1796179826, "m": "gemini-4-neon-high", "i": 100, "c": 200, "o": 50, "f": 5000000000000000000, "s": 5000000000000000000}
            ]
          }
        }
        """
        let badLedgerURL = root.appendingPathComponent("bad-opt-ledger.json")
        try malformedJSON.write(to: badLedgerURL, atomically: true, encoding: .utf8)
        let badLedger = UsageLedger(fileURL: badLedgerURL)
        let loaded = badLedger.mergeAndPersist(liveByConversation: [:])
        XCTAssertEqual(loaded.records.count, 6)
        XCTAssertTrue(loaded.records.allSatisfy { $0.outputTokens == 50 && $0.thinkingTokens == nil && $0.ttftMs == nil && $0.streamingMs == nil })
        XCTAssertTrue(loaded.records.allSatisfy { $0.timestamp.timeIntervalSince1970.isFinite })
        var nextLive = loaded.records
        nextLive.append(TranscriptRecord(timestamp: Date(timeIntervalSince1970: 1_796_179_830), model: "gemini-4-neon-high", inputTokens: 100, cacheReadTokens: 200, outputTokens: 50, conversationId: "conv-bad-opt"))
        let remerged = badLedger.mergeAndPersist(liveByConversation: ["conv-bad-opt": nextLive])
        badLedger.flush()
        XCTAssertEqual(remerged.records.count, 7)
        let persistedJSON = try String(contentsOf: badLedgerURL, encoding: .utf8)
        XCTAssertTrue(persistedJSON.contains("1796179830"))
    }

    func testDBOnlyUpdateTriggersReEnrichmentAndFailureRetries() throws {
        let root = try makeTempRoot()
        let brainDir = root.appendingPathComponent("brain", isDirectory: true)
        let convDir = root.appendingPathComponent("conversations", isDirectory: true)
        let ledgerURL = root.appendingPathComponent("ledger.json", isDirectory: false)
        let cid = "conv-late-db"

        let line1 = #"{"created_at":"2026-12-02T02:50:23Z","model":"gemini-4-neon-high","input_tokens":1500,"cache_read_tokens":8000,"output_tokens":300}"#
        _ = try writeTranscript(brainDir: brainDir, conversationId: cid, lines: [line1])

        // First refresh: DB does not exist yet
        let index = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
        let r1 = index.refresh()
        XCTAssertEqual(r1.records.count, 1)
        XCTAssertNil(r1.records[0].thinkingTokens)

        // DB arrives later while transcript.jsonl metadata stays completely untouched
        try createConversationDB(at: convDir.appendingPathComponent("\(cid).db"), genRows: [
            buildGenMetadataBlob(inputTokens: 1500, cacheReadTokens: 8000, outputTokens: 300, thinkingTokens: 120, ttftMs: 700, streamingMs: 1800),
        ])

        let r2 = index.refresh()
        XCTAssertEqual(r2.records.count, 1)
        XCTAssertEqual(r2.records[0].thinkingTokens, 120, "DB appearing after transcript must trigger re-enrichment")
        XCTAssertEqual(r2.records[0].streamingMs, 1800)
    }

    func testExactStreamingSpeedTTFTAndOrchestratorSplitPricing() throws {
        let root = try makeTempRoot()
        let brainDir = root.appendingPathComponent("brain", isDirectory: true)
        let convDir = root.appendingPathComponent("conversations", isDirectory: true)
        let ledgerURL = root.appendingPathComponent("t2-ledger.json", isDirectory: false)

        // Non-Orchestrator Level 3 must never be rewritten
        _ = try writeTranscript(brainDir: brainDir, conversationId: "conv-non-orch", lines: [
            #"{"created_at":"2026-12-02T02:55:00Z","model":"gemini-4-neon-high","input_tokens":1000,"cache_read_tokens":9000,"output_tokens":500}"#,
        ])
        try createConversationDB(at: convDir.appendingPathComponent("conv-non-orch.db"), genRows: [
            buildGenMetadataBlob(modelEnum: 1532, modelName19: "gemini-4-neon", modelName21: "Gemini 4 Neon (High)", inputTokens: 1000, cacheReadTokens: 9000, outputTokens: 500, thinkingTokens: 100, ttftMs: 1000, streamingMs: 5000),
        ])

        // Orchestrator split pricing + unpriced protection + bare Orchestrator unpriced
        _ = try writeTranscript(brainDir: brainDir, conversationId: "conv-orch", lines: [
            #"{"created_at":"2026-12-02T02:56:00Z","model":"Orchestrator (Neon)","input_tokens":1000000,"cache_read_tokens":0,"output_tokens":0}"#,
            #"{"created_at":"2026-12-02T02:56:20Z","model":"Orchestrator (Neon)","input_tokens":1000000,"cache_read_tokens":0,"output_tokens":0}"#,
            #"{"created_at":"2026-12-02T02:56:40Z","model":"Orchestrator (Neon)","input_tokens":100000,"cache_read_tokens":0,"output_tokens":1000}"#,
            #"{"created_at":"2026-12-02T02:57:00Z","model":"Orchestrator","input_tokens":50000,"cache_read_tokens":0,"output_tokens":500}"#,
        ])
        try createConversationDB(at: convDir.appendingPathComponent("conv-orch.db"), genRows: [
            buildGenMetadataBlob(modelEnum: 1525, modelName19: nil, modelName21: nil, executionModelEnum: 1525, inputTokens: 1_000_000, cacheReadTokens: 0, outputTokens: 0, ttftMs: 1200, streamingMs: 4000),
            buildGenMetadataBlob(modelEnum: 1402, modelName19: "claude-opus-5-5", modelName21: "Claude Opus 5.5 (High)", executionModelEnum: 1402, inputTokens: 1_000_000, cacheReadTokens: 0, outputTokens: 0, ttftMs: 1800, streamingMs: 6000),
            buildGenMetadataBlob(modelEnum: 99999, modelName19: "mystery-future", modelName21: "Mystery Future", inputTokens: 100_000, cacheReadTokens: 0, outputTokens: 1000, ttftMs: 900, streamingMs: 10_000),
            buildGenMetadataBlob(modelEnum: 99998, modelName19: "Orchestrator", modelName21: "Orchestrator", inputTokens: 50_000, cacheReadTokens: 0, outputTokens: 500, ttftMs: 1100, streamingMs: 5000),
        ])

        let idx = TranscriptIndex(brainDirectory: brainDir, ledgerURL: ledgerURL, conversationsDirectory: convDir)
        let scan = idx.refresh()
        idx.flushLedger()

        let nonOrch = scan.records.first(where: { $0.conversationId == "conv-non-orch" })
        XCTAssertEqual(nonOrch?.model, "gemini-4-neon-high")

        let orch = scan.records.filter { $0.conversationId == "conv-orch" }.sorted { $0.timestamp < $1.timestamp }
        XCTAssertEqual(orch.count, 4)
        XCTAssertEqual(orch[0].model, "Gemini 4 Hydrogen (High)")
        XCTAssertEqual(orch[1].model, "Claude Opus 5.5 (High)")
        XCTAssertEqual(orch[2].model, "Orchestrator (Neon)")
        XCTAssertEqual(orch[3].model, "Orchestrator")

        let now = ISO8601DateParser.parse("2026-12-02T03:00:00Z")!
        let orchReport = UsageAggregator().aggregate(records: orch, conversationCount: 1, now: now)
        XCTAssertEqual(orchReport.today.geminiCostUSD, 1.815, accuracy: 1e-6)
        XCTAssertEqual(orchReport.today.geminiUncachedInputTokens, 1_100_000)
        XCTAssertEqual(orchReport.today.unpricedModels, ["Orchestrator"])

        let speedReport = UsageAggregator().aggregate(records: scan.records, conversationCount: scan.conversationCount, now: now)
        XCTAssertTrue(speedReport.outputSpeed.isExact)
        XCTAssertEqual(speedReport.outputSpeed.recent1hTokPerSec ?? 0, 100.0, accuracy: 0.01)
        XCTAssertEqual(speedReport.outputSpeed.averageTtftMs ?? 0, 1000.0, accuracy: 0.1)
    }

    func testMultiSourceDesktopAndCLIScanWithPairedTelemetryDBs() throws {
        let root = try makeTempRoot()
        let desktopBrain = root.appendingPathComponent("desktop/brain", isDirectory: true)
        let desktopConvs = root.appendingPathComponent("desktop/conversations", isDirectory: true)
        let cliBrain = root.appendingPathComponent("cli/brain", isDirectory: true)
        let cliConvs = root.appendingPathComponent("cli/conversations", isDirectory: true)
        let missingBrain = root.appendingPathComponent("missing/brain", isDirectory: true)
        let ledgerURL = root.appendingPathComponent("multi-source-ledger.json", isDirectory: false)

        _ = try writeTranscript(brainDir: desktopBrain, conversationId: "conv-desktop", lines: [
            #"{"created_at":"2026-12-02T03:10:00Z","model":"gemini-4-neon-high","input_tokens":1200,"cache_read_tokens":4000,"output_tokens":200}"#,
        ])
        try createConversationDB(at: desktopConvs.appendingPathComponent("conv-desktop.db"), genRows: [
            buildGenMetadataBlob(inputTokens: 1200, cacheReadTokens: 4000, outputTokens: 200, thinkingTokens: 60, ttftMs: 500, streamingMs: 2000),
        ])

        _ = try writeTranscript(brainDir: cliBrain, conversationId: "conv-cli", lines: [
            #"{"created_at":"2026-12-02T03:11:00Z","model":"Orchestrator (Neon)","input_tokens":2500,"cache_read_tokens":9000,"output_tokens":400}"#,
        ])
        try createConversationDB(at: cliConvs.appendingPathComponent("conv-cli.db"), genRows: [
            buildGenMetadataBlob(modelEnum: 1532, modelName19: "gemini-4-neon", modelName21: "Gemini 4 Neon (High)", inputTokens: 2500, cacheReadTokens: 9000, outputTokens: 400, thinkingTokens: 150, ttftMs: 800, streamingMs: 3200),
        ])

        // Duplicate conversationId across both sources: source with more records must win deterministically.
        _ = try writeTranscript(brainDir: desktopBrain, conversationId: "conv-dup", lines: [
            #"{"created_at":"2026-12-02T03:12:00Z","model":"gemini-4-neon-high","input_tokens":100,"cache_read_tokens":0,"output_tokens":20}"#,
        ])
        _ = try writeTranscript(brainDir: cliBrain, conversationId: "conv-dup", lines: [
            #"{"created_at":"2026-12-02T03:12:00Z","model":"gemini-4-neon-high","input_tokens":100,"cache_read_tokens":0,"output_tokens":20}"#,
            #"{"created_at":"2026-12-02T03:12:30Z","model":"gemini-4-neon-high","input_tokens":200,"cache_read_tokens":0,"output_tokens":40}"#,
        ])

        let idx = TranscriptIndex(
            sources: [
                TranscriptSource(brainDirectory: desktopBrain, conversationsDirectory: desktopConvs),
                TranscriptSource(brainDirectory: cliBrain, conversationsDirectory: cliConvs),
                TranscriptSource(brainDirectory: missingBrain, conversationsDirectory: nil),
            ],
            ledgerURL: ledgerURL
        )
        let scan = idx.refresh()
        idx.flushLedger()

        XCTAssertEqual(scan.conversationCount, 3)
        XCTAssertEqual(scan.records.count, 4)

        let desktopRec = try XCTUnwrap(scan.records.first(where: { $0.conversationId == "conv-desktop" }))
        XCTAssertEqual(desktopRec.thinkingTokens, 60)
        XCTAssertEqual(desktopRec.ttftMs, 500)
        XCTAssertEqual(desktopRec.streamingMs, 2000)

        let cliRec = try XCTUnwrap(scan.records.first(where: { $0.conversationId == "conv-cli" }))
        XCTAssertEqual(cliRec.model, "Gemini 4 Neon (High)")
        XCTAssertEqual(cliRec.thinkingTokens, 150)
        XCTAssertEqual(cliRec.ttftMs, 800)
        XCTAssertEqual(cliRec.streamingMs, 3200)

        let dupRecs = scan.records.filter { $0.conversationId == "conv-dup" }
        XCTAssertEqual(dupRecs.count, 2, "Longer record list must win deterministically on duplicate conversationId")

        // When only CLI directory is absent, desktop source still scans cleanly without clearing cursors.
        let singleAlive = TranscriptIndex(
            sources: [
                TranscriptSource(brainDirectory: desktopBrain, conversationsDirectory: desktopConvs),
                TranscriptSource(brainDirectory: missingBrain, conversationsDirectory: nil),
            ]
        )
        let aliveScan = singleAlive.refresh()
        XCTAssertEqual(aliveScan.conversationCount, 2)
        XCTAssertEqual(aliveScan.records.count, 2)
    }

    func testDefaultSourcesIncludeDesktopAndCLIDirectories() {
        let sources = TranscriptIndex.defaultSources
        XCTAssertEqual(sources.count, 2)
        XCTAssertEqual(sources[0].brainDirectory.standardizedFileURL, TranscriptIndex.defaultBrainDirectory.standardizedFileURL)
        XCTAssertEqual(sources[0].conversationsDirectory?.standardizedFileURL, ConversationTelemetryReader.defaultDesktopConversationsDirectory.standardizedFileURL)
        XCTAssertEqual(sources[1].brainDirectory.standardizedFileURL, TranscriptIndex.defaultCLIBrainDirectory.standardizedFileURL)
        XCTAssertEqual(sources[1].conversationsDirectory?.standardizedFileURL, ConversationTelemetryReader.defaultCLIConversationsDirectory.standardizedFileURL)
    }
}
