import assert from 'node:assert/strict';
import test from 'node:test';
import catalogData from '../../shared/pricing-catalog.json' with { type: 'json' };
import {
  cacheSavingsUSD,
  costUSD,
  displayName,
  isGemini4Model,
  isGeminiQuotaFamily,
  normalizePricingKey,
  priceFor,
} from '../src/core/pricing.ts';

interface ParityCase {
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

const parityCases = (catalogData as unknown as { parityCases: ParityCase[] }).parityCases;

test('pricing catalog passes 100% of shared/pricing-catalog.json parityCases', () => {
  assert.ok(Array.isArray(parityCases) && parityCases.length >= 25);

  for (const tc of parityCases) {
    const at = new Date(tc.at);
    const price = priceFor(tc.model, at);

    if (tc.unpriced) {
      assert.equal(price, null, `Expected ${tc.model} to be unpriced`);
      continue;
    }

    assert.ok(price !== null, `Expected price for ${tc.model} at ${tc.at}`);
    assert.equal(price.inputPerMillion, tc.input, `${tc.model} inputPerMillion`);
    assert.equal(price.cacheReadPerMillion, tc.cacheRead, `${tc.model} cacheReadPerMillion`);
    assert.equal(price.outputPerMillion, tc.output, `${tc.model} outputPerMillion`);

    if (tc.longContextThreshold !== undefined) {
      assert.equal(price.longContextThreshold, tc.longContextThreshold, `${tc.model} threshold`);
      assert.equal(price.longInputPerMillion, tc.longInput, `${tc.model} longInput`);
      assert.equal(price.longCacheReadPerMillion, tc.longCacheRead, `${tc.model} longCacheRead`);
      assert.equal(price.longOutputPerMillion, tc.longOutput, `${tc.model} longOutput`);
    } else {
      assert.equal(price.longContextThreshold, undefined, `${tc.model} unexpected threshold`);
    }
  }
});

test('normalizePricingKey, isGemini4Model, isGeminiQuotaFamily, and displayName match Swift', () => {
  assert.equal(normalizePricingKey('models/gemini-2.5-pro-preview-20250514'), 'gemini 2.5 pro');
  assert.equal(normalizePricingKey('Orchestrator (Neon-n)'), 'gemini 4 neon');
  assert.equal(normalizePricingKey('claude-opus-4-6-high'), 'claude opus 4.6');

  assert.equal(isGemini4Model('gemini-4-neon-high'), true);
  assert.equal(isGemini4Model('Orchestrator (Carbon)'), true);
  assert.equal(isGemini4Model('claude-opus-4-6'), false);
  assert.equal(isGemini4Model('gpt-5.4'), false);
  assert.equal(isGemini4Model(null), false);

  assert.equal(isGeminiQuotaFamily('gemini-3-pro'), true);
  assert.equal(isGeminiQuotaFamily('hydrogen'), true);
  assert.equal(isGeminiQuotaFamily('claude-sonnet-4-5'), false);
  assert.equal(isGeminiQuotaFamily('o3-mini'), false);

  assert.equal(displayName('gpt-5-4-mini'), 'GPT 5.4 Mini');
  assert.equal(displayName('claude-opus-4-6-xhigh'), 'Claude Opus 4.6 XHigh');
  assert.equal(displayName('o3-pro'), 'o3 Pro');
  assert.equal(displayName('Orchestrator (Neon)'), 'Orchestrator (Neon)');
  assert.equal(displayName('  '), 'Unknown');
});

test('costUSD and cacheSavingsUSD handle standard and long-context tiered pricing', () => {
  const g3pro = priceFor('gemini-3-pro', new Date('2026-11-30T00:00:00Z'));
  assert.ok(g3pro);

  // Standard tier (<= 200,000 total input)
  const stdCost = costUSD(g3pro, 100_000, 100_000, 10_000);
  assert.ok(Math.abs(stdCost - (0.2 + 0.02 + 0.12)) < 1e-9);
  const stdSave = cacheSavingsUSD(g3pro, 100_000, 100_000);
  assert.ok(Math.abs(stdSave - 0.18) < 1e-9);

  // Long context tier (> 200,000 total input)
  const longCost = costUSD(g3pro, 150_000, 100_000, 10_000);
  assert.ok(Math.abs(longCost - (0.6 + 0.04 + 0.18)) < 1e-9);
  const longSave = cacheSavingsUSD(g3pro, 100_000, 150_000);
  assert.ok(Math.abs(longSave - 0.36) < 1e-9);
});
