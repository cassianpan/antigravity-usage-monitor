import Foundation
import Synchronization

/// Privacy-safe numeric-only local usage ledger (`usage-monitor-ledger-v1.json`).
/// Stores only `(timestamp, model, inputTokens, cacheReadTokens, outputTokens)` per conversation ID
/// — never prompts, replies, file paths, or credentials — so deleting old conversations from
/// `~/.gemini/antigravity/brain/` never erases historical usage totals or cumulative API spend.
public final class UsageLedger: Sendable {
    public struct CompactEntry: Codable, Sendable, Equatable {
        /// Epoch seconds (millisecond precision).
        public let t: Double
        /// Model identifier.
        public let m: String
        /// Uncached input tokens.
        public let i: Int
        /// Cached input tokens.
        public let c: Int
        /// Output tokens.
        public let o: Int

        public init(from record: TranscriptRecord) {
            let raw = record.timestamp.timeIntervalSince1970
            self.t = raw.isFinite ? (raw * 1000.0).rounded() / 1000.0 : 0
            self.m = record.model
            self.i = record.inputTokens
            self.c = record.cacheReadTokens
            self.o = record.outputTokens
        }

        public func toRecord(conversationId: String) -> TranscriptRecord {
            TranscriptRecord(
                timestamp: Date(timeIntervalSince1970: t),
                model: m,
                inputTokens: i,
                cacheReadTokens: c,
                outputTokens: o,
                conversationId: conversationId
            )
        }
    }

    private struct StorageFile: VersionedJSONPayload {
        var version: Int
        var updatedAt: Date
        var conversations: [String: [CompactEntry]]
    }

    private struct State: Sendable {
        var conversations: [String: [CompactEntry]] = [:]
        var cachedRecords: [TranscriptRecord] = []
        var loaded = false
        var readOnlyFutureVersion = false
        var hasUnflushedChanges = false
        var lastFlushAt: Date = .distantPast
        var mutationGeneration: UInt64 = 0

        mutating func rebuildRecordCache() {
            var rebuilt: [TranscriptRecord] = []
            rebuilt.reserveCapacity(conversations.values.reduce(0) { $0 + $1.count })
            for (convId, entries) in conversations {
                for entry in entries {
                    rebuilt.append(entry.toRecord(conversationId: convId))
                }
            }
            cachedRecords = rebuilt
        }
    }

    public static var defaultStorageDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("AntigravityUsageMonitor", isDirectory: true)
    }

    public static var defaultLedgerURL: URL {
        defaultStorageDirectory.appendingPathComponent("usage-monitor-ledger-v1.json", isDirectory: false)
    }

    public let fileURL: URL
    private let state = Mutex<State>(State())
    private let ioState = Mutex<UInt64>(0)

    public init(fileURL: URL = UsageLedger.defaultLedgerURL) {
        self.fileURL = fileURL
    }

    /// Merges changed live scanned records (grouped by conversationId) with persisted archived conversations.
    /// Any conversation deleted from disk retains its previously persisted numeric entries.
    public func mergeAndPersist(
        liveByConversation: [String: [TranscriptRecord]],
        now: Date = Date(),
        forceFlush: Bool = false
    ) -> (records: [TranscriptRecord], conversationCount: Int) {
        let canPersist = ensureLoaded(now: now)

        let compactByConversation: [(String, [CompactEntry])] = liveByConversation.compactMap { convId, liveRecords in
            guard !liveRecords.isEmpty else { return nil }
            return (convId, liveRecords.map(CompactEntry.init(from:)))
        }

        let (result, pendingFlush): ((records: [TranscriptRecord], conversationCount: Int), (StorageFile, UInt64)?) =
            state.withLock { s in
                var mutated = false
                for (convId, compact) in compactByConversation {
                    if s.conversations[convId] != compact {
                        s.conversations[convId] = compact
                        s.hasUnflushedChanges = true
                        s.mutationGeneration &+= 1
                        mutated = true
                    }
                }

                if mutated || (s.cachedRecords.isEmpty && !s.conversations.isEmpty) {
                    s.rebuildRecordCache()
                }

                let flushSnapshot: (StorageFile, UInt64)?
                if canPersist && !s.readOnlyFutureVersion && s.hasUnflushedChanges,
                   forceFlush || now.timeIntervalSince(s.lastFlushAt) >= 2.0 {
                    flushSnapshot = (
                        StorageFile(version: 1, updatedAt: now, conversations: s.conversations),
                        s.mutationGeneration
                    )
                } else {
                    flushSnapshot = nil
                }

                return ((s.cachedRecords, s.conversations.count), flushSnapshot)
            }

        if let (payload, generation) = pendingFlush {
            persist(payload: payload, generation: generation, now: now)
        }

        return result
    }

    /// Synchronously flushes any pending buffered writes to disk (safe for `applicationWillTerminate`).
    public func flush(now: Date = Date()) {
        let pending: (StorageFile, UInt64)? = state.withLock { s in
            guard s.loaded && !s.readOnlyFutureVersion && s.hasUnflushedChanges else { return nil }
            return (
                StorageFile(version: 1, updatedAt: now, conversations: s.conversations),
                s.mutationGeneration
            )
        }
        guard let (payload, generation) = pending else { return }
        persist(payload: payload, generation: generation, now: now)
    }

    /// Returns `true` when safe to persist back to disk; returns `false` on symlink / transient read I/O errors
    /// or future schema versions so we never clobber an unreadable or newer existing file.
    private func ensureLoaded(now: Date) -> Bool {
        if let already = state.withLock({ s -> Bool? in
            s.loaded ? !s.readOnlyFutureVersion : nil
        }) {
            return already
        }

        return ioState.withLock { _ in
            if let already = state.withLock({ s -> Bool? in
                s.loaded ? !s.readOnlyFutureVersion : nil
            }) {
                return already
            }

            let loadResult: VersionedJSONLoadResult<StorageFile> = VersionedJSONFileStore.load(
                from: fileURL,
                supportedVersion: 1,
                now: now,
                dateDecodingStrategy: .iso8601
            )

            return state.withLock { s in
                switch loadResult {
                case .empty:
                    s.loaded = true
                    return true
                case .loaded(let decoded):
                    s.conversations = decoded.conversations
                    s.rebuildRecordCache()
                    s.loaded = true
                    return true
                case .futureVersion:
                    s.readOnlyFutureVersion = true
                    s.loaded = true
                    return false
                case .unreadable:
                    return false
                }
            }
        }
    }

    private func persist(payload: StorageFile, generation: UInt64, now: Date) {
        guard let data = VersionedJSONFileStore.encode(payload, dateEncodingStrategy: .iso8601) else {
            return
        }

        let wrote = ioState.withLock { lastPersisted -> Bool in
            if generation < lastPersisted {
                return false
            }
            guard VersionedJSONFileStore.saveData(data, to: fileURL) else {
                return false
            }
            lastPersisted = generation
            return true
        }

        if wrote {
            state.withLock { s in
                s.lastFlushAt = now
                if s.mutationGeneration == generation {
                    s.hasUnflushedChanges = false
                }
            }
        }
    }
}
