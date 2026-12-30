// Confirmed trip history and traveller fare profile (Half Fare, age, group, saver) in localStorage.
import { rulesNow, rulesReady } from './rules.ts';
import { textKey } from './store.ts';
export interface TicketFare {
  fare?: number | null;
  halfFare?: number | null;
}
interface PricingTrip extends TicketFare {
  from: string;
  to: string;
  departure?: string | null;
  rides: (string | null | undefined)[][];
}
export interface SavedPricingTrip extends TicketFare {
  id: string;
  from: string;
  to: string;
  date: string;
  departure?: string;
  dummy?: boolean;
}
export interface PricingProfile {
  age?: number;
  months?: number;
  groupSize?: number;
  hasHalfFare?: boolean;
  hasGA?: boolean;
  covered?: boolean;
  allUnder25?: boolean;
  seniorEligibility?: boolean;
  saver?: { full: number | null; half: number | null };
}
type PricingProfilePatch = { [K in keyof PricingProfile]?: PricingProfile[K] | null };
const keepingListeners = new Set<() => void>();
let tracking: () => boolean | undefined = () => undefined;
const keepingChanged = () => {
  for (const fn of [...keepingListeners])
    try {
      fn();
    } catch (e) {
      console.error(e);
    }
};
export function keepTripsWhen(on: (() => boolean | undefined) | null) {
  tracking = on || (() => undefined);
  keepingChanged();
}
void rulesReady.then(keepingChanged);

const keys = { trips: textKey('pricing-trip-history-v1'), profile: textKey('pricing-profile-v1') };
const damaged = { trips: textKey('pricing-trip-history-v1.damaged'), profile: textKey('pricing-profile-v1.damaged') };
interface Ledger {
  trips: SavedPricingTrip[];
  profile: PricingProfile;
  card: 'none' | 'half-fare' | 'ga' | null;
  found: SavedPricingTrip | null;
  outcome: 'saved' | 'updated' | 'duplicate';
  hasDummy: boolean;
  writes: { target: keyof typeof keys; data: string | null }[];
  damagedProfile: boolean;
  damagedTrips: boolean;
  clearDamage: boolean;
}
function ledger(action: object = { op: 'read' }): Ledger | null {
  const rules = rulesNow();
  if (!rules) return null;
  const trips = keys.trips.get(),
    profile = keys.profile.get();
  const result = rules<Ledger | null>('fares', {
    ledger: { trips, profile, keeping: tracking() === true, tools: true, action },
  });
  if (!result) return null;
  if (!result.clearDamage && result.writes.length) {
    if (result.damagedTrips && !damaged.trips.set(trips)) return null;
    if (result.damagedProfile && !damaged.profile.set(profile)) return null;
  }
  for (const { target, data } of result.writes) if (!keys[target].set(data)) return null;
  if (result.clearDamage && (!damaged.trips.remove() || !damaged.profile.remove())) return null;
  return result;
}
const list = () => ledger()?.trips ?? [];
const profile = () => ledger()?.profile ?? {};
function findConfirmed(trip: PricingTrip) {
  if (!trip.departure) return null;
  const id = rulesNow()?.<{ id: string } | null>('fares', { identify: trip })?.id;
  return id ? (ledger({ op: 'find', id })?.found ?? null) : null;
}
function confirm(trip: PricingTrip) {
  if (!trip.departure) return 'unavailable';
  return (
    ledger({ op: 'confirm', trip, prices: { fare: trip.fare, halfFare: trip.halfFare } })?.outcome ?? 'unavailable'
  );
}
function routeFare(from: string, to: string): (TicketFare & { date: string }) | null {
  if (tracking() !== true) return null;
  return rulesNow()?.('fares', { 'last-paid': { trips: list(), from, to, now: Date.now() } }) ?? null;
}
export const PRICING_HISTORY = {
  keeping: (): boolean => tracking() === true,
  setDummy: (on: boolean) => !!ledger({ op: 'dummy', on, now: Date.now() }),
  list,
  confirm,
  findConfirmed,
  profile,
  card: () => ledger()?.card ?? null,
  routeFare,
  keepingChanged,
  hasDummy: () => ledger()?.hasDummy ?? false,
  setProfile: (value: PricingProfilePatch) => !!ledger({ op: 'profile', value }),
  setHalfFare: (on: boolean) => !!ledger({ op: 'card', card: on ? 'half-fare' : 'none' }),
  update: (id: string, prices: TicketFare) => !!ledger({ op: 'update', id, prices }),
  remove: (id: string) => !!ledger({ op: 'remove', id }),
  clear: () => !!ledger({ op: 'clear' }),
  onChange: (fn: () => void): (() => void) => {
    keepingListeners.add(fn);
    const stop = [() => keepingListeners.delete(fn), keys.trips.onChange(fn), keys.profile.onChange(fn)];
    return () => stop.forEach((s) => s());
  },
};
