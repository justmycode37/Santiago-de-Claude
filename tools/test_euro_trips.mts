// Tests that a trip in Germany or Austria is kept in euros (pricing-history.ts: currency, country, regional), and a
// Swiss one as before. Offline.
//
//   node tools/test_euro_trips.mts
import assert from 'node:assert/strict';
import { useBackend } from '../src/store.ts';
import { PRICING_HISTORY, keepTripsWhen } from '../src/pricing-history.ts';

let n = 0;
const test = (name: string, fn: () => void) => { fn(); n++; console.log(`  ok    ${name}`); };
const m = new Map<string, string>();
useBackend({ getItem: (k) => m.get(k) ?? null, setItem: (k, v) => void m.set(k, v), removeItem: (k) => void m.delete(k) });
keepTripsWhen(() => true);

const ride = (from: string, to: string, at: string) => ({ from, to, departure: at, rides: [['RE 1', from, to, at]] });

test('a trip from Germany is kept in euros, with its country and whether it is regional', () => {
  assert.equal(PRICING_HISTORY.confirm({ ...ride('Hamburg Hbf', 'Lübeck Hbf', '2026-12-10T08:00:00Z'), fare: 16.5, halfFare: null, currency: 'EUR', country: 'de', regional: true }), 'saved');
  const [t] = PRICING_HISTORY.list();
  assert.deepEqual([t.fare, t.halfFare, t.currency, t.country, t.regional], [16.5, null, 'EUR', 'de', true]);
});

test('a Swiss trip is kept as before: no currency, no country', () => {
  assert.equal(PRICING_HISTORY.confirm({ ...ride('Bern', 'Thun', '2026-12-11T08:00:00Z'), fare: 13.2, halfFare: 6.6 }), 'saved');
  const t = PRICING_HISTORY.list().find((x) => x.from === 'Bern')!;
  assert.equal('currency' in t || 'country' in t || 'regional' in t, false);
});

// (that the Swiss suggestions leave euro trips out, pricing-panel.ts recommendFromHistory, is not tested here: the
// panel is DOM code, which the tools' type check does not load)

console.log(`\n${n} passed`);
