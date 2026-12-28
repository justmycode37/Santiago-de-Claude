import { kDur, platformKey } from '../util.ts';
export { kDur };
import type { Journey, JourneyRide } from '../engine-journey.ts';
import { saidChange, saidOf } from '../said.ts';
import {
  AlertKind,
  AlertSeverity,
  QuayAccess,
  WalkKind,
  type Journey as ApiJourney,
  type JourneyAlert,
  type RideLeg,
  type StopCall,
  type Walk,
} from '../kante-api.ts';

export interface ChangeSpare {
  s: number;
  level: 'ok' | 'tight' | 'missed';
  short: boolean;
}
export interface WalkFacts {
  stairsUp: number;
  stairsDown: number;
  escalators: number;
  lifts: number;
  stepFree: boolean;
  approximate: boolean;
}
type Covered = {
  approx?: boolean;
  noPath?: boolean;
  approxTo?: number | null;
  approxFrom?: number | null;
  facts?: WalkFacts;
};
export const kDurExact = (s: number) =>
  ((n) => (n < 60 ? `${n} s` : n < 90 ? (n % 60 ? `1 min ${n % 60} s` : '1 min') : kDur(Math.floor(n / 60) * 60)))(
    Math.max(0, Math.round(s)),
  );
const SAID_IN_PLACE = new Set<AlertKind>([
  AlertKind.TIGHT_CHANGE,
  AlertKind.MISSED_CONNECTION,
  AlertKind.PLATFORM_CHANGE,
  AlertKind.DELAY,
  AlertKind.LONG_WALK,
]);
const ROW_SAID = new Set<AlertKind>([
  AlertKind.CANCELLED,
  AlertKind.TIGHT_CHANGE,
  AlertKind.MISSED_CONNECTION,
  AlertKind.LONG_WALK,
]);
const walkOf = (j: Pick<ApiJourney, 'legs'>, a: JourneyAlert) =>
  ((k) => (k?.case === 'walk' ? k.value : null))(a.leg != null ? j.legs[a.leg]?.kind : null);
export const walkAlerts = (j: ApiJourney, legs: readonly Walk[] | null | undefined) =>
  (j.alerts || []).filter((a) => {
    const w = walkOf(j, a);
    return (
      !SAID_IN_PLACE.has(a.kind) &&
      !!w &&
      !!legs?.some(
        (l) => l === w || (l.dep === w.dep && l.arr === w.arr && l.kind === w.kind && l.durationS === w.durationS),
      )
    );
  });
export const topAlerts = (j: ApiJourney) =>
  (j.alerts || [])
    .filter(
      (a) =>
        a.severity > AlertSeverity.INFO &&
        !SAID_IN_PLACE.has(a.kind) &&
        a.kind !== AlertKind.CANCELLED &&
        !walkOf(j, a),
    )
    .sort((a, b) => b.severity - a.severity);
/** By what was heard last, however long ago: a cancellation stays until a newer answer says otherwise, also the one it was planned with. */
export const isOff = (s: Pick<JourneyRide, 'legs' | 'live'>) =>
  saidOf(s)?.cancelled ?? s.legs.some((l, n) => s.live?.[n]?.trip?.cancelled ?? l.cancelled);
export type StopTime = 'arr' | 'dep';
export const AIMED = { arr: 'aimedArr', dep: 'aimedDep' } as const;
export const hasForecast = (c: StopCall | null | undefined, which: StopTime) =>
  !!c && c[which] != null && c.live && c[AIMED[which]] != null;
const isMoved = (c: StopCall) => !!c.plannedLabel && platformKey(c.plannedLabel) !== platformKey(c.quay?.label);
/** So many seconds less than the engine's walk takes are too little for it. */
const SHORT_OF_WALK_S = 60;
/** The engine says it (`missedOverS`), or for one that does not: the change still fits the engine's own walk (`walkS`; null: it has none for it): both platforms are the planned ones, and the time between the
 *  rides as they now run (`roomS`, less a stay) is not a minute shorter than that walk. None at all is too little for any walk. */
export const isAsPlanned = (
  prev: Pick<JourneyRide, 'to'>,
  next: Pick<JourneyRide, 'from'>,
  roomS: number,
  walkS: number | null,
  seen = false, // the phone knows better when one is there: then the engine's word is not asked for
): boolean => {
  const said = seen ? undefined : saidChange(next);
  if (said?.spareS != null) return said.missedOverS == null;
  return walkS != null && roomS > 0 && walkS - roomS < SHORT_OF_WALK_S && !isMoved(prev.to) && !isMoved(next.from);
};
/** With too little time such a change is tight, not missed: it is only our own walk that takes longer (JourneyNotes.swift). */
export const spareLevel = (s: number, asPlanned: boolean): ChangeSpare['level'] =>
  s < 0 && !asPlanned ? 'missed' : s < 120 ? 'tight' : 'ok';
export function changeSpares(conn: Pick<Journey, 'parts'>, extraMin = 0): ChangeSpare[] {
  const out: ChangeSpare[] = [];
  let prev: JourneyRide | null = null,
    walkS = 0;
  for (const p of conn.parts) {
    if (p.type === 'walk') {
      if (p.kind === WalkKind.TO_VIA || p.kind === WalkKind.FROM_VIA) prev = null;
      else if (prev) walkS += p.durationS || 0;
      continue;
    }
    const a = prev?.to?.arr,
      d = p.from?.dep,
      s = a != null && d != null ? d - a - walkS : null;
    if (s != null)
      out.push({
        s,
        level: spareLevel(s, isAsPlanned(prev!, p, d! - a!, walkS)),
        short: extraMin > 0 && s < extraMin * 60,
      });
    [prev, walkS] = [p, 0];
  }
  return out;
}
export function rowNotes(conn: Journey, extraMin = 0, shown?: readonly Pick<ChangeSpare, 'level' | 'short'>[] | null) {
  const spares = shown || changeSpares(conn, extraMin);
  const flag: 'tight' | 'missed' | null = spares.some((s) => s.level === 'missed')
    ? 'missed'
    : spares.some((s) => s.level === 'tight' || s.short)
      ? 'tight'
      : null;
  const first = conn.legs.findIndex((l) => l.kind.case === 'ride');
  const alert = (conn.alerts || [])
    .filter(
      (a) =>
        a.severity > AlertSeverity.INFO &&
        !ROW_SAID.has(a.kind) &&
        (walkOf(conn, a)?.kind ?? WalkKind.TRANSFER) === WalkKind.TRANSFER &&
        !(a.kind === AlertKind.PLATFORM_CHANGE && a.leg === first),
    )
    .reduce<JourneyAlert | null>((a, b) => (!a || b.severity > a.severity ? b : a), null);
  return { cancelled: conn.parts.some((p) => p.type === 'ride' && isOff(p)), flag, alert };
}
export const factsOf = (w: Walk): WalkFacts => ({
  stairsUp: w.stairsUp || 0,
  stairsDown: w.stairsDown || 0,
  escalators: w.escalators || 0,
  lifts: w.lifts || 0,
  stepFree: !!w.stepFree,
  approximate: !!w.approximate,
});
const unchecked = (parts: readonly (Covered | null | undefined)[]) =>
  parts.some((p) => !p || p.approx || p.noPath || p.approxTo != null || p.approxFrom != null || !!p.facts?.approximate);
export function walkFeatures(parts: readonly (Covered | null | undefined)[], stepFreeAsked: boolean) {
  const fs = parts.map((p) => p?.facts).filter((f): f is WalkFacts => !!f);
  const [up, down, esc, lifts] = (['stairsUp', 'stairsDown', 'escalators', 'lifts'] as const).map((k) =>
    fs.reduce((n, f) => n + f[k], 0),
  );
  const text = [
    up && `${up} ${up === 1 ? 'step' : 'steps'} up`,
    down && `${down} ${down === 1 ? 'step' : 'steps'} down`,
    esc && (esc === 1 ? 'escalator' : `${esc} escalators`),
    lifts && (lifts === 1 ? 'lift' : `${lifts} lifts`),
  ].filter((s): s is string => !!s);
  return {
    text,
    stepFree:
      fs.length > 0 &&
      fs.length === parts.length &&
      fs.every((f) => f.stepFree) &&
      !unchecked(parts) &&
      (esc + lifts > 0 || stepFreeAsked),
  };
}
export const stepFreeUnknown = (parts: readonly (Covered | null | undefined)[], stepFreeAsked: boolean) =>
  stepFreeAsked && unchecked(parts);
export const STEP_FREE_UNKNOWN = 'Step-free access not checked: part of this walk is not mapped';
export const officialShort = (waitS: number | null, officialMinS: number | null | undefined) =>
  waitS != null && officialMinS != null && officialMinS > 0 && waitS < officialMinS
    ? `Shorter than the official ${Math.ceil(officialMinS / 60)} min change time here`
    : '';
export const earlyText = (walkArr: number | null, rideDep: number | null) =>
  walkArr != null && rideDep != null && (rideDep - walkArr) / 1000 >= 60
    ? `to be there ${kDur(Math.floor((rideDep - walkArr) / 60000) * 60)} early`
    : '';
export const ACCESS: Partial<Record<QuayAccess, { text: string; ok: boolean }>> = {
  [QuayAccess.AUTONOMOUS]: { text: 'Step-free boarding', ok: true },
  [QuayAccess.ASSISTED]: { text: 'Boarding with staff help', ok: false },
  [QuayAccess.ASSISTED_ON_NOTICE]: { text: 'Boarding help must be booked ahead', ok: false },
  [QuayAccess.NOT_ACCESSIBLE]: { text: 'Not wheelchair accessible', ok: false },
};
export const headwayText = (ride: Pick<JourneyRide, 'legs'>) =>
  ((h) => (h ? `Runs about every ${kDur(h)}; times are approximate` : ''))(
    ride.legs.find((l) => l.headwayS && l.headwayS > 0)?.headwayS,
  );
export const continuesAs = (ride: Pick<JourneyRide, 'legs'>, label: (l: RideLeg) => string) =>
  ride.legs.filter(
    (l, n) => n > 0 && (label(l) !== label(ride.legs[n - 1]) || l.headsign !== ride.legs[n - 1].headsign),
  );
