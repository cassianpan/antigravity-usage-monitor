import Darwin
import Foundation

/// POSIX path-safety helpers enforcing symlink-free traversal across every directory segment
/// (allowing only Darwin root-owned `/var`, `/tmp`, `/etc` -> `/private/...` system symlinks).
public enum PathSafety {
    /// Normalizes well-known Darwin root-owned system symlinks (`/var`, `/tmp`, `/etc`)
    /// so subsequent traversal strictly refuses every symlink via `O_NOFOLLOW`.
    public static func canonicalSystemPrefixPath(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }

        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        let systemPrefixes = ["/var", "/tmp", "/etc"]
        for prefix in systemPrefixes {
            if standardized == prefix || standardized.hasPrefix(prefix + "/") {
                var st = stat()
                if lstat(prefix, &st) == 0,
                   (st.st_mode & S_IFMT) == S_IFLNK,
                   st.st_uid == 0 {
                    let suffix = String(standardized.dropFirst(prefix.count))
                    return "/private" + prefix + suffix
                }
            }
        }
        return standardized
    }

    /// Splits a normalized absolute path into relative path components (rejecting empty / `.` / `..`).
    public static func pathComponents(of normalizedPath: String) -> [String]? {
        guard normalizedPath.hasPrefix("/") else { return nil }
        if normalizedPath == "/" { return [] }
        let parts = normalizedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for p in parts where p == "." || p == ".." {
            return nil
        }
        return parts
    }

    public enum OpenDirOutcome {
        case opened(Int32)
        case missing
        case unsafeOrInvalid
    }

    /// Walks from `/` using `openat(..., O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)` so no
    /// directory segment along the chain can be a symlink. Caller owns the returned file descriptor.
    public static func openDirectoryNoFollow(atPath rawPath: String) -> OpenDirOutcome {
        guard let canonical = canonicalSystemPrefixPath(rawPath),
              let components = pathComponents(of: canonical) else {
            return .unsafeOrInvalid
        }

        var curFD = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard curFD >= 0 else { return .unsafeOrInvalid }

        for comp in components {
            let nextFD = Darwin.openat(curFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let err = errno
            _ = Darwin.close(curFD)
            if nextFD < 0 {
                if err == ENOENT {
                    return .missing
                }
                return .unsafeOrInvalid
            }
            curFD = nextFD
        }
        return .opened(curFD)
    }

    /// Walks from `/` creating missing directories with `mkdirat(..., 0o700)` and opening every
    /// segment via `O_NOFOLLOW | O_DIRECTORY` so no ancestor or leaf can be a symlink.
    public static func openOrCreatePrivateDirectoryNoFollow(atPath rawPath: String) -> Int32? {
        guard let canonical = canonicalSystemPrefixPath(rawPath),
              let components = pathComponents(of: canonical) else {
            return nil
        }

        var curFD = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard curFD >= 0 else { return nil }

        for comp in components {
            var nextFD = Darwin.openat(curFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if nextFD < 0 && errno == ENOENT {
                if Darwin.mkdirat(curFD, comp, 0o700) == 0 || errno == EEXIST {
                    nextFD = Darwin.openat(curFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
            }
            _ = Darwin.close(curFD)
            guard nextFD >= 0 else { return nil }
            curFD = nextFD
        }
        _ = Darwin.fchmod(curFD, 0o700)
        return curFD
    }

    /// Opens a direct child directory under an already-verified parent directory descriptor without following symlinks.
    public static func openChildDirectoryNoFollow(parentFD: Int32, name: String) -> Int32? {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return nil }
        let fd = Darwin.openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        return fd >= 0 ? fd : nil
    }

    /// Opens a direct child regular file under an already-verified parent directory descriptor without following symlinks.
    public static func openChildRegularFileNoFollow(parentFD: Int32, name: String) -> (fd: Int32, st: stat)? {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return nil }
        let fd = Darwin.openat(parentFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            _ = Darwin.close(fd)
            return nil
        }
        return (fd, st)
    }

    /// Verifies that an existing directory and every ancestor along its path is a real directory (no symlinks).
    public static func isExistingDirectorySymlinkFree(atPath rawPath: String) -> Bool {
        switch openDirectoryNoFollow(atPath: rawPath) {
        case .opened(let fd):
            _ = Darwin.close(fd)
            return true
        case .missing, .unsafeOrInvalid:
            return false
        }
    }

    /// Verifies that every existing ancestor/leaf component along `rawPath` is a symlink-free
    /// real directory while permitting missing trailing components (`ENOENT`), so temporarily
    /// unavailable external roots stay preserved in persisted configuration.
    public static func isDirectoryPathSymlinkFreeAllowingMissing(atPath rawPath: String) -> Bool {
        switch openDirectoryNoFollow(atPath: rawPath) {
        case .opened(let fd):
            _ = Darwin.close(fd)
            return true
        case .missing:
            return true
        case .unsafeOrInvalid:
            return false
        }
    }

    /// Verifies that a file (and all of its ancestor directories) contains zero symlinks.
    /// Returns false if missing or if any segment is a symlink/non-regular file.
    public static func isRegularFileSymlinkFree(atPath rawPath: String) -> Bool {
        guard let canonical = canonicalSystemPrefixPath(rawPath) else { return false }
        let url = URL(fileURLWithPath: canonical)
        let parentPath = url.deletingLastPathComponent().path
        let leafName = url.lastPathComponent
        guard !leafName.isEmpty, leafName != ".", leafName != ".." else { return false }
        guard case .opened(let dirFD) = openDirectoryNoFollow(atPath: parentPath) else {
            return false
        }
        defer { _ = Darwin.close(dirFD) }
        var st = stat()
        guard Darwin.fstatat(dirFD, leafName, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            return false
        }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    /// Verifies that a file's ancestor directories contain zero symlinks, and if the file (or optional `-wal`/`-shm`/`-journal` sidecars)
    /// exists, it is a regular non-symlink file.
    public static func isDatabasePathSymlinkFree(atPath rawPath: String) -> Bool {
        databaseFileSignature(atPath: rawPath) != nil
    }

    /// Atomically verifies ancestor directories + main DB + `-wal`/`-shm`/`-journal` sidecars contain zero symlinks,
    /// and returns a compact `ino:size:mtime` signature covering all four files (or `nil` if missing or symlink-unsafe).
    public static func databaseFileSignature(atPath rawPath: String) -> String? {
        guard let canonical = canonicalSystemPrefixPath(rawPath) else { return nil }
        let url = URL(fileURLWithPath: canonical)
        let parentPath = url.deletingLastPathComponent().path
        let leafName = url.lastPathComponent
        guard !leafName.isEmpty, leafName != ".", leafName != ".." else { return nil }
        guard case .opened(let dirFD) = openDirectoryNoFollow(atPath: parentPath) else {
            return nil
        }
        defer { _ = Darwin.close(dirFD) }

        var st = stat()
        guard Darwin.fstatat(dirFD, leafName, &st, AT_SYMLINK_NOFOLLOW) == 0,
              (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        var parts: [String] = [
            "\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
        ]
        for sidecar in [leafName + "-wal", leafName + "-shm", leafName + "-journal"] {
            var sidecarSt = stat()
            if Darwin.fstatat(dirFD, sidecar, &sidecarSt, AT_SYMLINK_NOFOLLOW) == 0 {
                guard (sidecarSt.st_mode & S_IFMT) == S_IFREG else {
                    return nil
                }
                parts.append("\(sidecarSt.st_ino):\(sidecarSt.st_size):\(sidecarSt.st_mtimespec.tv_sec).\(sidecarSt.st_mtimespec.tv_nsec)")
            } else if errno == ENOENT {
                parts.append("-")
            } else {
                return nil
            }
        }
        return parts.joined(separator: "|")
    }
}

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
/// used by `UsageLedger`, `QuotaEstimator`, `ExternalSourceStore`, and `SourceAttributionStore`.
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
        let parentPath = fileURL.deletingLastPathComponent().path
        let leafName = fileURL.lastPathComponent
        guard !leafName.isEmpty, leafName != ".", leafName != ".." else {
            return .unreadable
        }

        let dirFD: Int32
        switch PathSafety.openDirectoryNoFollow(atPath: parentPath) {
        case .opened(let fd):
            dirFD = fd
        case .missing:
            return .empty
        case .unsafeOrInvalid:
            return .unreadable
        }
        defer { _ = Darwin.close(dirFD) }

        let fd = Darwin.openat(dirFD, leafName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT {
                return .empty
            }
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
        // back it up before rebuilding using the verified parent directory descriptor.
        backupCorruptFile(dirFD: dirFD, leafName: leafName, now: now)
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

    /// Atomically writes `data` to `fileURL` with `0700` parent dirs (symlink-free) and `0600` temp file
    /// (`openat` with `O_CREAT | O_EXCL | O_NOFOLLOW`) followed by `renameat(2)`.
    @discardableResult
    static func saveData(_ data: Data, to fileURL: URL) -> Bool {
        let parentPath = fileURL.deletingLastPathComponent().path
        let leafName = fileURL.lastPathComponent
        guard !leafName.isEmpty, leafName != ".", leafName != ".." else {
            return false
        }

        guard let dirFD = PathSafety.openOrCreatePrivateDirectoryNoFollow(atPath: parentPath) else {
            return false
        }
        defer { _ = Darwin.close(dirFD) }

        // Refuse to write over a symlink target.
        var targetSt = stat()
        if Darwin.fstatat(dirFD, leafName, &targetSt, AT_SYMLINK_NOFOLLOW) == 0,
           (targetSt.st_mode & S_IFMT) == S_IFLNK {
            return false
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        var fd: Int32 = -1
        var tmpName = ""

        for _ in 0..<4 {
            let candidate = ".\(leafName).tmp-\(pid)-\(UUID().uuidString)"
            let opened = Darwin.openat(dirFD, candidate, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if opened >= 0 {
                fd = opened
                tmpName = candidate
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
            _ = Darwin.unlinkat(dirFD, tmpName, 0)
            return false
        }

        // Re-verify target is not a symlink immediately before atomic renameat.
        if Darwin.fstatat(dirFD, leafName, &targetSt, AT_SYMLINK_NOFOLLOW) == 0,
           (targetSt.st_mode & S_IFMT) == S_IFLNK {
            _ = Darwin.unlinkat(dirFD, tmpName, 0)
            return false
        }

        guard Darwin.renameat(dirFD, tmpName, dirFD, leafName) == 0 else {
            _ = Darwin.unlinkat(dirFD, tmpName, 0)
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

    private static func backupCorruptFile(dirFD: Int32, leafName: String, now: Date) {
        var st = stat()
        guard Darwin.fstatat(dirFD, leafName, &st, AT_SYMLINK_NOFOLLOW) == 0,
              (st.st_mode & S_IFMT) == S_IFREG else {
            return
        }
        let rawEpoch = now.timeIntervalSince1970
        let ts = rawEpoch.isFinite ? Int(rawEpoch) : 0
        let primary = "\(leafName).corrupt-\(ts).bak"
        var probe = stat()
        if Darwin.fstatat(dirFD, primary, &probe, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT {
            _ = Darwin.renameat(dirFD, leafName, dirFD, primary)
            return
        }
        let fallback = "\(leafName).corrupt-\(ts)-\(UUID().uuidString.prefix(6)).bak"
        _ = Darwin.renameat(dirFD, leafName, dirFD, fallback)
    }
}
