import Darwin
import Foundation

protocol VersionedJSONPayload: Codable, Sendable {
    var version: Int { get }
}

enum VersionedJSONLoadResult<Payload: Sendable>: Sendable {
    /// File does not exist yet or was corrupt (already backed up to `.corrupt-<ts>.bak`).
    case empty
    /// File decoded cleanly at the supported schema version.
    case loaded(Payload)
    /// File has a higher schema version than supported; callers must keep disk read-only.
    case futureVersion
    /// File is a symlink, non-regular file, or hit a transient read I/O error; callers must not overwrite disk.
    case unreadable
}

/// Shared versioned, symlink-safe, atomic `0600` JSON file persistence helper
/// used by `UsageLedger`, `QuotaEstimator`, and `SafetyAuditMonitor`.
enum VersionedJSONFileStore {
    private struct VersionProbe: Decodable {
        let version: Int
    }

    static func load<Payload: VersionedJSONPayload>(
        from fileURL: URL,
        supportedVersion: Int = 1,
        now: Date = Date(),
        dateDecodingStrategy: JSONDecoder.DateDecodingStrategy = .iso8601
    ) -> VersionedJSONLoadResult<Payload> {
        let path = fileURL.path
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT {
                return .empty
            }
            // ELOOP (symlink), EACCES, EMFILE, etc. -> do not overwrite existing file.
            return .unreadable
        }

        let data: Data?
        do {
            defer { _ = Darwin.close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                return .unreadable
            }
            data = readAll(fd: fd, expectedSize: st.st_size)
        }

        guard let data else {
            return .unreadable
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = dateDecodingStrategy

        if let decoded = try? decoder.decode(Payload.self, from: data) {
            if decoded.version == supportedVersion {
                return .loaded(decoded)
            }
            if decoded.version > supportedVersion {
                return .futureVersion
            }
        } else if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data),
                  probe.version > supportedVersion {
            return .futureVersion
        }

        // File exists as a regular file but contains corrupt JSON or an incompatible older schema:
        // back it up before rebuilding.
        backupCorruptFile(at: fileURL, now: now)
        return .empty
    }

    static func encode<Payload: Encodable>(
        _ payload: Payload,
        dateEncodingStrategy: JSONEncoder.DateEncodingStrategy = .iso8601
    ) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = dateEncodingStrategy
        return try? encoder.encode(payload)
    }

    /// Atomically writes `data` to `fileURL` with `0700` parent dir and `0600` temp file (`O_CREAT | O_EXCL | O_NOFOLLOW`)
    /// followed by `rename(2)`, eliminating both the post-write permission window and symlink TOCTOU.
    @discardableResult
    static func saveData(_ data: Data, to fileURL: URL) -> Bool {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var dirSt = stat()
        if lstat(dir.path, &dirSt) == 0 && (dirSt.st_mode & S_IFMT) == S_IFDIR {
            _ = chmod(dir.path, 0o700)
        }

        // Refuse to write over a symlink target.
        var targetSt = stat()
        if lstat(fileURL.path, &targetSt) == 0 && (targetSt.st_mode & S_IFMT) == S_IFLNK {
            return false
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        let baseName = fileURL.lastPathComponent
        var fd: Int32 = -1
        var tmpPath = ""

        for _ in 0..<4 {
            let candidate = dir.appendingPathComponent(".\(baseName).tmp-\(pid)-\(UUID().uuidString)", isDirectory: false).path
            let opened = Darwin.open(candidate, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if opened >= 0 {
                fd = opened
                tmpPath = candidate
                break
            }
            if errno != EEXIST {
                return false
            }
        }

        guard fd >= 0 else { return false }

        let wroteAll = writeAll(fd: fd, data: data)
        let chmodOK = wroteAll && (fchmod(fd, 0o600) == 0)
        let closeOK = (Darwin.close(fd) == 0)

        guard wroteAll && chmodOK && closeOK else {
            _ = Darwin.unlink(tmpPath)
            return false
        }

        // Re-verify target is not a symlink immediately before atomic rename.
        if lstat(fileURL.path, &targetSt) == 0 && (targetSt.st_mode & S_IFMT) == S_IFLNK {
            _ = Darwin.unlink(tmpPath)
            return false
        }

        guard Darwin.rename(tmpPath, fileURL.path) == 0 else {
            _ = Darwin.unlink(tmpPath)
            return false
        }

        return true
    }

    // MARK: - Low-Level POSIX & Fingerprinting Helpers

    static func fnv1a64(_ bytes: some Sequence<UInt8>) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    static func preadBytes(fd: Int32, offset: off_t, maxCount: Int) -> Data? {
        guard maxCount > 0 else { return Data() }
        var buf = [UInt8](repeating: 0, count: maxCount)
        var totalRead = 0
        while totalRead < maxCount {
            let n = buf.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.pread(fd, base.advanced(by: totalRead), maxCount - totalRead, offset + off_t(totalRead))
            }
            if n > 0 {
                totalRead += n
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return Data(buf.prefix(totalRead))
    }

    static func readAll(fd: Int32, expectedSize: off_t = 0) -> Data? {
        var result = Data()
        if expectedSize > 0 && expectedSize < 64 * 1024 * 1024 {
            result.reserveCapacity(Int(expectedSize))
        }
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, raw.count)
            }
            if n > 0 {
                result.append(chunk, count: n)
            } else if n == 0 {
                return result
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
    }

    private static func writeAll(fd: Int32, data: Data) -> Bool {
        if data.isEmpty { return true }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    private static func backupCorruptFile(at fileURL: URL, now: Date) {
        var st = stat()
        guard lstat(fileURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return
        }
        let rawEpoch = now.timeIntervalSince1970
        let ts = rawEpoch.isFinite ? Int(rawEpoch) : 0
        let fm = FileManager.default
        let primary = URL(fileURLWithPath: "\(fileURL.path).corrupt-\(ts).bak")
        if !fm.fileExists(atPath: primary.path) {
            try? fm.moveItem(at: fileURL, to: primary)
            return
        }
        let fallback = URL(fileURLWithPath: "\(fileURL.path).corrupt-\(ts)-\(UUID().uuidString.prefix(6)).bak")
        try? fm.moveItem(at: fileURL, to: fallback)
    }
}
