import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

export interface VersionedPayload {
  version: number;
}

export type VersionedLoadResult<T> =
  | { kind: 'empty' }
  | { kind: 'loaded'; data: T }
  | { kind: 'futureVersion' }
  | { kind: 'unreadable' };

const O_NOFOLLOW = fs.constants.O_NOFOLLOW ?? 0;

/**
 * Checks whether a path is a symlink via lstat without following it.
 */
export function isSymlink(filePath: string): boolean {
  try {
    return fs.lstatSync(filePath).isSymbolicLink();
  } catch {
    return false;
  }
}

export function normalizeDarwinSystemPrefix(
  targetPath: string,
  platform: NodeJS.Platform = process.platform,
): string {
  const normalized = path.posix.normalize(targetPath);
  if (platform !== 'darwin' || process.platform !== 'darwin') return normalized;
  for (const prefix of ['/var', '/tmp', '/etc']) {
    if (normalized === prefix || normalized.startsWith(`${prefix}/`)) {
      try {
        const lst = fs.lstatSync(prefix);
        if (lst.isSymbolicLink() && lst.uid === 0) {
          return `/private${prefix}${normalized.slice(prefix.length)}`;
        }
      } catch {
        // ignore
      }
    }
  }
  return normalized;
}

/**
 * Verifies that every ancestor segment (and optionally the target itself) is free of symlinks
 * and Windows directory junctions. Allows Darwin root-owned `/var`, `/tmp`, `/etc` system links.
 */
export function isPathSymlinkFree(
  targetPath: string,
  options?: { platform?: NodeJS.Platform; allowMissing?: boolean },
): boolean {
  const platform = options?.platform ?? process.platform;
  const allowMissing = options?.allowMissing ?? false;

  if (platform === 'win32') {
    const resolved = path.win32.resolve(targetPath);
    const parsed = path.win32.parse(resolved);
    if (!parsed.root) return false;
    const rel = resolved.slice(parsed.root.length);
    const parts = rel.split(/[\\/]+/).filter(Boolean);
    let current = parsed.root;
    for (const part of parts) {
      current = path.win32.join(current, part);
      try {
        const lst = fs.lstatSync(current);
        if (lst.isSymbolicLink()) return false;
      } catch (err: unknown) {
        const code = (err as NodeJS.ErrnoException | null)?.code;
        if (code === 'ENOENT' && allowMissing) return true;
        return false;
      }
    }
    return true;
  }

  const canonical = normalizeDarwinSystemPrefix(path.posix.resolve(targetPath));
  const parts = canonical.split('/').filter(Boolean);
  let current = '';
  for (const part of parts) {
    current += `/${part}`;
    try {
      const lst = fs.lstatSync(current);
      if (lst.isSymbolicLink()) return false;
    } catch (err: unknown) {
      const code = (err as NodeJS.ErrnoException | null)?.code;
      if (code === 'ENOENT' && allowMissing) return true;
      return false;
    }
  }
  return true;
}

export function isDirectorySymlinkFree(
  dirPath: string,
  platform: NodeJS.Platform = process.platform,
): boolean {
  if (!isPathSymlinkFree(dirPath, { platform, allowMissing: false })) {
    return false;
  }
  try {
    const st = fs.lstatSync(dirPath);
    return !st.isSymbolicLink() && st.isDirectory();
  } catch {
    return false;
  }
}

/**
 * Returns true only when `dirPath` does not exist on disk (`ENOENT`) and every existing
 * ancestor segment is free of symlinks / directory junctions. Used to preserve archived
 * usage visibility for temporarily unmounted/deleted enabled roots while refusing symlinks.
 */
export function isMissingDirectorySymlinkFree(
  dirPath: string,
  platform: NodeJS.Platform = process.platform,
): boolean {
  if (!isPathSymlinkFree(dirPath, { platform, allowMissing: true })) {
    return false;
  }
  try {
    fs.lstatSync(dirPath);
    return false;
  } catch (err: unknown) {
    return (err as NodeJS.ErrnoException | null)?.code === 'ENOENT';
  }
}

export function databaseFileSignature(
  dbPath: string,
  platform: NodeJS.Platform = process.platform,
): string | null {
  if (!isPathSymlinkFree(dbPath, { platform, allowMissing: false })) {
    return null;
  }
  let mainSt: fs.Stats;
  try {
    mainSt = fs.lstatSync(dbPath);
    if (mainSt.isSymbolicLink() || !mainSt.isFile()) return null;
  } catch {
    return null;
  }
  const parts: string[] = [`${mainSt.ino}:${mainSt.size}:${mainSt.mtimeMs}`];
  for (const suffix of ['-wal', '-shm', '-journal']) {
    const sidecar = `${dbPath}${suffix}`;
    try {
      const st = fs.lstatSync(sidecar);
      if (st.isSymbolicLink() || !st.isFile()) return null;
      parts.push(`${st.ino}:${st.size}:${st.mtimeMs}`);
    } catch (err: unknown) {
      const code = (err as NodeJS.ErrnoException | null)?.code;
      if (code === 'ENOENT') {
        parts.push('-');
      } else {
        return null;
      }
    }
  }
  return parts.join('|');
}

export function isDatabasePathSymlinkFree(
  dbPath: string,
  platform: NodeJS.Platform = process.platform,
): boolean {
  return databaseFileSignature(dbPath, platform) !== null;
}

/**
 * Opens a regular file read-only without following symlinks (nor intermediate directory symlinks)
 * and validates via fstat. Returns `{ fd, stat }` or `null`.
 */
export function openRegularFileReadOnly(
  filePath: string,
): { fd: number; stat: fs.Stats } | null {
  if (!isPathSymlinkFree(filePath, { allowMissing: false })) {
    return null;
  }
  try {
    const lst = fs.lstatSync(filePath);
    if (lst.isSymbolicLink() || !lst.isFile()) {
      return null;
    }
  } catch {
    return null;
  }

  let fd: number;
  try {
    const flags = fs.constants.O_RDONLY | O_NOFOLLOW;
    fd = fs.openSync(filePath, flags);
  } catch {
    return null;
  }

  try {
    const st = fs.fstatSync(fd);
    if (!st.isFile()) {
      fs.closeSync(fd);
      return null;
    }
    return { fd, stat: st };
  } catch {
    try {
      fs.closeSync(fd);
    } catch {
      // ignore close error
    }
    return null;
  }
}

/**
 * Reads up to `maxCount` bytes from `fd` starting at `offset` using pread semantics.
 */
export function preadBytes(fd: number, offset: number, maxCount: number): Buffer | null {
  if (maxCount <= 0) return Buffer.alloc(0);
  const buf = Buffer.allocUnsafe(maxCount);
  let totalRead = 0;
  try {
    while (totalRead < maxCount) {
      const n = fs.readSync(fd, buf, totalRead, maxCount - totalRead, offset + totalRead);
      if (n <= 0) break;
      totalRead += n;
    }
    return buf.subarray(0, totalRead);
  } catch {
    return null;
  }
}

/**
 * Reads an entire regular file up to `maxBytes`, refusing symlinks, directories, FIFOs,
 * and oversized files.
 */
export function readRegularFileLimited(
  filePath: string,
  maxBytes: number,
): { data: Buffer; stat: fs.Stats } | null {
  const opened = openRegularFileReadOnly(filePath);
  if (!opened) return null;
  const { fd, stat } = opened;
  try {
    if (stat.size < 0 || stat.size > maxBytes) {
      return null;
    }
    const chunks: Buffer[] = [];
    let total = 0;
    const chunkBuf = Buffer.allocUnsafe(16_384);
    while (true) {
      const n = fs.readSync(fd, chunkBuf, 0, chunkBuf.length, null);
      if (n === 0) break;
      if (total + n > maxBytes) {
        return null;
      }
      chunks.push(Buffer.from(chunkBuf.subarray(0, n)));
      total += n;
    }
    return { data: Buffer.concat(chunks, total), stat };
  } catch {
    return null;
  } finally {
    try {
      fs.closeSync(fd);
    } catch {
      // ignore close error
    }
  }
}

/**
 * 64-bit FNV-1a fingerprint matching Swift `VersionedJSONFileStore.fnv1a64`.
 */
export function fnv1a64(buf: Uint8Array): bigint {
  let hash = 14_695_981_039_346_656_037n;
  const prime = 1_099_511_628_211n;
  const mask = 0xffff_ffff_ffff_ffffn;
  for (let i = 0; i < buf.length; i += 1) {
    hash ^= BigInt(buf[i]);
    hash = (hash * prime) & mask;
  }
  return hash;
}

/**
 * Backs up a corrupt regular file to `<path>.corrupt-<ts>.bak`.
 */
export function backupCorruptFile(filePath: string, now: Date = new Date()): void {
  try {
    const st = fs.lstatSync(filePath);
    if (st.isSymbolicLink() || !st.isFile()) return;
  } catch {
    return;
  }
  const ts = Math.floor(now.getTime() / 1000);
  const primary = `${filePath}.corrupt-${ts}.bak`;
  try {
    if (!fs.existsSync(primary)) {
      fs.renameSync(filePath, primary);
      return;
    }
    const suffix = crypto.randomBytes(3).toString('hex');
    fs.renameSync(filePath, `${filePath}.corrupt-${ts}-${suffix}.bak`);
  } catch {
    // ignore backup failures
  }
}

/**
 * Loads a versioned JSON file safely (refuses symlinks, detects future schema versions,
 * backs up corrupt files).
 */
export function loadVersionedJson<T extends VersionedPayload>(
  filePath: string,
  supportedVersion: number,
  validate: (raw: unknown) => T | null,
  options?: { now?: Date; maxBytes?: number; readOnly?: boolean },
): VersionedLoadResult<T> {
  const maxBytes = options?.maxBytes ?? 64 * 1024 * 1024;
  const now = options?.now ?? new Date();
  const readOnly = options?.readOnly ?? false;

  try {
    const lst = fs.lstatSync(filePath);
    if (lst.isSymbolicLink() || !lst.isFile()) {
      return { kind: 'unreadable' };
    }
  } catch (err: unknown) {
    const code = (err as NodeJS.ErrnoException | null)?.code;
    if (code === 'ENOENT') {
      return { kind: 'empty' };
    }
    return { kind: 'unreadable' };
  }

  const read = readRegularFileLimited(filePath, maxBytes);
  if (!read) {
    return { kind: 'unreadable' };
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(read.data.toString('utf8'));
  } catch {
    if (!readOnly) backupCorruptFile(filePath, now);
    return { kind: 'empty' };
  }

  if (parsed && typeof parsed === 'object' && 'version' in parsed) {
    const ver = (parsed as { version: unknown }).version;
    if (typeof ver === 'number' && Number.isFinite(ver)) {
      if (ver > supportedVersion) {
        return { kind: 'futureVersion' };
      }
      if (ver === supportedVersion) {
        const validated = validate(parsed);
        if (validated) {
          return { kind: 'loaded', data: validated };
        }
      }
    }
  }

  if (!readOnly) backupCorruptFile(filePath, now);
  return { kind: 'empty' };
}

/**
 * Ensures directory exists with mode 0o700 (POSIX) and is not a symlink (including dangling symlinks).
 * Walks upward to the first existing ancestor using `lstatSync` so symlinks anywhere in the
 * newly-created chain or target leaf are rejected before any `mkdirSync`.
 */
export function ensurePrivateDir(dirPath: string): boolean {
  try {
    const resolvedTarget = path.resolve(dirPath);
    const missingSegments: string[] = [];
    let current = resolvedTarget;

    while (true) {
      const st = fs.lstatSync(current, { throwIfNoEntry: false });
      if (st !== undefined) {
        if (st.isSymbolicLink() || !st.isDirectory()) {
          return false;
        }
        break;
      }
      missingSegments.push(current);
      const parent = path.dirname(current);
      if (parent === current) {
        return false;
      }
      current = parent;
    }

    for (let i = missingSegments.length - 1; i >= 0; i -= 1) {
      const seg = missingSegments[i];
      const pre = fs.lstatSync(seg, { throwIfNoEntry: false });
      if (pre !== undefined) {
        if (pre.isSymbolicLink() || !pre.isDirectory()) {
          return false;
        }
      } else {
        fs.mkdirSync(seg, { mode: 0o700 });
      }
    }

    const finalStat = fs.lstatSync(resolvedTarget, { throwIfNoEntry: false });
    if (!finalStat || finalStat.isSymbolicLink() || !finalStat.isDirectory()) {
      return false;
    }

    if (process.platform !== 'win32') {
      try {
        fs.chmodSync(resolvedTarget, 0o700);
      } catch {
        // ignore chmod failures on filesystems without POSIX perms
      }
    }
    return true;
  } catch {
    return false;
  }
}

/**
 * Atomically writes `data` to `filePath` with 0o700 parent directory,
 * 0o600 exclusive temp file (O_CREAT | O_EXCL | O_NOFOLLOW), and rename.
 * Refuses to overwrite a symlink target.
 */
export function savePrivateFileAtomic(filePath: string, data: Buffer | string): boolean {
  const dir = path.dirname(filePath);
  if (!ensurePrivateDir(dir)) {
    return false;
  }

  if (isSymlink(filePath)) {
    return false;
  }

  const baseName = path.basename(filePath);
  const payload = typeof data === 'string' ? Buffer.from(data, 'utf8') : data;
  let fd = -1;
  let tmpPath = '';

  for (let attempt = 0; attempt < 4; attempt += 1) {
    const candidate = path.join(
      dir,
      `.${baseName}.tmp-${process.pid}-${crypto.randomUUID()}`,
    );
    try {
      const flags =
        fs.constants.O_WRONLY |
        fs.constants.O_CREAT |
        fs.constants.O_EXCL |
        O_NOFOLLOW;
      fd = fs.openSync(candidate, flags, 0o600);
      tmpPath = candidate;
      break;
    } catch (err: unknown) {
      const code = (err as NodeJS.ErrnoException | null)?.code;
      if (code === 'EEXIST') continue;
      return false;
    }
  }

  if (fd < 0) return false;

  try {
    let written = 0;
    while (written < payload.length) {
      const n = fs.writeSync(fd, payload, written, payload.length - written);
      if (n <= 0) {
        throw new Error('Short write');
      }
      written += n;
    }
    if (process.platform !== 'win32') {
      fs.fchmodSync(fd, 0o600);
    }
    fs.closeSync(fd);
    fd = -1;

    if (isSymlink(filePath)) {
      fs.unlinkSync(tmpPath);
      return false;
    }

    fs.renameSync(tmpPath, filePath);
    return true;
  } catch {
    if (fd >= 0) {
      try {
        fs.closeSync(fd);
      } catch {
        // ignore
      }
    }
    try {
      if (tmpPath) fs.unlinkSync(tmpPath);
    } catch {
      // ignore
    }
    return false;
  }
}
