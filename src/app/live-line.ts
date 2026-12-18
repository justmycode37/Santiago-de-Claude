// ---- The live line in the sheet's header: "120 m to Platform 7 · S1 in 4 min", "On 10 · 3 stops to Bern" ----
import { gpsOn, userLngLat } from './location.ts';
import { setRoute } from './journey-map.ts';
import { endAt, fmtTime, hasForecast, lateMin, liveMs, spareOf, stepFeatures, stopName, viaAhead, viaArrival, viaOnward, viaSpareOf, viaStayAt, type JourneyRideStep } from './journey-steps.ts';
import { askViaDone, gpsPlace, journeyProgress, rideGone, stopKms, tripLayout, viaForReplan } from './tracking.ts';
import { rideTrip } from './live-engine.ts';
import { fmtDist } from '../util.ts';
import { nowMs } from '../now.ts';
import { swissDate, swissHm } from '../swiss-time.ts';
import { platformOf, platformWord, splitPlatform } from './live-vehicles.ts';
import { h, kBadge, kDelay, quayOf } from './sheet.ts';
import { renderHead } from './sheet-content.ts';
import { startJourney, updateProgress } from './pill.ts';
import { journey, searchState, tracking, type JourneyVia } from './state.ts';
import { setField, setVia } from './trip-ends.ts';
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

// Where a ride is boarded, between the words around it: its platform, else the stop's name (as written: never sent to
// the page's translation, translate.ts NAMES; the words around it are translated on their own)
function boardIn(r: JourneyRideStep, before: string, after: string): LiveLinePart[] {
  const raw = platformOf(r.s.from), edge = r.depAt && r.depAt.edge;
  const num = splitPlatform(raw === '–' ? '' : raw).num || (edge && edge.ref) || '';
  return num ? [`${before}${platformWord(r.s.line)} ${num}${after}`] : [before, h('b', 'stop-name', stopName(r.s.from)), after];
}
// r: the ride, when it has only "left" once that was measured (rideGone()): before, it was due, and may just be late
const leaves = (t: number, now: number, r?: JourneyRide) => {
  const m = Math.round((t - now) / 60000);
  if (m < 0 && r && rideGone(r) !== 'measured') return `due ${fmtTime(t)} · no departure reported yet`;
  return m > 0 ? `in ${m} min` : m === 0 ? 'leaving now' : `left ${-m} min ago`;
};
const lateTag = (m: number) => (m > 0 ? kDelay(m) : '');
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
      if (now < (r.t0 ?? 0) || now < Math.min(there ?? 0, journey.via?.at ?? Infinity) + (journey.via?.stayS || 0) * 1000) return { next: r.s };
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
export function liveParts(now: number): LiveLine | null {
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
  // step; the stay left by the signs of getting there, viaNow()): time you cannot walk, so the change it makes is still
  // checked by the live times, and the run or wait counts it
  const via = walking && journey.via ? viaArrival(journey.steps, journey.via.kanteId, journey.via.stayS) : null;
  const g = gpsPlace(), stayS = via && via.i <= t!.i ? viaAhead(g.p, now, g.here)?.stayS ?? 0 : 0; // (as Replan has it)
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
      if (t.kmIn < 0.05 && (now < st.t0! || rideGone(st.s) !== 'measured')) {
        return { kind: 'gps', parts: [...boardIn(st, 'At ', ' · '), kBadge(j), ` ${leaves(st.t0!, now, st.s)}`, lateTag(lateMin(st.s.from, 'dep')), platChange(st)] };
      }
      // where to get off, how many stops it is, and when; once it is the next stop (or here) that is all it says
      const n = stopKms(st).filter((k) => k > t.kmIn + 0.03).length;
      const to = h('b', 'stop-name', stopName(st.s.to)), at = fmtTime(liveMs(st.s.to, 'arr'));
      const alightKey = `${t.i}|${j.name}|${stopName(st.s.to)}`;
      if (n === 1) return { kind: 'gps', alight: true, alightKey, parts: [kBadge(j), ' Next stop: ', to, ' · get off'] };
      if (n < 1) return { kind: 'gps', alight: true, alightKey, parts: [kBadge(j), ' Get off at ', to] };
      return { kind: 'gps', parts: [kBadge(j), ' Get off at ', to, ` · ${n} stops · ${at}`, lateTag(lateMin(st.s.to, 'arr'))] };
    }
    const r = st.nextRide;
    // (a place's name as written: never sent to the page's translation, translate.ts NAMES)
    if (st.final || !r) return { kind: 'gps', parts: st.toName ? [`${fmtDist(left)} to `, h('b', 'stop-name', st.toName)] : [`${fmtDist(left)} to your destination`] };
    // (the words and the name one item beside the badge: index.html .live-lead, a flex row with gaps)
    const where = h('span', null, boardIn(r, left < 30 ? 'At ' : `${fmtDist(left)} to `, ' ·'));
    const hr = left >= 30 ? hurry(left, r, now, st.reroute && st.reroute.sPerM, stayS) : null;
    return { kind: 'gps', rest: hr ? hr.text : '', restLevel: hr && hr.level,
      parts: [h('span', 'live-lead', where, kBadge(r.s.line)), ` ${leaves(r.t0!, now, r.s)}`, lateTag(lateMin(r.s.from, 'dep')), platChange(r)] };
  }
  // no GPS: from the live timetable
  const ride = journey.steps.find((st): st is JourneyRideStep => st.type === 'ride' && st.t0 != null && now >= st.t0 && now <= st.t1!);
  if (ride) {
    // (where its vehicle is matters less on board than where you get off): the stops still ahead by their times
    const n = ride.s.stops.slice(1).filter((c) => (liveMs(c, 'arr') ?? liveMs(c, 'dep') ?? 0) > now).length;
    const to = h('b', 'stop-name', stopName(ride.s.to)), j = ride.s.line;
    const alightKey = `${journey.steps.indexOf(ride)}|${j.name}|${stopName(ride.s.to)}`;
    if (n === 1) return { kind: 'est', alight: true, alightKey, parts: [kBadge(j), ' Next stop: ', to, ' · get off'] };
    if (n < 1) return { kind: 'est', alight: true, alightKey, parts: [kBadge(j), ' Get off at ', to] };
    return { kind: 'est', parts: [kBadge(j), ' Get off at ', to, ` · ${n} stops · ${fmtTime(liveMs(ride.s.to, 'arr'))}`, lateTag(lateMin(ride.s.to, 'arr'))] };
  }
  const r = journey.steps.find((st): st is JourneyRideStep => st.type === 'ride' && st.t0 != null && st.t0 > now);
  if (r && r.t0! - now < 3600000) {
    return { kind: 'est', parts: [kBadge(r.s.line), ...boardIn(r, ' leaves ', ` ${leaves(r.t0!, now)}`), lateTag(lateMin(r.s.from, 'dep')), platChange(r)] };
  }
  return null;
}
export function renderLive() { renderHead(); }
export function replan() {
  if (!journey.dest) return;
  // past the via, it goes only once you say so (asked; unanswered, it stays): planned again with it, the trip would
  // lead back there. Got there, the via keeps when its stay counts from, and the trip asks for what is left of it
  // (asked for again, the engine would count the whole of it from now: tracking.ts viaForReplan(), viaAsked())
  const r = viaForReplan(), via = journey.via, req = journey.req;
  if (!r.done) { planAgain(r); return; }
  // (answered once another trip is planned meanwhile, another time picked: that one stands)
  askViaDone(via!, (gone) => { if (journey.req === req && journey.via === via) planAgain(gone ? { keep: null, reached: false } : r); });
}
// (`keep`: journey.via as it is to be: its whole stay, and when it counts from; the plan asks for what is left of it,
// pill.ts startJourney())
function planAgain({ keep: via, reached }: { keep: JourneyVia | null; reached: boolean }) {
  journey.query = { mode: 'dep', date: '', time: '' };
  // a picked start you have left (GPS follows you on the trip): replanned from where you are, the start becomes you
  // (before you are on the route, tracking.track stays null and the picked start still holds: tracking.ts)
  if (searchState.tripStart && tracking.track && gpsOn() && userLngLat) {
    searchState.tripStart = null;
    setField('from', '');
    startMarker.remove();
  }
  // at a via place (not a station), its stay running: the engine takes no via where the trip starts, so it goes on from
  // there without it (pill.ts startJourney(): the via kept), leaving once what is left of the stay is over (a station
  // via is planned through as before)
  if (via && reached) {
    const t = Math.ceil(((via.at ?? nowMs()) + via.stayS * 1000) / 60000) * 60000;
    if (t > nowMs()) journey.query = { mode: 'dep', date: swissDate(t), time: swissHm(t), at: t };
  }
  if (journey.via && via !== journey.via) setVia(via, false);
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
  setRoute(stepFeatures(journey.steps));
}
