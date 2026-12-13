import Foundation
import Synchronization

public enum TranscriptSourceKind: String, Codable, Sendable, Equatable {
    case desktop
    case cli
    case external
}

public struct ConversationSourceAttribution: Codable, Sendable, Equatable {
    public let sourceId: String
    public let kind: TranscriptSourceKind
    public let label: String?

    public init(sourceId: String, kind: TranscriptSourceKind, label: String? = nil) {
        self.sourceId = sourceId
        self.kind = kind
        self.label = label
    }
}

/// Privacy-safe non-path attribution index (`usage-monitor-attribution-v1.json`) mapping `conversationId`
/// to `{ sourceId, kind, label }` so archived ledger conversations retain their source badge and
/// cross-account quota calibration exclusion even after `brain/` cleanup or source removal.
public final class SourceAttributionStore: Sendable {
    public static let defaultAttributionURL: URL = UsageLedger.defaultStorageDirectory
        .appendingPathComponent("usage-monitor-attribution-v1.json", isDirectory: false)

    private struct StorageFile: VersionedJSONPayload {
        var version: Int
        var updatedAt: Date
        var conversations: [String: ConversationSourceAttribution]
    }

    private struct State: Sendable {
        var conversations: [String: ConversationSourceAttribution] = [:]
        var loaded = false
        var readOnlyFutureVersion = false
        var hasUnflushedChanges = false
        var lastFlushAt: Date = .distantPast
        var mutationGeneration: UInt64 = 0
    }

    public let fileURL: URL
    private let state = Mutex<State>(State())
    private let ioState = Mutex<UInt64>(0)

    public init(fileURL: URL = SourceAttributionStore.defaultAttributionURL) {
        self.fileURL = fileURL
    }

    public func mergeAndPersist(
        updates: [String: ConversationSourceAttribution],
        now: Date = Date(),
        forceFlush: Bool = false
    ) -> [String: ConversationSourceAttribution] {
        let canPersist = ensureLoaded(now: now)

        let (result, pendingFlush): ([String: ConversationSourceAttribution], (StorageFile, UInt64)?) =
            state.withLock { s in
                for (cid, incoming) in updates where !cid.isEmpty {
                    if s.conversations[cid] != incoming {
                        s.conversations[cid] = incoming
                        s.hasUnflushedChanges = true
                        s.mutationGeneration &+= 1
                    }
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

                return (s.conversations, flushSnapshot)
            }

        if let (payload, generation) = pendingFlush {
            persist(payload: payload, generation: generation, now: now)
        }
        return result
    }

    public func snapshot(now: Date = Date()) -> [String: ConversationSourceAttribution] {
        _ = ensureLoaded(now: now)
        return state.withLock { $0.conversations }
    }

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
