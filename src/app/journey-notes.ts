// Pure journey note/duration formatters, alert filters, walk feature summaries, and accessibility labels.
import type { Journey, JourneyRide } from '../engine-journey.ts';
import {
  AlertKind, AlertSeverity, QuayAccess, WalkKind,
  type Journey as ApiJourney, type JourneyAlert, type Leg, type RideLeg, type StopCall, type Walk,
} from '../kante-api.ts';

export interface ChangeSpare { s: number; level: 'ok' | 'tight' | 'missed'; short: boolean }
export interface WalkFacts { stairsUp: number; stairsDown: number; escalators: number; lifts: number; stepFree: boolean; approximate: boolean }
type Covered = { approx?: boolean; noPath?: boolean; approxTo?: number | null; approxFrom?: number | null; facts?: WalkFacts };

export function kDur(s: number) {
  if (s > 0 && s < 60) return '< 1 min';
  const m = Math.max(0, Math.round(s / 60));
  if (m < 60) return `${m} min`;
  const hh = Math.floor(m / 60), r = m % 60;
  return r ? `${hh} h ${String(r).padStart(2, '0')} min` : `${hh} h`;
}
export function kDurExact(s: number) {
  s = Math.max(0, Math.round(s));
  if (s < 60) return `${s} s`;
  if (s < 90) return s % 60 ? `1 min ${s % 60} s` : '1 min';
  return kDur(Math.floor(s / 60) * 60);
}

const liveS = (c: StopCall | undefined, which: 'arr' | 'dep') => (c ? c[which] ?? null : null);
const SAID_IN_PLACE = new Set<AlertKind>([AlertKind.TIGHT_CHANGE, AlertKind.MISSED_CONNECTION, AlertKind.PLATFORM_CHANGE, AlertKind.DELAY, AlertKind.LONG_WALK]);
const ROW_SAID = new Set<AlertKind>([AlertKind.CANCELLED, AlertKind.TIGHT_CHANGE, AlertKind.MISSED_CONNECTION, AlertKind.LONG_WALK]);
const walkOf = (j: Pick<ApiJourney, 'legs'>, a: JourneyAlert): Walk | null => {
  const l = a.leg != null ? j.legs[a.leg] : null;
  return l?.kind.case === 'walk' ? l.kind.value : null;
};
const sameWalk = (a: Walk, b: Walk) => a === b || (a.dep === b.dep && a.arr === b.arr && a.kind === b.kind && a.durationS === b.durationS);

export const walkAlerts = (j: ApiJourney, legs: readonly Walk[] | null | undefined) => (j.alerts || []).filter((a) => {
  const w = walkOf(j, a);
  return !SAID_IN_PLACE.has(a.kind) && !!w && !!legs?.some((l) => sameWalk(l, w));
});
export const topAlerts = (j: ApiJourney) => (j.alerts || [])
  .filter((a) => a.severity > AlertSeverity.INFO && !SAID_IN_PLACE.has(a.kind) && a.kind !== AlertKind.CANCELLED && !walkOf(j, a))
  .sort((a, b) => b.severity - a.severity);
export const isCancelled = (j: Pick<ApiJourney, 'legs'>) => j.legs.some((l: Leg) => l.kind.case === 'ride' && !!l.kind.value.cancelled);

export function changeSpares(conn: Pick<Journey, 'parts'>, extraMin = 0): ChangeSpare[] {
  const out: ChangeSpare[] = [];
  let prev: JourneyRide | null = null, walkS = 0;
  for (const p of conn.parts) {
    if (p.type === 'walk') {
      if (prev) walkS += p.durationS || 0;
      continue;
    }
    if (prev) {
      const a = liveS(prev.to, 'arr'), d = liveS(p.from, 'dep');
      if (a != null && d != null) {
        const s = d - a - walkS;
        out.push({ s, level: s < 0 ? 'missed' : s < 120 ? 'tight' : 'ok', short: extraMin > 0 && s < extraMin * 60 });
      }
    }
    prev = p;
    walkS = 0;
  }
  return out;
}

export function rowNotes(conn: Journey, extraMin = 0, shown?: readonly Pick<ChangeSpare, 's' | 'short'>[] | null) {
  const worst = (shown || changeSpares(conn, extraMin)).reduce<Pick<ChangeSpare, 's' | 'short'> | null>((a, b) => (!a || b.s < a.s ? b : a), null);
  const flag: 'tight' | 'missed' | null = !worst ? null : worst.s < 0 ? 'missed' : worst.s < 120 || worst.short ? 'tight' : null;
  const first = conn.legs.findIndex((l) => l.kind.case === 'ride');
  const alert = (conn.alerts || []).filter((a) => {
    const w = walkOf(conn, a);
    return a.severity > AlertSeverity.INFO && !ROW_SAID.has(a.kind) && !(w && w.kind !== WalkKind.TRANSFER) && !(a.kind === AlertKind.PLATFORM_CHANGE && a.leg === first);
  }).reduce<JourneyAlert | null>((a, b) => (!a || b.severity > a.severity ? b : a), null);
  return { cancelled: isCancelled(conn), flag, alert };
}

export const factsOf = (w: Walk): WalkFacts => ({
  stairsUp: w.stairsUp || 0, stairsDown: w.stairsDown || 0, escalators: w.escalators || 0, lifts: w.lifts || 0, stepFree: !!w.stepFree, approximate: !!w.approximate,
});
const unchecked = (parts: readonly (Covered | null | undefined)[]) =>
  parts.some((p) => !p || p.approx || p.noPath || p.approxTo != null || p.approxFrom != null || !!p.facts?.approximate);

export function walkFeatures(parts: readonly (Covered | null | undefined)[], stepFreeAsked: boolean) {
  const fs = parts.map((p) => p?.facts).filter((f): f is WalkFacts => !!f);
  const sum = (k: 'stairsUp' | 'stairsDown' | 'escalators' | 'lifts') => fs.reduce((n, f) => n + f[k], 0);
  const up = sum('stairsUp'), down = sum('stairsDown'), esc = sum('escalators'), lifts = sum('lifts');
  const text = [
    up ? `${up} ${up === 1 ? 'step' : 'steps'} up` : '', down ? `${down} ${down === 1 ? 'step' : 'steps'} down` : '',
    esc ? (esc === 1 ? 'escalator' : `${esc} escalators`) : '', lifts ? (lifts === 1 ? 'lift' : `${lifts} lifts`) : '',
  ].filter(Boolean);
  return { text, stepFree: fs.length > 0 && fs.length === parts.length && fs.every((f) => f.stepFree) && !unchecked(parts) && (esc + lifts > 0 || stepFreeAsked) };
}
export const stepFreeUnknown = (parts: readonly (Covered | null | undefined)[], stepFreeAsked: boolean) => stepFreeAsked && unchecked(parts);
export const STEP_FREE_UNKNOWN = 'Step-free access not checked: part of this walk is not mapped';
export const officialShort = (waitS: number | null, officialMinS: number | null | undefined) =>
  (waitS != null && officialMinS != null && officialMinS > 0 && waitS < officialMinS ? `Shorter than the official ${Math.ceil(officialMinS / 60)} min change time here` : '');
export const earlyText = (walkArr: number | null, rideDep: number | null) =>
  (walkArr != null && rideDep != null && (rideDep - walkArr) / 1000 >= 60 ? `to be there ${kDur(Math.floor((rideDep - walkArr) / 60000) * 60)} early` : '');

export const ACCESS: Partial<Record<QuayAccess, { text: string; ok: boolean }>> = {
  [QuayAccess.AUTONOMOUS]: { text: 'Step-free boarding', ok: true },
  [QuayAccess.ASSISTED]: { text: 'Boarding with staff help', ok: false },
  [QuayAccess.ASSISTED_ON_NOTICE]: { text: 'Boarding help must be booked ahead', ok: false },
  [QuayAccess.NOT_ACCESSIBLE]: { text: 'Not wheelchair accessible', ok: false },
};
export function headwayText(ride: Pick<JourneyRide, 'legs'>) {
  const h = ride.legs.map((l) => l.headwayS).find((s): s is number => s != null && s > 0);
  return h ? `Runs about every ${kDur(h)}; times are approximate` : '';
}
export const continuesAs = (ride: Pick<JourneyRide, 'legs'>, label: (l: RideLeg) => string) =>
  ride.legs.filter((l, n) => n > 0 && (label(l) !== label(ride.legs[n - 1]) || l.headsign !== ride.legs[n - 1].headsign));
