import Darwin
import Foundation

enum UpdateInstallError: Error, Sendable, Equatable {
    case missingChecksums
    case checksumMismatch
    case unpackFailed(exitCode: Int32)
    case appBundleNotFound
    case invalidBundleSymlink
    case bundleIdentifierMismatch(expected: String, actual: String?)
    case codeSignatureInvalid(exitCode: Int32, detail: String)
    case relaunchLaunchFailed(String)

    func localizedMessage(zh: Bool) -> String {
        switch self {
        case .missingChecksums:
            return zh
                ? "未找到有效的 SHA-256 校验和，已中止更新"
                : "Missing valid SHA-256 checksum. Update aborted."
        case .checksumMismatch:
            return zh
                ? "安装包 SHA-256 校验失败，已中止更新"
                : "SHA-256 verification failed. Update aborted."
        case .unpackFailed(let code):
            return zh
                ? "解压安装包失败（退出码 \(code)）"
                : "Failed to unpack update archive (exit code \(code))."
        case .appBundleNotFound:
            return zh
                ? "安装包内未找到 .app 文件"
                : "No .app bundle found in the update archive."
        case .invalidBundleSymlink:
            return zh
                ? "安装包结构异常（检测到非法符号链接），已中止更新"
                : "Invalid update bundle structure (symlink rejected). Update aborted."
        case .bundleIdentifierMismatch(let expected, let actual):
            let got = actual ?? "nil"
            return zh
                ? "安装包 Bundle Identifier 不匹配（预期 \(expected)，实际 \(got)），已中止更新"
                : "Bundle identifier mismatch (expected \(expected), got \(got)). Update aborted."
        case .codeSignatureInvalid(let code, let detail):
            let suffix = detail.isEmpty ? "" : "：\(detail)"
            let enSuffix = detail.isEmpty ? "" : ": \(detail)"
            return zh
                ? "安装包代码签名校验未通过（退出码 \(code)）\(suffix)"
                : "Code signature verification failed (exit code \(code))\(enSuffix)"
        case .relaunchLaunchFailed(let detail):
            return zh
                ? "启动安装重启脚本失败：\(detail)"
                : "Failed to launch update relaunch script: \(detail)"
        }
    }
}

enum UpdateInstaller {
    private static let defaultBundleIdentifier = "com.cassian.antigravity-usage-monitor"

    static func unpackAndVerifyUpdateZip(
        _ zipData: Data,
        expectedBundleIdentifier: String?
    ) throws -> URL {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("aum-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        var succeeded = false
        defer {
            if !succeeded {
                try? fm.removeItem(at: stagingDir)
            }
        }

        let zipFile = stagingDir.appendingPathComponent("update.zip")
        try zipData.write(to: zipFile, options: .atomic)

        let unpackDir = stagingDir.appendingPathComponent("unpacked", isDirectory: true)
        try fm.createDirectory(at: unpackDir, withIntermediateDirectories: true)

        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zipFile.path, unpackDir.path]
        ditto.standardOutput = FileHandle.nullDevice
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            throw UpdateInstallError.unpackFailed(exitCode: ditto.terminationStatus)
        }

        let contents = try fm.contentsOfDirectory(at: unpackDir, includingPropertiesForKeys: nil)
        guard let appBundle = contents.first(where: { $0.pathExtension == "app" }) else {
            throw UpdateInstallError.appBundleNotFound
        }

        // Verify target .app is a real regular directory (never a symlink).
        var bundleStat = stat()
        guard lstat(appBundle.path, &bundleStat) == 0,
              (bundleStat.st_mode & S_IFMT) == S_IFDIR else {
            throw UpdateInstallError.invalidBundleSymlink
        }

        // Verify Info.plist is a regular file and CFBundleIdentifier matches the running app.
        let contentsDir = appBundle.appendingPathComponent("Contents", isDirectory: true)
        var contentsStat = stat()
        guard lstat(contentsDir.path, &contentsStat) == 0,
              (contentsStat.st_mode & S_IFMT) == S_IFDIR else {
            throw UpdateInstallError.invalidBundleSymlink
        }

        let infoPlistURL = contentsDir.appendingPathComponent("Info.plist")
        var plistStat = stat()
        guard lstat(infoPlistURL.path, &plistStat) == 0,
              (plistStat.st_mode & S_IFMT) == S_IFREG else {
            throw UpdateInstallError.invalidBundleSymlink
        }

        let plistData = try Data(contentsOf: infoPlistURL)
        let plistObj = try PropertyListSerialization.propertyList(from: plistData, format: nil)
        let actualBundleID = (plistObj as? [String: Any])?["CFBundleIdentifier"] as? String
        let expectedID = expectedBundleIdentifier ?? defaultBundleIdentifier
        guard actualBundleID == expectedID else {
            throw UpdateInstallError.bundleIdentifierMismatch(expected: expectedID, actual: actualBundleID)
        }

        // Verify code signature strictly before replacing the running app.
        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--verify", "--deep", "--strict", appBundle.path]
        let errPipe = Pipe()
        codesign.standardOutput = FileHandle.nullDevice
        codesign.standardError = errPipe
        try codesign.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        codesign.waitUntilExit()
        guard codesign.terminationStatus == 0 else {
            let detail = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw UpdateInstallError.codeSignatureInvalid(exitCode: codesign.terminationStatus, detail: detail)
        }

        succeeded = true
        return appBundle
    }

    static func launchRelaunchScript(
        replacing target: URL,
        with source: URL,
        currentPID: Int32
    ) throws {
        func shellQuote(_ path: String) -> String {
            "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }

        let stagingRoot = source.deletingLastPathComponent().deletingLastPathComponent()
        let swapToken = UUID().uuidString.lowercased()
        let newTargetPath = "\(target.path).new-\(swapToken)"
        let backupTargetPath = "\(target.path).bak-\(swapToken)"

        let script = """
        #!/bin/zsh
        set -euo pipefail

        PID=\(currentPID)
        TARGET=\(shellQuote(target.path))
        SOURCE=\(shellQuote(source.path))
        STAGING_ROOT=\(shellQuote(stagingRoot.path))
        NEW_TARGET=\(shellQuote(newTargetPath))
        BAK_TARGET=\(shellQuote(backupTargetPath))

        rollback_and_cleanup() {
          if [[ -e "$BAK_TARGET" && ! -e "$TARGET" ]]; then
            /bin/mv "$BAK_TARGET" "$TARGET" || true
          fi
          /bin/rm -rf "$NEW_TARGET" "$STAGING_ROOT" || true
          /bin/rm -f "$0" || true
        }
        trap rollback_and_cleanup ERR

        # Wait up to 30 seconds for the running app process to exit cleanly.
        WAITED=0
        while /bin/kill -0 "$PID" 2>/dev/null; do
          if (( WAITED >= 150 )); then
            /bin/rm -rf "$STAGING_ROOT" || true
            /bin/rm -f "$0" || true
            exit 1
          fi
          /bin/sleep 0.2
          WAITED=$((WAITED + 1))
        done

        /bin/rm -rf "$NEW_TARGET" "$BAK_TARGET"
        /usr/bin/ditto "$SOURCE" "$NEW_TARGET"
        /usr/bin/xattr -dr com.apple.quarantine "$NEW_TARGET" 2>/dev/null || true

        # Atomic two-step swap with automatic rollback on failure.
        /bin/mv "$TARGET" "$BAK_TARGET"
        /bin/mv "$NEW_TARGET" "$TARGET"

        trap - ERR
        /bin/rm -rf "$BAK_TARGET" "$STAGING_ROOT" || true
        /usr/bin/open "$TARGET" || true
        /bin/rm -f "$0" || true
        """

        let fm = FileManager.default
        let scriptFile = fm.temporaryDirectory
            .appendingPathComponent("aum-relaunch-\(swapToken).zsh")

        do {
            try Data(script.utf8).write(to: scriptFile, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptFile.path)

            let runner = Process()
            runner.executableURL = URL(fileURLWithPath: "/bin/zsh")
            runner.arguments = ["-c", "nohup /bin/zsh \(shellQuote(scriptFile.path)) >/dev/null 2>&1 &"]
            runner.standardOutput = FileHandle.nullDevice
            runner.standardError = FileHandle.nullDevice
            try runner.run()
            runner.waitUntilExit()
            guard runner.terminationStatus == 0 else {
                throw UpdateInstallError.relaunchLaunchFailed("exit code \(runner.terminationStatus)")
            }
        } catch {
            try? fm.removeItem(at: scriptFile)
            try? fm.removeItem(at: stagingRoot)
            if let installError = error as? UpdateInstallError {
                throw installError
            }
            throw UpdateInstallError.relaunchLaunchFailed(error.localizedDescription)
        }
    }
}
