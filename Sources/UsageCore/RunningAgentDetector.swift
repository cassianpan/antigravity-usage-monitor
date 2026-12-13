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
    public let subagentCount: Int
    public let lastModifiedAt: Date?

    public init(
        id: String,
        title: String,
        source: RunningAgentSource,
        sourceId: String? = nil,
        sourceLabel: String? = nil,
        subagentCount: Int = 0,
        lastModifiedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.source = source
        self.sourceId = sourceId
        self.sourceLabel = sourceLabel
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

/// Read-only detector for currently running Antigravity desktop & CLI agents
/// via the local `conversation_summaries.db` SQLite databases (zero private APIs, zero third-party deps).
public struct RunningAgentDetector: Sendable {
    private final class LastKnownCache: Sendable {
        private let state = Mutex<[String: [RunningAgentInfo]]>([:])

        func get(for path: String, cutoff: Date) -> [RunningAgentInfo] {
            state.withLock { map in
                (map[path] ?? []).filter { info in
                    guard let ts = info.lastModifiedAt else { return false }
                    return ts >= cutoff
                }
            }
        }

        func set(_ agents: [RunningAgentInfo], for path: String) {
            state.withLock { $0[path] = agents }
        }

        func clear(for path: String) {
            state.withLock { _ = $0.removeValue(forKey: path) }
        }
    }

    private enum QueryOutcome {
        case success([RunningAgentInfo])
        case busy
        case unavailable
    }

    public static var defaultDesktopDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db", isDirectory: false)
    }

    public static var defaultCLIDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db", isDirectory: false)
    }

    public let desktopDatabaseURL: URL
    public let cliDatabaseURL: URL
    private let cache = LastKnownCache()

    public init(
        desktopDatabaseURL: URL = RunningAgentDetector.defaultDesktopDatabaseURL,
        cliDatabaseURL: URL = RunningAgentDetector.defaultCLIDatabaseURL
    ) {
        self.desktopDatabaseURL = desktopDatabaseURL
        self.cliDatabaseURL = cliDatabaseURL
    }

    public func detect(
        desktopProcessAlive: Bool,
        cliProcessAlive: Bool,
        externalSources: [ExternalAgentDatabaseSpec] = [],
        now: Date = Date(),
        maxStaleSeconds: TimeInterval = 6 * 3600
    ) -> RunningAgentSummary {
        let desktop = detectSource(
            at: desktopDatabaseURL,
            source: .desktop,
            sourceId: "desktop",
            sourceLabel: nil,
            processAlive: desktopProcessAlive,
            now: now,
            maxStaleSeconds: maxStaleSeconds
        )
        let cli = detectSource(
            at: cliDatabaseURL,
            source: .cli,
            sourceId: "cli",
            sourceLabel: nil,
            processAlive: cliProcessAlive,
            now: now,
            maxStaleSeconds: maxStaleSeconds
        )

        var external: [RunningAgentInfo] = []
        var seenDBs = Set<String>([
            PathSafety.canonicalSystemPrefixPath(desktopDatabaseURL.path) ?? desktopDatabaseURL.standardizedFileURL.path,
            PathSafety.canonicalSystemPrefixPath(cliDatabaseURL.path) ?? cliDatabaseURL.standardizedFileURL.path,
        ])
        for spec in externalSources {
            let canon = PathSafety.canonicalSystemPrefixPath(spec.databaseURL.path) ?? spec.databaseURL.standardizedFileURL.path
            guard seenDBs.insert(canon).inserted else { continue }
            let agents = detectSource(
                at: spec.databaseURL,
                source: .external,
                sourceId: spec.sourceId,
                sourceLabel: spec.label,
                processAlive: spec.processAlive,
                now: now,
                maxStaleSeconds: maxStaleSeconds
            )
            external.append(contentsOf: agents)
        }

        return RunningAgentSummary(desktopAgents: desktop, cliAgents: cli, externalAgents: external)
    }

    /// Loads read-only parent/child collaboration topology from desktop, CLI, and external `conversation_summaries.db`
    /// combined with `.system_generated/swarm/swarm.json` regular-file markers under `brainDirectories`.
    /// Reads only IDs, nesting depth, and `agent_name` — never prompts, previews, or message content.
    public func loadTopology(
        brainDirectories: [URL],
        additionalDatabaseURLs: [URL] = []
    ) -> [String: ConversationTopologyNode] {
        var rowsById: [String: RawTopologyRow] = [:]
        var dbURLs: [URL] = []
        var seenDBPaths = Set<String>()
        for url in [desktopDatabaseURL, cliDatabaseURL] + additionalDatabaseURLs {
            let key = PathSafety.canonicalSystemPrefixPath(url.path) ?? url.standardizedFileURL.path
            if seenDBPaths.insert(key).inserted {
                dbURLs.append(url)
            }
        }
        for dbURL in dbURLs {
            for row in queryTopologyRows(at: dbURL) {
                if rowsById[row.conversationId] == nil {
                    rowsById[row.conversationId] = row
                }
            }
        }
        guard !rowsById.isEmpty else { return [:] }

        var swarmCoordinatorIds = Set<String>()
        var candidateParentIds = Set<String>()
        for row in rowsById.values {
            if !row.parentConversationId.isEmpty {
                candidateParentIds.insert(row.parentConversationId)
            }
        }

        for cid in candidateParentIds {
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

        return ConversationTopologyClassifier.classify(
            rows: Array(rowsById.values),
            swarmCoordinatorIds: swarmCoordinatorIds
        )
    }

    private func queryTopologyRows(at url: URL) -> [RawTopologyRow] {
        guard PathSafety.isDatabasePathSymlinkFree(atPath: url.path) else {
            return []
        }

        var db: OpaquePointer?
        let openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let openRC = sqlite3_open_v2(url.path, &db, openFlags, nil)
        guard openRC == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 200)

        // Verify required metadata columns exist before querying (gracefully degrades on older DB schemas).
        var columns = Set<String>()
        var infoStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(conversation_summaries)", -1, &infoStmt, nil) == SQLITE_OK,
           let infoStmt {
            defer { sqlite3_finalize(infoStmt) }
            while sqlite3_step(infoStmt) == SQLITE_ROW {
                let colName = Self.columnText(infoStmt, index: 1)
                if !colName.isEmpty {
                    columns.insert(colName)
                }
            }
        }
        guard columns.contains("conversation_id"),
              columns.contains("parent_conversation_id"),
              columns.contains("agent_name"),
              columns.contains("nesting_depth") else {
            return []
        }

        let sql = """
        SELECT conversation_id, parent_conversation_id, agent_name, nesting_depth
        FROM conversation_summaries
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var rows: [RawTopologyRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let cid = Self.columnText(stmt, index: 0)
            guard !cid.isEmpty else { continue }
            let parentId = Self.columnText(stmt, index: 1)
            let agentName = Self.columnText(stmt, index: 2)
            let depth = Int(sqlite3_column_int(stmt, 3))
            rows.append(
                RawTopologyRow(
                    conversationId: cid,
                    parentConversationId: parentId,
                    agentName: agentName,
                    nestingDepth: depth
                )
            )
        }
        return rows
    }

    private func detectSource(
        at url: URL,
        source: RunningAgentSource,
        sourceId: String,
        sourceLabel: String?,
        processAlive: Bool,
        now: Date,
        maxStaleSeconds: TimeInterval
    ) -> [RunningAgentInfo] {
        guard processAlive else {
            cache.clear(for: url.path)
            return []
        }

        let cutoff = now.addingTimeInterval(-maxStaleSeconds)
        switch queryRunningAgents(at: url, source: source, sourceId: sourceId, sourceLabel: sourceLabel, cutoff: cutoff) {
        case .success(let agents):
            cache.set(agents, for: url.path)
            return agents
        case .busy:
            // Preserve last known non-stale agents when SQLite is momentarily locked by writer,
            // refreshing `sourceLabel` so renames take effect immediately.
            return cache.get(for: url.path, cutoff: cutoff).map { cached in
                RunningAgentInfo(
                    id: cached.id,
                    title: cached.title,
                    source: cached.source,
                    sourceId: sourceId,
                    sourceLabel: sourceLabel,
                    subagentCount: cached.subagentCount,
                    lastModifiedAt: cached.lastModifiedAt
                )
            }
        case .unavailable:
            cache.clear(for: url.path)
            return []
        }
    }

    private struct RawRow {
        let id: String
        let title: String
        let nestingDepth: Int
        let parentId: String
        let lastModifiedAt: Date
    }

    private func queryRunningAgents(
        at url: URL,
        source: RunningAgentSource,
        sourceId: String,
        sourceLabel: String?,
        cutoff: Date
    ) -> QueryOutcome {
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

        sqlite3_busy_timeout(db, 200)

        let sql = """
        SELECT conversation_id, title, nesting_depth, parent_conversation_id, last_modified_time
        FROM conversation_summaries
        WHERE status = 'CASCADE_RUN_STATUS_RUNNING' AND killed = 0
        ORDER BY last_modified_time DESC
        """

        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else {
            return (prepRC == SQLITE_BUSY || prepRC == SQLITE_LOCKED) ? .busy : .unavailable
        }
        defer { sqlite3_finalize(stmt) }

        var rows: [RawRow] = []
        var stepRC: Int32 = SQLITE_OK
        while true {
            stepRC = sqlite3_step(stmt)
            if stepRC == SQLITE_ROW {
                let id = Self.columnText(stmt, index: 0)
                guard !id.isEmpty else { continue }
                let title = Self.columnText(stmt, index: 1).trimmingCharacters(in: .whitespacesAndNewlines)
                let depth = Int(sqlite3_column_int(stmt, 2))
                let parentId = Self.columnText(stmt, index: 3)
                let rawTime = Self.columnText(stmt, index: 4)

                // Treat unparseable or missing timestamps as stale rather than immortal running rows.
                guard let parsedTime = Self.parseSQLiteTimestamp(rawTime), parsedTime >= cutoff else {
                    continue
                }

                rows.append(
                    RawRow(
                        id: id,
                        title: title,
                        nestingDepth: depth,
                        parentId: parentId,
                        lastModifiedAt: parsedTime
                    )
                )
            } else {
                break
            }
        }

        guard stepRC == SQLITE_DONE else {
            return (stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED) ? .busy : .unavailable
        }

        let topLevel = rows.filter { $0.nestingDepth == 0 }
        let topLevelIds = Set(topLevel.map(\.id))

        // Map parent relationships so multi-level running subagents roll up to their top-level ancestor.
        var parentById: [String: String] = [:]
        for row in rows where !row.parentId.isEmpty {
            parentById[row.id] = row.parentId
        }

        var subagentCountByTopId: [String: Int] = [:]
        for row in rows where row.nestingDepth > 0 {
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

        let agents = topLevel.map { row in
            RunningAgentInfo(
                id: row.id,
                title: row.title.isEmpty ? String(row.id.prefix(8)) : row.title,
                source: source,
                sourceId: sourceId,
                sourceLabel: sourceLabel,
                subagentCount: subagentCountByTopId[row.id] ?? 0,
                lastModifiedAt: row.lastModifiedAt
            )
        }
        return .success(agents)
    }

    private static func columnText(_ stmt: OpaquePointer, index: Int32) -> String {
        guard let cString = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cString)
    }

    /// Parses SQLite timestamps such as `2026-11-28 07:34:08.83818+00:00`, RFC 3339 strings,
    /// or timezone-less UTC strings like `2026-11-28 07:34:08`.
    public static func parseSQLiteTimestamp(_ raw: String) -> Date? {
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

        // Strip arbitrary-precision fractional seconds (e.g. .83818 or .311557) for rock-solid ISO-8601 parsing
        if let dotIdx = normalized.firstIndex(of: ".") {
            var tzIdx = normalized.index(after: dotIdx)
            while tzIdx < normalized.endIndex, normalized[tzIdx].isNumber {
                tzIdx = normalized.index(after: tzIdx)
            }
            normalized.removeSubrange(dotIdx..<tzIdx)
        }

        if let parsed = ISO8601DateParser.parse(normalized) {
            return parsed
        }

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
        if !hasTimeZone {
            return ISO8601DateParser.parse(normalized + "Z")
        }
        return nil
    }
}
