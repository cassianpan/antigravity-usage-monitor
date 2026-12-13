import fs from 'node:fs';
import type { SessionSource } from '../shared/types.ts';
import { isPathSymlinkFree, loadVersionedJson, savePrivateFileAtomic } from './fsSafe.ts';

export interface ConversationAttributionEntry {
  sourceId: string;
  kind: SessionSource;
  label?: string;
}

interface AttributionStorageFile {
  version: number;
  updatedAt: string;
  conversations: Record<string, ConversationAttributionEntry>;
}

function validateAttributionFile(raw: unknown): AttributionStorageFile | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const obj = raw as Record<string, unknown>;
  if (obj.version !== 1 || !obj.conversations || typeof obj.conversations !== 'object' || Array.isArray(obj.conversations)) {
    return null;
  }
  const conversations: Record<string, ConversationAttributionEntry> = {};
  for (const [cid, val] of Object.entries(obj.conversations as Record<string, unknown>)) {
    if (!cid || !val || typeof val !== 'object' || Array.isArray(val)) continue;
    const entry = val as Record<string, unknown>;
    if (
      typeof entry.sourceId !== 'string' ||
      (entry.kind !== 'desktop' && entry.kind !== 'cli' && entry.kind !== 'external')
    ) {
      continue;
    }
    const clean: ConversationAttributionEntry = {
      sourceId: entry.sourceId,
      kind: entry.kind,
    };
    if (typeof entry.label === 'string' && entry.label.trim()) {
      clean.label = entry.label.trim().slice(0, 40);
    }
    conversations[cid] = clean;
  }
  return {
    version: 1,
    updatedAt: typeof obj.updatedAt === 'string' ? obj.updatedAt : new Date().toISOString(),
    conversations,
  };
}

function entriesEqual(
  a: ConversationAttributionEntry | undefined,
  b: ConversationAttributionEntry,
): boolean {
  return Boolean(a && a.sourceId === b.sourceId && a.kind === b.kind && a.label === b.label);
}

/**
 * Mirrors Swift `SourceAttributionStore` in `${PLUGIN_DATA}`, optionally performing
 * strictly read-only merge from macOS App's `usage-monitor-attribution-v1.json`.
 */
export class SourceAttributionStore {
  public readonly filePath: string;
  private readonly legacyReadOnlyPath: string | null;
  private conversations: Record<string, ConversationAttributionEntry> = {};
  private loaded = false;
  private readOnlyFutureVersion = false;
  private lastLegacySignature: string | null = null;

  constructor(filePath: string, legacyReadOnlyPath?: string | null) {
    this.filePath = filePath;
    this.legacyReadOnlyPath = legacyReadOnlyPath ?? null;
  }

  public mergeAndPersist(
    updates: Record<string, ConversationAttributionEntry>,
    now: Date = new Date(),
  ): Map<string, ConversationAttributionEntry> {
    const canPersist = this.ensureLoaded(now);
    let dirty = this.syncFromLegacyReadOnly(now);

    for (const [cid, entry] of Object.entries(updates)) {
      if (!cid) continue;
      if (!entriesEqual(this.conversations[cid], entry)) {
        this.conversations[cid] = entry;
        dirty = true;
      }
    }

    if (dirty && canPersist && !this.readOnlyFutureVersion) {
      this.persist(now);
    }

    return new Map(Object.entries(this.conversations));
  }

  private ensureLoaded(now: Date): boolean {
    if (this.loaded) return !this.readOnlyFutureVersion;
    const loaded = loadVersionedJson<AttributionStorageFile>(
      this.filePath,
      1,
      validateAttributionFile,
      { now },
    );
    if (loaded.kind === 'unreadable') return false;
    if (loaded.kind === 'futureVersion') {
      this.readOnlyFutureVersion = true;
      this.loaded = true;
      return false;
    }
    if (loaded.kind === 'loaded') {
      this.conversations = { ...loaded.data.conversations };
    }
    this.loaded = true;
    return true;
  }

  private syncFromLegacyReadOnly(now: Date): boolean {
    if (!this.legacyReadOnlyPath || this.legacyReadOnlyPath === this.filePath) {
      return false;
    }
    if (!isPathSymlinkFree(this.legacyReadOnlyPath, { allowMissing: false })) {
      return false;
    }
    let st: fs.Stats;
    try {
      st = fs.lstatSync(this.legacyReadOnlyPath);
      if (st.isSymbolicLink() || !st.isFile()) return false;
    } catch {
      return false;
    }
    const sig = `${st.ino}:${st.size}:${st.mtimeMs}`;
    if (this.lastLegacySignature === sig) return false;
    this.lastLegacySignature = sig;

    const loaded = loadVersionedJson<AttributionStorageFile>(
      this.legacyReadOnlyPath,
      1,
      validateAttributionFile,
      { now, readOnly: true },
    );
    if (loaded.kind !== 'loaded') return false;

    let mutated = false;
    for (const [cid, entry] of Object.entries(loaded.data.conversations)) {
      if (!this.conversations[cid]) {
        this.conversations[cid] = entry;
        mutated = true;
      }
    }
    return mutated;
  }

  private persist(now: Date): void {
    const payload: AttributionStorageFile = {
      version: 1,
      updatedAt: now.toISOString(),
      conversations: this.conversations,
    };
    savePrivateFileAtomic(this.filePath, JSON.stringify(payload));
  }
}
