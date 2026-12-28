// The door to the rules written once in Rust (src/rules.ts, engine/rust/crates/rules).
//   node --experimental-test-module-mocks apps/web/tests/test_rules.mts
import { SRC_URL, assert, deepEq, eq, finish, group, loadMod, testAsync, withRules } from './test-util.mts';

const { loadRules, rulesNow } = await loadMod('rules.ts', SRC_URL);
const shown = (fare: number) => ({ shown: { quote: { fare }, last: null, card: 'none' } });

group('The door to the shared rules');
await testAsync('a file that does not come is asked for again the next time', async () => {
  Object.assign(globalThis, { __RULES__: 'data:application/wasm;base64,AAAA' });
  assert(
    await loadRules().then(
      () => false,
      () => true,
    ),
  );
  eq(rulesNow(), undefined);
  withRules();
  assert(rulesNow() === undefined && (await loadRules()) === rulesNow());
});
await testAsync('question after question is answered, long ones too', async () => {
  const ask = await loadRules();
  deepEq(ask('fares', shown(74)), { as: 'live', rate: 'full', amount: 74 });
  const from = 'Zürich HB '.repeat(300_000),
    trip = { id: '1', from, to: 'Genève', date: '2026-12-20', fare: 10 };
  const lastPaid = { trips: [trip], from, to: 'GENÈVE', now: Date.parse('2026-12-28') };
  deepEq(ask('fares', { 'last-paid': lastPaid }), { fare: 10, halfFare: null, date: '2026-12-20' });
  deepEq(ask('fares', shown(1)), { as: 'live', rate: 'full', amount: 1 });
});
await testAsync('what they do not understand is an error, and they go on after it', async () => {
  const ask = await loadRules();
  let said = '';
  try {
    ask('weather', {});
  } catch (e) {
    said = String(e);
  }
  assert(/do not understand.*weather/.test(said), said);
  deepEq(ask('fares', shown(2)), { as: 'live', rate: 'full', amount: 2 });
});
finish();
