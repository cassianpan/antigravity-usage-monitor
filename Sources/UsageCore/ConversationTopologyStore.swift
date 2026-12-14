import Foundation
import Synchronization

/// Privacy-safe persisted collaboration topology store (`usage-monitor-topology-v1.json`).
/// Stores ONLY non-trivial `(parentConversationId?, rootConversationId, nestingDepth, mode, isBuiltinSubagent?)`
/// per conversation ID — never titles, `agent_name` text, prompts, paths, or credentials — so cold starts,
/// transient SQLite busy locks, and historical DB/brain cleanup never erase collaboration source attribution.
public final class ConversationTopologyStore: Sendable {
    public static let defaultTopologyURL: URL = UsageLedger.defaultStorageDirectory
        .appendingPathComponent("usage-monitor-topology-v1.json", isDirectory: false)

    private struct StorageFile: VersionedJSONPayload {
        var version: Int
        var updatedAt: Date
        var conversations: [String: PersistedTopologyEntry]

        private enum CodingKeys: String, CodingKey {
            case version
            case updatedAt
            case conversations
        }

        init(version: Int, updatedAt: Date, conversations: [String: PersistedTopologyEntry]) {
            self.version = version
            self.updatedAt = updatedAt
            self.conversations = conversations
        }

        /// Fault-tolerant per-entry decoding so a single malformed entry cannot drop the entire topology cache.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.version = try container.decode(Int.self, forKey: .version)
            self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
            let rawMap = try container.decode([String: LossyPersistedEntry].self, forKey: .conversations)
            var clean: [String: PersistedTopologyEntry] = [:]
            clean.reserveCapacity(rawMap.count)
            for (rawCid, box) in rawMap {
                let cid = rawCid.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cid.isEmpty, let entry = box.value else { continue }
                if ConversationTopologyClassifier.isNonTrivial(entry, conversationId: cid) {
                    clean[cid] = entry
                }
            }
            self.conversations = clean
        }
    }

    private struct LossyPersistedEntry: Decodable {
        let value: PersistedTopologyEntry?

        init(from decoder: any Decoder) throws {
            self.value = try? PersistedTopologyEntry(from: decoder)
        }
    }

    private struct State: Sendable {
        var conversations: [String: PersistedTopologyEntry] = [:]
        var loaded = false
        var readOnlyFutureVersion = false
        var hasUnflushedChanges = false
        var lastFlushAt: Date = .distantPast
        var mutationGeneration: UInt64 = 0
        var isClosed = false
    }

    public let fileURL: URL
    private let state = Mutex<State>(State())
    private let ioState = Mutex<UInt64>(0)

    public init(fileURL: URL = ConversationTopologyStore.defaultTopologyURL) {
        self.fileURL = fileURL
    }

    public func snapshot(now: Date = Date()) -> [String: PersistedTopologyEntry] {
        _ = ensureLoaded(now: now)
        return state.withLock { $0.conversations }
    }

    /// Resolves live DB rows + `swarm.json` coordinators against persisted topology, updates
    /// persisted state monotonically, and flushes changes atomically (respecting shutdown barrier).
    public func mergeAndPersist(
        liveRows: [RawTopologyRow],
        swarmCoordinatorIds: Set<String>,
        now: Date = Date(),
        forceFlush: Bool = false
    ) -> [String: ConversationTopologyNode] {
        let canPersist = ensureLoaded(now: now)

        let (nodes, pendingFlush): ([String: ConversationTopologyNode], (StorageFile, UInt64)?) =
            state.withLock { s in
                if s.isClosed {
                    let frozen = ConversationTopologyClassifier.resolveMerged(
                        liveRows: [],
                        swarmCoordinatorIds: [],
                        persisted: s.conversations
                    ).nodes
                    return (frozen, nil)
                }

                let resolved = ConversationTopologyClassifier.resolveMerged(
                    liveRows: liveRows,
                    swarmCoordinatorIds: swarmCoordinatorIds,
                    persisted: s.conversations
                )

                if resolved.persistedEntries != s.conversations {
                    s.conversations = resolved.persistedEntries
                    s.hasUnflushedChanges = true
                    s.mutationGeneration &+= 1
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

                return (resolved.nodes, flushSnapshot)
            }

        if let (payload, generation) = pendingFlush {
            persist(payload: payload, generation: generation, now: now, allowWhenClosed: false)
        }
        return nodes
    }

    public func flush(now: Date = Date()) {
        let pending: (StorageFile, UInt64)? = state.withLock { s in
            guard s.loaded && !s.isClosed && !s.readOnlyFutureVersion && s.hasUnflushedChanges else { return nil }
            return (
                StorageFile(version: 1, updatedAt: now, conversations: s.conversations),
                s.mutationGeneration
            )
        }
        guard let (payload, generation) = pending else { return }
        persist(payload: payload, generation: generation, now: now, allowWhenClosed: false)
    }

    /// Shutdown barrier: marks the store closed so detached background refreshes can no longer
    /// mutate state or schedule disk writes, waits for any in-flight disk I/O to finish,
    /// and synchronously flushes the final dirty generation.
    public func closeAndFlush(now: Date = Date()) {
        let pending: (StorageFile, UInt64)? = state.withLock { s in
            s.isClosed = true
            guard s.loaded && !s.readOnlyFutureVersion && s.hasUnflushedChanges else { return nil }
            return (
                StorageFile(version: 1, updatedAt: now, conversations: s.conversations),
                s.mutationGeneration
            )
        }
        if let (payload, generation) = pending {
            persist(payload: payload, generation: generation, now: now, allowWhenClosed: true)
        } else {
            // Drain any in-flight ensureLoaded / persist holding ioState before returning.
            ioState.withLock { _ in }
        }
    }

    private func ensureLoaded(now: Date) -> Bool {
        if let already = state.withLock({ s -> Bool? in
            if s.isClosed { return false }
            return s.loaded ? !s.readOnlyFutureVersion : nil
        }) {
            return already
        }

        return ioState.withLock { _ in
            if let already = state.withLock({ s -> Bool? in
                if s.isClosed { return false }
                return s.loaded ? !s.readOnlyFutureVersion : nil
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
                if s.isClosed { return false }
                switch loadResult {
                case .empty:
                    s.loaded = true
                    return true
                case .loaded(let decoded):
                    s.conversations = decoded.conversations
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

    private func persist(payload: StorageFile, generation: UInt64, now: Date, allowWhenClosed: Bool) {
        guard let data = VersionedJSONFileStore.encode(payload, dateEncodingStrategy: .iso8601) else {
            return
        }

        let wrote = ioState.withLock { lastPersisted -> Bool in
            if !allowWhenClosed && state.withLock({ $0.isClosed }) {
                return false
            }
            if generation <= lastPersisted {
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
