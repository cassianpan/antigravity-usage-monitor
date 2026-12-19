import assert from 'node:assert/strict';
import test from 'node:test';
import catalogData from '../../shared/pricing-catalog.json' with { type: 'json' };
import { aggregateUsage } from '../src/core/aggregator.ts';
import {
  applyValidatedCatalog,
  CatalogValidationError,
  compileModelCatalog,
  compileModelCatalogFromJson,
  getActiveCatalog,
  getActiveCatalogGeneration,
  getEmbeddedCatalog,
  resetCatalogToBundled,
  type PricingCatalogJSON,
} from '../src/core/catalogStore.ts';
import { KNOWN_MODEL_ENUMS, modelPriorityLevel } from '../src/core/conversationTelemetry.ts';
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
  assert.equal(isGemini4Model('gemini-helium-xhigh'), true);
  assert.equal(isGemini4Model('Gemini Helium (XHigh)'), true);
  assert.equal(isGemini4Model('Orchestrator (Carbon)'), true);
  assert.equal(isGemini4Model('claude-opus-4-6'), false);
  assert.equal(isGemini4Model('gpt-5.4'), false);
  assert.equal(isGemini4Model(null), false);

  assert.equal(isGeminiQuotaFamily('gemini-3-pro'), true);
  assert.equal(isGeminiQuotaFamily('hydrogen'), true);
  assert.equal(isGeminiQuotaFamily('gemini-helium-xhigh'), true);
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

test('KNOWN_MODEL_ENUMS matches shared/pricing-catalog.json modelEnums 1-to-1 and all Level 3 entries are priced', () => {
  const sharedEnums = (catalogData as unknown as { modelEnums?: Record<string, string> }).modelEnums;
  assert.ok(sharedEnums && Object.keys(sharedEnums).length >= 25);
  assert.equal(KNOWN_MODEL_ENUMS.size, Object.keys(sharedEnums).length);
  const at = new Date('2026-12-01T00:00:00Z');
  for (const [k, v] of Object.entries(sharedEnums)) {
    const id = Number.parseInt(k, 10);
    assert.equal(KNOWN_MODEL_ENUMS.get(id), v);
    if (modelPriorityLevel(v) === 3) {
      assert.ok(priceFor(v, at) !== null, `Level 3 modelEnum ${id} (${v}) must be priced`);
    }
  }
  assert.equal(KNOWN_MODEL_ENUMS.get(1559), 'Gemini Helium (XHigh)');
});

function cloneCatalog(): PricingCatalogJSON {
  return JSON.parse(JSON.stringify(catalogData)) as PricingCatalogJSON;
}

test('T2 fail-closed catalog validation rejects oversize, bad version, downgrade, unsafe enum, bad rates, and broken parity', () => {
  const embedded = getEmbeddedCatalog();
  assert.ok(embedded.revision >= 2);

  // 1. Oversize payload (> 512 KB)
  const huge = '{"version":1,"pad":"' + 'a'.repeat(512 * 1024 + 128) + '"}';
  assert.throws(
    () => compileModelCatalogFromJson(huge),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'payload_too_large',
  );

  // 2. Malformed JSON
  assert.throws(
    () => compileModelCatalogFromJson('{bad json'),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'invalid_json',
  );

  // 3. Unsupported version
  const badVersion = cloneCatalog();
  badVersion.version = 2;
  assert.throws(
    () => compileModelCatalog(badVersion, { minimumRevision: embedded.revision }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'unsupported_version',
  );

  // 4. Downgrade revision
  const oldRev = cloneCatalog();
  oldRev.revision = Math.max(0, embedded.revision - 1);
  assert.throws(
    () => compileModelCatalog(oldRev, { minimumRevision: embedded.revision }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'revision_too_old',
  );

  // 5. Invalid rate (negative or > 10_000)
  const negRate = cloneCatalog();
  negRate.rules[0].price = { inputPerMillion: -1, cacheReadPerMillion: 0, outputPerMillion: 1 };
  delete negRate.rules[0].cutoff;
  delete negRate.rules[0].priceBefore;
  delete negRate.rules[0].priceAfter;
  assert.throws(
    () => compileModelCatalog(negRate, { minimumRevision: 0 }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'invalid_price',
  );

  const hugeRate = cloneCatalog();
  const heliumRule = hugeRate.rules.find((r) => r.id === 'gemini-4-helium');
  assert.ok(heliumRule?.price);
  heliumRule.price.outputPerMillion = 10_001;
  assert.throws(
    () => compileModelCatalog(hugeRate, { minimumRevision: 0 }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'invalid_price',
  );

  // 6. Unsafe model enum label (newline / HTML / non-allowlisted chars)
  const badEnum = cloneCatalog();
  badEnum.modelEnums['1999'] = 'Bad<script>alert(1)</script>';
  assert.throws(
    () => compileModelCatalog(badEnum, { minimumRevision: 0 }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'invalid_model_enum',
  );

  // 7. Broken parityCases self-check
  const badParity = cloneCatalog();
  assert.ok(badParity.parityCases && badParity.parityCases.length > 0);
  badParity.parityCases[0] = { ...badParity.parityCases[0], input: 999.99 };
  assert.throws(
    () => compileModelCatalog(badParity, { minimumRevision: 0 }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'parity_check_failed',
  );

  // 8. Missing or malformed required normalization fields rejected fail-closed (Swift parity)
  const missingTrailing = cloneCatalog() as unknown as Record<string, unknown>;
  delete missingTrailing.trailingNoise;
  assert.throws(
    () => compileModelCatalog(missingTrailing, { minimumRevision: 0 }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'invalid_json',
  );

  const badLeading = cloneCatalog() as unknown as Record<string, unknown>;
  badLeading.leadingNoise = ['models', 123];
  assert.throws(
    () => compileModelCatalog(badLeading, { minimumRevision: 0 }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'invalid_json',
  );

  const badCodenames = cloneCatalog() as unknown as Record<string, unknown>;
  badCodenames.gemini4Codenames = { neon: 42 };
  assert.throws(
    () => compileModelCatalog(badCodenames, { minimumRevision: 0 }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'invalid_json',
  );

  const badKeywords = cloneCatalog() as unknown as Record<string, unknown>;
  badKeywords.gemini4Keywords = ['neon', ''];
  assert.throws(
    () => compileModelCatalog(badKeywords, { minimumRevision: 0 }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'invalid_json',
  );

  const nullKeywords = cloneCatalog() as unknown as Record<string, unknown>;
  nullKeywords.gemini4Keywords = null;
  assert.throws(
    () => compileModelCatalog(nullKeywords, { minimumRevision: 0 }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'invalid_json',
  );

  const nullRevision = cloneCatalog() as unknown as Record<string, unknown>;
  nullRevision.revision = null;
  assert.throws(
    () => compileModelCatalog(nullRevision, { minimumRevision: 0 }),
    (err: unknown) => err instanceof CatalogValidationError && err.code === 'invalid_json',
  );

  // Omitted optional gemini4Keywords (key absent, not null) still derives defaults cleanly
  const omittedKeywords = cloneCatalog() as unknown as Record<string, unknown>;
  delete omittedKeywords.gemini4Keywords;
  const compiledOmitted = compileModelCatalog(omittedKeywords, { minimumRevision: 0 });
  assert.ok(compiledOmitted.gemini4Keywords.includes('helium'));
});

test('T2 hot-swap updates pricing, Gemini 4 keywords, and KNOWN_MODEL_ENUMS while pinned snapshots stay tear-free', () => {
  const beforeGen = getActiveCatalogGeneration();
  const pinnedBefore = getActiveCatalog();
  const at = new Date('2026-12-20T00:00:00Z');
  assert.equal(priceFor('gemini-krypton-xhigh', at), null);
  assert.equal(isGemini4Model('gemini-krypton-xhigh'), false);

  try {
    const nextDoc = cloneCatalog();
    nextDoc.revision = pinnedBefore.revision + 1;
    nextDoc.gemini4Keywords = [...(nextDoc.gemini4Keywords ?? []), 'krypton'];
    nextDoc.gemini4Codenames['gemini krypton'] = 'gemini 4 krypton';
    nextDoc.gemini4Codenames['krypton'] = 'gemini 4 krypton';
    nextDoc.modelEnums['1888'] = 'Gemini Krypton (XHigh)';
    nextDoc.routingFamilies = [
      ...(nextDoc.routingFamilies ?? []),
      {
        family: 'gemini-4-krypton',
        label: 'Gemini Krypton',
        tierGroup: 'gemini',
        familyRank: 430,
        reasoningByDefault: true,
        matchKeys: ['gemini 4 krypton', 'gemini krypton'],
        orchestratorShortKeys: ['krypton'],
      },
    ];
    nextDoc.rules = [
      {
        id: 'gemini-4-krypton',
        match: { anyContains: ['krypton'] },
        price: { inputPerMillion: 2.5, cacheReadPerMillion: 0.125, outputPerMillion: 12.0 },
      },
      ...nextDoc.rules,
    ];

    const applied = applyValidatedCatalog(nextDoc);
    assert.ok(applied !== null);
    assert.equal(applied.generation, beforeGen + 1);
    assert.equal(KNOWN_MODEL_ENUMS.get(1888), 'Gemini Krypton (XHigh)');

    // Active catalog immediately prices and classifies Krypton
    const kryptonPrice = priceFor('gemini-krypton-xhigh', at);
    assert.ok(kryptonPrice !== null);
    assert.equal(kryptonPrice.inputPerMillion, 2.5);
    assert.equal(isGemini4Model('gemini-krypton-xhigh'), true);
    assert.equal(isGeminiQuotaFamily('Gemini Krypton (XHigh)'), true);

    // Pinned pre-swap snapshot remains isolated (no tearing mid-aggregation)
    const sampleRec = {
      conversationId: 'conv-pin',
      timestampMs: at.getTime(),
      model: 'gemini-krypton-xhigh',
      inputTokens: 1_000_000,
      cacheReadTokens: 0,
      outputTokens: 0,
    };
    const aggPinned = aggregateUsage({
      records: [sampleRec],
      now: at,
      billingDay: 0,
      catalog: pinnedBefore,
    });
    assert.equal(aggPinned.periods.today.estimatedCostUSD, 0);
    assert.equal(aggPinned.periods.today.hasUnpricedModels, true);

    const aggActive = aggregateUsage({
      records: [sampleRec],
      now: at,
      billingDay: 0,
      catalog: applied,
    });
    assert.equal(aggActive.periods.today.estimatedCostUSD, 2.5);
    assert.equal(aggActive.periods.today.hasUnpricedModels, false);
  } finally {
    resetCatalogToBundled();
  }

  // Restored cleanly
  assert.equal(KNOWN_MODEL_ENUMS.has(1888), false);
  assert.equal(priceFor('gemini-krypton-xhigh', at), null);
});
