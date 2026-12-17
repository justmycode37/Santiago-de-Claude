// What the journey list and the journey sheet say about a journey besides its times: the engine's alerts, cancelled
// rides, tight changes, what is on a walk (steps, escalators, lifts), boarding without steps, the official change
// time, frequency-based rides, a vehicle that goes on as another line, stops on request. Each fact is said once,
// where it matters, and nothing is said when there is nothing to say (docs/journeys.md, "What a journey says").
//
// No page here, only the engine's data in and plain English out (the translator, src/translate.ts, turns what is on
// the screen into the app's language), so tools/test_journey_notes.mts checks it offline.
import type { Journey, JourneyRide } from '../engine-journey.ts';
import {
  AlertKind, AlertSeverity, QuayAccess, WalkKind,
  type Journey as ApiJourney, type JourneyAlert, type Leg, type RideLeg, type StopCall, type Walk,
} from '../kante-api.ts';
import { namedIn } from '../names.ts';

// "< 1 min", "23 min", "1 h 05 min"; never "0 min" for a time that is not zero
export function kDur(s: number) {
  if (s > 0 && s < 60) return '< 1 min';
  const m = Math.max(0, Math.round(s / 60));
  if (m < 60) return `${m} min`;
  const hh = Math.floor(m / 60), r = m % 60;
  return r ? `${hh} h ${String(r).padStart(2, '0')} min` : `${hh} h`;
}
// where seconds decide: "45 s", "1 min 15 s", then whole minutes rounded down
export function kDurExact(s: number) {
  s = Math.max(0, Math.round(s));
  if (s < 60) return `${s} s`;
  if (s < 90) return s % 60 ? `1 min ${s % 60} s` : '1 min';
  return kDur(Math.floor(s / 60) * 60);
}
// (the expected time)
const liveS = (c: StopCall | undefined, which: 'arr' | 'dep') => (c ? c[which] ?? null : null);

// ---- Alerts ----
/** How serious an alert is, to sort by (AlertSeverity counts up: info, warning, severe). */
const rank = (s: AlertSeverity) => s;
// What the timeline already says at its step, by the live times: a tight or missed change (its time to spare), a
// changed platform (where to stand), a delay (the times), a walk beyond the maximum walk (the walk)
const SAID_IN_PLACE = new Set<AlertKind>([AlertKind.TIGHT_CHANGE, AlertKind.MISSED_CONNECTION, AlertKind.PLATFORM_CHANGE, AlertKind.DELAY, AlertKind.LONG_WALK]);
/** The walk leg the alert is about, if it is about one. */
const walkOf = (j: Pick<ApiJourney, 'legs'>, a: JourneyAlert): Walk | null => {
  const l = a.leg != null ? j.legs[a.leg] : null;
  return l && l.kind.case === 'walk' ? l.kind.value : null;
};
/** An alert's words with the journey's places in them marked as names (src/names.ts: not for the translator). The
 *  engine writes the sentence ("Walking time for the change at Bern, Bahnhof is estimated"); the names are its legs'
 *  stops, ends and destinations. */
export function alertText(j: Pick<ApiJourney, 'legs'>, a: Pick<JourneyAlert, 'text'>): string {
  return namedIn(a.text, j.legs.flatMap((l) => (l.kind.case === 'ride'
    ? [l.kind.value.from?.quay?.stationName, l.kind.value.to?.quay?.stationName, l.kind.value.headsign]
    : l.kind.case === 'walk' ? [l.kind.value.from?.name, l.kind.value.to?.name] : [])));
}
/** The engine's alerts about a walk of the journey that the sheet says at that walk (`legs`: the walk's legs). */
export function walkAlerts(j: ApiJourney, legs: readonly Walk[] | null | undefined) {
  return (j.alerts || []).filter((a) => { const w = walkOf(j, a); return !SAID_IN_PLACE.has(a.kind) && !!w && !!legs && legs.some((l) => sameWalk(l, w)); });
}
/** Whether `a` is walk `b` of the journey (the app keeps its walks as copies: JourneyWalk). */
const sameWalk = (a: Walk, b: Walk) => a === b || (a.dep === b.dep && a.arr === b.arr && a.kind === b.kind && a.durationS === b.durationS);
/** The engine's alerts the sheet shows at the top of the journey: a warning or worse that no step says by itself
 *  (whatever the engine has to say that is not about one walk; a cancelled ride is said at the ride). */
export function topAlerts(j: ApiJourney) {
  return (j.alerts || []).filter((a) => a.severity > AlertSeverity.INFO && !SAID_IN_PLACE.has(a.kind) && a.kind !== AlertKind.CANCELLED && !walkOf(j, a))
    .sort((a, b) => rank(b.severity) - rank(a.severity));
}
/** A ride of the journey is cancelled (as planned). */
export const isCancelled = (j: Pick<ApiJourney, 'legs'>) => j.legs.some((l: Leg) => l.kind.case === 'ride' && !!l.kind.value.cancelled);

// ---- A row of the journey list ----
/** A change between two rides: the seconds to spare after the walk, and how it looks (as the sheet's spareOf()). */
export interface ChangeSpare { s: number; level: 'ok' | 'tight' | 'missed'; short: boolean }
/** Every change of the journey: the time between getting off and the next departure (live), less the walk. extraMin:
 *  the extra change time of Settings (a change with less to spare than that is short). */
export function changeSpares(conn: Pick<Journey, 'parts'>, extraMin = 0): ChangeSpare[] {
  const out: ChangeSpare[] = [];
  let prev: JourneyRide | null = null, walkS = 0;
  conn.parts.forEach((p) => {
    if (p.type === 'walk') { if (prev) walkS += p.durationS || 0; return; }
    if (prev) {
      const a = liveS(prev.to, 'arr'), d = liveS(p.from, 'dep');
      if (a != null && d != null) {
        const s = d - a - walkS;
        out.push({ s, level: s < 0 ? 'missed' : s < 120 ? 'tight' : 'ok', short: extraMin > 0 && s < extraMin * 60 });
      }
    }
    prev = p;
    walkS = 0;
  });
  return out;
}
/** What a row of the list says about a journey besides its times: `cancelled` (a ride of it is), `flag` (its
 *  tightest change: tight or missed; null when every change is easy) and `alert` (the most serious of the engine's
 *  alerts the row does not show otherwise: not the cancelled ride, the tight change or the long walk, and not one
 *  about the walk from where you start or to the destination, which the sheet says at the walk: one about the
 *  destination's door would be on every row; not the first ride's changed platform, which the row's platform shows).
 *  `shown`: the changes as the sheet times them, for the journey it shows (its walks redrawn, a station model's own
 *  time), so that the row and the sheet say the same; else the engine's walks time them. */
export function rowNotes(conn: Journey, extraMin = 0, shown?: readonly Pick<ChangeSpare, 's' | 'short'>[] | null) {
  const spares = shown || changeSpares(conn, extraMin);
  const worst = spares.reduce<Pick<ChangeSpare, 's' | 'short'> | null>((a, b) => (!a || b.s < a.s ? b : a), null);
  const flag = !worst ? null : worst.s < 0 ? 'missed' : worst.s < 120 || worst.short ? 'tight' : null;
  const said = new Set<AlertKind>([AlertKind.CANCELLED, AlertKind.TIGHT_CHANGE, AlertKind.MISSED_CONNECTION, AlertKind.LONG_WALK]);
  // (a changed platform for the first ride: the row's platform, already marked as changed)
  const first = conn.legs.findIndex((l) => l.kind.case === 'ride');
  const alert = (conn.alerts || []).filter((a) => { const w = walkOf(conn, a); return a.severity > AlertSeverity.INFO && !said.has(a.kind) && !(w && w.kind !== WalkKind.TRANSFER)
    && !(a.kind === AlertKind.PLATFORM_CHANGE && a.leg === first); })
    .reduce<JourneyAlert | null>((a, b) => (!a || rank(b.severity) > rank(a.severity) ? b : a), null);
  return { cancelled: isCancelled(conn), flag: flag as 'tight' | 'missed' | null, alert };
}

// ---- Walks ----
/** What a walk has in it, as the engine counts it (Walk), on a routed walk (KanteJourney.walkParts()). */
export interface WalkFacts { stairsUp: number; stairsDown: number; escalators: number; lifts: number; stepFree: boolean; approximate: boolean }
export const factsOf = (w: Walk): WalkFacts => ({ stairsUp: w.stairsUp || 0, stairsDown: w.stairsDown || 0, escalators: w.escalators || 0,
  lifts: w.lifts || 0, stepFree: !!w.stepFree, approximate: !!w.approximate });
const plural = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;
/** The walk's parts as the engine routed them (`facts` of each; a station model's or a straight line's have none) →
 *  what the walk card says: "30 steps up", "2 escalators", "lift", and `stepFree` when it is said (the walk has no
 *  steps and either has an escalator or lift, or the traveller asked for step-free ways; not when part of it is not
 *  the engine's). */
export function walkFeatures(parts: readonly (Covered | null | undefined)[], stepFreeAsked: boolean) {
  const fs = parts.map((p) => p && p.facts).filter((f): f is WalkFacts => !!f);
  const sum = (k: 'stairsUp' | 'stairsDown' | 'escalators' | 'lifts') => fs.reduce((n, f) => n + f[k], 0);
  const up = sum('stairsUp'), down = sum('stairsDown'), esc = sum('escalators'), lifts = sum('lifts');
  const text = [up ? `${plural(up, 'step', 'steps')} up` : '', down ? `${plural(down, 'step', 'steps')} down` : '',
    esc ? (esc === 1 ? 'escalator' : `${esc} escalators`) : '', lifts ? (lifts === 1 ? 'lift' : `${lifts} lifts`) : ''].filter(Boolean);
  const all = fs.length > 0 && fs.length === parts.length;
  const stepFree = all && fs.every((f) => f.stepFree) && !unchecked(parts) && (esc + lifts > 0 || stepFreeAsked);
  return { text, stepFree };
}
/** A walk whose step-free access could not be checked (asked for step-free ways; some of it is a straight line, or a
 *  guess where no way is mapped). */
type Covered = { approx?: boolean; noPath?: boolean; approxTo?: number | null; approxFrom?: number | null; facts?: WalkFacts };
const unchecked = (parts: readonly (Covered | null | undefined)[]) =>
  parts.some((p) => !p || p.approx || p.noPath || p.approxTo != null || p.approxFrom != null || (p.facts && p.facts.approximate));
export const stepFreeUnknown = (parts: readonly (Covered | null | undefined)[], stepFreeAsked: boolean) => stepFreeAsked && unchecked(parts);
export const STEP_FREE_UNKNOWN = 'Step-free access not checked: part of this walk is not mapped';
/** A change with less time than the timetable's official change time there (seconds between getting off and the
 *  next departure) → "Shorter than the official 6 min change time here"; '' otherwise. */
export function officialShort(waitS: number | null, officialMinS: number | null | undefined) {
  if (waitS == null || officialMinS == null || !(officialMinS > 0) || waitS >= officialMinS) return '';
  return `Shorter than the official ${Math.ceil(officialMinS / 60)} min change time here`;
}
/** The walk to the first stop: when to leave (hh:mm) and how early that gets you there (ms: when the walk arrives,
 *  when the ride leaves, live) → "to be there 3 min early" when it is a minute or more; '' otherwise. */
export function earlyText(walkArr: number | null, rideDep: number | null) {
  if (walkArr == null || rideDep == null) return '';
  const s = (rideDep - walkArr) / 1000;
  return s >= 60 ? `to be there ${kDur(Math.floor(s / 60) * 60)} early` : '';
}

// ---- Rides ----
/** Boarding without steps at a stop, as the stop register has it, for a traveller who asked for step-free ways. */
export const ACCESS: Partial<Record<QuayAccess, { text: string; ok: boolean }>> = {
  [QuayAccess.AUTONOMOUS]: { text: 'Step-free boarding', ok: true },
  [QuayAccess.ASSISTED]: { text: 'Boarding with staff help', ok: false },
  [QuayAccess.ASSISTED_ON_NOTICE]: { text: 'Boarding help must be booked ahead', ok: false },
  [QuayAccess.NOT_ACCESSIBLE]: { text: 'Not wheelchair accessible', ok: false },
};
/** A ride that runs every so often rather than to a timetable → "Runs about every 15 min; times are approximate". */
export function headwayText(ride: Pick<JourneyRide, 'legs'>) {
  const h = ride.legs.map((l) => l.headwayS).find((s): s is number => s != null && s > 0);
  return h ? `Runs about every ${kDur(h)}; times are approximate` : '';
}
/** Where the vehicle goes on as another line or to another place while you stay on board: each such leg (its line
 *  and headsign). `label` gives a leg's line as the badges show it. */
export const continuesAs = (ride: Pick<JourneyRide, 'legs'>, label: (l: RideLeg) => string) =>
  ride.legs.filter((l, n) => n > 0 && (label(l) !== label(ride.legs[n - 1]) || l.headsign !== ride.legs[n - 1].headsign));
