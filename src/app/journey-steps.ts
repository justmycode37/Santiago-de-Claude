// ---- The steps of a journey, and how its lines are named, coloured and timed ----
import { destMarker } from './search.ts';
import { kDur, kDurExact } from './journey-notes.ts';
import { platformKey } from './platforms.ts';
import { gpsPlace, journeyProgress, stepKm, stopKms } from './tracking.ts';
import { levelShort, platformOf, platformWord, splitPlatform } from './live-vehicles.ts';
import { cumKm, distKm, lengthKm, pointAtKm, splitAtKm } from '../geo.ts';
import { type RoutedWalk, type WalkEnd } from './routing.ts';
import { journey, searchState, type JourneyVia } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { KANTE, type KanteFloorChange, type KanteWalkDir } from '../engine.ts';
import { categoryMode as modeOf, lineColorOf, type LineColor } from '../line-colors.ts';
import { KanteJourney, type Journey, type JourneyPart, type JourneyPlatformAt, type JourneyRide, type JourneyWalk } from '../engine-journey.ts';
import { WalkKind, ll, type Quay, type StopCall } from '../kante-api.ts';
import type { RouteFeature, RouteFeatureProps } from './journey-map.ts';
import { nowMs } from '../now.ts';
import { swissDayLabel, swissHm } from '../swiss-time.ts';

// ---------------------------------------------------------------- lines

/** How a line runs, as far as its timetable category tells (modeOf()). */
export type LineMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
/** What tells a line apart: a ride's line, a departure of a board, or a live vehicle's line. `to` is where the ride
 *  goes (its headsign), for the operators that run several lines under one number (the S3 of Zürich and of Basel). */
export interface LineLike { category?: string | null; number?: string | null; operator?: string | null; to?: string | null }
/** One written direction of a walk as the sheet lists them (walkDirections() in sheet-content.ts): a router's,
 *  the floor change the platforms imply, and at the end "Arrive at …". */
export interface JourneyDirection {
  kind: KanteWalkDir['kind'] | 'arrive';
  connector?: string;
  text: string;
  /** A place's name after `text` ("Arrive at" a via or a destination), as written: never sent to the page's translation
   *  (sheet-content.ts nameSpan()). */
  name?: string;
  /** Its part of the walk's line (a single point for a floor change or the arrival); may be missing. */
  coords?: LngLat[] | null;
  /** A floor change: the floors it leads from and to. */
  from?: number;
  to?: number;
}
/** A floor change on a walk between platforms on different floors (levelChange()); `at`: where to show it. */
interface JourneyLevelChange { from: number; to: number; at: LngLat | null | undefined; text: string }
// ---------------------------------------------------------------- steps

/** The fields a kind of step does not have. */
type JourneyStepWithout<K extends string> = { [P in K]?: undefined };
/** What every step has. */
interface JourneyStepBase {
  /** The last ride before this step and the first one after it (none before the walk on from a via place, none after
   *  the walk to it: their other end is the place). */
  prevRide?: JourneyRideStep;
  nextRide?: JourneyRideStep;
  /** stepLine() (tracking.ts): the step's line in travel order, and the geoVersion it was made for. */
  _line?: LngLat[];
  _lv?: number;
  /** walkDirections() (sheet-content.ts): the directions, and the geoVersion they were written for. */
  _dirs?: JourneyDirection[];
  _dirsV?: number;
  /** GPS had you at the step's end: since when (ms; endAt(): no later than the first fix there), and the end it was
   *  (`ll`). A walk's: within 30 m of it and 90 m along the way (walk-reroute.ts there()); a ride's: at its end, as far
   *  as a vehicle's length once it is due (tracking.ts). Kept: wandering about a via, GPS jumping, do not undo it.
   *  `guess`: not from a fix there, only GPS having you on the step after it (tracking.ts gotAndSeen()): you went on,
   *  so it is behind you, but no arrival a stay counts from (viaNow() `sure`). A fix there later makes it one. */
  got?: { at: number; ll: LngLat; guess?: true };
  /** When GPS last had you short of the step's end (a fix on it, or before it), ms: not there before then (endAt()). */
  seen?: number;
}
/** What a walk and a change share: the way on foot. */
interface JourneyFootStep extends JourneyStepBase {
  /** When it starts and ends, ms (by the live forecasts; null where a ride has no time). */
  t0: number | null;
  t1: number | null;
  /** The lines drawn on the map: straight ones at first, then each replaced by its routed path. */
  lines: LngLat[][];
  /** The routed walks, one for each of `lines` (a place stays empty until its walk is routed). */
  walks?: RoutedWalk[];
  /** Where the walk changes floor, when its router says so (a station model, the engine). */
  floors?: KanteFloorChange[] | null;
  // The engine's walk (KanteJourney.setWalk() and requay()):
  /** Its time on foot, to the second. */
  walkS?: number;
  /** …only an estimate: routed again, it had no answer (its straight line, timed as the engine times one). */
  walkEst?: boolean;
  /** The engine has routed it: `lines`, `walks` and `floors` are its path, directions and floor changes (its ends
   *  perhaps only guessed: the walk's approxTo / approxFrom). */
  kanteWalk?: boolean;
  /** The engine's walk legs it was planned as (the journey's alerts point at them; a change's official change time). */
  engineWalks?: JourneyWalk[];
  // what its ends are, the revision of its route, the lines its last answer drew (a walk moved since has new ones), and for the walk to the destination the place it leads to
  ends?: [WalkEnd, WalkEnd][];
  walkRev?: number;
  _netFor?: LngLat[][];
  /** …and the ends and platforms it was routed for (walkSig()), and those alone (walkEnds()). */
  _netSig?: string;
  _netEnds?: string;
  /** Drawn by a station model (its way does not depend on the time there is: walkTimeKey()). */
  _modelDrawn?: boolean;
  /** …and what the last request was for (an answer may still be on its way). */
  _askFor?: LngLat[][];
  _askSig?: string;
  /** A row of the list timed by a station model's way (routing.ts rowSteps()): its times go to the sheet when it is opened. */
  _rowTimed?: boolean;
  toLL?: LngLat;
  /** Rerouted from where GPS put you (walk-reroute.ts): the part already walked, as it was drawn (the planned way up
   *  to where you left it, then a straight bit to where the new way begins), kept out of `lines` so that nothing
   *  routes it again; `lines` is then the way from there on. Drawn as walked; counted in the step's length. */
  walked?: WalkedPiece[];
  /** …and when you get to the walk's end, at the engine's pace for the way left (eta, ms; worked out again with each
   *  fix: s a metre of it), which the walk's end, the time to spare at a change and the arrival go by (once GPS has
   *  had you there: from then, `got`, endAt()). */
  reroute?: { eta: number; sPerM: number };
}
/** A piece of a walk already walked; guess: drawn dashed (a guessed stretch, or the bit off the planned way). */
export interface WalkedPiece { coords: LngLat[]; guess: boolean }
/** On foot to the first stop, or (final) from the last stop to the destination. A trip without a ride is one final walk. */
export interface JourneyWalkStep extends JourneyFootStep,
  JourneyStepWithout<'prev' | 'walkMin' | 'points' | 's' | 'path' | 'stops' | 'stopIdx' | 'depLL' | 'arrLL' | 'depAt' | 'arrAt' | 'destTitle' | 'time' | 'end'> {
  type: 'walk';
  /** To a via place (WalkKind.TO_VIA: from the ride before, or the start) or on from it (FROM_VIA: to the next ride, or
   *  the destination): the stay there is between them. */
  via?: 'to' | 'from';
  /** Minutes. */
  min: number;
  /** When the engine starts the walk, ms. */
  start: number | null;
  /** Where it leads: the first stop, or the destination. */
  toName: string;
  /** The last walk, to the destination. */
  final?: boolean;
  /** To the first stop: the ride that follows, and where it is boarded. */
  next?: JourneyRide;
  board?: LngLat | null;
  /** The last walk: the ride before (null: there is none), and where you got off. */
  from?: JourneyRide | null;
  alight?: LngLat | null;
}
/** Between two rides. */
export interface JourneyChangeStep extends JourneyFootStep,
  JourneyStepWithout<'min' | 'start' | 'toName' | 'final' | 'via' | 'from' | 'board' | 'alight' | 's' | 'path' | 'stops' | 'stopIdx' | 'depLL' | 'arrLL' | 'depAt' | 'arrAt' | 'destTitle' | 'time' | 'end'> {
  type: 'change';
  prev: JourneyRide;
  next: JourneyRide;
  /** Minutes on foot; 0: same platform, or the timetable has no walk. */
  walkMin: number;
  /** Where you get off and where you board. */
  points: [off: LngLat | null, on: LngLat | null];
}
export interface JourneyRideStep extends JourneyStepBase,
  JourneyStepWithout<'min' | 'start' | 'toName' | 'final' | 'via' | 'from' | 'board' | 'alight' | 'prev' | 'next' | 'walkMin' | 'points' | 'lines' | 'walks' | 'floors' | 'walkS' | 'kanteWalk' | 'engineWalks' | 'walked' | 'reroute' | 'destTitle' | 'time' | 'end'> {
  type: 'ride';
  /** When it leaves and arrives, ms (by the live forecasts; null where the stop has no time). */
  t0: number | null;
  t1: number | null;
  s: JourneyRide;
  /** The line on the map: through the stops at first (the same array as `stops`), then the track or road. */
  path: LngLat[];
  /** The stops that have a position, and each one's place in the ride's stops. */
  stops: LngLat[];
  stopIdx: number[];
  /** Where it is boarded and left: the position, and what is known of the platform. */
  depLL: LngLat | null;
  arrLL: LngLat | null;
  depAt: JourneyPlatformAt;
  arrAt: JourneyPlatformAt;
  /** stopKms() (tracking.ts): the km of each of `stops` along `path`, and the `path` they were measured on. */
  _kms?: number[];
  _kmFor?: LngLat[];
  /** Where the engine laid the ride onto the rails and roads: each stop's vertex in `path` (per `stopIdx` entry). */
  pathIdx?: number[];
}
/** The last step: being there. */
export interface JourneyArriveStep extends JourneyStepBase,
  JourneyStepWithout<'t0' | 't1' | 'min' | 'start' | 'toName' | 'final' | 'via' | 'board' | 'alight' | 'prev' | 'next' | 'walkMin' | 'points' | 'lines' | 'walks' | 'floors' | 'walkS' | 'kanteWalk' | 'engineWalks' | 'walked' | 'reroute' | 's' | 'path' | 'stops' | 'stopIdx' | 'depLL' | 'arrLL' | 'depAt' | 'arrAt'> {
  type: 'arrive';
  destTitle: string;
  /** When, ms: the timetable's arrival, then the live times'. */
  time: number | null | undefined;
  /** The last ride (null: there is none), and where it ends. */
  from: JourneyRide | null;
  end: LngLat | null;
}
// JourneyStep is a union of the four kinds of step, so `st.type === 'ride'` narrows it. A field only another kind
// has reads as undefined, so `st.lines || []` works on any step. A field every step has goes into JourneyStepBase,
// else into the kind it belongs to.
/** A step of the journey on show (buildSteps()): walk → ride → change → ride → … → walk → arrive. */
export type JourneyStep = JourneyWalkStep | JourneyChangeStep | JourneyRideStep | JourneyArriveStep;

// Long-distance trains have no colour of their own: all are the red of the departure boards. So are the faster
// regional ones, unless their network gives them one.
const LONG_DISTANCE = /^(IC|ICE|ICN|EC|IR|RJ|RJX|TGV|NJ|EN|PE|GEX|BEX|VAE|EXT)$/;
const FAST_REGIONAL = /^(RE|IRE|RB|TER)$/;
const lineColors = new Map<string, LineColor>();
/** The colour a line is known by (src/line-colors.ts): its own by operator and number, else the one of its kind. */
export function lineColor(j: LineLike): LineColor {
  const cat = (j.category || '').toUpperCase(), num = String(j.number || '');
  const key = `${j.operator || ''}|${cat}|${num}|${j.to || ''}`;
  let c = lineColors.get(key);
  if (!c) {
    const train = modeOf(cat) === 'train', numbered = /[A-Za-z0-9]/.test(num);
    const long = train && LONG_DISTANCE.test(cat);
    // the timetable's own name of the line is the number ("9"), or the category with it ("S7")
    c = lineColorOf(j.operator, long || !numbered ? [] : [cat + num, num], long || (train && (FAST_REGIONAL.test(cat) || !numbered)) ? 'sbb' : 'plain', j.to);
    lineColors.set(key, c);
  }
  return c;
}
// The badge's colours, the line's on each theme, and the outline of a badge that would vanish into the page
export function lineVars<E extends HTMLElement>(el: E, j: LineLike) {
  const c = lineColor(j);
  const set = (name: string, value: string) => { if (value) el.style.setProperty(name, value); else el.style.removeProperty(name); };
  set('--lc', c.bg);
  set('--lf', c.fg);
  set('--ll', c.line);
  set('--ldl', c.dline);
  set('--le', c.edge);
  set('--lde', c.dedge);
  return el;
}

const MODE_ICON = {
  // (its two lights tell it from the bus at a stop's dot's size, as the 3D view's train has them)
  train: '<path d="M7 3h10a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3zM4 10h16M8 17l-2 4M16 17l2 4M8.5 13.5h.01M15.5 13.5h.01"/>',
  tram:  '<path d="M7 6h10a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2zM9 2.5h6M12 2.5V6M5 12h14M8 18l-2 3M16 18l2 3"/>',
  bus:   '<path d="M6 3h12a2 2 0 0 1 2 2v12H4V5a2 2 0 0 1 2-2zM4 11h16M7 17v3M17 17v3"/>',
  boat:  '<path d="M3 15l2 5h14l2-5zM6 15V9h12v6M12 5v4"/>',
  cable: '<path d="M3 4l18 4M12 6v4M7 10h10v8H7zM7 14h10"/>',
  walk:  '<circle cx="13" cy="4.2" r="1.9"/><path d="M10.5 21l1.5-5.5 2.5 2.5v3M8.5 12.5l2.5-4.5 3 1 2 3.5M12 15.5l-1.2-6.5"/>',
  pin:   '<path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/>',
  change: '<path d="M4 8h14l-3.5-3.5M20 16H6l3.5 3.5"/>',
  arrow: '<path d="M5 12h14M13 6l6 6-6 6"/>',
  up: '<path d="M12 19V5M6 11l6-6 6 6"/>',
  chevron: '<path d="M9 6l6 6-6 6"/>',
  check: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
  left: '<path d="M9 14L4 9l5-5"/><path d="M4 9h10a6 6 0 0 1 6 6v5"/>',
  right: '<path d="M15 14l5-5-5-5"/><path d="M20 9H10a6 6 0 0 0-6 6v5"/>',
  straight: '<path d="M12 20V4M6 10l6-6 6 6"/>',
  stairs: '<path d="M4 20h5v-5h5v-5h5V5"/>',
};
export const icon = (name: keyof typeof MODE_ICON) => `<svg viewBox="0 0 24 24" aria-hidden="true">${MODE_ICON[name]}</svg>`;

export { categoryMode as modeOf } from '../line-colors.ts';
export function lineLabel(j: LineLike) {
  const c = (j.category || '').toUpperCase();
  // "000063" → "63"; a placeholder like "?" (replacement buses) is no number
  const n = /[A-Za-z0-9]/.test(j.number || '') ? String(j.number).replace(/^0+(?=\d)/, '') : '';
  if (!n) return c;
  if (/^(S|SN|R|RE|IR|IC|EC|ICE)$/.test(c)) return /^(S|SN)$/.test(c) ? c + n : `${c} ${n}`;
  if (c === 'B' || c === 'T' || c === 'BUS' || c === 'TRAM') return n;
  return `${c} ${n}`.trim();
}

// Times and days are Swiss (src/swiss-time.ts), whatever zone the phone is set to; "Today" is by the page's clock
export const fmtTime = (iso: string | number | null | undefined) => {
  const t = iso ? new Date(iso).getTime() : NaN;
  return Number.isFinite(t) ? swissHm(t) : '--:--';
};
export const dayLabel = (iso: string | number) => swissDayLabel(new Date(iso).getTime(), nowMs());
// (durations as the sheet writes them: journey-notes.ts)
export { kDur, kDurExact };
// ---- A stop of a ride: the engine's call there (StopCall: its boarding point, and its times: `arr` / `dep` expected,
//      `aimedArr` / `aimedDep` as timetabled, `live` where the expected ones come from a live feed) ----
export type StopTime = 'arr' | 'dep';
const AIMED = { arr: 'aimedArr', dep: 'aimedDep' } as const;
export const stopName = (c: StopCall) => c.quay?.stationName || '';
// A stop at the station, one the vehicle still stops at (a stop it skips today, by the live data, is not)
const atStation = (c: { quay?: { stationId?: string } | null; skipped?: boolean } | null | undefined, station: string) =>
  !!c && c.quay?.stationId === station && !c.skipped;
/** Whether a change is at the via station (station: its 'st:…' id): getting off, boarding, or a walk of it ending there. */
const changeAt = (st: JourneyChangeStep, station: string) =>
  atStation(st.prev.to, station) || atStation(st.next.from, station) || !!st.engineWalks?.some((w) => atStation(w.to, station));
/** The stay asked for at the via station (journey.via) when the change is there, s: not time to spare (spareOf()). */
export const viaStayAt = (st: JourneyChangeStep) => (journey.via?.kanteId && changeAt(st, journey.via.kanteId) ? journey.via.stayS : 0);
/** Where the journey goes through its via (journey.via). A place walked to and on from (the engine's walks of kinds
 *  TO_VIA and FROM_VIA: buildSteps()): the walk to it (`walk` 'to'), else the walk on from it ('from': a ride left you
 *  there). A station (`station`, its 'st:…' id): the change there (getting off, boarding, or a walk of it ending
 *  there), else the ride that has it among its stops, with the stop's place in that ride's `stops` (`k`): passed
 *  seated, boarded there (0: the first ride, walked to from the start) or left there (its last: the last ride, the
 *  destination walked to from there). null: it does neither (a stop the vehicle now skips is none). */
export function viaStep(steps: JourneyStep[], station?: string): { i: number; k?: number; walk?: 'to' | 'from' } | null {
  for (const walk of ['to', 'from'] as const) {
    const i = steps.findIndex((st) => st.via === walk);
    if (i >= 0) return { i, walk };
  }
  if (!station || !station.startsWith('st:')) return null;
  const at = (c: StopCall | undefined) => atStation(c, station);
  const i = steps.findIndex((st) => st.type === 'change' && changeAt(st, station));
  if (i >= 0) return { i };
  for (const [i, st] of steps.entries()) {
    const k = st.type === 'ride' ? st.s.stops.findIndex(at) : -1;
    if (k >= 0) return { i, k };
  }
  return null;
}
/** Where a journey's chain of badges marks the via (journey.via: viaStep()): before step `i`, or `after` it (the walk
 *  to a via place, a ride leaving you there), or `seated` on it (a ride passing it: next to its badge, with no arrow
 *  between, which would read as getting off: sheet-content.ts). */
export function viaMark(steps: JourneyStep[]) {
  const v = journey.via ? viaStep(steps, journey.via.kanteId) : null, st = v && steps[v.i];
  if (!v || !st) return null;
  const seated = st.type === 'ride' && v.k != null && v.k > 0 && v.k < st.s.stops.length - 1;
  return { i: v.i, seated, after: seated || v.walk === 'to' || (st.type === 'ride' && v.k !== 0) };
}
/** When you get to the via (viaStep()), ms, and the step you are in then: the walk to the place; the change there (its
 *  start, getting off there; else the end of its walk), the walk before the ride boarded there, the ride that leaves
 *  you there. A journey that starts there (planned again while you stay: no walk to it) is there the stay (stayS)
 *  before its ride or its walk on leaves, if not sooner. `end`: you get there at the end of that step (else from its
 *  start: there all through it). null: passed seated, or no time. */
export function viaArrival(steps: JourneyStep[], station: string | undefined, stayS = 0, p: Place | null = gpsPlace().p, now = nowMs(),
  kept = keptAt(station)): { i: number; t: number; end: boolean } | null {
  const v = viaStep(steps, station), st = v && steps[v.i];
  if (!v || !st) return null;
  // (when its stay counts from as kept with it: GPS had you there, on this journey or another, before a reload; a
  // confirmed arrival, never one the timetable has sooner)
  const done = (i: number, t: number | null | undefined, end = true) => (t != null ? { i, t: kept ?? t, end } : null);
  // (got there: then, also once the walk ends elsewhere since, a platform moved: you were at the via)
  const end = (x: JourneyStep) => x.got?.at ?? endAt(x, p, steps, now);
  if (v.walk === 'to') return done(v.i, end(st));
  if (v.walk) return v.i > 0 ? done(v.i - 1, end(steps[v.i - 1])) : st.t0 != null ? done(v.i, st.t0 - stayS * 1000, false) : null;
  if (st.type === 'change') {
    return station && viaOnGettingOff(st, station) ? done(v.i, (steps[v.i - 1] && end(steps[v.i - 1])) ?? st.t0, false) : done(v.i, end(st));
  }
  if (st.type !== 'ride') return null;
  if (v.k === st.s.stops.length - 1) return done(v.i, end(st));
  const before = steps[v.i - 1];
  if (v.k !== 0) return null;
  return before && before.type === 'walk' ? done(v.i - 1, end(before)) : v.i === 0 && st.t0 != null ? done(v.i, st.t0 - stayS * 1000, false) : null;
}
/** Where a fix that is not stale has you on the trip (tracking.ts gpsPlace()). */
type Place = { i: number; kmIn: number };
/** When the stay at the via `station` (journey.via's) counts from, as kept with it (journey.via.at); null: not kept. */
const keptAt = (station: string | undefined) => (journey.via && journey.via.kanteId === station ? journey.via.at ?? null : null);
/** Where a walk ends now (its last line's end: a walk moved to another platform ends there at once). */
export const footEnd = (st: JourneyStep): LngLat | undefined => st.lines?.[st.lines.length - 1]?.at(-1);
/** When GPS had you at a step's end (`got`): a walk's while it still ends where GPS had you (not a platform it has
 *  moved to since). null: it has not. */
export function gotAt(st: JourneyStep | undefined): number | null {
  const g = st?.got;
  if (!g) return null;
  if (st.type === 'ride') return g.at;
  const end = footEnd(st);
  return end && distKm(g.ll, end) < 0.001 ? g.at : null;
}
/** When you get to a step's end, or got there, ms: the one answer for a via's arrival and its stay (viaNow()), the
 *  card's time to spare, the live line's warning, the times after it. Its live time (t1; a rerouted walk's eta), no
 *  sooner than GPS last had you short of it (`seen`; now, while a fix that is not stale has you on it or before it:
 *  `p`, on these `steps`), and once GPS has had you there (gotAt()), then. A walk now ending elsewhere than where GPS
 *  had you (its platform moved): not before now. */
export function endAt(st: JourneyStep, p: Place | null = gpsPlace().p, steps: JourneyStep[] = journey.steps, now = nowMs()): number | null {
  const got = gotAt(st);
  if (got != null) return got;
  if (st.t1 == null) return null;
  const k = steps.indexOf(st), short = st.got || (p && k >= 0 && p.i <= k) ? now : st.seen;
  return short != null ? Math.max(st.t1, short) : st.t1;
}
/** Whether a change at the via station is there from getting off (the stay before its walk), else once its walk into
 *  the station ends (the stay after it). */
const viaOnGettingOff = (st: JourneyChangeStep, station: string) => st.prev.to?.quay?.stationId === station || !st.walkMin;
/** This far (km, as the crow flies) from where you got to the via, on the way on from it, you have left it. */
export const WELL_KM = 0.1, STATION_WELL_KM = 0.3;
/** Whether GPS `kmIn` along a ride has you on board it, moved off where it is boarded: 100 m on, and 30 m past its
 *  first stop. Short of that you may be waiting at the stop (GPS along a platform): tracking.ts missedRide() says so
 *  by the same, so a ride said missed is never one you have left the via on. */
export const movedOff = (st: JourneyRideStep, kmIn: number) => kmIn > Math.max(0.1, (stopKms(st)[0] || 0) + 0.03);
/** Whether `p` (where GPS has you on the trip) is on board past step `i`: on a ride after it that has moved off its
 *  first stop (movedOff()), or past a whole ride after it. */
function rodePast(steps: JourneyStep[], i: number, p: { i: number; kmIn: number } | null) {
  if (!p || p.i <= i) return false;
  if (steps.slice(i + 1, p.i).some((st) => st.type === 'ride')) return true;
  const st = steps[p.i];
  return st?.type === 'ride' && movedOff(st, p.kmIn);
}
/** The via (viaStep()) as you are on the trip: one answer for Replan, a journey from on board, the live line and the
 *  card. `p`: where a fix that is not stale has you on the trip, `here` that fix (null: no such fix; tracking.ts
 *  gpsPlace()).
 *  - at: when you got there, once you have: viaArrival(), by endAt() (its live time, no sooner than GPS last had you
 *    short of it, no later than GPS first had you there; while a fix has you short of it, not yet). null: not yet.
 *  - behind: done with it: got there and its stay over; or on the way on from it: on board a vehicle that has left
 *    it (movedOff()), past a ride after it; got there and past the walk on from it, or on it WELL_KM (a station's
 *    STATION_WELL_KM) from where GPS had you there. Wandering about it is not leaving it. A journey that does not go
 *    through it is not past it.
 *  - stayS: the least stay there still to come: from `at` (`sure`), less the time since, to the minute up (0 once
 *    over); not got there, or only by the timetable: all of it. The engine counts a stay from when the trip planned again gets there, so asked for the
 *    whole of it again, you would stay it twice.
 *  - ll: where you get there (the walk's end, the ride's), for "at it" (tracking.ts viaForReplan()).
 *  - sure: `at` from a sign of getting there (GPS had you there: `got`), or `kept`. Only then is the stay less than
 *    all of it to the trip (tracking.ts viaAsked(), viaAhead()): the timetable's guess shortens no stay.
 *  `kept`: when its stay counts from, kept from before (journey.via.at: a reload, another journey, a Replan): it
 *  stands, whatever this journey's times have. */
export function viaNow(steps: JourneyStep[], station: string | undefined, stayS: number, p: Place | null, now = nowMs(), here: LngLat | null = null,
  kept: number | null = null) {
  const v = viaStep(steps, station), a = v && viaArrival(steps, station, stayS, p, now, kept);
  // (the step that ends there: the walk or ride there, the ride got off there before its change)
  const by = !a ? null : a.end ? steps[a.i] : a.i > 0 ? steps[a.i - 1] : null;
  // (short of it, its time is now at the soonest: not yet there; GPS having had you there just now, there)
  const there = a && (a.t < now || (a.t === now && by?.got?.at === now)) ? a.t : null, at = kept ?? there;
  const sure = at != null && (at === kept || (!!by?.got && !by.got.guess && at === by.got.at));
  let behind = at != null && now >= at + stayS * 1000;
  if (v && !behind) {
    const st = steps[v.i];
    if (!v.walk && st.type === 'ride' && v.k != null && v.k > 0 && v.k < st.s.stops.length - 1) {
      // passed seated: its stop reached (within 30 m; or the last one before it with a position)
      const kms = stopKms(st), n = st.stopIdx.filter((x) => x <= v.k!).length - 1;
      behind = !!p && (p.i > v.i || (p.i === v.i && n >= 0 && !(kms[n] > p.kmIn + 0.03)));
    } else {
      // the step the way on from it starts with: the walk on from the place, the ride boarded right there or after
      // the change, the walk on from the ride's last stop
      const on = v.walk === 'to' ? v.i + 1 : v.walk || v.k === 0 ? v.i : v.i + 1, next = steps[on];
      const well = station?.startsWith('st:') ? STATION_WELL_KM : WELL_KM, got = by?.got?.ll ?? null;
      behind = rodePast(steps, on - 1, p)
        || (at != null && !!p && p.i >= on && !!next && next.type !== 'ride' && (p.i > on || (!!here && !!got && distKm(here, got) >= well)));
    }
  }
  const left = at == null || !sure ? stayS : Math.max(0, Math.ceil((stayS - (now - at) / 1000) / 60) * 60);
  const ll = by ? by.got?.ll ?? (by.type === 'ride' ? by.arrLL : footEnd(by)) ?? null : null;
  return { behind, at, stayS: left, ll, sure };
}
/** The via as a trip planned now asks for it: its stay left from when it counts from (journey.via.at: GPS had you
 *  there), to the minute up; asked for whole again, the engine would count all of it from when the trip gets there.
 *  (tracking.ts re-exports it.) */
export const viaAsked = (v: JourneyVia | null) => {
  const left = v && v.at != null ? Math.max(0, Math.ceil((v.at + v.stayS * 1000 - nowMs()) / 60000) * 60) : null;
  return left == null || left === v!.stayS ? v : { ...v!, stayS: left };
};
/** journey.via while it is still ahead (null once past it), with the stay left there (viaNow()): what the trip
 *  planned again on the way goes through. journey.via itself while its stay is as asked. `p`: where a fix that is
 *  not stale has you on the trip, `here` that fix (tracking.ts gpsPlace()). */
export function viaAhead(p: Place | null, now = nowMs(), here: LngLat | null = null) {
  const via = journey.via;
  if (!via) return null;
  const s = viaNow(journey.steps, via.kanteId, via.stayS, p, now, here, via.at);
  return s.behind ? null : !s.sure || s.stayS === via.stayS ? via : { ...via, stayS: s.stayS };
}
// The station's UIC number ("8507000"), as platforms.js and the 3D models know it; else the engine's own id
export const stopUic = (c: StopCall) => (KANTE && KANTE.uicOf(c.quay?.stationId)) || c.quay?.stationId || '';
// The timetable's time at a stop, ms (null where the ride has none: no arrival where it starts)
export const planMs = (c: StopCall | null | undefined, which: StopTime) => {
  const t = c ? c[AIMED[which]] ?? c[which] : null;
  return t != null ? t * 1000 : null;
};
// Live (real-time) time at a stop in ms: the engine's expected time
export function liveMs(c: StopCall | null | undefined, which: StopTime) {
  return c && c[which] != null ? c[which]! * 1000 : null;
}
// The engine has a forecast (or a measured time) for it, beside the timetable's: an extra journey's live time with no
// timetable time to be late against is not one
export const hasForecast = (c: StopCall | null | undefined, which: StopTime) => !!c && c[which] != null && c.live && c[AIMED[which]] != null;
// Minutes late (0 without live data)
export const lateMin = (c: StopCall | null | undefined, which: StopTime) =>
  (c && hasForecast(c, which) ? Math.round((c[which]! - (c[AIMED[which]] ?? c[which]!)) / 60) : 0);

export const isRide = (p: JourneyPart | null | undefined): p is JourneyRide => !!p && p.type === 'ride';
const sameStation = (q: Quay | null | undefined, c: StopCall | null | undefined) => !!(q && c && q.stationId === c.quay?.stationId);

// Every stop of a ride on its exact boarding point, as the engine names it; the line between them the way the engine
// laid the trip onto the rails and roads (from the boarding point onto the track, along it, off it to the last one)
function placeRide(s: JourneyRide) {
  const at = s.stops.map((_, k) => KanteJourney.at(s, k));
  const pts = at.map((a) => a.ll);
  const way = KanteJourney.ridePath(s);
  // path is stops (the same array) until a line is drawn in between them
  return { path: way ? [pts[0], ...way.path, pts[pts.length - 1]] : pts, stops: pts, pathIdx: way ? way.idx.map((i) => i + 1) : undefined,
    idx: pts.map((_, k) => k), // idx: each path stop's place in the ride's stops
    dep: pts[0], arr: pts[pts.length - 1], depAt: at[0], arrAt: at[at.length - 1] };
}

// What the end of a walk at a platform is, for the walking router: the platform, on its floor, by its number
const platformEndOf = (pa: JourneyPlatformAt | null | undefined): WalkEnd => ({ ...(pa && pa.edge
  ? { platform: true, level: pa.edge.level || 0, ref: platformKey(pa.edge.ref) || null } : { platform: true }), ...(pa && pa.quay ? { quay: pa.quay } : {}) });
// After a live platform change: the walks' ends follow the rides' new boarding points, one pair for each of a
// walk's lines. Where a walk is drawn in more lines than it has ends for (a station model's way and the streets
// before or after it), the lines meet where the model's paths begin: points taken as they are.
export function syncEnds(steps: JourneyStep[]) {
  steps.forEach((st) => {
    if (st.type !== 'walk' && st.type !== 'change') return;
    const old = st.ends || [], n = Math.max(1, (st.lines || []).length);
    // (rerouted from where you were: its lines start there, not at the platform you got off at)
    const from = st.walked ? {} : st.prevRide ? platformEndOf(st.prevRide.arrAt) : (old[0] || [])[0] || {};
    const to = st.nextRide ? platformEndOf(st.nextRide.depAt) : (old[old.length - 1] || [])[1] || {};
    const joint = (k: number, side: 0 | 1): WalkEnd => (old.length === n ? old[k][side] : { exact: true });
    st.ends = Array.from({ length: n }, (_, k): [WalkEnd, WalkEnd] => [k === 0 ? from : joint(k, 0), k === n - 1 ? to : joint(k, 1)]);
  });
}

// Turn the journey's parts into swipeable steps: walk → ride → change → ride → … → walk → arrive
export function buildSteps(conn: Journey, destTitle: string) {
  const steps: JourneyStep[] = [];
  type PendingWalk = { min: number; lines: LngLat[][]; ends: [WalkEnd, WalkEnd][]; start: number | null; leg: JourneyWalk | null; legs: JourneyWalk[]; via?: 'from' };
  const empty = (): PendingWalk => ({ min: 0, lines: [], ends: [], start: null, leg: null, legs: [] });
  let walk = empty();
  let lastRide = null as JourneyRide | null;
  // just walked to a via place (TO_VIA): what comes next starts there, as from a start (no change from the ride before)
  let atVia = false;
  const flushWalk = () => { const w = walk; walk = empty(); return w; };
  // the walk to a via place (its last leg TO_VIA): a step of its own, from the ride before (or the start) to the place
  const toVia = () => {
    const w = flushWalk(), t0 = w.start != null ? w.start : lastRide ? planMs(lastRide.to, 'arr')! : conn.t0, last = w.lines[w.lines.length - 1];
    const st: JourneyWalkStep = { type: 'walk', via: 'to', min: w.min, lines: w.lines, ends: w.ends, start: w.start,
      toName: journey.via?.title || w.leg?.to?.name || 'Via', from: lastRide, alight: lastRide ? at.get(lastRide)!.arr : null,
      t0, t1: t0 + w.min * 60000, toLL: last && last[last.length - 1] };
    engineWalk(st, w);
    steps.push(st);
    atVia = true;
  };
  // the engine's walk for a walk or change step: its time, and its path, directions and floor changes
  const engineWalk = (st: JourneyWalkStep | JourneyChangeStep, w: PendingWalk) => {
    if (!w.leg) return;
    st.engineWalks = w.legs;
    KanteJourney.setWalk(st, w.leg);
    if (st.type === 'walk' && st.t0 != null) st.t1 = st.t0 + w.leg.durationS * 1000;
  };
  // what each end of a walk is, for the walking router: your position, a platform (on its floor), a station, a place
  const platformEnd = platformEndOf;
  const at = new Map<JourneyRide, ReturnType<typeof placeRide>>(conn.parts.filter(isRide).map((s) => [s, placeRide(s)]));
  conn.parts.forEach((s, idx) => {
    if (s.type === 'walk') {
      // on from a via place: a walk of its own (the stay there before it)
      if (s.kind === WalkKind.FROM_VIA) { if (walk.legs.length) toVia(); walk.via = 'from'; }
      walk.min += Math.round(KanteJourney.walkSecs(s) / 60);
      if (walk.start == null) walk.start = s.dep * 1000;
      walk.leg = s; // the last one before the next ride (or the destination) is the step's
      walk.legs.push(s);
      // walks start/end on the platform you get off / on, not at the station's centre
      let a: LngLat = ll(s.from?.pos), b: LngLat = ll(s.to?.pos);
      // the first walk starts where you are (GPS), or at the place the trip starts from (a pin, a search result)
      // (a via place is a place, not a platform)
      let fromEnd: WalkEnd = idx === 0 ? (searchState.tripStart ? {} : { gps: true }) : s.kind === WalkKind.FROM_VIA ? {} : { platform: true };
      let toEnd: WalkEnd = idx === conn.parts.length - 1 || s.kind === WalkKind.TO_VIA ? {} : { platform: true };
      if (lastRide && sameStation(s.from?.quay, lastRide.to)) { a = at.get(lastRide)!.arr; fromEnd = platformEnd(at.get(lastRide)!.arrAt); }
      const nextRide = conn.parts.slice(idx + 1).find(isRide);
      if (nextRide && sameStation(s.to?.quay, nextRide.from)) { b = at.get(nextRide)!.dep; toEnd = platformEnd(at.get(nextRide)!.depAt); }
      walk.lines.push([a, b]);
      walk.ends.push([fromEnd, toEnd]);
      if (s.kind === WalkKind.TO_VIA) toVia();
      return;
    }
    const w = flushWalk();
    const here = at.get(s)!;
    if (!lastRide || atVia || w.via) {
      if (w.min > 0 || w.via) {
        const t0 = w.start != null ? w.start : conn.t0;
        const st: JourneyWalkStep = { type: 'walk', min: w.min, lines: w.lines, ends: w.ends, start: w.start, toName: stopName(s.from), next: s,
          board: here.dep, t0, t1: t0 + w.min * 60000, ...(w.via ? { via: w.via } : {}) };
        engineWalk(st, w);
        steps.push(st);
      }
    } else {
      const t0 = planMs(lastRide.to, 'arr')!;
      const pa = at.get(lastRide)!.arr, pd = here.dep;
      // changing platforms inside a station: show the way from one platform to the other
      // (also when the two are close on the map but on different floors: one may be right below the other)
      const fl = (x: JourneyPlatformAt | undefined) => (x && x.edge && x.edge.level) || 0;
      const lines = w.lines.length ? w.lines
        : distKm(pa, pd) > 0.015 || fl(at.get(lastRide)!.arrAt) !== fl(here.depAt) ? [[pa, pd]] : [];
      const ends: [WalkEnd, WalkEnd][] = w.lines.length ? w.ends : [[platformEnd(at.get(lastRide)!.arrAt), platformEnd(here.depAt)]];
      const st: JourneyChangeStep = { type: 'change', prev: lastRide, next: s, walkMin: w.min, lines, ends,
        points: [pa, pd], t0, t1: w.min > 0 ? t0 + w.min * 60000 : planMs(s.from, 'dep') };
      engineWalk(st, w);
      steps.push(st);
    }
    steps.push({ type: 'ride', s, path: here.path, stops: here.stops, stopIdx: here.idx, pathIdx: here.pathIdx, depLL: here.dep, arrLL: here.arr, depAt: here.depAt, arrAt: here.arrAt,
      t0: planMs(s.from, 'dep'), t1: planMs(s.to, 'arr') });
    lastRide = s;
    atVia = false;
  });
  const w = flushWalk();
  const end = lastRide ? at.get(lastRide)!.arr : null;
  // (a walk of a few seconds to the destination's door stays: its door is where to go in; so does one after the stay at
  // a via station left there: the stay is in it)
  if (w.min > 0 || !lastRide || (w.leg && w.leg.door) || w.via || !!w.legs[0]?.waitS) {
    const t0 = w.start != null ? w.start : lastRide ? planMs(lastRide.to, 'arr')! : conn.t0;
    const last = w.lines[w.lines.length - 1];
    // (on from a via place: timed by the engine, from the place, not from the ride's arrival)
    const st: JourneyWalkStep = { type: 'walk', min: w.min, lines: w.lines, ends: w.ends, start: w.start, toName: destTitle, final: true,
      from: w.via ? null : lastRide, alight: w.via ? null : end, t0, t1: t0 + w.min * 60000, toLL: last && last[last.length - 1], ...(w.via ? { via: w.via } : {}) };
    engineWalk(st, w);
    steps.push(st);
  }
  steps.push({ type: 'arrive', destTitle, time: conn.t1, from: lastRide, end });
  steps.forEach((st, i) => {
    st.prevRide = st.via === 'from' ? undefined : steps.slice(0, i).reverse().find((x) => x.type === 'ride');
    st.nextRide = st.via === 'to' ? undefined : steps.slice(i + 1).find((x) => x.type === 'ride');
  });
  applyLiveTimes(steps);
  return steps;
}

// Time every ride, change, walk to a via place and the last walk by the live forecasts (run again whenever they
// change). The last walk ends its seconds after the last ride's arrival, to the nearest minute (the seconds added
// first, then rounded). A walk rerouted from where you are ends when you get there from there (its eta). The walk on
// from a via place leaves no sooner than the stay there is over, counted from getting there by the live times: to the
// destination then, to a ride as the engine has it reach the stop unless that is too soon (viaSpareOf()).
// A walk's time on foot, s: the engine's (or as routed again) to the second, else its minutes
const footS = (st: JourneyWalkStep) => (st.walkS != null ? st.walkS : st.min * 60);
export function applyLiveTimes(steps: JourneyStep[]) {
  let end: number | null = null;
  // when the step before ends, to the ms (the walk on from a via place counts the stay from it)
  let there: number | null = null;
  // the walk to the destination leaves when you get there, from the via station after the stay there (JourneyWalk.waitS):
  // got off the ride before it as its stay has it (endAt(): a late ride GPS still has you on, later)
  let prev: JourneyStep | null = null;
  const off = (st: JourneyWalkStep, from: JourneyRide) => {
    const t = prev?.type === 'ride' && prev.s === from && there != null ? there : liveMs(from.to, 'arr');
    return t != null ? t + (st.engineWalks?.[0]?.waitS || 0) * 1000 : t;
  };
  steps.forEach((st) => {
    if (st.type === 'ride') {
      st.t0 = liveMs(st.s.from, 'dep');
      st.t1 = liveMs(st.s.to, 'arr');
      end = st.t1;
    } else if (st.type === 'change') {
      st.t0 = liveMs(st.prev.to, 'arr');
      st.t1 = st.reroute ? st.reroute.eta : st.walkMin > 0 ? st.t0! + st.walkMin * 60000 : liveMs(st.next.from, 'dep');
    } else if (st.type === 'walk' && st.reroute) {
      if ((st.final || st.via === 'to') && st.from) st.t0 = off(st, st.from);
      st.t1 = st.reroute.eta;
      if (st.final) end = st.t1;
    } else if (st.type === 'walk' && st.via === 'from' && there != null) {
      // (the stay from getting there, or as kept with the via: got there before this trip was planned; never before
      // the walk there ends, a later trip back through it)
      const walkMs = footS(st) * 1000, legs = st.engineWalks;
      const free = Math.max(there, (journey.via?.at ?? there) + (journey.via?.stayS || 0) * 1000);
      if (st.final) {
        st.t0 = free;
        st.t1 = Math.round((free + walkMs) / 60000) * 60000;
        end = st.t1;
      } else {
        // (at the stop when the engine has it there, the walk timed back from that: routing.ts timeWalk())
        st.t1 = Math.max(legs?.length ? legs[legs.length - 1].arr * 1000 : st.t1!, free + walkMs);
        st.t0 = st.t1 - walkMs;
      }
    } else if (st.type === 'walk' && (st.final || st.via === 'to')) {
      if (st.from) {
        st.t0 = off(st, st.from);
        // (to a via place to the ms: the stay there is counted from it)
        const t1 = st.t0! + footS(st) * 1000;
        st.t1 = st.final ? Math.round(t1 / 60000) * 60000 : t1;
      }
      if (st.final) end = st.t1;
    } else if (st.type === 'arrive' && end != null) st.time = end;
    // (a rerouted walk GPS has at its end: when it got there, not its eta, which goes on with each fix there)
    there = endAt(st) ?? null;
    prev = st;
  });
}

// When the journey leaves as it now stands: when its first walk starts (a walk routed again moves it), else the
// timetable's departure
export const journeyStart = () => startOf(journey.steps, journey.conn!);
// When the journey arrives as it now stands: the arrival step's time (the live times', and the last walk's as routed
// again), else the timetable's
export const journeyEnd = () => endOf(journey.steps, journey.conn!);
/** When a journey leaves, as these steps of it stand (the one on show: journey.steps; a row of the list: its own
 *  steps, routing.ts rowSteps(), so that the row and the sheet say the same). */
export function startOf(steps: readonly JourneyStep[], conn: Journey) {
  const first = steps[0];
  return first && first.type === 'walk' && first.t0 != null ? first.t0 : conn.t0;
}
/** When a journey arrives, as these steps of it stand. */
export function endOf(steps: readonly JourneyStep[], conn: Journey) {
  const a = steps[steps.length - 1];
  return a && a.type === 'arrive' && a.time != null ? a.time : conn.t1;
}
// Spare time on a change: from getting off to the next departure, less the walk
/** Seconds there are to walk a change in, after the extra change time asked for in Settings (null: no times). */
export function changeRoomS(st: JourneyChangeStep): number | null {
  const dep = liveMs(st.next.from, 'dep'), arr = liveMs(st.prev.to, 'arr');
  if (dep == null || arr == null) return null;
  const extra = (SETTINGS.prefs ? SETTINGS.prefs().extraChangeMin : 0) || 0;
  return Math.max(0, (dep - arr) / 1000 - viaStayAt(st) - extra * 60);
}
export function spareOf(st: JourneyChangeStep) {
  // (at the via station the stay asked for is not to spare: the engine's change walk starts on getting off, the stay
  // is in the wait; rerouted, what is left of it from now)
  const dep = liveMs(st.next.from, 'dep')!, stayS = viaStayAt(st);
  // (the stay from getting off, as the via has it: endAt(), the ride's live time no sooner than GPS had you on it)
  const arr = (stayS && st.prevRide ? endAt(st.prevRide) : null) ?? liveMs(st.prev.to, 'arr')!;
  // (got there before, by GPS, kept with the via: what is left of the stay then)
  const kept = stayS ? journey.via?.at ?? null : null, left = kept != null ? Math.max(0, (kept + stayS * 1000 - arr) / 1000) : stayS;
  const wait = (dep - arr) / 1000 - left;
  // rerouted from where you are: from when you get there (its eta) to the departure; the stay before the walk what is
  // left of it, the stay after it (a walk into the via station: viaArrival()) from getting there (endAt(): also not
  // rerouted, once that is not its live time)
  // (got into the station: its stay from then, also once its walk ends on another platform: the stay and the walk on
  // to it, whichever is over later)
  const after = !!stayS && !viaOnGettingOff(st, journey.via!.kanteId!), end = after ? endAt(st) : null;
  const there = end == null ? null : kept ?? Math.min(end, st.got?.at ?? Infinity);
  const s = !st.reroute && (!after || (end === st.t1 && there === end)) ? wait - (st.walkS != null ? st.walkS : (st.walkMin || 0) * 60) // walkS: the engine's walk, to the second
    : after ? (dep - Math.max(there! + stayS * 1000, end!)) / 1000
    : (dep - st.reroute!.eta - Math.max(0, arr + left * 1000 - nowMs())) / 1000;
  return spareFrom(s, !!st.walkEst);
}
/** The ride a via walk (steps[i]) leads on to: the walk on from the place to its ride, or the walk to the place when the
 *  ride leaves right there (boarded at the via station walked to: the engine has no walk on from it). */
export function viaOnward(steps: readonly JourneyStep[], i: number): JourneyRideStep | null {
  const st = steps[i], next = steps[i + 1];
  if (st?.type !== 'walk') return null;
  if (st.via === 'from') return st.nextRide ?? null;
  return st.via === 'to' && next?.type === 'ride' ? next : null;
}
/** The walk on from a via place to a ride, or to a via place whose ride leaves right there (steps[i], buildSteps()):
 *  the time to spare at the ride after the stay there (from getting there, by the live times) and the walk, as a
 *  change's (spareOf()); a late arrival there can leave none. null: no such walk, or no times. */
export function viaSpareOf(steps: readonly JourneyStep[], i: number) {
  const st = steps[i], r = viaOnward(steps, i), dep = r ? liveMs(r.s.from, 'dep') : null;
  if (st?.type !== 'walk' || dep == null) return null;
  const stayMs = (journey.via?.stayS || 0) * 1000;
  // (to the place: there when the walk ends, its eta rerouted, applyLiveTimes(); then the stay)
  // (from when the stay counts, kept with the via, no sooner than the walk there ends: a later trip back through it)
  const end = endAt(st), kept = journey.via?.at;
  const free = (t: number) => Math.max(t, (kept ?? t) + stayMs);
  if (st.via === 'to') return end == null ? null : spareFrom((dep - free(end)) / 1000, !!st.walkEst);
  const there = steps[i - 1] && endAt(steps[i - 1]);
  if (there == null) return null;
  // (rerouted from where you are: from there once what is left of the stay is over, as a change's)
  return spareFrom((dep - (st.reroute ? st.reroute.eta + Math.max(0, free(there) - nowMs()) : free(there) + footS(st) * 1000)) / 1000, !!st.walkEst);
}
// est: the walk's time an estimate (no router answered for the platform it now leads to): said so, in whole minutes
function spareFrom(s: number, est: boolean) {
  const level = s < 0 ? 'missed' : s < 120 ? 'tight' : 'ok';
  const extra = (SETTINGS.prefs ? SETTINGS.prefs().extraChangeMin : 0) || 0;
  const short = extra > 0 && s < extra * 60; // less than the extra change time asked for in Settings
  const text = !est ? `${kDurExact(s)} to spare` : s < 60 ? 'Less than a minute to spare' : `About ${kDur(Math.floor(s / 60) * 60)} to spare`;
  return { s, level, extra, short, est, easy: level === 'ok' && !short && !est, text };
}

export function stepCoords(st: JourneyStep) {
  const c: LngLat[] = [];
  (st.lines || []).forEach((l) => c.push(...l));
  if (st.path) c.push(...st.path);
  if (st.points) c.push(...st.points.filter(Boolean) as LngLat[]);
  if (st.board) c.push(st.board);
  if (st.alight) c.push(st.alight);
  if (st.type === 'arrive') {
    if (destMarker._map) c.push(destMarker.getLngLat().toArray());
    if (st.end) c.push(st.end);
  }
  return c;
}

// Split a line at a fraction of its length → [travelled, ahead]
export function splitLine(cs: LngLat[], frac: number): [done: LngLat[], ahead: LngLat[], at: LngLat] {
  const cum = cumKm(cs), total = cum[cum.length - 1], km = frac * total;
  if (cs.length < 2 || !(km <= total)) return [cs, [cs[cs.length - 1]], cs[cs.length - 1]];
  return splitAtKm(cs, cum, km);
}

// A point a set distance along a line (km), from its start or (negative) from its end
function pointAlong(cs: LngLat[], km: number): LngLat | undefined {
  if (!cs || cs.length < 2) return cs && cs[0];
  const cum = cumKm(cs), total = cum[cum.length - 1];
  return pointAtKm(cs, cum, km >= 0 ? Math.min(km, total / 2) : Math.max(total / 2, total + km));
}

// Floor change on a walk ("Go down to level −4"); platforms without a level are at street level
export function levelChange(st: JourneyStep): JourneyLevelChange | null {
  const lv = (x: number | null | undefined) => (x == null ? 0 : x);
  const depLevel = (r: JourneyRideStep | undefined) => r && r.depAt && r.depAt.edge && r.depAt.edge.level;
  const arrLevel = (r: JourneyRideStep | undefined) => r && r.arrAt && r.arrAt.edge && r.arrAt.edge.level;
  const walk = (st.lines || []).flat();
  let from = 0, to = 0, at: LngLat | null | undefined = null;
  if (st.type === 'walk' && !st.final && st.via !== 'to') { to = lv(depLevel(st.nextRide)); at = pointAlong(walk, -0.03); }
  // (rerouted from where you were, on the street: from there; on from a via place, no ride before it: from the street)
  else if (st.type === 'walk') { from = st.walked ? 0 : lv(arrLevel(st.prevRide)); at = pointAlong(walk, 0.03); }
  else if (st.type === 'change') {
    from = st.walked ? 0 : lv(arrLevel(st.prevRide)); to = lv(depLevel(st.nextRide));
    at = walk.length > 1 ? splitLine(walk, .5)[2] : st.points[1];
  } else return null;
  if (from === to) return null;
  return { from, to, at, text: `Go ${to < from ? 'down' : 'up'} to ${to === 0 ? 'street level' : 'level ' + levelShort(to)}` };
}

function signId(st: JourneyRideStep) {
  const j = st.s.line, raw = platformOf(st.s.from);
  const edge = st.depAt && st.depAt.edge;
  const label = splitPlatform(raw === '–' ? '' : raw).num || (edge && edge.ref) || '';
  return `sg|l|${label}|${label ? platformWord(j) : ''}`;
}

/** The routed points a..b of a walk's line of n points; before a and after b its guessed ends (approxTo / approxFrom). */
export function routedSpan(w: RoutedWalk, n: number): [a: number, b: number] {
  const a = w.approxTo != null && w.approxTo < n - 1 ? w.approxTo : 0;
  return [a, w.approxFrom != null && w.approxFrom >= a ? w.approxFrom : n - 1];
}
type RideParts = ReturnType<typeof import('../live-lines.ts').rideTunnelParts>;
export const journeyRailParts = new WeakMap<LngLat[], RideParts>();
export function stepFeatures(steps: JourneyStep[]) {
  const f: RouteFeature[] = [];
  const add = (geometry: RouteFeature['geometry'], properties: RouteFeatureProps) => f.push({ type: 'Feature', properties, geometry });
  const line = (cs: LngLat[] | undefined, kind: 'ride' | 'walk' | 'wcov' | 'depth', step: number, extra?: Partial<RouteFeatureProps>) => cs && cs.length > 1 && add({ type: 'LineString', coordinates: cs }, { kind, step, ...extra });
  const pt = (c: LngLat | null | undefined, props: RouteFeatureProps) => c && add({ type: 'Point', coordinates: c }, props);
  // where you are on the trip: everything before it is drawn faded ("done")
  const p = journeyProgress();
  const doneLine = (cs: LngLat[] | undefined, kind: 'ride' | 'walk' | 'wcov' | 'depth', step: number, from: number, extra?: Partial<RouteFeatureProps>) => { // from: km into its step where this line starts
    if (!cs || cs.length < 2) return;
    if (!p || step > p.i) return line(cs, kind, step, extra);
    const len = lengthKm(cs), k = (p.walkedKmIn != null ? p.walkedKmIn : p.kmIn) - from; // (along a guess, up to where it begins)
    if (step < p.i || k >= len) return line(cs, kind, step, { ...extra, done: true });
    if (k <= 0) return line(cs, kind, step, extra);
    const [a, b] = splitLine(cs, k / len);
    line(a, kind, step, { ...extra, done: true });
    line(b, kind, step, extra);
  };
  steps.forEach((st, i) => {
    let from = 0;
    // rerouted: the part already walked, as it was drawn (walk-reroute.ts)
    (st.walked || []).forEach((pc) => { line(pc.coords, 'walk', i, { done: true, ...(pc.guess ? { approx: true } : {}) }); from += lengthKm(pc.coords); });
    (st.lines || []).forEach((l, k) => {
      // a straight line until a router has found the way, and the long straight bits across open ground onto and off
      // the paths (approxTo / approxFrom): dashed
      const w = st.walks && st.walks[k];
      if (!w || w.approx) doneLine(l, 'walk', i, from, { approx: true });
      else {
        const [a, b] = routedSpan(w, l.length);
        if (a) doneLine(l.slice(0, a + 1), 'walk', i, from, { approx: true });
        let at = from + lengthKm(l.slice(0, a + 1));
        const covered = new Map<number, string>();
        for (const c of w.covered || []) {
          const x = c.from ?? l.indexOf(c.coords[0]), y = c.to ?? x + c.coords.length - 1;
          if (x >= 0) for (let j = x; j < y; j++) covered.set(j, c.kind);
        }
        let start = a, runAt = at, lastUnder = false, lastCovered = false;
        const isLift = (at: LngLat) => st.floors?.some(m => m.connector === 'lift' && m.at[0] === at[0] && m.at[1] === at[1]);
        const emit = (end: number) => {
          const part = l.slice(start, end + 1);
          if (isLift(part[0]) && part.every(q => q[0] === part[0][0] && q[1] === part[0][1])) return;
          doneLine(part, 'walk', i, runAt, lastUnder ? { under: true } : undefined);
          if (lastCovered) doneLine(part, 'wcov', i, runAt);
        };
        for (let j = a; j < b; j++) {
          const h = w.levels?.[j] ?? 0, next = w.levels?.[j + 1] ?? 0;
          const under = Math.min(h, next) < 0 || covered.get(j) === 'underpass';
          const roof = covered.has(j) && !under;
          if (j > a && (under !== lastUnder || roof !== lastCovered)) {
            emit(j);
            if (under !== lastUnder && !isLift(l[j])) pt(l[j], { kind: 'portal', step: i, img: 'portal', done: !!p && (i < p.i || (i === p.i && at <= p.kmIn)) });
            start = j; runAt = at;
          }
          lastUnder = under; lastCovered = roof;
          const len = distKm(l[j], l[j + 1]);
          if ((h || next) && len) {
            // Subdivide the shading alone: arrows and the dash pattern continue along the flight.
            const n = Math.min(32, Math.max(1, Math.ceil(Math.abs(next - h) * 4)));
            let prev = l[j];
            for (let k = 1; k <= n; k++) {
              const f = k / n, pos: LngLat = k === n ? l[j + 1] : [l[j][0] + (l[j + 1][0] - l[j][0]) * f, l[j][1] + (l[j + 1][1] - l[j][1]) * f];
              const level = h + (next - h) * ((k - .5) / n);
              const band = Math.min(8, Math.round(4 * Math.log2(1 + Math.abs(level))));
              if (band) doneLine([prev, pos], 'depth', i, at + len * (k - 1) / n, { band, under: level < 0 });
              prev = pos;
            }
          }
          at += len;
        }
        if (b > a) emit(b);
        if (b < l.length - 1) doneLine(l.slice(b), 'walk', i, at, { approx: true });
      }
      from += lengthKm(l);
      if (!w) return;
      if (w.door && st.final) pt(w.door.ll, { kind: 'door', step: i, done: !!p && i < p.i });
    });
    if (st.type === 'ride') {
      const c = lineColor(st.s.line), colors = { color: c.line, dcolor: c.dline };
      const tunnels = journeyRailParts.get(st.path);
      if (tunnels) {
        let km = 0;
        for (const part of tunnels) {
          doneLine(part.coords, 'ride', i, km, part.under ? { ...colors, under: true } : colors);
          if (part.portal) pt(part.coords[0], { kind: 'portal', step: i, img: 'portal', done: !!p && (i < p.i || (i === p.i && km <= p.kmIn)) });
          km += lengthKm(part.coords);
        }
      } else doneLine(st.path, 'ride', i, 0, colors);
      const kms = p && p.i === i ? stopKms(st) : null;
      const passed = (m: number) => !!p && (i < p.i || (!!kms && kms[m] <= p.kmIn));
      st.stops.slice(1, -1).forEach((q, m) => pt(q, { kind: 'stop', step: i, end: false, done: passed(m + 1), ...colors }));
      pt(st.arrLL, { kind: 'stop', step: i, end: true, done: !!p && i < p.i, ...colors });
      pt(st.depLL, { kind: 'sign', step: i, img: signId(st), sort: 10 });
    }
    // floor changes: every one on a walk through a modelled station (st.floors), else the one the platform levels imply
    const lvl = st.floors ? null : levelChange(st);
    if (lvl && lvl.at) pt(lvl.at, { kind: 'lvl', step: i, done: !!p && i < p.i, img: `lv|${lvl.to > lvl.from ? 'u' : 'd'}|${levelShort(lvl.to)}` });
    (st.floors || []).forEach((m) => pt(m.at, { kind: 'lvl', step: i, done: !!p && i < p.i, img: `lv|${m.to > m.from ? 'u' : 'd'}|${levelShort(m.to)}|${m.connector || ''}` }));
  });
  const first = steps[0];
  const start = first && first.type === 'walk' ? (first.walked && first.walked[0] ? first.walked[0].coords[0] : first.lines[0] && first.lines[0][0]) : null;
  if (start) pt(start, { kind: 'pin', step: 0, img: 'pin|from' });
  return f;
}
/** A walk's lines as they are drawn: each line's routed part solid, its guessed ends (or all of a line without a
 *  route) as guesses, in travel order. */
export function footPieces(st: JourneyStep): WalkedPiece[] {
  const out: WalkedPiece[] = [];
  (st.lines || []).forEach((l, k) => {
    const w = st.walks && st.walks[k];
    if (!w || w.approx) { out.push({ coords: l, guess: true }); return; }
    const [a, b] = routedSpan(w, l.length);
    ([[0, a, true], [a, b, false], [b, l.length - 1, true]] as const).forEach(([x, y, guess]) => { if (y > x) out.push({ coords: l.slice(x, y + 1), guess }); });
  });
  return out;
}
