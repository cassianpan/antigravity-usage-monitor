import catalogData from '../../../shared/pricing-catalog.json' with { type: 'json' };

export interface ModelPrice {
  inputPerMillion: number;
  cacheReadPerMillion: number;
  outputPerMillion: number;
  longContextThreshold?: number;
  longInputPerMillion?: number;
  longCacheReadPerMillion?: number;
  longOutputPerMillion?: number;
}

export interface RuleMatch {
  anyContains?: string[];
  anyPrefix?: string[];
  allTokens?: string[];
  anyToken?: string[];
  exactOrSpacePrefix?: string;
}

export interface PricingRule {
  id: string;
  match: RuleMatch;
  price?: ModelPrice;
  cutoff?: string;
  priceBefore?: ModelPrice;
  priceAfter?: ModelPrice;
}

export interface RoutingFamilySpec {
  family: string;
  label: string;
  tierGroup: string;
  familyRank: number;
  reasoningByDefault: boolean;
  matchKeys: readonly string[];
  orchestratorShortKeys?: readonly string[];
}

export interface ParityCasePayload {
  model: string;
  at: string;
  unpriced?: boolean;
  input?: number;
  cacheRead?: number;
  output?: number;
  longContextThreshold?: number;
  longInput?: number;
  longCacheRead?: number;
  longOutput?: number;
}

export interface PricingCatalogJSON {
  version: number;
  revision?: number;
  cutoffs: Record<string, string>;
  leadingNoise: string[];
  trailingNoise: string[];
  gemini4Keywords?: string[];
  gemini4Codenames: Record<string, string>;
  modelEnums: Record<string, string>;
  routingFamilies?: RoutingFamilySpec[];
  rules: PricingRule[];
  parityCases?: ParityCasePayload[];
}

export type CatalogValidationErrorCode =
  | 'payload_too_large'
  | 'invalid_json'
  | 'unsupported_version'
  | 'revision_too_old'
  | 'same_revision_conflict'
  | 'invalid_cutoff'
  | 'insufficient_rules'
  | 'invalid_rule'
  | 'invalid_price'
  | 'invalid_model_enum'
  | 'invalid_routing_family'
  | 'parity_check_failed';

export class CatalogValidationError extends Error {
  public readonly code: CatalogValidationErrorCode;

  constructor(code: CatalogValidationErrorCode, message: string) {
    super(message);
    this.name = 'CatalogValidationError';
    this.code = code;
  }
}

export interface CompiledPricingRule {
  readonly id: string;
  readonly anyContains?: readonly string[];
  readonly anyPrefix?: readonly string[];
  readonly allTokens?: readonly string[];
  readonly anyToken?: readonly string[];
  readonly exactOrSpacePrefix?: string;
  readonly staticPrice?: ModelPrice;
  readonly cutoffMs?: number;
  readonly priceBefore?: ModelPrice;
  readonly priceAfter?: ModelPrice;
}

export interface CompiledModelCatalog {
  readonly version: number;
  readonly revision: number;
  readonly generation: number;
  readonly leadingNoise: ReadonlySet<string>;
  readonly trailingNoise: ReadonlySet<string>;
  readonly gemini4Keywords: readonly string[];
  readonly gemini4Codenames: Readonly<Record<string, string>>;
  readonly modelEnums: ReadonlyMap<number, string>;
  readonly modelEnumValues: ReadonlySet<string>;
  readonly routingFamiliesById: ReadonlyMap<string, RoutingFamilySpec>;
  readonly routingFamilyByMatchKey: ReadonlyMap<string, RoutingFamilySpec>;
  readonly routingFamilyByOrchestratorShortKey: ReadonlyMap<string, RoutingFamilySpec>;
  readonly rules: readonly CompiledPricingRule[];
  readonly keyCache: Map<string, string>;
  readonly rawJson: string;
  readonly canonicalJson: string;
}

export const SUPPORTED_CATALOG_VERSION = 1;
export const MAX_CATALOG_PAYLOAD_BYTES = 512 * 1024;
export const MIN_PRODUCTION_RULES_COUNT = 10;
export const MIN_PRODUCTION_ENUMS_COUNT = 10;
export const MIN_PRODUCTION_PARITY_CASES_COUNT = 10;
export const MAX_ALLOWED_RATE_PER_MILLION = 10_000;

const SAFE_MODEL_ENUM_RE = /^[A-Za-z0-9 .()_-]{1,64}$/;
const POSITIVE_INT_KEY_RE = /^[1-9]\d*$/;
const KEY_CACHE_CAP = 2048;

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v);
}

function canonicalizeJsonValue(value: unknown): string {
  if (value === null || typeof value !== 'object') {
    return JSON.stringify(value);
  }
  if (Array.isArray(value)) {
    return `[${value.map((item) => canonicalizeJsonValue(item)).join(',')}]`;
  }
  const obj = value as Record<string, unknown>;
  const keys = Object.keys(obj).sort();
  const pairs: string[] = [];
  for (const key of keys) {
    if (obj[key] !== undefined) {
      pairs.push(`${JSON.stringify(key)}:${canonicalizeJsonValue(obj[key])}`);
    }
  }
  return `{${pairs.join(',')}}`;
}

function isAllDigits(s: string): boolean {
  if (s.length === 0) return false;
  for (let i = 0; i < s.length; i += 1) {
    const c = s.charCodeAt(i);
    if (c < 48 || c > 57) return false;
  }
  return true;
}

function validateNonEmptyLowercasedList(
  raw: unknown,
  field: string,
): string[] | undefined {
  if (raw === undefined) return undefined;
  if (!Array.isArray(raw) || raw.length === 0) {
    throw new CatalogValidationError('invalid_rule', `${field} must be a non-empty array`);
  }
  const out: string[] = [];
  for (const item of raw) {
    if (typeof item !== 'string' || !item.trim()) {
      throw new CatalogValidationError('invalid_rule', `${field} contains empty entry`);
    }
    out.push(item.trim().toLowerCase());
  }
  return out;
}

function validateRate(v: unknown, context: string): number {
  if (typeof v !== 'number' || !Number.isFinite(v) || v < 0 || v > MAX_ALLOWED_RATE_PER_MILLION) {
    throw new CatalogValidationError('invalid_price', `${context} rate out of range`);
  }
  return v;
}

function validatePricePayload(raw: unknown, context: string): ModelPrice {
  if (!isRecord(raw)) {
    throw new CatalogValidationError('invalid_price', `${context} must be an object`);
  }
  const inputPerMillion = validateRate(raw.inputPerMillion, `${context}.inputPerMillion`);
  const cacheReadPerMillion = validateRate(raw.cacheReadPerMillion, `${context}.cacheReadPerMillion`);
  const outputPerMillion = validateRate(raw.outputPerMillion, `${context}.outputPerMillion`);

  if (raw.longContextThreshold !== undefined) {
    if (
      typeof raw.longContextThreshold !== 'number' ||
      !Number.isInteger(raw.longContextThreshold) ||
      raw.longContextThreshold <= 0
    ) {
      throw new CatalogValidationError('invalid_price', `${context}.longContextThreshold invalid`);
    }
    const longInputPerMillion = validateRate(raw.longInputPerMillion, `${context}.longInputPerMillion`);
    const longCacheReadPerMillion = validateRate(
      raw.longCacheReadPerMillion,
      `${context}.longCacheReadPerMillion`,
    );
    const longOutputPerMillion = validateRate(raw.longOutputPerMillion, `${context}.longOutputPerMillion`);
    return {
      inputPerMillion,
      cacheReadPerMillion,
      outputPerMillion,
      longContextThreshold: raw.longContextThreshold,
      longInputPerMillion,
      longCacheReadPerMillion,
      longOutputPerMillion,
    };
  }

  if (
    raw.longInputPerMillion !== undefined ||
    raw.longCacheReadPerMillion !== undefined ||
    raw.longOutputPerMillion !== undefined
  ) {
    throw new CatalogValidationError(
      'invalid_price',
      `${context} specifies long rates without longContextThreshold`,
    );
  }
  return { inputPerMillion, cacheReadPerMillion, outputPerMillion };
}

export function normalizePricingKeyWithCatalog(
  rawModel: string,
  catalog: CompiledModelCatalog,
): string {
  const cached = catalog.keyCache.get(rawModel);
  if (cached !== undefined) return cached;

  const trimmed = rawModel.trim().toLowerCase();
  if (!trimmed) {
    catalog.keyCache.set(rawModel, '');
    return '';
  }

  const tokens = trimmed.split(/[\/\-_()\s]+/).filter((tok) => tok.length > 0);
  while (tokens.length > 1 && catalog.leadingNoise.has(tokens[0])) {
    tokens.shift();
  }
  while (tokens.length > 1) {
    const last = tokens[tokens.length - 1];
    const isEightDigitDate = last.length === 8 && isAllDigits(last);
    if (isEightDigitDate || catalog.trailingNoise.has(last)) {
      tokens.pop();
    } else {
      break;
    }
  }

  const merged: string[] = [];
  let i = 0;
  while (i < tokens.length) {
    const tok = tokens[i];
    if (
      i + 1 < tokens.length &&
      isAllDigits(tok) &&
      isAllDigits(tokens[i + 1]) &&
      tokens[i + 1].length === 1
    ) {
      merged.push(`${tok}.${tokens[i + 1]}`);
      i += 2;
    } else {
      merged.push(tok);
      i += 1;
    }
  }

  const joined = merged.join(' ');
  const computed = catalog.gemini4Codenames[joined] ?? joined;
  if (catalog.keyCache.size >= KEY_CACHE_CAP) {
    catalog.keyCache.clear();
  }
  catalog.keyCache.set(rawModel, computed);
  return computed;
}

export function isGemini4NormalizedKeyWithCatalog(
  key: string,
  catalog: CompiledModelCatalog,
): boolean {
  if (key.startsWith('gemini 4') || key.includes('gemini 4')) return true;
  for (const kw of catalog.gemini4Keywords) {
    if (key.includes(kw)) return true;
  }
  return false;
}

function compiledRuleMatches(
  key: string,
  tokens: Set<string>,
  rule: CompiledPricingRule,
): boolean {
  if (rule.anyContains && !rule.anyContains.some((s) => key.includes(s))) {
    return false;
  }
  if (rule.anyPrefix && !rule.anyPrefix.some((p) => key.startsWith(p))) {
    return false;
  }
  if (rule.allTokens && !rule.allTokens.every((t) => tokens.has(t))) {
    return false;
  }
  if (rule.anyToken && !rule.anyToken.some((t) => tokens.has(t))) {
    return false;
  }
  if (
    rule.exactOrSpacePrefix &&
    key !== rule.exactOrSpacePrefix &&
    !key.startsWith(`${rule.exactOrSpacePrefix} `)
  ) {
    return false;
  }
  return true;
}

export function priceForWithCatalog(
  model: string,
  at: Date | number,
  catalog: CompiledModelCatalog,
): ModelPrice | null {
  const key = normalizePricingKeyWithCatalog(model, catalog);
  if (!key) return null;
  const tokens = new Set<string>(key.split(' ').filter(Boolean));
  const tsMs = typeof at === 'number' ? at : at.getTime();

  for (const rule of catalog.rules) {
    if (!compiledRuleMatches(key, tokens, rule)) continue;
    if (rule.cutoffMs !== undefined && rule.priceBefore && rule.priceAfter) {
      return tsMs >= rule.cutoffMs ? rule.priceAfter : rule.priceBefore;
    }
    if (rule.staticPrice) {
      return rule.staticPrice;
    }
  }
  return null;
}

export interface CompileCatalogOptions {
  minimumRevision?: number;
  generation?: number;
  requireCompleteProductionCatalog?: boolean;
  fallbackRoutingFamilies?: readonly RoutingFamilySpec[];
  rawJson?: string;
}

export function compileModelCatalog(
  raw: unknown,
  options: CompileCatalogOptions = {},
): CompiledModelCatalog {
  const minimumRevision = options.minimumRevision ?? 0;
  const generation = options.generation ?? 1;
  const requireComplete = options.requireCompleteProductionCatalog ?? true;

  if (options.rawJson !== undefined) {
    const byteLength = Buffer.byteLength(options.rawJson, 'utf8');
    if (byteLength > MAX_CATALOG_PAYLOAD_BYTES) {
      throw new CatalogValidationError('payload_too_large', `Payload too large (${byteLength} bytes)`);
    }
  }

  if (!isRecord(raw)) {
    throw new CatalogValidationError('invalid_json', 'Catalog root must be an object');
  }

  const version = raw.version;
  if (typeof version !== 'number' || !Number.isInteger(version)) {
    throw new CatalogValidationError('invalid_json', 'Missing integer version');
  }
  if (version !== SUPPORTED_CATALOG_VERSION) {
    throw new CatalogValidationError('unsupported_version', `Unsupported version ${version}`);
  }

  const revision = raw.revision === undefined ? 0 : raw.revision;
  if (typeof revision !== 'number' || !Number.isInteger(revision) || revision < 0) {
    throw new CatalogValidationError('invalid_json', 'Invalid catalog revision');
  }
  if (revision < minimumRevision) {
    throw new CatalogValidationError(
      'revision_too_old',
      `Revision ${revision} is older than minimum ${minimumRevision}`,
    );
  }

  if (!isRecord(raw.cutoffs)) {
    throw new CatalogValidationError('invalid_cutoff', 'Missing cutoffs map');
  }
  const cutoffMsByKey: Record<string, number> = {};
  for (const [key, val] of Object.entries(raw.cutoffs)) {
    const trimmedKey = key.trim();
    if (!trimmedKey || typeof val !== 'string') {
      throw new CatalogValidationError('invalid_cutoff', `Invalid cutoff entry ${key}`);
    }
    const parsedMs = Date.parse(val);
    if (!Number.isFinite(parsedMs)) {
      throw new CatalogValidationError('invalid_cutoff', `Unparseable cutoff ISO date for ${key}`);
    }
    cutoffMsByKey[trimmedKey] = parsedMs;
  }

  if (!Array.isArray(raw.rules)) {
    throw new CatalogValidationError('insufficient_rules', 'Missing rules array');
  }
  if (requireComplete && raw.rules.length < MIN_PRODUCTION_RULES_COUNT) {
    throw new CatalogValidationError('insufficient_rules', `Too few rules (${raw.rules.length})`);
  }
  if (raw.rules.length === 0) {
    throw new CatalogValidationError('insufficient_rules', 'Rules array is empty');
  }

  const compiledRules: CompiledPricingRule[] = [];
  for (const item of raw.rules) {
    if (!isRecord(item) || typeof item.id !== 'string' || !item.id.trim() || !isRecord(item.match)) {
      throw new CatalogValidationError('invalid_rule', 'Malformed rule object');
    }
    const id = item.id.trim();
    const match = item.match;
    const anyContains = validateNonEmptyLowercasedList(match.anyContains, `${id}.anyContains`);
    const anyPrefix = validateNonEmptyLowercasedList(match.anyPrefix, `${id}.anyPrefix`);
    const allTokens = validateNonEmptyLowercasedList(match.allTokens, `${id}.allTokens`);
    const anyToken = validateNonEmptyLowercasedList(match.anyToken, `${id}.anyToken`);
    let exactOrSpacePrefix: string | undefined;
    if (match.exactOrSpacePrefix !== undefined) {
      if (typeof match.exactOrSpacePrefix !== 'string' || !match.exactOrSpacePrefix.trim()) {
        throw new CatalogValidationError('invalid_rule', `${id}.exactOrSpacePrefix is empty`);
      }
      exactOrSpacePrefix = match.exactOrSpacePrefix.trim().toLowerCase();
    }

    if (!anyContains && !anyPrefix && !allTokens && !anyToken && !exactOrSpacePrefix) {
      throw new CatalogValidationError('invalid_rule', `${id} has no match criteria`);
    }

    if (item.cutoff !== undefined) {
      if (typeof item.cutoff !== 'string' || cutoffMsByKey[item.cutoff] === undefined) {
        throw new CatalogValidationError('invalid_cutoff', `${id} references unknown cutoff`);
      }
      const priceBefore = validatePricePayload(item.priceBefore, `${id}.priceBefore`);
      const priceAfter = validatePricePayload(item.priceAfter, `${id}.priceAfter`);
      compiledRules.push({
        id,
        anyContains,
        anyPrefix,
        allTokens,
        anyToken,
        exactOrSpacePrefix,
        cutoffMs: cutoffMsByKey[item.cutoff],
        priceBefore,
        priceAfter,
      });
    } else {
      const staticPrice = validatePricePayload(item.price, `${id}.price`);
      compiledRules.push({
        id,
        anyContains,
        anyPrefix,
        allTokens,
        anyToken,
        exactOrSpacePrefix,
        staticPrice,
      });
    }
  }

  if (!isRecord(raw.modelEnums)) {
    throw new CatalogValidationError('invalid_model_enum', 'Missing modelEnums object');
  }
  const modelEnums = new Map<number, string>();
  for (const [rawKey, rawVal] of Object.entries(raw.modelEnums)) {
    if (!POSITIVE_INT_KEY_RE.test(rawKey)) {
      throw new CatalogValidationError('invalid_model_enum', `Invalid enum key ${rawKey}`);
    }
    const intKey = Number.parseInt(rawKey, 10);
    if (!Number.isSafeInteger(intKey) || intKey <= 0 || typeof rawVal !== 'string') {
      throw new CatalogValidationError('invalid_model_enum', `Invalid enum entry ${rawKey}`);
    }
    const trimmed = rawVal.trim();
    if (!SAFE_MODEL_ENUM_RE.test(trimmed)) {
      throw new CatalogValidationError('invalid_model_enum', `Unsafe model enum label for ${rawKey}`);
    }
    modelEnums.set(intKey, trimmed);
  }
  if (requireComplete && modelEnums.size < MIN_PRODUCTION_ENUMS_COUNT) {
    throw new CatalogValidationError(
      'invalid_model_enum',
      `Too few modelEnums (${modelEnums.size})`,
    );
  }

  if (!Array.isArray(raw.leadingNoise)) {
    throw new CatalogValidationError('invalid_json', 'Missing or invalid leadingNoise array');
  }
  const leadingNoise = new Set<string>();
  for (const item of raw.leadingNoise) {
    if (typeof item !== 'string' || !item.trim()) {
      throw new CatalogValidationError('invalid_json', 'leadingNoise contains non-string or empty entry');
    }
    leadingNoise.add(item.trim().toLowerCase());
  }
  if (requireComplete && leadingNoise.size === 0) {
    throw new CatalogValidationError('invalid_json', 'leadingNoise must be non-empty');
  }

  if (!Array.isArray(raw.trailingNoise)) {
    throw new CatalogValidationError('invalid_json', 'Missing or invalid trailingNoise array');
  }
  const trailingNoise = new Set<string>();
  for (const item of raw.trailingNoise) {
    if (typeof item !== 'string' || !item.trim()) {
      throw new CatalogValidationError('invalid_json', 'trailingNoise contains non-string or empty entry');
    }
    trailingNoise.add(item.trim().toLowerCase());
  }
  if (requireComplete && trailingNoise.size === 0) {
    throw new CatalogValidationError('invalid_json', 'trailingNoise must be non-empty');
  }

  if (!isRecord(raw.gemini4Codenames)) {
    throw new CatalogValidationError('invalid_json', 'Missing or invalid gemini4Codenames object');
  }
  const gemini4Codenames: Record<string, string> = {};
  for (const [k, v] of Object.entries(raw.gemini4Codenames)) {
    if (typeof v !== 'string' || !k.trim() || !v.trim()) {
      throw new CatalogValidationError('invalid_json', 'gemini4Codenames contains invalid key or value');
    }
    gemini4Codenames[k.trim().toLowerCase()] = v.trim().toLowerCase();
  }
  if (requireComplete && Object.keys(gemini4Codenames).length === 0) {
    throw new CatalogValidationError('invalid_json', 'gemini4Codenames must be non-empty');
  }

  let gemini4Keywords: string[];
  if (raw.gemini4Keywords !== undefined) {
    if (!Array.isArray(raw.gemini4Keywords) || raw.gemini4Keywords.length === 0) {
      throw new CatalogValidationError('invalid_json', 'gemini4Keywords must be a non-empty string array');
    }
    const cleaned: string[] = [];
    for (const item of raw.gemini4Keywords) {
      if (typeof item !== 'string' || !item.trim()) {
        throw new CatalogValidationError('invalid_json', 'gemini4Keywords contains non-string or empty entry');
      }
      cleaned.push(item.trim().toLowerCase());
    }
    gemini4Keywords = cleaned;
  } else {
    const derived = new Set<string>(['neon', 'hydrogen', 'carbon', 'argon', 'helium']);
    for (const key of Object.keys(gemini4Codenames)) {
      const last = key.split(' ').at(-1);
      if (last && last !== 'trial') derived.add(last);
    }
    gemini4Keywords = Array.from(derived).sort();
  }

  const routingFamiliesById = new Map<string, RoutingFamilySpec>();
  const routingFamilyByMatchKey = new Map<string, RoutingFamilySpec>();
  const routingFamilyByOrchestratorShortKey = new Map<string, RoutingFamilySpec>();

  let rawFamilies: unknown[] | undefined;
  if (raw.routingFamilies !== undefined) {
    if (!Array.isArray(raw.routingFamilies) || (requireComplete && raw.routingFamilies.length === 0)) {
      throw new CatalogValidationError('invalid_routing_family', 'routingFamilies must be a non-empty array');
    }
    rawFamilies = raw.routingFamilies;
  } else if (options.fallbackRoutingFamilies) {
    rawFamilies = [...options.fallbackRoutingFamilies];
  } else {
    rawFamilies = [];
  }

  for (const item of rawFamilies) {
    if (!isRecord(item)) {
      throw new CatalogValidationError('invalid_routing_family', 'Routing family entry must be an object');
    }
    const family = typeof item.family === 'string' ? item.family.trim() : '';
    const label = typeof item.label === 'string' ? item.label.trim() : '';
    const tierGroup = typeof item.tierGroup === 'string' ? item.tierGroup.trim() : '';
    const familyRank = item.familyRank;
    const reasoningByDefault = item.reasoningByDefault;
    if (
      !family ||
      family.length > 64 ||
      !label ||
      label.length > 64 ||
      !tierGroup ||
      tierGroup.length > 32 ||
      typeof familyRank !== 'number' ||
      !Number.isInteger(familyRank) ||
      familyRank < -10_000 ||
      familyRank > 10_000 ||
      typeof reasoningByDefault !== 'boolean' ||
      !Array.isArray(item.matchKeys) ||
      item.matchKeys.length === 0
    ) {
      throw new CatalogValidationError('invalid_routing_family', `Invalid routing family ${family || '<empty>'}`);
    }
    const matchKeys: string[] = [];
    for (const mk of item.matchKeys) {
      if (typeof mk !== 'string' || !mk.trim()) {
        throw new CatalogValidationError('invalid_routing_family', `Empty matchKey in ${family}`);
      }
      matchKeys.push(mk.trim().toLowerCase());
    }
    let orchestratorShortKeys: string[] | undefined;
    if (item.orchestratorShortKeys !== undefined) {
      if (!Array.isArray(item.orchestratorShortKeys)) {
        throw new CatalogValidationError('invalid_routing_family', `Invalid orchestratorShortKeys in ${family}`);
      }
      orchestratorShortKeys = [];
      for (const sk of item.orchestratorShortKeys) {
        if (typeof sk !== 'string' || !sk.trim()) {
          throw new CatalogValidationError('invalid_routing_family', `Empty orchestratorShortKey in ${family}`);
        }
        orchestratorShortKeys.push(sk.trim().toLowerCase());
      }
    }
    const spec: RoutingFamilySpec = {
      family,
      label,
      tierGroup,
      familyRank,
      reasoningByDefault,
      matchKeys,
      ...(orchestratorShortKeys ? { orchestratorShortKeys } : {}),
    };
    routingFamiliesById.set(family, spec);
    for (const mk of matchKeys) {
      routingFamilyByMatchKey.set(mk, spec);
    }
    if (orchestratorShortKeys) {
      for (const sk of orchestratorShortKeys) {
        routingFamilyByOrchestratorShortKey.set(sk, spec);
      }
    }
  }

  const rawJson = options.rawJson ?? JSON.stringify(raw);
  const compiled: CompiledModelCatalog = {
    version,
    revision,
    generation,
    leadingNoise,
    trailingNoise,
    gemini4Keywords,
    gemini4Codenames,
    modelEnums,
    modelEnumValues: new Set<string>(modelEnums.values()),
    routingFamiliesById,
    routingFamilyByMatchKey,
    routingFamilyByOrchestratorShortKey,
    rules: compiledRules,
    keyCache: new Map<string, string>(),
    rawJson,
    canonicalJson: canonicalizeJsonValue(raw),
  };

  // Built-in parity self-check
  if (raw.parityCases !== undefined && !Array.isArray(raw.parityCases)) {
    throw new CatalogValidationError('invalid_json', 'parityCases must be an array');
  }
  if (Array.isArray(raw.parityCases) && raw.parityCases.length > 0) {
    if (requireComplete && raw.parityCases.length < MIN_PRODUCTION_PARITY_CASES_COUNT) {
      throw new CatalogValidationError(
        'parity_check_failed',
        `Too few parityCases (${raw.parityCases.length})`,
      );
    }
    for (let idx = 0; idx < raw.parityCases.length; idx += 1) {
      const tc = raw.parityCases[idx];
      if (!isRecord(tc) || typeof tc.model !== 'string' || typeof tc.at !== 'string') {
        throw new CatalogValidationError('parity_check_failed', `Case #${idx} malformed`);
      }
      const atMs = Date.parse(tc.at);
      if (!Number.isFinite(atMs)) {
        throw new CatalogValidationError('parity_check_failed', `Case #${idx} invalid timestamp`);
      }
      const actual = priceForWithCatalog(tc.model, atMs, compiled);
      if (tc.unpriced === true) {
        if (actual !== null) {
          throw new CatalogValidationError(
            'parity_check_failed',
            `Case #${idx} (${tc.model}) expected unpriced`,
          );
        }
        continue;
      }
      if (
        actual === null ||
        typeof tc.input !== 'number' ||
        typeof tc.cacheRead !== 'number' ||
        typeof tc.output !== 'number' ||
        Math.abs(actual.inputPerMillion - tc.input) >= 1e-9 ||
        Math.abs(actual.cacheReadPerMillion - tc.cacheRead) >= 1e-9 ||
        Math.abs(actual.outputPerMillion - tc.output) >= 1e-9 ||
        actual.longContextThreshold !== tc.longContextThreshold
      ) {
        throw new CatalogValidationError(
          'parity_check_failed',
          `Case #${idx} (${tc.model}) rate mismatch`,
        );
      }
      if (tc.longContextThreshold !== undefined) {
        if (
          typeof tc.longInput !== 'number' ||
          typeof tc.longCacheRead !== 'number' ||
          typeof tc.longOutput !== 'number' ||
          Math.abs((actual.longInputPerMillion ?? -1) - tc.longInput) >= 1e-9 ||
          Math.abs((actual.longCacheReadPerMillion ?? -1) - tc.longCacheRead) >= 1e-9 ||
          Math.abs((actual.longOutputPerMillion ?? -1) - tc.longOutput) >= 1e-9
        ) {
          throw new CatalogValidationError(
            'parity_check_failed',
            `Case #${idx} (${tc.model}) long-context rate mismatch`,
          );
        }
      }
    }
  } else if (requireComplete) {
    throw new CatalogValidationError('parity_check_failed', 'Missing parityCases in production catalog');
  }

  return compiled;
}

export function compileModelCatalogFromJson(
  rawJson: string,
  options: Omit<CompileCatalogOptions, 'rawJson'> = {},
): CompiledModelCatalog {
  const byteLength = Buffer.byteLength(rawJson, 'utf8');
  if (byteLength > MAX_CATALOG_PAYLOAD_BYTES) {
    throw new CatalogValidationError('payload_too_large', `Payload too large (${byteLength} bytes)`);
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(rawJson);
  } catch (err) {
    throw new CatalogValidationError(
      'invalid_json',
      err instanceof Error ? err.message : 'Invalid JSON payload',
    );
  }
  return compileModelCatalog(parsed, { ...options, rawJson });
}

function withGeneration(
  catalog: CompiledModelCatalog,
  generation: number,
): CompiledModelCatalog {
  return {
    ...catalog,
    generation,
    keyCache: new Map<string, string>(),
  };
}

const embeddedRawJson = JSON.stringify(catalogData);
const embeddedCatalog: CompiledModelCatalog = compileModelCatalog(catalogData, {
  minimumRevision: 0,
  generation: 1,
  requireCompleteProductionCatalog: true,
  rawJson: embeddedRawJson,
});
const embeddedRoutingFamilies: readonly RoutingFamilySpec[] = Array.from(
  embeddedCatalog.routingFamiliesById.values(),
);

let activeCatalog: CompiledModelCatalog = embeddedCatalog;
let nextGeneration = 1;

type CatalogChangeListener = (next: CompiledModelCatalog) => void;
const changeListeners = new Set<CatalogChangeListener>();

export function subscribeCatalogChanges(listener: CatalogChangeListener): () => void {
  changeListeners.add(listener);
  return () => {
    changeListeners.delete(listener);
  };
}

function notifyCatalogListeners(next: CompiledModelCatalog): void {
  for (const listener of changeListeners) {
    listener(next);
  }
}

export function getEmbeddedCatalog(): CompiledModelCatalog {
  return embeddedCatalog;
}

export function getActiveCatalog(): CompiledModelCatalog {
  return activeCatalog;
}

export function getActiveCatalogGeneration(): number {
  return activeCatalog.generation;
}

export function applyValidatedCatalog(
  raw: unknown,
  options?: {
    rawJson?: string;
    allowSameRevisionReplace?: boolean;
    requireCompleteProductionCatalog?: boolean;
  },
): CompiledModelCatalog | null {
  const minFloor = Math.max(embeddedCatalog.revision, activeCatalog.revision);
  const candidate = compileModelCatalog(raw, {
    minimumRevision: minFloor,
    generation: 0,
    requireCompleteProductionCatalog: options?.requireCompleteProductionCatalog ?? true,
    fallbackRoutingFamilies: embeddedRoutingFamilies,
    rawJson: options?.rawJson,
  });

  if (candidate.revision === activeCatalog.revision) {
    if (candidate.canonicalJson === activeCatalog.canonicalJson) {
      return null;
    }
    if (!options?.allowSameRevisionReplace) {
      throw new CatalogValidationError(
        'same_revision_conflict',
        `Revision ${candidate.revision} conflicts with active catalog content`,
      );
    }
  }

  nextGeneration += 1;
  const activated = withGeneration(candidate, nextGeneration);
  activeCatalog = activated;
  notifyCatalogListeners(activated);
  return activated;
}

export function applyValidatedCatalogJson(
  rawJson: string,
  options?: {
    allowSameRevisionReplace?: boolean;
    requireCompleteProductionCatalog?: boolean;
  },
): CompiledModelCatalog | null {
  const byteLength = Buffer.byteLength(rawJson, 'utf8');
  if (byteLength > MAX_CATALOG_PAYLOAD_BYTES) {
    throw new CatalogValidationError('payload_too_large', `Payload too large (${byteLength} bytes)`);
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(rawJson);
  } catch (err) {
    throw new CatalogValidationError(
      'invalid_json',
      err instanceof Error ? err.message : 'Invalid JSON payload',
    );
  }
  return applyValidatedCatalog(parsed, { ...options, rawJson });
}

export function resetCatalogToBundled(): CompiledModelCatalog {
  nextGeneration += 1;
  const restored = withGeneration(embeddedCatalog, nextGeneration);
  activeCatalog = restored;
  notifyCatalogListeners(restored);
  return restored;
}
