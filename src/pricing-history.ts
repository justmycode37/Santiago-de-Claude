// The trips kept for fare suggestions and the travel profile (the Half Fare Travelcard: the price a journey shows), in
// localStorage. Trips are kept only while the fare optimizer add-on is on and its Trip history switch too: the add-on
// hands that over (keepTripsWhen) when it starts, and takes it back when it is switched off. What is kept stays when it
// is off, and Settings can clear it then. PRICING_HISTORY.onChange tells of every change: the trips or the profile
// (here or in another tab), or whether trips are kept.
import { defineKey, jsonKey } from './store.ts';
import { swissDate } from './swiss-time.ts';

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
  /** Missing in a record of the first version when its id does not give it (pricing-history.ts, list()). */
  departure?: string;
  /** Not written by this version. A record with false is neither listed nor counted. */
  confirmed?: boolean;
  dummy?: boolean;
}
export interface PricingProfile {
  age?: number;
  months?: number;
  groupSize?: number;
  hasHalfFare?: boolean;
  /** Holds a GA Travelcard (Settings › Personal preferences): a journey the GA covers shows "GA" for its price. */
  hasGA?: boolean;
  /** The fare network (ticket-options.ts NETWORKS id) of a regional pass the traveller holds ('zvv', 'libero'…). */
  regionalPass?: string;
  covered?: boolean;
  allUnder25?: boolean;
  seniorEligibility?: boolean;
  saver?: { full: number | null; half: number | null };
}
/** What `setProfile` takes: an empty number field of the form is null. Values that are not valid are left out. */
type PricingProfilePatch = { [K in keyof PricingProfile]?: PricingProfile[K] | null };

const never = () => undefined;
let tracking: () => boolean | undefined = never;
const keepingListeners = new Set<() => void>();
/** Whether trips are kept may have changed (keepTripsWhen; settings.ts: the Trip history switch was reset, or
 *  changed in another tab): the listeners are told. */
function keepingChanged() { for (const fn of [...keepingListeners]) { try { fn(); } catch (e) { console.error(e); } } }
/** The fare optimizer (src/extensions/fares/): on() says whether trips are kept now (its Trip history switch);
 *  null: none are (it was switched off). */
export function keepTripsWhen(on: (() => boolean | undefined) | null) {
  tracking = on || never;
  keepingChanged();
}
/** The Swiss date of a moment, "2026-11-23" (not with an Intl formatter made as this loads: swiss-time.ts). */
const dateKey = (date: Date) => swissDate(date.getTime());
const fareValue = (value: number | null | undefined) => Number.isFinite(value) && value! >= 0 ? value! : null;

function cleanProfile(value: PricingProfilePatch = {}) {
  const result: PricingProfile = {};
  if (Number.isInteger(value.age) && value.age! >= 16 && value.age! <= 130) result.age = value.age!;
  if (Number.isInteger(value.months) && value.months! >= 1 && value.months! <= 12) result.months = value.months!;
  if (Number.isInteger(value.groupSize) && value.groupSize! >= 1 && value.groupSize! <= 4) result.groupSize = value.groupSize!;
  for (const field of ['hasHalfFare', 'hasGA', 'covered', 'allUnder25', 'seniorEligibility'] as const) {
    if (typeof value[field] === 'boolean') result[field] = value[field];
  }
  if (typeof value.regionalPass === 'string' && /^[a-z]{2,20}$/.test(value.regionalPass)) result.regionalPass = value.regionalPass;
  const full = fareValue(value.saver?.full);
  const half = fareValue(value.saver?.half);
  if (full! > 0 || half! > 0) result.saver = { full: full! > 0 ? full : null, half: half! > 0 ? half : null };
  return result;
}

const PROFILE_KEY = jsonKey<PricingProfile>('pricing-profile-v1', {
  clean: (v) => cleanProfile((v ?? {}) as PricingProfilePatch),
  default: () => ({}),
  empty: (p) => !Object.keys(p).length,
});
const profile = (): PricingProfile => PROFILE_KEY.get();

function setProfile(patch: PricingProfilePatch) {
  if (tracking() !== true || !patch || typeof patch !== 'object') return false;
  return saveProfile(patch);
}

function setHalfFare(confirmed: boolean) {
  return typeof confirmed === 'boolean' && saveProfile({ hasHalfFare: confirmed });
}

function setGA(confirmed: boolean) {
  return typeof confirmed === 'boolean' && saveProfile({ hasGA: confirmed });
}

/** The fare network of the traveller's regional pass; '' (or null) for none. */
function setRegionalPass(network: string | null) {
  if (network && !/^[a-z]{2,20}$/.test(network)) return false;
  const next = { ...profile() };
  delete next.regionalPass;
  return PROFILE_KEY.set(cleanProfile(network ? { ...next, regionalPass: network } : next));
}

function saveProfile(patch: PricingProfilePatch) {
  return PROFILE_KEY.set(cleanProfile({ ...profile(), ...patch }));
}

/** The trips kept, newest first (an empty list is not kept). */
const TRIPS_KEY = defineKey<SavedPricingTrip[]>('pricing-trip-history-v1', {
  parse(raw) {
    const trips = JSON.parse(raw);
    if (!Array.isArray(trips)) return undefined;
    return trips.filter((trip): trip is SavedPricingTrip => trip && trip.confirmed !== false && typeof trip.id === 'string'
      && typeof trip.from === 'string' && typeof trip.to === 'string'
      && typeof trip.date === 'string').map((saved) => {
      const trip = { ...saved, id: canonicalId(saved.id) }; // the same trip has one id, however it was saved
      if (trip.departure) return trip;
      // The original trip key included the departure before it was saved separately.
      try {
        const departure = JSON.parse(trip.id)[2];
        if (Number.isFinite(Date.parse(departure))) return { ...trip, departure };
      } catch { /* A date-only record can still be used. */ }
      return trip;
    });
  },
  serialize: (trips) => (trips.length ? JSON.stringify(trips) : null),
  default: () => [], // (also when the browser blocks access to local storage)
});
const list = (): SavedPricingTrip[] => TRIPS_KEY.get();
const save = (trips: SavedPricingTrip[]) => TRIPS_KEY.set(trips);

// A ride's times as instants: the same departure was written "2026-11-23T12:31:00+0100" by the planner the app
// used before and "2026-11-23T11:31:00.000Z" now, and both must give the same trip
const instant = (value: unknown) => {
  const t = typeof value === 'string' ? Date.parse(value) : NaN;
  return Number.isFinite(t) ? new Date(t).toISOString() : value;
};
function tripId({ from, to, departure, rides }: Partial<PricingTrip>) {
  if (typeof from !== 'string' || !from.trim() || typeof to !== 'string' || !to.trim()
    || departure == null || !Array.isArray(rides) || !rides.length) return null;
  const date = new Date(departure);
  const times = rides.map((ride) => (Array.isArray(ride) ? ride.map((x, k) => (k === 3 ? instant(x) : x)) : ride));
  return Number.isFinite(date.getTime()) ? JSON.stringify([from, to, date.toISOString(), times]) : null;
}
// A saved trip's id in that form: records saved before carry the times as they were written then
function canonicalId(saved: string) {
  try {
    const [from, to, departure, rides] = JSON.parse(saved);
    return tripId({ from, to, departure, rides }) || saved;
  } catch {
    return saved;
  }
}

function findConfirmed(trip: PricingTrip) {
  if (!tracking()) return null;
  const id = tripId(trip);
  return list().find((item) => item.id === id) || null;
}

function confirm(trip: Partial<PricingTrip> = {}) {
  if (!tracking()) return 'unavailable';
  const id = tripId(trip);
  if (!id) return 'unavailable';
  const trips = list();
  const existing = trips.find((item) => item.id === id);
  const fare = fareValue(trip.fare);
  const halfFare = fareValue(trip.halfFare);
  if (existing) {
    if (existing.fare === fare && existing.halfFare === halfFare) return 'duplicate';
    existing.fare = fare;
    existing.halfFare = halfFare;
    return save(trips) ? 'updated' : 'unavailable';
  }
  const date = dateKey(new Date(trip.departure!));
  const departure = new Date(trip.departure!).toISOString();
  return save([{ id, from: trip.from!, to: trip.to!, date, departure, fare, halfFare }, ...trips]) ? 'saved' : 'unavailable';
}

function routeFare(from: string, to: string): (TicketFare & { date: string }) | null {
  if (typeof from !== 'string' || typeof to !== 'string') return null;
  const routeKey = (name: string) => name.trim().normalize().toLocaleLowerCase('de-CH');
  if (tracking() !== true) return null;
  const today = dateKey(new Date());
  const origin = routeKey(from);
  const destination = routeKey(to);
  let best: ReturnType<typeof routeFare> = null;
  let bestDeparture = -Infinity;
  for (const trip of list()) {
    if (trip.date > today || Date.parse(trip.departure!) > Date.now()) continue;
    if (routeKey(trip.from) !== origin || routeKey(trip.to) !== destination) continue;
    const departure = Date.parse(trip.departure!);
    const departureTime = Number.isFinite(departure) ? departure : -Infinity;
    if (best && (best.date > trip.date || (best.date === trip.date && bestDeparture >= departureTime))) continue;
    const fare = fareValue(trip.fare);
    const halfFare = fareValue(trip.halfFare);
    if (fare !== null || halfFare !== null) {
      best = { fare, halfFare, date: trip.date };
      bestDeparture = departureTime;
    }
  }
  return best;
}

// Developer options: weekday Bern ↔ Zürich commutes on the past four weeks, marked dummy so they can be removed again
function dummyTrips() {
  const trips: SavedPricingTrip[] = [];
  for (let back = 1; back <= 28; back++) {
    const day = new Date();
    day.setDate(day.getDate() - back);
    if (day.getDay() === 0 || day.getDay() === 6) continue;
    for (const [hour, from, to] of [[17, 'Zürich HB', 'Bern'], [7, 'Bern', 'Zürich HB']] as [number, string, string][]) {
      day.setHours(hour, 32, 0, 0);
      const departure = day.toISOString();
      trips.push({ id: JSON.stringify([from, to, departure, [['dummy']]]), from, to,
        date: dateKey(day), departure, fare: 56, halfFare: 28, dummy: true });
    }
  }
  return trips;
}

function setDummy(on: boolean) {
  const own = list().filter((trip) => !trip.dummy);
  const trips = on ? [...own, ...dummyTrips()] : own;
  return save(trips.sort((a, b) => String(b.departure).localeCompare(String(a.departure))));
}

export const PRICING_HISTORY = {
  /** Whether trips are being kept now (the fare optimizer is on, with Trip history). */
  keeping: (): boolean => tracking() === true,
  setDummy,
  hasDummy: (): boolean => list().some((trip) => trip.dummy),
  list,
  dateKey,
  confirm,
  findConfirmed,
  profile,
  setProfile,
  setHalfFare,
  setGA,
  setRegionalPass,
  routeFare,
  update(id: string, { fare, halfFare }: TicketFare): boolean {
    if (tracking() !== true) return false;
    const trips = list();
    if (!trips.some((trip) => trip.id === id)) return false;
    return save(trips.map((trip) => trip.id === id
      ? { ...trip, fare: fareValue(fare), halfFare: fareValue(halfFare) } : trip));
  },
  remove: (id: string): boolean => save(list().filter((trip) => trip.id !== id)),
  clear: (): boolean => save([]),
  /** `fn` is called after the trips or the profile changed (here or in another tab), and when whether trips are
   *  kept may have changed. Returns what stops it. */
  onChange(fn: () => void): () => void {
    keepingListeners.add(fn);
    const stop = [TRIPS_KEY.onChange(fn), PROFILE_KEY.onChange(fn)];
    return () => { keepingListeners.delete(fn); stop.forEach((s) => s()); };
  },
  keepingChanged,
};
