import Darwin
import Foundation
import Synchronization

public enum ISO8601DateParser {
    private static let fractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let standardStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    public static func parse(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let date = try? fractionalStyle.parse(trimmed) {
            return date
        }
        return try? standardStyle.parse(trimmed)
    }
}

public struct TranscriptParser: Sendable {
    private struct RawToolCall: Decodable {
        let name: String?
    }

    private struct RawLine: Decodable {
        let createdAt: String?
        let model: String?
        let inputTokens: Int?
        let cacheReadTokens: Int?
        let outputTokens: Int?
        let toolCalls: [RawToolCall]?

        enum CodingKeys: String, CodingKey {
            case createdAt = "created_at"
            case model
            case inputTokens = "input_tokens"
            case cacheReadTokens = "cache_read_tokens"
            case outputTokens = "output_tokens"
            case toolCalls = "tool_calls"
        }
    }

    public init() {}

    public func parseLine(_ data: Data, conversationId: String, fallbackModel: String? = nil) -> TranscriptRecord? {
        parseLineWithTools(data, conversationId: conversationId, fallbackModel: fallbackModel, decoder: JSONDecoder()).record
    }

    private func parseLineWithTools(
        _ data: Data,
        conversationId: String,
        fallbackModel: String?,
        decoder: JSONDecoder
    ) -> (record: TranscriptRecord?, toolEvents: [ToolCallEvent]) {
        guard !data.isEmpty else { return (nil, []) }
        guard let raw = try? decoder.decode(RawLine.self, from: data) else {
            return (nil, [])
        }
        guard let createdAt = raw.createdAt, let timestamp = ISO8601DateParser.parse(createdAt) else {
            return (nil, [])
        }

        var toolEvents: [ToolCallEvent] = []
        if let rawCalls = raw.toolCalls, !rawCalls.isEmpty {
            toolEvents.reserveCapacity(rawCalls.count)
            for tc in rawCalls {
                if let name = tc.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    toolEvents.append(ToolCallEvent(timestamp: timestamp, name: name))
                }
            }
        }

        // Only lines carrying token metrics represent billed/tracked model responses.
        guard raw.inputTokens != nil || raw.outputTokens != nil || raw.cacheReadTokens != nil else {
            return (nil, toolEvents)
        }

        let explicitModel = raw.model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel: String
        if let explicitModel, !explicitModel.isEmpty, explicitModel.lowercased() != "unknown" {
            resolvedModel = explicitModel
        } else if let fallbackModel, !fallbackModel.isEmpty, fallbackModel.lowercased() != "unknown" {
            resolvedModel = fallbackModel
        } else {
            resolvedModel = "unknown"
        }

        let record = TranscriptRecord(
            timestamp: timestamp,
            model: resolvedModel,
            inputTokens: raw.inputTokens ?? 0,
            cacheReadTokens: raw.cacheReadTokens ?? 0,
            outputTokens: raw.outputTokens ?? 0,
            conversationId: conversationId
        )
        return (record, toolEvents)
    }

    public func parseData(_ data: Data, conversationId: String) -> [TranscriptRecord] {
        var lastKnownModel: String? = nil
        return parseData(data, conversationId: conversationId, lastKnownModel: &lastKnownModel)
    }

    public func parseData(_ data: Data, conversationId: String, lastKnownModel: inout String?) -> [TranscriptRecord] {
        parseDataWithTools(data, conversationId: conversationId, lastKnownModel: &lastKnownModel).records
    }

    public func parseDataWithTools(
        _ data: Data,
        conversationId: String,
        lastKnownModel: inout String?
    ) -> (records: [TranscriptRecord], toolEvents: [ToolCallEvent]) {
        var results: [TranscriptRecord] = []
        var allTools: [ToolCallEvent] = []
        let decoder = JSONDecoder()
        let newline: UInt8 = 0x0A
        var start = data.startIndex
        var hasLeadingUnknown = false
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: newline) ?? data.endIndex
            let slice = data[start..<end]
            if !slice.isEmpty {
                let parsed = parseLineWithTools(Data(slice), conversationId: conversationId, fallbackModel: lastKnownModel, decoder: decoder)
                if !parsed.toolEvents.isEmpty {
                    allTools.append(contentsOf: parsed.toolEvents)
                }
                if let record = parsed.record {
                    if record.model.lowercased() != "unknown" {
                        lastKnownModel = record.model
                    } else {
                        hasLeadingUnknown = true
                    }
                    results.append(record)
                }
            }
            start = end < data.endIndex ? data.index(after: end) : data.endIndex
        }
        // Backfill leading model-less entries (e.g. an early CHECKPOINT) once a real model appears in the same conversation.
        if hasLeadingUnknown, let resolved = lastKnownModel {
            results = results.map { record in
                guard record.model.lowercased() == "unknown" else { return record }
                return TranscriptRecord(
                    timestamp: record.timestamp,
                    model: resolved,
                    inputTokens: record.inputTokens,
                    cacheReadTokens: record.cacheReadTokens,
                    outputTokens: record.outputTokens,
                    conversationId: record.conversationId
                )
            }
        }
        return (results, allTools)
    }
}

/// Pairs a `brain` directory with its corresponding read-only `conversations` SQLite directory.
public struct TranscriptSource: Sendable, Equatable {
    public let brainDirectory: URL
    public let conversationsDirectory: URL?

    public init(brainDirectory: URL, conversationsDirectory: URL? = nil) {
        self.brainDirectory = brainDirectory
        self.conversationsDirectory = conversationsDirectory
    }
}

/// Incremental file-cursor index over Antigravity `brain/<id>/.system_generated/logs/transcript.jsonl` sources
/// (desktop `~/.gemini/antigravity/brain` and CLI `~/.gemini/antigravity-cli/brain`).
public final class TranscriptIndex: Sendable {
    private static let headFingerprintCap = 256
    private static let maxConsecutiveDBFailures = 3

    private struct SourceEntry: Sendable {
        let brainDirectory: URL
        let telemetryReader: ConversationTelemetryReader?
    }

    private struct FileCursor: Sendable {
        var conversationId: String
        var inode: UInt64
        var byteOffset: UInt64
        var mtimeSec: Int
        var mtimeNsec: Int
        var headFingerprint: UInt64
        var headFingerprintLength: Int
        var records: [TranscriptRecord]
        var nominalModels: [String]
        var lastKnownModel: String?
        var dbSignature: String?
        var dbFailureCount: Int = 0
        var lastFailedDBSignature: String? = nil
        var recentToolEvents: [ToolCallEvent] = []
        var latestToolEvent: ToolCallEvent? = nil
        var evidenceByKey: [TurnEvidenceKey: TurnTelemetryEvidence] = [:]
    }

    private struct State: Sendable {
        var cursors: [String: FileCursor] = [:]
        var hasSeededLedger = false
        var evidenceRevision = 0
    }

    private let sources: [SourceEntry]
    private let parser: TranscriptParser
    private let ledger: UsageLedger?
    private let pricing: PricingCatalog
    private let state = Mutex<State>(State())
    private let refreshLock = Mutex<Void>(())

    public var brainDirectories: [URL] {
        sources.map(\.brainDirectory)
    }

    public init(
        sources: [TranscriptSource],
        parser: TranscriptParser = TranscriptParser(),
        ledgerURL: URL? = nil,
        pricing: PricingCatalog = .default
    ) {
        var deduped: [SourceEntry] = []
        var seenPaths = Set<String>()
        for src in sources {
            let key = src.brainDirectory.standardizedFileURL.path
            guard !seenPaths.contains(key) else { continue }
            seenPaths.insert(key)
            deduped.append(
                SourceEntry(
                    brainDirectory: src.brainDirectory,
                    telemetryReader: src.conversationsDirectory.map {
                        ConversationTelemetryReader(conversationsDirectory: $0)
                    }
                )
            )
        }
        self.sources = deduped
        self.parser = parser
        self.ledger = ledgerURL.map { UsageLedger(fileURL: $0) }
        self.pricing = pricing
    }

    public convenience init(
        brainDirectory: URL,
        parser: TranscriptParser = TranscriptParser(),
        ledgerURL: URL? = nil,
        conversationsDirectory: URL? = nil,
        pricing: PricingCatalog = .default
    ) {
        let resolvedConversationsDir: URL?
        if let conversationsDirectory {
            resolvedConversationsDir = conversationsDirectory
        } else if brainDirectory.standardizedFileURL == Self.defaultBrainDirectory.standardizedFileURL {
            resolvedConversationsDir = ConversationTelemetryReader.defaultDesktopConversationsDirectory
        } else {
            resolvedConversationsDir = nil
        }
        self.init(
            sources: [TranscriptSource(brainDirectory: brainDirectory, conversationsDirectory: resolvedConversationsDir)],
            parser: parser,
            ledgerURL: ledgerURL,
            pricing: pricing
        )
    }

    public static var defaultBrainDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)
    }

    public static var defaultCLIBrainDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli/brain", isDirectory: true)
    }

    public static var defaultSources: [TranscriptSource] {
        [
            TranscriptSource(
                brainDirectory: defaultBrainDirectory,
                conversationsDirectory: ConversationTelemetryReader.defaultDesktopConversationsDirectory
            ),
            TranscriptSource(
                brainDirectory: defaultCLIBrainDirectory,
                conversationsDirectory: ConversationTelemetryReader.defaultCLIConversationsDirectory
            ),
        ]
    }

    /// Synchronously flushes any pending buffered ledger writes to disk.
    public func flushLedger() {
        ledger?.flush()
    }

    /// Scans all configured brain directories incrementally and returns all parsed records + unique conversation count.
    public func refresh() -> (records: [TranscriptRecord], conversationCount: Int) {
        refreshLock.withLock { _ in
            let initialSnapshot = state.withLock { $0 }
            var cursors = initialSnapshot.cursors
            let hasSeededLedger = initialSnapshot.hasSeededLedger
            var evidenceChanged = false

            let fm = FileManager.default
            var anyReadableSource = false
            var activePaths = Set<String>()
            var activeEntries: [(path: String, conversationId: String)] = []
            var allRecords: [TranscriptRecord] = []
            var changedByConversation: [String: [TranscriptRecord]] = [:]
            var conversationIds = Set<String>()
            var pendingDBChecks: [(sourceIdx: Int, path: String, conversationId: String, currentSig: String, forceCheck: Bool)] = []
            var changedPaths = Set<String>()

            for (sourceIdx, source) in sources.enumerated() {
                guard let conversationDirs = try? fm.contentsOfDirectory(
                    at: source.brainDirectory,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else {
                    continue
                }
                anyReadableSource = true

                for dir in conversationDirs {
                    let transcriptURL = dir
                        .appendingPathComponent(".system_generated", isDirectory: true)
                        .appendingPathComponent("logs", isDirectory: true)
                        .appendingPathComponent("transcript.jsonl", isDirectory: false)
                    let path = transcriptURL.path

                    // Open with O_NOFOLLOW and verify S_IFREG via fstat on the open descriptor
                    // to eliminate symlink/FIFO TOCTOU races.
                    let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { continue }
                    defer { _ = Darwin.close(fd) }

                    var st = stat()
                    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }

                    let conversationId = dir.lastPathComponent
                    if activePaths.insert(path).inserted {
                        activeEntries.append((path: path, conversationId: conversationId))
                    }

                    let inode = UInt64(st.st_ino)
                    let fileSize = UInt64(max(0, st.st_size))
                    let mtimeSec = st.st_mtimespec.tv_sec
                    let mtimeNsec = st.st_mtimespec.tv_nsec

                    var fileChanged = !hasSeededLedger
                    var transcriptChanged = false
                    if var cursor = cursors[path] {
                        let unchangedMeta = cursor.inode == inode
                            && cursor.byteOffset == fileSize
                            && cursor.mtimeSec == mtimeSec
                            && cursor.mtimeNsec == mtimeNsec

                        if !unchangedMeta {
                            let headData = VersionedJSONFileStore.preadBytes(
                                fd: fd,
                                offset: 0,
                                maxCount: Self.headFingerprintCap
                            ) ?? Data()

                            let headMismatch: Bool
                            if cursor.byteOffset > 0 && cursor.headFingerprintLength > 0 {
                                let compareLen = min(cursor.headFingerprintLength, Self.headFingerprintCap)
                                if headData.count < compareLen {
                                    headMismatch = true
                                } else {
                                    let prefixHash = VersionedJSONFileStore.fnv1a64(headData.prefix(compareLen))
                                    headMismatch = (prefixHash != cursor.headFingerprint)
                                }
                            } else {
                                headMismatch = false
                            }

                            let wasRewritten = cursor.inode != inode
                                || fileSize < cursor.byteOffset
                                || headMismatch

                            let upgradedHash = VersionedJSONFileStore.fnv1a64(headData)
                            let upgradedLen = headData.count

                            if wasRewritten {
                                let hadEvidence = !cursor.evidenceByKey.isEmpty
                                var lastModel: String? = nil
                                let fresh = readSlice(fd: fd, offset: 0, fileSize: fileSize, conversationId: conversationId, lastKnownModel: &lastModel)
                                cursor = FileCursor(
                                    conversationId: conversationId,
                                    inode: inode,
                                    byteOffset: fresh.newOffset,
                                    mtimeSec: mtimeSec,
                                    mtimeNsec: mtimeNsec,
                                    headFingerprint: upgradedHash,
                                    headFingerprintLength: upgradedLen,
                                    records: fresh.records,
                                    nominalModels: fresh.records.map(\.model),
                                    lastKnownModel: lastModel,
                                    dbSignature: nil,
                                    recentToolEvents: Self.pruneToolEvents(fresh.toolEvents),
                                    latestToolEvent: fresh.toolEvents.last
                                )
                                if hadEvidence { evidenceChanged = true }
                                fileChanged = true
                                transcriptChanged = true
                            } else if fileSize > cursor.byteOffset {
                                let hadNoModelBefore = (cursor.lastKnownModel == nil)
                                var lastModel = cursor.lastKnownModel
                                let delta = readSlice(fd: fd, offset: cursor.byteOffset, fileSize: fileSize, conversationId: conversationId, lastKnownModel: &lastModel)
                                cursor.byteOffset = delta.newOffset
                                cursor.mtimeSec = mtimeSec
                                cursor.mtimeNsec = mtimeNsec
                                cursor.headFingerprint = upgradedHash
                                cursor.headFingerprintLength = upgradedLen
                                cursor.lastKnownModel = lastModel
                                // Backfill any earlier leading "unknown" records once a real model appears in later steps.
                                if hadNoModelBefore, let resolvedModel = lastModel {
                                    cursor.records = cursor.records.map { rec in
                                        if rec.model.lowercased() == "unknown" {
                                            return TranscriptRecord(
                                                timestamp: rec.timestamp,
                                                model: resolvedModel,
                                                inputTokens: rec.inputTokens,
                                                cacheReadTokens: rec.cacheReadTokens,
                                                outputTokens: rec.outputTokens,
                                                conversationId: rec.conversationId,
                                                thinkingTokens: rec.thinkingTokens,
                                                ttftMs: rec.ttftMs,
                                                streamingMs: rec.streamingMs
                                            )
                                        }
                                        return rec
                                    }
                                    cursor.nominalModels = cursor.nominalModels.map { m in
                                        m.lowercased() == "unknown" ? resolvedModel : m
                                    }
                                }
                                cursor.records.append(contentsOf: delta.records)
                                cursor.nominalModels.append(contentsOf: delta.records.map(\.model))
                                if !delta.toolEvents.isEmpty {
                                    cursor.recentToolEvents.append(contentsOf: delta.toolEvents)
                                    cursor.recentToolEvents = Self.pruneToolEvents(cursor.recentToolEvents)
                                    cursor.latestToolEvent = delta.toolEvents.last
                                }
                                if !delta.records.isEmpty || (hadNoModelBefore && lastModel != nil) {
                                    fileChanged = true
                                    transcriptChanged = true
                                }
                            } else {
                                cursor.mtimeSec = mtimeSec
                                cursor.mtimeNsec = mtimeNsec
                                cursor.headFingerprint = upgradedHash
                                cursor.headFingerprintLength = upgradedLen
                            }
                        }

                        cursors[path] = cursor
                        if fileChanged { changedPaths.insert(path) }
                        if let reader = source.telemetryReader, !cursor.records.isEmpty {
                            let currentSig = reader.signature(for: conversationId)
                            if transcriptChanged || cursor.dbSignature != currentSig {
                                pendingDBChecks.append((
                                    sourceIdx: sourceIdx,
                                    path: path,
                                    conversationId: conversationId,
                                    currentSig: currentSig,
                                    forceCheck: transcriptChanged
                                ))
                            }
                        }
                    } else {
                        let headData = VersionedJSONFileStore.preadBytes(
                            fd: fd,
                            offset: 0,
                            maxCount: Self.headFingerprintCap
                        ) ?? Data()
                        var lastModel: String? = nil
                        let fresh = readSlice(fd: fd, offset: 0, fileSize: fileSize, conversationId: conversationId, lastKnownModel: &lastModel)
                        let cursor = FileCursor(
                            conversationId: conversationId,
                            inode: inode,
                            byteOffset: fresh.newOffset,
                            mtimeSec: mtimeSec,
                            mtimeNsec: mtimeNsec,
                            headFingerprint: VersionedJSONFileStore.fnv1a64(headData),
                            headFingerprintLength: headData.count,
                            records: fresh.records,
                            nominalModels: fresh.records.map(\.model),
                            lastKnownModel: lastModel,
                            dbSignature: nil,
                            recentToolEvents: Self.pruneToolEvents(fresh.toolEvents),
                            latestToolEvent: fresh.toolEvents.last
                        )
                        cursors[path] = cursor
                        if !cursor.records.isEmpty {
                            changedPaths.insert(path)
                            if let reader = source.telemetryReader {
                                let currentSig = reader.signature(for: conversationId)
                                pendingDBChecks.append((
                                    sourceIdx: sourceIdx,
                                    path: path,
                                    conversationId: conversationId,
                                    currentSig: currentSig,
                                    forceCheck: true
                                ))
                            }
                        }
                    }
                }
            }

            if !anyReadableSource {
                state.withLock { s in
                    if !s.cursors.isEmpty { s.evidenceRevision += 1 }
                    s.cursors.removeAll()
                }
                if let ledger {
                    return ledger.mergeAndPersist(liveByConversation: [:])
                }
                return ([], 0)
            }

            // Read changed/cold conversation DBs in parallel when >= 4 conversations need enrichment.
            if !pendingDBChecks.isEmpty {
                let dbResults: [ConversationDBReadResult]
                if pendingDBChecks.count >= 4 {
                    let box = Mutex<[ConversationDBReadResult]>(Array(repeating: .transientFailure, count: pendingDBChecks.count))
                    let jobs = pendingDBChecks
                    let sourceEntries = sources
                    DispatchQueue.concurrentPerform(iterations: jobs.count) { idx in
                        let job = jobs[idx]
                        let res = sourceEntries[job.sourceIdx].telemetryReader?.readGenMetadata(for: job.conversationId)
                            ?? .missing(signature: "missing")
                        box.withLock { $0[idx] = res }
                    }
                    dbResults = box.withLock { $0 }
                } else {
                    dbResults = pendingDBChecks.map { job in
                        sources[job.sourceIdx].telemetryReader?.readGenMetadata(for: job.conversationId)
                            ?? .missing(signature: "missing")
                    }
                }

                for (idx, job) in pendingDBChecks.enumerated() {
                    guard var cursor = cursors[job.path] else { continue }
                    switch dbResults[idx] {
                    case .loaded(let rows, let sig):
                        cursor.dbSignature = sig
                        cursor.dbFailureCount = 0
                        cursor.lastFailedDBSignature = nil
                        if !rows.isEmpty {
                            let enriched = ConversationTelemetryReader.enrichRecordsWithEvidence(
                                cursor.records,
                                with: rows,
                                pricing: pricing,
                                resolveModels: true,
                                nominalModels: cursor.nominalModels
                            )
                            if enriched.evidenceByKey != cursor.evidenceByKey {
                                cursor.evidenceByKey = enriched.evidenceByKey
                                evidenceChanged = true
                            }
                            if enriched.records != cursor.records {
                                cursor.records = enriched.records
                                changedPaths.insert(job.path)
                            }
                        } else if !cursor.evidenceByKey.isEmpty {
                            cursor.evidenceByKey = [:]
                            evidenceChanged = true
                        }
                        cursors[job.path] = cursor
                    case .missing(let sig):
                        cursor.dbSignature = sig
                        cursor.dbFailureCount = 0
                        cursor.lastFailedDBSignature = nil
                        if !cursor.evidenceByKey.isEmpty {
                            cursor.evidenceByKey = [:]
                            evidenceChanged = true
                        }
                        cursors[job.path] = cursor
                    case .transientFailure:
                        // Bounded retry per signature: after N consecutive failures on the same signature,
                        // park on this signature until the DB or -wal actually changes to avoid hot-looping corrupt DBs.
                        if cursor.lastFailedDBSignature == job.currentSig {
                            cursor.dbFailureCount += 1
                        } else {
                            cursor.lastFailedDBSignature = job.currentSig
                            cursor.dbFailureCount = 1
                        }
                        if cursor.dbFailureCount >= Self.maxConsecutiveDBFailures {
                            cursor.dbSignature = job.currentSig
                        }
                        cursors[job.path] = cursor
                    }
                }
            }

            // Prune removed files from live cursor cache (persisted ledger retains their numeric history).
            for key in cursors.keys where !activePaths.contains(key) {
                if let removed = cursors.removeValue(forKey: key), !removed.evidenceByKey.isEmpty {
                    evidenceChanged = true
                }
            }

            // Deterministic per-conversation winner selection when multiple sources ever hold the same ID.
            var winnerByConversation: [String: (path: String, records: [TranscriptRecord], anyChanged: Bool)] = [:]
            var winnerOrder: [String] = []
            for entry in activeEntries {
                guard let cursor = cursors[entry.path], !cursor.records.isEmpty else { continue }
                let cid = entry.conversationId
                let isChanged = changedPaths.contains(entry.path)
                if let existing = winnerByConversation[cid] {
                    let combinedChanged = existing.anyChanged || isChanged
                    if Self.shouldPreferRecords(cursor.records, over: existing.records) {
                        winnerByConversation[cid] = (path: entry.path, records: cursor.records, anyChanged: combinedChanged)
                    } else if combinedChanged != existing.anyChanged {
                        winnerByConversation[cid] = (path: existing.path, records: existing.records, anyChanged: combinedChanged)
                    }
                } else {
                    winnerByConversation[cid] = (path: entry.path, records: cursor.records, anyChanged: isChanged)
                    winnerOrder.append(cid)
                }
            }

            for cid in winnerOrder {
                guard let winner = winnerByConversation[cid] else { continue }
                conversationIds.insert(cid)
                if winner.anyChanged {
                    changedByConversation[cid] = winner.records
                }
                allRecords.append(contentsOf: winner.records)
            }

            let forceInitialFlush = !hasSeededLedger
            state.withLock { s in
                s.cursors = cursors
                if evidenceChanged {
                    s.evidenceRevision += 1
                }
                if ledger != nil {
                    s.hasSeededLedger = true
                }
            }

            if let ledger {
                return ledger.mergeAndPersist(
                    liveByConversation: changedByConversation,
                    forceFlush: forceInitialFlush
                )
            }
            return (allRecords, conversationIds.count)
        }
    }

    private static func shouldPreferRecords(_ candidate: [TranscriptRecord], over existing: [TranscriptRecord]) -> Bool {
        if candidate.count != existing.count {
            return candidate.count > existing.count
        }
        let candLatest = candidate.last?.timestamp ?? .distantPast
        let existLatest = existing.last?.timestamp ?? .distantPast
        return candLatest > existLatest
    }

    /// Returns a non-persisted per-conversation snapshot of DB telemetry evidence keyed by stable turn identity.
    public func telemetryEvidenceSnapshot() -> (byConversationId: [String: [TurnEvidenceKey: TurnTelemetryEvidence]], revision: Int) {
        let snap = state.withLock { $0 }
        var byConv: [String: FileCursor] = [:]
        for cursor in snap.cursors.values where !cursor.records.isEmpty {
            let cid = cursor.conversationId
            if let existing = byConv[cid] {
                if Self.shouldPreferRecords(cursor.records, over: existing.records) {
                    byConv[cid] = cursor
                }
            } else {
                byConv[cid] = cursor
            }
        }
        var out: [String: [TurnEvidenceKey: TurnTelemetryEvidence]] = [:]
        for (cid, cursor) in byConv where !cursor.evidenceByKey.isEmpty {
            out[cid] = cursor.evidenceByKey
        }
        return (out, snap.evidenceRevision)
    }

    /// Returns a read-only per-conversation summary of enum tool names (latest tool and 1-hour coarse counts).
    public func toolActivitySnapshot(now: Date = Date()) -> [String: ConversationToolActivity] {
        let cursors = state.withLock { $0.cursors }
        let cutoff = now.addingTimeInterval(-3600)
        var byConv: [String: FileCursor] = [:]
        for cursor in cursors.values {
            let cid = cursor.conversationId
            if let existing = byConv[cid] {
                let candTs = cursor.latestToolEvent?.timestamp ?? .distantPast
                let existTs = existing.latestToolEvent?.timestamp ?? .distantPast
                if candTs > existTs || (candTs == existTs && cursor.records.count > existing.records.count) {
                    byConv[cid] = cursor
                }
            } else {
                byConv[cid] = cursor
            }
        }

        var result: [String: ConversationToolActivity] = [:]
        result.reserveCapacity(byConv.count)
        for (cid, cursor) in byConv {
            var editCount = 0
            var commandCount = 0
            var readCount = 0
            for ev in cursor.recentToolEvents where ev.timestamp >= cutoff && ev.timestamp <= now {
                let lower = ev.name.lowercased()
                if ConversationToolActivity.editToolNames.contains(lower) {
                    editCount += 1
                } else if ConversationToolActivity.commandToolNames.contains(lower) {
                    commandCount += 1
                } else if ConversationToolActivity.readToolNames.contains(lower) {
                    readCount += 1
                }
            }
            if cursor.latestToolEvent != nil || editCount > 0 || commandCount > 0 || readCount > 0 {
                result[cid] = ConversationToolActivity(
                    latestToolName: cursor.latestToolEvent?.name,
                    latestToolAt: cursor.latestToolEvent?.timestamp,
                    recent1hEditCount: editCount,
                    recent1hCommandCount: commandCount,
                    recent1hReadCount: readCount
                )
            }
        }
        return result
    }

    private static func pruneToolEvents(_ events: [ToolCallEvent]) -> [ToolCallEvent] {
        guard let latestTs = events.last?.timestamp else { return [] }
        let keepAfter = latestTs.addingTimeInterval(-7200)
        return events.filter { $0.timestamp >= keepAfter }
    }

    private func readSlice(
        fd: Int32,
        offset: UInt64,
        fileSize: UInt64,
        conversationId: String,
        lastKnownModel: inout String?
    ) -> (records: [TranscriptRecord], toolEvents: [ToolCallEvent], newOffset: UInt64) {
        guard fileSize > offset else { return ([], [], offset) }
        guard lseek(fd, off_t(offset), SEEK_SET) == off_t(offset) else {
            return ([], [], offset)
        }
        guard let data = VersionedJSONFileStore.readAll(fd: fd, expectedSize: off_t(fileSize - offset)),
              !data.isEmpty else {
            return ([], [], offset)
        }

        // Only advance offset up to the last complete newline so partial trailing writes are retried next refresh.
        let newline: UInt8 = 0x0A
        if let lastNewline = data.lastIndex(of: newline) {
            let completeLength = data.distance(from: data.startIndex, to: lastNewline) + 1
            let completeData = data.prefix(completeLength)
            let parsed = parser.parseDataWithTools(completeData, conversationId: conversationId, lastKnownModel: &lastKnownModel)
            return (parsed.records, parsed.toolEvents, offset + UInt64(completeLength))
        } else {
            // Single line without trailing newline: attempt parse, only advance if valid JSON record.
            let parsed = parser.parseDataWithTools(data, conversationId: conversationId, lastKnownModel: &lastKnownModel)
            if !parsed.records.isEmpty || !parsed.toolEvents.isEmpty {
                return (parsed.records, parsed.toolEvents, offset + UInt64(data.count))
            }
            return ([], [], offset)
        }
    }
}
