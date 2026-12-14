// ---- Travel passes of Germany and Austria: what they cost (the hand-kept table below, as of December 2026), which
//      of them the traveller holds (Settings › Personal preferences, where the engine covers Germany or Austria), and
//      whether one covers a journey ("Covered by your Deutschlandticket"). No open source prices a single journey in
//      either country (docs/dach/data-sources.md section 10), so nothing here invents one: a pass covers a journey or
//      it does not, and the fare suggestions compare what the traveller entered with the passes' prices.
//      Pure but for the kept choice (store.ts): the tests import it. ----
import { jsonKey } from './store.ts';
import { categoryMode } from './line-colors.ts';

export type PassId = 'deutschlandticket' | 'bahncard25' | 'bahncard50' | 'bahncard100' | 'klimaticket'
  | 'klimaticket-vor' | 'klimaticket-ooe' | 'klimaticket-sbg' | 'klimaticket-stmk' | 'vorteilscard';

export interface PassPrice {
  name: string;
  /** "de", "at": where it is valid. */
  country: string;
  /** Euros, second class, adult. */
  eur: number;
  /** What the price is for. */
  per: 'month' | 'year';
  /** It covers rides (a flat-rate pass) or takes a share off their price (a discount card). */
  kind: 'covers' | 'discount';
  /** A discount card's share off the full price (0.25: 25 %). */
  off?: number;
  /** The price from the next one known on, where one is announced. */
  next?: { eur: number; from: string };
}

/**
 * ===== THE PRICE TABLE: as of December 2026 (hand-kept; update it when prices change) =====
 * Source: docs/dach/data-sources.md section 10 (press and operator pages, December 2026; not re-checked in a
 * browser). Second class, adults.
 */
export const PASS_PRICES_AS_OF = '2026-12';
export const PASS_PRICES: Record<PassId, PassPrice> = {
  deutschlandticket: { name: 'Deutschlandticket', country: 'de', eur: 63, per: 'month', kind: 'covers', next: { eur: 66.8, from: '2027-01-01' } },
  bahncard25: { name: 'BahnCard 25', country: 'de', eur: 62.9, per: 'year', kind: 'discount', off: 0.25 },
  bahncard50: { name: 'BahnCard 50', country: 'de', eur: 244, per: 'year', kind: 'discount', off: 0.5 },
  bahncard100: { name: 'BahnCard 100', country: 'de', eur: 4899, per: 'year', kind: 'covers' },
  klimaticket: { name: 'KlimaTicket Ö', country: 'at', eur: 1400, per: 'year', kind: 'covers', next: { eur: 1428, from: '2027-01-01' } },
  // the regional ones: prices for 2027 (valid in their own state only; see covers() for why they cover nothing here)
  'klimaticket-vor': { name: 'KlimaTicket VOR Region', country: 'at', eur: 570, per: 'year', kind: 'covers' },
  'klimaticket-ooe': { name: 'KlimaTicket Oberösterreich', country: 'at', eur: 717, per: 'year', kind: 'covers' },
  'klimaticket-sbg': { name: 'KlimaTicket Salzburg', country: 'at', eur: 399, per: 'year', kind: 'covers' },
  'klimaticket-stmk': { name: 'KlimaTicket Steiermark', country: 'at', eur: 532, per: 'year', kind: 'covers' },
  // up to half off ÖBB's Standard-Ticket (Classic; Comfort €89, Jugend and Family €21, Senior €31)
  vorteilscard: { name: 'Vorteilscard', country: 'at', eur: 73, per: 'year', kind: 'discount', off: 0.5 },
};
export const PASS_IDS = Object.keys(PASS_PRICES) as PassId[];
/** The price on a day ("2027-01-15"): the announced one from its date on. */
export function passPrice(id: PassId, day: string): number {
  const p = PASS_PRICES[id];
  return p.next && day >= p.next.from ? p.next.eur : p.eur;
}

// ---- Which the traveller holds ----
const HELD_KEY = jsonKey<PassId[]>('passes-v1', {
  clean: (v) => (Array.isArray(v) ? [...new Set(v.filter((x): x is PassId => typeof x === 'string' && x in PASS_PRICES))] : undefined),
  default: () => [],
  empty: (v) => !v.length,
});
/** The passes the traveller said they hold. */
export const heldPasses = (): PassId[] => HELD_KEY.get();
/** Holds `id` or not (one BahnCard at a time: choosing one drops the others); false: it could not be kept. */
export function holdPass(id: PassId, on: boolean): boolean {
  let next = heldPasses().filter((p) => p !== id);
  if (on) {
    if (id.startsWith('bahncard')) next = next.filter((p) => !p.startsWith('bahncard'));
    next.push(id);
  }
  return HELD_KEY.set(next);
}
export const onPassesChange = (fn: () => void) => HELD_KEY.onChange(fn);

// ---- What covers a ride ----
/** A ride as covers() reads it: the countries of its two ends (lowercase, as countryOf() gives them; null: not
 *  known) and its line. */
export interface PassRide { from: string | null; to: string | null; category: string; operator?: string | null }

// Long-distance trains: not in the Deutschlandticket (DB's IC that carry regional tickets on a few lines are left
// out too: the timetable does not tell them apart).
const LONG_DISTANCE = /^(ICE|IC|EC|ECE|ECM|EN|NJ|RJ|RJX|TGV|FLX|WB|D|EST|THA)$/;
// On-demand services (Anruf-Sammeltaxi, Rufbus, ALT): many take a surcharge or a ticket of their own.
const ON_DEMAND = /^(ALT|AST|RUF|ODV)$/;
// Austria: night trains (a sleeper needs a reservation) and the City Airport Train are outside the KlimaTicket Ö.
const KLIMA_OUT = /^(NJ|EN|CAT)$/;

/**
 * Whether pass `id` covers the ride, so that no ticket is needed for it. Careful rather than complete: a ride left
 * out may well be covered, one let in is.
 * - Deutschlandticket: both ends in Germany, a regional or local line (bus, tram, U-Bahn, S-Bahn, RE, RB, …), not a
 *   long-distance train, an on-demand service, a ferry or a cable car (some take it, many do not).
 * - BahnCard 100: both ends in Germany, a train other than FlixTrain (it is not valid on trams, buses and U-Bahn
 *   outside its City-Ticket, which the app cannot tell).
 * - KlimaTicket Ö: both ends in Austria, a train, tram, bus or U-Bahn (also WESTbahn), not a night train or the CAT.
 * - The regional KlimaTickets: none. They are valid in one state's network, which the stop does not say (no state
 *   in the timetable's ids): left out rather than guessed.
 * - BahnCard 25 / 50, Vorteilscard: discounts, never "covered".
 */
export function covers(id: PassId, ride: PassRide): boolean {
  const c = (ride.category || '').toUpperCase();
  const mode = categoryMode(c);
  const both = (country: string) => ride.from === country && ride.to === country;
  switch (id) {
    case 'deutschlandticket':
      return both('de') && !LONG_DISTANCE.test(c) && !ON_DEMAND.test(c) && mode !== 'cable' && mode !== 'boat';
    case 'bahncard100':
      return both('de') && mode === 'train' && c !== 'U' && !/^flix/i.test(ride.operator || '') && c !== 'FLX';
    case 'klimaticket':
      return both('at') && mode !== 'cable' && mode !== 'boat' && !KLIMA_OUT.test(c) && !/city airport train/i.test(ride.operator || '');
    default:
      return false;
  }
}

// ---- Advice: which pass would have paid off, from the prices the traveller entered ----
/** A trip kept in euros (pricing-history.ts: currency 'EUR'). */
export interface EuroSpend { date: string; country?: string; regional?: boolean; fare?: number | null }
export interface PassAdvice {
  pass: PassId;
  /** What the pass costs for the period it is compared over (a month, or a year), euros. */
  cost: number;
  per: 'month' | 'year';
  /** What the trips cost over that period, or what the card would have taken off them, euros. */
  worth: number;
}
/**
 * The passes not held that would have cost less than the tickets of the trips of the last 30 days (`days`, the
 * dates "2026-12-01"), each with what it costs and what it would have been worth, the best saving first. A yearly
 * pass is compared with twelve such months. Discount cards: what they take off (BahnCard 25 a quarter; BahnCard 50
 * and Vorteilscard half, at most: Flexpreis and Standard-Ticket only). Without per-journey prices this is all that
 * can be said: it rests on the prices entered.
 */
export function passAdvice(trips: readonly EuroSpend[], days: ReadonlySet<string>, held: readonly PassId[], today: string): PassAdvice[] {
  let de = 0, deRegional = 0, at = 0;
  for (const t of trips) {
    if (!days.has(t.date) || !(Number.isFinite(t.fare) && t.fare! > 0)) continue;
    if (t.country === 'de') { de += t.fare!; if (t.regional) deRegional += t.fare!; } else if (t.country === 'at') at += t.fare!;
  }
  const out: PassAdvice[] = [];
  const offer = (pass: PassId, worth: number) => {
    const p = PASS_PRICES[pass], cost = passPrice(pass, today);
    if (!held.includes(pass) && worth > cost) out.push({ pass, cost, per: p.per, worth: Math.round(worth * 100) / 100 });
  };
  if (deRegional) offer('deutschlandticket', deRegional);
  if (de) {
    offer('bahncard25', 12 * de * 0.25);
    offer('bahncard50', 12 * de * 0.5);
    offer('bahncard100', 12 * de);
  }
  if (at) {
    offer('klimaticket', 12 * at);
    offer('vorteilscard', 12 * at * 0.5);
  }
  return out.sort((a, b) => (b.worth - b.cost) / (b.per === 'year' ? 12 : 1) - (a.worth - a.cost) / (a.per === 'year' ? 12 : 1));
}

/** The passes of `held` that together cover every ride (the fewest, in the table's order), or null: some ride
 *  needs a ticket. */
export function coveringPasses(rides: readonly PassRide[], held: readonly PassId[]): PassId[] | null {
  if (!rides.length || !held.length) return null;
  const order = PASS_IDS.filter((p) => held.includes(p));
  const one = order.find((p) => rides.every((r) => covers(p, r)));
  if (one) return [one];
  const used: PassId[] = [];
  for (const r of rides) {
    if (used.some((p) => covers(p, r))) continue;
    const p = order.find((q) => covers(q, r));
    if (!p) return null;
    used.push(p);
  }
  return used;
}
