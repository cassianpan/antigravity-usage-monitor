import type {
  DashboardRoutingSummary,
  RoutingEvent,
  SessionRoutingHealth,
  TranscriptRecord,
  TurnSwitchSignal,
  TurnTelemetryEvidence,
} from '../shared/types.ts';

export type ModelEffort =
  | 'xhigh'
  | 'high'
  | 'medium'
  | 'low'
  | 'minimal'
  | 'unspecified';

export interface ModelIdentity {
  family: string;
  effort: ModelEffort;
  isOrchestratorWrapper: boolean;
  isReasoningModel: boolean;
  tierGroup: string | null;
  familyRank: number | null;
  baselineKey: string;
  canonicalLabel: string;
}

export const UNKNOWN_MODEL_IDENTITY: ModelIdentity = {
  family: 'unknown',
  effort: 'unspecified',
  isOrchestratorWrapper: false,
  isReasoningModel: false,
  tierGroup: null,
  familyRank: null,
  baselineKey: 'unknown',
  canonicalLabel: 'Unknown',
};

const STRICT_ALLOWED_RE = /^[A-Za-z0-9 .()_/-]{1,64}$/;
const EIGHT_DIGIT_DATE_RE = /^\d{8}$/;

const EFFORT_RANK: Record<ModelEffort, number> = {
  unspecified: 0,
  minimal: 1,
  low: 2,
  medium: 3,
  high: 4,
  xhigh: 5,
};

interface FamilySpec {
  family: string;
  label: string;
  tierGroup: string;
  familyRank: number;
  reasoningByDefault: boolean;
}

const FAMILY_SPECS: Record<string, FamilySpec> = {
  'gemini-4-neon': {
    family: 'gemini-4-neon',
    label: 'Gemini 4 Neon',
    tierGroup: 'gemini',
    familyRank: 600,
    reasoningByDefault: true,
  },
  'gemini-4-carbon': {
    family: 'gemini-4-carbon',
    label: 'Gemini 4 Carbon',
    tierGroup: 'gemini',
    familyRank: 500,
    reasoningByDefault: true,
  },
  'gemini-4-argon': {
    family: 'gemini-4-argon',
    label: 'Gemini 4 Argon',
    tierGroup: 'gemini',
    familyRank: 450,
    reasoningByDefault: true,
  },
  'gemini-4-hydrogen': {
    family: 'gemini-4-hydrogen',
    label: 'Gemini 4 Hydrogen',
    tierGroup: 'gemini',
    familyRank: 400,
    reasoningByDefault: true,
  },
  'gemini-3.1-pro': {
    family: 'gemini-3.1-pro',
    label: 'Gemini 3.1 Pro',
    tierGroup: 'gemini',
    familyRank: 360,
    reasoningByDefault: true,
  },
  'gemini-3-pro': {
    family: 'gemini-3-pro',
    label: 'Gemini 3 Pro',
    tierGroup: 'gemini',
    familyRank: 350,
    reasoningByDefault: true,
  },
  'gemini-2.5-pro': {
    family: 'gemini-2.5-pro',
    label: 'Gemini 2.5 Pro',
    tierGroup: 'gemini',
    familyRank: 320,
    reasoningByDefault: true,
  },
  'gemini-3.8-flash': {
    family: 'gemini-3.8-flash',
    label: 'Gemini 3.8 Flash',
    tierGroup: 'gemini',
    familyRank: 230,
    reasoningByDefault: false,
  },
  'gemini-3.7-flash': {
    family: 'gemini-3.7-flash',
    label: 'Gemini 3.7 Flash',
    tierGroup: 'gemini',
    familyRank: 220,
    reasoningByDefault: false,
  },
  'gemini-3.6-flash': {
    family: 'gemini-3.6-flash',
    label: 'Gemini 3.6 Flash',
    tierGroup: 'gemini',
    familyRank: 210,
    reasoningByDefault: false,
  },
  'gemini-3.5-flash': {
    family: 'gemini-3.5-flash',
    label: 'Gemini 3.5 Flash',
    tierGroup: 'gemini',
    familyRank: 200,
    reasoningByDefault: false,
  },
  'gemini-3-flash': {
    family: 'gemini-3-flash',
    label: 'Gemini 3 Flash',
    tierGroup: 'gemini',
    familyRank: 190,
    reasoningByDefault: false,
  },
  'gemini-2.5-flash': {
    family: 'gemini-2.5-flash',
    label: 'Gemini 2.5 Flash',
    tierGroup: 'gemini',
    familyRank: 180,
    reasoningByDefault: false,
  },
  'model-tier-flash': {
    family: 'model-tier-flash',
    label: 'Flash',
    tierGroup: 'gemini',
    familyRank: 180,
    reasoningByDefault: false,
  },
  'gemini-3.5-flash-lite': {
    family: 'gemini-3.5-flash-lite',
    label: 'Gemini 3.5 Flash Lite',
    tierGroup: 'gemini',
    familyRank: 120,
    reasoningByDefault: false,
  },
  'gemini-3.1-flash-lite': {
    family: 'gemini-3.1-flash-lite',
    label: 'Gemini 3.1 Flash Lite',
    tierGroup: 'gemini',
    familyRank: 110,
    reasoningByDefault: false,
  },
  'gemini-2.5-flash-lite': {
    family: 'gemini-2.5-flash-lite',
    label: 'Gemini 2.5 Flash Lite',
    tierGroup: 'gemini',
    familyRank: 100,
    reasoningByDefault: false,
  },
  'gemini-2.0-flash': {
    family: 'gemini-2.0-flash',
    label: 'Gemini 2.0 Flash',
    tierGroup: 'gemini',
    familyRank: 90,
    reasoningByDefault: false,
  },
  'model-tier-flash-lite': {
    family: 'model-tier-flash-lite',
    label: 'Flash Lite',
    tierGroup: 'gemini',
    familyRank: 100,
    reasoningByDefault: false,
  },
  'claude-opus-5.5': {
    family: 'claude-opus-5.5',
    label: 'Claude Opus 5.5',
    tierGroup: 'claude',
    familyRank: 600,
    reasoningByDefault: true,
  },
  'claude-opus-4.6': {
    family: 'claude-opus-4.6',
    label: 'Claude Opus 4.6',
    tierGroup: 'claude',
    familyRank: 520,
    reasoningByDefault: true,
  },
  'claude-opus-4.5': {
    family: 'claude-opus-4.5',
    label: 'Claude Opus 4.5',
    tierGroup: 'claude',
    familyRank: 510,
    reasoningByDefault: false,
  },
  'claude-opus-4': {
    family: 'claude-opus-4',
    label: 'Claude Opus 4',
    tierGroup: 'claude',
    familyRank: 500,
    reasoningByDefault: false,
  },
  'claude-sonnet-4.6': {
    family: 'claude-sonnet-4.6',
    label: 'Claude Sonnet 4.6',
    tierGroup: 'claude',
    familyRank: 340,
    reasoningByDefault: false,
  },
  'claude-sonnet-4.5': {
    family: 'claude-sonnet-4.5',
    label: 'Claude Sonnet 4.5',
    tierGroup: 'claude',
    familyRank: 330,
    reasoningByDefault: false,
  },
  'claude-sonnet-4': {
    family: 'claude-sonnet-4',
    label: 'Claude Sonnet 4',
    tierGroup: 'claude',
    familyRank: 320,
    reasoningByDefault: false,
  },
  'claude-sonnet-3.7': {
    family: 'claude-sonnet-3.7',
    label: 'Claude Sonnet 3.7',
    tierGroup: 'claude',
    familyRank: 310,
    reasoningByDefault: false,
  },
  'claude-sonnet-3.5': {
    family: 'claude-sonnet-3.5',
    label: 'Claude Sonnet 3.5',
    tierGroup: 'claude',
    familyRank: 300,
    reasoningByDefault: false,
  },
  'claude-haiku-4.5': {
    family: 'claude-haiku-4.5',
    label: 'Claude Haiku 4.5',
    tierGroup: 'claude',
    familyRank: 120,
    reasoningByDefault: false,
  },
  'claude-haiku-3.5': {
    family: 'claude-haiku-3.5',
    label: 'Claude Haiku 3.5',
    tierGroup: 'claude',
    familyRank: 100,
    reasoningByDefault: false,
  },
  'gpt-oss-120b': {
    family: 'gpt-oss-120b',
    label: 'GPT-OSS 120B',
    tierGroup: 'openai',
    familyRank: 300,
    reasoningByDefault: false,
  },
  'gpt-5.4': {
    family: 'gpt-5.4',
    label: 'GPT-5.4',
    tierGroup: 'openai',
    familyRank: 540,
    reasoningByDefault: true,
  },
  'gpt-5.3': {
    family: 'gpt-5.3',
    label: 'GPT-5.3',
    tierGroup: 'openai',
    familyRank: 530,
    reasoningByDefault: true,
  },
  'gpt-5.2': {
    family: 'gpt-5.2',
    label: 'GPT-5.2',
    tierGroup: 'openai',
    familyRank: 520,
    reasoningByDefault: true,
  },
  'gpt-5.1': {
    family: 'gpt-5.1',
    label: 'GPT-5.1',
    tierGroup: 'openai',
    familyRank: 510,
    reasoningByDefault: true,
  },
  'gpt-5': {
    family: 'gpt-5',
    label: 'GPT-5',
    tierGroup: 'openai',
    familyRank: 500,
    reasoningByDefault: true,
  },
  'gpt-4.1': {
    family: 'gpt-4.1',
    label: 'GPT-4.1',
    tierGroup: 'openai',
    familyRank: 350,
    reasoningByDefault: false,
  },
  'gpt-4o': {
    family: 'gpt-4o',
    label: 'GPT-4o',
    tierGroup: 'openai',
    familyRank: 300,
    reasoningByDefault: false,
  },
  'o3-pro': {
    family: 'o3-pro',
    label: 'o3 Pro',
    tierGroup: 'openai',
    familyRank: 550,
    reasoningByDefault: true,
  },
  o3: {
    family: 'o3',
    label: 'o3',
    tierGroup: 'openai',
    familyRank: 500,
    reasoningByDefault: true,
  },
  'o4-mini': {
    family: 'o4-mini',
    label: 'o4-mini',
    tierGroup: 'openai',
    familyRank: 360,
    reasoningByDefault: true,
  },
  'o3-mini': {
    family: 'o3-mini',
    label: 'o3-mini',
    tierGroup: 'openai',
    familyRank: 350,
    reasoningByDefault: true,
  },
  o1: {
    family: 'o1',
    label: 'o1',
    tierGroup: 'openai',
    familyRank: 480,
    reasoningByDefault: true,
  },
};

function effortDisplaySuffix(effort: ModelEffort): string {
  switch (effort) {
    case 'xhigh':
      return ' (XHigh)';
    case 'high':
      return ' (High)';
    case 'medium':
      return ' (Medium)';
    case 'low':
      return ' (Low)';
    case 'minimal':
      return ' (Minimal)';
    case 'unspecified':
      return '';
  }
}

function buildIdentity(
  spec: FamilySpec,
  effort: ModelEffort,
  isOrchestratorWrapper: boolean,
  explicitThinking: boolean,
): ModelIdentity {
  const isReasoningModel =
    effort !== 'minimal' && (spec.reasoningByDefault || explicitThinking);
  const baselineKey =
    effort !== 'unspecified' ? `${spec.family}:${effort}` : spec.family;
  const canonicalLabel = isOrchestratorWrapper
    ? `${spec.label} (Orchestrator)`
    : `${spec.label}${effortDisplaySuffix(effort)}`;
  return {
    family: spec.family,
    effort,
    isOrchestratorWrapper,
    isReasoningModel,
    tierGroup: spec.tierGroup,
    familyRank: spec.familyRank,
    baselineKey,
    canonicalLabel,
  };
}

/**
 * Strictly parses a model identifier or display label into a canonical `ModelIdentity`.
 * Rejects arbitrary prose sentences (even when containing a known model name) by requiring
 * every token to be consumed by known model family tokens or allowed modifier tokens.
 */
export function parseStrictModelIdentity(raw: string | null | undefined): ModelIdentity {
  if (typeof raw !== 'string') return UNKNOWN_MODEL_IDENTITY;
  const trimmed = raw.trim();
  if (!trimmed || !STRICT_ALLOWED_RE.test(trimmed)) {
    return UNKNOWN_MODEL_IDENTITY;
  }

  let cleaned = trimmed.toLowerCase();
  // Strip known path prefixes
  for (const prefix of [
    'publishers/google/models/',
    'publishers/anthropic/models/',
    'publishers/openai/models/',
    'models/',
  ]) {
    if (cleaned.startsWith(prefix)) {
      cleaned = cleaned.slice(prefix.length);
      break;
    }
  }
  if (!cleaned || cleaned.includes('/')) {
    return UNKNOWN_MODEL_IDENTITY;
  }

  const rawTokens = cleaned
    .replace(/[()_-]+/g, ' ')
    .trim()
    .split(/\s+/)
    .filter(Boolean);

  if (rawTokens.length === 0 || rawTokens.length > 8) {
    return UNKNOWN_MODEL_IDENTITY;
  }

  let isOrchestratorWrapper = false;
  let explicitThinking = false;
  let effort: ModelEffort = 'unspecified';
  const core: string[] = [];

  for (let i = 0; i < rawTokens.length; i += 1) {
    const tok = rawTokens[i]!;
    if (tok === 'orchestrator') {
      isOrchestratorWrapper = true;
      continue;
    }
    if (tok === 'thinking') {
      explicitThinking = true;
      continue;
    }
    if (tok === 'xhigh') {
      effort = 'xhigh';
      continue;
    }
    if (tok === 'extra' && rawTokens[i + 1] === 'high') {
      effort = 'xhigh';
      i += 1;
      continue;
    }
    if (tok === 'high') {
      if (effort === 'unspecified') effort = 'high';
      continue;
    }
    if (tok === 'medium' || tok === 'med') {
      if (effort === 'unspecified') effort = 'medium';
      continue;
    }
    if (tok === 'low') {
      if (effort === 'unspecified') effort = 'low';
      continue;
    }
    if (tok === 'minimal') {
      effort = 'minimal';
      continue;
    }
    if (
      tok === 'tiered' ||
      tok === 'preview' ||
      tok === 'latest' ||
      tok === 'trial' ||
      tok === 'exp' ||
      tok === 'max' ||
      tok === 'n' ||
      EIGHT_DIGIT_DATE_RE.test(tok)
    ) {
      continue;
    }
    core.push(tok);
  }

  if (core.length === 0) {
    return {
      ...UNKNOWN_MODEL_IDENTITY,
      isOrchestratorWrapper,
      canonicalLabel: isOrchestratorWrapper ? 'Orchestrator' : 'Unknown',
    };
  }

  // Exact strict grammar match over `core` — zero extra/unconsumed tokens allowed.
  const key = core.join(' ');
  let spec: FamilySpec | undefined;

  // 1. Gemini 4 codenames (also supports "Orchestrator (Neon)" where core is just ["neon"])
  if (key === 'gemini 4 neon' || (isOrchestratorWrapper && key === 'neon')) {
    spec = FAMILY_SPECS['gemini-4-neon'];
  } else if (key === 'gemini 4 carbon' || (isOrchestratorWrapper && key === 'carbon')) {
    spec = FAMILY_SPECS['gemini-4-carbon'];
  } else if (key === 'gemini 4 argon' || (isOrchestratorWrapper && key === 'argon')) {
    spec = FAMILY_SPECS['gemini-4-argon'];
  } else if (key === 'gemini 4 hydrogen' || (isOrchestratorWrapper && key === 'hydrogen')) {
    spec = FAMILY_SPECS['gemini-4-hydrogen'];
  } else if (key === 'gemini pro' && isOrchestratorWrapper) {
    // e.g. `gemini-pro-orchestrator` -> generic orchestrator shell
    return {
      ...UNKNOWN_MODEL_IDENTITY,
      isOrchestratorWrapper: true,
      canonicalLabel: 'Orchestrator',
    };
  } else if (key === 'gemini 3.1 pro' || key === 'gemini 3 1 pro') {
    spec = FAMILY_SPECS['gemini-3.1-pro'];
  } else if (key === 'gemini 3 pro') {
    spec = FAMILY_SPECS['gemini-3-pro'];
  } else if (key === 'gemini 2.5 pro' || key === 'gemini 2 5 pro') {
    spec = FAMILY_SPECS['gemini-2.5-pro'];
  } else if (key === 'gemini 3.8 flash' || key === 'gemini 3 8 flash') {
    spec = FAMILY_SPECS['gemini-3.8-flash'];
  } else if (key === 'gemini 3.7 flash' || key === 'gemini 3 7 flash') {
    spec = FAMILY_SPECS['gemini-3.7-flash'];
  } else if (key === 'gemini 3.6 flash' || key === 'gemini 3 6 flash') {
    spec = FAMILY_SPECS['gemini-3.6-flash'];
  } else if (key === 'gemini 3.5 flash' || key === 'gemini 3 5 flash') {
    spec = FAMILY_SPECS['gemini-3.5-flash'];
  } else if (key === 'gemini 3 flash') {
    spec = FAMILY_SPECS['gemini-3-flash'];
  } else if (key === 'gemini 2.5 flash' || key === 'gemini 2 5 flash') {
    spec = FAMILY_SPECS['gemini-2.5-flash'];
  } else if (key === 'gemini 3.5 flash lite' || key === 'gemini 3 5 flash lite') {
    spec = FAMILY_SPECS['gemini-3.5-flash-lite'];
  } else if (key === 'gemini 3.1 flash lite' || key === 'gemini 3 1 flash lite') {
    spec = FAMILY_SPECS['gemini-3.1-flash-lite'];
  } else if (key === 'gemini 2.5 flash lite' || key === 'gemini 2 5 flash lite') {
    spec = FAMILY_SPECS['gemini-2.5-flash-lite'];
  } else if (key === 'gemini 2.0 flash' || key === 'gemini 2 0 flash') {
    spec = FAMILY_SPECS['gemini-2.0-flash'];
  } else if (key === 'model tier flash') {
    spec = FAMILY_SPECS['model-tier-flash'];
  } else if (key === 'model tier flash lite') {
    spec = FAMILY_SPECS['model-tier-flash-lite'];
  }
  // 2. Claude family (supports both `claude opus 5.5` and `claude 5 5 opus` / `claude opus 5 5`)
  else if (
    key === 'claude opus 5.5' ||
    key === 'claude opus 5 5' ||
    key === 'claude 5.5 opus' ||
    key === 'claude 5 5 opus'
  ) {
    spec = FAMILY_SPECS['claude-opus-5.5'];
  } else if (
    key === 'claude opus 4.6' ||
    key === 'claude opus 4 6' ||
    key === 'claude 4.6 opus' ||
    key === 'claude 4 6 opus'
  ) {
    spec = FAMILY_SPECS['claude-opus-4.6'];
  } else if (
    key === 'claude opus 4.5' ||
    key === 'claude opus 4 5' ||
    key === 'claude 4.5 opus' ||
    key === 'claude 4 5 opus'
  ) {
    spec = FAMILY_SPECS['claude-opus-4.5'];
  } else if (key === 'claude opus 4' || key === 'claude 4 opus') {
    spec = FAMILY_SPECS['claude-opus-4'];
  } else if (
    key === 'claude sonnet 4.6' ||
    key === 'claude sonnet 4 6' ||
    key === 'claude 4.6 sonnet' ||
    key === 'claude 4 6 sonnet'
  ) {
    spec = FAMILY_SPECS['claude-sonnet-4.6'];
  } else if (
    key === 'claude sonnet 4.5' ||
    key === 'claude sonnet 4 5' ||
    key === 'claude 4.5 sonnet' ||
    key === 'claude 4 5 sonnet'
  ) {
    spec = FAMILY_SPECS['claude-sonnet-4.5'];
  } else if (key === 'claude sonnet 4' || key === 'claude 4 sonnet') {
    spec = FAMILY_SPECS['claude-sonnet-4'];
  } else if (
    key === 'claude sonnet 3.7' ||
    key === 'claude sonnet 3 7' ||
    key === 'claude 3.7 sonnet' ||
    key === 'claude 3 7 sonnet'
  ) {
    spec = FAMILY_SPECS['claude-sonnet-3.7'];
  } else if (
    key === 'claude sonnet 3.5' ||
    key === 'claude sonnet 3 5' ||
    key === 'claude 3.5 sonnet' ||
    key === 'claude 3 5 sonnet'
  ) {
    spec = FAMILY_SPECS['claude-sonnet-3.5'];
  } else if (
    key === 'claude haiku 4.5' ||
    key === 'claude haiku 4 5' ||
    key === 'claude 4.5 haiku' ||
    key === 'claude 4 5 haiku'
  ) {
    spec = FAMILY_SPECS['claude-haiku-4.5'];
  } else if (
    key === 'claude haiku 3.5' ||
    key === 'claude haiku 3 5' ||
    key === 'claude 3.5 haiku' ||
    key === 'claude 3 5 haiku'
  ) {
    spec = FAMILY_SPECS['claude-haiku-3.5'];
  }
  // 3. OpenAI / GPT-OSS family
  else if (key === 'gpt oss 120b') {
    spec = FAMILY_SPECS['gpt-oss-120b'];
  } else if (key === 'gpt 5.4' || key === 'gpt 5 4') {
    spec = FAMILY_SPECS['gpt-5.4'];
  } else if (key === 'gpt 5.3' || key === 'gpt 5 3' || key === 'gpt 5.3 codex') {
    spec = FAMILY_SPECS['gpt-5.3'];
  } else if (key === 'gpt 5.2' || key === 'gpt 5 2' || key === 'gpt 5.2 codex') {
    spec = FAMILY_SPECS['gpt-5.2'];
  } else if (key === 'gpt 5.1' || key === 'gpt 5 1' || key === 'gpt 5.1 codex') {
    spec = FAMILY_SPECS['gpt-5.1'];
  } else if (key === 'gpt 5' || key === 'gpt 5 codex') {
    spec = FAMILY_SPECS['gpt-5'];
  } else if (key === 'gpt 4.1' || key === 'gpt 4 1') {
    spec = FAMILY_SPECS['gpt-4.1'];
  } else if (key === 'gpt 4o') {
    spec = FAMILY_SPECS['gpt-4o'];
  } else if (key === 'o3 pro') {
    spec = FAMILY_SPECS['o3-pro'];
  } else if (key === 'o3') {
    spec = FAMILY_SPECS.o3;
  } else if (key === 'o4 mini') {
    spec = FAMILY_SPECS['o4-mini'];
  } else if (key === 'o3 mini') {
    spec = FAMILY_SPECS['o3-mini'];
  } else if (key === 'o1') {
    spec = FAMILY_SPECS.o1;
  }

  if (!spec) {
    return UNKNOWN_MODEL_IDENTITY;
  }
  return buildIdentity(spec, effort, isOrchestratorWrapper, explicitThinking);
}

/**
 * Compares two model tiers within the same ecosystem (`tierGroup`).
 * Returns:
 * - `1` when `from` is strictly higher tier than `to` (i.e. downgrade `from -> to`)
 * - `-1` when `from` is strictly lower tier than `to` (i.e. upgrade)
 * - `0` when equal or incomparable (different ecosystems, unknown, or missing explicit effort on same family)
 */
export function compareModelTier(from: ModelIdentity, to: ModelIdentity): -1 | 0 | 1 {
  if (
    from.family === 'unknown' ||
    to.family === 'unknown' ||
    from.isOrchestratorWrapper ||
    to.isOrchestratorWrapper ||
    !from.tierGroup ||
    from.tierGroup !== to.tierGroup ||
    from.familyRank === null ||
    to.familyRank === null
  ) {
    return 0;
  }
  if (from.family !== to.family) {
    if (from.familyRank > to.familyRank) return 1;
    if (from.familyRank < to.familyRank) return -1;
    return 0;
  }
  if (from.effort === 'unspecified' || to.effort === 'unspecified') {
    return 0;
  }
  const rFrom = EFFORT_RANK[from.effort];
  const rTo = EFFORT_RANK[to.effort];
  if (rFrom > rTo) return 1;
  if (rFrom < rTo) return -1;
  return 0;
}

export function identitiesConflict(a: ModelIdentity, b: ModelIdentity): boolean {
  if (
    a.family === 'unknown' ||
    b.family === 'unknown' ||
    a.isOrchestratorWrapper ||
    b.isOrchestratorWrapper
  ) {
    return false;
  }
  if (a.family !== b.family) {
    return true;
  }
  if (
    a.effort !== 'unspecified' &&
    b.effort !== 'unspecified' &&
    a.effort !== b.effort
  ) {
    return true;
  }
  return false;
}

export function resolveModelIdentityFromEnum(
  enumVal: number | undefined,
  knownEnums: ReadonlyMap<number, string>,
): ModelIdentity {
  if (enumVal === undefined) return UNKNOWN_MODEL_IDENTITY;
  const label = knownEnums.get(enumVal);
  if (!label) return UNKNOWN_MODEL_IDENTITY;
  return parseStrictModelIdentity(label);
}

export interface FieldMismatchMatch {
  leftSource: string;
  leftLabel: string;
  rightSource: string;
  rightLabel: string;
}

/**
 * Checks a single turn's `TurnTelemetryEvidence` for concrete model field conflicts.
 * - Resolves enum aliases first via `knownEnums` -> `parseStrictModelIdentity`.
 * - Ignores Orchestrator wrappers, unknown/untrusted labels, and unspecified effort differences.
 * - Cross-source comparison against `nominalModel` (transcript.jsonl) only runs when
 *   `matchConfidence === 'exact_unique'`.
 */
export function detectFieldMismatch(
  evidence: TurnTelemetryEvidence,
  knownEnums: ReadonlyMap<number, string>,
): FieldMismatchMatch | null {
  if (evidence.matchConfidence === 'unmatched') {
    return null;
  }

  const chatId = resolveModelIdentityFromEnum(evidence.chatModelEnum, knownEnums);
  const usageId = resolveModelIdentityFromEnum(evidence.usageModelEnum, knownEnums);
  const execId = resolveModelIdentityFromEnum(evidence.executionModelEnum, knownEnums);
  const rawId = parseStrictModelIdentity(evidence.rawModelId);
  const dispId = parseStrictModelIdentity(evidence.displayModelName);
  const nominalId =
    evidence.matchConfidence === 'exact_unique'
      ? parseStrictModelIdentity(evidence.nominalModel)
      : UNKNOWN_MODEL_IDENTITY;

  // Orchestrator wrapper on chat/nominal legitimately delegates to concrete models.
  const isOrchestratorTurn =
    chatId.isOrchestratorWrapper ||
    nominalId.isOrchestratorWrapper ||
    dispId.isOrchestratorWrapper;

  // 1. chat.f3 vs usage.f1 (requested vs billed/response enum inside the same DB row)
  if (identitiesConflict(chatId, usageId)) {
    return {
      leftSource: 'chatEnum',
      leftLabel: chatId.canonicalLabel,
      rightSource: 'usageEnum',
      rightLabel: usageId.canonicalLabel,
    };
  }

  // 2. chat.f3 vs executionModelEnum (only on non-Orchestrator turns, ignore higher-tier parent metadata)
  if (
    !isOrchestratorTurn &&
    identitiesConflict(chatId, execId) &&
    compareModelTier(chatId, execId) !== -1
  ) {
    return {
      leftSource: 'chatEnum',
      leftLabel: chatId.canonicalLabel,
      rightSource: 'execEnum',
      rightLabel: execId.canonicalLabel,
    };
  }

  // 3. chat.f19 (raw backend ID) vs chat.f21 (display name)
  if (identitiesConflict(rawId, dispId)) {
    return {
      leftSource: 'rawModelId',
      leftLabel: rawId.canonicalLabel,
      rightSource: 'displayName',
      rightLabel: dispId.canonicalLabel,
    };
  }

  // 4. chat.f19 / chat.f21 vs chat.f3 / usage.f1
  if (!isOrchestratorTurn) {
    if (identitiesConflict(rawId, chatId)) {
      return {
        leftSource: 'rawModelId',
        leftLabel: rawId.canonicalLabel,
        rightSource: 'chatEnum',
        rightLabel: chatId.canonicalLabel,
      };
    }
    if (identitiesConflict(dispId, chatId)) {
      return {
        leftSource: 'displayName',
        leftLabel: dispId.canonicalLabel,
        rightSource: 'chatEnum',
        rightLabel: chatId.canonicalLabel,
      };
    }
    if (identitiesConflict(rawId, usageId)) {
      return {
        leftSource: 'rawModelId',
        leftLabel: rawId.canonicalLabel,
        rightSource: 'usageEnum',
        rightLabel: usageId.canonicalLabel,
      };
    }
  }

  // 5. Transcript nominalModel vs DB fields (ONLY on exact_unique pairing & non-Orchestrator turns)
  if (evidence.matchConfidence === 'exact_unique' && !isOrchestratorTurn) {
    for (const [src, target] of [
      ['usageEnum', usageId],
      ['chatEnum', chatId],
      ['rawModelId', rawId],
      ['displayName', dispId],
    ] as const) {
      if (identitiesConflict(nominalId, target)) {
        return {
          leftSource: 'transcript',
          leftLabel: nominalId.canonicalLabel,
          rightSource: src,
          rightLabel: target.canonicalLabel,
        };
      }
    }
  }

  return null;
}

function formatFieldSourceLabel(source: string, zh: boolean): string {
  switch (source) {
    case 'chatEnum':
      return zh ? '请求模型' : 'Requested model';
    case 'usageEnum':
      return zh ? '计费模型' : 'Billed model';
    case 'execEnum':
      return zh ? '执行模型' : 'Executed model';
    case 'rawModelId':
      return zh ? '后端模型' : 'Backend model';
    case 'displayName':
      return zh ? '显示模型' : 'Displayed model';
    case 'transcript':
      return zh ? '日志模型' : 'Transcript model';
    default:
      return source;
  }
}

export function buildFieldMismatchEvent(
  turnIndex: number,
  timestampMs: number,
  mismatch: FieldMismatchMatch,
  fallbackModelKey: string,
): RoutingEvent {
  const leftZh = formatFieldSourceLabel(mismatch.leftSource, true);
  const rightZh = formatFieldSourceLabel(mismatch.rightSource, true);
  const leftEn = formatFieldSourceLabel(mismatch.leftSource, false);
  const rightEn = formatFieldSourceLabel(mismatch.rightSource, false);
  return {
    severity: 'hard',
    kind: 'model_field_mismatch',
    turnIndex,
    affectedTurns: [turnIndex],
    anchorTimestampMs: timestampMs,
    modelKey: fallbackModelKey,
    summaryZh: `模型不符：${mismatch.leftLabel} ≠ ${mismatch.rightLabel}`,
    summaryEn: `Model mismatch: ${mismatch.leftLabel} ≠ ${mismatch.rightLabel}`,
    detailZh: `${leftZh}为 ${mismatch.leftLabel}，${rightZh}为 ${mismatch.rightLabel}`,
    detailEn: `${leftEn} is ${mismatch.leftLabel}, while ${rightEn} is ${mismatch.rightLabel}`,
  };
}

// =========================================================================
// T2: Full Session Routing Anomaly Analysis + Personal Baseline Index
// =========================================================================

const BASELINE_WINDOW_MS = 30 * 86_400 * 1000;
const BASELINE_MAX_SAMPLES_PER_MODEL = 500;
const BASELINE_MIN_SAMPLES = 20;
const MAX_CHAIN_GAP_MS = 30 * 60 * 1000;
const CACHE_CLIFF_MAX_GAP_MS = 180 * 1000;
const MIN_TPS_STREAMING_MS = 1000;
const MAX_REALISTIC_TPS = 2000;
const DRIFT_MAX_THINKING_TOKENS = 120;
const COMPACTION_MIN_PREV_TOKENS = 60_000;
const COMPACTION_MIN_DROP_TOKENS = 35_000;
const SUMMARY_RECENT_WINDOW_MS = 24 * 3600 * 1000;

export const ROUTING_RULE_VERSION = 1;

/** Stable identity key for a routing event, matching Swift `RoutingAnomalyDetector.eventKey`. */
export function routingEventKey(
  conversationId: string,
  event: Pick<RoutingEvent, 'kind' | 'anchorTimestampMs' | 'modelKey'>,
): string {
  return `v${ROUTING_RULE_VERSION}|${conversationId}|${event.kind}|${event.anchorTimestampMs}|${event.modelKey}`;
}

function makeTurnKey(rec: TranscriptRecord): string {
  const ts = Math.round(Number.isFinite(rec.timestampMs) ? rec.timestampMs : 0);
  const i = Math.max(0, Math.trunc(rec.inputTokens));
  const c = Math.max(0, Math.trunc(rec.cacheReadTokens));
  const o = Math.max(0, Math.trunc(rec.outputTokens));
  return `${ts}|${i}|${c}|${o}`;
}

function sortRecordsChronologically(records: readonly TranscriptRecord[]): TranscriptRecord[] {
  return records
    .map((rec, index) => ({ rec, index }))
    .sort((a, b) =>
      a.rec.timestampMs !== b.rec.timestampMs
        ? a.rec.timestampMs - b.rec.timestampMs
        : a.index - b.index,
    )
    .map((x) => x.rec);
}

function detectCompactionTurnSet(ordered: readonly TranscriptRecord[]): Set<number> {
  const out = new Set<number>();
  const n = ordered.length;
  if (n < 2) return out;
  const ctx = ordered.map(
    (r) => Math.max(0, Math.trunc(r.inputTokens)) + Math.max(0, Math.trunc(r.cacheReadTokens)),
  );
  for (let i = 1; i < n; i += 1) {
    const prev = ctx[i - 1]!;
    const cur = ctx[i]!;
    const next = i + 1 < n ? ctx[i + 1]! : cur;
    if (
      prev >= COMPACTION_MIN_PREV_TOKENS &&
      prev - cur >= COMPACTION_MIN_DROP_TOKENS &&
      cur * 100 <= prev * 70 &&
      next * 100 <= prev * 85
    ) {
      out.add(i + 1);
    }
  }
  return out;
}

function nearestRankPercentile(sortedAsc: readonly number[], p: number): number {
  const n = sortedAsc.length;
  if (n === 0) return 0;
  const idx = Math.min(n - 1, Math.max(0, Math.floor((n - 1) * p)));
  return sortedAsc[idx]!;
}

function median3(a: number, b: number, c: number): number {
  if (a <= b) {
    if (b <= c) return b;
    return a <= c ? c : a;
  }
  if (a <= c) return a;
  return b <= c ? c : b;
}

function resolveEffectiveIdentity(
  rec: TranscriptRecord,
  evidence: TurnTelemetryEvidence | undefined,
  knownEnums: ReadonlyMap<number, string>,
): ModelIdentity {
  const fromRec = parseStrictModelIdentity(rec.model);
  if (fromRec.family !== 'unknown' && !fromRec.isOrchestratorWrapper) {
    return fromRec;
  }
  if (evidence) {
    const fromUsage = resolveModelIdentityFromEnum(evidence.usageModelEnum, knownEnums);
    if (fromUsage.family !== 'unknown' && !fromUsage.isOrchestratorWrapper) return fromUsage;
    const fromChat = resolveModelIdentityFromEnum(evidence.chatModelEnum, knownEnums);
    if (fromChat.family !== 'unknown' && !fromChat.isOrchestratorWrapper) return fromChat;
    const fromDisp = parseStrictModelIdentity(evidence.displayModelName);
    if (fromDisp.family !== 'unknown' && !fromDisp.isOrchestratorWrapper) return fromDisp;
    const fromRaw = parseStrictModelIdentity(evidence.rawModelId);
    if (fromRaw.family !== 'unknown' && !fromRaw.isOrchestratorWrapper) return fromRaw;
  }
  return fromRec;
}

interface BaselineSample {
  conversationId: string;
  timestampMs: number;
  value: number;
}

interface BaselineSeries {
  samples: BaselineSample[];
  /** Largest index `j < i` whose `conversationId !== samples[i].conversationId`, or `-1`. */
  prevOtherIdx: number[];
}

interface ModelBaselineBucket {
  identity: ModelIdentity;
  thinkShares: BaselineSeries;
  tps: BaselineSeries;
  ttft: BaselineSeries;
}

export interface ModelBaselineStats {
  thinkP10: number | null;
  thinkP25: number | null;
  thinkP50: number | null;
  thinkCount: number;
  tpsP10: number | null;
  tpsP50: number | null;
  tpsP75: number | null;
  tpsP90: number | null;
  tpsCount: number;
  ttftP10: number | null;
  ttftP25: number | null;
  ttftP50: number | null;
  ttftP90: number | null;
  ttftCount: number;
}

export interface BaselineQueryCache {
  baselineKey: string;
  excludingConversationId: string;
  thinkEnd: number;
  tpsEnd: number;
  ttftEnd: number;
  stats: ModelBaselineStats;
}

export interface ModelBaselineIndex {
  readonly revision: string;
  readonly identities: readonly ModelIdentity[];
  query(
    baselineKey: string,
    excludingConversationId: string,
    beforeTimestampMs: number,
    cache?: { current: BaselineQueryCache | null },
  ): ModelBaselineStats;
}

function appendBaselineSample(series: BaselineSeries, sample: BaselineSample): void {
  const len = series.samples.length;
  if (len === 0) {
    series.prevOtherIdx.push(-1);
  } else if (series.samples[len - 1]!.conversationId !== sample.conversationId) {
    series.prevOtherIdx.push(len - 1);
  } else {
    series.prevOtherIdx.push(series.prevOtherIdx[len - 1]!);
  }
  series.samples.push(sample);
}

/** Returns the largest index `< length` with `timestampMs < beforeTimestampMs` and `conversationId !== excl`, or `-1`. */
function findEligibleEndIndex(
  series: BaselineSeries,
  excludingConversationId: string,
  beforeTimestampMs: number,
): number {
  const samples = series.samples;
  let lo = 0;
  let hi = samples.length;
  while (lo < hi) {
    const mid = (lo + hi) >>> 1;
    if (samples[mid]!.timestampMs < beforeTimestampMs) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  let idx = lo - 1;
  if (idx >= 0 && samples[idx]!.conversationId === excludingConversationId) {
    idx = series.prevOtherIdx[idx]!;
  }
  return idx;
}

function collectEligibleTailValues(
  series: BaselineSeries,
  excludingConversationId: string,
  endIdx: number,
  limit: number,
): number[] {
  const vals: number[] = [];
  const samples = series.samples;
  const prevOther = series.prevOtherIdx;
  let idx = endIdx;
  while (idx >= 0 && vals.length < limit) {
    const s = samples[idx]!;
    if (s.conversationId === excludingConversationId) {
      idx = prevOther[idx]!;
      continue;
    }
    vals.push(s.value);
    idx -= 1;
  }
  return vals;
}

const EMPTY_BASELINE_STATS: ModelBaselineStats = {
  thinkP10: null,
  thinkP25: null,
  thinkP50: null,
  thinkCount: 0,
  tpsP10: null,
  tpsP50: null,
  tpsP75: null,
  tpsP90: null,
  tpsCount: 0,
  ttftP10: null,
  ttftP25: null,
  ttftP50: null,
  ttftP90: null,
  ttftCount: 0,
};

export function buildModelBaselineIndex(
  allRecords: readonly TranscriptRecord[],
  nowMs: number,
  evidenceByConversationId?: ReadonlyMap<string, ReadonlyMap<string, TurnTelemetryEvidence>>,
  knownEnums: ReadonlyMap<number, string> = new Map(),
): ModelBaselineIndex {
  const cutoffMs = nowMs - BASELINE_WINDOW_MS;
  const buckets = new Map<string, ModelBaselineBucket>();

  // Sort ascending by timestamp so binary search + backwards tail scan keep the most recent eligible samples.
  const recent: TranscriptRecord[] = [];
  for (const r of allRecords) {
    if (Number.isFinite(r.timestampMs) && r.timestampMs >= cutoffMs && r.timestampMs <= nowMs + 60_000) {
      recent.push(r);
    }
  }
  recent.sort((a, b) => a.timestampMs - b.timestampMs);

  let sampleCountTotal = 0;
  for (const rec of recent) {
    const ev = evidenceByConversationId?.get(rec.conversationId)?.get(makeTurnKey(rec));
    const identity = resolveEffectiveIdentity(rec, ev, knownEnums);
    if (identity.family === 'unknown' || identity.isOrchestratorWrapper) continue;

    const outTok = Math.max(0, Math.trunc(rec.outputTokens));
    let bucket = buckets.get(identity.baselineKey);
    if (!bucket) {
      bucket = {
        identity,
        thinkShares: { samples: [], prevOtherIdx: [] },
        tps: { samples: [], prevOtherIdx: [] },
        ttft: { samples: [], prevOtherIdx: [] },
      };
      buckets.set(identity.baselineKey, bucket);
    }

    // Thinking share sample: only when thinkingTokens > 0 OR DB explicitly verified 0
    if (outTok >= 80) {
      if (typeof rec.thinkingTokens === 'number' && rec.thinkingTokens > 0 && rec.thinkingTokens <= outTok) {
        appendBaselineSample(bucket.thinkShares, {
          conversationId: rec.conversationId,
          timestampMs: rec.timestampMs,
          value: rec.thinkingTokens / outTok,
        });
        sampleCountTotal += 1;
      } else if (ev?.thinkingState === 'explicit_zero') {
        appendBaselineSample(bucket.thinkShares, {
          conversationId: rec.conversationId,
          timestampMs: rec.timestampMs,
          value: 0,
        });
        sampleCountTotal += 1;
      }
    }

    // Output speed sample (exact streaming duration >= 1000ms to avoid first-chunk burst inflation)
    if (
      outTok >= 80 &&
      typeof rec.streamingMs === 'number' &&
      Number.isFinite(rec.streamingMs) &&
      rec.streamingMs >= MIN_TPS_STREAMING_MS
    ) {
      const rate = outTok / (rec.streamingMs / 1000);
      if (Number.isFinite(rate) && rate > 0 && rate <= MAX_REALISTIC_TPS) {
        appendBaselineSample(bucket.tps, {
          conversationId: rec.conversationId,
          timestampMs: rec.timestampMs,
          value: rate,
        });
        sampleCountTotal += 1;
      }
    }

    // TTFT sample
    if (typeof rec.ttftMs === 'number' && Number.isFinite(rec.ttftMs) && rec.ttftMs >= 0) {
      appendBaselineSample(bucket.ttft, {
        conversationId: rec.conversationId,
        timestampMs: rec.timestampMs,
        value: rec.ttftMs,
      });
      sampleCountTotal += 1;
    }
  }

  const revision = `v${ROUTING_RULE_VERSION}:m${buckets.size}:s${sampleCountTotal}`;
  const identities = [...buckets.values()]
    .map((b) => b.identity)
    .sort((a, b) => (a.baselineKey < b.baselineKey ? -1 : a.baselineKey > b.baselineKey ? 1 : 0));

  return {
    revision,
    identities,
    query(
      baselineKey: string,
      excludingConversationId: string,
      beforeTimestampMs: number,
      cache?: { current: BaselineQueryCache | null },
    ): ModelBaselineStats {
      const bucket = buckets.get(baselineKey);
      if (!bucket) {
        return EMPTY_BASELINE_STATS;
      }

      const thinkEnd = findEligibleEndIndex(
        bucket.thinkShares,
        excludingConversationId,
        beforeTimestampMs,
      );
      const tpsEnd = findEligibleEndIndex(
        bucket.tps,
        excludingConversationId,
        beforeTimestampMs,
      );
      const ttftEnd = findEligibleEndIndex(
        bucket.ttft,
        excludingConversationId,
        beforeTimestampMs,
      );

      const hit = cache?.current;
      if (
        hit &&
        hit.baselineKey === baselineKey &&
        hit.excludingConversationId === excludingConversationId &&
        hit.thinkEnd === thinkEnd &&
        hit.tpsEnd === tpsEnd &&
        hit.ttftEnd === ttftEnd
      ) {
        return hit.stats;
      }

      const thinkVals = collectEligibleTailValues(
        bucket.thinkShares,
        excludingConversationId,
        thinkEnd,
        BASELINE_MAX_SAMPLES_PER_MODEL,
      );
      const tpsVals = collectEligibleTailValues(
        bucket.tps,
        excludingConversationId,
        tpsEnd,
        BASELINE_MAX_SAMPLES_PER_MODEL,
      );
      const ttftVals = collectEligibleTailValues(
        bucket.ttft,
        excludingConversationId,
        ttftEnd,
        BASELINE_MAX_SAMPLES_PER_MODEL,
      );

      let thinkP10: number | null = null;
      let thinkP25: number | null = null;
      let thinkP50: number | null = null;
      if (thinkVals.length >= BASELINE_MIN_SAMPLES) {
        thinkVals.sort((a, b) => a - b);
        thinkP10 = nearestRankPercentile(thinkVals, 0.1);
        thinkP25 = nearestRankPercentile(thinkVals, 0.25);
        thinkP50 = nearestRankPercentile(thinkVals, 0.5);
      }

      let tpsP10: number | null = null;
      let tpsP50: number | null = null;
      let tpsP75: number | null = null;
      let tpsP90: number | null = null;
      if (tpsVals.length >= BASELINE_MIN_SAMPLES) {
        tpsVals.sort((a, b) => a - b);
        tpsP10 = nearestRankPercentile(tpsVals, 0.1);
        tpsP50 = nearestRankPercentile(tpsVals, 0.5);
        tpsP75 = nearestRankPercentile(tpsVals, 0.75);
        tpsP90 = nearestRankPercentile(tpsVals, 0.9);
      }

      let ttftP10: number | null = null;
      let ttftP25: number | null = null;
      let ttftP50: number | null = null;
      let ttftP90: number | null = null;
      if (ttftVals.length >= BASELINE_MIN_SAMPLES) {
        ttftVals.sort((a, b) => a - b);
        ttftP10 = nearestRankPercentile(ttftVals, 0.1);
        ttftP25 = nearestRankPercentile(ttftVals, 0.25);
        ttftP50 = nearestRankPercentile(ttftVals, 0.5);
        ttftP90 = nearestRankPercentile(ttftVals, 0.9);
      }

      const stats: ModelBaselineStats = {
        thinkP10,
        thinkP25,
        thinkP50,
        thinkCount: thinkVals.length,
        tpsP10,
        tpsP50,
        tpsP75,
        tpsP90,
        tpsCount: tpsVals.length,
        ttftP10,
        ttftP25,
        ttftP50,
        ttftP90,
        ttftCount: ttftVals.length,
      };
      if (cache) {
        cache.current = {
          baselineKey,
          excludingConversationId,
          thinkEnd,
          tpsEnd,
          ttftEnd,
          stats,
        };
      }
      return stats;
    },
  };
}

export interface SessionRoutingAnalysis {
  health: SessionRoutingHealth;
  events: RoutingEvent[];
  eventsByTurn: Map<number, RoutingEvent>;
}

const SEVERITY_PRIORITY: Record<RoutingEvent['severity'], number> = {
  hard: 3,
  suspected: 2,
  switch: 1,
};

function hasCacheCliffAround(
  ordered: readonly TranscriptRecord[],
  compactions: ReadonlySet<number>,
  startIdx: number,
): boolean {
  const lo = Math.max(1, startIdx - 1);
  const hi = Math.min(ordered.length - 1, startIdx + 1);
  for (let k = lo; k <= hi; k += 1) {
    if (compactions.has(k + 1)) continue;
    const prev = ordered[k - 1]!;
    const cur = ordered[k]!;
    const gapMs = cur.timestampMs - prev.timestampMs;
    if (gapMs < 0 || gapMs > CACHE_CLIFF_MAX_GAP_MS) continue;
    const prevCtx = Math.max(0, Math.trunc(prev.inputTokens)) + Math.max(0, Math.trunc(prev.cacheReadTokens));
    const curCtx = Math.max(0, Math.trunc(cur.inputTokens)) + Math.max(0, Math.trunc(cur.cacheReadTokens));
    if (prevCtx < 30_000 || curCtx < prevCtx * 0.8) continue;
    const prevHit = Math.max(0, Math.trunc(prev.cacheReadTokens)) / prevCtx;
    const curHit = Math.max(0, Math.trunc(cur.cacheReadTokens)) / curCtx;
    if (prevHit >= 0.7 && curHit < 0.15) {
      return true;
    }
  }
  return false;
}

function matchSuspectedTargetModel(params: {
  currentIdentity: ModelIdentity;
  baseThinkP50: number;
  baseTpsP50: number | null;
  baseTtftP50: number | null;
  winThink: number;
  winTps: number | null;
  winTtft: number | null;
  speedSpiked: boolean;
  ttftDropped: boolean;
  baselineIndex: ModelBaselineIndex;
  conversationId: string;
  beforeTimestampMs: number;
}): string | null {
  const {
    currentIdentity,
    baseThinkP50,
    baseTpsP50,
    baseTtftP50,
    winThink,
    winTps,
    winTtft,
    speedSpiked,
    ttftDropped,
    baselineIndex,
    conversationId,
    beforeTimestampMs,
  } = params;
  if (!speedSpiked && !ttftDropped) return null;

  const bestByLabel = new Map<string, { label: string; score: number; familyRank: number }>();

  for (const cand of baselineIndex.identities) {
    if (cand.baselineKey === currentIdentity.baselineKey) continue;
    if (cand.family === 'unknown' || cand.isOrchestratorWrapper) continue;
    if (cand.tierGroup !== currentIdentity.tierGroup) continue;
    if (compareModelTier(currentIdentity, cand) !== 1) continue;

    const candStats = baselineIndex.query(cand.baselineKey, conversationId, beforeTimestampMs);

    if (speedSpiked) {
      if (
        winTps === null ||
        winTps <= 0 ||
        baseTpsP50 === null ||
        baseTpsP50 <= 0 ||
        candStats.tpsP50 === null ||
        candStats.tpsP50 <= 0 ||
        candStats.tpsP10 === null ||
        candStats.tpsP90 === null
      ) {
        continue;
      }
      if (!(candStats.tpsP50 > baseTpsP50 * 1.15)) continue;
      if (winTps < candStats.tpsP10 || winTps > candStats.tpsP90) continue;
      const distCand = Math.abs(Math.log(winTps / candStats.tpsP50));
      const distBase = Math.abs(Math.log(winTps / baseTpsP50));
      if (!(distCand < distBase * 0.65)) continue;
    }

    if (ttftDropped) {
      if (
        winTtft === null ||
        baseTtftP50 === null ||
        candStats.ttftP50 === null ||
        candStats.ttftP10 === null ||
        candStats.ttftP90 === null
      ) {
        continue;
      }
      if (!(candStats.ttftP50 < baseTtftP50 * 0.85)) continue;
      if (winTtft < candStats.ttftP10 || winTtft > candStats.ttftP90) continue;
      const distCand = Math.abs(Math.log((winTtft + 100) / (candStats.ttftP50 + 100)));
      const distBase = Math.abs(Math.log((winTtft + 100) / (baseTtftP50 + 100)));
      if (!(distCand < distBase * 0.65)) continue;
    }

    // Contradiction guards on non-triggering metrics
    if (!ttftDropped && winTtft !== null && candStats.ttftP90 !== null) {
      if (winTtft > candStats.ttftP90 * 1.25) continue;
    }
    if (!speedSpiked && winTps !== null && candStats.tpsP10 !== null && candStats.tpsP90 !== null) {
      if (winTps < candStats.tpsP10 * 0.75 || winTps > candStats.tpsP90 * 1.25) continue;
    }
    if (
      candStats.thinkP25 !== null &&
      candStats.thinkP10 !== null &&
      candStats.thinkP25 > baseThinkP50 * 1.1 &&
      winThink < candStats.thinkP10 * 0.5
    ) {
      continue;
    }

    let weightedSum = 0;
    let totalWeight = 0;
    if (winTps !== null && winTps > 0 && candStats.tpsP50 !== null && candStats.tpsP50 > 0) {
      const w = speedSpiked ? 1.0 : 0.5;
      weightedSum += Math.abs(Math.log(winTps / candStats.tpsP50)) * w;
      totalWeight += w;
    }
    if (winTtft !== null && candStats.ttftP50 !== null) {
      const w = ttftDropped ? 1.0 : 0.5;
      weightedSum += Math.abs(Math.log((winTtft + 100) / (candStats.ttftP50 + 100))) * w;
      totalWeight += w;
    }
    if (candStats.thinkP50 !== null) {
      const w = 0.35;
      weightedSum += Math.abs(winThink - candStats.thinkP50) * w;
      totalWeight += w;
    }
    if (totalWeight <= 0) continue;
    const score = weightedSum / totalWeight;
    if (score > 0.45) continue;

    // Cross-family matches collapse to family label to avoid false effort precision;
    // same-family effort downgrades keep the explicit effort label.
    const displayLabel =
      cand.family !== currentIdentity.family
        ? (FAMILY_SPECS[cand.family]?.label ?? cand.canonicalLabel)
        : cand.canonicalLabel;

    const existing = bestByLabel.get(displayLabel);
    if (!existing || score < existing.score) {
      bestByLabel.set(displayLabel, {
        label: displayLabel,
        score,
        familyRank: cand.familyRank ?? 0,
      });
    }
  }

  const ranked = [...bestByLabel.values()];
  if (ranked.length === 0) return null;
  ranked.sort((a, b) => {
    if (Math.abs(a.score - b.score) >= 1e-9) return a.score - b.score;
    if (a.familyRank !== b.familyRank) return b.familyRank - a.familyRank;
    return a.label < b.label ? -1 : a.label > b.label ? 1 : 0;
  });

  const best = ranked[0]!;
  if (ranked.length >= 2) {
    const second = ranked[1]!;
    if (second.score <= best.score * 1.15 && second.score - best.score < 0.08) {
      return null;
    }
  }
  return best.label;
}

export function analyzeSessionRouting(params: {
  conversationId: string;
  records: readonly TranscriptRecord[];
  evidenceByKey?: ReadonlyMap<string, TurnTelemetryEvidence>;
  switchSignalsByKey?: ReadonlyMap<string, TurnSwitchSignal>;
  baselineIndex?: ModelBaselineIndex;
  knownEnums: ReadonlyMap<number, string>;
  evidenceRevision?: number;
}): SessionRoutingAnalysis {
  const { conversationId, records, evidenceByKey, switchSignalsByKey, baselineIndex, knownEnums } = params;
  const revToken = `${params.evidenceRevision ?? 0}|${baselineIndex?.revision ?? '0'}`;

  if (records.length === 0) {
    return {
      health: {
        status: 'ok',
        hardCount: 0,
        suspectedCount: 0,
        switchCount: 0,
        evidenceRevision: revToken,
      },
      events: [],
      eventsByTurn: new Map(),
    };
  }

  const ordered = sortRecordsChronologically(records);
  const compactions = detectCompactionTurnSet(ordered);
  const evidences: Array<TurnTelemetryEvidence | undefined> = ordered.map((rec) =>
    evidenceByKey?.get(makeTurnKey(rec)),
  );
  const switchSignals: Array<TurnSwitchSignal | undefined> = ordered.map((rec) =>
    switchSignalsByKey?.get(makeTurnKey(rec)),
  );
  const inPlanModeBefore: boolean[] = new Array(ordered.length).fill(false);
  let planModeActive = false;
  for (let i = 0; i < ordered.length; i += 1) {
    // Apply precededByExitPlanMode before precededByEnterPlanMode so tool-only exit -> enter sequences end active.
    if (switchSignals[i]?.precededByExitPlanMode) planModeActive = false;
    if (switchSignals[i]?.precededByEnterPlanMode) planModeActive = true;
    inPlanModeBefore[i] = planModeActive;
    if (switchSignals[i]?.hasEnterPlanMode) planModeActive = true;
    if (switchSignals[i]?.hasExitPlanMode) planModeActive = false;
  }
  const identities: ModelIdentity[] = ordered.map((rec, i) =>
    resolveEffectiveIdentity(rec, evidences[i], knownEnums),
  );

  const events: RoutingEvent[] = [];
  const hardTurnSet = new Set<number>();

  // 1. Hard anomaly: model_field_mismatch
  for (let i = 0; i < ordered.length; i += 1) {
    const ev = evidences[i];
    if (!ev) continue;
    const mismatch = detectFieldMismatch(ev, knownEnums);
    if (mismatch) {
      const turnIndex = i + 1;
      events.push(
        buildFieldMismatchEvent(
          turnIndex,
          ordered[i]!.timestampMs,
          mismatch,
          identities[i]!.baselineKey,
        ),
      );
      hardTurnSet.add(turnIndex);
    }
  }

  // 2. Hard anomaly: thinking_dropped (wire-verified explicit_zero on reasoning models)
  let zeroStreakStart = -1;
  const flushZeroStreak = (endIdx: number) => {
    if (zeroStreakStart < 0 || endIdx < zeroStreakStart) return;
    const len = endIdx - zeroStreakStart + 1;
    let maxOutput = 0;
    for (let k = zeroStreakStart; k <= endIdx; k += 1) {
      maxOutput = Math.max(maxOutput, Math.max(0, Math.trunc(ordered[k]!.outputTokens)));
    }
    if (len >= 2 || maxOutput >= 200) {
      const affected: number[] = [];
      for (let k = zeroStreakStart; k <= endIdx; k += 1) {
        affected.push(k + 1);
        hardTurnSet.add(k + 1);
      }
      const firstOut = Math.max(0, Math.trunc(ordered[zeroStreakStart]!.outputTokens));
      // Anchor at the earliest turn that actually satisfies the confirmation threshold
      // (turn 1 if output >= 200, otherwise turn 2) so notification recency & dedup both hold.
      const confirmIdx = firstOut >= 200 ? zeroStreakStart : zeroStreakStart + 1;
      const anchor = ordered[confirmIdx]!;
      const id = identities[zeroStreakStart]!;
      events.push({
        severity: 'hard',
        kind: 'thinking_dropped',
        turnIndex: zeroStreakStart + 1,
        affectedTurns: affected,
        anchorTimestampMs: anchor.timestampMs,
        modelKey: id.baselineKey,
        summaryZh:
          len > 1
            ? `连续 ${len} 轮未思考（${id.canonicalLabel}）`
            : `长回复未思考（${id.canonicalLabel}，输出 ${maxOutput} tok）`,
        summaryEn:
          len > 1
            ? `No thinking for ${len} consecutive turns (${id.canonicalLabel})`
            : `No thinking on long reply (${id.canonicalLabel}, ${maxOutput} tok)`,
        detailZh:
          len > 1
            ? `思考量为 0，单轮最多输出 ${maxOutput} tok`
            : `思考量为 0，本次输出 ${maxOutput} tok`,
        detailEn:
          len > 1
            ? `0 thinking tokens recorded (max output ${maxOutput} tok)`
            : `0 thinking tokens recorded (output ${maxOutput} tok)`,
      });
    }
    zeroStreakStart = -1;
  };

  for (let i = 0; i < ordered.length; i += 1) {
    const rec = ordered[i]!;
    const id = identities[i]!;
    const ev = evidences[i];
    const outTok = Math.max(0, Math.trunc(rec.outputTokens));
    const qualifies =
      id.family !== 'unknown' &&
      !id.isOrchestratorWrapper &&
      id.tierGroup === 'gemini' &&
      id.isReasoningModel &&
      id.effort !== 'low' &&
      ev?.matchConfidence === 'exact_unique' &&
      ev.thinkingState === 'explicit_zero' &&
      outTok >= 100;

    if (!qualifies) {
      flushZeroStreak(i - 1);
      continue;
    }
    if (zeroStreakStart >= 0) {
      const prevRec = ordered[i - 1]!;
      const prevId = identities[i - 1]!;
      const gapMs = rec.timestampMs - prevRec.timestampMs;
      if (
        prevId.family !== id.family ||
        gapMs < 0 ||
        gapMs > MAX_CHAIN_GAP_MS ||
        compactions.has(i + 1)
      ) {
        flushZeroStreak(i - 1);
        zeroStreakStart = i;
      }
    } else {
      zeroStreakStart = i;
    }
  }
  flushZeroStreak(ordered.length - 1);

  // 3. Hard anomaly: transient_downgrade_dip (A -> B[1..2] -> A, lower tier) vs neutral model_switch
  interface ModelRun {
    startIdx: number;
    endIdx: number;
    identity: ModelIdentity;
    hadUnknownGapBefore: boolean;
    isDip: boolean;
    skipSwitch: boolean;
  }
  const runs: ModelRun[] = [];
  let sawUnknownGap = false;
  for (let i = 0; i < ordered.length; i += 1) {
    const id = identities[i]!;
    if (id.family === 'unknown' || id.isOrchestratorWrapper) {
      sawUnknownGap = true;
      continue;
    }
    const prevRun = runs[runs.length - 1];
    if (
      prevRun &&
      !sawUnknownGap &&
      prevRun.identity.family === id.family &&
      prevRun.identity.effort === id.effort
    ) {
      prevRun.endIdx = i;
    } else {
      runs.push({
        startIdx: i,
        endIdx: i,
        identity: id,
        hadUnknownGapBefore: sawUnknownGap,
        isDip: false,
        skipSwitch: false,
      });
      sawUnknownGap = false;
    }
  }

  for (let m = 1; m < runs.length; m += 1) {
    const cur = runs[m]!;
    const prev = runs[m - 1]!;
    const next = m + 1 < runs.length ? runs[m + 1]! : null;
    const runLen = cur.endIdx - cur.startIdx + 1;

    let dipWithinWindow = false;
    if (
      !cur.hadUnknownGapBefore &&
      next !== null &&
      !next.hadUnknownGapBefore &&
      runLen <= 2 &&
      prev.identity.family === next.identity.family &&
      prev.identity.effort === next.identity.effort &&
      compareModelTier(prev.identity, cur.identity) === 1
    ) {
      const curStartSig = switchSignals[cur.startIdx];
      const nextStartSig = switchSignals[next.startIdx];

      const entryByUser = curStartSig?.precededByUserInput === true;
      const exitByUser = nextStartSig?.precededByUserInput === true;
      let exitByPlanMode = nextStartSig?.precededByExitPlanMode === true;
      if (!exitByPlanMode) {
        for (let idx = cur.startIdx; idx <= cur.endIdx; idx += 1) {
          const sig = switchSignals[idx];
          if (
            sig?.hasExitPlanMode === true ||
            (idx > cur.startIdx &&
              sig?.precededByExitPlanMode === true &&
              inPlanModeBefore[idx] !== true)
          ) {
            exitByPlanMode = true;
            break;
          }
        }
      }
      const entryByPlanMode =
        inPlanModeBefore[cur.startIdx] === true || curStartSig?.hasEnterPlanMode === true;

      const intentionalBoundary = (entryByUser || entryByPlanMode) && (exitByUser || exitByPlanMode);
      if (!intentionalBoundary) {
        dipWithinWindow = true;
        for (let k = cur.startIdx; k <= next.startIdx; k += 1) {
          const gapMs = ordered[k]!.timestampMs - ordered[k - 1]!.timestampMs;
          if (gapMs < 0 || gapMs > MAX_CHAIN_GAP_MS) {
            dipWithinWindow = false;
            break;
          }
        }
      }
    }

    if (dipWithinWindow && next !== null) {
      cur.isDip = true;
      next.skipSwitch = true;
      const affected: number[] = [];
      for (let k = cur.startIdx; k <= cur.endIdx; k += 1) {
        affected.push(k + 1);
        hardTurnSet.add(k + 1);
      }
      // Anchor notification timestamp at confirmation turn (when model returned to A)
      const confirmedTs = ordered[next.startIdx]!.timestampMs;
      events.push({
        severity: 'hard',
        kind: 'transient_downgrade_dip',
        turnIndex: cur.startIdx + 1,
        affectedTurns: affected,
        anchorTimestampMs: confirmedTs,
        modelKey: `${prev.identity.baselineKey}->${cur.identity.baselineKey}`,
        summaryZh: `临时降级：${prev.identity.canonicalLabel} → ${cur.identity.canonicalLabel}（${runLen} 轮后恢复）`,
        summaryEn: `Temporary downgrade: ${prev.identity.canonicalLabel} → ${cur.identity.canonicalLabel} (${runLen} turn${runLen > 1 ? 's' : ''})`,
        detailZh: `第 ${cur.startIdx + 1}${runLen > 1 ? `–${cur.endIdx + 1}` : ''} 轮短暂切到低档模型，随后恢复原模型`,
        detailEn: `Briefly dropped to a lower model on turn ${cur.startIdx + 1}${runLen > 1 ? `–${cur.endIdx + 1}` : ''} before returning`,
      });
    } else if (!cur.isDip && !cur.skipSwitch) {
      const differs =
        cur.identity.family !== prev.identity.family ||
        (cur.identity.effort !== 'unspecified' &&
          prev.identity.effort !== 'unspecified' &&
          cur.identity.effort !== prev.identity.effort);
      if (differs) {
        events.push({
          severity: 'switch',
          kind: 'model_switch',
          turnIndex: cur.startIdx + 1,
          affectedTurns: [cur.startIdx + 1],
          anchorTimestampMs: ordered[cur.startIdx]!.timestampMs,
          modelKey: `${prev.identity.baselineKey}->${cur.identity.baselineKey}`,
          summaryZh: `切换模型：${prev.identity.canonicalLabel} → ${cur.identity.canonicalLabel}`,
          summaryEn: `Switched model: ${prev.identity.canonicalLabel} → ${cur.identity.canonicalLabel}`,
        });
      }
    }
  }

  // 4. Suspected fingerprint: telemetry_drift (contiguous >= 3 turns vs personal baseline)
  if (baselineIndex) {
    interface DriftTurnInfo {
      idx: number;
      thinkTokens: number;
      thinkShare: number;
      tps: number | null;
      ttft: number | null;
    }
    const flushDriftRun = (run: DriftTurnInfo[], identity: ModelIdentity) => {
      if (run.length < 3) return;
      let mergedStart = -1;
      let mergedEnd = -1;
      let bestSummaryStats: {
        winThink: number;
        baseThinkP50: number;
        winTps: number | null;
        baseTpsP50: number | null;
        winTtft: number | null;
        baseTtftP50: number | null;
        speedSpiked: boolean;
        ttftDropped: boolean;
      } | null = null;

      const emitMerged = () => {
        if (mergedStart < 0 || mergedEnd < mergedStart || !bestSummaryStats) return;
        const firstInfo = run[mergedStart]!;
        // Anchor at the 3rd turn (earliest turn that confirms this 3-turn drift run)
        // so newly confirmed drifts stay unread and extending a run to 4+ turns keeps a stable key.
        const confirmInfo = run[Math.min(mergedStart + 2, mergedEnd)]!;
        const affected: number[] = [];
        for (let k = mergedStart; k <= mergedEnd; k += 1) {
          affected.push(run[k]!.idx + 1);
        }
        const withCliff = hasCacheCliffAround(ordered, compactions, firstInfo.idx);
        const thinkPct = Math.round(bestSummaryStats.winThink * 100);
        const baseThinkPct = Math.round(bestSummaryStats.baseThinkP50 * 100);
        const detailPartsZh: string[] = [`思考占比 ${thinkPct}%（平时 ${baseThinkPct}%）`];
        const detailPartsEn: string[] = [`thinking ${thinkPct}% (typical ${baseThinkPct}%)`];
        if (
          bestSummaryStats.speedSpiked &&
          bestSummaryStats.winTps !== null &&
          bestSummaryStats.baseTpsP50 !== null
        ) {
          detailPartsZh.push(
            `速度 ${Math.round(bestSummaryStats.winTps)} tok/s（平时 ${Math.round(bestSummaryStats.baseTpsP50)}）`,
          );
          detailPartsEn.push(
            `speed ${Math.round(bestSummaryStats.winTps)} tok/s (typical ${Math.round(bestSummaryStats.baseTpsP50)})`,
          );
        }
        if (
          bestSummaryStats.ttftDropped &&
          bestSummaryStats.winTtft !== null &&
          bestSummaryStats.baseTtftP50 !== null
        ) {
          detailPartsZh.push(
            `首字 ${(bestSummaryStats.winTtft / 1000).toFixed(1)}s（平时 ${(bestSummaryStats.baseTtftP50 / 1000).toFixed(1)}s）`,
          );
          detailPartsEn.push(
            `TTFT ${(bestSummaryStats.winTtft / 1000).toFixed(1)}s (typical ${(bestSummaryStats.baseTtftP50 / 1000).toFixed(1)}s)`,
          );
        }
        if (withCliff) {
          detailPartsZh.push('缓存突然失效');
          detailPartsEn.push('cache dropped');
        }
        const suspectedTargetModel = matchSuspectedTargetModel({
          currentIdentity: identity,
          baseThinkP50: bestSummaryStats.baseThinkP50,
          baseTpsP50: bestSummaryStats.baseTpsP50,
          baseTtftP50: bestSummaryStats.baseTtftP50,
          winThink: bestSummaryStats.winThink,
          winTps: bestSummaryStats.winTps,
          winTtft: bestSummaryStats.winTtft,
          speedSpiked: bestSummaryStats.speedSpiked,
          ttftDropped: bestSummaryStats.ttftDropped,
          baselineIndex,
          conversationId,
          beforeTimestampMs: ordered[firstInfo.idx]!.timestampMs,
        });
        events.push({
          severity: 'suspected',
          kind: 'telemetry_drift',
          turnIndex: firstInfo.idx + 1,
          affectedTurns: affected,
          anchorTimestampMs: ordered[confirmInfo.idx]!.timestampMs,
          modelKey: identity.baselineKey,
          summaryZh: suspectedTargetModel
            ? `${identity.canonicalLabel} 连续 ${affected.length} 轮表现接近 ${suspectedTargetModel}`
            : `连续 ${affected.length} 轮与 ${identity.canonicalLabel} 平时表现不符`,
          summaryEn: suspectedTargetModel
            ? `${identity.canonicalLabel} behaved like ${suspectedTargetModel} for ${affected.length} turns`
            : `${affected.length} turns diverged from typical ${identity.canonicalLabel} behavior`,
          detailZh: detailPartsZh.join(' · '),
          detailEn: detailPartsEn.join(' · '),
          ...(withCliff ? { withCacheCliff: true } : {}),
          ...(suspectedTargetModel ? { suspectedTargetModel } : {}),
        });
        mergedStart = -1;
        mergedEnd = -1;
        bestSummaryStats = null;
      };

      const queryCache: { current: BaselineQueryCache | null } = { current: null };
      for (let w = 0; w + 2 < run.length; w += 1) {
        const a = run[w]!;
        const b = run[w + 1]!;
        const c = run[w + 2]!;
        const maxThink = Math.max(a.thinkShare, b.thinkShare, c.thinkShare);
        // Since thinkThreshold = min(thinkP25 * 0.55, 0.2) <= 0.2 and ALL 3 turns must collapse,
        // skip baseline lookup whenever any turn has thinkShare >= 0.2 or raw thinking >= 120 tok.
        if (
          maxThink >= 0.2 ||
          a.thinkTokens >= DRIFT_MAX_THINKING_TOKENS ||
          b.thinkTokens >= DRIFT_MAX_THINKING_TOKENS ||
          c.thinkTokens >= DRIFT_MAX_THINKING_TOKENS
        ) {
          continue;
        }

        const baseline = baselineIndex.query(
          identity.baselineKey,
          conversationId,
          ordered[a.idx]!.timestampMs,
          queryCache,
        );
        if (baseline.thinkP25 === null || baseline.thinkP50 === null) continue;
        if (baseline.tpsP75 === null && baseline.ttftP25 === null) continue;

        const thinkThreshold = Math.min(baseline.thinkP25 * 0.55, 0.2);
        const thinkCollapsed = maxThink < thinkThreshold;
        if (!thinkCollapsed) continue;
        const winThink = median3(a.thinkShare, b.thinkShare, c.thinkShare);

        const allTps = a.tps !== null && b.tps !== null && c.tps !== null;
        const winTps = allTps ? median3(a.tps!, b.tps!, c.tps!) : null;
        const speedSpiked =
          baseline.tpsP75 !== null && winTps !== null && winTps > baseline.tpsP75 * 1.35;

        const allTtft = a.ttft !== null && b.ttft !== null && c.ttft !== null;
        const winTtft = allTtft ? median3(a.ttft!, b.ttft!, c.ttft!) : null;
        const ttftDropped =
          baseline.ttftP25 !== null && winTtft !== null && winTtft < baseline.ttftP25 * 0.6;

        if (speedSpiked || ttftDropped) {
          if (mergedStart < 0) {
            mergedStart = w;
            mergedEnd = w + 2;
            bestSummaryStats = {
              winThink,
              baseThinkP50: baseline.thinkP50,
              winTps,
              baseTpsP50: baseline.tpsP50,
              winTtft,
              baseTtftP50: baseline.ttftP50,
              speedSpiked,
              ttftDropped,
            };
          } else if (w <= mergedEnd + 1) {
            mergedEnd = Math.max(mergedEnd, w + 2);
          } else {
            emitMerged();
            mergedStart = w;
            mergedEnd = w + 2;
            bestSummaryStats = {
              winThink,
              baseThinkP50: baseline.thinkP50,
              winTps,
              baseTpsP50: baseline.tpsP50,
              winTtft,
              baseTtftP50: baseline.ttftP50,
              speedSpiked,
              ttftDropped,
            };
          }
        }
      }
      emitMerged();
    };

    let curRun: DriftTurnInfo[] = [];
    let curIdentity: ModelIdentity | null = null;
    for (let i = 0; i < ordered.length; i += 1) {
      const rec = ordered[i]!;
      const id = identities[i]!;
      const ev = evidences[i];
      const outTok = Math.max(0, Math.trunc(rec.outputTokens));
      const hasKnownThinking =
        (typeof rec.thinkingTokens === 'number' && rec.thinkingTokens > 0 && rec.thinkingTokens <= outTok) ||
        ev?.thinkingState === 'explicit_zero';
      const qualifies =
        !hardTurnSet.has(i + 1) &&
        id.family !== 'unknown' &&
        !id.isOrchestratorWrapper &&
        id.tierGroup === 'gemini' &&
        id.isReasoningModel &&
        outTok >= 80 &&
        hasKnownThinking;

      if (!qualifies) {
        if (curIdentity) flushDriftRun(curRun, curIdentity);
        curRun = [];
        curIdentity = null;
        continue;
      }

      if (curRun.length > 0 && curIdentity) {
        const prevIdx = curRun[curRun.length - 1]!.idx;
        const gapMs = rec.timestampMs - ordered[prevIdx]!.timestampMs;
        if (
          prevIdx !== i - 1 ||
          curIdentity.baselineKey !== id.baselineKey ||
          gapMs < 0 ||
          gapMs > MAX_CHAIN_GAP_MS ||
          compactions.has(i + 1)
        ) {
          flushDriftRun(curRun, curIdentity);
          curRun = [];
          curIdentity = null;
        }
      }

      const thinkTok =
        typeof rec.thinkingTokens === 'number' && rec.thinkingTokens > 0 ? rec.thinkingTokens : 0;
      const rawTps =
        typeof rec.streamingMs === 'number' &&
        Number.isFinite(rec.streamingMs) &&
        rec.streamingMs >= MIN_TPS_STREAMING_MS
          ? outTok / (rec.streamingMs / 1000)
          : null;
      const tps =
        rawTps !== null && Number.isFinite(rawTps) && rawTps > 0 && rawTps <= MAX_REALISTIC_TPS
          ? rawTps
          : null;
      const ttft =
        typeof rec.ttftMs === 'number' && Number.isFinite(rec.ttftMs) && rec.ttftMs >= 0
          ? rec.ttftMs
          : null;

      curIdentity = id;
      curRun.push({ idx: i, thinkTokens: thinkTok, thinkShare: thinkTok / outTok, tps, ttft });
    }
    if (curIdentity) flushDriftRun(curRun, curIdentity);
  }

  // Sort events chronologically and build per-turn map (hard > suspected > switch)
  events.sort((a, b) =>
    a.turnIndex !== b.turnIndex
      ? a.turnIndex - b.turnIndex
      : SEVERITY_PRIORITY[b.severity] - SEVERITY_PRIORITY[a.severity],
  );

  const eventsByTurn = new Map<number, RoutingEvent>();
  let hardCount = 0;
  let suspectedCount = 0;
  let switchCount = 0;
  let latestHard: RoutingEvent | undefined;
  let latestSuspected: RoutingEvent | undefined;

  for (const ev of events) {
    if (ev.severity === 'hard') {
      hardCount += 1;
      if (
        !latestHard ||
        ev.anchorTimestampMs > latestHard.anchorTimestampMs ||
        (ev.anchorTimestampMs === latestHard.anchorTimestampMs && ev.turnIndex >= latestHard.turnIndex)
      ) {
        latestHard = ev;
      }
    } else if (ev.severity === 'suspected') {
      suspectedCount += 1;
      if (
        !latestSuspected ||
        ev.anchorTimestampMs > latestSuspected.anchorTimestampMs ||
        (ev.anchorTimestampMs === latestSuspected.anchorTimestampMs &&
          ev.turnIndex >= latestSuspected.turnIndex)
      ) {
        latestSuspected = ev;
      }
    } else {
      switchCount += 1;
    }

    for (const t of ev.affectedTurns) {
      const existing = eventsByTurn.get(t);
      if (!existing || SEVERITY_PRIORITY[ev.severity] > SEVERITY_PRIORITY[existing.severity]) {
        eventsByTurn.set(t, ev);
      }
    }
  }

  const status: SessionRoutingHealth['status'] =
    hardCount > 0 ? 'hard' : suspectedCount > 0 ? 'suspected' : 'ok';
  const latestAnomaly = latestHard ?? latestSuspected;
  const anomalyEventKeys: string[] = [];
  const seenAnomalyKeys = new Set<string>();
  for (const ev of events) {
    if (ev.severity !== 'hard' && ev.severity !== 'suspected') continue;
    const key = routingEventKey(conversationId, ev);
    if (!seenAnomalyKeys.has(key)) {
      seenAnomalyKeys.add(key);
      anomalyEventKeys.push(key);
    }
  }

  return {
    health: {
      status,
      hardCount,
      suspectedCount,
      switchCount,
      ...(latestAnomaly ? { latestAnomaly } : {}),
      ...(anomalyEventKeys.length > 0 ? { anomalyEventKeys } : {}),
      evidenceRevision: revToken,
    },
    events,
    eventsByTurn,
  };
}

/**
 * Projects unread routing counts & status onto a session's health record against acknowledged `readEventKeys`,
 * while preserving the raw totals so per-turn request filters remain intact.
 */
export function applySessionRoutingReadKeys(
  conversationId: string,
  analysis: SessionRoutingAnalysis,
  readEventKeys: ReadonlySet<string> | undefined,
): SessionRoutingHealth {
  const base = analysis.health;
  if (!readEventKeys || readEventKeys.size === 0 || base.status === 'ok') {
    return base;
  }

  let unreadHardCount = 0;
  let unreadSuspectedCount = 0;
  let latestUnreadHard: RoutingEvent | undefined;
  let latestUnreadSuspected: RoutingEvent | undefined;
  const unreadEventKeys: string[] = [];
  const seenUnreadKeys = new Set<string>();

  for (const ev of analysis.events) {
    if (ev.severity !== 'hard' && ev.severity !== 'suspected') continue;
    const key = routingEventKey(conversationId, ev);
    if (readEventKeys.has(key)) continue;
    if (!seenUnreadKeys.has(key)) {
      seenUnreadKeys.add(key);
      unreadEventKeys.push(key);
    }
    if (ev.severity === 'hard') {
      unreadHardCount += 1;
      if (
        !latestUnreadHard ||
        ev.anchorTimestampMs > latestUnreadHard.anchorTimestampMs ||
        (ev.anchorTimestampMs === latestUnreadHard.anchorTimestampMs &&
          ev.turnIndex >= latestUnreadHard.turnIndex)
      ) {
        latestUnreadHard = ev;
      }
    } else {
      unreadSuspectedCount += 1;
      if (
        !latestUnreadSuspected ||
        ev.anchorTimestampMs > latestUnreadSuspected.anchorTimestampMs ||
        (ev.anchorTimestampMs === latestUnreadSuspected.anchorTimestampMs &&
          ev.turnIndex >= latestUnreadSuspected.turnIndex)
      ) {
        latestUnreadSuspected = ev;
      }
    }
  }

  const unreadStatus: SessionRoutingHealth['status'] =
    unreadHardCount > 0 ? 'hard' : unreadSuspectedCount > 0 ? 'suspected' : 'ok';
  const unreadLatestAnomaly = latestUnreadHard ?? latestUnreadSuspected;

  return {
    ...base,
    unreadStatus,
    unreadHardCount,
    unreadSuspectedCount,
    ...(unreadLatestAnomaly ? { unreadLatestAnomaly } : {}),
    unreadEventKeys,
  };
}

export function summarizeDashboardRouting(
  sessions: ReadonlyArray<{
    conversationId: string;
    title: string;
    lastUpdatedMs: number;
    health?: SessionRoutingHealth;
  }>,
  nowMs: number,
): DashboardRoutingSummary {
  const cutoffMs = nowMs - SUMMARY_RECENT_WINDOW_MS;
  let hardCount = 0;
  let suspectedCount = 0;
  let affectedSessionCount = 0;
  let bestSession: { id: string; title: string; anomaly: RoutingEvent } | undefined;

  for (const s of sessions) {
    const h = s.health;
    if (!h || h.status === 'ok' || s.lastUpdatedMs < cutoffMs) continue;
    hardCount += h.hardCount;
    suspectedCount += h.suspectedCount;
    affectedSessionCount += 1;
    if (h.latestAnomaly) {
      const cand = h.latestAnomaly;
      if (
        !bestSession ||
        SEVERITY_PRIORITY[cand.severity] > SEVERITY_PRIORITY[bestSession.anomaly.severity] ||
        (SEVERITY_PRIORITY[cand.severity] === SEVERITY_PRIORITY[bestSession.anomaly.severity] &&
          cand.anchorTimestampMs > bestSession.anomaly.anchorTimestampMs)
      ) {
        bestSession = { id: s.conversationId, title: s.title, anomaly: cand };
      }
    }
  }

  const status: DashboardRoutingSummary['status'] =
    hardCount > 0 ? 'hard' : suspectedCount > 0 ? 'suspected' : 'ok';
  return {
    status,
    hardCount,
    suspectedCount,
    affectedSessionCount,
    ...(bestSession
      ? {
          latestSessionId: bestSession.id,
          latestSessionTitle: bestSession.title,
          latestAnomaly: bestSession.anomaly,
        }
      : {}),
  };
}
