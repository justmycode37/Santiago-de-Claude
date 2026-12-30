// The website asks the shared rules (engine/rust/crates/fares) about the example fares (shared/example-fares) with what it keeps itself, and says the answer
// in its words.
//   node --experimental-test-module-mocks apps/web/tests/test_example_fares.mts
import fs from 'node:fs';
import path from 'node:path';
import { mock } from 'node:test';
import type { FareAdvice, FareRide, FareWay, ShownFare } from '../src/fare-rules.ts';
import type { PricingProfile, SavedPricingTrip, TicketFare } from '../src/pricing-history.ts';
import {
  ROOT,
  SRC_URL,
  deepEq,
  eq,
  finish,
  group,
  loadMod,
  stubExports as stub,
  test,
  testAsync,
  withMocks,
  withRules,
} from './test-util.mts';

interface Example {
  name: string;
  about: string;
  now: string;
  profile: PricingProfile & { hasGA?: boolean };
  trips: SavedPricingTrip[];
  from: string;
  to: string;
  quote: TicketFare;
  last: (TicketFare & { date: string }) | null;
  travelcard: 'none' | 'half-fare' | 'ga' | null;
  is: object & { ranked: FareWay[] };
}
const examples: Record<'advice' | 'lastPaid' | 'shown', Example[]> = JSON.parse(
  fs.readFileSync(path.join(ROOT, 'shared/example-fares/examples.json'), 'utf8'),
);
const kept = new Map<string, string>();
Object.assign(globalThis, {
  localStorage: {
    getItem: (k: string) => kept.get(k) ?? null,
    setItem: (k: string, v: string) => void kept.set(k, v),
    removeItem: (k: string) => void kept.delete(k),
  },
});
const { PRICING_HISTORY, keepTripsWhen } = await loadMod('pricing-history.ts', SRC_URL),
  { automaticQuote, connectionIn, fareAdvice, fareEntry, fareShown, quoteIn } = await loadMod('fare-rules.ts', SRC_URL),
  { loadRules } = await loadMod('rules.ts', SRC_URL);
let offerOf!: (way: FareWay) => { label: string; detail: string }, fareWords!: (fare: ShownFare) => Said[];
type Said = { cls: string | null; text: string };
/** An element as its class and its text. */
const h = (_tag: string, cls: string | null, ...kids: (Said | string)[]): Said => ({
  cls,
  text: kids.map((k) => (typeof k === 'string' ? k : k.text)).join(''),
});
await withMocks(
  [
    ['app/sheet.ts', { ...stub(['kBtn']), h }, SRC_URL],
    ['settings.ts', stub(['SETTINGS']), SRC_URL],
    ['extensions/host.ts', stub(['attrs', 'navRow', 'section', 'switchRow']), SRC_URL],
  ],
  async () => {
    ({ fareWords } = await loadMod('app/fare-words.ts', SRC_URL));
    ({ offerOf } = await loadMod('extensions/fares/index.ts', SRC_URL));
  },
);
const keep = (trips: object[]) => (kept.clear(), kept.set('pricing-trip-history-v1', JSON.stringify(trips)));
function at<T>(now: string, ask: () => T): T {
  mock.timers.enable({ apis: ['Date'], now: Date.parse(now) });
  try {
    return ask();
  } finally {
    mock.timers.reset();
  }
}

group('Before the rules are loaded');
test('nothing is said, and nothing fails', () => {
  keepTripsWhen(() => true);
  eq(fareAdvice([], {}), null);
  eq(fareShown({ fare: 74 }, 'Bern', 'Thun'), null);
  eq(PRICING_HISTORY.routeFare('Bern', 'Thun'), null);
  keep([{ id: 'mine' }]);
  eq(PRICING_HISTORY.clear(), false);
  eq(kept.has('pricing-trip-history-v1'), true);
});
withRules();
await loadRules();

group('What to buy');
for (const x of examples.advice)
  test(`${x.name}: ${x.about}`, () => {
    keep(x.trips);
    PRICING_HISTORY.setProfile(x.profile);
    const { spending: _, ...is } = x.is as FareAdvice & { spending: unknown };
    deepEq(fareAdvice(PRICING_HISTORY.list(), PRICING_HISTORY.profile(), Date.parse(x.now)), is);
  });

group('What the last trip cost');
for (const x of examples.lastPaid)
  test(`${x.name}: ${x.about}`, () => {
    keep(x.trips);
    deepEq(
      at(x.now, () => PRICING_HISTORY.routeFare(x.from, x.to)),
      x.is,
    );
  });
test('nothing where no trips are kept', () => {
  const x = examples.lastPaid.find((e) => e.is)!;
  keep(x.trips);
  keepTripsWhen(() => false);
  eq(
    at(x.now, () => PRICING_HISTORY.routeFare(x.from, x.to)),
    null,
  );
  keepTripsWhen(() => true);
});

group('Which price a journey shows');
for (const x of examples.shown)
  test(`${x.name}: ${x.about}`, () => {
    keep(x.last ? [{ ...x.last, id: '1', from: 'Bern', to: 'Thun', departure: `${x.last.date}T12:00:00.000Z` }] : []);
    if (x.travelcard === 'ga') PRICING_HISTORY.setProfile({ hasGA: true });
    else if (x.travelcard) PRICING_HISTORY.setHalfFare(x.travelcard === 'half-fare');
    deepEq(
      at('2026-12-28T12:00:00Z', () => fareShown(x.quote, 'Bern', 'Thun')),
      x.is,
    );
  });

group('Local fare ledger');
test('existing records, damaged rows, pause and clear', () => {
  const from = 'Bern',
    to = 'Thun',
    departure = '2026-12-28T23:15:00.000Z';
  const rides = [['IC 8', from, to, departure]],
    trip = { from, to, departure, rides };
  const old = [{ id: JSON.stringify([from, to, departure, rides]), from, to, date: '2026-12-29', fare: 16 }, {}];
  keep(old);
  eq(PRICING_HISTORY.findConfirmed(trip)?.fare, 16);
  eq(PRICING_HISTORY.confirm({ ...trip, fare: 16 }), 'duplicate');
  eq(PRICING_HISTORY.confirm({ ...trip, fare: 18 }), 'updated');
  eq(PRICING_HISTORY.list().length, 1);
  eq(kept.get('pricing-trip-history-v1.damaged'), JSON.stringify(old));
  const [saved] = PRICING_HISTORY.list();
  eq(saved.date, '2026-12-29');
  keepTripsWhen(() => false);
  eq(PRICING_HISTORY.findConfirmed(trip), null);
  eq(PRICING_HISTORY.confirm(trip), 'unavailable');
  eq(PRICING_HISTORY.update(saved.id, { fare: 80 }), false);
  eq(PRICING_HISTORY.setProfile({ age: 70 }), false);
  eq(PRICING_HISTORY.setHalfFare(true), true);
  eq(PRICING_HISTORY.list()[0].fare, 18);
  eq(PRICING_HISTORY.clear(), true);
  eq(kept.has('pricing-trip-history-v1.damaged'), false);
  eq(kept.has('pricing-trip-history-v1'), false);
  eq(PRICING_HISTORY.card(), 'half-fare');
  keepTripsWhen(() => true);
});
test('quotes fill only untouched fields', () => {
  const quote = { fare: 16, halfFare: 8 };
  deepEq(fareEntry(null, null, true, {}, false, false), { wait: true, fare: null, halfFare: null });
  deepEq(fareEntry(null, quote, false, {}, true, false), { wait: false, fare: null, halfFare: 8 });
  deepEq(fareEntry({ fare: 20 }, quote, false, {}, false, false), { wait: false, fare: 20, halfFare: null });
});

group('In words');
const says = (fare: ShownFare) =>
  fareWords(fare)
    .map((s) => s.text)
    .join('');
test('the price beside the ticket', () => {
  eq(says({ as: 'live', rate: 'full', amount: 74 }), 'CHF 74, Full fare · 2nd class');
  eq(says({ as: 'live', rate: 'half-fare', amount: 12.4 }), 'CHF 12.40, Half Fare · 2nd class');
  eq(says({ as: 'both', full: 74, half: 37 }), 'CHF 74, 2nd class · CHF 37 Half Fare');
  eq(says({ as: 'saved', rate: 'half-fare', amount: 35, date: '2026-12-20' }), 'CHF 35, Half Fare · Saved price');
  eq(says({ as: 'ga' }), 'GA');
});
test('the ways to pay', () => {
  const url = '',
    cost = 1,
    way = { url, cost, estimated: false },
    of = (offer: string, count: number) => ({ offer, count }),
    words = (w: object) => (({ label, detail }) => `${label}: ${detail}`)(offerOf(w as FareWay));
  eq(words({ ...way, kind: 'tickets', counts: [of('tickets', 5)] }), 'Point-to-point tickets: 5 × route tickets.');
  eq(
    words({ ...way, kind: 'tickets', counts: [of('friends-day-pass', 2)] }),
    'Friends Day Pass for Youth: 2 × Friends Day Pass for Youth (CHF 80 per group, shared equally).',
  );
  eq(
    words({ ...way, kind: 'tickets', counts: [of('saver-day-pass', 2), of('tickets', 1)], estimated: true }),
    'A mix of tickets and day passes: 2 × Saver Day Pass, 1 × route tickets. Saver Day Pass prices assume the quoted fare is available each time.' +
      ' Missing discounted fares are estimated at 50% of the full fare.',
  );
  eq(
    words({ ...way, kind: 'buy-half-fare', card: 195, counts: [of('day-pass', 2)] }),
    'Half Fare Travelcard + tickets: 2 × Half Fare Day Pass. Includes CHF 195 for the annual Half Fare Travelcard.',
  );
  eq(
    words({ ...way, kind: 'one-month-ga', price: 465 }),
    '1-month GA Travelcard: CHF 465 per month of travel, purchased separately for each month.',
  );
  eq(
    words({ ...way, kind: 'annual-ga', senior: true, months: 7 }),
    'GA Travelcard for Seniors, annual payment: Full year paid upfront, including the 7 months of travel compared here.',
  );
  eq(
    words({ ...way, kind: 'monthly-ga', senior: false, price: 365, months: 6 }),
    'GA Travelcard, monthly payment: CHF 365 per month for 6 months. Six-month minimum term. Check SBB’s cancellation deadline.',
  );
});

group("transport.opendata.ch's answers");
await testAsync('the connection that is this journey, and its fare', async () => {
  const end = (id: string, key: string, time: string) => ({ station: { id }, [key]: time });
  const connection = {
    sections: [
      {
        journey: { category: 'IC' },
        departure: end('8507000', 'departure', '2026-12-28T12:02:00+0100'),
        arrival: end('8503000', 'arrival', '2026-12-28T12:58:00+0100'),
      },
    ],
  };
  const ride: FareRide = { from: '8507000', to: '8503000', dep: 1798455720, arr: 1798459080, category: 'IC' };
  const list = JSON.stringify({ connections: [connection] });
  let publicPlan = false,
    held = false,
    current = true,
    requests = 0;
  const access = () => ({ publicPlan, current, held });
  const original = globalThis.fetch;
  try {
    globalThis.fetch = async () => {
      requests++;
      current = false;
      return new Response(list);
    };
    eq(await automaticQuote([ride], access), null);
    publicPlan = true;
    held = true;
    eq(await automaticQuote([ride], access), null);
    eq(requests, 0);
    held = false;
    eq(await automaticQuote([ride], access), null);
    eq(requests, 1);
  } finally {
    globalThis.fetch = original;
  }
  deepEq(JSON.parse(await connectionIn(list, [ride])), connection);
  eq(await connectionIn(list, [{ ...ride, category: 'IR' }]), null);
  deepEq(await quoteIn('{"currency":"CHF","fares":{"2nd":{"full":56,"halfFare":28}}}'), { fare: 56, halfFare: 28 });
  eq(await quoteIn('<html>'), null);
});
finish();
