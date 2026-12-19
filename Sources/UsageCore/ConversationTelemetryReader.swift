import Darwin
import Foundation
import SQLite3

/// Lightweight read-only protobuf wire-format decoder with strict bounds (zero third-party deps).
/// Extracts only numeric metrics, enums, durations, timestamps, and short model labels.
enum WireProtobuf {
    enum Value {
        case varint(UInt64)
        case bytes(Data)
        case fixed64(UInt64)
        case fixed32(UInt32)
    }

    static let maxDepth = 6
    static let maxVarintBytes = 10

    static func decodeFields(
        _ data: Data,
        depth: Int = 0,
        wantedFields: Set<Int>? = nil
    ) -> [Int: [Value]]? {
        guard depth <= maxDepth else { return nil }
        return data.withUnsafeBytes { rawBuf -> [Int: [Value]]? in
            decodeBuffer(rawBuf, depth: depth, wantedFields: wantedFields)
        }
    }

    static func decodeBuffer(
        _ rawBuf: UnsafeRawBufferPointer,
        depth: Int = 0,
        wantedFields: Set<Int>? = nil
    ) -> [Int: [Value]]? {
        guard depth <= maxDepth else { return nil }
        guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
            return [:]
        }
        let count = rawBuf.count
        var offset = 0
        var result: [Int: [Value]] = [:]

        func readVarint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            var bytesRead = 0
            while offset < count && bytesRead < maxVarintBytes {
                let byte = base[offset]
                offset += 1
                bytesRead += 1
                if bytesRead == maxVarintBytes && (byte & 0xFE) != 0 {
                    return nil
                }
                value |= UInt64(byte & 0x7F) << shift
                if (byte & 0x80) == 0 {
                    return value
                }
                shift += 7
            }
            return nil
        }

        while offset < count {
            guard let key = readVarint() else { return nil }
            let fieldNumber = Int(key >> 3)
            let wireType = Int(key & 0x7)
            guard fieldNumber > 0 else { return nil }
            let keep = wantedFields?.contains(fieldNumber) ?? true

            switch wireType {
            case 0:
                guard let v = readVarint() else { return nil }
                if keep {
                    result[fieldNumber, default: []].append(.varint(v))
                }
            case 1:
                guard offset + 8 <= count else { return nil }
                if keep {
                    var raw: UInt64 = 0
                    for i in 0..<8 {
                        raw |= UInt64(base[offset + i]) << UInt64(i * 8)
                    }
                    result[fieldNumber, default: []].append(.fixed64(raw))
                }
                offset += 8
            case 2:
                guard let rawLen = readVarint(), rawLen <= UInt64(count - offset) else {
                    return nil
                }
                let len = Int(rawLen)
                if keep {
                    let slice = Data(bytes: base.advanced(by: offset), count: len)
                    result[fieldNumber, default: []].append(.bytes(slice))
                }
                offset += len
            case 5:
                guard offset + 4 <= count else { return nil }
                if keep {
                    var raw: UInt32 = 0
                    for i in 0..<4 {
                        raw |= UInt32(base[offset + i]) << UInt32(i * 8)
                    }
                    result[fieldNumber, default: []].append(.fixed32(raw))
                }
                offset += 4
            default:
                return nil
            }
        }
        return result
    }

    /// Scans a wire-format buffer and returns the first raw byte slice for `targetField` without copying skipped fields.
    static func firstBytesRange(in rawBuf: UnsafeRawBufferPointer, field targetField: Int) -> Range<Int>? {
        guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
            return nil
        }
        let count = rawBuf.count
        var offset = 0

        func readVarint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            var bytesRead = 0
            while offset < count && bytesRead < maxVarintBytes {
                let byte = base[offset]
                offset += 1
                bytesRead += 1
                if bytesRead == maxVarintBytes && (byte & 0xFE) != 0 {
                    return nil
                }
                value |= UInt64(byte & 0x7F) << shift
                if (byte & 0x80) == 0 {
                    return value
                }
                shift += 7
            }
            return nil
        }

        while offset < count {
            guard let key = readVarint() else { return nil }
            let fieldNumber = Int(key >> 3)
            let wireType = Int(key & 0x7)
            guard fieldNumber > 0 else { return nil }

            switch wireType {
            case 0:
                guard readVarint() != nil else { return nil }
            case 1:
                guard offset + 8 <= count else { return nil }
                offset += 8
            case 2:
                guard let rawLen = readVarint(), rawLen <= UInt64(count - offset) else {
                    return nil
                }
                let len = Int(rawLen)
                if fieldNumber == targetField {
                    return offset..<(offset + len)
                }
                offset += len
            case 5:
                guard offset + 4 <= count else { return nil }
                offset += 4
            default:
                return nil
            }
        }
        return nil
    }

    static func firstInt64(_ fields: [Int: [Value]], _ number: Int) -> Int64? {
        guard case .varint(let raw)? = fields[number]?.first else { return nil }
        return Int64(bitPattern: raw)
    }

    static func firstBytes(_ fields: [Int: [Value]], _ number: Int) -> Data? {
        guard case .bytes(let data)? = fields[number]?.first else { return nil }
        return data
    }

    static func firstString(_ fields: [Int: [Value]], _ number: Int) -> String? {
        guard let data = firstBytes(fields, number), !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeNested(
        _ fields: [Int: [Value]],
        _ number: Int,
        depth: Int,
        wantedFields: Set<Int>? = nil
    ) -> [Int: [Value]]? {
        guard let data = firstBytes(fields, number) else { return nil }
        return decodeFields(data, depth: depth + 1, wantedFields: wantedFields)
    }

    /// Decodes a google.protobuf.Duration or Timestamp `{ seconds: field 1, nanos: field 2 }` to milliseconds.
    static func decodeDurationMs(_ data: Data?, depth: Int) -> Int? {
        guard let data, !data.isEmpty, let fields = decodeFields(data, depth: depth + 1) else {
            return nil
        }
        let sec = firstInt64(fields, 1) ?? 0
        let nanos = firstInt64(fields, 2) ?? 0
        guard sec >= 0, nanos >= 0, nanos < 1_000_000_000 else { return nil }
        let total = Double(sec) * 1000.0 + Double(nanos) / 1_000_000.0
        guard total.isFinite, total >= 0, total <= Double(TranscriptRecord.maxTelemetryDurationMs) else { return nil }
        return Int(total.rounded())
    }
}

public struct ConversationGenMetadataRow: Sendable, Equatable {
    public let idx: Int?
    public let inputTokens: Int
    public let cacheReadTokens: Int
    public let outputTokens: Int
    public let thinkingTokens: Int?
    public let thinkingState: ThinkingAccountingState
    public let ttftMs: Int?
    public let streamingMs: Int?
    public let modelEnum: Int?
    public let usageModelEnum: Int?
    public let modelName: String?
    public let rawModelId: String?
    public let displayModelName: String?
    public let executionModelEnum: Int?

    public init(
        idx: Int? = nil,
        inputTokens: Int,
        cacheReadTokens: Int,
        outputTokens: Int,
        thinkingTokens: Int? = nil,
        thinkingState: ThinkingAccountingState? = nil,
        ttftMs: Int? = nil,
        streamingMs: Int? = nil,
        modelEnum: Int? = nil,
        usageModelEnum: Int? = nil,
        modelName: String? = nil,
        rawModelId: String? = nil,
        displayModelName: String? = nil,
        executionModelEnum: Int? = nil
    ) {
        self.idx = idx
        self.inputTokens = max(0, inputTokens)
        self.cacheReadTokens = max(0, cacheReadTokens)
        self.outputTokens = max(0, outputTokens)
        if let t = thinkingTokens, t > 0, t <= self.outputTokens {
            self.thinkingTokens = t
            self.thinkingState = thinkingState ?? .positive
        } else {
            self.thinkingTokens = nil
            if let explicitState = thinkingState {
                self.thinkingState = explicitState
            } else if let t = thinkingTokens, t == 0, self.outputTokens > 0 {
                self.thinkingState = .explicitZero
            } else {
                self.thinkingState = .unknown
            }
        }
        if let f = ttftMs, f >= 0, f <= TranscriptRecord.maxTelemetryDurationMs {
            self.ttftMs = f
        } else {
            self.ttftMs = nil
        }
        if let s = streamingMs, s > 0, s <= TranscriptRecord.maxTelemetryDurationMs {
            self.streamingMs = s
        } else {
            self.streamingMs = nil
        }
        self.modelEnum = modelEnum
        self.usageModelEnum = usageModelEnum
        self.rawModelId = rawModelId
        self.displayModelName = displayModelName
        self.modelName = modelName ?? displayModelName ?? rawModelId
        self.executionModelEnum = executionModelEnum
    }
}

public enum ConversationDBReadResult: Sendable, Equatable {
    case loaded(rows: [ConversationGenMetadataRow], signature: String, derivedParentId: String? = nil)
    case missing(signature: String)
    case transientFailure
}

/// Strictly read-only, fallback-safe telemetry reader for `~/.gemini/antigravity/conversations/<id>.db`.
/// Never reads conversation prompts or text payloads — only numeric metrics, enums, durations, and model labels.
public struct ConversationTelemetryReader: Sendable {
    public static let defaultMatchLookahead = 8

    /// Known Antigravity model enum mappings from the active `ModelCatalogRegistry` snapshot.
    public static var knownModelEnums: [Int: String] {
        ModelCatalogRegistry.shared.current.modelEnums
    }

    public let conversationsDirectory: URL

    public init(conversationsDirectory: URL) {
        self.conversationsDirectory = conversationsDirectory
    }

    public static var defaultDesktopConversationsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true)
    }

    public static var defaultCLIConversationsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli/conversations", isDirectory: true)
    }

    public func databaseURL(for conversationId: String) -> URL? {
        guard isValidConversationId(conversationId) else { return nil }
        return conversationsDirectory.appendingPathComponent("\(conversationId).db", isDirectory: false)
    }

    /// Computes a lightweight `db + -wal` signature (`mtimeSec:mtimeNsec:size`) via `lstat`.
    /// Returns `"missing"` when the DB does not exist or is a symlink/non-regular file.
    public func signature(for conversationId: String) -> String {
        guard let dbURL = databaseURL(for: conversationId) else { return "missing" }
        guard PathSafety.isDatabasePathSymlinkFree(atPath: dbURL.path) else {
            return "missing"
        }
        guard let dbMeta = regularFileStatSignature(atPath: dbURL.path) else {
            return "missing"
        }
        let walMeta = regularFileStatSignature(atPath: dbURL.path + "-wal") ?? ""
        return "\(dbMeta)|\(walMeta)"
    }

    /// Reads and decodes `gen_metadata` rows from `<id>.db` strictly in read-only mode.
    public func readGenMetadata(for conversationId: String) -> ConversationDBReadResult {
        guard let dbURL = databaseURL(for: conversationId) else {
            return .missing(signature: "missing")
        }
        let sig = signature(for: conversationId)
        guard sig != "missing" else {
            return .missing(signature: "missing")
        }

        // Re-verify ancestor chain + DB + sidecars contain zero symlinks before handing path to SQLite.
        guard PathSafety.isDatabasePathSymlinkFree(atPath: dbURL.path) else {
            return .missing(signature: "missing")
        }

        // Closed SQLite WAL databases without `-wal`/`-shm` fail plain `mode=ro` with SQLITE_CANTOPEN
        // because read-only connections cannot create `-shm`. Use `immutable=1` ONLY when no non-empty
        // `-wal` file is present so active WAL writes are always read through normal `mode=ro`.
        let walSize = regularFileSize(atPath: dbURL.path + "-wal")
        let hasActiveWAL = (walSize ?? 0) > 0
        let encodedPath = dbURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbURL.path
        let uri = hasActiveWAL
            ? "file:\(encodedPath)?mode=ro"
            : "file:\(encodedPath)?mode=ro&immutable=1"

        var db: OpaquePointer?
        let openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI
        let openRC = sqlite3_open_v2(uri, &db, openFlags, nil)
        guard openRC == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            if openRC == SQLITE_BUSY || openRC == SQLITE_LOCKED {
                return .transientFailure
            }
            return isRegularNonSymlink(atPath: dbURL.path) ? .transientFailure : .missing(signature: "missing")
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 150)

        let sql = "SELECT idx, data FROM gen_metadata ORDER BY idx ASC;"
        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else {
            if prepRC == SQLITE_BUSY || prepRC == SQLITE_LOCKED {
                return .transientFailure
            }
            // Missing table or unreadable schema: treat as loaded empty so we don't spin retrying.
            return .loaded(rows: [], signature: sig)
        }
        defer { sqlite3_finalize(stmt) }

        var rows: [ConversationGenMetadataRow] = []
        while true {
            let stepRC = sqlite3_step(stmt)
            if stepRC == SQLITE_ROW {
                let rowIdx = Int(sqlite3_column_int64(stmt, 0))
                if let ptr = sqlite3_column_blob(stmt, 1) {
                    let count = Int(sqlite3_column_bytes(stmt, 1))
                    if count > 0 {
                        let rawBuf = UnsafeRawBufferPointer(start: ptr, count: count)
                        if let decoded = Self.decodeGenerationRow(rawBuf, idx: rowIdx) {
                            rows.append(decoded)
                        }
                    }
                }
            } else if stepRC == SQLITE_DONE {
                break
            } else if stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED {
                return .transientFailure
            } else {
                return .transientFailure
            }
        }

        let derivedParentId = Self.readDerivedParentId(from: db, conversationId: conversationId)
        return .loaded(rows: rows, signature: sig, derivedParentId: derivedParentId)
    }

    private static let derivedParentWanted: Set<Int> = [6]
    private static let derivedTrajectoryType: Int64 = 22

    /// Decodes the parent `cascade_id` UUID from `parent_references.data` protobuf field 6.
    /// Validates strict canonical 36-character UUID format so non-ID bytes are never accepted.
    public static func decodeDerivedParentCascadeId(_ blob: Data) -> String? {
        blob.withUnsafeBytes { decodeDerivedParentCascadeId($0) }
    }

    private static func decodeDerivedParentCascadeId(_ rawBuf: UnsafeRawBufferPointer) -> String? {
        guard let fields = WireProtobuf.decodeBuffer(rawBuf, depth: 1, wantedFields: derivedParentWanted),
              let rawId = WireProtobuf.firstString(fields, 6) else {
            return nil
        }
        return Self.isValidCanonicalUUID(rawId) ? rawId : nil
    }

    private static func isValidCanonicalUUID(_ value: String) -> Bool {
        let utf8 = Array(value.utf8)
        guard utf8.count == 36 else { return false }
        for (i, b) in utf8.enumerated() {
            if i == 8 || i == 13 || i == 18 || i == 23 {
                guard b == 45 else { return false } // '-'
            } else {
                let isHex = (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102)
                guard isHex else { return false }
            }
        }
        return true
    }

    private static func readDerivedParentId(from db: OpaquePointer, conversationId: String) -> String? {
        var metaStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT trajectory_type FROM trajectory_meta LIMIT 1;", -1, &metaStmt, nil) == SQLITE_OK,
              let metaStmt else {
            return nil
        }
        defer { sqlite3_finalize(metaStmt) }
        guard sqlite3_step(metaStmt) == SQLITE_ROW else { return nil }
        let trajectoryType = sqlite3_column_int64(metaStmt, 0)
        guard trajectoryType == derivedTrajectoryType else { return nil }

        var refStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT data FROM parent_references ORDER BY idx ASC LIMIT 1;", -1, &refStmt, nil) == SQLITE_OK,
              let refStmt else {
            return nil
        }
        defer { sqlite3_finalize(refStmt) }
        guard sqlite3_step(refStmt) == SQLITE_ROW,
              let ptr = sqlite3_column_blob(refStmt, 0) else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(refStmt, 0))
        guard count > 0 else { return nil }
        let rawBuf = UnsafeRawBufferPointer(start: ptr, count: count)
        guard let parentId = decodeDerivedParentCascadeId(rawBuf),
              parentId.caseInsensitiveCompare(conversationId) != .orderedSame else {
            return nil
        }
        return parentId
    }

    private static let generationWanted: Set<Int> = [1, 3]
    private static let chatWanted: Set<Int> = [3, 4, 11, 12, 19, 21]
    private static let usageWanted: Set<Int> = [1, 2, 3, 5, 9, 10]
    private static let plannerWanted: Set<Int> = [60]
    private static let planExecWanted: Set<Int> = [1]

    public static func decodeGenerationRow(_ blob: Data, idx: Int? = nil) -> ConversationGenMetadataRow? {
        blob.withUnsafeBytes { decodeGenerationRow($0, idx: idx) }
    }

    private static func decodeGenerationRow(_ rawBuf: UnsafeRawBufferPointer, idx: Int? = nil) -> ConversationGenMetadataRow? {
        guard let chatRange = WireProtobuf.firstBytesRange(in: rawBuf, field: 1) else {
            return nil
        }
        let chatSlice = UnsafeRawBufferPointer(rebasing: rawBuf[chatRange])
        guard let chat = WireProtobuf.decodeBuffer(chatSlice, depth: 1, wantedFields: chatWanted),
              let usage = WireProtobuf.decodeNested(chat, 4, depth: 1, wantedFields: usageWanted) else {
            return nil
        }

        let usageModelEnum = WireProtobuf.firstInt64(usage, 1).flatMap { $0 > 0 ? Int($0) : nil }
        let input = Int(max(0, WireProtobuf.firstInt64(usage, 2) ?? 0))
        let output = Int(max(0, WireProtobuf.firstInt64(usage, 3) ?? 0))
        let cacheRead = Int(max(0, WireProtobuf.firstInt64(usage, 5) ?? 0))
        let rawThinking = WireProtobuf.firstInt64(usage, 9).map { Int($0) }
        let rawReply = WireProtobuf.firstInt64(usage, 10).map { Int($0) }

        let thinkingTokens: Int?
        let thinkingState: ThinkingAccountingState
        if let rawT = rawThinking {
            if rawT > 0 && rawT <= output {
                thinkingTokens = rawT
                thinkingState = .positive
            } else if rawT == 0 && output > 0 {
                thinkingTokens = nil
                thinkingState = .explicitZero
            } else {
                thinkingTokens = nil
                thinkingState = .unknown
            }
        } else if output > 0, let rawR = rawReply, rawR == output {
            thinkingTokens = nil
            thinkingState = .explicitZero
        } else {
            thinkingTokens = nil
            thinkingState = .unknown
        }

        let modelEnum = WireProtobuf.firstInt64(chat, 3).flatMap { $0 > 0 ? Int($0) : nil }
        let rawName21 = WireProtobuf.firstString(chat, 21)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName19 = WireProtobuf.firstString(chat, 19)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayModelName = (rawName21?.isEmpty == false) ? rawName21 : nil
        let rawModelId = (rawName19?.isEmpty == false) ? rawName19 : nil
        let resolvedName = displayModelName ?? rawModelId

        let ttftMs = WireProtobuf.decodeDurationMs(WireProtobuf.firstBytes(chat, 11), depth: 1)
        let streamingMs = WireProtobuf.decodeDurationMs(WireProtobuf.firstBytes(chat, 12), depth: 1)

        var executionModelEnum: Int? = nil
        if let pcRange = WireProtobuf.firstBytesRange(in: rawBuf, field: 3) {
            let pcSlice = UnsafeRawBufferPointer(rebasing: rawBuf[pcRange])
            if let peRange = WireProtobuf.firstBytesRange(in: pcSlice, field: 60) {
                let peSlice = UnsafeRawBufferPointer(rebasing: pcSlice[peRange])
                if let planExecute = WireProtobuf.decodeBuffer(peSlice, depth: 2, wantedFields: planExecWanted),
                   let rawExec = WireProtobuf.firstInt64(planExecute, 1), rawExec > 0 {
                    executionModelEnum = Int(rawExec)
                }
            }
        }

        return ConversationGenMetadataRow(
            idx: idx,
            inputTokens: input,
            cacheReadTokens: cacheRead,
            outputTokens: output,
            thinkingTokens: thinkingTokens,
            thinkingState: thinkingState,
            ttftMs: ttftMs,
            streamingMs: streamingMs,
            modelEnum: modelEnum,
            usageModelEnum: usageModelEnum,
            modelName: resolvedName,
            rawModelId: rawModelId,
            displayModelName: displayModelName,
            executionModelEnum: executionModelEnum
        )
    }

    /// Model priority tier for monotonic merge & Level <= 2 Orchestrator replacement guard.
    /// - Level 3: concrete non-unknown, non-Orchestrator model name
    /// - Level 2: Orchestrator family (bare `Orchestrator` or `Orchestrator (...)`)
    /// - Level 1: `unknown` or empty
    public static func modelPriorityLevel(_ rawModel: String) -> Int {
        let trimmed = rawModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty || trimmed == "unknown" {
            return 1
        }
        if trimmed == "orchestrator"
            || trimmed.hasPrefix("orchestrator ")
            || trimmed.hasPrefix("orchestrator(")
            || trimmed.hasPrefix("orchestrator-")
            || trimmed.hasPrefix("orchestrator_") {
            return 2
        }
        return 3
    }

    /// Strict privacy & schema-drift guard for DB `chat.modelName` candidates:
    /// length <= 64, ASCII allowlist `[A-Za-z0-9 .()_-]`, Level 3, and either priced in `PricingCatalog`
    /// or present in `knownModelEnums.values` so arbitrary prompt/body text can never be persisted as `m`.
    public static func isTrustedModelNameCandidate(
        _ raw: String,
        at timestamp: Date,
        pricing: PricingCatalog = .default
    ) -> Bool {
        isTrustedModelNameCandidate(raw, at: timestamp, catalog: pricing.resolveSnapshot())
    }

    static func isTrustedModelNameCandidate(
        _ raw: String,
        at timestamp: Date,
        catalog: CompiledModelCatalog
    ) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return false }
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 0x30 && v <= 0x39) // 0-9
                || (v >= 0x41 && v <= 0x5A)   // A-Z
                || (v >= 0x61 && v <= 0x7A)   // a-z
                || v == 0x20                  // space
                || v == 0x2E                  // .
                || v == 0x28 || v == 0x29     // ( )
                || v == 0x5F || v == 0x2D     // _ -
            if !ok { return false }
        }
        guard modelPriorityLevel(trimmed) == 3 else { return false }
        if catalog.modelEnumValues.contains(trimmed) { return true }
        let parsed = catalog.parseStrictModelIdentity(trimmed)
        guard parsed.family != "unknown", !parsed.isOrchestratorWrapper else { return false }
        return catalog.price(for: trimmed, at: timestamp) != nil
    }

    /// Resolves a replacement model name strictly for Level <= 2 (Orchestrator family / unknown) records,
    /// enforcing `isTrustedModelNameCandidate` and protecting priced original values from unpriced replacements.
    public static func resolveEnrichedModel(
        transcriptModel: String,
        at timestamp: Date,
        genRow: ConversationGenMetadataRow,
        pricing: PricingCatalog = .default
    ) -> String {
        resolveEnrichedModel(
            transcriptModel: transcriptModel,
            at: timestamp,
            genRow: genRow,
            catalog: pricing.resolveSnapshot()
        )
    }

    static func resolveEnrichedModel(
        transcriptModel: String,
        at timestamp: Date,
        genRow: ConversationGenMetadataRow,
        catalog: CompiledModelCatalog
    ) -> String {
        // Precondition: never rewrite concrete Level 3 non-Orchestrator models.
        guard modelPriorityLevel(transcriptModel) <= 2 else {
            return transcriptModel
        }

        var candidate: String? = nil
        if let name = genRow.modelName,
           isTrustedModelNameCandidate(name, at: timestamp, catalog: catalog) {
            candidate = name.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let mEnum = genRow.modelEnum,
                  let mapped = catalog.modelEnums[mEnum],
                  modelPriorityLevel(mapped) == 3 {
            candidate = mapped
        } else if let execEnum = genRow.executionModelEnum,
                  genRow.modelEnum == execEnum,
                  let mapped = catalog.modelEnums[execEnum],
                  modelPriorityLevel(mapped) == 3 {
            candidate = mapped
        }

        guard let resolved = candidate else {
            return transcriptModel
        }

        // Pricing protection: if original model is priced, never replace with an unpriced candidate.
        if catalog.price(for: transcriptModel, at: timestamp) != nil,
           catalog.price(for: resolved, at: timestamp) == nil {
            return transcriptModel
        }
        return resolved
    }

    /// Ordered finite-lookahead matching by strict `(inputTokens, cacheReadTokens, outputTokens)` triplet equality.
    public static func enrichRecords(
        _ records: [TranscriptRecord],
        with genRows: [ConversationGenMetadataRow],
        lookahead: Int = defaultMatchLookahead,
        pricing: PricingCatalog = .default,
        resolveModels: Bool = false
    ) -> (records: [TranscriptRecord], matchedCount: Int) {
        let res = enrichRecordsWithEvidence(
            records,
            with: genRows,
            lookahead: lookahead,
            pricing: pricing,
            resolveModels: resolveModels
        )
        return (res.records, res.matchedCount)
    }

    public static func enrichRecordsWithEvidence(
        _ records: [TranscriptRecord],
        with genRows: [ConversationGenMetadataRow],
        lookahead: Int = defaultMatchLookahead,
        pricing: PricingCatalog = .default,
        resolveModels: Bool = false,
        nominalModels: [String]? = nil
    ) -> (records: [TranscriptRecord], matchedCount: Int, evidenceByKey: [TurnEvidenceKey: TurnTelemetryEvidence]) {
        guard !records.isEmpty, !genRows.isEmpty else {
            return (records, 0, [:])
        }

        let catalog = pricing.resolveSnapshot()
        var result = records
        var evidenceByKey: [TurnEvidenceKey: TurnTelemetryEvidence] = [:]
        var genCursor = 0
        var matched = 0
        let window = max(1, lookahead)

        for i in 0..<result.count {
            let rec = result[i]
            let upper = min(genRows.count, genCursor + window)
            var matchIdx: Int? = nil
            var tripletMatches = 0
            if genCursor < upper {
                for j in genCursor..<upper {
                    let g = genRows[j]
                    if g.inputTokens == rec.inputTokens
                        && g.cacheReadTokens == rec.cacheReadTokens
                        && g.outputTokens == rec.outputTokens {
                        if matchIdx == nil { matchIdx = j }
                        tripletMatches += 1
                    }
                }
            }
            guard let found = matchIdx else { continue }
            let g = genRows[found]
            genCursor = found + 1
            matched += 1

            var duplicateRecTriplet = false
            let recLower = max(0, i - window + 1)
            let recUpper = min(result.count, i + window)
            for r in recLower..<recUpper where r != i {
                let other = result[r]
                if other.inputTokens == rec.inputTokens
                    && other.cacheReadTokens == rec.cacheReadTokens
                    && other.outputTokens == rec.outputTokens {
                    duplicateRecTriplet = true
                    break
                }
            }

            let confidence: TelemetryMatchConfidence = (tripletMatches == 1 && !duplicateRecTriplet)
                ? .exactUnique
                : .ambiguous
            let nominal = (nominalModels != nil && i < nominalModels!.count) ? nominalModels![i] : rec.model

            let evidence = TurnTelemetryEvidence(
                dbRowIdx: g.idx,
                matchConfidence: confidence,
                nominalModel: nominal,
                thinkingState: g.thinkingState,
                thinkingTokens: g.thinkingTokens,
                chatModelEnum: g.modelEnum,
                usageModelEnum: g.usageModelEnum,
                executionModelEnum: g.executionModelEnum,
                rawModelId: g.rawModelId,
                displayModelName: g.displayModelName
            )
            evidenceByKey[TurnEvidenceKey(record: rec)] = evidence

            // Resolve from nominal transcript model so catalog enum updates/corrections can re-resolve
            // original Orchestrator/unknown (Level <= 2) turns while still protecting original Level 3 models
            // and never downgrading an already-priced model to an unpriced candidate.
            let mergedModel: String
            if resolveModels {
                let reResolved = resolveEnrichedModel(
                    transcriptModel: nominal,
                    at: rec.timestamp,
                    genRow: g,
                    catalog: catalog
                )
                let losesPricing = (catalog.price(for: rec.model, at: rec.timestamp) != nil)
                    && (catalog.price(for: reResolved, at: rec.timestamp) == nil)
                if !losesPricing, modelPriorityLevel(reResolved) >= modelPriorityLevel(rec.model) {
                    mergedModel = reResolved
                } else {
                    mergedModel = rec.model
                }
            } else {
                mergedModel = rec.model
            }

            let mergedThinking = g.thinkingTokens ?? rec.thinkingTokens
            let mergedTtft = g.ttftMs ?? rec.ttftMs
            let mergedStreaming = g.streamingMs ?? rec.streamingMs

            result[i] = TranscriptRecord(
                timestamp: rec.timestamp,
                model: mergedModel,
                inputTokens: rec.inputTokens,
                cacheReadTokens: rec.cacheReadTokens,
                outputTokens: rec.outputTokens,
                conversationId: rec.conversationId,
                thinkingTokens: mergedThinking,
                ttftMs: mergedTtft,
                streamingMs: mergedStreaming
            )
        }

        return (result, matched, evidenceByKey)
    }

    private func isValidConversationId(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128 else { return false }
        for ch in id {
            let ok = ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_")
            if !ok { return false }
        }
        return true
    }

    private func isRegularNonSymlink(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    private func regularFileStatSignature(atPath path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        return "\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec):\(st.st_size)"
    }

    private func regularFileSize(atPath path: String) -> Int64? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        return Int64(st.st_size)
    }
}
