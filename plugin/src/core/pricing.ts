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

interface RuleMatch {
  anyContains?: string[];
  anyPrefix?: string[];
  allTokens?: string[];
  anyToken?: string[];
  exactOrSpacePrefix?: string;
}

interface PricingRule {
  id: string;
  match: RuleMatch;
  price?: ModelPrice;
  cutoff?: string;
  priceBefore?: ModelPrice;
  priceAfter?: ModelPrice;
}

interface PricingCatalogJSON {
  version: number;
  cutoffs: Record<string, string>;
  leadingNoise: string[];
  trailingNoise: string[];
  gemini4Codenames: Record<string, string>;
  rules: PricingRule[];
}

const catalog = catalogData as unknown as PricingCatalogJSON;
const leadingNoiseSet = new Set<string>(catalog.leadingNoise);
const trailingNoiseSet = new Set<string>(catalog.trailingNoise);
const cutoffTimestampsMs: Record<string, number> = {};
for (const [key, iso] of Object.entries(catalog.cutoffs)) {
  cutoffTimestampsMs[key] = Date.parse(iso);
}

const keyCache = new Map<string, string>();
const KEY_CACHE_CAP = 2048;

function isAllDigits(s: string): boolean {
  if (s.length === 0) return false;
  for (let i = 0; i < s.length; i += 1) {
    const c = s.charCodeAt(i);
    if (c < 48 || c > 57) return false;
  }
  return true;
}

function computeNormalizedKey(rawModel: string): string {
  const trimmed = rawModel.trim().toLowerCase();
  if (!trimmed) return '';

  const tokens = trimmed
    .split(/[\/\-_()\s]+/)
    .filter((tok) => tok.length > 0);

  while (tokens.length > 1 && leadingNoiseSet.has(tokens[0])) {
    tokens.shift();
  }

  while (tokens.length > 1) {
    const last = tokens[tokens.length - 1];
    const isEightDigitDate = last.length === 8 && isAllDigits(last);
    if (isEightDigitDate || trailingNoiseSet.has(last)) {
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
  const expanded = catalog.gemini4Codenames[joined];
  return expanded ?? joined;
}

export function normalizePricingKey(rawModel: string): string {
  const cached = keyCache.get(rawModel);
  if (cached !== undefined) return cached;
  const computed = computeNormalizedKey(rawModel);
  if (keyCache.size >= KEY_CACHE_CAP) {
    keyCache.clear();
  }
  keyCache.set(rawModel, computed);
  return computed;
}

function isGemini4NormalizedKey(key: string): boolean {
  return (
    key.startsWith('gemini 4') ||
    key.includes('gemini 4') ||
    key.includes('neon') ||
    key.includes('hydrogen') ||
    key.includes('carbon') ||
    key.includes('argon')
  );
}

export function isGemini4Model(rawModel?: string | null): boolean {
  if (!rawModel) return false;
  const key = normalizePricingKey(rawModel);
  if (!key) return false;
  if (
    key.includes('claude') ||
    key.includes('gpt') ||
    key.startsWith('o1') ||
    key.startsWith('o3') ||
    key.startsWith('o4')
  ) {
    return false;
  }
  return isGemini4NormalizedKey(key);
}

export function isGeminiQuotaFamily(rawModel: string): boolean {
  const key = normalizePricingKey(rawModel);
  if (!key) return false;
  if (
    key.includes('claude') ||
    key.includes('gpt') ||
    key.startsWith('o1') ||
    key.startsWith('o3') ||
    key.startsWith('o4')
  ) {
    return false;
  }
  return key.includes('gemini') || isGemini4NormalizedKey(key);
}

function ruleMatches(key: string, tokens: Set<string>, match: RuleMatch): boolean {
  if (match.anyContains && !match.anyContains.some((s) => key.includes(s))) {
    return false;
  }
  if (match.anyPrefix && !match.anyPrefix.some((p) => key.startsWith(p))) {
    return false;
  }
  if (match.allTokens && !match.allTokens.every((t) => tokens.has(t))) {
    return false;
  }
  if (match.anyToken && !match.anyToken.some((t) => tokens.has(t))) {
    return false;
  }
  if (
    match.exactOrSpacePrefix &&
    key !== match.exactOrSpacePrefix &&
    !key.startsWith(`${match.exactOrSpacePrefix} `)
  ) {
    return false;
  }
  return true;
}

export function effectiveRates(
  price: ModelPrice,
  requestTotalInput: number,
): { input: number; cacheRead: number; output: number } {
  if (
    price.longContextThreshold !== undefined &&
    requestTotalInput > price.longContextThreshold &&
    price.longInputPerMillion !== undefined &&
    price.longCacheReadPerMillion !== undefined &&
    price.longOutputPerMillion !== undefined
  ) {
    return {
      input: price.longInputPerMillion,
      cacheRead: price.longCacheReadPerMillion,
      output: price.longOutputPerMillion,
    };
  }
  return {
    input: price.inputPerMillion,
    cacheRead: price.cacheReadPerMillion,
    output: price.outputPerMillion,
  };
}

export function costUSD(
  price: ModelPrice,
  uncachedInput: number,
  cacheRead: number,
  output: number,
): number {
  const rates = effectiveRates(price, uncachedInput + cacheRead);
  return (
    (uncachedInput * rates.input) / 1_000_000 +
    (cacheRead * rates.cacheRead) / 1_000_000 +
    (output * rates.output) / 1_000_000
  );
}

export function cacheSavingsUSD(
  price: ModelPrice,
  cacheRead: number,
  uncachedInput = 0,
): number {
  if (cacheRead <= 0) return 0;
  const rates = effectiveRates(price, uncachedInput + cacheRead);
  const savedPerMillion = Math.max(0, rates.input - rates.cacheRead);
  return (cacheRead * savedPerMillion) / 1_000_000;
}

export function priceFor(model: string, at: Date | number = Date.now()): ModelPrice | null {
  const key = normalizePricingKey(model);
  if (!key) return null;
  const tokens = new Set<string>(key.split(' ').filter(Boolean));
  const tsMs = typeof at === 'number' ? at : at.getTime();

  for (const rule of catalog.rules) {
    if (!ruleMatches(key, tokens, rule.match)) continue;
    if (rule.cutoff && rule.priceBefore && rule.priceAfter) {
      const cutoffMs = cutoffTimestampsMs[rule.cutoff];
      if (Number.isFinite(cutoffMs)) {
        return tsMs >= cutoffMs ? rule.priceAfter : rule.priceBefore;
      }
      return rule.priceBefore;
    }
    if (rule.price) {
      return rule.price;
    }
  }
  return null;
}

export function displayName(rawModel: string): string {
  const trimmed = rawModel.trim();
  if (!trimmed) return 'Unknown';
  if (trimmed.includes(' ')) {
    return trimmed;
  }
  const parts = trimmed.split('-').filter((p) => p.length > 0);
  const rendered: string[] = [];
  let i = 0;
  while (i < parts.length) {
    const part = parts[i];
    const lower = part.toLowerCase();
    if (
      i + 1 < parts.length &&
      isAllDigits(part) &&
      isAllDigits(parts[i + 1]) &&
      parts[i + 1].length === 1
    ) {
      rendered.push(`${part}.${parts[i + 1]}`);
      i += 2;
    } else if (lower === 'gpt') {
      rendered.push('GPT');
      i += 1;
    } else if (lower === 'xhigh') {
      rendered.push('XHigh');
      i += 1;
    } else if (lower.startsWith('o') && lower.length >= 2 && isAllDigits(lower.slice(1))) {
      rendered.push(lower);
      i += 1;
    } else {
      rendered.push(part.slice(0, 1).toUpperCase() + part.slice(1));
      i += 1;
    }
  }
  return rendered.join(' ');
}
