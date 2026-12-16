import Darwin
import Foundation
import UsageCore

struct RunningProcessInfo: Identifiable, Sendable, Equatable {
    let id: Int32
    let memberPIDs: [Int32]
    let name: String
    let detail: String?
    let kind: String
    let tty: String?
    let isDetached: Bool
    let memoryBytes: Int64
    let isolatedDataRoot: String?
    let isolatedSourceLabel: String?
    let callerLabel: String?
    let conversationId: String?
    let isHeadlessRunner: Bool
    let startSec: UInt64
    let startUsec: UInt64

    init(
        id: Int32,
        memberPIDs: [Int32] = [],
        name: String,
        detail: String? = nil,
        kind: String,
        tty: String? = nil,
        isDetached: Bool = false,
        memoryBytes: Int64 = 0,
        isolatedDataRoot: String? = nil,
        isolatedSourceLabel: String? = nil,
        callerLabel: String? = nil,
        conversationId: String? = nil,
        isHeadlessRunner: Bool = false,
        startSec: UInt64 = 0,
        startUsec: UInt64 = 0
    ) {
        self.id = id
        self.memberPIDs = memberPIDs.isEmpty ? [id] : memberPIDs
        self.name = name
        self.detail = detail
        self.kind = kind
        self.tty = tty
        self.isDetached = isDetached
        self.memoryBytes = memoryBytes
        self.isolatedDataRoot = isolatedDataRoot
        self.isolatedSourceLabel = isolatedSourceLabel
        self.callerLabel = callerLabel
        self.conversationId = conversationId
        self.isHeadlessRunner = isHeadlessRunner
        self.startSec = startSec
        self.startUsec = startUsec
    }
}

enum ProcessMonitor {
    private enum ProcessKind: Equatable {
        case desktop(main: Bool)
        case cli(isolatedRoot: String?, isolatedLabel: String?, isHeadlessRunner: Bool)
    }

    private struct RawProcess {
        let pid: Int32
        let ppid: Int32
        let kind: ProcessKind
        let tty: String?
        let bytes: Int64
    }

    /// Groups Antigravity desktop app + helpers into 1 row (with summed memory),
    /// and lists each real user `agy` CLI session with its working directory, detached state, and memory,
    /// excluding our own monitor app, XPC services, and background `agy-silent-sync-` probes.
    static func detectRunningProcesses(excluding selfPid: Int32) -> [RunningProcessInfo] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid=,ppid=,rss=,tty=,ucomm="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let output = String(data: data, encoding: .utf8) else { return [] }

        struct PSRow {
            let pid: Int32
            let ppid: Int32
            let rssKB: Int64
            let tty: String?
            let ucomm: String
        }

        var rows: [PSRow] = []
        var rowByPID: [Int32: PSRow] = [:]
        var allChildren: [Int32: [Int32]] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard parts.count == 5,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]),
                  let rssKB = Int64(parts[2]) else { continue }
            let rawTTY = String(parts[3]).trimmingCharacters(in: .whitespaces)
            let tty: String? = (rawTTY == "??" || rawTTY == "-" || rawTTY.isEmpty) ? nil : rawTTY
            let ucomm = String(parts[4]).trimmingCharacters(in: .whitespaces)
            let row = PSRow(pid: pid, ppid: ppid, rssKB: rssKB, tty: tty, ucomm: ucomm)
            rows.append(row)
            rowByPID[pid] = row
            if ppid != pid {
                allChildren[ppid, default: []].append(pid)
            }
        }

        // Exclude our own monitor app AND its entire descendant subtree (e.g., --agy-sync-wrapper + ephemeral agy probe).
        var excludedPIDs: Set<Int32> = [selfPid]
        var queue: [Int32] = [selfPid]
        var qIdx = 0
        while qIdx < queue.count {
            let cur = queue[qIdx]
            qIdx += 1
            for child in allChildren[cur] ?? [] where !excludedPIDs.contains(child) {
                excludedPIDs.insert(child)
                queue.append(child)
            }
        }

        var raw: [RawProcess] = []
        for row in rows where !excludedPIDs.contains(row.pid) {
            guard let kind = classifyProcess(pid: row.pid, ucomm: row.ucomm) else { continue }
            raw.append(RawProcess(pid: row.pid, ppid: row.ppid, kind: kind, tty: row.tty, bytes: row.rssKB * 1024))
        }

        let rawByPID = Dictionary(uniqueKeysWithValues: raw.map { ($0.pid, $0) })
        var children: [Int32: [RawProcess]] = [:]
        var roots: [RawProcess] = []
        for item in raw {
            // Only nest processes within the same category (desktop under desktop, or same-root CLI under CLI)
            // so an `agy` CLI runner launched from Antigravity Desktop is never swallowed into the Desktop row.
            let sameCategoryParent: Bool = {
                guard item.ppid != item.pid, let parent = rawByPID[item.ppid] else { return false }
                switch (item.kind, parent.kind) {
                case (.desktop, .desktop):
                    return true
                case (.cli(let ir1, _, _), .cli(let ir2, _, _)):
                    return ir1 == ir2
                default:
                    return false
                }
            }()
            if sameCategoryParent {
                children[item.ppid, default: []].append(item)
            } else {
                roots.append(item)
            }
        }

        func subtree(_ root: RawProcess) -> [RawProcess] {
            var visited: Set<Int32> = []
            var collected: [RawProcess] = []
            var stack: [RawProcess] = [root]
            while let item = stack.popLast() {
                guard visited.insert(item.pid).inserted else { continue }
                collected.append(item)
                if let kids = children[item.pid] {
                    for kid in kids where !visited.contains(kid.pid) {
                        stack.append(kid)
                    }
                }
            }
            return collected
        }

        var results: [RunningProcessInfo] = []

        // 1) Antigravity Desktop: merge main app + all helpers/subprocesses into one row.
        let desktopRoots = roots.filter {
            if case .desktop = $0.kind { return true }
            return false
        }
        if let mainRoot = desktopRoots.first(where: { $0.kind == .desktop(main: true) })
            ?? desktopRoots.min(by: { $0.pid < $1.pid }) {
            let allDesktopMembers = desktopRoots.flatMap(subtree)
            var uniqueByPID: [Int32: RawProcess] = [:]
            for member in allDesktopMembers {
                uniqueByPID[member.pid] = member
            }
            let totalBytes = uniqueByPID.values.reduce(Int64(0)) { $0 + $1.bytes }
            results.append(RunningProcessInfo(
                id: mainRoot.pid,
                memberPIDs: uniqueByPID.keys.sorted(),
                name: "Antigravity",
                detail: nil,
                kind: "App",
                tty: nil,
                isDetached: false,
                memoryBytes: totalBytes
            ))
        }

        // 2) Real agy CLI sessions: one row per root session with working directory, caller label, headless flag, detached flag, isolated source & summed memory.
        for root in roots.sorted(by: { $0.pid < $1.pid }) {
            guard case .cli(let isolatedRoot, let isolatedLabel, let isHeadlessRunner) = root.kind else { continue }
            let members = subtree(root)
            let totalBytes = members.reduce(Int64(0)) { $0 + $1.bytes }
            let isDetached = (root.tty == nil && root.ppid == 1)
            let stamp = processStartStamp(root.pid)
            let callerLabel: String? = {
                if let isolatedLabel, !isolatedLabel.isEmpty {
                    return isolatedLabel
                }
                var chain: [CLIRunnerClassifier.AncestorProcess] = []
                var cursor = root.ppid
                var visited: Set<Int32> = [root.pid]
                for _ in 0..<8 {
                    guard cursor > 1, visited.insert(cursor).inserted, let anc = rowByPID[cursor] else { break }
                    let execPath = processExecutablePath(cursor)
                    let args = processArguments(cursor)
                    chain.append(CLIRunnerClassifier.AncestorProcess(
                        executablePath: execPath,
                        ucomm: anc.ucomm,
                        arguments: args
                    ))
                    cursor = anc.ppid
                }
                return CLIRunnerClassifier.callerLabelFromAncestorChain(chain)
            }()
            let memberPIDs = Array(Set(members.map(\.pid))).sorted()
            let verifiedConvId = detectUniqueOpenConversationId(pids: memberPIDs)
            results.append(RunningProcessInfo(
                id: root.pid,
                memberPIDs: memberPIDs,
                name: "agy CLI",
                detail: processWorkingDirectory(root.pid),
                kind: "CLI",
                tty: root.tty,
                isDetached: isDetached,
                memoryBytes: totalBytes,
                isolatedDataRoot: isolatedRoot,
                isolatedSourceLabel: isolatedLabel,
                callerLabel: callerLabel,
                conversationId: verifiedConvId,
                isHeadlessRunner: isHeadlessRunner,
                startSec: stamp?.sec ?? 0,
                startUsec: stamp?.usec ?? 0
            ))
        }

        return results
    }

    static func collectLiveSubtreePIDs(rootPID: Int32, seedMembers: [Int32]) -> [Int32] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid=,ppid="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return seedMembers }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let output = String(data: data, encoding: .utf8) else { return seedMembers }

        var childrenByPPID: [Int32: [Int32]] = [:]
        var allPIDs = Set<Int32>()
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.trimmingCharacters(in: .whitespaces).split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { continue }
            allPIDs.insert(pid)
            if ppid != pid {
                childrenByPPID[ppid, default: []].append(pid)
            }
        }

        // BFS from rootPID + any still-alive seed members (covers Desktop helpers reparented to PID 1).
        var visited = Set<Int32>()
        var queue: [Int32] = []
        for candidate in ([rootPID] + seedMembers) where allPIDs.contains(candidate) && !visited.contains(candidate) {
            visited.insert(candidate)
            queue.append(candidate)
        }
        var idx = 0
        while idx < queue.count {
            let cur = queue[idx]
            idx += 1
            for child in childrenByPPID[cur] ?? [] where !visited.contains(child) {
                visited.insert(child)
                queue.append(child)
            }
        }
        return Array(visited)
    }

    static func processStartStamp(_ pid: Int32) -> (sec: UInt64, usec: UInt64)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return (sec: info.pbi_start_tvsec, usec: info.pbi_start_tvusec)
    }

    static func isSameProcessAlive(pid: Int32, startSec: UInt64, startUsec: UInt64) -> Bool {
        guard let current = processStartStamp(pid) else { return false }
        return current.sec == startSec && current.usec == startUsec
    }

    static func agentDatabaseSignature(
        detector: RunningAgentDetector,
        additionalDatabaseURLs: [URL] = []
    ) -> String {
        var paths: [String] = []
        for dbURL in detector.desktopDatabaseURLs + [detector.cliDatabaseURL] + additionalDatabaseURLs {
            paths.append(dbURL.path)
            paths.append(dbURL.path + "-wal")
            paths.append(dbURL.path + "-journal")
        }
        return paths.map { fileSignature(atPath: $0) ?? "-" }.joined(separator: "|")
    }

    static func fileSignature(atPath path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return "\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
    }

    private static func classifyProcess(pid: Int32, ucomm: String) -> ProcessKind? {
        let lower = ucomm.lowercased()
        if lower.hasPrefix("antigravityusage") { return nil }
        guard let path = processExecutablePath(pid) else {
            if lower == "agy" {
                let args = processArguments(pid)
                if args.contains(where: { $0.contains("agy-silent-sync-") }) {
                    return nil
                }
                let parsed = ExternalSourceDiscovery.parseAgyArguments(args)
                return .cli(
                    isolatedRoot: parsed?.rootPath,
                    isolatedLabel: parsed?.label,
                    isHeadlessRunner: CLIRunnerClassifier.isHeadlessAgyArguments(args)
                )
            }
            return nil
        }
        let pathLower = path.lowercased()
        if pathLower.contains("antigravityusagemonitor") || pathLower.contains("antigravity usage monitor") {
            return nil
        }
        // Only match actual Antigravity.app bundle processes (excludes macOS XPC services like AutoFill / OpenPanel / QuickLook).
        if pathLower.contains("/antigravity.app/") {
            let isMain = pathLower.hasSuffix("/antigravity.app/contents/macos/antigravity")
            return .desktop(main: isMain)
        }
        let base = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        if base == "agy" {
            // Exclude our own ephemeral background quota probes.
            let args = processArguments(pid)
            if args.contains(where: { $0.contains("agy-silent-sync-") }) {
                return nil
            }
            let parsed = ExternalSourceDiscovery.parseAgyArguments(args)
            return .cli(
                isolatedRoot: parsed?.rootPath,
                isolatedLabel: parsed?.label,
                isHeadlessRunner: CLIRunnerClassifier.isHeadlessAgyArguments(args)
            )
        }
        return nil
    }

    private static func processExecutablePath(_ pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    static func processWorkingDirectoryFullPath(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    private static func processWorkingDirectory(_ pid: Int32) -> String? {
        guard let path = processWorkingDirectoryFullPath(pid) else { return nil }
        if path == FileManager.default.homeDirectoryForCurrentUser.path { return "~" }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private static func processArguments(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var args: [String] = []
        while args.count < argc, index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            args.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return args
    }

    /// Inspects open vnode FDs of an `agy` CLI process subtree via Darwin `proc_pidinfo(PROC_PIDLISTFDS)`
    /// to find a verified unique conversation UUID (`presence/<uuid>.lock` or `conversations/<uuid>.db`).
    /// Never reads file contents; returns `nil` if 0 or >1 unique conversation IDs are held open.
    private static func detectUniqueOpenConversationId(pids: [Int32]) -> String? {
        var foundIds = Set<String>()
        for pid in pids {
            let bufSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard bufSize > 0 else { continue }
            let stride = MemoryLayout<proc_fdinfo>.stride
            let count = min(2048, Int(bufSize) / stride + 16)
            guard count > 0 else { continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
            let actual = fds.withUnsafeMutableBytes { raw in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(raw.count))
            }
            guard actual > 0 else { continue }
            let actualCount = min(fds.count, Int(actual) / stride)
            for i in 0..<actualCount {
                guard fds[i].proc_fdtype == PROX_FDTYPE_VNODE else { continue }
                var vinfo = vnode_fdinfowithpath()
                let vSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                guard proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &vinfo, vSize) == vSize else { continue }
                let path = withUnsafeBytes(of: &vinfo.pvip.vip_path) { bytes in
                    String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                }
                if let cid = extractConversationUUIDFromOpenPath(path) {
                    foundIds.insert(cid.lowercased())
                    if foundIds.count > 1 { return nil }
                }
            }
        }
        return foundIds.count == 1 ? foundIds.first : nil
    }

    private static func extractConversationUUIDFromOpenPath(_ path: String) -> String? {
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        let parentDir = url.deletingLastPathComponent().lastPathComponent.lowercased()
        let fileName = url.lastPathComponent
        let candidate: String
        if parentDir == "presence", fileName.hasSuffix(".lock") {
            candidate = String(fileName.dropLast(5))
        } else if parentDir == "conversations", fileName.hasSuffix(".db") {
            candidate = String(fileName.dropLast(3))
        } else if parentDir == "conversations", fileName.hasSuffix(".db-wal") || fileName.hasSuffix(".db-shm") {
            candidate = String(fileName.dropLast(7))
        } else {
            return nil
        }
        let utf8 = Array(candidate.utf8)
        guard utf8.count == 36 else { return nil }
        for (i, b) in utf8.enumerated() {
            if i == 8 || i == 13 || i == 18 || i == 23 {
                guard b == 45 else { return nil }
            } else {
                let isHex = (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102)
                guard isHex else { return nil }
            }
        }
        return candidate
    }
}
