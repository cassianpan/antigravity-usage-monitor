import Darwin
import Foundation
import SQLite3
import Synchronization

public enum RunningAgentSource: String, Sendable, Equatable {
    case desktop
    case cli
    case external
}

public struct ExternalAgentDatabaseSpec: Sendable, Equatable {
    public let sourceId: String
    public let label: String
    public let databaseURL: URL
    public let processAlive: Bool

    public init(sourceId: String, label: String, databaseURL: URL, processAlive: Bool) {
        self.sourceId = sourceId
        self.label = label
        self.databaseURL = databaseURL
        self.processAlive = processAlive
    }
}

public struct RunningAgentInfo: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let source: RunningAgentSource
    public let sourceId: String?
    public let sourceLabel: String?
    public let workingDirectory: String?
    public let subagentCount: Int
    public let lastModifiedAt: Date?

    public init(
        id: String,
        title: String,
        source: RunningAgentSource,
        sourceId: String? = nil,
        sourceLabel: String? = nil,
        workingDirectory: String? = nil,
        subagentCount: Int = 0,
        lastModifiedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.source = source
        self.sourceId = sourceId
        self.sourceLabel = sourceLabel
        self.workingDirectory = workingDirectory
        self.subagentCount = subagentCount
        self.lastModifiedAt = lastModifiedAt
    }
}

public struct RunningAgentSummary: Sendable, Equatable {
    public let desktopAgents: [RunningAgentInfo]
    public let cliAgents: [RunningAgentInfo]
    public let externalAgents: [RunningAgentInfo]

    public init(
        desktopAgents: [RunningAgentInfo],
        cliAgents: [RunningAgentInfo],
        externalAgents: [RunningAgentInfo] = []
    ) {
        self.desktopAgents = desktopAgents
        self.cliAgents = cliAgents
        self.externalAgents = externalAgents
    }

    public static let empty = RunningAgentSummary(desktopAgents: [], cliAgents: [], externalAgents: [])

    public var desktopCount: Int { desktopAgents.count }
    public var cliCount: Int { cliAgents.count }
    public var externalCount: Int { externalAgents.count }
    public var totalCount: Int { desktopAgents.count + cliAgents.count + externalAgents.count }

    public var allAgents: [RunningAgentInfo] {
        (desktopAgents + cliAgents + externalAgents).sorted { lhs, rhs in
            let l = lhs.lastModifiedAt ?? .distantPast
            let r = rhs.lastModifiedAt ?? .distantPast
            if l != r { return l > r }
            return lhs.id < rhs.id
        }
    }
}

public enum TopologyQueryOutcome: Sendable, Equatable {
    case success([RawTopologyRow])
    case busy
    case unavailable
}

/// Read-only detector for currently running Antigravity desktop & CLI agents
/// via the local `conversation_summaries.db` SQLite databases (zero private APIs, zero third-party deps).
public struct RunningAgentDetector: Sendable {
    public typealias TopologyRowReader = @Sendable (URL) -> TopologyQueryOutcome

    private struct PreciseTimestamp: Sendable, Equatable {
        let date: Date
        let epochSec: Int64
        let nanos: Int
    }

    private struct RawStatusRow: Sendable {
        let id: String
        let title: String
        let status: String
        let killed: Int
        let nestingDepth: Int
        let parentId: String
        let rawSource: String
        let lastModified: PreciseTimestamp?

        var lastModifiedAt: Date? { lastModified?.date }
    }

    private final class StatusRowCache: Sendable {
        struct Entry: Sendable {
            let signature: String?
            let rows: [RawStatusRow]
        }

        private let state = Mutex<[String: Entry]>([:])

        func rowsIfSignatureMatches(_ signature: String, for key: String) -> [RawStatusRow]? {
            state.withLock { map in
                guard let entry = map[key], entry.signature == signature else { return nil }
                return entry.rows
            }
        }

        func lastKnownRows(for key: String) -> [RawStatusRow]? {
            state.withLock { $0[key]?.rows }
        }

        func set(rows: [RawStatusRow], signature: String?, for key: String) {
            state.withLock { $0[key] = Entry(signature: signature, rows: rows) }
        }

        func clear(for key: String) {
            state.withLock { _ = $0.removeValue(forKey: key) }
        }
    }

    private final class TopologyRowCache: Sendable {
        struct Entry: Sendable {
            let signature: String?
            let rows: [RawTopologyRow]
        }

        private let state = Mutex<[String: Entry]>([:])

        func rowsIfSignatureMatches(_ signature: String, for path: String) -> [RawTopologyRow]? {
            state.withLock { map in
                guard let entry = map[path], entry.signature == signature else { return nil }
                return entry.rows
            }
        }

        func lastKnownRows(for path: String) -> [RawTopologyRow]? {
            state.withLock { $0[path]?.rows }
        }

        func set(rows: [RawTopologyRow], signature: String?, for path: String) {
            state.withLock { $0[path] = Entry(signature: signature, rows: rows) }
        }

        func clear(for path: String) {
            state.withLock { _ = $0.removeValue(forKey: path) }
        }
    }

    private enum StatusQueryOutcome: Sendable {
        case success([RawStatusRow])
        case busy
        case unavailable
    }

    public static var defaultDesktopDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db", isDirectory: false)
    }

    /// Unified macOS desktop `conversation_summaries.db` candidate order matching the Antigravity plugin.
    public static var defaultDesktopDatabaseURLs: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent("Library/Application Support/Antigravity/conversation_summaries.db", isDirectory: false),
            home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db", isDirectory: false),
        ]
    }

    public static var defaultCLIDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db", isDirectory: false)
    }

    public let desktopDatabaseURLs: [URL]
    public var desktopDatabaseURL: URL {
        desktopDatabaseURLs.first ?? Self.defaultDesktopDatabaseURL
    }
    public let cliDatabaseURL: URL
    private let statusCache = StatusRowCache()
    private let topologyCache = TopologyRowCache()
    private let topologyRowReader: TopologyRowReader

    public init(
        desktopDatabaseURLs: [URL] = RunningAgentDetector.defaultDesktopDatabaseURLs,
        cliDatabaseURL: URL = RunningAgentDetector.defaultCLIDatabaseURL,
        topologyRowReader: @escaping TopologyRowReader = RunningAgentDetector.queryTopologyRowsDefault(at:)
    ) {
        self.desktopDatabaseURLs = desktopDatabaseURLs
        self.cliDatabaseURL = cliDatabaseURL
        self.topologyRowReader = topologyRowReader
    }

    public init(
        desktopDatabaseURL: URL,
        cliDatabaseURL: URL = RunningAgentDetector.defaultCLIDatabaseURL,
        topologyRowReader: @escaping TopologyRowReader = RunningAgentDetector.queryTopologyRowsDefault(at:)
    ) {
        self.desktopDatabaseURLs = [desktopDatabaseURL]
        self.cliDatabaseURL = cliDatabaseURL
        self.topologyRowReader = topologyRowReader
    }

    public func detect(
        desktopProcessAlive: Bool,
        cliProcessAlive: Bool,
        externalSources: [ExternalAgentDatabaseSpec] = [],
        cliRunners: [ActiveCLIRunnerDescriptor] = [],
        now: Date = Date(),
        maxStaleSeconds: TimeInterval = 6 * 3600
    ) -> RunningAgentSummary {
        let cutoff = now.addingTimeInterval(-maxStaleSeconds)
        var seenDBs = Set<String>()
        var desktopDBEntries: [(key: String, url: URL)] = []
        for dbURL in desktopDatabaseURLs {
            let canon = PathSafety.canonicalSystemPrefixPath(dbURL.path) ?? dbURL.standardizedFileURL.path
            if seenDBs.insert(canon).inserted {
                desktopDBEntries.append((key: canon, url: dbURL))
            }
        }

        let desktop: [RunningAgentInfo]
        if desktopProcessAlive {
            var perDesktopRows: [[RawStatusRow]] = []
            perDesktopRows.reserveCapacity(desktopDBEntries.count)
            for (key, dbURL) in desktopDBEntries {
                let rows = loadStatusRows(at: dbURL, key: key)
                if !rows.isEmpty {
                    perDesktopRows.append(rows)
                }
            }
            let reconciledDesktop = Self.reconcileDuplicateStatusRows(perDesktopRows)
            desktop = Self.summarizeRunningAgents(
                from: reconciledDesktop,
                source: .desktop,
                sourceId: "desktop",
                sourceLabel: nil,
                cutoff: cutoff
            )
        } else {
            for (key, _) in desktopDBEntries {
                statusCache.clear(for: key)
            }
            desktop = []
        }

        let defaultRunners = cliRunners.filter { $0.isolatedDataRoot == nil }
        var externalRunnersByRoot: [String: [ActiveCLIRunnerDescriptor]] = [:]
        for runner in cliRunners {
            guard let rawRoot = runner.isolatedDataRoot, !rawRoot.isEmpty else { continue }
            let canonRoot = PathSafety.canonicalSystemPrefixPath(rawRoot)
                ?? URL(fileURLWithPath: rawRoot, isDirectory: true).standardizedFileURL.path
            externalRunnersByRoot[canonRoot, default: []].append(runner)
        }

        let cliCanon = PathSafety.canonicalSystemPrefixPath(cliDatabaseURL.path) ?? cliDatabaseURL.standardizedFileURL.path
        let cliFromDB: [RunningAgentInfo]
        if seenDBs.insert(cliCanon).inserted {
            cliFromDB = detectSource(
                at: cliDatabaseURL,
                key: cliCanon,
                source: .cli,
                sourceId: "cli",
                sourceLabel: nil,
                processAlive: cliProcessAlive || !defaultRunners.isEmpty,
                cutoff: cutoff
            )
        } else {
            cliFromDB = []
        }
        let cli = Self.reconcileCLIRunners(
            dbAgents: cliFromDB,
            runners: defaultRunners,
            source: .cli,
            sourceId: "cli",
            fallbackSourceLabel: nil,
            now: now
        )

        var external: [RunningAgentInfo] = []
        for spec in externalSources {
            let canon = PathSafety.canonicalSystemPrefixPath(spec.databaseURL.path) ?? spec.databaseURL.standardizedFileURL.path
            guard seenDBs.insert(canon).inserted else { continue }
            let rootPath = spec.databaseURL.deletingLastPathComponent().path
            let canonRoot = PathSafety.canonicalSystemPrefixPath(rootPath)
                ?? spec.databaseURL.deletingLastPathComponent().standardizedFileURL.path
            let matchingRunners = externalRunnersByRoot[canonRoot] ?? []
            let dbAgents = detectSource(
                at: spec.databaseURL,
                key: canon,
                source: .external,
                sourceId: spec.sourceId,
                sourceLabel: spec.label,
                processAlive: spec.processAlive || !matchingRunners.isEmpty,
                cutoff: cutoff
            )
            let reconciled = Self.reconcileCLIRunners(
                dbAgents: dbAgents,
                runners: matchingRunners,
                source: .external,
                sourceId: spec.sourceId,
                fallbackSourceLabel: spec.label,
                now: now
            )
            external.append(contentsOf: reconciled)
        }

        return RunningAgentSummary(desktopAgents: desktop, cliAgents: cli, externalAgents: external)
    }

    /// Loads known non-empty conversation titles across desktop, CLI, and external summary DBs
    /// using the signature-validated status cache (zero extra SQLite opens when DBs are unchanged).
    public func loadKnownTitles(additionalDatabaseURLs: [URL] = []) -> [String: String] {
        var titles: [String: String] = [:]
        var seenDBs = Set<String>()
        for dbURL in desktopDatabaseURLs + [cliDatabaseURL] + additionalDatabaseURLs {
            let key = PathSafety.canonicalSystemPrefixPath(dbURL.path) ?? dbURL.standardizedFileURL.path
            guard seenDBs.insert(key).inserted else { continue }
            for row in loadStatusRows(at: dbURL, key: key) where !row.title.isEmpty {
                if titles[row.id] == nil {
                    titles[row.id] = row.title
                }
            }
        }
        return titles
    }

    /// Reads and deterministically merges raw topology rows across all desktop, CLI, and external
    /// `conversation_summaries.db` files, caching ONLY complete verified raw rows by DB/sidecar signature
    /// and falling back to last-known rows on transient `SQLITE_BUSY` / `SQLITE_LOCKED`.
    public func loadTopologyRows(
        additionalDatabaseURLs: [URL] = []
    ) -> [RawTopologyRow] {
        var dbURLs: [(key: String, url: URL)] = []
        var seenDBPaths = Set<String>()
        for url in desktopDatabaseURLs + [cliDatabaseURL] + additionalDatabaseURLs {
            let key = PathSafety.canonicalSystemPrefixPath(url.path) ?? url.standardizedFileURL.path
            if seenDBPaths.insert(key).inserted {
                dbURLs.append((key: key, url: url))
            }
        }

        var perDBRows: [[RawTopologyRow]] = []
        perDBRows.reserveCapacity(dbURLs.count)

        for (key, dbURL) in dbURLs {
            // Always verify ancestor directories + main DB + -wal/-shm/-journal symlink safety BEFORE checking cache.
            guard let preSig = PathSafety.databaseFileSignature(atPath: dbURL.path) else {
                topologyCache.clear(for: key)
                continue
            }

            if let cached = topologyCache.rowsIfSignatureMatches(preSig, for: key) {
                perDBRows.append(cached)
                continue
            }

            switch topologyRowReader(dbURL) {
            case .success(let rows):
                let postSig = PathSafety.databaseFileSignature(atPath: dbURL.path)
                if let postSig {
                    if postSig == preSig {
                        topologyCache.set(rows: rows, signature: preSig, for: key)
                    } else {
                        // DB mutated during scan: keep fresh rows for busy fallback without pinning stale signature.
                        topologyCache.set(rows: rows, signature: nil, for: key)
                    }
                    perDBRows.append(rows)
                } else {
                    topologyCache.clear(for: key)
                }
            case .busy:
                // Never advance cached signature on busy/lock failure so unlock with unchanged signature retries immediately.
                if let fallback = topologyCache.lastKnownRows(for: key) {
                    perDBRows.append(fallback)
                }
            case .unavailable:
                topologyCache.clear(for: key)
            }
        }

        return ConversationTopologyClassifier.mergeRawRows(perDBRows)
    }

    /// Checks `.system_generated/swarm/swarm.json` regular-file markers across `brainDirectories`
    /// for all candidate parent conversation IDs.
    public func loadSwarmCoordinatorIds(
        candidateParentIds: Set<String>,
        brainDirectories: [URL]
    ) -> Set<String> {
        guard !candidateParentIds.isEmpty, !brainDirectories.isEmpty else { return [] }
        var swarmCoordinatorIds = Set<String>()
        for cid in candidateParentIds where !cid.isEmpty {
            for brainDir in brainDirectories {
                let markerPath = brainDir
                    .appendingPathComponent(cid, isDirectory: true)
                    .appendingPathComponent(".system_generated/swarm/swarm.json", isDirectory: false)
                    .path
                if PathSafety.isRegularFileSymlinkFree(atPath: markerPath) {
                    swarmCoordinatorIds.insert(cid)
                    break
                }
            }
        }
        return swarmCoordinatorIds
    }

    /// Loads read-only parent/child collaboration topology from desktop, CLI, and external `conversation_summaries.db`
    /// combined with `.system_generated/swarm/swarm.json` regular-file markers under `brainDirectories`.
    /// Reads only IDs, nesting depth, and `agent_name` — never prompts, previews, or message content.
    public func loadTopology(
        brainDirectories: [URL],
        additionalDatabaseURLs: [URL] = [],
        persisted: [String: PersistedTopologyEntry] = [:],
        derivedParentByConversationId: [String: String] = [:]
    ) -> [String: ConversationTopologyNode] {
        let liveRows = Self.mergeDerivedParentRows(
            liveRows: loadTopologyRows(additionalDatabaseURLs: additionalDatabaseURLs),
            derivedParentByConversationId: derivedParentByConversationId
        )
        guard !liveRows.isEmpty || !persisted.isEmpty else { return [:] }

        var candidateParentIds = Set<String>()
        for row in liveRows where !row.parentConversationId.isEmpty {
            candidateParentIds.insert(row.parentConversationId)
        }
        for entry in persisted.values {
            if let pid = entry.parentConversationId, !pid.isEmpty {
                candidateParentIds.insert(pid)
            }
        }

        let swarmCoordinatorIds = loadSwarmCoordinatorIds(
            candidateParentIds: candidateParentIds,
            brainDirectories: brainDirectories
        )

        return ConversationTopologyClassifier.resolveMerged(
            liveRows: liveRows,
            swarmCoordinatorIds: swarmCoordinatorIds,
            persisted: persisted
        ).nodes
    }

    /// Loads live topology rows, checks `swarm.json` markers across live and persisted parent edges,
    /// and merges/persists monotonically through `ConversationTopologyStore`.
    public func loadAndPersistTopology(
        brainDirectories: [URL],
        additionalDatabaseURLs: [URL] = [],
        store: ConversationTopologyStore,
        derivedParentByConversationId: [String: String] = [:],
        now: Date = Date(),
        forceFlush: Bool = false
    ) -> [String: ConversationTopologyNode] {
        let liveRows = Self.mergeDerivedParentRows(
            liveRows: loadTopologyRows(additionalDatabaseURLs: additionalDatabaseURLs),
            derivedParentByConversationId: derivedParentByConversationId
        )
        let persisted = store.snapshot(now: now)

        var candidateParentIds = Set<String>()
        for row in liveRows where !row.parentConversationId.isEmpty {
            candidateParentIds.insert(row.parentConversationId)
        }
        for entry in persisted.values {
            if let pid = entry.parentConversationId, !pid.isEmpty {
                candidateParentIds.insert(pid)
            }
        }

        let swarmCoordinatorIds = loadSwarmCoordinatorIds(
            candidateParentIds: candidateParentIds,
            brainDirectories: brainDirectories
        )

        return store.mergeAndPersist(
            liveRows: liveRows,
            swarmCoordinatorIds: swarmCoordinatorIds,
            now: now,
            forceFlush: forceFlush
        )
    }

    private static func mergeDerivedParentRows(
        liveRows: [RawTopologyRow],
        derivedParentByConversationId: [String: String]
    ) -> [RawTopologyRow] {
        guard !derivedParentByConversationId.isEmpty else { return liveRows }
        var indexById: [String: Int] = [:]
        indexById.reserveCapacity(liveRows.count)
        for (idx, row) in liveRows.enumerated() {
            if indexById[row.conversationId] == nil {
                indexById[row.conversationId] = idx
            }
        }
        var merged = liveRows
        for cid in derivedParentByConversationId.keys.sorted() {
            guard let parentId = derivedParentByConversationId[cid],
                  !parentId.isEmpty,
                  parentId.caseInsensitiveCompare(cid) != .orderedSame else {
                continue
            }
            if let existingIdx = indexById[cid] {
                let existing = merged[existingIdx]
                // Preserve any existing non-empty parent edge, but backfill empty parent_conversation_id.
                guard existing.parentConversationId.isEmpty else { continue }
                merged[existingIdx] = RawTopologyRow(
                    conversationId: existing.conversationId,
                    parentConversationId: parentId,
                    agentName: existing.agentName,
                    nestingDepth: max(1, existing.nestingDepth)
                )
            } else {
                indexById[cid] = merged.count
                merged.append(
                    RawTopologyRow(
                        conversationId: cid,
                        parentConversationId: parentId,
                        agentName: "",
                        nestingDepth: 1
                    )
                )
            }
        }
        return merged
    }

    public static func queryTopologyRowsDefault(at url: URL) -> TopologyQueryOutcome {
        guard PathSafety.isDatabasePathSymlinkFree(atPath: url.path) else {
            return .unavailable
        }

        var db: OpaquePointer?
        let openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let openRC = sqlite3_open_v2(url.path, &db, openFlags, nil)
        guard openRC == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return (openRC == SQLITE_BUSY || openRC == SQLITE_LOCKED) ? .busy : .unavailable
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 500)

        // Verify required metadata columns exist before querying (optional `agent_name` degrades gracefully to "").
        var columns = Set<String>()
        var infoStmt: OpaquePointer?
        let infoPrepRC = sqlite3_prepare_v2(db, "PRAGMA table_info(conversation_summaries)", -1, &infoStmt, nil)
        guard infoPrepRC == SQLITE_OK, let infoStmt else {
            return (infoPrepRC == SQLITE_BUSY || infoPrepRC == SQLITE_LOCKED) ? .busy : .unavailable
        }
        defer { sqlite3_finalize(infoStmt) }

        var infoStepRC: Int32 = SQLITE_OK
        while true {
            infoStepRC = sqlite3_step(infoStmt)
            if infoStepRC == SQLITE_ROW {
                let colName = Self.columnText(infoStmt, index: 1)
                if !colName.isEmpty {
                    columns.insert(colName)
                }
            } else {
                break
            }
        }
        guard infoStepRC == SQLITE_DONE else {
            return (infoStepRC == SQLITE_BUSY || infoStepRC == SQLITE_LOCKED) ? .busy : .unavailable
        }

        guard columns.contains("conversation_id"),
              columns.contains("parent_conversation_id"),
              columns.contains("nesting_depth") else {
            return .unavailable
        }

        let hasAgentName = columns.contains("agent_name")
        let sql = hasAgentName
            ? """
            SELECT conversation_id, parent_conversation_id, agent_name, nesting_depth
            FROM conversation_summaries
            """
            : """
            SELECT conversation_id, parent_conversation_id, nesting_depth
            FROM conversation_summaries
            """

        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else {
            return (prepRC == SQLITE_BUSY || prepRC == SQLITE_LOCKED) ? .busy : .unavailable
        }
        defer { sqlite3_finalize(stmt) }

        var rows: [RawTopologyRow] = []
        var stepRC: Int32 = SQLITE_OK
        while true {
            stepRC = sqlite3_step(stmt)
            if stepRC == SQLITE_ROW {
                let cid = Self.columnText(stmt, index: 0).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cid.isEmpty else { continue }
                let parentId = Self.columnText(stmt, index: 1).trimmingCharacters(in: .whitespacesAndNewlines)
                let agentName = hasAgentName
                    ? Self.columnText(stmt, index: 2).trimmingCharacters(in: .whitespacesAndNewlines)
                    : ""
                let depthIdx: Int32 = hasAgentName ? 3 : 2
                let depth = max(0, Int(sqlite3_column_int(stmt, depthIdx)))
                rows.append(
                    RawTopologyRow(
                        conversationId: cid,
                        parentConversationId: parentId,
                        agentName: agentName,
                        nestingDepth: depth
                    )
                )
            } else {
                break
            }
        }
        guard stepRC == SQLITE_DONE else {
            return (stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED) ? .busy : .unavailable
        }
        return .success(rows)
    }

    private func detectSource(
        at url: URL,
        key: String,
        source: RunningAgentSource,
        sourceId: String,
        sourceLabel: String?,
        processAlive: Bool,
        cutoff: Date
    ) -> [RunningAgentInfo] {
        guard processAlive else {
            statusCache.clear(for: key)
            return []
        }
        let rows = loadStatusRows(at: url, key: key)
        return Self.summarizeRunningAgents(
            from: rows,
            source: source,
            sourceId: sourceId,
            sourceLabel: sourceLabel,
            cutoff: cutoff
        )
    }

    private func loadStatusRows(at url: URL, key: String) -> [RawStatusRow] {
        guard let preSig = PathSafety.databaseFileSignature(atPath: url.path) else {
            statusCache.clear(for: key)
            return []
        }
        if let cached = statusCache.rowsIfSignatureMatches(preSig, for: key) {
            return cached
        }
        switch Self.queryStatusRows(at: url) {
        case .success(let rows):
            let postSig = PathSafety.databaseFileSignature(atPath: url.path)
            if let postSig {
                statusCache.set(rows: rows, signature: postSig == preSig ? preSig : nil, for: key)
                return rows
            } else {
                statusCache.clear(for: key)
                return []
            }
        case .busy:
            return statusCache.lastKnownRows(for: key) ?? []
        case .unavailable:
            statusCache.clear(for: key)
            return []
        }
    }

    private static func isNewerTimestamp(_ incoming: PreciseTimestamp?, than existing: PreciseTimestamp?) -> Bool {
        guard let inc = incoming else { return false }
        guard let cur = existing else { return true }
        if inc.epochSec != cur.epochSec { return inc.epochSec > cur.epochSec }
        return inc.nanos > cur.nanos
    }

    /// Reconciles duplicate conversation rows across desktop DB candidates by nanosecond-exact recency,
    /// with earlier canonical desktop DB winning on exact timestamp ties, BEFORE filtering running status.
    private static func reconcileDuplicateStatusRows(_ perDBRows: [[RawStatusRow]]) -> [RawStatusRow] {
        var byId: [String: RawStatusRow] = [:]
        for rows in perDBRows {
            for row in rows {
                guard let existing = byId[row.id] else {
                    byId[row.id] = row
                    continue
                }
                if Self.isNewerTimestamp(row.lastModified, than: existing.lastModified) {
                    byId[row.id] = RawStatusRow(
                        id: row.id,
                        title: row.title.isEmpty ? existing.title : row.title,
                        status: row.status,
                        killed: row.killed,
                        nestingDepth: row.nestingDepth,
                        parentId: row.parentId,
                        rawSource: row.rawSource.isEmpty ? existing.rawSource : row.rawSource,
                        lastModified: row.lastModified
                    )
                } else if existing.title.isEmpty && !row.title.isEmpty {
                    byId[row.id] = RawStatusRow(
                        id: existing.id,
                        title: row.title,
                        status: existing.status,
                        killed: existing.killed,
                        nestingDepth: existing.nestingDepth,
                        parentId: existing.parentId,
                        rawSource: existing.rawSource.isEmpty ? row.rawSource : existing.rawSource,
                        lastModified: existing.lastModified
                    )
                }
            }
        }
        return Array(byId.values)
    }

    private static func summarizeRunningAgents(
        from rows: [RawStatusRow],
        source: RunningAgentSource,
        sourceId: String,
        sourceLabel: String?,
        cutoff: Date
    ) -> [RunningAgentInfo] {
        // Treat unparseable or missing timestamps as stale rather than immortal running rows.
        // Exclude mirrored CLI trajectories (`CORTEX_TRAJECTORY_SOURCE_CLI`) when summarizing Desktop DB
        // so CLI agents are counted exclusively under `.cli` without cross-DB duplication.
        let activeRows = rows.filter { row in
            if source == .desktop && row.rawSource == "CORTEX_TRAJECTORY_SOURCE_CLI" {
                return false
            }
            guard row.status == "CASCADE_RUN_STATUS_RUNNING", row.killed == 0 else { return false }
            guard let ts = row.lastModifiedAt else { return false }
            return ts >= cutoff
        }

        let topLevel = activeRows.filter { $0.nestingDepth == 0 }
        let topLevelIds = Set(topLevel.map(\.id))

        // Map parent relationships so multi-level running subagents roll up to their top-level ancestor.
        var parentById: [String: String] = [:]
        for row in activeRows where !row.parentId.isEmpty {
            parentById[row.id] = row.parentId
        }

        var subagentCountByTopId: [String: Int] = [:]
        for row in activeRows where row.nestingDepth > 0 {
            var cursor = row.parentId
            var visited = Set<String>([row.id])
            while !cursor.isEmpty, !visited.contains(cursor) {
                visited.insert(cursor)
                if topLevelIds.contains(cursor) {
                    subagentCountByTopId[cursor, default: 0] += 1
                    break
                }
                cursor = parentById[cursor] ?? ""
            }
        }

        return topLevel.map { row in
            RunningAgentInfo(
                id: row.id,
                title: row.title.isEmpty ? String(row.id.prefix(8)) : row.title,
                source: source,
                sourceId: sourceId,
                sourceLabel: sourceLabel,
                subagentCount: subagentCountByTopId[row.id] ?? 0,
                lastModifiedAt: row.lastModifiedAt
            )
        }.sorted { lhs, rhs in
            let l = lhs.lastModifiedAt ?? .distantPast
            let r = rhs.lastModifiedAt ?? .distantPast
            if l != r { return l > r }
            return lhs.id < rhs.id
        }
    }

    public struct CLIProcessAgentAttribution: Sendable, Equatable {
        public let agentsByPID: [Int32: [RunningAgentInfo]]
        public let unattributedAgents: [RunningAgentInfo]

        public init(agentsByPID: [Int32: [RunningAgentInfo]], unattributedAgents: [RunningAgentInfo]) {
            self.agentsByPID = agentsByPID
            self.unattributedAgents = unattributedAgents
        }
    }

    /// Attributes active CLI/external agents to individual process rows ONLY when unambiguous:
    /// - Synthetic `cli-runner-<pid>` always attaches to its exact PID.
    /// - When a single process exists for this source, all DB-backed agents attach to it.
    /// - When multiple sibling processes exist, DB-backed agents attach ONLY via a unique verified
    ///   `conversationId`; any remaining unverified DB-backed agents stay in `unattributedAgents`
    ///   for source-level display instead of duplicating or mis-attributing them across process rows.
    public static func attributeCLIAgentsToProcesses(
        agents: [RunningAgentInfo],
        runners: [ActiveCLIRunnerDescriptor]
    ) -> CLIProcessAgentAttribution {
        guard !agents.isEmpty else {
            return CLIProcessAgentAttribution(agentsByPID: [:], unattributedAgents: [])
        }
        guard !runners.isEmpty else {
            return CLIProcessAgentAttribution(agentsByPID: [:], unattributedAgents: agents)
        }

        let runnerPIDs = Set(runners.map(\.pid))
        var byPID: [Int32: [RunningAgentInfo]] = [:]
        var unattributed: [RunningAgentInfo] = []

        if runners.count == 1, let singlePID = runners.first?.pid {
            for agent in agents {
                if agent.id.hasPrefix("cli-runner-") {
                    if agent.id == "cli-runner-\(singlePID)" {
                        byPID[singlePID, default: []].append(agent)
                    } else {
                        unattributed.append(agent)
                    }
                } else {
                    byPID[singlePID, default: []].append(agent)
                }
            }
            return CLIProcessAgentAttribution(agentsByPID: byPID, unattributedAgents: unattributed)
        }

        var pidByConvId: [String: Int32] = [:]
        var duplicateConvIds = Set<String>()
        for runner in runners {
            guard let rawCid = runner.conversationId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawCid.isEmpty else { continue }
            let key = rawCid.lowercased()
            if pidByConvId[key] != nil {
                duplicateConvIds.insert(key)
            } else {
                pidByConvId[key] = runner.pid
            }
        }
        for dup in duplicateConvIds {
            pidByConvId.removeValue(forKey: dup)
        }

        for agent in agents {
            if agent.id.hasPrefix("cli-runner-"),
               let pid = Int32(agent.id.dropFirst("cli-runner-".count)),
               runnerPIDs.contains(pid) {
                byPID[pid, default: []].append(agent)
                continue
            }
            if !agent.id.hasPrefix("cli-runner-"),
               let verifiedPID = pidByConvId[agent.id.lowercased()] {
                byPID[verifiedPID, default: []].append(agent)
                continue
            }
            unattributed.append(agent)
        }

        return CLIProcessAgentAttribution(agentsByPID: byPID, unattributedAgents: unattributed)
    }

    /// Enriches DB-reported CLI/external agents with live caller/working-directory metadata using
    /// verified `conversationId` links (or strictly unanimous shared metadata across all live runners),
    /// and synthesizes entries for live headless `agy` runners not yet represented by a matching DB row.
    private static func reconcileCLIRunners(
        dbAgents: [RunningAgentInfo],
        runners: [ActiveCLIRunnerDescriptor],
        source: RunningAgentSource,
        sourceId: String,
        fallbackSourceLabel: String?,
        now: Date
    ) -> [RunningAgentInfo] {
        guard !runners.isEmpty else { return dbAgents }

        let orderedRunners = runners.sorted { lhs, rhs in
            if lhs.isHeadlessRunner != rhs.isHeadlessRunner {
                return lhs.isHeadlessRunner && !rhs.isHeadlessRunner
            }
            let l = lhs.startedAt ?? .distantPast
            let r = rhs.startedAt ?? .distantPast
            if l != r { return l > r }
            return lhs.pid < rhs.pid
        }

        // Map verified runner conversationIds only when unique among runners.
        var runnerByConvId: [String: ActiveCLIRunnerDescriptor] = [:]
        var duplicateConvIds = Set<String>()
        for runner in orderedRunners {
            guard let rawCid = runner.conversationId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawCid.isEmpty else { continue }
            let key = rawCid.lowercased()
            if runnerByConvId[key] != nil {
                duplicateConvIds.insert(key)
            } else {
                runnerByConvId[key] = runner
            }
        }
        for dup in duplicateConvIds {
            runnerByConvId.removeValue(forKey: dup)
        }

        // Propagate shared caller/cwd ONLY when EVERY live runner in this group resolved a non-empty value and all agree.
        let resolvedCallers = orderedRunners.compactMap { r -> String? in
            let s = r.callerLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return s.isEmpty ? nil : s
        }
        let sharedCaller: String? = (resolvedCallers.count == orderedRunners.count && Set(resolvedCallers).count == 1)
            ? resolvedCallers.first
            : nil

        let resolvedDirs = orderedRunners.compactMap { r -> String? in
            let s = r.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return s.isEmpty ? nil : s
        }
        let sharedDir: String? = (resolvedDirs.count == orderedRunners.count && Set(resolvedDirs).count == 1)
            ? resolvedDirs.first
            : nil

        var matchedRunnerPIDs = Set<Int32>()
        var unclaimedDBAgents: [RunningAgentInfo] = []
        var enriched: [RunningAgentInfo] = []
        enriched.reserveCapacity(max(dbAgents.count, orderedRunners.count))

        for agent in dbAgents {
            let verifiedRunner = runnerByConvId[agent.id.lowercased()]
            if let verifiedRunner {
                matchedRunnerPIDs.insert(verifiedRunner.pid)
            } else {
                unclaimedDBAgents.append(agent)
            }
            let caller = agent.sourceLabel ?? verifiedRunner?.callerLabel ?? sharedCaller ?? fallbackSourceLabel
            let cwd = agent.workingDirectory ?? verifiedRunner?.workingDirectory ?? sharedDir
            enriched.append(
                RunningAgentInfo(
                    id: agent.id,
                    title: agent.title,
                    source: agent.source,
                    sourceId: agent.sourceId,
                    sourceLabel: caller,
                    workingDirectory: cwd,
                    subagentCount: agent.subagentCount,
                    lastModifiedAt: agent.lastModifiedAt
                )
            )
        }

        // Synthesize headless runners that have NO verified DB match yet.
        // Only deduct an unverified DB agent against an unverified headless runner when:
        //  - the headless runner has NO verified conversationId of its own (if it has one and it's not in DB, it's definitely missing!),
        //  - NO unverified interactive runner is competing for that DB row, and
        //  - the DB row was updated at or after the headless runner started (allowing 5s clock/fs slack).
        let unlinkedInteractiveExists = orderedRunners.contains {
            !$0.isHeadlessRunner
                && !matchedRunnerPIDs.contains($0.pid)
                && ($0.conversationId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        var availableUnverifiedDBs = unclaimedDBAgents
        let unmatchedHeadless = orderedRunners.filter { $0.isHeadlessRunner && !matchedRunnerPIDs.contains($0.pid) }

        for runner in unmatchedHeadless {
            let hasVerifiedCid = !(runner.conversationId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if !hasVerifiedCid && !unlinkedInteractiveExists {
                if let matchIdx = availableUnverifiedDBs.firstIndex(where: { agent in
                    guard let start = runner.startedAt, let mod = agent.lastModifiedAt else {
                        return true
                    }
                    return mod.timeIntervalSince(start) >= -5.0
                }) {
                    availableUnverifiedDBs.remove(at: matchIdx)
                    continue
                }
            }

            let caller = fallbackSourceLabel ?? runner.callerLabel
            let cwd = runner.workingDirectory
            let cleanCaller = caller?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let cleanCwd = cwd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title: String
            if !cleanCaller.isEmpty && !cleanCwd.isEmpty && cleanCwd != "~" && cleanCwd.lowercased() != cleanCaller.lowercased() {
                title = "\(cleanCaller) · \(cleanCwd)"
            } else if !cleanCaller.isEmpty {
                title = cleanCaller
            } else if !cleanCwd.isEmpty && cleanCwd != "~" {
                title = "agy CLI · \(cleanCwd)"
            } else {
                title = "agy CLI"
            }
            enriched.append(
                RunningAgentInfo(
                    id: "cli-runner-\(runner.pid)",
                    title: title,
                    source: source,
                    sourceId: sourceId,
                    sourceLabel: caller,
                    workingDirectory: cwd,
                    subagentCount: 0,
                    lastModifiedAt: runner.startedAt ?? now
                )
            )
        }

        return enriched.sorted { lhs, rhs in
            let l = lhs.lastModifiedAt ?? .distantPast
            let r = rhs.lastModifiedAt ?? .distantPast
            if l != r { return l > r }
            return lhs.id < rhs.id
        }
    }

    private static func queryStatusRows(at url: URL) -> StatusQueryOutcome {
        guard PathSafety.isDatabasePathSymlinkFree(atPath: url.path) else {
            return .unavailable
        }

        var db: OpaquePointer?
        let openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let openRC = sqlite3_open_v2(url.path, &db, openFlags, nil)
        guard openRC == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return (openRC == SQLITE_BUSY || openRC == SQLITE_LOCKED) ? .busy : .unavailable
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 500)

        var columns = Set<String>()
        var infoStmt: OpaquePointer?
        let infoPrepRC = sqlite3_prepare_v2(db, "PRAGMA table_info(conversation_summaries)", -1, &infoStmt, nil)
        guard infoPrepRC == SQLITE_OK, let infoStmt else {
            return (infoPrepRC == SQLITE_BUSY || infoPrepRC == SQLITE_LOCKED) ? .busy : .unavailable
        }
        defer { sqlite3_finalize(infoStmt) }

        var infoStepRC: Int32 = SQLITE_OK
        while true {
            infoStepRC = sqlite3_step(infoStmt)
            if infoStepRC == SQLITE_ROW {
                let colName = Self.columnText(infoStmt, index: 1)
                if !colName.isEmpty {
                    columns.insert(colName)
                }
            } else {
                break
            }
        }
        guard infoStepRC == SQLITE_DONE else {
            return (infoStepRC == SQLITE_BUSY || infoStepRC == SQLITE_LOCKED) ? .busy : .unavailable
        }

        let hasSource = columns.contains("source")
        let sql = hasSource
            ? """
            SELECT conversation_id, title, status, killed, nesting_depth, parent_conversation_id, last_modified_time, source
            FROM conversation_summaries
            """
            : """
            SELECT conversation_id, title, status, killed, nesting_depth, parent_conversation_id, last_modified_time
            FROM conversation_summaries
            """

        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else {
            return (prepRC == SQLITE_BUSY || prepRC == SQLITE_LOCKED) ? .busy : .unavailable
        }
        defer { sqlite3_finalize(stmt) }

        var rows: [RawStatusRow] = []
        var stepRC: Int32 = SQLITE_OK
        while true {
            stepRC = sqlite3_step(stmt)
            if stepRC == SQLITE_ROW {
                let id = Self.columnText(stmt, index: 0)
                guard !id.isEmpty else { continue }
                let title = Self.columnText(stmt, index: 1).trimmingCharacters(in: .whitespacesAndNewlines)
                let status = Self.columnText(stmt, index: 2)
                let killed = Int(sqlite3_column_int(stmt, 3))
                let depth = Int(sqlite3_column_int(stmt, 4))
                let parentId = Self.columnText(stmt, index: 5)
                let rawTime = Self.columnText(stmt, index: 6)
                let rawSource = hasSource ? Self.columnText(stmt, index: 7).trimmingCharacters(in: .whitespacesAndNewlines) : ""
                rows.append(
                    RawStatusRow(
                        id: id,
                        title: title,
                        status: status,
                        killed: killed,
                        nestingDepth: depth,
                        parentId: parentId,
                        rawSource: rawSource,
                        lastModified: Self.parseSQLiteTimestampPrecise(rawTime)
                    )
                )
            } else {
                break
            }
        }

        guard stepRC == SQLITE_DONE else {
            return (stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED) ? .busy : .unavailable
        }
        return .success(rows)
    }

    private static func columnText(_ stmt: OpaquePointer, index: Int32) -> String {
        guard let cString = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cString)
    }

    /// Parses SQLite timestamps such as `2026-11-28 07:34:08.83818+00:00`, RFC 3339 strings,
    /// or timezone-less UTC strings like `2026-11-28 07:34:08`, preserving fractional seconds.
    public static func parseSQLiteTimestamp(_ raw: String) -> Date? {
        parseSQLiteTimestampPrecise(raw)?.date
    }

    private static func parseSQLiteTimestampPrecise(_ raw: String) -> PreciseTimestamp? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Normalize space separator between date and time to 'T'
        var normalized = trimmed
        if normalized.count > 10 {
            let idx = normalized.index(normalized.startIndex, offsetBy: 10)
            if normalized[idx] == " " {
                normalized.replaceSubrange(idx...idx, with: "T")
            }
        }

        // Extract arbitrary-precision fractional seconds (up to nanosecond resolution) before whole-second ISO-8601 parsing.
        var nanos = 0
        if let tIdx = normalized.firstIndex(of: "T"),
           let dotIdx = normalized[tIdx...].firstIndex(of: ".") {
            let fracStart = normalized.index(after: dotIdx)
            var tzIdx = fracStart
            while tzIdx < normalized.endIndex, normalized[tzIdx].isNumber {
                tzIdx = normalized.index(after: tzIdx)
            }
            let fracDigits = String(normalized[fracStart..<tzIdx])
            if !fracDigits.isEmpty {
                let clamped = String(fracDigits.prefix(9))
                let padded = clamped + String(repeating: "0", count: max(0, 9 - clamped.count))
                nanos = Int(padded) ?? 0
            }
            normalized.removeSubrange(dotIdx..<tzIdx)
        }

        let baseDate: Date?
        if let parsed = ISO8601DateParser.parse(normalized) {
            baseDate = parsed
        } else {
            // Fallback for timezone-less SQLite timestamps (e.g. CURRENT_TIMESTAMP -> UTC).
            let hasTimeZone: Bool
            if let tIdx = normalized.firstIndex(of: "T") {
                let timePart = normalized[normalized.index(after: tIdx)...]
                hasTimeZone = timePart.contains("Z")
                    || timePart.contains("z")
                    || timePart.contains("+")
                    || timePart.contains("-")
            } else {
                hasTimeZone = false
            }
            baseDate = hasTimeZone ? nil : ISO8601DateParser.parse(normalized + "Z")
        }

        guard let baseDate else { return nil }
        let epochSec = Int64(baseDate.timeIntervalSince1970.rounded())
        let fullDate = nanos > 0 ? baseDate.addingTimeInterval(Double(nanos) / 1_000_000_000.0) : baseDate
        return PreciseTimestamp(date: fullDate, epochSec: epochSec, nanos: nanos)
    }
}
