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
        private struct FunctionWrapper: Decodable {
            let name: String?
        }

        let name: String?

        enum CodingKeys: String, CodingKey {
            case name
            case function
        }

        init(from decoder: any Decoder) throws {
            if let single = try? decoder.singleValueContainer(),
               let rawString = try? single.decode(String.self) {
                self.name = rawString
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let direct = try container.decodeIfPresent(String.self, forKey: .name) {
                self.name = direct
            } else if let fn = try container.decodeIfPresent(FunctionWrapper.self, forKey: .function) {
                self.name = fn.name
            } else {
                self.name = nil
            }
        }
    }

    private struct RawLine: Decodable {
        let type: String?
        let source: String?
        let createdAt: String?
        let model: String?
        let inputTokens: Int?
        let cacheReadTokens: Int?
        let outputTokens: Int?
        let toolCalls: [RawToolCall]?

        enum CodingKeys: String, CodingKey {
            case type
            case source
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

    fileprivate enum PlanModeDirective: Sendable, Equatable {
        case enter
        case exit
    }

    fileprivate struct PendingSwitchState: Sendable, Equatable {
        var userInput = false
        var enterPlanMode = false
        var exitPlanMode = false

        mutating func apply(_ directives: [PlanModeDirective]) {
            for directive in directives {
                switch directive {
                case .enter:
                    enterPlanMode = true
                case .exit:
                    exitPlanMode = true
                    enterPlanMode = false
                }
            }
        }
    }

    private static func isUserInputLine(type: String?, source: String?) -> Bool {
        if let t = type?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), t == "USER_INPUT" {
            return true
        }
        if let s = source?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), s == "USER_EXPLICIT" {
            return true
        }
        return false
    }

    private static func isNonModelAccountingLine(type: String?, source: String?) -> Bool {
        if let t = type?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           t == "CHECKPOINT" || t == "SYSTEM_MESSAGE" || t == "ERROR_MESSAGE" {
            return true
        }
        if let s = source?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           s == "SYSTEM" {
            return true
        }
        return false
    }

    private func parseLineWithTools(
        _ data: Data,
        conversationId: String,
        fallbackModel: String?,
        decoder: JSONDecoder
    ) -> (
        record: TranscriptRecord?,
        toolEvents: [ToolCallEvent],
        isUserInput: Bool,
        hasEnterPlanMode: Bool,
        hasExitPlanMode: Bool,
        planDirectives: [PlanModeDirective],
        isAccountingOnly: Bool
    ) {
        guard !data.isEmpty else { return (nil, [], false, false, false, [], false) }
        guard let raw = try? decoder.decode(RawLine.self, from: data) else {
            return (nil, [], false, false, false, [], false)
        }
        let isUserInput = Self.isUserInputLine(type: raw.type, source: raw.source)
        let isAccountingOnly = Self.isNonModelAccountingLine(type: raw.type, source: raw.source)

        var toolNames: [String] = []
        var hasEnterPlanMode = false
        var hasExitPlanMode = false
        var planDirectives: [PlanModeDirective] = []
        if let rawCalls = raw.toolCalls, !rawCalls.isEmpty {
            toolNames.reserveCapacity(rawCalls.count)
            for tc in rawCalls {
                if let name = tc.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    let lower = name.lowercased()
                    if lower == "enter_plan_mode" {
                        hasEnterPlanMode = true
                        planDirectives.append(.enter)
                    } else if lower == "exit_plan_mode" {
                        hasExitPlanMode = true
                        planDirectives.append(.exit)
                    }
                    toolNames.append(name)
                }
            }
        }

        guard let createdAt = raw.createdAt, let timestamp = ISO8601DateParser.parse(createdAt) else {
            return (nil, [], isUserInput, hasEnterPlanMode, hasExitPlanMode, planDirectives, isAccountingOnly)
        }

        let toolEvents = toolNames.map { ToolCallEvent(timestamp: timestamp, name: $0) }

        // Only lines carrying token metrics represent billed/tracked model responses.
        guard raw.inputTokens != nil || raw.outputTokens != nil || raw.cacheReadTokens != nil else {
            return (nil, toolEvents, isUserInput, hasEnterPlanMode, hasExitPlanMode, planDirectives, isAccountingOnly)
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
        return (record, toolEvents, isUserInput, hasEnterPlanMode, hasExitPlanMode, planDirectives, isAccountingOnly)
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
        var pendingSignals = PendingSwitchState()
        let res = parseDataWithSignals(
            data,
            conversationId: conversationId,
            lastKnownModel: &lastKnownModel,
            pendingSignals: &pendingSignals
        )
        return (res.records, res.toolEvents)
    }

    fileprivate func parseDataWithSignals(
        _ data: Data,
        conversationId: String,
        lastKnownModel: inout String?,
        pendingSignals: inout PendingSwitchState
    ) -> (records: [TranscriptRecord], toolEvents: [ToolCallEvent], turnSignals: [TurnSwitchSignal]) {
        var results: [TranscriptRecord] = []
        var allTools: [ToolCallEvent] = []
        var turnSignals: [TurnSwitchSignal] = []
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
                if parsed.isUserInput {
                    pendingSignals.userInput = true
                }
                if let record = parsed.record {
                    if record.model.lowercased() != "unknown" {
                        lastKnownModel = record.model
                    } else {
                        hasLeadingUnknown = true
                    }
                    results.append(record)
                    // Attach current pending boundaries onto accounting records too (e.g. CHECKPOINT naming the new model)
                    // while keeping pending state alive until the actual model response arrives.
                    turnSignals.append(TurnSwitchSignal(
                        precededByUserInput: pendingSignals.userInput,
                        hasEnterPlanMode: parsed.hasEnterPlanMode,
                        hasExitPlanMode: parsed.hasExitPlanMode,
                        precededByEnterPlanMode: pendingSignals.enterPlanMode,
                        precededByExitPlanMode: pendingSignals.exitPlanMode
                    ))
                    if parsed.isAccountingOnly {
                        pendingSignals.apply(parsed.planDirectives)
                    } else {
                        pendingSignals = PendingSwitchState()
                    }
                } else {
                    pendingSignals.apply(parsed.planDirectives)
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
        return (results, allTools, turnSignals)
    }
}

/// Pairs a `brain` directory with its corresponding read-only `conversations` SQLite directory and source identity.
public struct TranscriptSource: Sendable, Equatable {
    public let brainDirectory: URL
    public let conversationsDirectory: URL?
    public let sourceId: String
    public let sourceKind: TranscriptSourceKind
    public let displayLabel: String?
    public let includeInQuotaCalibration: Bool

    public init(
        brainDirectory: URL,
        conversationsDirectory: URL? = nil,
        sourceId: String = "desktop",
        sourceKind: TranscriptSourceKind = .desktop,
        displayLabel: String? = nil,
        includeInQuotaCalibration: Bool = true
    ) {
        self.brainDirectory = brainDirectory
        self.conversationsDirectory = conversationsDirectory
        self.sourceId = sourceId
        self.sourceKind = sourceKind
        self.displayLabel = displayLabel
        self.includeInQuotaCalibration = includeInQuotaCalibration
    }
}

public struct TranscriptRefreshOutcome: Sendable, Equatable {
    public let records: [TranscriptRecord]
    public let conversationCount: Int
    public let sourceGeneration: UInt64
    public let sourcesByConversationId: [String: ConversationSourceAttribution]
    public let calibrationEligibleRecords: [TranscriptRecord]

    public init(
        records: [TranscriptRecord],
        conversationCount: Int,
        sourceGeneration: UInt64,
        sourcesByConversationId: [String: ConversationSourceAttribution],
        calibrationEligibleRecords: [TranscriptRecord]
    ) {
        self.records = records
        self.conversationCount = conversationCount
        self.sourceGeneration = sourceGeneration
        self.sourcesByConversationId = sourcesByConversationId
        self.calibrationEligibleRecords = calibrationEligibleRecords
    }
}

/// Incremental file-cursor index over Antigravity `brain/<id>/.system_generated/logs/transcript.jsonl` sources
/// (desktop `~/.gemini/antigravity/brain`, CLI `~/.gemini/antigravity-cli/brain`, and confirmed external sources).
public final class TranscriptIndex: Sendable {
    private static let headFingerprintCap = 256
    private static let maxConsecutiveDBFailures = 3

    private struct SourceEntry: Sendable, Equatable {
        let brainDirectory: URL
        let canonicalBrainPrefix: String
        let sourceId: String
        let sourceKind: TranscriptSourceKind
        let displayLabel: String?
        let includeInQuotaCalibration: Bool
        let telemetryReader: ConversationTelemetryReader?

        static func == (lhs: SourceEntry, rhs: SourceEntry) -> Bool {
            lhs.canonicalBrainPrefix == rhs.canonicalBrainPrefix
                && lhs.sourceId == rhs.sourceId
                && lhs.sourceKind == rhs.sourceKind
                && lhs.displayLabel == rhs.displayLabel
                && lhs.includeInQuotaCalibration == rhs.includeInQuotaCalibration
                && lhs.telemetryReader?.conversationsDirectory.standardizedFileURL.path == rhs.telemetryReader?.conversationsDirectory.standardizedFileURL.path
        }
    }

    private struct SourceRegistryState: Sendable {
        var generation: UInt64 = 1
        var entries: [SourceEntry]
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
        var catalogGeneration: UInt64 = 0
        var dbFailureCount: Int = 0
        var lastFailedDBSignature: String? = nil
        var recentToolEvents: [ToolCallEvent] = []
        var latestToolEvent: ToolCallEvent? = nil
        var turnSignals: [TurnSwitchSignal] = []
        var pendingUserInput: Bool = false
        var pendingEnterPlanMode: Bool = false
        var pendingExitPlanMode: Bool = false
        var evidenceByKey: [TurnEvidenceKey: TurnTelemetryEvidence] = [:]
        var derivedParentId: String? = nil
    }

    private struct State: Sendable {
        var cursors: [String: FileCursor] = [:]
        var hasSeededLedger = false
        var evidenceRevision = 0
        var lastActiveGeneration: UInt64 = 1
    }

    private let sourceRegistry: Mutex<SourceRegistryState>
    private let parser: TranscriptParser
    private let ledger: UsageLedger?
    private let attributionStore: SourceAttributionStore?
    private let pricing: PricingCatalog
    private let state = Mutex<State>(State())
    private let refreshLock = Mutex<Void>(())

    public var sourceGeneration: UInt64 {
        sourceRegistry.withLock { $0.generation }
    }

    public var brainDirectories: [URL] {
        sourceRegistry.withLock { $0.entries.map(\.brainDirectory) }
    }

    public init(
        sources: [TranscriptSource],
        parser: TranscriptParser = TranscriptParser(),
        ledgerURL: URL? = nil,
        attributionURL: URL? = nil,
        pricing: PricingCatalog = .default
    ) {
        let deduped = Self.buildEntries(from: sources)
        self.sourceRegistry = Mutex(SourceRegistryState(generation: 1, entries: deduped))
        self.parser = parser
        self.ledger = ledgerURL.map { UsageLedger(fileURL: $0) }
        if let attributionURL {
            self.attributionStore = SourceAttributionStore(fileURL: attributionURL)
        } else if let ledgerURL {
            let sibling = ledgerURL.deletingLastPathComponent()
                .appendingPathComponent("usage-monitor-attribution-v1.json", isDirectory: false)
            self.attributionStore = SourceAttributionStore(fileURL: sibling)
        } else {
            self.attributionStore = nil
        }
        self.pricing = pricing
    }

    public convenience init(
        brainDirectory: URL,
        parser: TranscriptParser = TranscriptParser(),
        ledgerURL: URL? = nil,
        conversationsDirectory: URL? = nil,
        attributionURL: URL? = nil,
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
            attributionURL: attributionURL,
            pricing: pricing
        )
    }

    private static func buildEntries(from sources: [TranscriptSource]) -> [SourceEntry] {
        var deduped: [SourceEntry] = []
        var seenPaths = Set<String>()
        for src in sources {
            let rawPath = src.brainDirectory.standardizedFileURL.path
            let canonical = PathSafety.canonicalSystemPrefixPath(rawPath) ?? rawPath
            guard !seenPaths.contains(canonical) else { continue }
            seenPaths.insert(canonical)
            deduped.append(
                SourceEntry(
                    brainDirectory: src.brainDirectory,
                    canonicalBrainPrefix: canonical,
                    sourceId: src.sourceId,
                    sourceKind: src.sourceKind,
                    displayLabel: src.displayLabel,
                    includeInQuotaCalibration: src.includeInQuotaCalibration,
                    telemetryReader: src.conversationsDirectory.map {
                        ConversationTelemetryReader(conversationsDirectory: $0)
                    }
                )
            )
        }
        return deduped
    }

    /// Atomically updates active transcript sources without blocking on an in-flight disk scan.
    /// Increments `sourceGeneration` so concurrent refreshes abort before mutating persisted ledgers.
    @discardableResult
    public func updateSources(_ newSources: [TranscriptSource]) -> UInt64 {
        let nextEntries = Self.buildEntries(from: newSources)
        return sourceRegistry.withLock { reg in
            if reg.entries == nextEntries {
                return reg.generation
            }
            reg.entries = nextEntries
            reg.generation &+= 1
            return reg.generation
        }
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
                conversationsDirectory: ConversationTelemetryReader.defaultDesktopConversationsDirectory,
                sourceId: "desktop",
                sourceKind: .desktop,
                displayLabel: nil,
                includeInQuotaCalibration: true
            ),
            TranscriptSource(
                brainDirectory: defaultCLIBrainDirectory,
                conversationsDirectory: ConversationTelemetryReader.defaultCLIConversationsDirectory,
                sourceId: "cli",
                sourceKind: .cli,
                displayLabel: nil,
                includeInQuotaCalibration: true
            ),
        ]
    }

    /// Synchronously flushes any pending buffered ledger and attribution writes to disk.
    public func flushLedger() {
        ledger?.flush()
        attributionStore?.flush()
    }

    /// Scans all configured brain directories incrementally and returns all parsed records + unique conversation count.
    public func refresh() -> (records: [TranscriptRecord], conversationCount: Int) {
        for _ in 0..<2 {
            if let detailed = refreshDetailed() {
                return (detailed.records, detailed.conversationCount)
            }
        }
        if let ledger {
            return ledger.mergeAndPersist(liveByConversation: [:])
        }
        return ([], 0)
    }

    /// Serialized, generation-guarded scan across active sources.
    /// Returns `nil` when `expectedSourceGeneration` mismatches or `updateSources(_:)` mutates sources mid-scan.
    public func refreshDetailed(
        expectedSourceGeneration: UInt64? = nil,
        now: Date = Date(),
        catalog: CompiledModelCatalog? = nil
    ) -> TranscriptRefreshOutcome? {
        refreshLock.withLock { _ in
            let activeCatalog = catalog ?? pricing.resolveSnapshot()
            let activeCatalogGen = activeCatalog.generation
            let activePricing = PricingCatalog(catalog: activeCatalog)
            let regSnapshot = sourceRegistry.withLock { $0 }
            let activeGen = regSnapshot.generation
            let activeSources = regSnapshot.entries
            if let expectedSourceGeneration, expectedSourceGeneration != activeGen {
                return nil
            }

            let initialSnapshot = state.withLock { $0 }
            var cursors = initialSnapshot.cursors
            let hasSeededLedger = initialSnapshot.hasSeededLedger
            var evidenceChanged = false
            if initialSnapshot.lastActiveGeneration != activeGen {
                let validPrefixes = activeSources.map { $0.canonicalBrainPrefix.hasSuffix("/") ? $0.canonicalBrainPrefix : $0.canonicalBrainPrefix + "/" }
                let countBefore = cursors.count
                cursors = cursors.filter { path, _ in
                    validPrefixes.contains { path.hasPrefix($0) }
                }
                if cursors.count != countBefore {
                    evidenceChanged = true
                }
            }

            var anyReadableSource = false
            var activePaths = Set<String>()
            var activeEntries: [(path: String, conversationId: String, source: SourceEntry)] = []
            var allRecords: [TranscriptRecord] = []
            var changedByConversation: [String: [TranscriptRecord]] = [:]
            var conversationIds = Set<String>()
            var pendingDBChecks: [(sourceIdx: Int, path: String, conversationId: String, currentSig: String, forceCheck: Bool)] = []
            var changedPaths = Set<String>()

            for (sourceIdx, source) in activeSources.enumerated() {
                guard case .opened(let brainFD) = PathSafety.openDirectoryNoFollow(atPath: source.canonicalBrainPrefix) else {
                    continue
                }
                defer { _ = Darwin.close(brainFD) }
                anyReadableSource = true

                let convNames = Self.listChildNames(dirFD: brainFD)
                for conversationId in convNames {
                    if conversationId.hasPrefix(".") { continue }
                    guard let convFD = PathSafety.openChildDirectoryNoFollow(parentFD: brainFD, name: conversationId) else {
                        continue
                    }
                    defer { _ = Darwin.close(convFD) }
                    guard let sysFD = PathSafety.openChildDirectoryNoFollow(parentFD: convFD, name: ".system_generated") else {
                        continue
                    }
                    defer { _ = Darwin.close(sysFD) }
                    guard let logsFD = PathSafety.openChildDirectoryNoFollow(parentFD: sysFD, name: "logs") else {
                        continue
                    }
                    defer { _ = Darwin.close(logsFD) }
                    guard let (fd, st) = PathSafety.openChildRegularFileNoFollow(parentFD: logsFD, name: "transcript.jsonl") else {
                        continue
                    }
                    defer { _ = Darwin.close(fd) }

                    let path = source.canonicalBrainPrefix + "/" + conversationId + "/.system_generated/logs/transcript.jsonl"
                    if activePaths.insert(path).inserted {
                        activeEntries.append((path: path, conversationId: conversationId, source: source))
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
                                var pendingSignals = TranscriptParser.PendingSwitchState()
                                let fresh = readSlice(fd: fd, offset: 0, fileSize: fileSize, conversationId: conversationId, lastKnownModel: &lastModel, pendingSignals: &pendingSignals)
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
                                    latestToolEvent: fresh.toolEvents.last,
                                    turnSignals: fresh.turnSignals,
                                    pendingUserInput: pendingSignals.userInput,
                                    pendingEnterPlanMode: pendingSignals.enterPlanMode,
                                    pendingExitPlanMode: pendingSignals.exitPlanMode
                                )
                                if hadEvidence { evidenceChanged = true }
                                fileChanged = true
                                transcriptChanged = true
                            } else if fileSize > cursor.byteOffset {
                                let hadNoModelBefore = (cursor.lastKnownModel == nil)
                                var lastModel = cursor.lastKnownModel
                                var pendingSignals = TranscriptParser.PendingSwitchState(
                                    userInput: cursor.pendingUserInput,
                                    enterPlanMode: cursor.pendingEnterPlanMode,
                                    exitPlanMode: cursor.pendingExitPlanMode
                                )
                                let delta = readSlice(fd: fd, offset: cursor.byteOffset, fileSize: fileSize, conversationId: conversationId, lastKnownModel: &lastModel, pendingSignals: &pendingSignals)
                                cursor.byteOffset = delta.newOffset
                                cursor.mtimeSec = mtimeSec
                                cursor.mtimeNsec = mtimeNsec
                                cursor.headFingerprint = upgradedHash
                                cursor.headFingerprintLength = upgradedLen
                                cursor.lastKnownModel = lastModel
                                cursor.pendingUserInput = pendingSignals.userInput
                                cursor.pendingEnterPlanMode = pendingSignals.enterPlanMode
                                cursor.pendingExitPlanMode = pendingSignals.exitPlanMode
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
                                cursor.turnSignals.append(contentsOf: delta.turnSignals)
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
                            let catalogChanged = cursor.catalogGeneration != activeCatalogGen
                            if transcriptChanged || cursor.dbSignature != currentSig || (catalogChanged && currentSig != "missing") {
                                pendingDBChecks.append((
                                    sourceIdx: sourceIdx,
                                    path: path,
                                    conversationId: conversationId,
                                    currentSig: currentSig,
                                    forceCheck: transcriptChanged || catalogChanged
                                ))
                            } else if catalogChanged && currentSig == "missing" {
                                cursor.catalogGeneration = activeCatalogGen
                                cursors[path] = cursor
                            }
                        }
                    } else {
                        let headData = VersionedJSONFileStore.preadBytes(
                            fd: fd,
                            offset: 0,
                            maxCount: Self.headFingerprintCap
                        ) ?? Data()
                        var lastModel: String? = nil
                        var pendingSignals = TranscriptParser.PendingSwitchState()
                        let fresh = readSlice(fd: fd, offset: 0, fileSize: fileSize, conversationId: conversationId, lastKnownModel: &lastModel, pendingSignals: &pendingSignals)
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
                            latestToolEvent: fresh.toolEvents.last,
                            turnSignals: fresh.turnSignals,
                            pendingUserInput: pendingSignals.userInput,
                            pendingEnterPlanMode: pendingSignals.enterPlanMode,
                            pendingExitPlanMode: pendingSignals.exitPlanMode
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

            // Guard against concurrent updateSources(_:) arriving mid-scan before mutating state or ledger.
            let latestGen = sourceRegistry.withLock { $0.generation }
            if latestGen != activeGen {
                return nil
            }

            if !anyReadableSource {
                state.withLock { s in
                    if !s.cursors.isEmpty { s.evidenceRevision += 1 }
                    s.cursors.removeAll()
                    s.lastActiveGeneration = activeGen
                }
                let persistedAttribution = attributionStore?.snapshot(now: now) ?? [:]
                let resolvedAttribution = Self.resolveAttributionLabels(persistedAttribution, activeSources: activeSources)
                if let ledger {
                    let merged = ledger.mergeAndPersist(liveByConversation: [:], now: now)
                    let visible = Self.filterVisibleRecordsAndAttribution(
                        merged.records,
                        attributionByConversation: resolvedAttribution,
                        activeSources: activeSources
                    )
                    let calRecords = Self.filterCalibrationEligibleRecords(
                        visible.records,
                        attributionByConversation: visible.attribution,
                        activeSources: activeSources
                    )
                    return TranscriptRefreshOutcome(
                        records: visible.records,
                        conversationCount: visible.conversationCount,
                        sourceGeneration: activeGen,
                        sourcesByConversationId: visible.attribution,
                        calibrationEligibleRecords: calRecords
                    )
                }
                return TranscriptRefreshOutcome(
                    records: [],
                    conversationCount: 0,
                    sourceGeneration: activeGen,
                    sourcesByConversationId: resolvedAttribution,
                    calibrationEligibleRecords: []
                )
            }

            // Read changed/cold conversation DBs in parallel when >= 4 conversations need enrichment.
            if !pendingDBChecks.isEmpty {
                let dbResults: [ConversationDBReadResult]
                if pendingDBChecks.count >= 4 {
                    let box = Mutex<[ConversationDBReadResult]>(Array(repeating: .transientFailure, count: pendingDBChecks.count))
                    let jobs = pendingDBChecks
                    let sourceEntries = activeSources
                    DispatchQueue.concurrentPerform(iterations: jobs.count) { idx in
                        let job = jobs[idx]
                        let res = sourceEntries[job.sourceIdx].telemetryReader?.readGenMetadata(for: job.conversationId)
                            ?? .missing(signature: "missing")
                        box.withLock { $0[idx] = res }
                    }
                    dbResults = box.withLock { $0 }
                } else {
                    dbResults = pendingDBChecks.map { job in
                        activeSources[job.sourceIdx].telemetryReader?.readGenMetadata(for: job.conversationId)
                            ?? .missing(signature: "missing")
                    }
                }

                for (idx, job) in pendingDBChecks.enumerated() {
                    guard var cursor = cursors[job.path] else { continue }
                    switch dbResults[idx] {
                    case .loaded(let rows, let sig, let derivedParentId):
                        cursor.dbSignature = sig
                        cursor.catalogGeneration = activeCatalogGen
                        cursor.dbFailureCount = 0
                        cursor.lastFailedDBSignature = nil
                        cursor.derivedParentId = derivedParentId
                        if !rows.isEmpty {
                            let enriched = ConversationTelemetryReader.enrichRecordsWithEvidence(
                                cursor.records,
                                with: rows,
                                pricing: activePricing,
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
                        cursor.catalogGeneration = activeCatalogGen
                        cursor.dbFailureCount = 0
                        cursor.lastFailedDBSignature = nil
                        cursor.derivedParentId = nil
                        if !cursor.evidenceByKey.isEmpty {
                            cursor.evidenceByKey = [:]
                            evidenceChanged = true
                        }
                        cursors[job.path] = cursor
                    case .transientFailure:
                        if cursor.lastFailedDBSignature == job.currentSig {
                            cursor.dbFailureCount += 1
                        } else {
                            cursor.lastFailedDBSignature = job.currentSig
                            cursor.dbFailureCount = 1
                        }
                        if cursor.dbFailureCount >= Self.maxConsecutiveDBFailures {
                            cursor.dbSignature = job.currentSig
                            cursor.catalogGeneration = activeCatalogGen
                        }
                        cursors[job.path] = cursor
                    }
                }
            }

            // Second generation guard immediately before persisting to ledger & attribution stores.
            if sourceRegistry.withLock({ $0.generation }) != activeGen {
                return nil
            }

            // Prune removed files from live cursor cache (persisted ledger retains their numeric history).
            for key in cursors.keys where !activePaths.contains(key) {
                if let removed = cursors.removeValue(forKey: key), !removed.evidenceByKey.isEmpty {
                    evidenceChanged = true
                }
            }

            // Deterministic per-conversation winner selection when multiple sources hold the same ID.
            var winnerByConversation: [String: (path: String, records: [TranscriptRecord], anyChanged: Bool, source: SourceEntry)] = [:]
            var winnerOrder: [String] = []
            for entry in activeEntries {
                guard let cursor = cursors[entry.path], !cursor.records.isEmpty else { continue }
                let cid = entry.conversationId
                let isChanged = changedPaths.contains(entry.path)
                if let existing = winnerByConversation[cid] {
                    let combinedChanged = existing.anyChanged || isChanged
                    if Self.shouldPreferRecords(cursor.records, over: existing.records) {
                        winnerByConversation[cid] = (path: entry.path, records: cursor.records, anyChanged: combinedChanged, source: entry.source)
                    } else if combinedChanged != existing.anyChanged {
                        winnerByConversation[cid] = (path: existing.path, records: existing.records, anyChanged: combinedChanged, source: existing.source)
                    }
                } else {
                    winnerByConversation[cid] = (path: entry.path, records: cursor.records, anyChanged: isChanged, source: entry.source)
                    winnerOrder.append(cid)
                }
            }

            var liveAttribution: [String: ConversationSourceAttribution] = [:]
            for cid in winnerOrder {
                guard let winner = winnerByConversation[cid] else { continue }
                conversationIds.insert(cid)
                liveAttribution[cid] = ConversationSourceAttribution(
                    sourceId: winner.source.sourceId,
                    kind: winner.source.sourceKind,
                    label: winner.source.displayLabel
                )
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
                s.lastActiveGeneration = activeGen
                if ledger != nil {
                    s.hasSeededLedger = true
                }
            }

            let mergedAttribution = attributionStore?.mergeAndPersist(
                updates: liveAttribution,
                now: now,
                forceFlush: forceInitialFlush
            ) ?? liveAttribution
            let resolvedAttribution = Self.resolveAttributionLabels(mergedAttribution, activeSources: activeSources)

            if let ledger {
                let merged = ledger.mergeAndPersist(
                    liveByConversation: changedByConversation,
                    now: now,
                    forceFlush: forceInitialFlush
                )
                let visible = Self.filterVisibleRecordsAndAttribution(
                    merged.records,
                    attributionByConversation: resolvedAttribution,
                    activeSources: activeSources
                )
                let calRecords = Self.filterCalibrationEligibleRecords(
                    visible.records,
                    attributionByConversation: visible.attribution,
                    activeSources: activeSources
                )
                return TranscriptRefreshOutcome(
                    records: visible.records,
                    conversationCount: visible.conversationCount,
                    sourceGeneration: activeGen,
                    sourcesByConversationId: visible.attribution,
                    calibrationEligibleRecords: calRecords
                )
            }

            let visible = Self.filterVisibleRecordsAndAttribution(
                allRecords,
                attributionByConversation: resolvedAttribution,
                activeSources: activeSources
            )
            let calRecords = Self.filterCalibrationEligibleRecords(
                visible.records,
                attributionByConversation: visible.attribution,
                activeSources: activeSources
            )
            return TranscriptRefreshOutcome(
                records: visible.records,
                conversationCount: visible.conversationCount,
                sourceGeneration: activeGen,
                sourcesByConversationId: visible.attribution,
                calibrationEligibleRecords: calRecords
            )
        }
    }

    private static func listChildNames(dirFD: Int32) -> [String] {
        let dupFD = Darwin.dup(dirFD)
        guard dupFD >= 0 else { return [] }
        guard let dir = Darwin.fdopendir(dupFD) else {
            _ = Darwin.close(dupFD)
            return []
        }
        defer { _ = Darwin.closedir(dir) }

        var names: [String] = []
        while let entry = Darwin.readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { cStr in
                    String(cString: cStr)
                }
            }
            if name == "." || name == ".." || name.isEmpty { continue }
            names.append(name)
        }
        return names
    }

    private static func resolveAttributionLabels(
        _ map: [String: ConversationSourceAttribution],
        activeSources: [SourceEntry]
    ) -> [String: ConversationSourceAttribution] {
        let activeById = Dictionary(
            activeSources.map { ($0.sourceId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var out: [String: ConversationSourceAttribution] = [:]
        out.reserveCapacity(map.count)
        for (cid, attr) in map {
            if let live = activeById[attr.sourceId] {
                out[cid] = ConversationSourceAttribution(
                    sourceId: attr.sourceId,
                    kind: live.sourceKind,
                    label: live.displayLabel ?? attr.label
                )
            } else {
                out[cid] = attr
            }
        }
        return out
    }

    private static func filterVisibleRecordsAndAttribution(
        _ records: [TranscriptRecord],
        attributionByConversation: [String: ConversationSourceAttribution],
        activeSources: [SourceEntry]
    ) -> (records: [TranscriptRecord], conversationCount: Int, attribution: [String: ConversationSourceAttribution]) {
        let enabledExternalIds = Set(
            activeSources
                .filter {
                    $0.sourceKind == .external
                        && PathSafety.isDirectoryPathSymlinkFreeAllowingMissing(atPath: $0.brainDirectory.path)
                }
                .map(\.sourceId)
        )
        var visibleRecords: [TranscriptRecord] = []
        visibleRecords.reserveCapacity(records.count)
        var visibleConvIds = Set<String>()

        for rec in records {
            if let attr = attributionByConversation[rec.conversationId],
               attr.kind == .external,
               !enabledExternalIds.contains(attr.sourceId) {
                continue
            }
            visibleRecords.append(rec)
            visibleConvIds.insert(rec.conversationId)
        }

        let visibleAttribution = attributionByConversation.filter { _, attr in
            attr.kind != .external || enabledExternalIds.contains(attr.sourceId)
        }
        return (visibleRecords, visibleConvIds.count, visibleAttribution)
    }

    private static func filterCalibrationEligibleRecords(
        _ records: [TranscriptRecord],
        attributionByConversation: [String: ConversationSourceAttribution],
        activeSources: [SourceEntry]
    ) -> [TranscriptRecord] {
        let calibrationAllowedIds = Set(activeSources.filter(\.includeInQuotaCalibration).map(\.sourceId))
        return records.filter { rec in
            guard let attr = attributionByConversation[rec.conversationId] else {
                // Pre-upgrade archived records (created before attribution tracking existed) belong to default accounts.
                return true
            }
            switch attr.kind {
            case .desktop, .cli:
                return true
            case .external:
                return calibrationAllowedIds.contains(attr.sourceId)
            }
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

    /// Returns derived parent cascade IDs decoded from `conversations/<id>.db` (`trajectory_type = 22` -> `parent_references`).
    public func derivedParentSnapshot() -> [String: String] {
        let cursors = state.withLock { $0.cursors }
        var byConv: [String: FileCursor] = [:]
        for cursor in cursors.values where !cursor.records.isEmpty {
            let cid = cursor.conversationId
            if let existing = byConv[cid] {
                if Self.shouldPreferRecords(cursor.records, over: existing.records) {
                    byConv[cid] = cursor
                }
            } else {
                byConv[cid] = cursor
            }
        }
        var out: [String: String] = [:]
        for (cid, cursor) in byConv {
            if let parentId = cursor.derivedParentId, !parentId.isEmpty {
                out[cid] = parentId
            }
        }
        return out
    }

    /// Returns non-persisted per-conversation switch signals (`USER_INPUT` / Plan Mode tool boundaries) keyed by turn identity.
    public func turnSwitchSignalsSnapshot() -> [String: [TurnEvidenceKey: TurnSwitchSignal]] {
        let cursors = state.withLock { $0.cursors }
        var byConv: [String: FileCursor] = [:]
        for cursor in cursors.values where !cursor.records.isEmpty {
            let cid = cursor.conversationId
            if let existing = byConv[cid] {
                if Self.shouldPreferRecords(cursor.records, over: existing.records) {
                    byConv[cid] = cursor
                }
            } else {
                byConv[cid] = cursor
            }
        }
        var out: [String: [TurnEvidenceKey: TurnSwitchSignal]] = [:]
        for (cid, cursor) in byConv {
            guard cursor.turnSignals.count == cursor.records.count else { continue }
            var map: [TurnEvidenceKey: TurnSwitchSignal] = [:]
            for (rec, sig) in zip(cursor.records, cursor.turnSignals) where !sig.isEmpty {
                map[TurnEvidenceKey(record: rec)] = sig
            }
            if !map.isEmpty {
                out[cid] = map
            }
        }
        return out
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
        lastKnownModel: inout String?,
        pendingSignals: inout TranscriptParser.PendingSwitchState
    ) -> (records: [TranscriptRecord], toolEvents: [ToolCallEvent], turnSignals: [TurnSwitchSignal], newOffset: UInt64) {
        guard fileSize > offset else { return ([], [], [], offset) }
        guard lseek(fd, off_t(offset), SEEK_SET) == off_t(offset) else {
            return ([], [], [], offset)
        }
        guard let data = VersionedJSONFileStore.readAll(fd: fd, expectedSize: off_t(fileSize - offset)),
              !data.isEmpty else {
            return ([], [], [], offset)
        }

        // Only advance offset up to the last complete newline so partial trailing writes are retried next refresh.
        let newline: UInt8 = 0x0A
        if let lastNewline = data.lastIndex(of: newline) {
            let completeLength = data.distance(from: data.startIndex, to: lastNewline) + 1
            let completeData = data.prefix(completeLength)
            let parsed = parser.parseDataWithSignals(completeData, conversationId: conversationId, lastKnownModel: &lastKnownModel, pendingSignals: &pendingSignals)
            return (parsed.records, parsed.toolEvents, parsed.turnSignals, offset + UInt64(completeLength))
        } else {
            // Single line without trailing newline: attempt parse, only advance if valid JSON record or signal state changed.
            var tentativePending = pendingSignals
            let parsed = parser.parseDataWithSignals(data, conversationId: conversationId, lastKnownModel: &lastKnownModel, pendingSignals: &tentativePending)
            if !parsed.records.isEmpty || !parsed.toolEvents.isEmpty || tentativePending != pendingSignals {
                pendingSignals = tentativePending
                return (parsed.records, parsed.toolEvents, parsed.turnSignals, offset + UInt64(data.count))
            }
            return ([], [], [], offset)
        }
    }
}
