// Confirmed trip history and traveller fare profile (Half Fare, age, group, saver) in localStorage.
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
const keepingListeners = new Set<() => void>(),
  dateKey = (date: Date) => swissDate(date.getTime());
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
const fareValue = (v: number | null | undefined) => (Number.isFinite(v) && v! >= 0 ? v! : null);
const INT_FIELDS = [
  ['age', 16, 130],
  ['months', 1, 12],
  ['groupSize', 1, 4],
] as const;
const BOOL_FIELDS = ['hasHalfFare', 'covered', 'allUnder25', 'seniorEligibility'] as const;
function cleanProfile(v: PricingProfilePatch = {}) {
  const r: PricingProfile = {},
    full = fareValue(v.saver?.full),
    half = fareValue(v.saver?.half);
  for (const [k, min, max] of INT_FIELDS) if (Number.isInteger(v[k]) && v[k]! >= min && v[k]! <= max) r[k] = v[k]!;
  for (const k of BOOL_FIELDS) if (typeof v[k] === 'boolean') r[k] = v[k];
  if (full! > 0 || half! > 0) r.saver = { full: full! > 0 ? full : null, half: half! > 0 ? half : null };
  return r;
}
const PROFILE_KEY = jsonKey<PricingProfile>('pricing-profile-v1', {
  clean: (v) => cleanProfile((v ?? {}) as PricingProfilePatch),
  default: () => ({}),
  empty: (p) => !Object.keys(p).length,
});
const profile = (): PricingProfile => PROFILE_KEY.get(),
  saveProfile = (patch: PricingProfilePatch) => PROFILE_KEY.set(cleanProfile({ ...profile(), ...patch }));
const instant = (v: unknown) =>
  typeof v === 'string' && Number.isFinite(Date.parse(v)) ? new Date(Date.parse(v)).toISOString() : v;
function tripId({ from, to, departure, rides }: Partial<PricingTrip>) {
  if (
    typeof from !== 'string' ||
    !from.trim() ||
    typeof to !== 'string' ||
    !to.trim() ||
    departure == null ||
    !Array.isArray(rides) ||
    !rides.length
  )
    return null;
  const date = new Date(departure),
    times = rides.map((r) => (Array.isArray(r) ? r.map((x, k) => (k === 3 ? instant(x) : x)) : r));
  return Number.isFinite(date.getTime()) ? JSON.stringify([from, to, date.toISOString(), times]) : null;
}
const isSavedTrip = (t: unknown): t is SavedPricingTrip =>
  ((o) =>
    !!o &&
    o.confirmed !== false &&
    typeof o.id === 'string' &&
    typeof o.from === 'string' &&
    typeof o.to === 'string' &&
    typeof o.date === 'string')(t as SavedPricingTrip | null);
const TRIPS_KEY = defineKey<SavedPricingTrip[]>('pricing-trip-history-v1', {
  parse(raw) {
    const trips = JSON.parse(raw);
    return !Array.isArray(trips)
      ? undefined
      : trips.filter(isSavedTrip).map((saved) => {
          let id = saved.id,
            dep = saved.departure;
          try {
            const [from, to, departure, rides] = JSON.parse(saved.id);
            id = tripId({ from, to, departure, rides }) || saved.id;
            if (!dep && Number.isFinite(Date.parse(departure))) dep = new Date(Date.parse(departure)).toISOString();
          } catch {}
          return dep ? { ...saved, id, departure: dep } : { ...saved, id };
        });
  },
  serialize: (trips) => (trips.length ? JSON.stringify(trips) : null),
  default: () => [],
});
const list = (): SavedPricingTrip[] => TRIPS_KEY.get(),
  save = (trips: SavedPricingTrip[]) => TRIPS_KEY.set(trips);
const findConfirmed = (trip: PricingTrip) =>
  ((id) => (id ? list().find((item) => item.id === id) || null : null))(tracking() ? tripId(trip) : null);
function confirm(trip: Partial<PricingTrip> = {}) {
  const id = tracking() ? tripId(trip) : null;
  if (!id) return 'unavailable';
  const trips = list(),
    existing = trips.find((item) => item.id === id),
    fare = fareValue(trip.fare),
    halfFare = fareValue(trip.halfFare);
  if (existing) {
    if (existing.fare === fare && existing.halfFare === halfFare) return 'duplicate';
    Object.assign(existing, { fare, halfFare });
    return save(trips) ? 'updated' : 'unavailable';
  }
  const d = new Date(trip.departure!);
  return save([
    { id, from: trip.from!, to: trip.to!, date: dateKey(d), departure: d.toISOString(), fare, halfFare },
    ...trips,
  ])
    ? 'saved'
    : 'unavailable';
}
function routeFare(from: string, to: string): (TicketFare & { date: string }) | null {
  if (typeof from !== 'string' || typeof to !== 'string' || tracking() !== true) return null;
  const rk = (s: string) => s.trim().normalize().toLocaleLowerCase('de-CH'),
    today = dateKey(new Date()),
    origin = rk(from),
    dest = rk(to);
  let best: ReturnType<typeof routeFare> = null,
    bestDep = -Infinity;
  for (const trip of list()) {
    const dep = Date.parse(trip.departure!),
      depT = Number.isFinite(dep) ? dep : -Infinity;
    if (trip.date > today || dep > Date.now() || rk(trip.from) !== origin || rk(trip.to) !== dest) continue;
    if (best && (best.date > trip.date || (best.date === trip.date && bestDep >= depT))) continue;
    const fare = fareValue(trip.fare),
      halfFare = fareValue(trip.halfFare);
    if (fare !== null || halfFare !== null) [best, bestDep] = [{ fare, halfFare, date: trip.date }, depT];
  }
  return best;
}
function setDummy(on: boolean) {
  const trips = list().filter((trip) => !trip.dummy);
  if (on)
    for (let back = 1; back <= 28; back++) {
      const day = new Date();
      day.setDate(day.getDate() - back);
      if (day.getDay() !== 0 && day.getDay() !== 6)
        for (const [hour, from, to] of [
          [17, 'Zürich HB', 'Bern'],
          [7, 'Bern', 'Zürich HB'],
        ] as const) {
          day.setHours(hour, 32, 0, 0);
          const departure = day.toISOString();
          trips.push({
            id: JSON.stringify([from, to, departure, [['dummy']]]),
            from,
            to,
            date: dateKey(day),
            departure,
            fare: 56,
            halfFare: 28,
            dummy: true,
          });
        }
    }
  return save(trips.sort((a, b) => String(b.departure).localeCompare(String(a.departure))));
}
export const PRICING_HISTORY = {
  keeping: (): boolean => tracking() === true,
  setDummy,
  list,
  dateKey,
  confirm,
  findConfirmed,
  profile,
  routeFare,
  keepingChanged,
  hasDummy: (): boolean => list().some((trip) => trip.dummy),
  setProfile: (patch: PricingProfilePatch) =>
    tracking() === true && !!patch && typeof patch === 'object' ? saveProfile(patch) : false,
  setHalfFare: (confirmed: boolean) => typeof confirmed === 'boolean' && saveProfile({ hasHalfFare: confirmed }),
  update(id: string, { fare, halfFare }: TicketFare): boolean {
    const trips = tracking() === true ? list() : [];
    return (
      trips.some((t) => t.id === id) &&
      save(trips.map((t) => (t.id === id ? { ...t, fare: fareValue(fare), halfFare: fareValue(halfFare) } : t)))
    );
  },
  remove: (id: string): boolean => save(list().filter((trip) => trip.id !== id)),
  clear: (): boolean => save([]),
  onChange: (fn: () => void): (() => void) => {
    keepingListeners.add(fn);
    const stop = [() => keepingListeners.delete(fn), TRIPS_KEY.onChange(fn), PROFILE_KEY.onChange(fn)];
    return () => stop.forEach((s) => s());
  },
};
