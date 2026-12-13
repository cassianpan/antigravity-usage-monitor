import CryptoKit
import Foundation
import Synchronization

public enum ExternalSourceStatus: String, Codable, Sendable, Equatable {
    case pending
    case enabled
    case disabled
}

public enum ExternalSourceOrigin: String, Codable, Sendable, Equatable {
    case discovered
    case manual
}

public struct ExternalSourceEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var label: String
    public let rootPath: String
    public var status: ExternalSourceStatus
    public let origin: ExternalSourceOrigin
    public let discoveredBy: String?
    public var includeInQuotaCalibration: Bool
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: String,
        label: String,
        rootPath: String,
        status: ExternalSourceStatus,
        origin: ExternalSourceOrigin,
        discoveredBy: String? = nil,
        includeInQuotaCalibration: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.label = ExternalSourceStore.sanitizeLabel(label, fallbackPath: rootPath)
        self.rootPath = rootPath
        self.status = status
        self.origin = origin
        self.discoveredBy = discoveredBy
        self.includeInQuotaCalibration = includeInQuotaCalibration
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var brainDirectory: URL {
        URL(fileURLWithPath: rootPath, isDirectory: true).appendingPathComponent("brain", isDirectory: true)
    }

    public var conversationsDirectory: URL {
        URL(fileURLWithPath: rootPath, isDirectory: true).appendingPathComponent("conversations", isDirectory: true)
    }

    public var summaryDatabaseURL: URL {
        URL(fileURLWithPath: rootPath, isDirectory: true).appendingPathComponent("conversation_summaries.db", isDirectory: false)
    }

    public func toTranscriptSource() -> TranscriptSource {
        TranscriptSource(
            brainDirectory: brainDirectory,
            conversationsDirectory: conversationsDirectory,
            sourceId: id,
            sourceKind: .external,
            displayLabel: label,
            includeInQuotaCalibration: includeInQuotaCalibration
        )
    }
}

public struct ExternalSourceSnapshot: Sendable, Equatable {
    public let sources: [ExternalSourceEntry]
    public let ignoredPaths: [String]
    public let isReadOnlyFutureVersion: Bool
    public let generation: UInt64
}

public enum ExternalSourceMutationResult: Sendable, Equatable {
    case added(ExternalSourceEntry)
    case reactivated(ExternalSourceEntry)
    case rejected(String)
}

/// Persists discovered and manually configured external `agy` data roots (`usage-monitor-sources-v1.json`)
/// under `~/Library/Application Support/AntigravityUsageMonitor/` for shared consumption with the Plugin.
public final class ExternalSourceStore: Sendable {
    public static let defaultSourcesURL: URL = UsageLedger.defaultStorageDirectory
        .appendingPathComponent("usage-monitor-sources-v1.json", isDirectory: false)

    private struct StorageFile: VersionedJSONPayload {
        var version: Int
        var updatedAt: Date
        var sources: [ExternalSourceEntry]
        var ignoredPaths: [String]
        var retiredIdsByPath: [String: String]?
    }

    private struct State: Sendable {
        var sources: [ExternalSourceEntry] = []
        var ignoredPaths: [String] = []
        var retiredIdsByPath: [String: String] = [:]
        var loaded = false
        var readOnlyFutureVersion = false
        var generation: UInt64 = 0
    }

    public let fileURL: URL
    private let excludedDefaultCanonicalPaths: Set<String>
    private let state = Mutex<State>(State())
    private let ioLock = Mutex<Void>(())

    public init(
        fileURL: URL = ExternalSourceStore.defaultSourcesURL,
        excludedDefaultRoots: [URL] = ExternalSourceStore.defaultExcludedRootURLs
    ) {
        self.fileURL = fileURL
        var excluded = Set<String>()
        for url in excludedDefaultRoots {
            if let canonical = PathSafety.canonicalSystemPrefixPath(url.path) {
                excluded.insert(canonical)
            }
            excluded.insert(url.standardizedFileURL.path)
        }
        self.excludedDefaultCanonicalPaths = excluded
    }

    public static var defaultExcludedRootURLs: [URL] {
        [
            TranscriptIndex.defaultBrainDirectory.deletingLastPathComponent(),
            TranscriptIndex.defaultCLIBrainDirectory.deletingLastPathComponent(),
        ]
    }

    public func snapshot(now: Date = Date()) -> ExternalSourceSnapshot {
        _ = ensureLoaded(now: now)
        return state.withLock { s in
            ExternalSourceSnapshot(
                sources: s.sources,
                ignoredPaths: s.ignoredPaths,
                isReadOnlyFutureVersion: s.readOnlyFutureVersion,
                generation: s.generation
            )
        }
    }

    public func enabledSources(now: Date = Date()) -> [ExternalSourceEntry] {
        snapshot(now: now).sources.filter { $0.status == .enabled }
    }

    /// Registers an auto-discovered external root silently as `.enabled` (quota calibration off by default).
    /// Returns the created entry, or `nil` if rejected, duplicate, ignored, or read-only.
    @discardableResult
    public func registerDiscovered(
        rootPath: String,
        label: String,
        discoveredBy: String,
        now: Date = Date()
    ) -> ExternalSourceEntry? {
        guard let normalizedRoot = validateCandidateRoot(rootPath) else {
            return nil
        }

        return ioLock.withLock { _ in
            guard ensureLoadedLocked(now: now) else { return nil }
            let cleanLabel = Self.sanitizeLabel(label, fallbackPath: normalizedRoot)

            let created: ExternalSourceEntry? = state.withLock { s in
                guard !s.readOnlyFutureVersion else { return nil }
                if s.ignoredPaths.contains(where: { Self.pathsEquivalent($0, normalizedRoot) }) {
                    return nil
                }
                if s.sources.contains(where: { Self.pathsEquivalent($0.rootPath, normalizedRoot) }) {
                    return nil
                }
                let restoredId = Self.popRetiredId(forPath: normalizedRoot, in: &s.retiredIdsByPath)
                let entry = ExternalSourceEntry(
                    id: restoredId ?? Self.makeSourceId(forPath: normalizedRoot),
                    label: cleanLabel,
                    rootPath: normalizedRoot,
                    status: .enabled,
                    origin: .discovered,
                    discoveredBy: discoveredBy,
                    includeInQuotaCalibration: false,
                    createdAt: now,
                    updatedAt: now
                )
                s.sources.append(entry)
                s.generation &+= 1
                return entry
            }

            guard let entry = created else { return nil }
            guard persistLocked(now: now) else {
                state.withLock { s in
                    s.sources.removeAll { $0.id == entry.id }
                    s.generation &+= 1
                }
                return nil
            }
            return entry
        }
    }

    @discardableResult
    public func addOrUpdateManual(
        rootPath: String,
        label: String,
        includeInQuotaCalibration: Bool = false,
        now: Date = Date()
    ) -> ExternalSourceMutationResult {
        guard rootPath.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") else {
            return .rejected("必须使用绝对路径")
        }
        guard let normalizedRoot = validateCandidateRoot(rootPath) else {
            return .rejected("路径无效、为系统默认目录或包含符号链接")
        }

        return ioLock.withLock { _ in
            guard ensureLoadedLocked(now: now) else {
                return .rejected("来源配置文件不可写或版本高于当前支持范围")
            }
            let cleanLabel = Self.sanitizeLabel(label, fallbackPath: normalizedRoot)
            let previousState = state.withLock { $0 }

            let outcome: ExternalSourceMutationResult = state.withLock { s in
                guard !s.readOnlyFutureVersion else {
                    return .rejected("来源配置文件版本高于当前支持范围")
                }
                s.ignoredPaths.removeAll { Self.pathsEquivalent($0, normalizedRoot) }
                if let idx = s.sources.firstIndex(where: { Self.pathsEquivalent($0.rootPath, normalizedRoot) }) {
                    var updated = s.sources[idx]
                    updated.status = .enabled
                    updated.label = cleanLabel
                    updated.includeInQuotaCalibration = includeInQuotaCalibration
                    updated.updatedAt = now
                    s.sources[idx] = updated
                    s.generation &+= 1
                    return .reactivated(updated)
                } else {
                    let restoredId = Self.popRetiredId(forPath: normalizedRoot, in: &s.retiredIdsByPath)
                    let entry = ExternalSourceEntry(
                        id: restoredId ?? Self.makeSourceId(forPath: normalizedRoot),
                        label: cleanLabel,
                        rootPath: normalizedRoot,
                        status: .enabled,
                        origin: .manual,
                        discoveredBy: nil,
                        includeInQuotaCalibration: includeInQuotaCalibration,
                        createdAt: now,
                        updatedAt: now
                    )
                    s.sources.append(entry)
                    s.generation &+= 1
                    return .added(entry)
                }
            }

            if case .rejected = outcome {
                return outcome
            }
            guard persistLocked(now: now) else {
                state.withLock { s in
                    s.sources = previousState.sources
                    s.ignoredPaths = previousState.ignoredPaths
                    s.retiredIdsByPath = previousState.retiredIdsByPath
                    s.generation &+= 1
                }
                return .rejected("无法安全保存来源配置（父目录可能包含符号链接）")
            }
            return outcome
        }
    }

    @discardableResult
    public func setEnabled(id: String, enabled: Bool, now: Date = Date()) -> Bool {
        mutateEntry(id: id, now: now) { entry in
            let next: ExternalSourceStatus = enabled ? .enabled : .disabled
            guard entry.status != next else { return false }
            entry.status = next
            entry.updatedAt = now
            return true
        }
    }

    @discardableResult
    public func setQuotaCalibration(id: String, included: Bool, now: Date = Date()) -> Bool {
        mutateEntry(id: id, now: now) { entry in
            guard entry.includeInQuotaCalibration != included else { return false }
            entry.includeInQuotaCalibration = included
            entry.updatedAt = now
            return true
        }
    }

    @discardableResult
    public func rename(id: String, label: String, now: Date = Date()) -> Bool {
        mutateEntry(id: id, now: now) { entry in
            let clean = Self.sanitizeLabel(label, fallbackPath: entry.rootPath)
            guard entry.label != clean else { return false }
            entry.label = clean
            entry.updatedAt = now
            return true
        }
    }

    @discardableResult
    public func remove(id: String, suppressRediscovery: Bool = true, now: Date = Date()) -> Bool {
        ioLock.withLock { _ in
            guard ensureLoadedLocked(now: now) else { return false }
            let previousState = state.withLock { $0 }
            let changed: Bool = state.withLock { s in
                guard !s.readOnlyFutureVersion,
                      let idx = s.sources.firstIndex(where: { $0.id == id }) else {
                    return false
                }
                let removed = s.sources.remove(at: idx)
                let deterministicId = Self.makeSourceId(forPath: removed.rootPath)
                if removed.id != deterministicId {
                    Self.storeRetiredId(removed.id, forPath: removed.rootPath, in: &s.retiredIdsByPath)
                }
                if suppressRediscovery {
                    if !s.ignoredPaths.contains(where: { Self.pathsEquivalent($0, removed.rootPath) }) {
                        s.ignoredPaths.append(removed.rootPath)
                    }
                }
                s.generation &+= 1
                return true
            }
            guard changed else { return false }
            if !persistLocked(now: now) {
                state.withLock { s in
                    s.sources = previousState.sources
                    s.ignoredPaths = previousState.ignoredPaths
                    s.retiredIdsByPath = previousState.retiredIdsByPath
                    s.generation &+= 1
                }
                return false
            }
            return true
        }
    }

    // MARK: - Helpers

    private func mutateEntry(
        id: String,
        now: Date,
        _ transform: (inout ExternalSourceEntry) -> Bool
    ) -> Bool {
        ioLock.withLock { _ in
            guard ensureLoadedLocked(now: now) else { return false }
            let previousSources = state.withLock { $0.sources }
            let changed: Bool = state.withLock { s in
                guard !s.readOnlyFutureVersion,
                      let idx = s.sources.firstIndex(where: { $0.id == id }) else {
                    return false
                }
                var copy = s.sources[idx]
                guard transform(&copy) else { return false }
                s.sources[idx] = copy
                s.generation &+= 1
                return true
            }
            guard changed else { return false }
            if !persistLocked(now: now) {
                state.withLock { s in
                    s.sources = previousSources
                    s.generation &+= 1
                }
                return false
            }
            return true
        }
    }

    private func ensureLoaded(now: Date) -> Bool {
        if let ready = state.withLock({ s -> Bool? in
            s.loaded ? !s.readOnlyFutureVersion : nil
        }) {
            return ready
        }
        return ioLock.withLock { _ in
            ensureLoadedLocked(now: now)
        }
    }

    private func ensureLoadedLocked(now: Date) -> Bool {
        if let ready = state.withLock({ s -> Bool? in
            s.loaded ? !s.readOnlyFutureVersion : nil
        }) {
            return ready
        }

        let loadResult: VersionedJSONLoadResult<StorageFile> = VersionedJSONFileStore.load(
            from: fileURL,
            supportedVersion: 1,
            now: now,
            dateDecodingStrategy: .iso8601
        )

        let outcome = state.withLock { s -> (ready: Bool, shouldPersistMigration: Bool) in
            switch loadResult {
            case .empty:
                s.loaded = true
                return (true, false)
            case .loaded(let decoded):
                var cleanSources: [ExternalSourceEntry] = []
                var seenPaths: [String] = []
                var didMigratePending = false
                for entry in decoded.sources {
                    guard let validRoot = validateStoredRoot(entry.rootPath) else { continue }
                    guard !seenPaths.contains(where: { Self.pathsEquivalent($0, validRoot) }) else { continue }
                    seenPaths.append(validRoot)
                    if entry.status == .pending {
                        didMigratePending = true
                    }
                    cleanSources.append(ExternalSourceEntry(
                        id: entry.id,
                        label: entry.label,
                        rootPath: validRoot,
                        status: entry.status == .pending ? .enabled : entry.status,
                        origin: entry.origin,
                        discoveredBy: entry.discoveredBy,
                        includeInQuotaCalibration: entry.includeInQuotaCalibration,
                        createdAt: entry.createdAt,
                        updatedAt: entry.updatedAt
                    ))
                }
                s.sources = cleanSources
                s.ignoredPaths = decoded.ignoredPaths.compactMap { PathSafety.canonicalSystemPrefixPath($0) }
                var cleanRetired: [String: String] = [:]
                if let rawRetired = decoded.retiredIdsByPath {
                    for (rawPath, retiredId) in rawRetired {
                        let cleanId = retiredId.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanId.isEmpty,
                              let canonicalPath = PathSafety.canonicalSystemPrefixPath(rawPath) else {
                            continue
                        }
                        cleanRetired[canonicalPath] = cleanId
                    }
                }
                s.retiredIdsByPath = cleanRetired
                s.loaded = true
                s.generation &+= 1
                return (true, didMigratePending)
            case .futureVersion:
                s.readOnlyFutureVersion = true
                s.loaded = true
                return (false, false)
            case .unreadable:
                return (false, false)
            }
        }
        if outcome.shouldPersistMigration {
            _ = persistLocked(now: now)
        }
        return outcome.ready
    }

    private func persistLocked(now: Date) -> Bool {
        let payload = state.withLock { s in
            StorageFile(
                version: 1,
                updatedAt: now,
                sources: s.sources,
                ignoredPaths: s.ignoredPaths,
                retiredIdsByPath: s.retiredIdsByPath.isEmpty ? nil : s.retiredIdsByPath
            )
        }
        guard let data = VersionedJSONFileStore.encode(payload, dateEncodingStrategy: .iso8601) else {
            return false
        }
        return VersionedJSONFileStore.saveData(data, to: fileURL)
    }

    private func validateStoredRoot(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        guard let canonical = PathSafety.canonicalSystemPrefixPath(trimmed) else { return nil }
        guard PathSafety.isDirectoryPathSymlinkFreeAllowingMissing(atPath: canonical) else { return nil }

        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        if excludedDefaultCanonicalPaths.contains(canonical) || excludedDefaultCanonicalPaths.contains(standardized) {
            return nil
        }
        return canonical
    }

    private func validateCandidateRoot(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        guard let canonical = PathSafety.canonicalSystemPrefixPath(trimmed) else { return nil }
        guard PathSafety.isExistingDirectorySymlinkFree(atPath: canonical) else { return nil }

        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        if excludedDefaultCanonicalPaths.contains(canonical) || excludedDefaultCanonicalPaths.contains(standardized) {
            return nil
        }
        return canonical
    }

    private static func popRetiredId(forPath path: String, in map: inout [String: String]) -> String? {
        guard let matchingKey = map.keys.first(where: { pathsEquivalent($0, path) }) else {
            return nil
        }
        return map.removeValue(forKey: matchingKey)
    }

    private static func storeRetiredId(_ id: String, forPath path: String, in map: inout [String: String]) {
        for key in map.keys.filter({ pathsEquivalent($0, path) }) {
            map.removeValue(forKey: key)
        }
        map[path] = id
    }

    private static func pathsEquivalent(_ lhs: String, _ rhs: String) -> Bool {
        let l = PathSafety.canonicalSystemPrefixPath(lhs) ?? lhs
        let r = PathSafety.canonicalSystemPrefixPath(rhs) ?? rhs
        return l == r
    }

    private static func makeSourceId(forPath canonicalPath: String) -> String {
        let digest = SHA256.hash(data: Data(canonicalPath.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "ext-" + String(hex.prefix(16))
    }

    public static func sanitizeLabel(_ raw: String, fallbackPath: String) -> String {
        let collapsed = raw
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String
        if !collapsed.isEmpty {
            base = collapsed
        } else {
            let folder = URL(fileURLWithPath: fallbackPath).lastPathComponent
            base = folder.isEmpty ? "External" : folder
        }
        if base.count <= 40 {
            return base
        }
        return String(base.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
