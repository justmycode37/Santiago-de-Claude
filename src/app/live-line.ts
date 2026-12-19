// ---- The live line in the sheet's header: "120 m to Platform 7 · S1 in 4 min", "On 10 · 3 stops to Bern" ----
import { rideStopLabel } from '../ride-overview.ts';
import { busExit, continuingStraight, type HillCue } from '../walk-start.ts';
import { distM } from '../geo.ts';
import { PLATFORMS } from './platforms.ts';
import { walkingGrade } from './walk-slope.ts';
import { gpsOn, recentFixList, takenFix, userLngLat } from './location.ts';
import { setRoute } from './journey-map.ts';
import { endAt, fmtTime, hasForecast, lateMin, liveMs, spareOf, stopName, stopUic, type JourneyStep, viaAhead, viaArrival, viaOnward, viaSpareOf, viaStayAt, type JourneyRideStep } from './journey-steps.ts';
import { askViaDone, gpsPlace, journeyProgress, rideGone, stopKms, tripLayout, viaDone } from './tracking.ts';
import { rideTrip } from './live-engine.ts';
import { fmtDist } from '../util.ts';
import { h, kBadge, kDelay, quayOf } from './sheet.ts';
import { renderHead } from './sheet-content.ts';
import { startJourney, updateProgress } from './pill.ts';
import { journey, searchState, tracking } from './state.ts';
import { dropVia, setField } from './trip-ends.ts';
import { startMarker } from './search.ts';
import { KANTE_LIVE, type KanteRunOrWait } from '../live.ts';
import { SETTINGS } from '../settings.ts';
import type { JourneyRide } from '../engine-journey.ts';

// ---------------------------------------------------------------- the live line in the sheet's header

/** One piece of the live line: text, or an element (a line badge, a delay, a platform change); null is skipped. */
type LiveLinePart = string | HTMLElement | null;
/** liveParts(): the live line. */
interface LiveLine {
  /** off: something is wrong (off the route, a ride missed or cancelled); gps: from your position; est: from the live timetable. */
  kind: 'off' | 'gps' | 'est';
  parts: LiveLinePart[];
  /** Offer "Replan". */
  replan?: boolean;
  /** The second half: what is left of the trip, or whether to hurry. */
  rest?: string;
  restLevel?: KanteRunOrWait['level'] | null;
  /** Your stop is the next one, or here: the line stands out. */
  alight?: boolean;
  /** With alight: which ride of the journey that is (its step, line and stop), for the buzz (alight-buzz.ts). */
  alightKey?: string;
}

function boardingSign(r: JourneyRideStep) {
  const q = quayOf(r, 'dep');
  return q?.label ? [q.word, q.label, q.sectors].filter(Boolean).join(' ') : null;
}
function boardIn(r: JourneyRideStep, before: string, after: string): LiveLinePart[] {
  const sign = boardingSign(r);
  return sign ? [before + sign + after] : [before, place(stopName(r.s.from)), after];
}
// r: the ride, when it has only "left" once that was measured (rideGone()): before, it was due, and may just be late
const leaves = (t: number, now: number, r?: JourneyRide) => {
  const m = Math.round((t - now) / 60000);
  if (m < 0 && r && rideGone(r) !== 'measured') return `due ${fmtTime(t)} · no departure reported yet`;
  return m > 0 ? `in ${m} min` : m === 0 ? 'leaving now' : `left ${-m} min ago`;
};
const lateTag = (m: number) => (m >= 2 ? kDelay(m) : '');
// "Platform 7 → 5" when a ride leaves from another platform than planned
function platChange(r: JourneyRideStep | null | undefined) {
  const q = r && quayOf(r, 'dep');
  return q && q.planned ? h('b', 'plat-move', ` · ${q.word} ${q.planned} → ${q.label}`) : null;
}
// A change ahead that live times make impossible: the next ride leaves before you can walk there (by the seconds the
// change's card counts: spareOf()). Ahead while the next ride has not left, or while the ride before has not arrived
// (the next one has already gone: missed all the same), or at the via station, while its stay is not over (from
// getting there: viaArrival(), after the change's walk into another station). The walk on from a via place to a ride
// counts as one: the stay there and the walk over after it leaves (viaSpareOf(); as planned there is always room, so
// the live times did it).
function brokenChange(now: number, from: number): { next: JourneyRide } | undefined {
  for (const [i, st] of journey.steps.entries()) {
    if (i < from) continue;
    if (st.type === 'change') {
      const arr = liveMs(st.prev.to, 'arr'), dep = liveMs(st.next.from, 'dep');
      const live = hasForecast(st.prev.to, 'arr') || hasForecast(st.next.from, 'dep');
      const stayS = viaStayAt(st), a = stayS ? viaArrival(journey.steps, journey.via!.kanteId, stayS) : null;
      const stayEnd = (a && a.i === i ? a.t : arr ?? 0) + stayS * 1000;
      if (live && arr != null && dep != null && (now < dep || now < arr || now < stayEnd) && spareOf(st).s < 0) return st;
    } else if (st.type === 'walk' && viaSpareOf(journey.steps, i)?.level === 'missed') {
      // (while its ride has not left, or until the stay at the place is over: from getting there, the walk to it's end,
      // else the step before the walk on's; then, there, missed-ride detection takes over: tracking.ts missedRide())
      const r = viaOnward(journey.steps, i)!, there = st.via === 'to' ? endAt(st) : journey.steps[i - 1] && endAt(journey.steps[i - 1]);
      if (now < (r.t0 ?? 0) || now < (there ?? 0) + (journey.via?.stayS || 0) * 1000) return { next: r.s };
    }
  }
  return undefined;
}
// Walking to a ride with GPS: is there time to spare, at your walking speed (Settings), for the metres left? (On a
// walk rerouted from where you were, at the engine's pace for its way: its stairs, lifts and hills.) `stayS`: the
// via's stay still to come before it, time that is not to spare.
function hurry(left: number, r: JourneyRideStep, now: number, sPerM?: number, stayS = 0) {
  const leftS = (r.t0! - now) / 1000 - stayS;
  if (!(leftS > -30) || leftS > 20 * 60) return null;
  const kmh = (SETTINGS.prefs && SETTINGS.prefs().walkKmh) || 4.7;
  return KANTE_LIVE.runOrWait(leftS, sPerM != null ? left * sPerM : left / (kmh / 3.6));
}
function place(name: string) {
  const span = h('span', 'stop-name', name);
  span.translate = false;
  return span;
}
function guide(title: string | LiveLinePart[], ...detail: LiveLinePart[]) {
  return [h('span', 'guide-title', title), h('span', 'guide-detail', detail)];
}
function busCue(ride: JourneyRideStep, walk: JourneyStep | undefined, aboard: boolean) {
  if (!walk || (walk.type !== 'walk' && walk.type !== 'change') || walk.reroute || !walk.walks?.[0]) return null;
  const s = ride.s, i = s.legs.length - 1, trip = rideTrip(s, i, true);
  if (!trip || trip.tripId !== s.legs[i].tripId || trip.serviceDate !== s.legs[i].serviceDate) return null;
  const edges = PLATFORMS.get(stopUic(s.to))?.edges;
  const end = edges && busExit(trip, s.to, edges, walk.walks[0]);
  return end ? h('span', 'guide-exit', aboard ? `When you get off, head toward the ${end} of the bus` : `Head toward the ${end} of the bus`) : null;
}

function boarding(r: JourneyRideStep, now: number, distance?: number, cue?: HTMLElement | null, grade?: HillCue | null) {
  const waiting = distance == null || distance < 30;
  const sign = boardingSign(r);
  const far = distance != null && distance > 400;
  const to = far || !sign ? place(stopName(r.s.from)) : sign;
  const hill = !waiting && grade;
  return guide(hill || [waiting ? null : 'Walk to ', to],
    waiting ? null : fmtDist(distance), hill ? to : null, far ? sign : null, kBadge(r.s.line, 'lg'), place(r.s.headsign),
    leaves(r.t0!, now, r.s), lateTag(lateMin(r.s.from, 'dep')), platChange(r), waiting ? null : cue ?? null);
}
function onRide(st: JourneyRideStep, n: number, kind: 'gps' | 'est', following: boolean): LiveLine {
  const j = st.s.line, dest = stopName(st.s.to), at = fmtTime(liveMs(st.s.to, 'arr'));
  const alightKey = `${journey.steps.indexOf(st)}|${j.name}|${dest}`;
  const end = n <= 1;
  const late = lateTag(lateMin(st.s.to, 'arr'));
  const label = (name: string) => rideStopLabel(stopName(st.s.from), dest, name);
  const to = following ? place(label(dest)) : h('b', 'stop-name', dest);
  const next = n > 1 ? st.s.stops[st.s.stops.length - n] : null;
  const change = journey.steps[journey.steps.indexOf(st) + 1];
  const transfer = change?.type === 'change' && change.nextRide && end ? change.nextRide : null;
  const parts = following
    ? guide(['Get off at ', to], kBadge(j, 'lg'), n === 1 ? 'Next stop' : n > 1 ? `${n} stops` : null, at ? h('span', 'guide-arrival', at) : null, late,
      kind === 'est' ? 'Timetable' : null,
      end ? busCue(st, change, true) : null,
      next ? h('span', 'guide-next', 'Next stop', place(label(stopName(next)))) : null,
      transfer ? h('span', 'guide-next', 'Change to ', kBadge(transfer.s.line), boardingSign(transfer) || place(stopName(transfer.s.from)), fmtTime(transfer.t0)) : null)
    : end ? [kBadge(j), n === 1 ? ' Next stop: ' : ' Get off at ', to, n === 1 ? ' · get off' : null]
    : [kBadge(j), ' Get off at ', to, ` · ${n} stops · ${at}`, late];
  return { kind, alight: end, alightKey, parts };
}

export function waitingToBoard(st: JourneyRideStep, kmIn: number, now: number) {
  return kmIn < .05 && (now < st.t0! || rideGone(st.s) !== 'measured');
}

export function liveParts(now: number, following = false): LiveLine | null {
  const t = tracking.track && gpsOn() ? tracking.track : null;
  if (t && t.off) return { kind: 'off', parts: [`Off the route · ${fmtDist(t.d)} away`], replan: true };
  if (t && t.missed) {
    const r = t.missed;
    // (left: measured; else it has not come for long after it was due)
    const gone = rideGone(r.s) === 'measured';
    return { kind: 'off', parts: ['Missed ', kBadge(r.s.line), gone ? `? It left at ${fmtTime(r.t0)}` : `? It was due at ${fmtTime(r.t0)}`], replan: true };
  }
  const cancelled = journey.steps.find((st) => st.type === 'ride' && st.s.legs.some((_, n) => rideTrip(st.s, n, true)?.cancelled)
    && (!t || journey.steps.indexOf(st) >= t.i) && now < st.t1!) as JourneyRideStep | undefined;
  if (cancelled) return { kind: 'off', parts: [kBadge(cancelled.s.line), ' is cancelled'], replan: true };
  // GPS on a walk or change to a ride: run or wait decides it, not the timetable's walking time (a walk to a via place
  // leads to no ride of its own: the ride on from there is still checked, brokenChange())
  const walking = t && !t.arrived && journey.steps[t.i].type !== 'ride' && !journey.steps[t.i].final && !!journey.steps[t.i].nextRide;
  // …with the via's stay still to come before that ride (walking to the via, or there: viaArrival() at or before this
  // step; what is left of it as shown, viaAhead()): time you cannot walk, so the change it makes is still checked by
  // the live times, and the run or wait counts it
  const via = walking && journey.via ? viaArrival(journey.steps, journey.via.kanteId, journey.via.stayS) : null;
  const g = gpsPlace(), stayS = via && via.i <= t!.i ? viaAhead(g.p, now, g.here)?.stayS ?? 0 : 0;
  const broken = brokenChange(now, t ? t.i + (walking && !stayS ? 1 : 0) : 0);
  if (broken) {
    const dep = liveMs(broken.next.from, 'dep')!;
    const gone = dep <= now && rideGone(broken.next) === 'measured';
    return { kind: 'off', replan: true, parts: ['Not enough time to change at ', h('b', 'stop-name', stopName(broken.next.from)), ' · ', kBadge(broken.next.line), ` ${gone ? 'left' : dep <= now ? 'was due' : 'leaves'} ${fmtTime(dep)}`] };
  }
  if (t) {
    const st = journey.steps[t.i], lay = tripLayout(), left = Math.max(0, lay.lens[t.i] - t.kmIn) * 1000; // from where you are (on a guessed stretch too)
    if (t.arrived) return { kind: 'gps', parts: ['You have arrived'] };
    if (st.type === 'ride') {
      const j = st.s.line;
      // waiting for it: also past its time while it is not measured gone (late without the live data saying so)
      if (waitingToBoard(st, t.kmIn, now)) {
        return { kind: 'gps', parts: following ? boarding(st, now) : [...boardIn(st, 'At ', ' · '), kBadge(j), ` ${leaves(st.t0!, now, st.s)}`, lateTag(lateMin(st.s.from, 'dep')), platChange(st)] };
      }
      // Count the remaining stops, allowing 30 m for the position at a stop.
      const n = stopKms(st).filter((k) => k > t.kmIn + 0.03).length;
      return onRide(st, n, 'gps', following);
    }
    const r = st.nextRide;
    let cue: HTMLElement | null = null, grade: HillCue | null = null;
    if (following && !t.guess && st.walks?.[0] && !st.reroute) {
      const prev = journey.steps[t.i - 1];
      if (prev?.type === 'ride' && t.kmIn < .012 && prev.t1 != null && Math.abs(now - prev.t1) < 45000
          && userLngLat && prev.arrLL && distM(userLngLat, prev.arrLL) < 15) {
        cue = busCue(prev, st, false);
      }
      if (!cue && t.kmIn < .012) {
        grade = walkingGrade(st.walks[0], takenFix(), Date.now());
      } else if (t.kmIn >= .012 && t.kmIn <= .035 && continuingStraight(st.walks[0], t.kmIn * 1000, recentFixList(), Date.now())) {
        cue = h('span', 'guide-exit', 'Continue straight');
      }
    }
    if (st.final || !r) {
      if (!following) return { kind: 'gps', parts: [`${fmtDist(left)} to `, st.toName ? place(st.toName) : 'your destination'] };
      const dest = st.toName ? place(st.toName) : 'your destination';
      if (grade) return { kind: 'gps', parts: guide(grade, h('span', null, fmtDist(left), ' to ', dest)) };
      return { kind: 'gps', parts: guide(['Walk to ', dest], fmtDist(left), cue) };
    }
    // (the words and the name one item beside the badge: index.html .live-lead, a flex row with gaps)
    const where = h('span', null, boardIn(r, left < 30 ? 'At ' : `${fmtDist(left)} to `, ' ·'));
    const hr = left >= 30 ? hurry(left, r, now, st.reroute && st.reroute.sPerM, stayS) : null;
    return { kind: 'gps', rest: hr ? hr.text : '', restLevel: hr && hr.level,
      parts: following ? boarding(r, now, left, cue, grade) : [h('span', 'live-lead', where, kBadge(r.s.line)), ` ${leaves(r.t0!, now, r.s)}`, lateTag(lateMin(r.s.from, 'dep')), platChange(r)] };
  }
  // no GPS: from the live timetable
  const ride = journey.steps.find((st): st is JourneyRideStep => st.type === 'ride' && st.t0 != null && now >= st.t0 && now <= st.t1!);
  if (ride) {
    // (where its vehicle is matters less on board than where you get off): the stops still ahead by their times
    const n = ride.s.stops.slice(1).filter((c) => (liveMs(c, 'arr') ?? liveMs(c, 'dep') ?? 0) > now).length;
    return onRide(ride, n, 'est', following);
  }
  const r = journey.steps.find((st): st is JourneyRideStep => st.type === 'ride' && st.t0 != null && st.t0 > now);
  if (following) {
    const walk = journey.steps.find(st => st.type !== 'ride' && st.type !== 'arrive' && st.t0 != null && st.t0 <= now && st.t1 != null && now < st.t1);
    // A walk to the via ends there, even when another ride follows the stay.
    if (walk?.via === 'to') return { kind: 'est', parts: guide(['Walk to ', place(walk.toName)], 'Timetable') };
    if (walk && !r) return { kind: 'est', parts: guide(['Walk to ', journey.dest ? place(journey.dest.title) : 'your destination'], 'Timetable') };
    if (r) return { kind: 'est', parts: guide([walk ? 'Walk to ' : null, place(stopName(r.s.from))],
      boardingSign(r), kBadge(r.s.line, 'lg'), place(r.s.headsign), fmtTime(r.t0), lateTag(lateMin(r.s.from, 'dep')), platChange(r), 'Timetable') };
  }
  if (r && r.t0! - now < 3600000) {
    return { kind: 'est', parts: [kBadge(r.s.line), ...boardIn(r, ' leaves ', ` ${leaves(r.t0!, now)}`), lateTag(lateMin(r.s.from, 'dep')), platChange(r)] };
  }
  return null;
}
export function renderLive() { renderHead(); }
export function replan() {
  if (!journey.dest) return;
  // done with the via by GPS (tracking.ts viaDone()), it goes only once you say so: asked; No, or unanswered, it stays,
  // all of its stay (planned again with it, the trip may lead back there)
  const v = journey.via, req = journey.req, conn = journey.conn;
  if (!v || !viaDone()) { planAgain(false); return; }
  // (answered once another trip is planned meanwhile, another time picked, the list shown again: that one stands)
  askViaDone(v, () => journey.req === req && journey.conn === conn && !journey.list, (gone) => planAgain(!!gone));
}
// (`gone`: the rider has said they have been to the via: without it from now on)
function planAgain(gone: boolean) {
  journey.query = { mode: 'dep', date: '', time: '' };
  // a picked start you have left (GPS follows you on the trip): replanned from where you are, the start becomes you
  // (before you are on the route, tracking.track stays null and the picked start still holds: tracking.ts)
  if (searchState.tripStart && tracking.track && gpsOn() && userLngLat) {
    searchState.tripStart = null;
    setField('from', '');
    startMarker.remove();
  }
  if (gone) dropVia(false);
  startJourney(journey.dest!, true);
}

let progressQueued = false;
export function scheduleProgress() {
  if (progressQueued) return;
  progressQueued = true;
  requestAnimationFrame(() => { progressQueued = false; updateProgress(); });
}
export function redrawRoute(force?: boolean) {
  const p = journeyProgress();
  const key = p ? `${p.i}|${Math.round((p.walkedKmIn != null ? p.walkedKmIn : p.kmIn) * 200)}` : '-'; // redraw every 5 m drawn as walked
  if (!force && key === journey.routeKey) return;
  journey.routeKey = key;
  setRoute(journey.steps);
}
