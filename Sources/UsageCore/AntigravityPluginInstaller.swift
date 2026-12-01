import Darwin
import Foundation

public struct AntigravityPluginStatus: Sendable, Equatable {
    public let isInstalled: Bool
    public let installedVersion: String?
    public let bundledVersion: String?
    public let isBundledAvailable: Bool
    public let needsUpdate: Bool
    public let nodeAvailable: Bool
    public let installPath: String

    public init(
        isInstalled: Bool,
        installedVersion: String?,
        bundledVersion: String?,
        isBundledAvailable: Bool,
        needsUpdate: Bool,
        nodeAvailable: Bool,
        installPath: String
    ) {
        self.isInstalled = isInstalled
        self.installedVersion = installedVersion
        self.bundledVersion = bundledVersion
        self.isBundledAvailable = isBundledAvailable
        self.needsUpdate = needsUpdate
        self.nodeAvailable = nodeAvailable
        self.installPath = installPath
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
    private let renameOperation: @Sendable (String, String) -> Int32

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
        self.nodeDetector = { Self.locateNodeBinary() != nil }
        self.renameOperation = { oldPath, newPath in Darwin.rename(oldPath, newPath) }
    }

    internal init(
        installDirectory: URL,
        bundledSourceDirectory: URL?,
        pluginDataDirectories: [URL]? = nil,
        nodeDetector: @escaping @Sendable () -> Bool,
        renameOperation: @escaping @Sendable (String, String) -> Int32 = { Darwin.rename($0, $1) }
    ) {
        let standardizedInstall = installDirectory.standardizedFileURL
        self.installDirectory = standardizedInstall
        self.bundledSourceDirectory = bundledSourceDirectory?.standardizedFileURL
        self.pluginDataDirectories = (pluginDataDirectories ?? Self.derivePluginDataDirectories(from: standardizedInstall))
            .map(\.standardizedFileURL)
        self.nodeDetector = nodeDetector
        self.renameOperation = renameOperation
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

        return AntigravityPluginStatus(
            isInstalled: isInstalled,
            installedVersion: installedVersion,
            bundledVersion: bundledVersion,
            isBundledAvailable: bundledAvailable,
            needsUpdate: needsUpdate,
            nodeAvailable: nodeDetector(),
            installPath: installDirectory.path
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

    /// Searches common macOS Node.js locations and the current `PATH` for an executable `node` binary.
    public static func locateNodeBinary(
        environmentPath: String? = ProcessInfo.processInfo.environment["PATH"],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraSearchPaths: [String] = []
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
                appendCandidate(URL(fileURLWithPath: clean, isDirectory: true).appendingPathComponent("node").path)
            }
        }

        let commonPaths = [
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            "/usr/bin/node",
            homeDirectory.appendingPathComponent(".volta/bin/node").path,
            homeDirectory.appendingPathComponent(".fnm/current/bin/node").path,
            homeDirectory.appendingPathComponent(".asdf/shims/node").path,
            homeDirectory.appendingPathComponent(".nodenv/shims/node").path,
            homeDirectory.appendingPathComponent(".local/bin/node").path,
        ]
        for path in commonPaths {
            appendCandidate(path)
        }

        // Also check nvm-managed Node.js installations when launched from Finder without shell PATH.
        let nvmVersionsDir = homeDirectory.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmVersionsDir.path) {
            for version in versions.sorted().reversed() {
                appendCandidate(
                    nvmVersionsDir
                        .appendingPathComponent(version, isDirectory: true)
                        .appendingPathComponent("bin/node", isDirectory: false)
                        .path
                )
            }
        }

        for path in candidates {
            if isExecutableRegularFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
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
