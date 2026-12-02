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
        /// Optional thinking tokens (strictly `> 0 && <= o`).
        public let k: Int?
        /// Optional TTFT in milliseconds (`>= 0`).
        public let f: Int?
        /// Optional streaming generation duration in milliseconds (`> 0`).
        public let s: Int?

        enum CodingKeys: String, CodingKey {
            case t, m, i, c, o, k, f, s
        }

        public init(
            t: Double,
            m: String,
            i: Int,
            c: Int,
            o: Int,
            k: Int? = nil,
            f: Int? = nil,
            s: Int? = nil
        ) {
            let scaledT = (t * 1000.0).rounded()
            if scaledT.isFinite && abs(scaledT) < 9_000_000_000_000_000.0 {
                self.t = scaledT / 1000.0
            } else {
                self.t = 0
            }
            self.m = m
            self.i = max(0, i)
            self.c = max(0, c)
            self.o = max(0, o)
            if let k, k > 0, k <= self.o {
                self.k = k
            } else {
                self.k = nil
            }
            if let f, f >= 0, f <= TranscriptRecord.maxTelemetryDurationMs {
                self.f = f
            } else {
                self.f = nil
            }
            if let s, s > 0, s <= TranscriptRecord.maxTelemetryDurationMs {
                self.s = s
            } else {
                self.s = nil
            }
        }

        public init(from record: TranscriptRecord) {
            let raw = record.timestamp.timeIntervalSince1970
            self.init(
                t: raw,
                m: record.model,
                i: record.inputTokens,
                c: record.cacheReadTokens,
                o: record.outputTokens,
                k: record.thinkingTokens,
                f: record.ttftMs,
                s: record.streamingMs
            )
        }

        /// Fault-tolerant per-field decoder for optional `k/f/s`: invalid optional fields are silently dropped
        /// while preserving the base `t/m/i/c/o` ledger entry.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let rawT = try container.decode(Double.self, forKey: .t)
            let rawM = try container.decode(String.self, forKey: .m)
            let rawI = try container.decode(Int.self, forKey: .i)
            let rawC = try container.decode(Int.self, forKey: .c)
            let rawO = try container.decode(Int.self, forKey: .o)

            func decodeOptionalInt(_ key: CodingKeys) -> Int? {
                if let intVal = try? container.decodeIfPresent(Int.self, forKey: key) {
                    return intVal
                }
                if let dblVal = try? container.decodeIfPresent(Double.self, forKey: key),
                   dblVal.isFinite {
                    let rounded = dblVal.rounded()
                    // Guard strictly within IEEE-754 exact/safe range before Int conversion to prevent runtime trap.
                    if rounded >= -9_000_000_000_000_000.0 && rounded <= 9_000_000_000_000_000.0 {
                        return Int(exactly: rounded)
                    }
                }
                return nil
            }

            let rawK = decodeOptionalInt(.k)
            let rawF = decodeOptionalInt(.f)
            let rawS = decodeOptionalInt(.s)

            self.init(t: rawT, m: rawM, i: rawI, c: rawC, o: rawO, k: rawK, f: rawF, s: rawS)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(t, forKey: .t)
            try container.encode(m, forKey: .m)
            try container.encode(i, forKey: .i)
            try container.encode(c, forKey: .c)
            try container.encode(o, forKey: .o)
            try container.encodeIfPresent(k, forKey: .k)
            try container.encodeIfPresent(f, forKey: .f)
            try container.encodeIfPresent(s, forKey: .s)
        }

        public func toRecord(conversationId: String) -> TranscriptRecord {
            TranscriptRecord(
                timestamp: Date(timeIntervalSince1970: t),
                model: m,
                inputTokens: i,
                cacheReadTokens: c,
                outputTokens: o,
                conversationId: conversationId,
                thinkingTokens: k,
                ttftMs: f,
                streamingMs: s
            )
        }

        /// Identity equality `(roundMs(t), i, c, o)` used for monotonic alignment and prefix truncation protection.
        public static func sameIdentity(_ lhs: CompactEntry, _ rhs: CompactEntry) -> Bool {
            (lhs.t * 1000.0).rounded() == (rhs.t * 1000.0).rounded()
                && lhs.i == rhs.i
                && lhs.c == rhs.c
                && lhs.o == rhs.o
        }

        /// Full content equality including model and optional telemetry fields, used to decide persistence writes.
        public static func sameContent(_ lhs: CompactEntry, _ rhs: CompactEntry) -> Bool {
            sameIdentity(lhs, rhs)
                && lhs.m == rhs.m
                && lhs.k == rhs.k
                && lhs.f == rhs.f
                && lhs.s == rhs.s
        }

        /// Monotonic field-level merge for two entries with identical `(t, i, c, o)`:
        /// optional `k/f/s` never downgrade to nil, and model priority strictly upgrades (Level 3 > Level 2 > Level 1).
        public static func mergeMonotonic(existing: CompactEntry, incoming: CompactEntry) -> CompactEntry {
            let oldLevel = ConversationTelemetryReader.modelPriorityLevel(existing.m)
            let newLevel = ConversationTelemetryReader.modelPriorityLevel(incoming.m)
            let mergedModel: String = (newLevel >= oldLevel) ? incoming.m : existing.m
            return CompactEntry(
                t: incoming.t,
                m: mergedModel,
                i: incoming.i,
                c: incoming.c,
                o: incoming.o,
                k: incoming.k ?? existing.k,
                f: incoming.f ?? existing.f,
                s: incoming.s ?? existing.s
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
                    let merged = Self.mergeConversationEntries(existing: s.conversations[convId], incoming: compact)
                    if !Self.entriesContentEqual(s.conversations[convId], merged) {
                        s.conversations[convId] = merged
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

    /// Arbitrary-length common-prefix monotonic merge with short-scan truncation guard.
    static func mergeConversationEntries(existing: [CompactEntry]?, incoming: [CompactEntry]) -> [CompactEntry] {
        guard let existing, !existing.isEmpty else {
            return incoming
        }

        // Short-scan truncation guard: if incoming is a strict identity prefix of existing,
        // keep full existing length and monotonically merge the prefix in place.
        if incoming.count < existing.count {
            var isIdentityPrefix = true
            for idx in 0..<incoming.count {
                if !CompactEntry.sameIdentity(existing[idx], incoming[idx]) {
                    isIdentityPrefix = false
                    break
                }
            }
            if isIdentityPrefix {
                var merged = existing
                for idx in 0..<incoming.count {
                    merged[idx] = CompactEntry.mergeMonotonic(existing: existing[idx], incoming: incoming[idx])
                }
                return merged
            }
        }

        // General path: monotonically merge matching positions across common prefix, append remainder.
        var merged = incoming
        let prefixLen = min(existing.count, incoming.count)
        for idx in 0..<prefixLen {
            if CompactEntry.sameIdentity(existing[idx], incoming[idx]) {
                merged[idx] = CompactEntry.mergeMonotonic(existing: existing[idx], incoming: incoming[idx])
            }
        }
        return merged
    }

    private static func entriesContentEqual(_ lhs: [CompactEntry]?, _ rhs: [CompactEntry]) -> Bool {
        guard let lhs, lhs.count == rhs.count else { return false }
        for idx in 0..<lhs.count {
            if !CompactEntry.sameContent(lhs[idx], rhs[idx]) {
                return false
            }
        }
        return true
    }
}
