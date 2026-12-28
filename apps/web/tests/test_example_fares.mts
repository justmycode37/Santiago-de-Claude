// What the website makes of the example fares (shared/example-fares), which the shared calculation (engine/rust/crates/fares) and the two other apps answer the
// same way. What to do when it fails: shared/example-fares/README.md.
//   node --experimental-test-module-mocks apps/web/tests/test_example_fares.mts
import fs from 'node:fs';
import path from 'node:path';
import { mock } from 'node:test';
import type { SavedPricingTrip, PricingProfile } from '../src/pricing-history.ts';
import { ROOT, SRC_URL, deepEq, finish, group, loadMod, stubExports as stub, test, withMocks } from './test-util.mts';

/** `FareOffer` of the website (its module needs the DOM's types). */
interface Offer {
  id: string;
  label: string;
  cost: number;
  detail: string;
  url: string;
}
type Kind = 'tickets' | 'buy-half-fare' | 'one-month-ga' | 'annual-ga' | 'monthly-ga';
interface Count {
  offer: string;
  count: number;
}
type Way = { kind: Kind; cost: number; url: string } & Partial<{
  counts: Count[];
  estimated: boolean;
  card: number;
  price: number;
  months: number;
  senior: boolean;
}>;
interface Example {
  name: string;
  about: string;
  now: string;
  profile: PricingProfile;
  trips: SavedPricingTrip[];
  from: string;
  to: string;
  is: Record<string, unknown> & { ranked: Way[]; repeatedRoute: { url: string } | null };
  differs?: { apps: string[]; known: string; is: object }[];
}
const FOLDER = path.join(ROOT, 'shared/example-fares'),
  json = (file: string) => JSON.parse(fs.readFileSync(path.join(FOLDER, file), 'utf8')),
  examples: Record<'advice' | 'lastPaid' | 'shown', Example[]> = json('examples.json');
/** What the website has to answer: what everybody must, but for its known differences. Of an advice only those are written down. */
const differs = (x: Example) => (x.differs ?? []).filter((d) => d.apps.includes('web')).map((d) => d.is),
  mustBe = (x: Example): Example['is'] => Object.assign({}, x.is, ...differs(x));

const kept = new Map<string, string>();
Object.assign(globalThis, {
  localStorage: {
    getItem: (k: string) => kept.get(k) ?? null,
    setItem: (k: string, v: string) => void kept.set(k, v),
    removeItem: (k: string) => void kept.delete(k),
  },
});
const { PRICING_HISTORY, keepTripsWhen } = await loadMod('pricing-history.ts', SRC_URL);
let recommendFromHistory!: (trips: SavedPricingTrip[], profile: PricingProfile, now: Date) => unknown;
// (what draws the screens is not needed)
await withMocks(
  [
    ['app/sheet.ts', stub(['h', 'kBtn']), SRC_URL],
    ['app/journey-actions.ts', stub(['ticketAmount', 'ticketMoney']), SRC_URL],
    ['settings.ts', stub(['SETTINGS']), SRC_URL],
    ['extensions/host.ts', stub(['attrs', 'navRow', 'section', 'switchRow']), SRC_URL],
  ],
  async () => {
    ({ recommendFromHistory } = await loadMod('extensions/fares/index.ts', SRC_URL));
  },
);
keepTripsWhen(() => true);

const TICKETS: Record<string, string> = {
  tickets: 'route tickets',
  'day-pass': 'Half Fare Day Pass',
  'saver-day-pass': 'Saver Day Pass',
  'friends-day-pass': 'Friends Day Pass for Youth (CHF 80 per group, shared equally)',
};
/** A way to pay in the website's words. */
function inWords(w: Way): Offer {
  const ga = w.senior ? 'GA Travelcard for Seniors' : 'GA Travelcard',
    of = (offer: string) => w.counts!.some((c) => c.offer === offer),
    only = w.counts?.length === 1 ? w.counts[0].offer : '',
    tickets = () =>
      `${w.counts!.map((c) => `${c.count} × ${TICKETS[c.offer]}`).join(', ')}.` +
      (w.card ? ` Includes CHF ${w.card} for the annual Half Fare Travelcard.` : '') +
      (of('saver-day-pass') ? ' Saver Day Pass prices assume the quoted fare is available each time.' : '') +
      (w.estimated ? ' Missing discounted fares are estimated at 50% of the full fare.' : '');
  const [label, detail] = {
    tickets: () => [
      only === 'tickets'
        ? 'Point-to-point tickets'
        : (TICKETS[only]?.replace(/ \(.*/, '') ?? 'A mix of tickets and day passes'),
      tickets(),
    ],
    'buy-half-fare': () => ['Half Fare Travelcard + tickets', tickets()],
    'one-month-ga': () => [
      '1-month GA Travelcard',
      `CHF ${w.price} per month of travel, purchased separately for each month.`,
    ],
    'annual-ga': () => [
      `${ga}, annual payment`,
      `Full year paid upfront, including the ${w.months === 1 ? 'one month' : `${w.months} months`} of travel compared here.`,
    ],
    'monthly-ga': () => [
      `${ga}, monthly payment`,
      `CHF ${w.price} per month for ${w.months} months. Six-month minimum term. Check SBB’s cancellation deadline.`,
    ],
  }[w.kind]();
  return { id: w.kind, label, cost: w.cost, detail, url: w.url };
}

group('The files');
test('the known differences are all told of, and all there', () => {
  const used = Object.values(examples).flatMap((all) => all.flatMap((x) => (x.differs ?? []).map((d) => d.known)));
  deepEq([...new Set(used)].sort(), Object.keys(json('known-differences.json')).sort());
});

group('What to buy');
for (const x of examples.advice)
  test(`${x.name}: ${x.about}`, () => {
    const { ranked, repeatedRoute, savings: _, spending: __, ...must } = mustBe(x);
    kept.clear();
    PRICING_HISTORY.setProfile(x.profile);
    deepEq(recommendFromHistory(x.trips, PRICING_HISTORY.profile(), new Date(x.now)), {
      ...must,
      ranked: ranked.map(inWords),
      // (the address of SBB's page about it stands in the screen)
      repeatedRoute: repeatedRoute && (({ url: _, ...route }) => route)(repeatedRoute),
    });
  });

group('What the last trip cost');
for (const x of examples.lastPaid)
  test(`${x.name}: ${x.about}`, () => {
    kept.clear();
    kept.set('pricing-trip-history-v1', JSON.stringify(x.trips));
    mock.timers.enable({ apis: ['Date'], now: Date.parse(x.now) });
    try {
      deepEq(PRICING_HISTORY.routeFare(x.from, x.to), [x.is, ...differs(x)].at(-1));
    } finally {
      mock.timers.reset();
    }
  });
finish();
