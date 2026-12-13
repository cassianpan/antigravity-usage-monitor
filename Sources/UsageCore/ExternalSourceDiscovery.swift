import Darwin
import Foundation

public struct DiscoveredExternalSource: Sendable, Equatable {
    public let rootPath: String
    public let label: String
    public let discoveredBy: String
    public let transcriptCount: Int
    public let hasConversationsDir: Bool
    public let hasSummaryDB: Bool

    public init(
        rootPath: String,
        label: String,
        discoveredBy: String,
        transcriptCount: Int = 0,
        hasConversationsDir: Bool = false,
        hasSummaryDB: Bool = false
    ) {
        self.rootPath = rootPath
        self.label = label
        self.discoveredBy = discoveredBy
        self.transcriptCount = max(0, transcriptCount)
        self.hasConversationsDir = hasConversationsDir
        self.hasSummaryDB = hasSummaryDB
    }
}

public enum DirectoryInspectionResult: Sendable, Equatable {
    case foundWithData(candidates: [DiscoveredExternalSource], hitLimit: Bool)
    case foundEmptyStructure(candidates: [DiscoveredExternalSource], hitLimit: Bool)
    case scanLimitReached(visitedCount: Int, maxDepth: Int)
    case notDataDirectory
    case symlinkRejected
}

/// Discovers and validates isolated `agy` CLI/ACP data directories from known harness paths,
/// running process arguments, and user-chosen directories (strictly symlink-safe, zero content reads).
public enum ExternalSourceDiscovery {
    public static let defaultMaxDepth = 4
    public static let defaultMaxVisitedDirectories = 300

    private static let skippedDirectoryNames: Set<String> = [
        ".git",
        "node_modules",
        ".Trash",
        "Caches",
        ".build",
        "DerivedData",
        "__pycache__",
        ".venv",
        "venv",
    ]

    /// Parses an `agy` process argv array (`[exec, ...]`) to resolve isolated `--gemini-dir` / `--app-data-dir`
    /// paths using the exact `agy acp` binary rules:
    /// - `--gemini-dir` / `--gemini_dir`: absolute path or relative to `homeDirectory` (default `.gemini`)
    /// - `--app-data-dir` / `--app_data_dir`: joined under `geminiDir` (default `antigravity-cli`)
    /// - Supports `--flag=value` and `--flag value`; last occurrence wins; stops parsing after `--`.
    /// - Returns `nil` for default directories, `agy-silent-sync-` probes, or malformed empty flag values.
    public static func parseAgyArguments(
        _ args: [String],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        excludedDefaultRoots: [String] = ExternalSourceStore.defaultExcludedRootURLs.compactMap {
            PathSafety.canonicalSystemPrefixPath($0.path) ?? $0.standardizedFileURL.path
        }
    ) -> DiscoveredExternalSource? {
        guard !args.isEmpty else { return nil }
        if args.contains(where: { $0.contains("agy-silent-sync-") }) {
            return nil
        }

        let cleanHome = homeDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanHome.hasPrefix("/") else { return nil }

        var geminiDirRaw: String? = nil
        var appDataDirRaw: String? = nil
        var sawGeminiFlag = false
        var sawAppDataFlag = false
        var hasInvalidEmptyFlag = false

        var idx = 1 // skip argv[0]
        while idx < args.count {
            let arg = args[idx]
            if arg == "--" {
                break
            }

            if let value = extractInlineValue(arg, names: ["--gemini-dir", "--gemini_dir"]) {
                sawGeminiFlag = true
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    hasInvalidEmptyFlag = true
                } else {
                    geminiDirRaw = trimmed
                }
                idx += 1
                continue
            }
            if arg == "--gemini-dir" || arg == "--gemini_dir" {
                sawGeminiFlag = true
                if idx + 1 < args.count {
                    let next = args[idx + 1]
                    let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                    if next == "--" || trimmed.isEmpty {
                        hasInvalidEmptyFlag = true
                        idx += 1
                    } else {
                        geminiDirRaw = trimmed
                        idx += 2
                    }
                } else {
                    hasInvalidEmptyFlag = true
                    idx += 1
                }
                continue
            }

            if let value = extractInlineValue(arg, names: ["--app-data-dir", "--app_data_dir"]) {
                sawAppDataFlag = true
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    hasInvalidEmptyFlag = true
                } else {
                    appDataDirRaw = trimmed
                }
                idx += 1
                continue
            }
            if arg == "--app-data-dir" || arg == "--app_data_dir" {
                sawAppDataFlag = true
                if idx + 1 < args.count {
                    let next = args[idx + 1]
                    let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                    if next == "--" || trimmed.isEmpty {
                        hasInvalidEmptyFlag = true
                        idx += 1
                    } else {
                        appDataDirRaw = trimmed
                        idx += 2
                    }
                } else {
                    hasInvalidEmptyFlag = true
                    idx += 1
                }
                continue
            }

            idx += 1
        }

        if hasInvalidEmptyFlag || (!sawGeminiFlag && !sawAppDataFlag) {
            return nil
        }

        let effectiveGeminiRaw = geminiDirRaw ?? ".gemini"
        let resolvedGeminiURL: URL
        if effectiveGeminiRaw.hasPrefix("/") {
            resolvedGeminiURL = URL(fileURLWithPath: effectiveGeminiRaw, isDirectory: true)
        } else {
            resolvedGeminiURL = URL(fileURLWithPath: cleanHome, isDirectory: true)
                .appendingPathComponent(effectiveGeminiRaw, isDirectory: true)
        }

        let effectiveAppDataRaw = appDataDirRaw ?? "antigravity-cli"
        let relativeAppData = effectiveAppDataRaw.hasPrefix("/")
            ? String(effectiveAppDataRaw.drop(while: { $0 == "/" }))
            : effectiveAppDataRaw
        let combinedURL = relativeAppData.isEmpty
            ? resolvedGeminiURL
            : resolvedGeminiURL.appendingPathComponent(relativeAppData, isDirectory: true)

        let standardizedPath = combinedURL.standardizedFileURL.path
        let canonical = PathSafety.canonicalSystemPrefixPath(standardizedPath) ?? standardizedPath

        var excludedSet = Set<String>()
        for root in excludedDefaultRoots {
            excludedSet.insert(root)
            if let canonRoot = PathSafety.canonicalSystemPrefixPath(root) {
                excludedSet.insert(canonRoot)
            }
        }
        if excludedSet.contains(canonical) || excludedSet.contains(standardizedPath) {
            return nil
        }

        let (label, discoveredBy) = inferLabelAndDiscoverer(forRootPath: canonical)
        return DiscoveredExternalSource(
            rootPath: canonical,
            label: label,
            discoveredBy: discoveredBy
        )
    }

    /// Probes known third-party tool storage directories (e.g. T3 Code) using symlink-free directory handles.
    public static func discoverKnownSources(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        excludedDefaultPaths: [String] = ExternalSourceStore.defaultExcludedRootURLs.compactMap {
            PathSafety.canonicalSystemPrefixPath($0.path) ?? $0.standardizedFileURL.path
        }
    ) -> [DiscoveredExternalSource] {
        var found: [DiscoveredExternalSource] = []
        var seenRoots = Set<String>(excludedDefaultPaths.compactMap { PathSafety.canonicalSystemPrefixPath($0) ?? $0 })

        let t3Base = URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent(".t3/userdata/providers/antigravity", isDirectory: true)
            .path

        if case .opened(let t3FD) = PathSafety.openDirectoryNoFollow(atPath: t3Base) {
            defer { _ = Darwin.close(t3FD) }
            let canonicalBase = PathSafety.canonicalSystemPrefixPath(t3Base) ?? t3Base
            for hashName in listChildNames(dirFD: t3FD).sorted() {
                guard !hashName.hasPrefix("."),
                      let hashFD = PathSafety.openChildDirectoryNoFollow(parentFD: t3FD, name: hashName) else {
                    continue
                }
                defer { _ = Darwin.close(hashFD) }
                let hashPath = (canonicalBase as NSString).appendingPathComponent(hashName)

                if let acpFD = PathSafety.openChildDirectoryNoFollow(parentFD: hashFD, name: "antigravity-acp") {
                    defer { _ = Darwin.close(acpFD) }
                    let acpPath = (hashPath as NSString).appendingPathComponent("antigravity-acp")
                    if !seenRoots.contains(acpPath),
                       let evaluated = evaluateDataRoot(dirFD: acpFD, rootPath: acpPath, overrideLabel: "T3 Code", overrideDiscoverer: "t3code") {
                        seenRoots.insert(acpPath)
                        found.append(evaluated)
                    }
                }
            }
        }

        return found
    }

    /// Inspects a user-picked directory and walks up to `maxDepth` (default 4) / `maxVisitedDirectories` (default 300)
    /// without following symlinks, returning a 4-state diagnostic result.
    public static func inspectDirectory(
        atPath rawPath: String,
        maxDepth: Int = defaultMaxDepth,
        maxVisitedDirectories: Int = defaultMaxVisitedDirectories
    ) -> DirectoryInspectionResult {
        guard let canonical = PathSafety.canonicalSystemPrefixPath(rawPath) else {
            return .notDataDirectory
        }

        let rootFD: Int32
        switch PathSafety.openDirectoryNoFollow(atPath: canonical) {
        case .opened(let fd):
            rootFD = fd
        case .missing:
            return .notDataDirectory
        case .unsafeOrInvalid:
            return .symlinkRejected
        }
        defer { _ = Darwin.close(rootFD) }

        // If user selected `.../brain` directly, lift to its parent Antigravity root when valid.
        let lastComponent = URL(fileURLWithPath: canonical).lastPathComponent
        if lastComponent == "brain" {
            let parentPath = URL(fileURLWithPath: canonical).deletingLastPathComponent().path
            if case .opened(let parentFD) = PathSafety.openDirectoryNoFollow(atPath: parentPath) {
                defer { _ = Darwin.close(parentFD) }
                if let candidate = evaluateDataRoot(dirFD: parentFD, rootPath: parentPath) {
                    return candidate.transcriptCount > 0
                        ? .foundWithData(candidates: [candidate], hitLimit: false)
                        : .foundEmptyStructure(candidates: [candidate], hitLimit: false)
                }
            }
        }

        // Direct match at depth 0.
        if let direct = evaluateDataRoot(dirFD: rootFD, rootPath: canonical) {
            return direct.transcriptCount > 0
                ? .foundWithData(candidates: [direct], hitLimit: false)
                : .foundEmptyStructure(candidates: [direct], hitLimit: false)
        }

        // Bounded BFS downward using verified directory descriptors only.
        struct QueueNode {
            let fd: Int32
            let path: String
            let depth: Int
        }

        var queue: [QueueNode] = []
        var qIdx = 0
        var visited = 0
        var hitLimit = false
        var candidates: [DiscoveredExternalSource] = []

        // Seed children of rootFD at depth 1 (keep rootFD managed by outer defer).
        let topNames = listChildNames(dirFD: rootFD).sorted()
        for name in topNames {
            if skippedDirectoryNames.contains(name) { continue }
            if maxDepth < 1 {
                hitLimit = true
                break
            }
            guard let childFD = PathSafety.openChildDirectoryNoFollow(parentFD: rootFD, name: name) else {
                continue
            }
            let childPath = (canonical == "/" ? "" : canonical) + "/" + name
            queue.append(QueueNode(fd: childFD, path: childPath, depth: 1))
        }

        defer {
            for i in qIdx..<queue.count {
                _ = Darwin.close(queue[i].fd)
            }
        }

        while qIdx < queue.count {
            if visited >= maxVisitedDirectories {
                hitLimit = true
                break
            }
            let node = queue[qIdx]
            qIdx += 1
            visited += 1

            if let candidate = evaluateDataRoot(dirFD: node.fd, rootPath: node.path) {
                candidates.append(candidate)
                _ = Darwin.close(node.fd)
                continue
            }

            let childNames = listChildNames(dirFD: node.fd).sorted()
            if node.depth >= maxDepth {
                if childNames.contains(where: { !skippedDirectoryNames.contains($0) }) {
                    hitLimit = true
                }
                _ = Darwin.close(node.fd)
                continue
            }

            for name in childNames {
                if skippedDirectoryNames.contains(name) { continue }
                if visited + (queue.count - qIdx) >= maxVisitedDirectories {
                    hitLimit = true
                    break
                }
                guard let childFD = PathSafety.openChildDirectoryNoFollow(parentFD: node.fd, name: name) else {
                    continue
                }
                let childPath = node.path + "/" + name
                queue.append(QueueNode(fd: childFD, path: childPath, depth: node.depth + 1))
            }
            _ = Darwin.close(node.fd)
        }

        if candidates.isEmpty {
            return hitLimit ? .scanLimitReached(visitedCount: visited, maxDepth: maxDepth) : .notDataDirectory
        }

        let sorted = candidates.sorted { lhs, rhs in
            if lhs.transcriptCount != rhs.transcriptCount {
                return lhs.transcriptCount > rhs.transcriptCount
            }
            return lhs.rootPath < rhs.rootPath
        }
        if sorted.contains(where: { $0.transcriptCount > 0 }) {
            return .foundWithData(candidates: sorted, hitLimit: hitLimit)
        }
        return .foundEmptyStructure(candidates: sorted, hitLimit: hitLimit)
    }

    // MARK: - Private Helpers

    private static func evaluateDataRoot(
        dirFD: Int32,
        rootPath: String,
        overrideLabel: String? = nil,
        overrideDiscoverer: String? = nil
    ) -> DiscoveredExternalSource? {
        guard let brainFD = PathSafety.openChildDirectoryNoFollow(parentFD: dirFD, name: "brain") else {
            return nil
        }
        defer { _ = Darwin.close(brainFD) }

        let hasConversationsDir: Bool
        if let convFD = PathSafety.openChildDirectoryNoFollow(parentFD: dirFD, name: "conversations") {
            hasConversationsDir = true
            _ = Darwin.close(convFD)
        } else {
            hasConversationsDir = false
        }

        let hasSummaryDB: Bool
        if let (dbFD, _) = PathSafety.openChildRegularFileNoFollow(parentFD: dirFD, name: "conversation_summaries.db") {
            hasSummaryDB = true
            _ = Darwin.close(dbFD)
        } else {
            hasSummaryDB = false
        }

        let transcriptCount = countValidTranscripts(brainFD: brainFD)
        guard transcriptCount > 0 || hasConversationsDir || hasSummaryDB else {
            return nil
        }

        let (inferredLabel, inferredDiscoverer) = inferLabelAndDiscoverer(forRootPath: rootPath)
        return DiscoveredExternalSource(
            rootPath: rootPath,
            label: overrideLabel ?? inferredLabel,
            discoveredBy: overrideDiscoverer ?? inferredDiscoverer,
            transcriptCount: transcriptCount,
            hasConversationsDir: hasConversationsDir,
            hasSummaryDB: hasSummaryDB
        )
    }

    private static func countValidTranscripts(brainFD: Int32) -> Int {
        var count = 0
        for convName in listChildNames(dirFD: brainFD) where !convName.hasPrefix(".") {
            guard let convFD = PathSafety.openChildDirectoryNoFollow(parentFD: brainFD, name: convName) else {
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
            if let (fileFD, _) = PathSafety.openChildRegularFileNoFollow(parentFD: logsFD, name: "transcript.jsonl") {
                _ = Darwin.close(fileFD)
                count += 1
            }
        }
        return count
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

    private static func extractInlineValue(_ arg: String, names: [String]) -> String? {
        for name in names {
            let prefix = name + "="
            if arg.hasPrefix(prefix) {
                return String(arg.dropFirst(prefix.count))
            }
        }
        return nil
    }

    public static func inferLabelAndDiscoverer(forRootPath rootPath: String) -> (label: String, discoveredBy: String) {
        let lower = rootPath.lowercased()
        if lower.contains("/.t3/") || lower.contains("/t3code/") {
            return ("T3 Code", "t3code")
        }
        if lower.contains("/.paseo/") {
            return ("Paseo", "paseo")
        }
        let url = URL(fileURLWithPath: rootPath)
        let leaf = url.lastPathComponent
        let genericLeaves: Set<String> = ["antigravity-acp", "antigravity-cli", "antigravity", "data", ".gemini"]
        if !leaf.isEmpty && !genericLeaves.contains(leaf.lowercased()) {
            return (ExternalSourceStore.sanitizeLabel(leaf, fallbackPath: rootPath), "agy-process")
        }
        let parent = url.deletingLastPathComponent().lastPathComponent
        if !parent.isEmpty && parent != "/" && !genericLeaves.contains(parent.lowercased()) {
            return (ExternalSourceStore.sanitizeLabel(parent, fallbackPath: rootPath), "agy-process")
        }
        return ("agy ACP", "agy-process")
    }
}
