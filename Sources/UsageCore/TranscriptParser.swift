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
    private struct RawLine: Decodable {
        let createdAt: String?
        let model: String?
        let inputTokens: Int?
        let cacheReadTokens: Int?
        let outputTokens: Int?

        enum CodingKeys: String, CodingKey {
            case createdAt = "created_at"
            case model
            case inputTokens = "input_tokens"
            case cacheReadTokens = "cache_read_tokens"
            case outputTokens = "output_tokens"
        }
    }

    public init() {}

    public func parseLine(_ data: Data, conversationId: String, fallbackModel: String? = nil) -> TranscriptRecord? {
        parseLine(data, conversationId: conversationId, fallbackModel: fallbackModel, decoder: JSONDecoder())
    }

    private func parseLine(
        _ data: Data,
        conversationId: String,
        fallbackModel: String?,
        decoder: JSONDecoder
    ) -> TranscriptRecord? {
        guard !data.isEmpty else { return nil }
        guard let raw = try? decoder.decode(RawLine.self, from: data) else {
            return nil
        }

        // Only lines carrying token metrics represent billed/tracked model responses.
        guard raw.inputTokens != nil || raw.outputTokens != nil || raw.cacheReadTokens != nil else {
            return nil
        }
        guard let createdAt = raw.createdAt, let timestamp = ISO8601DateParser.parse(createdAt) else {
            return nil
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

        return TranscriptRecord(
            timestamp: timestamp,
            model: resolvedModel,
            inputTokens: raw.inputTokens ?? 0,
            cacheReadTokens: raw.cacheReadTokens ?? 0,
            outputTokens: raw.outputTokens ?? 0,
            conversationId: conversationId
        )
    }

    public func parseData(_ data: Data, conversationId: String) -> [TranscriptRecord] {
        var lastKnownModel: String? = nil
        return parseData(data, conversationId: conversationId, lastKnownModel: &lastKnownModel)
    }

    public func parseData(_ data: Data, conversationId: String, lastKnownModel: inout String?) -> [TranscriptRecord] {
        var results: [TranscriptRecord] = []
        let decoder = JSONDecoder()
        let newline: UInt8 = 0x0A
        var start = data.startIndex
        var hasLeadingUnknown = false
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: newline) ?? data.endIndex
            let slice = data[start..<end]
            if !slice.isEmpty, let record = parseLine(Data(slice), conversationId: conversationId, fallbackModel: lastKnownModel, decoder: decoder) {
                if record.model.lowercased() != "unknown" {
                    lastKnownModel = record.model
                } else {
                    hasLeadingUnknown = true
                }
                results.append(record)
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
        return results
    }
}

/// Incremental file-cursor index over `~/.gemini/antigravity/brain/<id>/.system_generated/logs/transcript.jsonl`.
public final class TranscriptIndex: Sendable {
    private static let headFingerprintCap = 256

    private struct FileCursor: Sendable {
        var inode: UInt64
        var byteOffset: UInt64
        var mtimeSec: Int
        var mtimeNsec: Int
        var headFingerprint: UInt64
        var headFingerprintLength: Int
        var records: [TranscriptRecord]
        var lastKnownModel: String?
    }

    private struct State: Sendable {
        var cursors: [String: FileCursor] = [:]
        var hasSeededLedger = false
    }

    private let brainDirectory: URL
    private let parser: TranscriptParser
    private let ledger: UsageLedger?
    private let state = Mutex<State>(State())
    private let refreshLock = Mutex<Void>(())

    public init(
        brainDirectory: URL,
        parser: TranscriptParser = TranscriptParser(),
        ledgerURL: URL? = nil
    ) {
        self.brainDirectory = brainDirectory
        self.parser = parser
        self.ledger = ledgerURL.map { UsageLedger(fileURL: $0) }
    }

    public static var defaultBrainDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)
    }

    /// Synchronously flushes any pending buffered ledger writes to disk.
    public func flushLedger() {
        ledger?.flush()
    }

    /// Scans the brain directory incrementally and returns all parsed records + unique conversation count.
    public func refresh() -> (records: [TranscriptRecord], conversationCount: Int) {
        refreshLock.withLock { _ in
            let initialSnapshot = state.withLock { $0 }
            var cursors = initialSnapshot.cursors
            let hasSeededLedger = initialSnapshot.hasSeededLedger

            let fm = FileManager.default
            guard let conversationDirs = try? fm.contentsOfDirectory(
                at: brainDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                state.withLock { $0.cursors.removeAll() }
                if let ledger {
                    return ledger.mergeAndPersist(liveByConversation: [:])
                }
                return ([], 0)
            }

            var activePaths = Set<String>()
            var allRecords: [TranscriptRecord] = []
            var changedByConversation: [String: [TranscriptRecord]] = [:]
            var conversationIds = Set<String>()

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

                activePaths.insert(path)

                let conversationId = dir.lastPathComponent
                let inode = UInt64(st.st_ino)
                let fileSize = UInt64(max(0, st.st_size))
                let mtimeSec = st.st_mtimespec.tv_sec
                let mtimeNsec = st.st_mtimespec.tv_nsec

                var fileChanged = !hasSeededLedger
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
                            var lastModel: String? = nil
                            let fresh = readSlice(fd: fd, offset: 0, fileSize: fileSize, conversationId: conversationId, lastKnownModel: &lastModel)
                            cursor = FileCursor(
                                inode: inode,
                                byteOffset: fresh.newOffset,
                                mtimeSec: mtimeSec,
                                mtimeNsec: mtimeNsec,
                                headFingerprint: upgradedHash,
                                headFingerprintLength: upgradedLen,
                                records: fresh.records,
                                lastKnownModel: lastModel
                            )
                            cursors[path] = cursor
                            fileChanged = true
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
                                            conversationId: rec.conversationId
                                        )
                                    }
                                    return rec
                                }
                            }
                            cursor.records.append(contentsOf: delta.records)
                            cursors[path] = cursor
                            if !delta.records.isEmpty || (hadNoModelBefore && lastModel != nil) {
                                fileChanged = true
                            }
                        } else {
                            cursor.mtimeSec = mtimeSec
                            cursor.mtimeNsec = mtimeNsec
                            cursor.headFingerprint = upgradedHash
                            cursor.headFingerprintLength = upgradedLen
                            cursors[path] = cursor
                        }
                    }

                    if !cursor.records.isEmpty {
                        conversationIds.insert(conversationId)
                        if fileChanged {
                            changedByConversation[conversationId] = cursor.records
                        }
                        allRecords.append(contentsOf: cursor.records)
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
                        inode: inode,
                        byteOffset: fresh.newOffset,
                        mtimeSec: mtimeSec,
                        mtimeNsec: mtimeNsec,
                        headFingerprint: VersionedJSONFileStore.fnv1a64(headData),
                        headFingerprintLength: headData.count,
                        records: fresh.records,
                        lastKnownModel: lastModel
                    )
                    cursors[path] = cursor
                    if !cursor.records.isEmpty {
                        conversationIds.insert(conversationId)
                        changedByConversation[conversationId] = cursor.records
                        allRecords.append(contentsOf: cursor.records)
                    }
                }
            }

            // Prune removed files from live cursor cache (persisted ledger retains their numeric history).
            for key in cursors.keys where !activePaths.contains(key) {
                cursors.removeValue(forKey: key)
            }

            let forceInitialFlush = !hasSeededLedger
            state.withLock { s in
                s.cursors = cursors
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

    private func readSlice(
        fd: Int32,
        offset: UInt64,
        fileSize: UInt64,
        conversationId: String,
        lastKnownModel: inout String?
    ) -> (records: [TranscriptRecord], newOffset: UInt64) {
        guard fileSize > offset else { return ([], offset) }
        guard lseek(fd, off_t(offset), SEEK_SET) == off_t(offset) else {
            return ([], offset)
        }
        guard let data = VersionedJSONFileStore.readAll(fd: fd, expectedSize: off_t(fileSize - offset)),
              !data.isEmpty else {
            return ([], offset)
        }

        // Only advance offset up to the last complete newline so partial trailing writes are retried next refresh.
        let newline: UInt8 = 0x0A
        if let lastNewline = data.lastIndex(of: newline) {
            let completeLength = data.distance(from: data.startIndex, to: lastNewline) + 1
            let completeData = data.prefix(completeLength)
            let records = parser.parseData(completeData, conversationId: conversationId, lastKnownModel: &lastKnownModel)
            return (records, offset + UInt64(completeLength))
        } else {
            // Single line without trailing newline: attempt parse, only advance if valid JSON record.
            if let record = parser.parseLine(data, conversationId: conversationId, fallbackModel: lastKnownModel) {
                if record.model.lowercased() != "unknown" {
                    lastKnownModel = record.model
                }
                return ([record], offset + UInt64(data.count))
            }
            return ([], offset)
        }
    }
}
