// The vehicle the traveller sits in: which it is, where the phone has it, and when it is at its next stops. Worked out by the shared rules (engine/rust/crates/rules/src/own.rs)
// in this browser, from the fixes and the vehicles that the page has anyway: nobody is told where the phone is. No map and no page in here: tests/test_own.mts
import { distKm } from './geo.ts';
import type { Fix } from './gps-filter.ts';
import type { JourneyRide } from './engine-journey.ts';
import {
  HOP_PRECISION,
  LiveState,
  ObservedKind,
  coord,
  encodePath,
  ll,
  lls,
  modeWord,
  sameCoord,
  type Coord,
  type HopWay,
  type Line,
  type StopCall,
  type Trip,
} from './kante-api.ts';
import { KANTE_LIVE, type KanteShownVehicle, type KanteVehicleHop } from './live.ts';
import type { Rules } from './rules.ts';

type Place = [lat: number, lon: number];
interface Way {
  path?: string;
  start?: number;
  end?: number;
  motion?: { accel: number; brake: number; cruise: number; lenM: number };
}
interface Hop {
  from: Place;
  to: Place;
  dep: number;
  arr: number;
  seq: number;
  way?: Way;
  onward?: { seq: number; to: Place; dep: number; arr: number; way?: Way };
  behind?: Way;
  mode: string;
  onRequest?: boolean;
}
export interface OwnNear {
  id: string;
  hop: Hop;
  length: number;
  isLive: boolean;
}
export interface OwnPlan {
  id: string;
  hops: Hop[];
  length: number;
  isLive: boolean;
  follows: string | null;
  isSure: boolean;
  from: number;
  to: number;
}
export interface GotOff {
  id: string;
  seq: number;
  /** On the engine's clock (s). */
  t: number;
  at: Place | null;
  sigma: number;
}
export interface OwnStatus {
  id: string | null;
  isTrial: boolean;
  isSure: boolean;
  isLooking: boolean;
  isGoing: boolean;
  isSeen: boolean;
  isUnderWay: boolean;
  isNearExit: boolean;
  waits: { seq: number; since: number } | null;
  /** The stop where it stands as far as can be told: not one before which a signal may hold it. */
  stands: { seq: number } | null;
  /** They are in it, and it does not stand where they get off. */
  isAboard: boolean;
  out: string | null;
  gotOff: GotOff | null;
  /** They got off it at a stop before theirs, on the engine's clock (s). */
  gotOffEarly: { id: string; t: number } | null;
}
export interface OwnShown {
  id: string;
  seq: number;
  /** How far along the way to that stop. */
  share: number;
  at: Place;
  course: number | null;
  speed: number;
  dot: Place | null;
  jumped: boolean;
  isEntering: boolean;
  isSeen: boolean;
}
export interface OwnTime {
  seq: number;
  arr: number;
  dep: number | null;
}
export type OwnTimes = { id: string; isSeen: boolean; times: OwnTime[] };

/** A vehicle of an answer, as far as it is needed here. */
export type OwnVehicleHop = KanteVehicleHop & { tripId: string; serviceDate: string };
export const tripKey = (x: { tripId: string; serviceDate: string }) => `${x.tripId}|${x.serviceDate}`;

const placeOf = (c: Coord | null | undefined): Place => ((p) => [p[1], p[0]])(ll(c));
export const lngLat = (p: Place): LngLat => [p[1], p[0]];
const wayOf = (w: HopWay | null | undefined): Way | undefined =>
  w
    ? {
        ...(w.path && { path: w.path }),
        ...(w.span && { start: w.span.start, end: w.span.end }),
        ...(w.motion && {
          motion: { accel: w.motion.accel, brake: w.motion.brake, cruise: w.motion.cruise, lenM: w.motion.lenM },
        }),
      }
    : undefined;
const modeOf = (line: Partial<Line> | null | undefined) => modeWord(line?.mode);

export function nearOf(v: OwnVehicleHop, length: number, isLive: boolean): OwnNear | null {
  if (!v.from || !v.to || v.nextSeq == null) return null;
  const { onward: o } = v;
  return {
    id: tripKey(v),
    hop: {
      from: placeOf(v.from),
      to: placeOf(v.to),
      dep: v.dep,
      arr: v.arr,
      seq: v.nextSeq,
      way: wayOf(v.way),
      behind: wayOf(v.behind),
      ...(o?.to && { onward: { seq: o.nextSeq, to: placeOf(o.to), dep: o.dep, arr: o.arr, way: wayOf(o.way) } }),
      mode: modeOf(v.line),
    },
    length,
    isLive,
  };
}

/** So many stops before the one where they get on, and after the one where they get off, are known too: it is seen coming, and stands with half of its length beyond. */
const MORE = { before: 3, after: 1 };
/** It was seen at one of its stops within the last minutes: it is not a quarter of an hour elsewhere. */
const wasSeen = (trip: Trip, i = trip.liveInfo) =>
  !!i &&
  !i.inaccurate &&
  !i.congestion &&
  i.ageS != null &&
  i.ageS <= 300 &&
  (i.state === LiveState.OBSERVED ||
    (i.state === LiveState.PREDICTED && i.observedSeq != null && i.observedKind !== ObservedKind.UNSPECIFIED));

function hopsOf(calls: StopCall[], path: LngLat[], at: number[], line: Line | undefined): Hop[] {
  const hasWay =
      path.length > 1 &&
      at.length === calls.length &&
      at.every((k, n) => k >= (at[n - 1] ?? 0) && k < path.length) /* in order, and on it */,
    stops = calls.flatMap((c, n) => (c.skipped || !c.quay?.pos ? [] : [n])),
    out: Hop[] = [];
  let last = -Infinity;
  for (let k = 1; k < stops.length; k++) {
    const [a, b] = [stops[k - 1], stops[k]],
      dep = KANTE_LIVE.liveDep(calls[a]),
      arr = KANTE_LIVE.liveArr(calls[b]);
    if (dep == null || arr == null) continue;
    const leaves = Math.max(dep, last);
    last = Math.max(arr, leaves);
    out.push({
      from: placeOf(calls[a].quay!.pos),
      to: placeOf(calls[b].quay!.pos),
      dep: leaves,
      arr: last,
      seq: calls[b].seq,
      ...(hasWay && at[b] > at[a] && { way: { path: encodePath(path.slice(at[a], at[b] + 1), HOP_PRECISION) } }),
      mode: modeOf(line),
      onRequest: calls[b].onRequest,
    });
  }
  return out;
}
/** The ride of a followed journey on its leg `n`, by its trip as it was asked for last, else as it was planned. */
export function planOf(ride: JourneyRide, n: number, trip: Trip | null | undefined, length: number): OwnPlan | null {
  const leg = ride.legs[n];
  if (!leg?.from || !leg.to) return null;
  const had = trip && tripKey(trip) === tripKey(leg) && trip.pathAt.length === trip.calls.length ? trip : null,
    a = had?.calls.findIndex((c) => c.seq === leg.from!.seq) ?? -1,
    b = had?.calls.findLastIndex((c) => c.seq === leg.to!.seq) ?? -1,
    span = [Math.max(0, a - MORE.before), b + MORE.after + 1] as const;
  let hops =
    had && a >= 0 && b > a
      ? hopsOf(had.calls.slice(...span), lls(had.path), had.pathAt.slice(...span), leg.line ?? had.line)
      : [];
  const isTrip = hops.length > 0,
    calls = [leg.from, ...leg.intermediate, leg.to];
  if (!isTrip) hops = hopsOf(calls, lls(leg.path), leg.pathAt, leg.line);
  const before = ride.legs[n - 1];
  return hops.length
    ? {
        id: tripKey(leg),
        hops,
        length,
        isLive: isTrip ? KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(had)) : calls.some((c) => c.live),
        follows: before ? tripKey(before) : null,
        isSure: isTrip && wasSeen(had!),
        from: leg.from.seq,
        to: leg.to.seq,
      }
    : null;
}

/** The trip with the times that the place of the vehicle makes: what the engine expected stays where these say nothing of a stop. */
export function corrected(trip: Trip, times: OwnTime[], isSeen: boolean): Trip {
  if (!times.length) return trip;
  const by = new Map(times.map((x) => [x.seq, x])),
    calls = trip.calls.map((c): StopCall => {
      const x = by.get(c.seq);
      return !x || c.skipped
        ? c
        : {
            ...c,
            ...(c.arr != null && { aimedArr: c.aimedArr ?? c.arr, arr: Math.floor(x.arr) }),
            ...(c.dep != null && x.dep != null && { aimedDep: c.aimedDep ?? c.dep, dep: Math.floor(x.dep) }),
            live: true,
          };
    });
  const info = trip.liveInfo,
    state = isSeen ? LiveState.OBSERVED : KANTE_LIVE.isLive(info) ? info!.state : LiveState.PREDICTED;
  // (where it is by the engine goes by the times it had)
  return { ...trip, calls, position: undefined, ...(info && { liveInfo: { ...info, state } }) };
}
/** Whether any of them is other than the trip has it, by more than what is worth drawing all anew for (s). */
export const isNews = (trip: Trip, times: OwnTime[], least = 15) =>
  times.some((x) => {
    const c = trip.calls.find((c) => c.seq === x.seq);
    return !!c && !c.skipped && c.arr != null && Math.abs(c.arr - x.arr) >= least;
  });

/** So far from the last fix a vehicle is told of (m). A hop may be long: near is who drives past, too. */
const NEAR_KM = 6;
let trackers = 0;
/** One traveller's. Without the rules (they are still being loaded) it knows nothing, and everything is as it is without it. */
export class OwnVehicle {
  status: OwnStatus | null = null;
  private readonly tracker = ++trackers;
  private here: Fix | null = null;
  private plan: OwnPlan | null = null;
  private said = 'null';
  private hops = new Map<number, Pick<KanteVehicleHop, 'from' | 'to' | 'dep' | 'arr' | 'way' | 'nextSeq'>>();
  private hopsOf = '';
  private readonly rules: () => Rules | undefined;
  /** Both clocks (s): the engine's, and the one the fixes are taken by. */
  private readonly clocks: () => { engine: number; device: number };
  constructor(rules: () => Rules | undefined, clocks: () => { engine: number; device: number }) {
    [this.rules, this.clocks] = [rules, clocks];
  }

  private ask<T>(what: string, more: object = {}): T | null {
    const rules = this.rules();
    if (!rules) return null;
    try {
      return rules<T>('own', { tracker: this.tracker, ask: what, with: { ...this.clocks(), ...more } });
    } catch {
      return null; // (as if there were none; what was asked says where they are and is not written down anywhere)
    }
  }
  private take(status: OwnStatus | null) {
    this.status = status ?? this.status;
  }

  fix(f: Fix, shown: Record<string, [seq: number, share: number]>, dot: LngLat | null) {
    this.here = f;
    this.take(
      this.ask('fix', {
        fix: {
          at: [f.ll[1], f.ll[0]],
          accuracy: f.acc,
          t: f.t / 1000,
          speed: f.speed ?? null,
          course: f.course ?? null,
        },
        shown,
        dot: dot && [dot[1], dot[0]],
      }),
    );
  }
  /** The vehicles of an answer. Only those near them are told on, and only their own once it is clear which that is. */
  know(all: OwnVehicleHop[], lengthOf: (v: OwnVehicleHop) => number, isLive: (v: OwnVehicleHop) => boolean) {
    const here = this.here,
      s = this.status;
    if (!here) return;
    const near = all.flatMap((v) => {
      const mine = tripKey(v) === s?.id;
      if (mine) this.keep(v);
      const [a, b] = [ll(v.from), ll(v.to)],
        reach = NEAR_KM + here.acc / 1000 + distKm(a, b);
      const n =
        mine || (s?.isLooking !== false && Math.min(distKm(here.ll, a), distKm(here.ll, b)) < reach)
          ? nearOf(v, lengthOf(v), isLive(v))
          : null;
      return n ? [n] : [];
    });
    if (near.length || s?.isLooking !== false) this.take(this.ask('know', { near }));
  }
  /** Told again only where it is another one, or has other times. */
  follow(plan: OwnPlan | null) {
    const said = JSON.stringify(plan);
    if (said === this.said || !this.rules()) return;
    [this.said, this.plan] = [said, plan];
    this.take(this.ask('plan', { plan }));
  }
  look() {
    this.take(this.ask('status'));
  }
  /** They walk on the ways of a station: then they are out of it. */
  walks() {
    const got = this.ask<{ left: boolean; status: OwnStatus }>('walks');
    this.take(got?.status ?? null);
    return !!got?.left;
  }
  show = () => (this.status?.id ? this.ask<OwnShown>('show') : null);
  times = () => (this.status?.id ? this.ask<OwnTimes>('times') : null);
  reset() {
    this.take(this.ask('reset'));
  }

  // MARK: On the map

  private keep(v: OwnVehicleHop) {
    if (this.hopsOf !== tripKey(v)) [this.hopsOf, this.hops] = [tripKey(v), new Map()];
    const stands = sameCoord(v.from, v.to),
      { onward: o } = v;
    if (!stands && v.nextSeq != null && v.way?.path)
      this.hops.set(v.nextSeq, { from: v.from, to: v.to, dep: v.dep, arr: v.arr, way: v.way, nextSeq: v.nextSeq });
    if (o?.to && o.way?.path)
      this.hops.set(o.nextSeq, {
        from: stands ? v.from : v.to,
        to: o.to,
        dep: o.dep,
        arr: o.arr,
        way: o.way,
        nextSeq: o.nextSeq,
      });
  }
  /** The hop with this number as the map draws it; one that no answer told of is known from the plan. */
  private hop(seq: number) {
    const p = this.plan?.id === this.hopsOf ? this.plan.hops.find((h) => h.seq === seq) : null;
    return (
      this.hops.get(seq) ??
      (p?.way?.path
        ? {
            from: coord(lngLat(p.from)),
            to: coord(lngLat(p.to)),
            dep: p.dep,
            arr: p.arr,
            nextSeq: seq,
            way: { $typeName: 'kante.v1.HopWay' as const, path: p.way.path },
          }
        : null)
    );
  }
  /** The vehicle `v` where `on` has it, as the map's layout wants it. null: its way there is not known, and it stays where its times have it. */
  drawn<V extends OwnVehicleHop>(v: V, on: OwnShown, ms: number): KanteShownVehicle<V> | null {
    if (on.id !== tripKey(v)) return null;
    this.keep(v);
    const now = this.hop(on.seq),
      seqs = [...new Set([...this.hops.keys(), ...(this.plan?.id === on.id ? this.plan.hops.map((h) => h.seq) : [])])],
      before = this.hop(Math.max(...seqs.filter((n) => n < on.seq))),
      after = this.hop(Math.min(...seqs.filter((n) => n > on.seq)));
    if (!now) return null;
    // (a part of a long way may end before the vehicle)
    const span = now.way && 'span' in now.way ? now.way.span : null;
    if (span && (on.share < span.start - 0.01 || on.share > span.end + 0.01)) return null;
    const rec: V = {
      ...v,
      ...now,
      point: undefined,
      frac: null,
      t: null,
      goesOn: !!after,
      behind: before?.way,
      onward: after && {
        $typeName: 'kante.v1.Onward',
        nextSeq: after.nextSeq!,
        to: after.to,
        dep: after.dep,
        arr: after.arr,
        way: after.way,
      },
    };
    return {
      rec,
      f: on.share,
      at: ms,
      ll: KANTE_LIVE.pointAtShare(rec, on.share),
      v: on.speed,
      prev: before ? { ...v, ...before, onward: undefined, behind: undefined } : null,
    };
  }
}
