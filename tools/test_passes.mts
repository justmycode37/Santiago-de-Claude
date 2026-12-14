// Tests for src/passes.ts: which pass covers a journey in Germany or Austria ("Covered by your Deutschlandticket"
// exactly when every ride is regional or local), the price table, and the passes kept. Offline.
//
//   node tools/test_passes.mts
import assert from 'node:assert/strict';
import { useBackend } from '../src/store.ts';
import { PASS_PRICES, PASS_PRICES_AS_OF, covers, coveringPasses, heldPasses, holdPass, passAdvice, passPrice, type PassRide } from '../src/passes.ts';

let n = 0;
const test = (name: string, fn: () => void) => { fn(); n++; console.log(`  ok    ${name}`); };
const de = (category: string, operator = ''): PassRide => ({ from: 'de', to: 'de', category, operator });
const at = (category: string, operator = ''): PassRide => ({ from: 'at', to: 'at', category, operator });

test('Deutschlandticket: every ride regional or local, in Germany', () => {
  for (const c of ['RE', 'RB', 'S', 'U', 'STR', 'Bus', 'B', 'T', 'MEX', 'IRE', 'RS']) assert.equal(covers('deutschlandticket', de(c)), true, c);
  for (const c of ['ICE', 'IC', 'EC', 'ECE', 'FLX', 'NJ', 'RJX', 'ALT', 'AST', 'Fähre', 'FUN']) assert.equal(covers('deutschlandticket', de(c)), false, c);
  assert.equal(covers('deutschlandticket', { from: 'de', to: 'at', category: 'RE' }), false, 'a ride into Austria');
  assert.equal(covers('deutschlandticket', { from: 'de', to: null, category: 'RE' }), false, 'an end not known');
  assert.deepEqual(coveringPasses([de('S'), de('RE'), de('U')], ['deutschlandticket']), ['deutschlandticket']);
  assert.equal(coveringPasses([de('S'), de('ICE')], ['deutschlandticket']), null, 'one ICE: not covered');
});

test('BahnCard 100: trains in Germany but FlixTrain; with a Deutschlandticket, the city lines too', () => {
  assert.equal(covers('bahncard100', de('ICE', 'DB Fernverkehr AG')), true);
  assert.equal(covers('bahncard100', de('S')), true);
  assert.equal(covers('bahncard100', de('FLX', 'FlixTrain-de')), false);
  assert.equal(covers('bahncard100', de('U')), false);
  assert.deepEqual(coveringPasses([de('ICE'), de('U')], ['deutschlandticket', 'bahncard100']), ['bahncard100', 'deutschlandticket']);
  assert.deepEqual(coveringPasses([de('ICE'), de('RE')], ['deutschlandticket', 'bahncard100']), ['bahncard100'], 'the fewest');
});

test('KlimaTicket Ö: Austria, WESTbahn too, not night trains or the CAT; the regional ones cover nothing', () => {
  for (const c of ['RJX', 'RJ', 'CJX', 'REX', 'S', 'U', 'Tram', 'Bus']) assert.equal(covers('klimaticket', at(c)), true, c);
  assert.equal(covers('klimaticket', at('WB', 'WESTbahn')), true);
  assert.equal(covers('klimaticket', at('NJ')), false);
  assert.equal(covers('klimaticket', at('S', 'City Airport Train')), false);
  assert.equal(covers('klimaticket', de('RE')), false);
  assert.equal(covers('klimaticket-vor', at('S')), false);
  assert.equal(coveringPasses([at('RJX')], ['vorteilscard', 'bahncard25']), null, 'discount cards cover nothing');
  assert.equal(coveringPasses([], ['klimaticket']), null);
});

test('the price table: dated, euros, the next price from its day', () => {
  assert.equal(PASS_PRICES_AS_OF, '2026-12');
  assert.equal(passPrice('deutschlandticket', '2026-12-14'), 63);
  assert.equal(passPrice('deutschlandticket', '2027-01-01'), 66.8);
  assert.equal(passPrice('klimaticket', '2027-03-01'), 1428);
  assert.equal(passPrice('bahncard50', '2027-03-01'), 244);
  for (const p of Object.values(PASS_PRICES)) assert.ok(p.eur > 0 && (p.kind === 'discount') === (p.off != null), p.name);
});

test('advice: what would have paid off over the last 30 days', () => {
  const days = new Set(['2026-12-01', '2026-12-02', '2026-12-03']);
  const trips = [
    { date: '2026-12-01', country: 'de', regional: true, fare: 40 },
    { date: '2026-12-02', country: 'de', regional: true, fare: 30 },
    { date: '2026-11-01', country: 'de', regional: true, fare: 500 }, // (not in the 30 days)
    { date: '2026-12-03', country: 'at', fare: 20 },
  ];
  const a = passAdvice(trips, days, [], '2026-12-14');
  // saving a month: BahnCard 50 (420 − 244) / 12, BahnCard 25 (210 − 62.90) / 12, Deutschlandticket 70 − 63,
  // Vorteilscard (120 − 73) / 12; not the BahnCard 100 (840 a year) or the KlimaTicket Ö (240)
  assert.deepEqual(a.map((x) => x.pass), ['bahncard50', 'bahncard25', 'deutschlandticket', 'vorteilscard']);
  const dt = a.find((x) => x.pass === 'deutschlandticket')!;
  assert.deepEqual([dt.cost, dt.worth, dt.per], [63, 70, 'month']);
  assert.equal(a.find((x) => x.pass === 'bahncard25')!.worth, 210, '12 months × €70 × 25 %');
  assert.equal(passAdvice(trips, days, ['deutschlandticket'], '2026-12-14').some((x) => x.pass === 'deutschlandticket'), false, 'not a pass held');
  assert.equal(passAdvice(trips, days, [], '2027-01-14').some((x) => x.pass === 'deutschlandticket'), true, '€66.80 in 2027, still less');
  assert.deepEqual(passAdvice([{ date: '2026-12-01', country: 'de', regional: true, fare: 5 }], days, [], '2026-12-14'), []);
});

test('the passes held: kept, one BahnCard at a time, junk ignored', () => {
  const m = new Map<string, string>();
  useBackend({ getItem: (k) => m.get(k) ?? null, setItem: (k, v) => void m.set(k, v), removeItem: (k) => void m.delete(k) });
  assert.deepEqual(heldPasses(), []);
  holdPass('deutschlandticket', true);
  holdPass('bahncard25', true);
  holdPass('bahncard50', true);
  assert.deepEqual(heldPasses(), ['deutschlandticket', 'bahncard50']);
  holdPass('deutschlandticket', false);
  assert.deepEqual(heldPasses(), ['bahncard50']);
  m.set('passes-v1', JSON.stringify(['klimaticket', 'gold card', 7]));
  assert.deepEqual(heldPasses(), ['klimaticket']);
  holdPass('klimaticket', false);
  assert.equal(m.has('passes-v1'), false, 'none held: nothing kept');
});

console.log(`\n${n} passed`);
