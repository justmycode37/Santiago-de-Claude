// Tests for src/passes.ts: which pass covers a journey in Germany or Austria ("Covered by your Deutschlandticket"
// exactly when every ride is regional or local), the price table, and the passes kept. Offline.
//
//   node tools/test_passes.mts
import assert from 'node:assert/strict';
import { useBackend } from '../src/store.ts';
import { PASS_PRICES, PASS_PRICES_AS_OF, covers, coveringPasses, heldPasses, holdPass, passPrice, type PassRide } from '../src/passes.ts';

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
