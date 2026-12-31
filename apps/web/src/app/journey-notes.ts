import { rulesNow } from '../rules.ts';
import { journeyRules } from '../plan-flow.ts';
import * as Timeline from '../timeline-wire.ts';
import { kDur } from '../util.ts';
export { kDur };
import type { Journey, JourneyRide } from '../engine-journey.ts';
import { saidChange, saidOf } from '../said.ts';
import {
  AlertKind,
  AlertSeverity,
  ChangeLevel,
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
  level: 'ok' | 'tight' | 'missed' | null;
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
export const isOff = (s: JourneyRide) => !!saidOf(s)?.cancelled;
export type StopTime = 'arr' | 'dep';
export const AIMED = { arr: 'aimedArr', dep: 'aimedDep' } as const;
export const hasForecast = (c: StopCall | null | undefined, which: StopTime) =>
  !!c && c[which] != null && c.live && c[AIMED[which]] != null;
/** Ask locally. Only the measured walk and the limits from SaidChange are needed. */
export function measuredChange(roomS: number, walkS: number, seen: boolean, next?: JourneyRide, laterS = 0, stayS = 0) {
  const c = next && saidChange(next);
  const said = c && { spareS: c.spareS, tightOverS: c.tightOverS, missedOverS: c.missedOverS };
  const result = rulesNow()?.<{ spare: number; level: ChangeSpare['level']; stands: boolean }>('ways', {
    change: { roomS, walkS, laterS, stayS, seen, said },
  });
  if (result) return result;
  // Without the library the journey still has the engine's own assessment.
  const level = c ? LEVEL[c.level as keyof typeof LEVEL] : undefined;
  return { spare: roomS - walkS, level: level ?? null, stands: level != null && level !== 'missed' };
}
const LEVEL = { [ChangeLevel.OK]: 'ok', [ChangeLevel.TIGHT]: 'tight', [ChangeLevel.MISSED]: 'missed' } as const;
/** The change to `next` as the engine says it. */
export function spareSaid(next: JourneyRide): (Pick<ChangeSpare, 's' | 'level'> & { walkS?: number }) | null {
  const c = saidChange(next);
  return c?.spareS == null
    ? null
    : {
        s: c.stationWalk?.spareS ?? c.spareS,
        walkS: c.stationWalk?.durationS,
        level: LEVEL[c.level as keyof typeof LEVEL] ?? 'ok',
      };
}
export function rowNotes(conn: Journey, spares: readonly Pick<ChangeSpare, 'level' | 'short'>[] = []) {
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
/** What who asked for no stairs, or for few, is told of a walk that was not looked at for them. */
export const stairsUnknown = (
  parts: readonly (Covered | null | undefined)[],
  asked: { stepFree?: boolean; fewerStairs?: boolean },
): string | null =>
  !unchecked(parts) ? null : asked.stepFree ? STEP_FREE_UNKNOWN : asked.fewerStairs ? STAIRS_UNKNOWN : null;
/** The engine had no map there: the walk is a line, and its time estimated from the distance. */
export const isGuessed = (st: {
  walks?: readonly ({ approx?: boolean; walkS?: number } | null | undefined)[] | null;
}) => !!st.walks?.length && st.walks.every((w) => !!w?.approx && w.walkS != null);
const STEP_FREE_UNKNOWN = 'Step-free access not checked: part of this walk is not mapped';
const STAIRS_UNKNOWN = 'Stairs not checked: part of this walk is not mapped';
export const NEW_WAY_UNKNOWN = 'Platform changed. Check the station signs for the new walking route.';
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
/** Most urgent boarding warning, with the original stop kept out of the rules request. */
export function boardingNotice(rides: JourneyRide[]) {
  const access = rides.map((ride) => ({
    access: ride.from.quay?.access,
    aboard: !!ride.legs[0]?.onboard,
    cancelled: isOff(ride),
    skipped: !!ride.from.skipped || !!saidOf(ride)?.board?.leftOut,
  }));
  const notice = rulesNow()?.<{
    ride: number;
    kind: 'confirmed' | 'unknown' | 'staff' | 'booking' | 'inaccessible';
  } | null>('journey', { access });
  if (!notice || notice.kind === 'confirmed') return null;
  const quay = rides[notice.ride].from.quay;
  return {
    unknown: notice.kind === 'unknown',
    severe: notice.kind === 'inaccessible',
    text: (quay && ACCESS[quay.access]?.text) ?? 'Step-free boarding not confirmed',
    stop: quay?.stationName || '',
  };
}

export const headwayText = (ride: Pick<JourneyRide, 'legs'>) =>
  ((h) => (h ? `Runs about every ${kDur(h)}; times are approximate` : ''))(
    ride.legs.find((l) => l.headwayS && l.headwayS > 0)?.headwayS,
  );
export const continuesAs = (ride: Pick<JourneyRide, 'legs'>, label: (l: RideLeg) => string) =>
  Timeline.turns(journeyRules(), { legs: ride.legs.map((l) => ({ label: label(l), headsign: l.headsign })) }).map(
    (n) => ride.legs[n],
  );
