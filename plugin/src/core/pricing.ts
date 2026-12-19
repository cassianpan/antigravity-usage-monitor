import {
  getActiveCatalog,
  isGemini4NormalizedKeyWithCatalog,
  normalizePricingKeyWithCatalog,
  priceForWithCatalog,
  type CompiledModelCatalog,
  type ModelPrice,
} from './catalogStore.ts';

export type { CompiledModelCatalog, ModelPrice };

function isAllDigits(s: string): boolean {
  if (s.length === 0) return false;
  for (let i = 0; i < s.length; i += 1) {
    const c = s.charCodeAt(i);
    if (c < 48 || c > 57) return false;
  }
  return true;
}

export function normalizePricingKey(
  rawModel: string,
  catalog: CompiledModelCatalog = getActiveCatalog(),
): string {
  return normalizePricingKeyWithCatalog(rawModel, catalog);
}

export function isGemini4Model(
  rawModel?: string | null,
  catalog: CompiledModelCatalog = getActiveCatalog(),
): boolean {
  if (!rawModel) return false;
  const key = normalizePricingKeyWithCatalog(rawModel, catalog);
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
  return isGemini4NormalizedKeyWithCatalog(key, catalog);
}

export function isGeminiQuotaFamily(
  rawModel: string,
  catalog: CompiledModelCatalog = getActiveCatalog(),
): boolean {
  const key = normalizePricingKeyWithCatalog(rawModel, catalog);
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
  return key.includes('gemini') || isGemini4NormalizedKeyWithCatalog(key, catalog);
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

export function priceFor(
  model: string,
  at: Date | number = Date.now(),
  catalog: CompiledModelCatalog = getActiveCatalog(),
): ModelPrice | null {
  return priceForWithCatalog(model, at, catalog);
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
