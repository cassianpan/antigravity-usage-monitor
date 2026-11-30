import Darwin
import Foundation

public enum BridgeStatus: Sendable, Equatable {
    case notInstalled(existingCommand: String?)
    case installedDirect
    case installedChained(originalCommand: String)

    public var isInstalled: Bool {
        switch self {
        case .notInstalled: return false
        case .installedDirect, .installedChained: return true
        }
    }
}

public enum BridgeInstallerError: Error, LocalizedError, Sendable {
    case invalidSettingsJSON(String)
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSettingsJSON(let detail):
            return "settings.json 格式无效：\(detail)"
        case .ioError(let detail):
            return "读写桥接配置失败：\(detail)"
        }
    }
}

public struct StatusLineBridgeInstaller: Sendable {
    private static let maxSettingsBytes: Int64 = 4 * 1024 * 1024
    public let cliConfigDirectory: URL

    public init(cliConfigDirectory: URL = StatusLineBridgeInstaller.defaultCLIConfigDirectory) {
        self.cliConfigDirectory = cliConfigDirectory
    }

    public static var defaultCLIConfigDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
    }

    public var settingsURL: URL {
        cliConfigDirectory.appendingPathComponent("settings.json", isDirectory: false)
    }

    public var backupSettingsURL: URL {
        cliConfigDirectory.appendingPathComponent("settings.json.usage-monitor.bak", isDirectory: false)
    }

    public var bridgeScriptURL: URL {
        cliConfigDirectory.appendingPathComponent("usage-monitor-statusline.sh", isDirectory: false)
    }

    public var snapshotURL: URL {
        cliConfigDirectory.appendingPathComponent("usage-monitor-snapshot.json", isDirectory: false)
    }

    public var metadataURL: URL {
        cliConfigDirectory.appendingPathComponent("usage-monitor-bridge.json", isDirectory: false)
    }

    private struct BridgeMetadata: Codable {
        let hadPreviousStatusLine: Bool
        let previousCommand: String?
        let previousType: String?
        let previousPadding: Int?
        let previousEnabled: Bool?
        let previousStackWithDefault: Bool?
        let previousStatusLineJSON: Data?
    }

    public func status() -> BridgeStatus {
        guard let root = try? readSettingsObject(),
              let statusLine = root["statusLine"] as? [String: Any],
              let command = statusLine["command"] as? String else {
            return .notInstalled(existingCommand: nil)
        }

        let expandedCommand = (command as NSString).expandingTildeInPath
        if expandedCommand == bridgeScriptURL.path || command == bridgeScriptURL.path {
            if let meta = readMetadata(), let previous = meta.previousCommand, !previous.isEmpty {
                return .installedChained(originalCommand: previous)
            }
            return .installedDirect
        }

        return .notInstalled(existingCommand: command)
    }

    @discardableResult
    public func install() throws -> BridgeStatus {
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: cliConfigDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw BridgeInstallerError.ioError(error.localizedDescription)
        }

        try ensureNotSymlink(settingsURL)
        try ensureNotSymlink(backupSettingsURL)
        try ensureNotSymlink(bridgeScriptURL)
        try ensureNotSymlink(metadataURL)

        var root: [String: Any]
        var settingsStat = stat()
        if lstat(settingsURL.path, &settingsStat) == 0 {
            let rawSettings = try readRegularFileData(at: settingsURL)
            guard let parsed = try? JSONSerialization.jsonObject(with: rawSettings) as? [String: Any] else {
                throw BridgeInstallerError.invalidSettingsJSON("根节点必须是 JSON 对象")
            }
            root = parsed

            // Only create backup on first install or when .bak does not exist yet; never overwrite original .bak.
            var bakStat = stat()
            let bakExists = (lstat(backupSettingsURL.path, &bakStat) == 0)
            if !bakExists {
                do {
                    try writePrivateFile(rawSettings, to: backupSettingsURL, permissions: 0o600)
                } catch let err as BridgeInstallerError {
                    throw err
                } catch {
                    throw BridgeInstallerError.ioError("备份 settings.json 失败：\(error.localizedDescription)")
                }
            }
        } else {
            root = [:]
        }

        let existingStatusLine = root["statusLine"] as? [String: Any]
        let existingCommand = existingStatusLine?["command"] as? String
        let expandedExisting = existingCommand.map { ($0 as NSString).expandingTildeInPath }

        let chainedCommand: String?
        if expandedExisting == bridgeScriptURL.path {
            // Re-install idempotently, preserving previously recorded metadata.
            chainedCommand = readMetadata()?.previousCommand
        } else {
            let previousJSON: Data?
            if let existingStatusLine {
                previousJSON = try? JSONSerialization.data(withJSONObject: existingStatusLine, options: [.sortedKeys])
            } else {
                previousJSON = nil
            }
            let meta = BridgeMetadata(
                hadPreviousStatusLine: existingStatusLine != nil,
                previousCommand: existingCommand,
                previousType: existingStatusLine?["type"] as? String,
                previousPadding: existingStatusLine?["padding"] as? Int,
                previousEnabled: existingStatusLine?["enabled"] as? Bool,
                previousStackWithDefault: existingStatusLine?["stack_with_default"] as? Bool,
                previousStatusLineJSON: previousJSON
            )
            try writeMetadata(meta)
            chainedCommand = existingCommand
        }

        try writeBridgeScript(chainedCommand: chainedCommand)

        var newStatusLine: [String: Any] = existingStatusLine ?? [:]
        newStatusLine["type"] = "command"
        newStatusLine["command"] = bridgeScriptURL.path
        newStatusLine["enabled"] = true

        if let existingPadding = existingStatusLine?["padding"] as? Int {
            newStatusLine["padding"] = existingPadding
        }

        if let chainedCommand, !chainedCommand.isEmpty {
            // Preserve user's original stacking preference when chaining their custom script.
            if let existingStack = existingStatusLine?["stack_with_default"] as? Bool {
                newStatusLine["stack_with_default"] = existingStack
            }
        } else {
            // Keep the built-in CLI status line visible when no custom script existed.
            newStatusLine["stack_with_default"] = true
        }

        root["statusLine"] = newStatusLine
        try writeSettingsObject(root)

        if let chainedCommand, !chainedCommand.isEmpty {
            return .installedChained(originalCommand: chainedCommand)
        }
        return .installedDirect
    }

    public func uninstall() throws {
        let fm = FileManager.default
        try ensureNotSymlink(settingsURL)
        try ensureNotSymlink(bridgeScriptURL)
        try ensureNotSymlink(metadataURL)

        var settingsStat = stat()
        if lstat(settingsURL.path, &settingsStat) == 0 {
            var root = try readSettingsObject()
            if let meta = readMetadata() {
                if meta.hadPreviousStatusLine {
                    if let rawJSON = meta.previousStatusLineJSON,
                       let restoredObj = try? JSONSerialization.jsonObject(with: rawJSON) as? [String: Any] {
                        root["statusLine"] = restoredObj
                    } else {
                        var restored: [String: Any] = [:]
                        if let cmd = meta.previousCommand { restored["command"] = cmd }
                        if let type = meta.previousType { restored["type"] = type }
                        if let padding = meta.previousPadding { restored["padding"] = padding }
                        if let enabled = meta.previousEnabled { restored["enabled"] = enabled }
                        if let stack = meta.previousStackWithDefault { restored["stack_with_default"] = stack }
                        root["statusLine"] = restored
                    }
                } else {
                    root.removeValue(forKey: "statusLine")
                }
                try writeSettingsObject(root)
            } else if let current = root["statusLine"] as? [String: Any],
                      let cmd = current["command"] as? String,
                      (cmd as NSString).expandingTildeInPath == bridgeScriptURL.path {
                root.removeValue(forKey: "statusLine")
                try writeSettingsObject(root)
            }
        }

        if fm.fileExists(atPath: bridgeScriptURL.path) {
            try? fm.removeItem(at: bridgeScriptURL)
        }
        if fm.fileExists(atPath: metadataURL.path) {
            try? fm.removeItem(at: metadataURL)
        }
    }

    private func writeBridgeScript(chainedCommand: String?) throws {
        let escapedSnapshot = shellSingleQuote(snapshotURL.path)
        var lines: [String] = [
            "#!/bin/sh",
            "# Managed by Antigravity Usage Monitor (safe statusLine bridge; always exits 0).",
            "umask 077",
            "SNAPSHOT=\(escapedSnapshot)",
            "TMP_FILE=$(/usr/bin/mktemp \"${SNAPSHOT}.tmp.XXXXXX\" 2>/dev/null) || TMP_FILE=\"\"",
            "if [ -n \"$TMP_FILE\" ] && cat > \"$TMP_FILE\" 2>/dev/null; then",
        ]

        if let chainedCommand, !chainedCommand.isEmpty {
            let escapedOriginal = shellSingleQuote(chainedCommand)
            lines.append("    /bin/sh -c \(escapedOriginal) < \"$TMP_FILE\" || true")
        }
        lines.append("    mv -f \"$TMP_FILE\" \"$SNAPSHOT\" 2>/dev/null || rm -f \"$TMP_FILE\" 2>/dev/null || true")
        lines.append("elif [ -n \"$TMP_FILE\" ]; then")
        lines.append("    rm -f \"$TMP_FILE\" 2>/dev/null || true")
        lines.append("fi")
        lines.append("exit 0")

        let content = lines.joined(separator: "\n") + "\n"
        do {
            try writePrivateFile(Data(content.utf8), to: bridgeScriptURL, permissions: 0o700)
        } catch let err as BridgeInstallerError {
            throw err
        } catch {
            throw BridgeInstallerError.ioError("写入桥接脚本失败：\(error.localizedDescription)")
        }
    }

    private func ensureNotSymlink(_ url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw BridgeInstallerError.ioError("拒绝操作符号链接：\(url.lastPathComponent)")
        }
    }

    private func readRegularFileData(at url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let err = errno
            if err == ELOOP {
                throw BridgeInstallerError.ioError("拒绝读取符号链接：\(url.lastPathComponent)")
            }
            throw BridgeInstallerError.ioError(String(cString: strerror(err)))
        }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw BridgeInstallerError.ioError(String(cString: strerror(errno)))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw BridgeInstallerError.ioError("目标不是常规文件：\(url.lastPathComponent)")
        }
        guard st.st_size >= 0 && st.st_size <= Self.maxSettingsBytes else {
            throw BridgeInstallerError.ioError("文件大小超出限制：\(url.lastPathComponent)")
        }

        var data = Data()
        if st.st_size > 0 {
            data.reserveCapacity(Int(st.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                if Int64(data.count + n) > Self.maxSettingsBytes {
                    throw BridgeInstallerError.ioError("文件大小超出限制：\(url.lastPathComponent)")
                }
                data.append(buffer, count: n)
            } else if n == 0 {
                break
            } else {
                if errno == EINTR { continue }
                throw BridgeInstallerError.ioError(String(cString: strerror(errno)))
            }
        }
        return data
    }

    private func writePrivateFile(_ data: Data, to url: URL, permissions: mode_t) throws {
        try ensureNotSymlink(url)
        let dir = url.deletingLastPathComponent()
        let tmpName = ".\(url.lastPathComponent).tmp.\(getpid()).\(UUID().uuidString)"
        let tmpURL = dir.appendingPathComponent(tmpName, isDirectory: false)
        let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, permissions)
        guard fd >= 0 else {
            throw BridgeInstallerError.ioError(String(cString: strerror(errno)))
        }

        var writeOK = false
        defer {
            _ = close(fd)
            if !writeOK {
                _ = unlink(tmpURL.path)
            }
        }

        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var remaining = rawBuf.count
            var offset = 0
            while remaining > 0 {
                let written = write(fd, base.advanced(by: offset), remaining)
                if written > 0 {
                    offset += written
                    remaining -= written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    throw BridgeInstallerError.ioError(String(cString: strerror(errno)))
                }
            }
        }
        // Ensure exact mode regardless of process umask.
        _ = fchmod(fd, permissions)
        writeOK = true

        guard rename(tmpURL.path, url.path) == 0 else {
            let err = errno
            _ = unlink(tmpURL.path)
            throw BridgeInstallerError.ioError(String(cString: strerror(err)))
        }
    }

    private func readSettingsObject() throws -> [String: Any] {
        let data = try readRegularFileData(at: settingsURL)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BridgeInstallerError.invalidSettingsJSON("根节点必须是 JSON 对象")
        }
        return object
    }

    private func writeSettingsObject(_ object: [String: Any]) throws {
        do {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            try writePrivateFile(data, to: settingsURL, permissions: 0o600)
        } catch let err as BridgeInstallerError {
            throw err
        } catch {
            throw BridgeInstallerError.ioError("写入 settings.json 失败：\(error.localizedDescription)")
        }
    }

    private func readMetadata() -> BridgeMetadata? {
        guard let data = try? readRegularFileData(at: metadataURL) else { return nil }
        return try? JSONDecoder().decode(BridgeMetadata.self, from: data)
    }

    private func writeMetadata(_ metadata: BridgeMetadata) throws {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(metadata)
            try writePrivateFile(data, to: metadataURL, permissions: 0o600)
        } catch let err as BridgeInstallerError {
            throw err
        } catch {
            throw BridgeInstallerError.ioError("写入桥接元数据失败：\(error.localizedDescription)")
        }
    }

    private func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
