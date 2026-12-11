import Darwin
import Foundation
import os

public struct AntigravityCLICommandOutput: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: String

    public init(exitCode: Int32, stdout: Data = Data(), stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum AntigravityPluginReloadResult: Sendable, Equatable {
    case reloaded
    case enabled
    case skippedDisabled
    case cliUnavailable
    case disabledPendingReenable(String)
    case failed(String)
}

public struct AntigravityPluginStatus: Sendable, Equatable {
    public let isInstalled: Bool
    public let installedVersion: String?
    public let bundledVersion: String?
    public let isBundledAvailable: Bool
    public let needsUpdate: Bool
    public let nodeAvailable: Bool
    public let installPath: String
    /// Absolute `node` binary path currently written in installed `mcp_config.json`, if any.
    public let configuredNodePath: String?
    /// `true` when installed `mcp_config.json` points to an absolute path that no longer exists or is not executable.
    public let configuredNodeBroken: Bool

    public init(
        isInstalled: Bool,
        installedVersion: String?,
        bundledVersion: String?,
        isBundledAvailable: Bool,
        needsUpdate: Bool,
        nodeAvailable: Bool,
        installPath: String,
        configuredNodePath: String? = nil,
        configuredNodeBroken: Bool = false
    ) {
        self.isInstalled = isInstalled
        self.installedVersion = installedVersion
        self.bundledVersion = bundledVersion
        self.isBundledAvailable = isBundledAvailable
        self.needsUpdate = needsUpdate
        self.nodeAvailable = nodeAvailable
        self.installPath = installPath
        self.configuredNodePath = configuredNodePath
        self.configuredNodeBroken = configuredNodeBroken
    }
}

public enum AntigravityPluginInstallerError: Error, LocalizedError, Sendable, Equatable {
    case bundledPluginUnavailable
    case invalidBundledPlugin(missingFile: String)
    case symlinkRejected(path: String)
    case invalidTarget(String)
    case notInstalled
    case ioError(String)

    public func localizedMessage(zh: Bool) -> String {
        switch self {
        case .bundledPluginUnavailable:
            return zh
                ? "当前应用包未内置 Antigravity 插件资源"
                : "Bundled Antigravity plugin resources are not available in this build"
        case .invalidBundledPlugin(let missingFile):
            return zh
                ? "内置插件包不完整，缺少 \(missingFile)"
                : "Bundled plugin package is incomplete (missing \(missingFile))"
        case .symlinkRejected(let path):
            return zh
                ? "出于安全原因，拒绝操作符号链接路径：\(path)"
                : "Refused to operate on symbolic link path: \(path)"
        case .invalidTarget(let detail):
            return zh
                ? "安装路径无效：\(detail)"
                : "Invalid plugin target path: \(detail)"
        case .notInstalled:
            return zh
                ? "尚未安装 Antigravity 插件"
                : "Antigravity plugin is not installed"
        case .ioError(let detail):
            return zh
                ? "插件文件操作失败：\(detail)"
                : "Plugin file operation failed: \(detail)"
        }
    }

    public var errorDescription: String? {
        localizedMessage(zh: true)
    }
}

public struct AntigravityPluginInstaller: Sendable {
    public static let pluginDirectoryName = "antigravity-usage-monitor"
    public static let bundledResourceDirectoryName = "AntigravityPlugin"
    public static let requiredRelativeFiles: [String] = [
        "plugin.json",
        "mcp_config.json",
        "dist/server.mjs",
        "dist/app.html",
    ]
    private static let maxManifestBytes: Int64 = 512 * 1024

    public static var defaultInstallDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/config/plugins/\(pluginDirectoryName)", isDirectory: true)
    }

    public static var defaultBundledSourceDirectory: URL? {
        Bundle.main.resourceURL?.appendingPathComponent(bundledResourceDirectoryName, isDirectory: true)
    }

    public let installDirectory: URL
    public let bundledSourceDirectory: URL?
    public let pluginDataDirectories: [URL]
    private let nodeDetector: @Sendable () -> Bool
    private let nodeLocator: @Sendable () -> URL?
    private let renameOperation: @Sendable (String, String) -> Int32
    private let swapOperation: (@Sendable (String, String) -> Int32)?

    public init(
        installDirectory: URL = AntigravityPluginInstaller.defaultInstallDirectory,
        bundledSourceDirectory: URL? = AntigravityPluginInstaller.defaultBundledSourceDirectory,
        pluginDataDirectories: [URL]? = nil
    ) {
        let standardizedInstall = installDirectory.standardizedFileURL
        self.installDirectory = standardizedInstall
        self.bundledSourceDirectory = bundledSourceDirectory?.standardizedFileURL
        self.pluginDataDirectories = (pluginDataDirectories ?? Self.derivePluginDataDirectories(from: standardizedInstall))
            .map(\.standardizedFileURL)
        self.nodeLocator = { Self.locateNodeBinary() }
        self.nodeDetector = { Self.locateNodeBinary() != nil }
        self.renameOperation = { oldPath, newPath in Darwin.rename(oldPath, newPath) }
        self.swapOperation = { a, b in Darwin.renamex_np(a, b, UInt32(RENAME_SWAP)) }
    }

    internal init(
        installDirectory: URL,
        bundledSourceDirectory: URL?,
        pluginDataDirectories: [URL]? = nil,
        nodeDetector: @escaping @Sendable () -> Bool,
        nodeLocator: (@Sendable () -> URL?)? = nil,
        renameOperation: @escaping @Sendable (String, String) -> Int32 = { Darwin.rename($0, $1) },
        swapOperation: (@Sendable (String, String) -> Int32)? = nil
    ) {
        let standardizedInstall = installDirectory.standardizedFileURL
        self.installDirectory = standardizedInstall
        self.bundledSourceDirectory = bundledSourceDirectory?.standardizedFileURL
        self.pluginDataDirectories = (pluginDataDirectories ?? Self.derivePluginDataDirectories(from: standardizedInstall))
            .map(\.standardizedFileURL)
        self.nodeDetector = nodeDetector
        self.nodeLocator = nodeLocator ?? { nil }
        self.renameOperation = renameOperation
        self.swapOperation = swapOperation
    }

    /// Derives `${PLUGIN_DATA}` (`plugin_data/<name>`) and CLI fallback (`plugin-data/<name>`)
    /// when `installDirectory` follows `<home>/.gemini/config/plugins/<name>`.
    public static func derivePluginDataDirectories(from installDir: URL) -> [URL] {
        let pluginName = installDir.lastPathComponent
        guard !pluginName.isEmpty, pluginName != "/", pluginName != ".", pluginName != ".." else {
            return []
        }
        let pluginsDir = installDir.deletingLastPathComponent()
        let configDir = pluginsDir.deletingLastPathComponent()
        let geminiDir = configDir.deletingLastPathComponent()
        guard pluginsDir.lastPathComponent == "plugins",
              configDir.lastPathComponent == "config",
              geminiDir.lastPathComponent == ".gemini" else {
            return []
        }
        let antigravityDir = geminiDir.appendingPathComponent("antigravity", isDirectory: true)
        let antigravityCLIDir = geminiDir.appendingPathComponent("antigravity-cli", isDirectory: true)
        return [
            antigravityDir.appendingPathComponent("plugin_data/\(pluginName)", isDirectory: true),
            antigravityDir.appendingPathComponent("plugin-data/\(pluginName)", isDirectory: true),
            antigravityCLIDir.appendingPathComponent("plugin_data/\(pluginName)", isDirectory: true),
        ]
    }

    public var pluginsParentDirectory: URL {
        installDirectory.deletingLastPathComponent()
    }

    public func status() -> AntigravityPluginStatus {
        let installedDirIsValid = isRealDirectory(installDirectory)
        let installedVersion: String? = installedDirIsValid
            ? readPluginVersion(in: installDirectory)
            : nil
        let isInstalled: Bool = installedDirIsValid
            && isRealRegularFile(installDirectory.appendingPathComponent("plugin.json", isDirectory: false))

        let bundledAvailable: Bool
        let bundledVersion: String?
        if let source = bundledSourceDirectory,
           (try? validateBundledSource(source)) != nil {
            bundledAvailable = true
            bundledVersion = readPluginVersion(in: source)
        } else {
            bundledAvailable = false
            bundledVersion = nil
        }

        let needsUpdate: Bool
        if isInstalled, bundledAvailable, let bundled = bundledVersion, !bundled.isEmpty {
            if let installed = installedVersion, !installed.isEmpty {
                needsUpdate = AppVersionComparator.isNewer(bundled, than: installed)
            } else {
                needsUpdate = true
            }
        } else {
            needsUpdate = false
        }

        let configuredNodePath: String?
        let configuredNodeBroken: Bool
        if isInstalled, let cmd = readConfiguredNodeCommand(in: installDirectory), cmd.hasPrefix("/") {
            configuredNodePath = cmd
            configuredNodeBroken = !Self.isExecutableRegularFile(atPath: cmd)
        } else {
            configuredNodePath = nil
            configuredNodeBroken = false
        }

        return AntigravityPluginStatus(
            isInstalled: isInstalled,
            installedVersion: installedVersion,
            bundledVersion: bundledVersion,
            isBundledAvailable: bundledAvailable,
            needsUpdate: needsUpdate,
            nodeAvailable: nodeDetector(),
            installPath: installDirectory.path,
            configuredNodePath: configuredNodePath,
            configuredNodeBroken: configuredNodeBroken
        )
    }

    public func installOrUpdate() throws {
        guard let sourceDir = bundledSourceDirectory else {
            throw AntigravityPluginInstallerError.bundledPluginUnavailable
        }
        try validateBundledSource(sourceDir)
        try validateTargetName()

        let parentDir = pluginsParentDirectory

        // Guard parent directories and target against symbolic link attacks before touching disk.
        if parentDir.lastPathComponent == "plugins" {
            let configDir = parentDir.deletingLastPathComponent()
            if configDir.lastPathComponent == "config" {
                let geminiDir = configDir.deletingLastPathComponent()
                if geminiDir.lastPathComponent == ".gemini" {
                    try ensureNotSymlinkAndDirectoryIfExists(geminiDir)
                }
                try ensureNotSymlinkAndDirectoryIfExists(configDir)
            }
        }
        try ensureNotSymlinkAndDirectoryIfExists(parentDir)
        try ensureNotSymlinkAndDirectoryIfExists(installDirectory)

        // Ensure ~/.gemini/config/plugins exists with strict 0700 permissions.
        try createDirectoryChainSecurely(parentDir)
        try ensureNotSymlinkAndDirectoryIfExists(parentDir)
        if chmod(parentDir.path, 0o700) != 0 {
            throw AntigravityPluginInstallerError.ioError(String(cString: strerror(errno)))
        }

        let fm = FileManager.default
        let stagingURL = parentDir.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(stagingURL.path, 0o700) == 0 else {
            throw AntigravityPluginInstallerError.ioError(String(cString: strerror(errno)))
        }
        _ = chmod(stagingURL.path, 0o700)

        var stagingMoved = false
        defer {
            if !stagingMoved {
                try? fm.removeItem(at: stagingURL)
            }
        }

        try copyDirectoryContentsSafely(from: sourceDir, to: stagingURL)

        // Inject the resolved stable absolute Node.js path into staged mcp_config.json so GUI hosts
        // launched without shell fnm/nvm/mise PATH never hit `spawn node ENOENT`.
        if let resolvedNode = nodeLocator() {
            try rewriteMCPConfigCommand(in: stagingURL, nodePath: resolvedNode.path)
        }

        // Re-verify target right before atomic swap.
        var targetStat = stat()
        let targetExists = (lstat(installDirectory.path, &targetStat) == 0)
        if targetExists {
            if (targetStat.st_mode & S_IFMT) == S_IFLNK {
                throw AntigravityPluginInstallerError.symlinkRejected(path: installDirectory.path)
            }
            guard (targetStat.st_mode & S_IFMT) == S_IFDIR else {
                throw AntigravityPluginInstallerError.invalidTarget("目标路径已存在且不是目录")
            }

            // Prefer single-syscall APFS/HFS+ atomic swap (zero non-existent gap for running watchdogs).
            var swappedAtomically = false
            if let swapOperation {
                if swapOperation(stagingURL.path, installDirectory.path) == 0 {
                    swappedAtomically = true
                    // After RENAME_SWAP, stagingURL now holds the old plugin directory; clean it up.
                    stagingMoved = true
                    try? fm.removeItem(at: stagingURL)
                } else {
                    let swapErr = errno
                    if swapErr != ENOTSUP && swapErr != EINVAL {
                        throw AntigravityPluginInstallerError.ioError("原子替换插件目录失败：\(String(cString: strerror(swapErr)))")
                    }
                }
            }

            if !swappedAtomically {
                let backupURL = parentDir.appendingPathComponent(".backup-\(UUID().uuidString)", isDirectory: true)
                guard renameOperation(installDirectory.path, backupURL.path) == 0 else {
                    let err = errno
                    throw AntigravityPluginInstallerError.ioError("备份旧插件目录失败：\(String(cString: strerror(err)))")
                }

                if renameOperation(stagingURL.path, installDirectory.path) != 0 {
                    let swapErr = errno
                    // Automatic rollback of previous version if step 2 fails.
                    _ = Darwin.rename(backupURL.path, installDirectory.path)
                    throw AntigravityPluginInstallerError.ioError("替换插件目录失败（已自动回滚旧版本）：\(String(cString: strerror(swapErr)))")
                }

                stagingMoved = true
                try? fm.removeItem(at: backupURL)
            }
        } else {
            guard renameOperation(stagingURL.path, installDirectory.path) == 0 else {
                let err = errno
                throw AntigravityPluginInstallerError.ioError("写入插件目录失败：\(String(cString: strerror(err)))")
            }
            stagingMoved = true
        }

        _ = chmod(installDirectory.path, 0o700)
    }

    public func uninstall() throws {
        try validateTargetName()

        let parentDir = pluginsParentDirectory
        try ensureNotSymlinkAndDirectoryIfExists(parentDir)

        var removedAnything = false
        var targetStat = stat()
        if lstat(installDirectory.path, &targetStat) == 0 {
            if (targetStat.st_mode & S_IFMT) == S_IFLNK {
                throw AntigravityPluginInstallerError.symlinkRejected(path: installDirectory.path)
            }
            guard (targetStat.st_mode & S_IFMT) == S_IFDIR else {
                throw AntigravityPluginInstallerError.invalidTarget("目标路径不是插件目录")
            }
            do {
                try FileManager.default.removeItem(at: installDirectory)
                removedAnything = true
            } catch {
                throw AntigravityPluginInstallerError.ioError(error.localizedDescription)
            }
        } else if errno != ENOENT {
            throw AntigravityPluginInstallerError.ioError(String(cString: strerror(errno)))
        }

        for dataDir in pluginDataDirectories {
            if try removePluginDataDirectoryIfPresent(dataDir) {
                removedAnything = true
            }
        }

        guard removedAnything else {
            throw AntigravityPluginInstallerError.notInstalled
        }

        terminateOrphanedPluginServerProcesses()
    }

    /// Triggers an Antigravity host plugin hot-reload via the official `agy plugin` CLI
    /// (`disable` -> short pause -> `enable` for installed enabled plugins; `enable` for fresh installs).
    /// Preserves user-disabled state and unknown list states safely; never falsely reports `.reloaded`.
    public func reloadPluginViaCLI(
        wasInstalled: Bool,
        pauseSeconds: TimeInterval = 1.0,
        agyLocator: @Sendable () -> URL? = { SilentCLISyncer.locateAgyBinary() },
        cliRunner: @Sendable (_ executablePath: String, _ arguments: [String], _ timeoutSeconds: TimeInterval) -> AntigravityCLICommandOutput = AntigravityPluginInstaller.runCLICommand,
        sleepOperation: @Sendable (_ seconds: TimeInterval) -> Void = { seconds in
            if seconds > 0 {
                Thread.sleep(forTimeInterval: seconds)
            }
        }
    ) -> AntigravityPluginReloadResult {
        do {
            try validateTargetName()
        } catch {
            return .failed(error.localizedDescription)
        }

        guard let agyURL = agyLocator() else {
            return .cliUnavailable
        }

        let pluginName = installDirectory.lastPathComponent

        // Fresh install: enable directly without touching disable.
        if !wasInstalled {
            let enableOut = cliRunner(agyURL.path, ["plugin", "enable", pluginName], 10.0)
            if enableOut.exitCode == 0 {
                return .enabled
            }
            return .failed(Self.formatCLIError(enableOut))
        }

        // Existing install: strictly verify current enabled state before toggling.
        // Both explicitly disabled and unknown/query-failed states must preserve original status.
        switch queryPluginEnabledState(agyPath: agyURL.path, pluginName: pluginName, cliRunner: cliRunner) {
        case .disabled:
            return .skippedDisabled
        case .unknown(let reason):
            return .failed(reason)
        case .enabled:
            break
        }

        let disableOut = cliRunner(agyURL.path, ["plugin", "disable", pluginName], 10.0)
        if disableOut.exitCode != 0 {
            // Do not claim `.reloaded` when disable failed; attempt a safety enable in case state changed partially.
            let safetyEnable = cliRunner(agyURL.path, ["plugin", "enable", pluginName], 10.0)
            if safetyEnable.exitCode != 0 {
                return .disabledPendingReenable(Self.formatCLIError(safetyEnable))
            }
            return .failed("disable failed: \(Self.formatCLIError(disableOut))")
        }

        if pauseSeconds > 0 {
            sleepOperation(pauseSeconds)
        }

        let enableOut = cliRunner(agyURL.path, ["plugin", "enable", pluginName], 10.0)
        if enableOut.exitCode == 0 {
            return .reloaded
        }

        // One bounded recovery attempt so a transient failure after disable does not strand the plugin disabled.
        let retryPause = pauseSeconds > 0 ? min(0.5, pauseSeconds) : 0
        if retryPause > 0 {
            sleepOperation(retryPause)
        }
        let retryOut = cliRunner(agyURL.path, ["plugin", "enable", pluginName], 10.0)
        if retryOut.exitCode == 0 {
            return .reloaded
        }
        return .disabledPendingReenable(Self.formatCLIError(retryOut))
    }

    private struct ListedPluginEntry: Decodable {
        let name: String
        let enabled: Bool?
    }

    private enum QueriedPluginState {
        case enabled
        case disabled
        case unknown(String)
    }

    private func queryPluginEnabledState(
        agyPath: String,
        pluginName: String,
        cliRunner: @Sendable (_ executablePath: String, _ arguments: [String], _ timeoutSeconds: TimeInterval) -> AntigravityCLICommandOutput
    ) -> QueriedPluginState {
        let out = cliRunner(agyPath, ["plugin", "list", "--json"], 8.0)
        guard out.exitCode == 0 else {
            return .unknown("list failed: \(Self.formatCLIError(out))")
        }
        guard !out.stdout.isEmpty,
              let entries = try? JSONDecoder().decode([ListedPluginEntry].self, from: out.stdout) else {
            return .unknown("invalid plugin list JSON")
        }
        guard let entry = entries.first(where: { $0.name == pluginName }),
              let enabled = entry.enabled else {
            return .unknown("plugin status unavailable")
        }
        return enabled ? .enabled : .disabled
    }

    private static func formatCLIError(_ output: AntigravityCLICommandOutput) -> String {
        let trimmedErr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedErr.isEmpty {
            return trimmedErr
        }
        let trimmedOut = (String(data: output.stdout, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOut.isEmpty {
            return trimmedOut
        }
        return "exit code \(output.exitCode)"
    }

    /// Runs an executable directly via `PosixSpawn` in its own process group with non-blocking `poll()`
    /// pipe draining, bounded capture, descendant-EOF grace, and process-group SIGTERM -> SIGKILL timeout cleanup.
    public static func runCLICommand(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) -> AntigravityCLICommandOutput {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraPaths = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let currentPath = env["PATH"] ?? ""
        let existingParts = Set(currentPath.split(separator: ":").map(String.init))
        let missing = extraPaths.filter { !existingParts.contains($0) }
        if !missing.isEmpty {
            env["PATH"] = currentPath.isEmpty
                ? missing.joined(separator: ":")
                : "\(currentPath):\(missing.joined(separator: ":"))"
        }

        var outFDs: [Int32] = [-1, -1]
        guard pipe(&outFDs) == 0 else {
            return AntigravityCLICommandOutput(exitCode: -1, stderr: String(cString: strerror(errno)))
        }
        var errFDs: [Int32] = [-1, -1]
        guard pipe(&errFDs) == 0 else {
            let err = errno
            _ = close(outFDs[0]); _ = close(outFDs[1])
            return AntigravityCLICommandOutput(exitCode: -1, stderr: String(cString: strerror(err)))
        }

        let devNull = open("/dev/null", O_RDONLY | O_CLOEXEC)
        guard devNull >= 0 else {
            let err = errno
            _ = close(outFDs[0]); _ = close(outFDs[1])
            _ = close(errFDs[0]); _ = close(errFDs[1])
            return AntigravityCLICommandOutput(exitCode: -1, stderr: String(cString: strerror(err)))
        }

        for fd in [outFDs[0], outFDs[1], errFDs[0], errFDs[1]] {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        }
        _ = fcntl(outFDs[0], F_SETFL, fcntl(outFDs[0], F_GETFL) | O_NONBLOCK)
        _ = fcntl(errFDs[0], F_SETFL, fcntl(errFDs[0], F_GETFL) | O_NONBLOCK)

        var outReadFD: Int32 = outFDs[0]
        var errReadFD: Int32 = errFDs[0]
        var outWriteFD: Int32 = outFDs[1]
        var errWriteFD: Int32 = errFDs[1]
        var stdinFD: Int32 = devNull

        func closeIfOpen(_ fd: inout Int32) {
            if fd >= 0 {
                _ = close(fd)
                fd = -1
            }
        }
        defer {
            closeIfOpen(&outReadFD)
            closeIfOpen(&errReadFD)
            closeIfOpen(&outWriteFD)
            closeIfOpen(&errWriteFD)
            closeIfOpen(&stdinFD)
        }

        let pid: pid_t
        do {
            pid = try PosixSpawn.spawn(
                PosixSpawn.Options(
                    executable: executablePath,
                    arguments: arguments,
                    environment: env,
                    dup2Map: [
                        (stdinFD, STDIN_FILENO),
                        (outWriteFD, STDOUT_FILENO),
                        (errWriteFD, STDERR_FILENO),
                    ],
                    setProcessGroup: true,
                    closeOnExecDefault: true,
                    resetSignalDispositions: true
                )
            )
        } catch {
            return AntigravityCLICommandOutput(exitCode: -1, stderr: error.localizedDescription)
        }

        // Close write ends and /dev/null in parent immediately so EOF propagates cleanly.
        closeIfOpen(&outWriteFD)
        closeIfOpen(&errWriteFD)
        closeIfOpen(&stdinFD)

        let maxCapturedBytes = 1024 * 1024
        var stdoutData = Data()
        var stderrData = Data()
        var childExited = false
        var childExitCode: Int32 = -1
        var childExitedAtNs: UInt64?

        let clampedTimeout = max(0.2, timeoutSeconds)
        let deadlineNs = DispatchTime.now().uptimeNanoseconds &+ UInt64(clampedTimeout * 1_000_000_000)
        let postExitDrainGraceNs: UInt64 = 150_000_000 // 150ms grace if a detached descendant keeps pipes open

        func drainNonBlocking(_ fd: inout Int32, into buffer: inout Data) {
            guard fd >= 0 else { return }
            var chunk = [UInt8](repeating: 0, count: 16_384)
            while true {
                let n = Darwin.read(fd, &chunk, chunk.count)
                if n > 0 {
                    if buffer.count < maxCapturedBytes {
                        let remaining = maxCapturedBytes - buffer.count
                        buffer.append(chunk, count: min(n, remaining))
                    }
                } else if n == 0 {
                    closeIfOpen(&fd)
                    break
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    break
                } else {
                    closeIfOpen(&fd)
                    break
                }
            }
        }

        func decodeWaitStatus(_ rawStatus: Int32) -> Int32 {
            let signal = rawStatus & 0x7F
            if signal == 0 {
                return (rawStatus >> 8) & 0xFF
            }
            return 128 + signal
        }

        var timedOut = false
        while !childExited || outReadFD >= 0 || errReadFD >= 0 {
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if !childExited && nowNs >= deadlineNs {
                timedOut = true
                break
            }
            if let exitedAt = childExitedAtNs, nowNs >= exitedAt &+ postExitDrainGraceNs {
                // Direct child has already exited, but a descendant kept stdout/stderr open.
                drainNonBlocking(&outReadFD, into: &stdoutData)
                drainNonBlocking(&errReadFD, into: &stderrData)
                closeIfOpen(&outReadFD)
                closeIfOpen(&errReadFD)
                break
            }

            var pfds: [pollfd] = []
            if outReadFD >= 0 {
                pfds.append(pollfd(fd: outReadFD, events: Int16(POLLIN), revents: 0))
            }
            if errReadFD >= 0 {
                pfds.append(pollfd(fd: errReadFD, events: Int16(POLLIN), revents: 0))
            }

            if !pfds.isEmpty {
                let targetNs: UInt64
                if let exitedAt = childExitedAtNs {
                    targetNs = min(deadlineNs, exitedAt &+ postExitDrainGraceNs)
                } else {
                    targetNs = deadlineNs
                }
                let remainingMs = targetNs > nowNs ? Int32(min(50, max(1, (targetNs - nowNs) / 1_000_000))) : 1
                _ = pfds.withUnsafeMutableBufferPointer { buf in
                    Darwin.poll(buf.baseAddress, nfds_t(buf.count), remainingMs)
                }
                drainNonBlocking(&outReadFD, into: &stdoutData)
                drainNonBlocking(&errReadFD, into: &stderrData)
            } else {
                usleep(20_000)
            }

            if !childExited {
                var rawStatus: Int32 = 0
                let waited = waitpid(pid, &rawStatus, WNOHANG)
                if waited == pid {
                    childExited = true
                    childExitCode = decodeWaitStatus(rawStatus)
                    childExitedAtNs = DispatchTime.now().uptimeNanoseconds
                    drainNonBlocking(&outReadFD, into: &stdoutData)
                    drainNonBlocking(&errReadFD, into: &stderrData)
                } else if waited < 0 && errno != EINTR {
                    childExited = true
                    childExitCode = -1
                    childExitedAtNs = DispatchTime.now().uptimeNanoseconds
                }
            }
        }

        if timedOut && !childExited {
            _ = kill(-pid, SIGTERM)
            _ = kill(pid, SIGTERM)

            let termDeadlineNs = DispatchTime.now().uptimeNanoseconds &+ 500_000_000
            while DispatchTime.now().uptimeNanoseconds < termDeadlineNs {
                var rawStatus: Int32 = 0
                let waited = waitpid(pid, &rawStatus, WNOHANG)
                if waited == pid || (waited < 0 && errno != EINTR) {
                    childExited = true
                    break
                }
                usleep(25_000)
            }

            if !childExited {
                _ = kill(-pid, SIGKILL)
                _ = kill(pid, SIGKILL)
                var rawStatus: Int32 = 0
                while waitpid(pid, &rawStatus, 0) < 0 && errno == EINTR {}
            }

            drainNonBlocking(&outReadFD, into: &stdoutData)
            drainNonBlocking(&errReadFD, into: &stderrData)
            closeIfOpen(&outReadFD)
            closeIfOpen(&errReadFD)

            let stderrText = String(data: stderrData, encoding: .utf8) ?? ""
            let secsText = clampedTimeout >= 1.0 ? "\(Int(clampedTimeout.rounded()))s" : String(format: "%.1fs", clampedTimeout)
            return AntigravityCLICommandOutput(
                exitCode: -1,
                stdout: stdoutData,
                stderr: stderrText.isEmpty ? "timed out after \(secsText)" : stderrText
            )
        }

        let stderrText = String(data: stderrData, encoding: .utf8) ?? ""
        return AntigravityCLICommandOutput(
            exitCode: childExitCode,
            stdout: stdoutData,
            stderr: stderrText
        )
    }

    private func removePluginDataDirectoryIfPresent(_ dataDir: URL) throws -> Bool {
        let name = dataDir.lastPathComponent
        guard !name.isEmpty, name != "/", name != ".", name != ".." else {
            throw AntigravityPluginInstallerError.invalidTarget(dataDir.path)
        }

        // Guard `.gemini/antigravity/plugin_data` ancestor chain against symlinks.
        let dataParent = dataDir.deletingLastPathComponent()
        let antigravityDir = dataParent.deletingLastPathComponent()
        let geminiDir = antigravityDir.deletingLastPathComponent()
        if geminiDir.lastPathComponent == ".gemini" {
            try ensureNotSymlinkAndDirectoryIfExists(geminiDir)
        }
        if antigravityDir.lastPathComponent == "antigravity" || antigravityDir.lastPathComponent == "antigravity-cli" {
            try ensureNotSymlinkAndDirectoryIfExists(antigravityDir)
        }
        try ensureNotSymlinkAndDirectoryIfExists(dataParent)

        var dataStat = stat()
        guard lstat(dataDir.path, &dataStat) == 0 else {
            if errno == ENOENT {
                return false
            }
            throw AntigravityPluginInstallerError.ioError(String(cString: strerror(errno)))
        }

        if (dataStat.st_mode & S_IFMT) == S_IFLNK {
            throw AntigravityPluginInstallerError.symlinkRejected(path: dataDir.path)
        }
        guard (dataStat.st_mode & S_IFMT) == S_IFDIR else {
            throw AntigravityPluginInstallerError.invalidTarget("插件数据路径不是目录：\(dataDir.path)")
        }

        do {
            try FileManager.default.removeItem(at: dataDir)
            return true
        } catch {
            throw AntigravityPluginInstallerError.ioError(error.localizedDescription)
        }
    }

    /// Best-effort `SIGTERM` for any orphaned `node <installDirectory>/dist/server.mjs` process owned by the current user.
    private func terminateOrphanedPluginServerProcesses() {
        let serverScriptPath = installDirectory.appendingPathComponent("dist/server.mjs", isDirectory: false).path
        guard !serverScriptPath.isEmpty else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid=,uid=,command="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let output = String(data: data, encoding: .utf8) else {
            return
        }

        let currentUID = getuid()
        let selfPID = getpid()
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 3,
                  let pid = pid_t(parts[0]),
                  let uid = uid_t(parts[1]),
                  pid > 1,
                  pid != selfPID,
                  uid == currentUID else {
                continue
            }
            let command = String(parts[2])
            if command.contains(serverScriptPath) {
                _ = Darwin.kill(pid, SIGTERM)
            }
        }
    }

    /// Minimum Node.js major version required to run the Antigravity MCP App plugin.
    public static let minimumSupportedNodeMajor = 20

    /// Parses a SemVer-like string (`v26.8.2`, `22.14.0`) into `(major, minor, patch)` for numeric comparison.
    internal static func parseSemVerTuple(_ raw: String) -> (Int, Int, Int)? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        // Strip prerelease / build metadata if present
        if let cut = s.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            s = String(s[..<cut])
        }
        let parts = s.split(separator: ".")
        guard let major = parts.first.flatMap({ Int($0) }) else { return nil }
        let minor = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
        let patch = parts.count > 2 ? (Int(parts[2]) ?? 0) : 0
        return (major, minor, patch)
    }

    private static func sortedVersionDirsDescending(in parent: URL) -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: parent.path) else {
            return []
        }
        return entries.sorted { lhs, rhs in
            let lt = parseSemVerTuple(lhs)
            let rt = parseSemVerTuple(rhs)
            switch (lt, rt) {
            case let (l?, r?):
                if l.0 != r.0 { return l.0 > r.0 }
                if l.1 != r.1 { return l.1 > r.1 }
                if l.2 != r.2 { return l.2 > r.2 }
                return lhs > rhs
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs > rhs
            }
        }
    }

    public static let defaultSystemNodePaths: [String] = [
        "/opt/homebrew/bin/node",
        "/usr/local/bin/node",
        "/usr/bin/node",
    ]

    /// Searches common macOS Node.js locations (including Homebrew, fnm, mise, nvm, Volta, asdf, nodenv)
    /// and the current `PATH` for a verified standalone executable `node` binary (`>= 20`).
    public static func locateNodeBinary(
        environmentPath: String? = ProcessInfo.processInfo.environment["PATH"],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraSearchPaths: [String] = [],
        systemSearchPaths: [String] = defaultSystemNodePaths
    ) -> URL? {
        var candidates: [String] = []
        var seen: Set<String> = []

        func appendCandidate(_ path: String) {
            guard !path.isEmpty, !seen.contains(path) else { return }
            seen.insert(path)
            candidates.append(path)
        }

        for path in extraSearchPaths {
            appendCandidate(path)
        }

        if let envPath = environmentPath, !envPath.isEmpty {
            for dir in envPath.split(separator: ":") {
                let clean = String(dir).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { continue }
                // Skip ephemeral fnm_multishells session symlinks so we never persist a short-lived shell path into mcp_config.json.
                if clean.contains("fnm_multishells") {
                    continue
                }
                appendCandidate(URL(fileURLWithPath: clean, isDirectory: true).appendingPathComponent("node").path)
            }
        }

        // Stable entrypoints first (survive minor Node upgrades without breaking mcp_config.json)
        let stablePaths = systemSearchPaths + [
            homeDirectory.appendingPathComponent("Library/Application Support/fnm/aliases/default/bin/node").path,
            homeDirectory.appendingPathComponent(".local/share/fnm/aliases/default/bin/node").path,
            homeDirectory.appendingPathComponent(".fnm/aliases/default/bin/node").path,
            homeDirectory.appendingPathComponent(".fnm/current/bin/node").path,
            homeDirectory.appendingPathComponent(".volta/bin/node").path,
        ]
        for path in stablePaths {
            appendCandidate(path)
        }

        // Versioned manager installations sorted by numeric SemVer descending (highest version wins)
        let fnmRoots = [
            homeDirectory.appendingPathComponent("Library/Application Support/fnm/node-versions", isDirectory: true),
            homeDirectory.appendingPathComponent(".local/share/fnm/node-versions", isDirectory: true),
            homeDirectory.appendingPathComponent(".fnm/node-versions", isDirectory: true),
        ]
        for root in fnmRoots {
            for version in sortedVersionDirsDescending(in: root) {
                appendCandidate(
                    root.appendingPathComponent(version, isDirectory: true)
                        .appendingPathComponent("installation/bin/node", isDirectory: false)
                        .path
                )
            }
        }

        let miseInstallsDir = homeDirectory.appendingPathComponent(".local/share/mise/installs/node", isDirectory: true)
        for version in sortedVersionDirsDescending(in: miseInstallsDir) {
            appendCandidate(
                miseInstallsDir.appendingPathComponent(version, isDirectory: true)
                    .appendingPathComponent("bin/node", isDirectory: false)
                    .path
            )
        }

        let nvmVersionsDir = homeDirectory.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        for version in sortedVersionDirsDescending(in: nvmVersionsDir) {
            appendCandidate(
                nvmVersionsDir.appendingPathComponent(version, isDirectory: true)
                    .appendingPathComponent("bin/node", isDirectory: false)
                    .path
            )
        }

        // Shims last (verified in clean environment below to ensure they work without interactive shell init)
        let shimPaths = [
            homeDirectory.appendingPathComponent(".local/share/mise/shims/node").path,
            homeDirectory.appendingPathComponent(".asdf/shims/node").path,
            homeDirectory.appendingPathComponent(".nodenv/shims/node").path,
            homeDirectory.appendingPathComponent(".local/bin/node").path,
        ]
        for path in shimPaths {
            appendCandidate(path)
        }

        for path in candidates {
            if isExecutableRegularFile(atPath: path),
               verifyStandaloneNodeBinary(atPath: path, homeDirectory: homeDirectory) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    /// Verifies that a candidate `node` binary can execute in a minimal GUI-like environment (no shell rc)
    /// within 1 second and reports a supported major version (`>= minimumSupportedNodeMajor`).
    private static func verifyStandaloneNodeBinary(atPath path: String, homeDirectory: URL) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = ["-p", "process.versions.node"]
        proc.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": homeDirectory.path,
        ]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }
        do {
            try proc.run()
        } catch {
            return false
        }

        if done.wait(timeout: .now() + .milliseconds(1000)) == .timedOut {
            proc.terminate()
            _ = done.wait(timeout: .now() + .milliseconds(200))
            return false
        }
        guard proc.terminationStatus == 0 else { return false }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8),
              let firstLine = output.split(whereSeparator: \.isNewline).first,
              let ver = parseSemVerTuple(String(firstLine)) else {
            return false
        }
        return ver.0 >= minimumSupportedNodeMajor
    }

    private func readConfiguredNodeCommand(in directory: URL) -> String? {
        let configURL = directory.appendingPathComponent("mcp_config.json", isDirectory: false)
        guard let data = readRegularFileData(at: configURL, maxBytes: Self.maxManifestBytes),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = json["mcpServers"] as? [String: Any],
              let usage = servers["usage"] as? [String: Any],
              let cmd = usage["command"] as? String else {
            return nil
        }
        let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func rewriteMCPConfigCommand(in stagingDir: URL, nodePath: String) throws {
        let configURL = stagingDir.appendingPathComponent("mcp_config.json", isDirectory: false)
        guard let data = readRegularFileData(at: configURL, maxBytes: Self.maxManifestBytes),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var servers = json["mcpServers"] as? [String: Any],
              var usage = servers["usage"] as? [String: Any] else {
            return
        }
        usage["command"] = nodePath
        servers["usage"] = usage
        json["mcpServers"] = servers
        guard let encoded = try? JSONSerialization.data(
            withJSONObject: json,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else {
            return
        }
        let tmpURL = stagingDir.appendingPathComponent(".mcp_config-\(UUID().uuidString).tmp", isDirectory: false)
        let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw AntigravityPluginInstallerError.ioError(String(cString: strerror(errno)))
        }
        var writeFailed = false
        encoded.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            var remaining = rawBuf.count
            while remaining > 0 {
                let n = write(fd, base.advanced(by: offset), remaining)
                if n > 0 {
                    offset += n
                    remaining -= n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    writeFailed = true
                    break
                }
            }
        }
        _ = fchmod(fd, 0o600)
        _ = close(fd)
        if writeFailed || Darwin.rename(tmpURL.path, configURL.path) != 0 {
            try? FileManager.default.removeItem(at: tmpURL)
            throw AntigravityPluginInstallerError.ioError("写入 mcp_config.json Node 路径失败")
        }
    }

    // MARK: - Private Helpers

    private struct ManifestVersion: Decodable {
        let version: String?
    }

    private func validateTargetName() throws {
        let name = installDirectory.lastPathComponent
        guard !name.isEmpty, name != "/", name != ".", name != ".." else {
            throw AntigravityPluginInstallerError.invalidTarget(installDirectory.path)
        }
    }

    private func validateBundledSource(_ sourceDir: URL) throws {
        var dirStat = stat()
        guard lstat(sourceDir.path, &dirStat) == 0 else {
            throw AntigravityPluginInstallerError.bundledPluginUnavailable
        }
        if (dirStat.st_mode & S_IFMT) == S_IFLNK {
            throw AntigravityPluginInstallerError.symlinkRejected(path: sourceDir.path)
        }
        guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            throw AntigravityPluginInstallerError.bundledPluginUnavailable
        }

        for relative in Self.requiredRelativeFiles {
            let fileURL = sourceDir.appendingPathComponent(relative, isDirectory: false)
            var st = stat()
            guard lstat(fileURL.path, &st) == 0 else {
                throw AntigravityPluginInstallerError.invalidBundledPlugin(missingFile: relative)
            }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw AntigravityPluginInstallerError.symlinkRejected(path: fileURL.path)
            }
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                throw AntigravityPluginInstallerError.invalidBundledPlugin(missingFile: relative)
            }
        }
    }

    private func ensureNotSymlinkAndDirectoryIfExists(_ url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0 {
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw AntigravityPluginInstallerError.symlinkRejected(path: url.path)
            }
            if fileType != S_IFDIR {
                throw AntigravityPluginInstallerError.invalidTarget("\(url.path) 不是目录")
            }
        }
    }

    private func createDirectoryChainSecurely(_ targetDir: URL) throws {
        var st = stat()
        if lstat(targetDir.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw AntigravityPluginInstallerError.symlinkRejected(path: targetDir.path)
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw AntigravityPluginInstallerError.invalidTarget("\(targetDir.path) 不是目录")
            }
            return
        }

        let parent = targetDir.deletingLastPathComponent()
        if parent.path != targetDir.path {
            try createDirectoryChainSecurely(parent)
        }

        if mkdir(targetDir.path, 0o700) != 0 && errno != EEXIST {
            throw AntigravityPluginInstallerError.ioError(String(cString: strerror(errno)))
        }
        _ = chmod(targetDir.path, 0o700)
    }

    private func copyDirectoryContentsSafely(from sourceDir: URL, to destDir: URL) throws {
        let fm = FileManager.default
        let entryNames: [String]
        do {
            entryNames = try fm.contentsOfDirectory(atPath: sourceDir.path)
        } catch {
            throw AntigravityPluginInstallerError.ioError(error.localizedDescription)
        }

        for name in entryNames {
            if name == ".DS_Store" || name == "node_modules" {
                continue
            }
            let srcURL = sourceDir.appendingPathComponent(name)
            let dstURL = destDir.appendingPathComponent(name)

            var st = stat()
            guard lstat(srcURL.path, &st) == 0 else {
                throw AntigravityPluginInstallerError.ioError(String(cString: strerror(errno)))
            }

            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw AntigravityPluginInstallerError.symlinkRejected(path: srcURL.path)
            } else if fileType == S_IFDIR {
                guard mkdir(dstURL.path, 0o700) == 0 else {
                    throw AntigravityPluginInstallerError.ioError(String(cString: strerror(errno)))
                }
                _ = chmod(dstURL.path, 0o700)
                try copyDirectoryContentsSafely(from: srcURL, to: dstURL)
            } else if fileType == S_IFREG {
                try copyRegularFileSafely(from: srcURL, to: dstURL)
            } else {
                throw AntigravityPluginInstallerError.invalidTarget("不支持的文件类型：\(srcURL.lastPathComponent)")
            }
        }
    }

    private func copyRegularFileSafely(from srcURL: URL, to dstURL: URL) throws {
        let inFD = open(srcURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard inFD >= 0 else {
            let err = errno
            if err == ELOOP {
                throw AntigravityPluginInstallerError.symlinkRejected(path: srcURL.path)
            }
            throw AntigravityPluginInstallerError.ioError(String(cString: strerror(err)))
        }
        defer { _ = close(inFD) }

        var inStat = stat()
        guard fstat(inFD, &inStat) == 0, (inStat.st_mode & S_IFMT) == S_IFREG else {
            throw AntigravityPluginInstallerError.invalidTarget("源文件不是常规文件：\(srcURL.lastPathComponent)")
        }

        let outFD = open(dstURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard outFD >= 0 else {
            throw AntigravityPluginInstallerError.ioError(String(cString: strerror(errno)))
        }
        defer { _ = close(outFD) }

        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let bytesRead = read(inFD, &buffer, buffer.count)
            if bytesRead > 0 {
                var offset = 0
                var remaining = bytesRead
                try buffer.withUnsafeBytes { rawBuf in
                    guard let base = rawBuf.baseAddress else { return }
                    while remaining > 0 {
                        let written = write(outFD, base.advanced(by: offset), remaining)
                        if written > 0 {
                            offset += written
                            remaining -= written
                        } else if written < 0 && errno == EINTR {
                            continue
                        } else {
                            throw AntigravityPluginInstallerError.ioError(String(cString: strerror(errno)))
                        }
                    }
                }
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw AntigravityPluginInstallerError.ioError(String(cString: strerror(errno)))
            }
        }

        _ = fchmod(outFD, 0o600)
    }

    private func readPluginVersion(in directory: URL) -> String? {
        let manifestURL = directory.appendingPathComponent("plugin.json", isDirectory: false)
        guard let data = readRegularFileData(at: manifestURL, maxBytes: Self.maxManifestBytes),
              let manifest = try? JSONDecoder().decode(ManifestVersion.self, from: data),
              let rawVersion = manifest.version?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawVersion.isEmpty else {
            return nil
        }
        return AppVersionComparator.normalize(rawVersion)
    }

    private func isRealDirectory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private func isRealRegularFile(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    private func readRegularFileData(at url: URL, maxBytes: Int64) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= maxBytes else {
            return nil
        }

        var data = Data()
        if st.st_size > 0 {
            data.reserveCapacity(Int(st.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                if Int64(data.count + n) > maxBytes {
                    return nil
                }
                data.append(buffer, count: n)
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return data
    }

    private static func isExecutableRegularFile(atPath path: String) -> Bool {
        var st = stat()
        // Intentionally use stat() (not lstat) because Homebrew/nvm/asdf node paths are commonly symlinks.
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return false
        }
        return access(path, X_OK) == 0
    }
}
