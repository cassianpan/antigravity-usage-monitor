import fs from 'node:fs';
import type { CollaborationMode } from '../shared/types.ts';
import { isPathSymlinkFree, loadVersionedJson, savePrivateFileAtomic } from './fsSafe.ts';
import {
  isNonTrivialTopologyEntry,
  resolveMergedTopology,
  type PersistedTopologyEntry,
  type RawTopologyInput,
  type TopologyClassification,
} from './runningAgents.ts';

export type { PersistedTopologyEntry };

interface TopologyStorageFile {
  version: number;
  updatedAt: string;
  conversations: Record<string, PersistedTopologyEntry>;
}

const VALID_MODES = new Set<CollaborationMode>(['solo', 'swarm', 'teamwork', 'subagent']);
const MAX_TOPOLOGY_CHAIN_DEPTH = 16;

function parseEntry(raw: unknown): PersistedTopologyEntry | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const obj = raw as Record<string, unknown>;
  const root = typeof obj.rootConversationId === 'string' ? obj.rootConversationId.trim() : '';
  if (!root) return null;
  if (typeof obj.mode !== 'string' || !VALID_MODES.has(obj.mode as CollaborationMode)) {
    return null;
  }
  const rawDepth = obj.nestingDepth ?? 0;
  if (typeof rawDepth !== 'number' || !Number.isFinite(rawDepth) || !Number.isInteger(rawDepth) || rawDepth < 0) {
    return null;
  }
  const rawParent = typeof obj.parentConversationId === 'string' ? obj.parentConversationId.trim() : '';
  const isBuiltin = obj.isBuiltinSubagent === true;
  return {
    ...(rawParent ? { parentConversationId: rawParent } : {}),
    rootConversationId: root,
    nestingDepth: rawDepth,
    mode: obj.mode as CollaborationMode,
    ...(isBuiltin ? { isBuiltinSubagent: true } : {}),
  };
}

function validateTopologyFile(raw: unknown): TopologyStorageFile | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const obj = raw as Record<string, unknown>;
  if (
    obj.version !== 1 ||
    !obj.conversations ||
    typeof obj.conversations !== 'object' ||
    Array.isArray(obj.conversations)
  ) {
    return null;
  }
  const conversations: Record<string, PersistedTopologyEntry> = {};
  for (const [rawCid, val] of Object.entries(obj.conversations as Record<string, unknown>)) {
    const cid = rawCid.trim();
    if (!cid) continue;
    const entry = parseEntry(val);
    if (!entry) continue;
    if (isNonTrivialTopologyEntry(entry, cid)) {
      conversations[cid] = entry;
    }
  }
  return {
    version: 1,
    updatedAt: typeof obj.updatedAt === 'string' ? obj.updatedAt : new Date().toISOString(),
    conversations,
  };
}

function entryEqual(a: PersistedTopologyEntry | undefined, b: PersistedTopologyEntry | undefined): boolean {
  if (a === b) return true;
  if (!a || !b) return false;
  return (
    (a.parentConversationId || undefined) === (b.parentConversationId || undefined) &&
    a.rootConversationId === b.rootConversationId &&
    a.nestingDepth === b.nestingDepth &&
    a.mode === b.mode &&
    Boolean(a.isBuiltinSubagent) === Boolean(b.isBuiltinSubagent)
  );
}

function mapsEqual(
  a: Record<string, PersistedTopologyEntry>,
  b: Record<string, PersistedTopologyEntry>,
): boolean {
  const keysA = Object.keys(a);
  const keysB = Object.keys(b);
  if (keysA.length !== keysB.length) return false;
  for (const k of keysA) {
    if (!entryEqual(a[k], b[k])) return false;
  }
  return true;
}

/**
 * Merges read-only mirror topology entries into local persisted topology under strict
 * precedence (`local > mirror` on conflicting non-empty parent or confirmed builtin subagent),
 * matching Swift `ConversationTopologyClassifier.mergeMirror` 1-to-1.
 */
export function mergeMirrorTopology(
  local: Record<string, PersistedTopologyEntry>,
  mirror: Record<string, PersistedTopologyEntry>,
): Record<string, PersistedTopologyEntry> {
  const allIds = new Set<string>([...Object.keys(local), ...Object.keys(mirror)]);
  if (allIds.size === 0) return {};

  const interimParent = new Map<string, string | undefined>();
  const interimDepth = new Map<string, number>();
  const interimMode = new Map<string, CollaborationMode>();
  const interimBuiltin = new Map<string, boolean>();
  const interimFallbackRoot = new Map<string, string>();

  for (const rawCid of allIds) {
    const cid = rawCid.trim();
    if (!cid) continue;
    const loc = local[cid];
    const mir = mirror[cid];

    if (loc && !mir) {
      interimParent.set(cid, loc.parentConversationId?.trim() || undefined);
      interimDepth.set(cid, Math.max(0, loc.nestingDepth));
      interimMode.set(cid, loc.mode);
      interimBuiltin.set(cid, Boolean(loc.isBuiltinSubagent));
      interimFallbackRoot.set(cid, loc.rootConversationId);
    } else if (!loc && mir) {
      interimParent.set(cid, mir.parentConversationId?.trim() || undefined);
      interimDepth.set(cid, Math.max(0, mir.nestingDepth));
      interimMode.set(cid, mir.mode);
      interimBuiltin.set(cid, Boolean(mir.isBuiltinSubagent));
      interimFallbackRoot.set(cid, mir.rootConversationId);
    } else if (loc && mir) {
      const lParent = loc.parentConversationId?.trim() || undefined;
      const mParent = mir.parentConversationId?.trim() || undefined;
      if (lParent && mParent && lParent !== mParent) {
        // Conflicting non-empty parents: strictly preserve local.
        interimParent.set(cid, lParent);
        interimDepth.set(cid, Math.max(0, loc.nestingDepth));
        interimMode.set(cid, loc.mode);
        interimBuiltin.set(cid, Boolean(loc.isBuiltinSubagent));
        interimFallbackRoot.set(cid, loc.rootConversationId);
      } else {
        const chosenParent = lParent ?? mParent;
        interimParent.set(cid, chosenParent);
        interimDepth.set(cid, Math.max(Math.max(0, loc.nestingDepth), Math.max(0, mir.nestingDepth)));

        let resolvedMode: CollaborationMode;
        let resolvedBuiltin: boolean;
        if (loc.mode === 'teamwork' || mir.mode === 'teamwork') {
          resolvedMode = 'teamwork';
          resolvedBuiltin = false;
        } else if (loc.isBuiltinSubagent) {
          resolvedMode = 'subagent';
          resolvedBuiltin = true;
        } else if (mir.isBuiltinSubagent) {
          resolvedMode = 'subagent';
          resolvedBuiltin = true;
        } else if (loc.mode === 'swarm' || mir.mode === 'swarm') {
          resolvedMode = 'swarm';
          resolvedBuiltin = false;
        } else if (loc.mode === 'subagent' || mir.mode === 'subagent') {
          resolvedMode = 'subagent';
          resolvedBuiltin = false;
        } else {
          resolvedMode = 'solo';
          resolvedBuiltin = false;
        }
        interimMode.set(cid, resolvedMode);
        interimBuiltin.set(cid, resolvedBuiltin);

        if (loc.rootConversationId && loc.rootConversationId !== cid && loc.rootConversationId !== chosenParent) {
          interimFallbackRoot.set(cid, loc.rootConversationId);
        } else if (mir.rootConversationId && mir.rootConversationId !== cid && mir.rootConversationId !== chosenParent) {
          interimFallbackRoot.set(cid, mir.rootConversationId);
        } else {
          interimFallbackRoot.set(cid, loc.rootConversationId || mir.rootConversationId || cid);
        }
      }
    }
  }

  const result: Record<string, PersistedTopologyEntry> = {};
  for (const cid of interimParent.keys()) {
    const visited = new Set<string>([cid]);
    let tail = cid;
    let cursor = interimParent.get(cid);
    let hops = 0;
    while (cursor && hops < MAX_TOPOLOGY_CHAIN_DEPTH && !visited.has(cursor)) {
      visited.add(cursor);
      tail = cursor;
      hops += 1;
      cursor = interimParent.get(cursor);
    }
    let rootId = tail;
    if (!interimParent.get(tail)) {
      const fallback = interimFallbackRoot.get(tail);
      if (fallback && fallback !== tail && hops < MAX_TOPOLOGY_CHAIN_DEPTH && !visited.has(fallback)) {
        rootId = fallback;
      }
    }

    const mode = interimMode.get(cid) ?? 'solo';
    const isBuiltin = mode === 'subagent' && Boolean(interimBuiltin.get(cid));
    const parentId = interimParent.get(cid);
    const entry: PersistedTopologyEntry = {
      ...(parentId ? { parentConversationId: parentId } : {}),
      rootConversationId: rootId,
      nestingDepth: interimDepth.get(cid) ?? 0,
      mode,
      ...(isBuiltin ? { isBuiltinSubagent: true } : {}),
    };
    if (isNonTrivialTopologyEntry(entry, cid)) {
      result[cid] = entry;
    }
  }
  return result;
}

/**
 * Mirrors Swift `ConversationTopologyStore` in `${PLUGIN_DATA}`, optionally performing
 * strictly read-only evidence-preserving merge from macOS App's `usage-monitor-topology-v1.json`.
 */
export class ConversationTopologyStore {
  public readonly filePath: string;
  private readonly legacyReadOnlyPath: string | null;
  private conversations: Record<string, PersistedTopologyEntry> = {};
  private loaded = false;
  private readOnlyFutureVersion = false;
  private closed = false;
  private hasUnflushedChanges = false;
  private lastLegacySignature: string | null = null;

  constructor(filePath: string, legacyReadOnlyPath?: string | null) {
    this.filePath = filePath;
    this.legacyReadOnlyPath = legacyReadOnlyPath ?? null;
  }

  public flush(now: Date = new Date()): boolean {
    if (this.closed || !this.loaded || this.readOnlyFutureVersion || !this.hasUnflushedChanges) {
      return false;
    }
    return this.persist(now);
  }

  public close(options?: { flush?: boolean; now?: Date }): void {
    const shouldFlush = options?.flush ?? true;
    if (shouldFlush && !this.closed && this.loaded && !this.readOnlyFutureVersion && this.hasUnflushedChanges) {
      this.persist(options?.now ?? new Date());
    }
    this.closed = true;
  }

  public snapshot(now: Date = new Date()): Record<string, PersistedTopologyEntry> {
    if (this.closed) {
      return { ...this.conversations };
    }
    const canPersist = this.ensureLoaded(now);
    const mirrorMutated = this.syncFromLegacyReadOnly(now);
    if (mirrorMutated) {
      this.hasUnflushedChanges = true;
    }
    if (this.hasUnflushedChanges && canPersist && !this.readOnlyFutureVersion && !this.closed) {
      this.persist(now);
    }
    return { ...this.conversations };
  }

  public mergeAndPersist(
    liveRows: RawTopologyInput[],
    swarmCoordinatorIds: Set<string>,
    now: Date = new Date(),
  ): Map<string, TopologyClassification> {
    if (this.closed) {
      return resolveMergedTopology([], new Set(), this.conversations).nodes;
    }

    const canPersist = this.ensureLoaded(now);
    if (this.syncFromLegacyReadOnly(now)) {
      this.hasUnflushedChanges = true;
    }

    const resolved = resolveMergedTopology(liveRows, swarmCoordinatorIds, this.conversations);
    if (!mapsEqual(this.conversations, resolved.persistedEntries)) {
      this.conversations = resolved.persistedEntries;
      this.hasUnflushedChanges = true;
    }

    if (this.hasUnflushedChanges && canPersist && !this.readOnlyFutureVersion && !this.closed) {
      this.persist(now);
    }

    return resolved.nodes;
  }

  private ensureLoaded(now: Date): boolean {
    if (this.closed) return false;
    if (this.loaded) return !this.readOnlyFutureVersion;
    const loaded = loadVersionedJson<TopologyStorageFile>(
      this.filePath,
      1,
      validateTopologyFile,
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

    const loaded = loadVersionedJson<TopologyStorageFile>(
      this.legacyReadOnlyPath,
      1,
      validateTopologyFile,
      { now, readOnly: true },
    );
    if (loaded.kind === 'unreadable') {
      // Never advance lastLegacySignature on transient read failure so same signature retries.
      return false;
    }
    if (loaded.kind === 'empty') {
      this.lastLegacySignature = sig;
      return false;
    }
    if (loaded.kind === 'futureVersion') {
      return false;
    }

    this.lastLegacySignature = sig;
    const merged = mergeMirrorTopology(this.conversations, loaded.data.conversations);
    if (mapsEqual(this.conversations, merged)) {
      return false;
    }
    this.conversations = merged;
    return true;
  }

  private persist(now: Date): boolean {
    if (this.closed) return false;
    const payload: TopologyStorageFile = {
      version: 1,
      updatedAt: now.toISOString(),
      conversations: this.conversations,
    };
    const ok = savePrivateFileAtomic(this.filePath, JSON.stringify(payload));
    if (ok) {
      this.hasUnflushedChanges = false;
    }
    return ok;
  }
}
