import { rulesNow } from '../../rules.ts';
import { fold } from '../../search-history.ts';
import { nextDay, swissParts } from '../../swiss-time.ts';
import { DEFAULT_PREFS, lengthM, skiReach, type Box, type LngLat, type SkiArea } from './route.ts';

/** The day sheet loads the local rules before asking. Positions never go to a rules server. */
const ask = <T>(body: object) => rulesNow()!<T>('ski-day', body);
export interface Valley {
  lift: number;
  name: string;
  ll: LngLat;
  km: number;
}
export interface Trip {
  dep: number;
  arr: number;
  changes: number;
}
export const plain = (s: string) => fold(s).replace(/[^a-z0-9]+/g, '');

export function findAreas<A extends { id: string; n: string; b: Box }>(
  areas: A[],
  text: string,
  stops: { n: string; at: LngLat[] }[],
): A[] {
  const q = plain(text),
    byId = new Map(areas.map((a) => [a.id, a]));
  const ids = ask<string[]>({
    areas: {
      text: q,
      areas: areas.map((a) => [a.id, plain(a.n), a.b]),
      // Only copy matching platform edges into Wasm.
      stops: stops.flatMap((s) => (q && s.n.startsWith(q) ? s.at.map((p) => [s.n, p]) : [])),
    },
  });
  return ids.map((id) => byId.get(id)!);
}

type StopAt = (p: LngLat) => { m: number; train: boolean } | null;
function metadata(area: SkiArea, stopAt?: StopAt) {
  return area.lifts.map((l) => {
    const at = l.c[0],
      stop = at && stopAt?.(at);
    return {
      name: l.n ?? '',
      kind: l.k,
      joined: !!l.j || l.c.length < 2,
      at: at ?? [0, 0],
      length: stopAt ? lengthM(l.c) : 0,
      // Infinity means the stop index was searched and nothing was nearby. Null means no index.
      stop: stop ? Math.min(stop.m, Number.MAX_SAFE_INTEGER) : null,
      train: !!stop?.train,
    };
  });
}

/** Measure only the feet the rules ask for on the local piste graph. */
export function valleys(area: SkiArea, stopAt: StopAt, max?: number, start: LngLat | null = null): Valley[] {
  const lifts = metadata(area, stopAt),
    { feet } = ask<{ feet: number[] }>({ feet: { lifts } }),
    measured = skiReach(
      area,
      feet.map((i) => area.lifts[i].c[0]),
      DEFAULT_PREFS,
    ),
    reach = measured.map(({ km, downKm }, i) => ({ lift: feet[i], km, down: downKm }));
  return ask<typeof reach>({ valleys: { lifts, reach, start, max } }).map(({ lift, km }) => ({
    lift,
    km,
    name: area.lifts[lift].n ?? '',
    ll: area.lifts[lift].c[0],
  }));
}

type Going = { dep: number; arr: number; transfers: number };
type Offer<J> = { v: Valley; trips: J[]; walk?: number };
type Pick = Trip & { lift: number; index: number | null; shut: boolean };

/** Only times and counts cross the local bridge. Keep the actual journeys for opening and sharing. */
export function comparison<J extends Going>(
  area: SkiArea,
  list: Offer<J>[],
  from: number,
  by: number,
  longest: number,
  soonest: boolean,
) {
  const lifts = metadata(area),
    offers = list.map(({ v, trips, walk }) => ({
      lift: v.lift,
      km: v.km,
      walk,
      trips: trips.map(({ dep, arr, transfers }) => ({ dep, arr, changes: transfers })),
    }));
  const compare = (open: (boolean | null)[]) =>
    ask<Pick[]>({ compare: { lifts, offers, from: Math.ceil(from), by, longest, soonest, open } });
  const choices = compare([]).map(({ lift, index, dep, arr, changes }) => {
    const { v, trips } = list.find((o) => o.v.lift === lift)!;
    return { v, j: index == null ? null : trips[index], trip: { dep: dep * 1000, arr: arr * 1000, changes } };
  });
  return { choices, compare };
}

export function usualDay(now: number): [string, string] {
  const p = swissParts(now),
    { days, hour } = ask<{ days: number; hour: number }>({ usual: { hour: p.hour } });
  return [nextDay(p.date, days), `${String(hour).padStart(2, '0')}:00`];
}

export function openToday(s: { open: (boolean | null)[]; at: number[] }, now: number) {
  const today = swissParts(now).date;
  const minutes = s.open.map((_, i) => {
    if (!(s.at[i] <= now)) return null;
    const p = swissParts(s.at[i]);
    return p.date === today ? p.hour * 60 + p.minute : null;
  });
  return ask<(boolean | null)[]>({ reports: { open: s.open, minutes } });
}
