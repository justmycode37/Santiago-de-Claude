// DE/AT travel passes (docs/regions.md, hand-kept prices as of 2026-12): held passes in store.ts, ride coverage, and 30-day spend advice.
import { jsonKey } from './store.ts';
import { categoryMode } from './line-colors.ts';

export type PassId = 'deutschlandticket' | 'bahncard25' | 'bahncard50' | 'bahncard100' | 'klimaticket'
  | 'klimaticket-vor' | 'klimaticket-ooe' | 'klimaticket-sbg' | 'klimaticket-stmk' | 'vorteilscard';
export interface PassPrice { name: string; country: string; eur: number; per: 'month' | 'year'; kind: 'covers' | 'discount'; off?: number; next?: { eur: number; from: string } }
export interface PassRide { from: string | null; to: string | null; category: string; operator?: string | null }
export interface EuroSpend { date: string; country?: string; regional?: boolean; fare?: number | null }
export interface PassAdvice { pass: PassId; cost: number; per: 'month' | 'year'; worth: number }

/** Hand-kept 2nd-class adult prices (as of 2026-12; update when tariffs change). */
export const PASS_PRICES_AS_OF = '2026-12';
export const PASS_PRICES: Record<PassId, PassPrice> = {
  deutschlandticket: { name: 'Deutschlandticket', country: 'de', eur: 63, per: 'month', kind: 'covers', next: { eur: 66.8, from: '2027-01-01' } },
  bahncard25: { name: 'BahnCard 25', country: 'de', eur: 62.9, per: 'year', kind: 'discount', off: 0.25 },
  bahncard50: { name: 'BahnCard 50', country: 'de', eur: 244, per: 'year', kind: 'discount', off: 0.5 },
  bahncard100: { name: 'BahnCard 100', country: 'de', eur: 4899, per: 'year', kind: 'covers' },
  klimaticket: { name: 'KlimaTicket Ö', country: 'at', eur: 1400, per: 'year', kind: 'covers', next: { eur: 1428, from: '2027-01-01' } },
  // Regional KlimaTickets (2027 prices; excluded from covers() because stop ids do not encode federal states)
  'klimaticket-vor': { name: 'KlimaTicket VOR Region', country: 'at', eur: 570, per: 'year', kind: 'covers' },
  'klimaticket-ooe': { name: 'KlimaTicket Oberösterreich', country: 'at', eur: 717, per: 'year', kind: 'covers' },
  'klimaticket-sbg': { name: 'KlimaTicket Salzburg', country: 'at', eur: 399, per: 'year', kind: 'covers' },
  'klimaticket-stmk': { name: 'KlimaTicket Steiermark', country: 'at', eur: 532, per: 'year', kind: 'covers' },
  vorteilscard: { name: 'Vorteilscard', country: 'at', eur: 73, per: 'year', kind: 'discount', off: 0.5 },
};
export const PASS_IDS = Object.keys(PASS_PRICES) as PassId[];
export const passPrice = (id: PassId, day: string): number => { const p = PASS_PRICES[id]; return p.next && day >= p.next.from ? p.next.eur : p.eur; };

const HELD_KEY = jsonKey<PassId[]>('passes-v1', {
  clean: (v) => (Array.isArray(v) ? [...new Set(v.filter((x): x is PassId => typeof x === 'string' && x in PASS_PRICES))] : undefined),
  default: () => [], empty: (v) => !v.length,
});
export const heldPasses = (): PassId[] => HELD_KEY.get();
/** Toggle `id` (mutually exclusive among BahnCards); returns false if storage failed. */
export function holdPass(id: PassId, on: boolean): boolean {
  let next = heldPasses().filter((p) => p !== id);
  if (on) { if (id.startsWith('bahncard')) next = next.filter((p) => !p.startsWith('bahncard')); next.push(id); }
  return HELD_KEY.set(next);
}
export const onPassesChange = (fn: () => void) => HELD_KEY.onChange(fn);

const LONG_DISTANCE = /^(ICE|IC|EC|ECE|ECM|EN|NJ|RJ|RJX|TGV|FLX|WB|D|EST|THA)$/;
const ON_DEMAND = /^(ALT|AST|RUF|ODV)$/;
const KLIMA_OUT = /^(NJ|EN|CAT)$/;
/** Conservative pass coverage check: D-Ticket (DE regional/local), BC100 (DE trains excl. FlixTrain), KlimaTicket Ö (AT excl. night/CAT). */
export function covers(id: PassId, ride: PassRide): boolean {
  const c = (ride.category || '').toUpperCase(), mode = categoryMode(c), both = (cc: string) => ride.from === cc && ride.to === cc;
  if (id === 'deutschlandticket') return both('de') && !LONG_DISTANCE.test(c) && !ON_DEMAND.test(c) && mode !== 'cable' && mode !== 'boat';
  if (id === 'bahncard100') return both('de') && mode === 'train' && c !== 'U' && !/^flix/i.test(ride.operator || '') && c !== 'FLX';
  if (id === 'klimaticket') return both('at') && mode !== 'cable' && mode !== 'boat' && !KLIMA_OUT.test(c) && !/city airport train/i.test(ride.operator || '');
  return false;
}

/** Unheld passes whose annualized/monthly worth over `days` (30d window) beats cost, best monthly saving first. */
export function passAdvice(trips: readonly EuroSpend[], days: ReadonlySet<string>, held: readonly PassId[], today: string): PassAdvice[] {
  let de = 0, deRegional = 0, at = 0;
  for (const t of trips) if (days.has(t.date) && Number.isFinite(t.fare) && t.fare! > 0) {
    if (t.country === 'de') { de += t.fare!; if (t.regional) deRegional += t.fare!; }
    else if (t.country === 'at') at += t.fare!;
  }
  const out: PassAdvice[] = [];
  const offer = (pass: PassId, worth: number) => {
    const cost = passPrice(pass, today);
    if (worth > cost && !held.includes(pass)) out.push({ pass, cost, per: PASS_PRICES[pass].per, worth: Math.round(worth * 100) / 100 });
  };
  if (deRegional) offer('deutschlandticket', deRegional);
  if (de) { offer('bahncard25', 3 * de); offer('bahncard50', 6 * de); offer('bahncard100', 12 * de); }
  if (at) { offer('klimaticket', 12 * at); offer('vorteilscard', 6 * at); }
  return out.sort((a, b) => (b.worth - b.cost) / (b.per === 'year' ? 12 : 1) - (a.worth - a.cost) / (a.per === 'year' ? 12 : 1));
}
export function coveringPasses(rides: readonly PassRide[], held: readonly PassId[]): PassId[] | null {
  if (!rides.length || !held.length) return null;
  const order = PASS_IDS.filter((p) => held.includes(p)), one = order.find((p) => rides.every((r) => covers(p, r)));
  if (one) return [one];
  const used: PassId[] = [];
  for (const r of rides) if (!used.some((p) => covers(p, r))) { const p = order.find((q) => covers(q, r)); if (!p) return null; used.push(p); }
  return used;
}
