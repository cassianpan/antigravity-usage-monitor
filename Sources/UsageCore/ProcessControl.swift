import Darwin
import Foundation
import os

// MARK: - PosixSpawn Wrapper (Swift 6 safe, zero Darwin.fork)

public enum PosixSpawnError: Error, LocalizedError, Sendable {
    case spawnFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .spawnFailed(let code):
            let message = String(cString: strerror(code))
            return "posix_spawn 失败 (\(code)): \(message)"
        }
    }
}

public enum PosixSpawn {
    public struct Options: Sendable {
        public var executable: String
        public var arguments: [String]
        public var environment: [String: String]
        public var dup2Map: [(sourceFD: Int32, targetFD: Int32)]
        public var inheritFDs: [Int32]
        public var setProcessGroup: Bool
        public var startSuspended: Bool
        public var closeOnExecDefault: Bool
        public var resetSignalDispositions: Bool

        public init(
            executable: String,
            arguments: [String] = [],
            environment: [String: String] = ProcessInfo.processInfo.environment,
            dup2Map: [(sourceFD: Int32, targetFD: Int32)] = [],
            inheritFDs: [Int32] = [],
            setProcessGroup: Bool = true,
            startSuspended: Bool = false,
            closeOnExecDefault: Bool = true,
            resetSignalDispositions: Bool = false
        ) {
            self.executable = executable
            self.arguments = arguments
            self.environment = environment
            self.dup2Map = dup2Map
            self.inheritFDs = inheritFDs
            self.setProcessGroup = setProcessGroup
            self.startSuspended = startSuspended
            self.closeOnExecDefault = closeOnExecDefault
            self.resetSignalDispositions = resetSignalDispositions
        }
    }

    public static func spawn(_ options: Options) throws -> pid_t {
        var fileActions: posix_spawn_file_actions_t?
        let initActionsRC = posix_spawn_file_actions_init(&fileActions)
        guard initActionsRC == 0 else {
            throw PosixSpawnError.spawnFailed(initActionsRC)
        }
        defer { _ = posix_spawn_file_actions_destroy(&fileActions) }

        var tempFDs: [Int32] = []
        defer {
            for fd in tempFDs {
                _ = close(fd)
            }
        }

        for fd in options.inheritFDs {
            let rc = posix_spawn_file_actions_addinherit_np(&fileActions, fd)
            guard rc == 0 else {
                throw PosixSpawnError.spawnFailed(rc)
            }
        }

        let maxUsedFD = (options.dup2Map.flatMap { [$0.sourceFD, $0.targetFD] } + options.inheritFDs).max() ?? 9
        let safeMinFD = max(Int32(10), maxUsedFD + 1)
        var clobbered = Set<Int32>()
        var relocated: [Int32: Int32] = [:]

        for mapping in options.dup2Map {
            let effectiveSource: Int32
            if clobbered.contains(mapping.sourceFD) {
                if let existingTemp = relocated[mapping.sourceFD] {
                    effectiveSource = existingTemp
                } else {
                    let duped = fcntl(mapping.sourceFD, F_DUPFD_CLOEXEC, safeMinFD)
                    guard duped >= 0 else {
                        throw PosixSpawnError.spawnFailed(errno)
                    }
                    tempFDs.append(duped)
                    relocated[mapping.sourceFD] = duped
                    effectiveSource = duped
                }
            } else {
                effectiveSource = mapping.sourceFD
            }

            let rc: Int32
            if effectiveSource == mapping.targetFD {
                rc = posix_spawn_file_actions_addinherit_np(&fileActions, effectiveSource)
            } else {
                rc = posix_spawn_file_actions_adddup2(&fileActions, effectiveSource, mapping.targetFD)
                clobbered.insert(mapping.targetFD)
            }
            guard rc == 0 else {
                throw PosixSpawnError.spawnFailed(rc)
            }
        }

        var attrs: posix_spawnattr_t?
        let initAttrsRC = posix_spawnattr_init(&attrs)
        guard initAttrsRC == 0 else {
            throw PosixSpawnError.spawnFailed(initAttrsRC)
        }
        defer { _ = posix_spawnattr_destroy(&attrs) }

        var flags: Int32 = 0
        if options.setProcessGroup {
            flags |= POSIX_SPAWN_SETPGROUP
            let rc = posix_spawnattr_setpgroup(&attrs, 0)
            guard rc == 0 else {
                throw PosixSpawnError.spawnFailed(rc)
            }
        }
        if options.startSuspended {
            flags |= POSIX_SPAWN_START_SUSPENDED
        }
        if options.closeOnExecDefault {
            flags |= POSIX_SPAWN_CLOEXEC_DEFAULT
        }
        if options.resetSignalDispositions {
            var defaultSigs = sigset_t()
            sigemptyset(&defaultSigs)
            sigaddset(&defaultSigs, SIGINT)
            sigaddset(&defaultSigs, SIGTERM)
            sigaddset(&defaultSigs, SIGHUP)
            sigaddset(&defaultSigs, SIGPIPE)
            flags |= POSIX_SPAWN_SETSIGDEF
            let rc = posix_spawnattr_setsigdefault(&attrs, &defaultSigs)
            guard rc == 0 else {
                throw PosixSpawnError.spawnFailed(rc)
            }
        }
        let setFlagsRC = posix_spawnattr_setflags(&attrs, Int16(flags))
        guard setFlagsRC == 0 else {
            throw PosixSpawnError.spawnFailed(setFlagsRC)
        }

        let argvStrings = [options.executable] + options.arguments
        let envStrings = options.environment.map { "\($0.key)=\($0.value)" }

        var cArgv = argvStrings.map { strdup($0) }
        cArgv.append(nil)
        defer {
            for ptr in cArgv where ptr != nil {
                free(ptr)
            }
        }

        var cEnv = envStrings.map { strdup($0) }
        cEnv.append(nil)
        defer {
            for ptr in cEnv where ptr != nil {
                free(ptr)
            }
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, options.executable, &fileActions, &attrs, &cArgv, &cEnv)
        guard rc == 0 else {
            throw PosixSpawnError.spawnFailed(rc)
        }
        return pid
    }
}

// MARK: - Synchronous Active Sync Process Registry (for applicationWillTerminate / signals)

public final class ActiveSyncProcessRegistry: Sendable {
    public static let shared = ActiveSyncProcessRegistry()

    private struct Entry: Sendable {
        var wrapperPID: Int32
        var agyPGID: Int32?
        var watchdogWriteFD: Int32?
    }

    private let state = OSAllocatedUnfairLock(initialState: [Int32: Entry]())

    private init() {}

    public func register(wrapperPID: Int32, agyPGID: Int32? = nil, watchdogWriteFD: Int32? = nil) {
        let displacedFD: Int32? = state.withLock { map in
            let oldFD = map[wrapperPID]?.watchdogWriteFD
            map[wrapperPID] = Entry(
                wrapperPID: wrapperPID,
                agyPGID: agyPGID,
                watchdogWriteFD: watchdogWriteFD
            )
            if let oldFD, oldFD >= 0, oldFD != watchdogWriteFD {
                return oldFD
            }
            return nil
        }
        if let displacedFD {
            _ = close(displacedFD)
        }
    }

    public func updateAgyPGID(wrapperPID: Int32, agyPGID: Int32) {
        state.withLock { map in
            if var entry = map[wrapperPID] {
                entry.agyPGID = agyPGID
                map[wrapperPID] = entry
            }
        }
    }

    /// Atomically claims exclusive ownership of the watchdog write FD for `wrapperPID`,
    /// clearing it from the registry so concurrent teardown paths can never double-close it.
    public func takeWatchdogFD(for wrapperPID: Int32) -> Int32? {
        state.withLock { map in
            guard var entry = map[wrapperPID], let fd = entry.watchdogWriteFD, fd >= 0 else {
                return nil
            }
            entry.watchdogWriteFD = nil
            map[wrapperPID] = entry
            return fd
        }
    }

    public func unregister(wrapperPID: Int32) {
        let unclaimedFD: Int32? = state.withLock { map in
            let removed = map.removeValue(forKey: wrapperPID)
            if let fd = removed?.watchdogWriteFD, fd >= 0 {
                return fd
            }
            return nil
        }
        if let unclaimedFD {
            _ = close(unclaimedFD)
        }
    }

    /// Synchronously kills all registered sync subprocess groups and wrappers.
    /// Safe to invoke from `applicationWillTerminate` without awaiting actors.
    public func terminateAllImmediately() {
        let entries = state.withLock { map -> [Entry] in
            let all = Array(map.values)
            map.removeAll()
            return all
        }

        for entry in entries {
            if let fd = entry.watchdogWriteFD, fd >= 0 {
                _ = close(fd)
            }
            if let pgid = entry.agyPGID, pgid > 0 {
                _ = kill(-pgid, SIGKILL)
            }
            if entry.wrapperPID > 0 {
                _ = kill(entry.wrapperPID, SIGKILL)
            }
        }
    }
}

// MARK: - Shared Probe Helpers

public enum CLIProbeSupport {
    public static func defaultEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraPaths = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existingPath = env["PATH"], !existingPath.isEmpty {
            env["PATH"] = "\(extraPaths):\(existingPath)"
        } else {
            env["PATH"] = extraPaths
        }
        env["TERM"] = env["TERM"] ?? "xterm-256color"
        env["HOME"] = home
        return env
    }

    public static func writeProbeScript(outputURL: URL, into directory: URL) throws -> URL {
        let scriptURL = directory.appendingPathComponent("probe.sh")
        let escapedOut = "'" + outputURL.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        let scriptContent = """
        #!/bin/sh
        umask 077
        OUT=\(escapedOut)
        TMP=$(/usr/bin/mktemp "${OUT}.tmp.XXXXXX" 2>/dev/null) || TMP=""
        if [ -n "$TMP" ] && cat > "$TMP" 2>/dev/null; then
            mv -f "$TMP" "$OUT" 2>/dev/null || rm -f "$TMP" 2>/dev/null || true
        elif [ -n "$TMP" ]; then
            rm -f "$TMP" 2>/dev/null || true
        fi
        exit 0
        """
        try scriptContent.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    /// Reads the user's existing `settings.json` (if present and valid) and writes a merged
    /// temporary `settings.json` overriding only `statusLine`, without mutating disk `settings.json`.
    public static func writeMergedSettings(
        probeScriptURL: URL,
        into directory: URL,
        userSettingsURL: URL = StatusLineBridgeInstaller.defaultCLIConfigDirectory
            .appendingPathComponent("settings.json")
    ) throws -> URL {
        var merged: [String: Any] = [:]
        if let data = try? Data(contentsOf: userSettingsURL),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            merged = existing
        }
        merged["statusLine"] = [
            "type": "command",
            "command": probeScriptURL.path,
            "enabled": true,
        ]
        let outURL = directory.appendingPathComponent("settings.json")
        let data = try JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys])
        try data.write(to: outURL, options: .atomic)
        return outURL
    }

    /// Atomically persists a captured snapshot to `snapshotURL`, preserving previous `planTier`/`email` if omitted.
    @discardableResult
    public static func persistSnapshot(
        _ captured: StatusLineSnapshot,
        to snapshotURL: URL,
        evaluator: QuotaEvaluator = QuotaEvaluator()
    ) throws -> StatusLineSnapshot {
        let previous = evaluator.loadSnapshot(from: snapshotURL)
        let merged = StatusLineSnapshot(
            conversationId: captured.conversationId ?? previous?.conversationId,
            conversationTitle: captured.conversationTitle ?? previous?.conversationTitle,
            model: captured.model ?? previous?.model,
            version: captured.version ?? previous?.version,
            contextWindow: captured.contextWindow ?? previous?.contextWindow,
            quota: captured.quota,
            agentState: captured.agentState,
            planTier: (captured.planTier?.isEmpty == false) ? captured.planTier : previous?.planTier,
            email: (captured.email?.isEmpty == false) ? captured.email : previous?.email,
            cost: captured.cost ?? previous?.cost,
            capturedAt: Date()
        )
        let fm = FileManager.default
        let parentDir = snapshotURL.deletingLastPathComponent()
        try fm.createDirectory(
            at: parentDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var st = stat()
        if lstat(snapshotURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw POSIXError(.ELOOP)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(merged)
        try data.write(to: snapshotURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshotURL.path)
        return merged
    }
}

// MARK: - B-Class: Headless kqueue Pipe-EOF Wrapper (--agy-sync-wrapper)

public enum AgySyncWrapper {
    public static let flag = "--agy-sync-wrapper"

    public static func run(arguments: [String]) -> Int32 {
        var agyPath: String?
        var settingsPath: String?
        var logFilePath: String?
        var cwdPath: String?
        var timeoutSeconds: Double = 12.0
        var watchdogFD: Int32 = 3
        var pidFD: Int32 = 4

        var i = 0
        while i < arguments.count {
            let arg = arguments[i]
            let next = (i + 1 < arguments.count) ? arguments[i + 1] : nil
            switch arg {
            case "--agy":
                agyPath = next; i += 2
            case "--settings":
                settingsPath = next; i += 2
            case "--log-file":
                logFilePath = next; i += 2
            case "--cwd":
                cwdPath = next; i += 2
            case "--timeout":
                if let next, let val = Double(next) { timeoutSeconds = val }
                i += 2
            case "--watchdog-fd":
                if let next, let val = Int32(next) { watchdogFD = val }
                i += 2
            case "--pid-fd":
                if let next, let val = Int32(next) { pidFD = val }
                i += 2
            default:
                i += 1
            }
        }

        guard let agyPath, let settingsPath else {
            return 2
        }

        if let cwdPath, !cwdPath.isEmpty {
            _ = chdir(cwdPath)
        }

        // Ignore signals so kqueue EVFILT_SIGNAL delivers them synchronously for clean child teardown.
        signal(SIGTERM, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)

        let childPID: pid_t
        do {
            var env = CLIProbeSupport.defaultEnvironment()
            env["TERM"] = "xterm-256color"
            var agyArgs = ["--settings", settingsPath]
            if let logFilePath, !logFilePath.isEmpty {
                agyArgs.append(contentsOf: ["--log-file", logFilePath])
            }
            childPID = try PosixSpawn.spawn(
                PosixSpawn.Options(
                    executable: agyPath,
                    arguments: agyArgs,
                    environment: env,
                    inheritFDs: [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO],
                    setProcessGroup: true,
                    startSuspended: false,
                    closeOnExecDefault: true,
                    resetSignalDispositions: true
                )
            )
        } catch {
            _ = close(pidFD)
            _ = close(watchdogFD)
            return 3
        }

        // Report child PGID (= childPID) back to parent and immediately close pidFD.
        let pidLine = "\(childPID)\n"
        pidLine.withCString { cstr in
            _ = write(pidFD, cstr, strlen(cstr))
        }
        _ = close(pidFD)

        // Set watchdogFD non-blocking for reading graceful marker bytes.
        let wdFlags = fcntl(watchdogFD, F_GETFL)
        if wdFlags >= 0 {
            _ = fcntl(watchdogFD, F_SETFL, wdFlags | O_NONBLOCK)
        }

        let kq = kqueue()
        if kq < 0 {
            _ = kill(-childPID, SIGKILL)
            var st: Int32 = 0
            _ = waitpid(childPID, &st, 0)
            _ = close(watchdogFD)
            return 4
        }
        defer {
            _ = close(kq)
            _ = close(watchdogFD)
        }

        let hardTimeoutMs = max(2000, Int((timeoutSeconds + 4.0) * 1000.0))
        var changes: [kevent] = [
            kevent(
                ident: UInt(watchdogFD),
                filter: Int16(EVFILT_READ),
                flags: UInt16(EV_ADD | EV_ENABLE | EV_RECEIPT),
                fflags: 0,
                data: 0,
                udata: nil
            ),
            kevent(
                ident: UInt(childPID),
                filter: Int16(EVFILT_PROC),
                flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT | EV_RECEIPT),
                fflags: UInt32(NOTE_EXIT),
                data: 0,
                udata: nil
            ),
            kevent(
                ident: UInt(SIGTERM),
                filter: Int16(EVFILT_SIGNAL),
                flags: UInt16(EV_ADD | EV_ENABLE | EV_RECEIPT),
                fflags: 0,
                data: 0,
                udata: nil
            ),
            kevent(
                ident: UInt(SIGHUP),
                filter: Int16(EVFILT_SIGNAL),
                flags: UInt16(EV_ADD | EV_ENABLE | EV_RECEIPT),
                fflags: 0,
                data: 0,
                udata: nil
            ),
            kevent(
                ident: UInt(SIGINT),
                filter: Int16(EVFILT_SIGNAL),
                flags: UInt16(EV_ADD | EV_ENABLE | EV_RECEIPT),
                fflags: 0,
                data: 0,
                udata: nil
            ),
            kevent(
                ident: 1,
                filter: Int16(EVFILT_TIMER),
                flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT | EV_RECEIPT),
                fflags: 0,
                data: hardTimeoutMs,
                udata: nil
            ),
        ]

        func reapChild(graceful: Bool) {
            var st: Int32 = 0
            let initialWait = waitpid(childPID, &st, WNOHANG)
            if initialWait == childPID || (initialWait < 0 && errno == ECHILD) {
                _ = kill(-childPID, SIGKILL)
                return
            }
            if graceful {
                _ = kill(childPID, SIGTERM)
                let deadline = Date().addingTimeInterval(0.10)
                while Date() < deadline {
                    let waited = waitpid(childPID, &st, WNOHANG)
                    if waited == childPID || (waited < 0 && errno == ECHILD) {
                        _ = kill(-childPID, SIGKILL)
                        return
                    }
                    usleep(15_000)
                }
            }
            _ = kill(-childPID, SIGKILL)
            _ = waitpid(childPID, &st, 0)
        }

        var receipts: [kevent] = Array(repeating: kevent(), count: changes.count)
        let regN = kevent(kq, &changes, Int32(changes.count), &receipts, Int32(receipts.count), nil)
        if regN < 0 {
            reapChild(graceful: false)
            return 4
        }

        for idx in 0..<Int(regN) {
            let receipt = receipts[idx]
            if (receipt.flags & UInt16(EV_ERROR)) != 0, receipt.data != 0 {
                if receipt.filter == Int16(EVFILT_PROC) && Int32(receipt.data) == ESRCH {
                    // Child exited before EVFILT_PROC was attached.
                    reapChild(graceful: false)
                    return 0
                }
                if receipt.filter == Int16(EVFILT_READ) {
                    // Watchdog FD invalid/closed -> terminate child immediately.
                    reapChild(graceful: false)
                    return 0
                }
            }
        }

        // Guard against race where child exited right before kevent registration completed.
        var earlyStatus: Int32 = 0
        let earlyWait = waitpid(childPID, &earlyStatus, WNOHANG)
        if earlyWait == childPID || (earlyWait < 0 && errno == ECHILD) {
            _ = kill(-childPID, SIGKILL)
            return 0
        }

        var event = kevent()
        while true {
            let n = kevent(kq, nil, 0, &event, 1, nil)
            if n < 0 {
                if errno == EINTR { continue }
                reapChild(graceful: false)
                return 0
            }
            if n == 0 { continue }

            switch event.filter {
            case Int16(EVFILT_PROC):
                var st: Int32 = 0
                let waited = waitpid(childPID, &st, WNOHANG)
                _ = kill(-childPID, SIGKILL)
                if waited == 0 {
                    _ = waitpid(childPID, &st, 0)
                }
                return 0

            case Int16(EVFILT_READ):
                var buf = [UInt8](repeating: 0, count: 16)
                var sawGraceful = false
                var isEOF = (event.flags & UInt16(EV_EOF)) != 0
                while true {
                    let bytesRead = read(watchdogFD, &buf, buf.count)
                    if bytesRead > 0 {
                        if buf.prefix(bytesRead).contains(UInt8(ascii: "G")) {
                            sawGraceful = true
                            break
                        }
                        continue
                    }
                    if bytesRead == 0 {
                        isEOF = true
                        break
                    }
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        break
                    }
                    isEOF = true
                    break
                }
                if sawGraceful {
                    reapChild(graceful: true)
                    return 0
                }
                if isEOF {
                    // Parent died (e.g. SIGKILL / crash) -> instant SIGKILL to entire child process group.
                    reapChild(graceful: false)
                    return 0
                }

            case Int16(EVFILT_SIGNAL), Int16(EVFILT_TIMER):
                reapChild(graceful: false)
                return 0

            default:
                break
            }
        }
    }
}

// MARK: - A-Class: Terminal Login Supervisor (--cli-login-helper)

public enum CLILoginSupervisor {
    public static let flag = "--cli-login-helper"

    public static func run(arguments: [String]) -> Int32 {
        var snapshotPath = StatusLineBridgeInstaller.defaultCLIConfigDirectory
            .appendingPathComponent("usage-monitor-snapshot.json").path
        var isChinese = true
        var customAgyPath: String?
        var doneFilePath: String?

        var i = 0
        while i < arguments.count {
            let arg = arguments[i]
            let next = (i + 1 < arguments.count) ? arguments[i + 1] : nil
            switch arg {
            case "--snapshot":
                if let next { snapshotPath = next }
                i += 2
            case "--lang":
                if let next { isChinese = (next != "en") }
                i += 2
            case "--agy":
                customAgyPath = next
                i += 2
            case "--done-file":
                doneFilePath = next
                i += 2
            default:
                i += 1
            }
        }

        var markedDone = false
        func writeDoneStatus(_ status: String) {
            guard !markedDone, let doneFilePath, !doneFilePath.isEmpty else { return }
            markedDone = true
            try? status.write(toFile: doneFilePath, atomically: true, encoding: .utf8)
        }
        defer {
            writeDoneStatus("cancelled")
        }

        let agyURL: URL
        if let customAgyPath, FileManager.default.isExecutableFile(atPath: customAgyPath) {
            agyURL = URL(fileURLWithPath: customAgyPath)
        } else if let located = SilentCLISyncer.locateAgyBinary() {
            agyURL = located
        } else {
            let msg = isChinese
                ? "未找到 agy CLI 可执行文件，请先安装 Antigravity CLI。\n"
                : "agy CLI binary not found. Please install Antigravity CLI first.\n"
            fputs(msg, stderr)
            return 127
        }

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent(
            "agy-login-helper-\(getpid())-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            fputs("Failed to create temp directory: \(error.localizedDescription)\n", stderr)
            return 1
        }
        defer { try? fm.removeItem(at: tempDir) }

        let probeSnapshotURL = tempDir.appendingPathComponent("probe.json")
        let settingsURL: URL
        do {
            let probeScriptURL = try CLIProbeSupport.writeProbeScript(outputURL: probeSnapshotURL, into: tempDir)
            settingsURL = try CLIProbeSupport.writeMergedSettings(probeScriptURL: probeScriptURL, into: tempDir)
        } catch {
            fputs("Failed to prepare login probe: \(error.localizedDescription)\n", stderr)
            return 1
        }

        let banner = isChinese
            ? "Antigravity Usage Monitor — 请在下方完成 agy CLI 登录（登录成功将自动同步并退出；直接关闭窗口也不会残留后台进程）\n\n"
            : "Antigravity Usage Monitor — Sign in to agy CLI below (auto-syncs and exits once signed in; closing this window cleanly terminates agy)\n\n"
        fputs(banner, stdout)
        fflush(stdout)

        let hasTTY = isatty(STDIN_FILENO) != 0
        var origTermios = termios()
        let savedTermios = hasTTY && (tcgetattr(STDIN_FILENO, &origTermios) == 0)

        // Ignore SIGHUP/SIGTERM and observe them synchronously via kqueue EVFILT_SIGNAL
        // (zero global mutable state, 100% async-signal-safe and Swift 6 strict-concurrency safe).
        signal(SIGHUP, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        // Ignore SIGINT in supervisor so Ctrl+C goes straight to foreground agy process group.
        signal(SIGINT, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)

        let sigKQ = kqueue()
        if sigKQ >= 0 {
            let kqFlags = fcntl(sigKQ, F_GETFD)
            if kqFlags >= 0 {
                _ = fcntl(sigKQ, F_SETFD, kqFlags | FD_CLOEXEC)
            }
            var sigChanges: [kevent] = [
                kevent(
                    ident: UInt(SIGHUP),
                    filter: Int16(EVFILT_SIGNAL),
                    flags: UInt16(EV_ADD | EV_ENABLE),
                    fflags: 0,
                    data: 0,
                    udata: nil
                ),
                kevent(
                    ident: UInt(SIGTERM),
                    filter: Int16(EVFILT_SIGNAL),
                    flags: UInt16(EV_ADD | EV_ENABLE),
                    fflags: 0,
                    data: 0,
                    udata: nil
                ),
            ]
            _ = kevent(sigKQ, &sigChanges, Int32(sigChanges.count), nil, 0, nil)
        }
        defer {
            if sigKQ >= 0 {
                _ = close(sigKQ)
            }
        }

        func hasPendingStopSignal() -> Bool {
            guard sigKQ >= 0 else { return false }
            var ev = kevent()
            var zero = timespec(tv_sec: 0, tv_nsec: 0)
            return kevent(sigKQ, nil, 0, &ev, 1, &zero) > 0
        }

        let childPID: pid_t
        do {
            let env = CLIProbeSupport.defaultEnvironment()
            childPID = try PosixSpawn.spawn(
                PosixSpawn.Options(
                    executable: agyURL.path,
                    arguments: ["--settings", settingsURL.path],
                    environment: env,
                    inheritFDs: [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO],
                    setProcessGroup: true,
                    startSuspended: true,
                    closeOnExecDefault: true,
                    resetSignalDispositions: true
                )
            )
        } catch {
            fputs("Failed to launch agy: \(error.localizedDescription)\n", stderr)
            return 1
        }

        // Hand foreground terminal control to child process group before waking it (zero race).
        if hasTTY {
            let prevTTOU = signal(SIGTTOU, SIG_IGN)
            _ = tcsetpgrp(STDIN_FILENO, childPID)
            _ = signal(SIGTTOU, prevTTOU)
        }
        _ = kill(childPID, SIGCONT)

        func restoreTTYIfNeeded() {
            guard hasTTY else { return }
            let prevTTOU = signal(SIGTTOU, SIG_IGN)
            _ = tcsetpgrp(STDIN_FILENO, getpgrp())
            if savedTermios {
                var restored = origTermios
                _ = tcsetattr(STDIN_FILENO, TCSANOW, &restored)
            }
            _ = signal(SIGTTOU, prevTTOU)
            // Leave alt-screen, clear inline TUI residue, move cursor home, show cursor, reset SGR.
            let resetSeq = "\u{1B}[?1049l\u{1B}[2J\u{1B}[H\u{1B}[?25h\u{1B}[0m"
            fputs(resetSeq, stdout)
            fflush(stdout)
        }

        func killChildGroupAndReap() {
            _ = kill(-childPID, SIGKILL)
            var st: Int32 = 0
            _ = waitpid(childPID, &st, 0)
        }

        let evaluator = QuotaEvaluator()
        let targetSnapshotURL = URL(fileURLWithPath: snapshotPath)

        while true {
            if hasPendingStopSignal() {
                killChildGroupAndReap()
                return 0
            }

            // Monitor ONLY hangup/error on STDIN — never POLLIN — so we never steal input from agy.
            var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLERR | POLLHUP), revents: 0)
            let pr = poll(&pfd, 1, 150)

            let ttyHungUp = (pr > 0 && (pfd.revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0)
                || (hasTTY && isatty(STDIN_FILENO) == 0)

            if hasPendingStopSignal() || ttyHungUp {
                killChildGroupAndReap()
                return 0
            }

            // Check if agy exited on its own (e.g. user pressed Ctrl+C/Ctrl+D twice or /exit).
            var status: Int32 = 0
            if waitpid(childPID, &status, WNOHANG) == childPID {
                _ = kill(-childPID, SIGKILL)
                restoreTTYIfNeeded()
                if let snap = evaluator.loadSnapshot(from: probeSnapshotURL),
                   let quota = snap.quota, !quota.isEmpty {
                    do {
                        _ = try CLIProbeSupport.persistSnapshot(snap, to: targetSnapshotURL, evaluator: evaluator)
                    } catch {
                        let errMsg = isChinese
                            ? "\u{1B}[31m✗ 保存官方额度快照失败：\(error.localizedDescription)\u{1B}[0m\n"
                            : "\u{1B}[31m✗ Failed to save official quota snapshot: \(error.localizedDescription)\u{1B}[0m\n"
                        fputs(errMsg, stderr)
                        fflush(stderr)
                        writeDoneStatus("failed")
                        return 1
                    }
                }
                return 0
            }

            // Check whether login succeeded and official quota has been fetched.
            if fm.fileExists(atPath: probeSnapshotURL.path),
               let snap = evaluator.loadSnapshot(from: probeSnapshotURL),
               let quota = snap.quota, !quota.isEmpty,
               let email = snap.email, !email.isEmpty,
               snap.agentState != "authenticating" {
                do {
                    _ = try CLIProbeSupport.persistSnapshot(snap, to: targetSnapshotURL, evaluator: evaluator)
                } catch {
                    killChildGroupAndReap()
                    restoreTTYIfNeeded()
                    let errMsg = isChinese
                        ? "\u{1B}[31m✗ 登录已完成，但保存官方额度快照失败：\(error.localizedDescription)\u{1B}[0m\n"
                        : "\u{1B}[31m✗ Signed in, but failed to save official quota snapshot: \(error.localizedDescription)\u{1B}[0m\n"
                    fputs(errMsg, stderr)
                    fflush(stderr)
                    writeDoneStatus("failed")
                    return 1
                }
                // Brief grace period so agy flushes any local auth state before SIGKILL.
                usleep(600_000)
                killChildGroupAndReap()
                restoreTTYIfNeeded()
                let doneMsg = isChinese
                    ? "\u{1B}[32m✓ agy CLI 登录成功并已同步官方额度，窗口即将自动关闭…\u{1B}[0m\n"
                    : "\u{1B}[32m✓ agy CLI signed in and official quota synced. Closing Terminal window…\u{1B}[0m\n"
                fputs(doneMsg, stdout)
                fflush(stdout)
                writeDoneStatus("ok")
                return 0
            }
        }
    }
}
