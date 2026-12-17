// Confirmed trip history and traveller fare profile (Half Fare, age, group, saver) in localStorage.
import { defineKey, jsonKey } from './store.ts';
import { swissDate } from './swiss-time.ts';

export interface TicketFare { fare?: number | null; halfFare?: number | null }
interface PricingTrip extends TicketFare { from: string; to: string; departure?: string | null; rides: (string | null | undefined)[][] }
export interface SavedPricingTrip extends TicketFare {
  id: string;
  from: string;
  to: string;
  date: string;
  departure?: string;
  confirmed?: boolean;
  dummy?: boolean;
}
export interface PricingProfile {
  age?: number;
  months?: number;
  groupSize?: number;
  hasHalfFare?: boolean;
  covered?: boolean;
  allUnder25?: boolean;
  seniorEligibility?: boolean;
  saver?: { full: number | null; half: number | null };
}
type PricingProfilePatch = { [K in keyof PricingProfile]?: PricingProfile[K] | null };

const never = () => undefined;
let tracking: () => boolean | undefined = never;
const keepingListeners = new Set<() => void>();

function keepingChanged() {
  for (const fn of [...keepingListeners]) { try { fn(); } catch (e) { console.error(e); } }
}

export function keepTripsWhen(on: (() => boolean | undefined) | null) {
  tracking = on || never;
  keepingChanged();
}

const dateKey = (date: Date) => swissDate(date.getTime());
const fareValue = (value: number | null | undefined) => (Number.isFinite(value) && value! >= 0 ? value! : null);

function cleanProfile(value: PricingProfilePatch = {}) {
  const result: PricingProfile = {};
  if (Number.isInteger(value.age) && value.age! >= 16 && value.age! <= 130) result.age = value.age!;
  if (Number.isInteger(value.months) && value.months! >= 1 && value.months! <= 12) result.months = value.months!;
  if (Number.isInteger(value.groupSize) && value.groupSize! >= 1 && value.groupSize! <= 4) result.groupSize = value.groupSize!;
  for (const field of ['hasHalfFare', 'covered', 'allUnder25', 'seniorEligibility'] as const) {
    if (typeof value[field] === 'boolean') result[field] = value[field];
  }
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
const saveProfile = (patch: PricingProfilePatch) => PROFILE_KEY.set(cleanProfile({ ...profile(), ...patch }));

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

function canonicalId(saved: string) {
  try {
    const [from, to, departure, rides] = JSON.parse(saved);
    return tripId({ from, to, departure, rides }) || saved;
  } catch { return saved; }
}

const TRIPS_KEY = defineKey<SavedPricingTrip[]>('pricing-trip-history-v1', {
  parse(raw) {
    const trips = JSON.parse(raw);
    if (!Array.isArray(trips)) return undefined;
    return trips
      .filter((t): t is SavedPricingTrip => t && t.confirmed !== false && typeof t.id === 'string' && typeof t.from === 'string' && typeof t.to === 'string' && typeof t.date === 'string')
      .map((saved) => {
        const trip = { ...saved, id: canonicalId(saved.id) };
        if (trip.departure) return trip;
        try {
          const departure = JSON.parse(trip.id)[2];
          if (Number.isFinite(Date.parse(departure))) return { ...trip, departure };
        } catch { /* keep date-only record */ }
        return trip;
      });
  },
  serialize: (trips) => (trips.length ? JSON.stringify(trips) : null),
  default: () => [],
});

const list = (): SavedPricingTrip[] => TRIPS_KEY.get();
const save = (trips: SavedPricingTrip[]) => TRIPS_KEY.set(trips);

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
  const d = new Date(trip.departure!);
  return save([{ id, from: trip.from!, to: trip.to!, date: dateKey(d), departure: d.toISOString(), fare, halfFare }, ...trips]) ? 'saved' : 'unavailable';
}

function routeFare(from: string, to: string): (TicketFare & { date: string }) | null {
  if (typeof from !== 'string' || typeof to !== 'string' || tracking() !== true) return null;
  const routeKey = (name: string) => name.trim().normalize().toLocaleLowerCase('de-CH');
  const today = dateKey(new Date());
  const origin = routeKey(from);
  const destination = routeKey(to);
  let best: ReturnType<typeof routeFare> = null;
  let bestDeparture = -Infinity;
  for (const trip of list()) {
    if (trip.date > today || Date.parse(trip.departure!) > Date.now()) continue;
    if (routeKey(trip.from) !== origin || routeKey(trip.to) !== destination) continue;
    const dep = Date.parse(trip.departure!);
    const departureTime = Number.isFinite(dep) ? dep : -Infinity;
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

function dummyTrips() {
  const trips: SavedPricingTrip[] = [];
  for (let back = 1; back <= 28; back++) {
    const day = new Date();
    day.setDate(day.getDate() - back);
    if (day.getDay() === 0 || day.getDay() === 6) continue;
    for (const [hour, from, to] of [[17, 'Zürich HB', 'Bern'], [7, 'Bern', 'Zürich HB']] as const) {
      day.setHours(hour, 32, 0, 0);
      const departure = day.toISOString();
      trips.push({ id: JSON.stringify([from, to, departure, [['dummy']]]), from, to, date: dateKey(day), departure, fare: 56, halfFare: 28, dummy: true });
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
  keeping: (): boolean => tracking() === true,
  setDummy,
  hasDummy: (): boolean => list().some((trip) => trip.dummy),
  list,
  dateKey,
  confirm,
  findConfirmed,
  profile,
  setProfile: (patch: PricingProfilePatch) => (tracking() === true && !!patch && typeof patch === 'object' ? saveProfile(patch) : false),
  setHalfFare: (confirmed: boolean) => typeof confirmed === 'boolean' && saveProfile({ hasHalfFare: confirmed }),
  routeFare,
  update(id: string, { fare, halfFare }: TicketFare): boolean {
    if (tracking() !== true) return false;
    const trips = list();
    if (!trips.some((trip) => trip.id === id)) return false;
    return save(trips.map((trip) => (trip.id === id ? { ...trip, fare: fareValue(fare), halfFare: fareValue(halfFare) } : trip)));
  },
  remove: (id: string): boolean => save(list().filter((trip) => trip.id !== id)),
  clear: (): boolean => save([]),
  onChange(fn: () => void): () => void {
    keepingListeners.add(fn);
    const stop = [TRIPS_KEY.onChange(fn), PROFILE_KEY.onChange(fn)];
    return () => { keepingListeners.delete(fn); stop.forEach((s) => s()); };
  },
  keepingChanged,
};
