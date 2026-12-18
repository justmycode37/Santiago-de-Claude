// ---- Top pill: the trip on one line, roughly to scale in time. Every ride is a solid line with its name above it;
//      walking, changing and waiting are rows of single dots (always at least a few, so a short change still shows).
//      The part already behind you fades. Tap to jump to that step. ----

import { KANTE } from '../engine.ts';
import { KANTE_LIVE } from '../live.ts';
import { bearingDeg, boxAround, cumKm, distM, projectOnto } from '../geo.ts';
import { ll, lls, modeOf as engineMode, type Line, type StopCall, type Trip } from '../kante-api.ts';
import { RIDE_DETECT, RIDE, type RideCandidate, type RideDecision, type RideFix, type RideMatch, type RideSeen } from './ride-detect.ts';
import { developerMode } from '../dom.ts';
import { KanteJourney, noTimetable, ridesOf, type Journey, type JourneyOptions, type JourneyRide, type JourneyWalk, type RoutingOptions } from '../engine-journey.ts';
import { makesRides, sharedQuery, type SharedJourney, type SharedOptions } from '../shared-journey.ts';
import { showToast } from '../toast.ts';
import { fixComing, gpsOn, fixAge, onFix, onPosition, recentFixList, userLngLat, viewChosenYet, whenLocated } from './location.ts';
import { speedOf } from '../gps-filter.ts';
import { dayLabel, fmtTime, isRide, journeyEnd, lineLabel, liveMs, modeOf, buildSteps, journeyStart, stepCoords, type JourneyRideStep } from './journey-steps.ts';
import { stopKms, tripLive, askViaDone, viaAnswered, forgetVia, stampVia, viaAsked, viaAtStart, viaEndLL, viaOnBoard, nowMarker, placeUserDot, progressTime, trackJourney, updateNowMarker, vehMarker } from './tracking.ts';
import { refineJourney, rowTimesInto } from './routing.ts';
import { livePoll, platSig } from './live-engine.ts';
import { MODE_NAME, h, kBadge, kIcon, nameSpan, openDirs, openStops, openWays, openSheet, overSearch, placeSheet, setDetent, sheetDetent, uncoverSearch } from './sheet.ts';
import { journey, planOrigin, searchState, tracking, placeView, sheet, type JourneyDest, type JourneyOrigin, type JourneyVia } from './state.ts';
import * as maplibregl from 'maplibre-gl';
import { map, openedOnFallback } from './map.ts';
import { refreshOverlays } from './overlays.ts';
import { setMenu } from './menu.ts';
import { mapBarSpace } from './map-bar.ts';
import { SLOTS } from '../extensions/slots.ts';
import { setPlanOpen, setVia, topUiBottom } from './trip-ends.ts';
import { inputs } from './search.ts';
import { engineFailure, engineMessage, startPlatforms } from './platforms.ts';
import { warmStations } from './station-walk.ts';
import { jBody, jHandle, jHead, journeyEl, refreshRouteHighlight, setRoute } from './journey-map.ts';
import { focusOn } from '../announce.ts';
import { redrawRoute, renderLive } from './live-line.ts';
import { vehStop, vehUpdate } from './live-vehicles.ts';
import { optionCount, refreshList, renderSheet } from './sheet-content.ts';
import { updateWhenChip, type JourneyQuery } from './time-picker.ts';
import { followCamOn, pauseFollowCam } from './follow-cam.ts';
import { closeLine, followsRide, stopFollowing, toggleRide, vehicleFollowing } from './vehicle-follow.ts';
import { barTargets } from './bar-targets.ts';
import { journeyShown, planKept, planOpened, restoreDropped, restored, restoring, stepLayer } from './journey-nav.ts';
import { nowMs, toNow } from '../now.ts';
import { fromSwiss, swissDate, swissHm } from '../swiss-time.ts';
import type { Meta } from '../gen/kante/v1/engine_pb.js';
import { plannedTo } from './trip-reminders.ts';

// ---- The vehicles around you that may be the one you are on, as candidates for ride-detect.ts ----
// Asked by checkRide() below (on another vehicle than planned, while a journey is followed) and sheet-content.ts ("I'm on
// board", from the list of journeys): the vehicles in a box around you (Vehicles), those whose way passes
// near you going your way, and their trips (GetTrip), kept a minute.

export const tripKey = (x: { tripId: string; serviceDate: string }) => `${x.tripId}|${x.serviceDate}`;
/** A line as two trips are told to be of the same one by: its mode, category and name as the engine has them. */
export const lineKey = (l: Line | null | undefined) => `${l?.mode}|${l?.category}|${l?.name}`;

/** The engine's answers of GetTrip, by trip (kept a minute, 30 at most). */
export const tripCache = new Map<string, { trip: Trip; at: number }>();
function pruneTrips() {
  const now = Date.now();
  for (const [k, t] of tripCache) if (now - t.at > 60000) tripCache.delete(k);
}
/** A trip from the engine, from the cache when it was asked for in the last minute; null when it cannot be had. */
async function tripOf(v: { tripId: string; serviceDate: string }): Promise<Trip | null> {
  const k = tripKey(v), had = tripCache.get(k);
  if (had && Date.now() - had.at <= 60000) return had.trip;
  if (!KANTE) return null;
  const trip = await KANTE.trip(v.tripId, v.serviceDate).catch(() => null);
  if (trip) { tripCache.set(k, { trip, at: Date.now() }); while (tripCache.size > 30) tripCache.delete(tripCache.keys().next().value!); }
  return trip;
}

/** A trip of the engine (GetTrip) as a candidate: its way and every stop it stops at today. */
export function candidateOf(trip: Trip): RideCandidate | null {
  const calls = trip.calls || [];
  if (calls.length < 2 || trip.cancelled) return null;
  let path: LngLat[], kms: number[];
  const way = lls(trip.path);
  if (trip.pathAt.length === calls.length && way.length > 1) {
    path = way;
    const cum = cumKm(path);
    kms = trip.pathAt.map((i) => cum[Math.min(i, cum.length - 1)]);
  } else {
    path = calls.map((c) => ll(c.quay?.pos));
    kms = cumKm(path);
  }
  // (the expected times)
  const stops = calls.map((c, i) => ({ seq: c.seq, km: kms[i], arr: c.arr ?? null, dep: c.dep ?? null, skip: !!c.skipped }))
    .filter((s) => !s.skip).map(({ skip, ...s }) => s);
  return { key: tripKey(trip), line: lineKey(trip.line), live: KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(trip)), path, stops };
}
// metres from p to a vehicle's way between two stops: its encoded path where it has one, else the straight line
function toHop(p: LngLat, a: LngLat, b: LngLat, path?: string) {
  let cs: LngLat[] = [a, b];
  if (path) { try { const d = KANTE_LIVE.decodePolyline(path); if (d.length > 1) cs = d; } catch (e) { /* the straight line */ } }
  const q = projectOnto(cs, cumKm(cs), p);
  return q ? q.d : Infinity;
}

/** What nearTrips() found: the trips (with when they were asked for), whether too many go your way right beside you
 *  to look at them all (a station's throat), and how many of those picked the engine gave no trip for. */
interface NearTrips { trips: { trip: Trip; at: number }[]; crowded: boolean; missing: number }
/** The trips of the vehicles around `ll` that may be the one you are on. Their positions are worked out from live stop
 *  times, so a fast one can be a kilometre off where it really is: they are picked by how near you are to its way
 *  between the stops before, at and after where it is drawn, going your way (`heading`, when known), not by where they
 *  are drawn. `half`: half the box's side (m); `max`: how many trips to ask for. null: the engine did not answer.
 *  `wide` ("Already on board", sheet-content.ts): ways up to `wayM` from you, and those going another way than you (or, your
 *  way not known, away from `dest`) not left out but asked for after the others as near. */
export async function nearTrips(here: LngLat, heading: number | null, half: number, max: number,
  wide?: { wayM: number; dest: LngLat | null }): Promise<NearTrips | null> {
  if (!KANTE || !KANTE.base || !KANTE.ok()) return null;
  const box: KanteBbox = boxAround(here, half);
  const res = await KANTE.vehicles(KANTE_LIVE.bboxOf(box)).catch(() => null);
  if (!res) return null;
  const turn = (x: number) => { const d = Math.abs(((x - heading!) % 360 + 360) % 360); return Math.min(d, 360 - d); };
  // (extra journeys, not in the timetable, cannot be planned from on board)
  const all = (res.vehicles || []).filter((v) => !v.extra).map((v) => {
    const from = ll(v.from), to = ll(v.to), onTo = v.onward ? ll(v.onward.to) : null;
    const d = Math.min(toHop(here, from, to, v.way?.path), onTo ? toHop(here, to, onTo, v.onward?.way?.path) : Infinity,
      v.behind ? toHop(here, from, from, v.behind.path) : Infinity, v.point ? distM(here, ll(v.point)) : Infinity);
    const standing = from[0] === to[0] && from[1] === to[1];
    const hd = v.heading != null ? v.heading : standing ? (onTo ? bearingDeg(to, onTo) : null) : bearingDeg(from, to);
    return { v, d, hd };
  });
  // (wide: going another way than you, or your way not known, away from your destination, counts as up to 600 m
  // further, and a quarter of how far the vehicle itself is, so the near ones going your way are asked for first)
  const toward = heading ?? (wide && wide.dest ? bearingDeg(here, wide.dest) : null);
  const awayM = (hd: number | null) => {
    if (hd == null || toward == null) return 0;
    const d = Math.abs(((hd - toward) % 360 + 360) % 360), a = Math.min(d, 360 - d);
    return 300 * (1 - Math.cos(a * Math.PI / 180));
  };
  const picks = all.filter((x) => wide ? x.d <= wide.wayM : x.d <= 400 && (heading == null || x.hd == null || turn(x.hd) <= 100))
    .map((x) => ({ ...x, rank: x.d + (wide ? awayM(x.hd) + 0.25 * distM(here, ll(x.v.point || x.v.from)) : 0) })).sort((p, q) => p.rank - q.rank);
  pruneTrips();
  const got = await Promise.all(picks.slice(0, max).map(async ({ v }) => {
    const trip = await tripOf(v);
    return trip ? { trip, at: tripCache.get(tripKey(v))?.at ?? Date.now() } : null;
  }));
  const trips = got.filter((x): x is { trip: Trip; at: number } => !!x);
  return { trips, crowded: picks.filter((x) => x.d <= 150).length > max, missing: got.length - trips.length };
}

// ---- On another vehicle than planned: "Looks like you're on 10 — update route?" ----
// While a journey is followed by GPS, the last two minutes of fixes are matched against the journey's own rides and,
// when they fit none of them, against the vehicles around you (ride-detect.ts tells which, if any). Once the same
// trip has been named twice in a row, the engine is asked for the journey from on board it to the same destination
// (KanteJourney.onboard()); when that is a sensible way there, a notice offers it. Nothing changes until you tap
// "Update route"; closing the notice leaves that vehicle alone for the rest of the trip (docs/journeys.md, "Another
// vehicle than planned"). checkRide() runs with every update of the trip's progress.

const { decide, confirm, headingOf, motion, recentFixes } = RIDE_DETECT;
const secs = (ms: number | null | undefined) => (ms == null ? null : ms / 1000);

// ---------------------------------------------------------------- what is kept

/** The newest fix looked at (ms, when taken), and the oldest that counts (another destination starts afresh). */
let lastFixAt = 0, fixesFrom = 0;
/** The trip named last, and how often in a row (ride-detect.ts confirm()). */
let seen: RideSeen | null = null;
/** The destination all this is for: another one starts afresh. */
let forDest: JourneyDest | null = null;
/** Trips you said no to; trips the engine had no sensible journey from (until when, ms). */
const dismissed = new Set<string>();
const failed = new Map<string, number>();
/** The vehicles around you, as candidates (refreshed at most every 20 s, less often while none of them fits). */
const near = { cands: [] as RideCandidate[], busy: false, next: 0, idle: 0, hit: false, crowded: false, req: -1 };
/** Asking the engine for a journey from on board is under way. */
let planning = false;
/** "Update route" tapped: its journey is being asked for (nothing else is offered meanwhile). */
let accepting = false;
/** The trip the fixes last fitted, and when (ms): a journey asked for it is offered only while that is recent. */
let named: { key: string; at: number } | null = null;

/** The journey on offer: from on board which trip, for which plan, and what it is. */
interface RideOffer {
  key: string;
  trip: Trip;
  tripAt: number;
  /** journey.req and journey.dest it was made for. */
  req: number;
  dest: JourneyDest;
  /** Where you were along the trip when it was last seen to hold. */
  match: RideMatch;
  heldAt: number;
  opts: JourneyOptions;
}
let offer: RideOffer | null = null;

// ---------------------------------------------------------------- the candidates

/** The journey's own rides, as candidates: their way and their stops' live times. */
function plannedCands(): RideCandidate[] {
  return journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride').flatMap((st) => {
    const kms = stopKms(st), list = st.s.stops;
    const stops = (st.stopIdx || []).map((k, m) => ({ seq: list[k].seq, km: kms[m], arr: secs(liveMs(list[k], 'arr')), dep: secs(liveMs(list[k], 'dep')) }))
      .filter((s) => s.km != null);
    if (st.path.length < 2 || stops.length < 2) return [];
    const live = st.s.live.some((k) => !!k.trip && KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(k.trip)));
    return [{ key: tripKey(st.s.legs[0]), line: lineKey(st.s.legs[0].line), planned: true, live, path: st.path, stops }];
  });
}
/** The vehicles around you that may be the one you are on (their trips from the engine), into `near` (above
 *  picks them: by their way, going your way over the last 20 s). */
async function lookAround(win: RideFix[]) {
  if (near.busy || Date.now() < near.next || document.hidden || !KANTE || !KANTE.base || !KANTE.ok()) return;
  const req = journey.req, z = win[win.length - 1];
  // less often while none of the vehicles found last time fitted (moving with the trip open in a car): 20, 40, 60 s
  if (near.req === req) near.idle = near.hit ? 0 : near.idle + 1;
  near.hit = false;
  near.busy = true;
  const speed = speedOf(win) ?? 0, heading = headingOf(win);
  const half = Math.min(3000, Math.max(900, speed * 120)); // m
  const res = await nearTrips(z.ll, heading, half, 6);
  near.busy = false;
  if (req !== journey.req) return;
  near.next = Date.now() + 20000 * (1 + Math.min(2, near.idle));
  if (!res) { near.req = -1; return; }
  near.cands = res.trips.map((t) => candidateOf(t.trip)).filter((c): c is RideCandidate => !!c);
  near.crowded = res.crowded || !!res.missing || near.cands.length !== res.trips.length;
  near.req = req;
}

// ---------------------------------------------------------------- watching

/** Called with every update of the trip's progress (pill.ts updateProgress()): a new fix is matched. */
// Following the journey by GPS now (not choosing from the list, not arrived)
// (a trip that starts somewhere else: only once you have been on it, as tracking.ts has it)
const following = () => !!journey.conn && !!journey.dest && !journey.list && tripLive() && gpsOn() && !(tracking.track && tracking.track.arrived)
  && !(searchState.tripStart && !(tracking.track && tracking.track.onRoute));
export function checkRide() {
  if (offer && (offer.req !== journey.req || offer.dest !== journey.dest)) hideNote();
  // not following: what was seen does not hold any more, nor does a notice (you may have got off meanwhile)
  if (!following()) { seen = null; named = null; if (offer) hideNote(); return; }
  if (!journey.conn || !journey.dest) return;
  if (journey.dest !== forDest) {
    forDest = journey.dest;
    dismissed.clear(); failed.clear(); seen = null; named = null;
    const log = recentFixList();
    fixesFrom = Math.max(log.length ? log[log.length - 1].t : 0, lastFixAt + 1); // (from the newest fix on, a new one)
    Object.assign(near, { cands: [], next: 0, idle: 0, hit: false, crowded: false, req: -1 });
  }
  // (the fixes as the phone gave them, every one since the last look: which vehicle you are on goes by them, not by
  // where they make you out to be)
  const fixes = recentFixList().filter((f) => f.t >= fixesFrom), at = fixes.length ? fixes[fixes.length - 1].t : 0;
  if (!at || at <= lastFixAt) return; // (no new fix: a timer tick)
  lastFixAt = at;
  // on the page's clock, as the trips' times are (src/clock.ts)
  const now = nowMs(), fx = fixes.map((f) => ({ ...f, t: toNow(f.t) }));
  const win = recentFixes(fx, now);
  if (!motion(win, now)) { seen = null; return; }
  // on a planned ride, closer to its vehicle than any other trip could beat it by: nothing more to ask (a planned ride
  // that fits only loosely may be beaten by another run of its line that fits well: those around you are looked at)
  const planned = plannedCands(), local = decide(fx, planned, now);
  if ((local.kind === 'planned' && local.score < RIDE.rivalS) || local.kind === 'unsure') { seen = null; if (offer) hideNote(); return; }
  if (!offer) lookAround(win); // (its answer counts from the next fix on)
  // the trips around you, not the planned ones (but the first trip of a planned ride, all of it: you may have stayed
  // on past your stop)
  const firstKeys = new Set(planned.map((c) => c.key));
  const legKeys = new Set(journey.conn.parts.filter(isRide).flatMap((s) => s.legs.map(tripKey)));
  const others = near.req === journey.req ? near.cands.filter((c) => !legKeys.has(c.key) || firstKeys.has(c.key)) : [];
  const d: RideDecision = near.crowded && near.req === journey.req ? { kind: 'unsure' } : decide(fx, [...planned, ...others], now);
  // (a vehicle found that you said no to, or that has no journey worth taking, is no reason to keep looking often)
  if (d.kind === 'unsure' || (d.kind === 'ride' && !dismissed.has(d.cand.key) && !((failed.get(d.cand.key) || 0) > Date.now()))) near.hit = true;
  const c = confirm(seen, d, at); // (only the time between fixes: on the phone's clock, as they were taken)
  seen = c.seen;
  if (d.kind === 'ride') named = { key: d.cand.key, at: Date.now() };
  if (offer && d.kind === 'ride' && d.cand.key === offer.key) { offer.match = d.match; offer.heldAt = Date.now(); }
  if (!c.sure || d.kind !== 'ride' || offer || planning || accepting) return;
  const key = d.cand.key, had = tripCache.get(key);
  if (dismissed.has(key) || (failed.get(key) || 0) > Date.now() || !had) return;
  // a planned trip, all of it: only once past the stop the plan gets off at (before that, following the trip has you)
  const mine = journey.conn.parts.filter(isRide).find((s) => tripKey(s.legs[0]) === key);
  if (mine && d.match.lastSeq < (mine.legs[0].to?.seq ?? 0)) return;
  propose(had.trip, had.at, d.match);
}

// The journey from on board: asked of the engine, offered when it is a sensible way there
async function propose(trip: Trip, tripAt: number, m: RideMatch) {
  const key = tripKey(trip), req = journey.req, dest = journey.dest!;
  planning = true;
  let opts: JourneyOptions | null = null;
  // (done with the via by GPS: offered without it; taken, you are asked first: accept())
  const v = viaOnBoard();
  try { opts = await KanteJourney.onboard(trip, tripAt, m.lastSeq, m.nextSeq, dest, nowMs() / 1000, v.done ? null : v.via); } catch (e) { opts = null; }
  planning = false;
  if (req !== journey.req || dest !== journey.dest || !following()) return;
  if (!opts || !sensible(opts.best, m, key)) { failed.set(key, Date.now() + 120000); return; }
  // (moved on meanwhile: off it, or not seen on it for a while)
  if (!seen || seen.key !== key || dismissed.has(key) || !named || named.key !== key || Date.now() - named.at > 20000) return;
  offer = { key, trip, tripAt, req, dest, match: m, heldAt: Date.now(), opts };
  showNote(offer);
}
/** A sensible way there from on board: it gets there no more than half an hour after the journey on show would (or
 *  after now, when that one can no longer be made), and it does not have you get off at the next stop only to ride
 *  back past where you were (the vehicle goes the wrong way; a change at the next stop onto a train that goes on
 *  elsewhere is fine). */
function sensible(j: Journey, m: RideMatch, key: string) {
  if (j.arr * 1000 > Math.max(journeyEnd(), nowMs()) + 30 * 60000) return false;
  const rides = j.parts.filter(isRide), first = rides[0];
  if (!first) return false;
  // (staying on a planned trip past its stop: getting off and going back is just what to do)
  if (journey.conn!.parts.filter(isRide).some((s) => s.legs.some((l) => tripKey(l) === key))) return true;
  const at = (c: StopCall): LngLat => ll(c.quay?.pos), was = at(first.from), leg = first.legs[0];
  const back = rides.length > 1 && first.legs.length === 1 && (m.nextSeq == null || (leg.to?.seq ?? 0) <= m.nextSeq)
    && rides[1].stops.some((c) => distM(at(c), was) < 200);
  return !back;
}

// ---------------------------------------------------------------- the notice

let note: HTMLElement | null = null, noteTimer = 0;
let noteParts: { title: HTMLElement; body: HTMLElement; go: HTMLButtonElement } | null = null;
function noteEl() {
  if (note) return note;
  const go = h('button', 'pace-note-go', 'Update route');
  go.type = 'button';
  const x = h('button', 'pace-note-x');
  x.type = 'button';
  x.setAttribute('aria-label', 'No, keep the route');
  x.innerHTML = '<svg viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M2.5 2.5l9 9M11.5 2.5l-9 9" /></svg>';
  const ic = h('span', 'set-ic', kIcon('refresh', 20));
  ic.style.setProperty('--c', 'var(--user-blue)');
  ic.setAttribute('aria-hidden', 'true');
  noteParts = { title: h('b'), body: h('span'), go };
  note = h('div', 'pace-note ride-note', ic, h('div', 'pace-note-text', noteParts.title, noteParts.body, go), x);
  note.setAttribute('role', 'status');
  note.hidden = true;
  go.addEventListener('click', accept);
  x.addEventListener('click', () => { if (offer) dismissed.add(offer.key); hideNote(); });
  document.body.appendChild(note);
  return note;
}
/** What the notice says: on which vehicle you seem to be, and what updating does (new times, or a new route). */
function wording(o: RideOffer): { title: (string | HTMLElement)[]; body: string; go: string } {
  const j = o.opts.best, now = nowMs(), r0 = j.parts.find(isRide);
  const line = r0 ? r0.line : KANTE_LIVE.journeyLike(o.trip.line, o.trip.headsign), mode = MODE_NAME[modeOf(line.category)] || 'Vehicle', badge = kBadge(line);
  const arr = j.arr * 1000, dt = Math.round((arr - journeyEnd()) / 60000);
  const when = `Arrive ${fmtTime(arr)}${dt >= 1 ? ` (${dt} min later)` : dt <= -1 ? ` (${-dt} min earlier)` : ''}`;
  const rides = (parts: (JourneyRide | JourneyWalk)[]) => parts.filter(isRide).filter((s) => (liveMs(s.to, 'arr') || 0) > now - 60000)
    .map((s) => `${lineKey(s.legs[0].line)}>${s.to.quay?.stationId}`).join(' ');
  const legKeys = new Set(journey.conn!.parts.filter(isRide).flatMap((s) => s.legs.map(tripKey)));
  if (legKeys.has(o.key)) return { title: ['Still on ', badge, '?'], body: `Update the route from here? ${when}`, go: 'Update route' };
  // the same line, to the same stop, and the rest as planned: only the times change
  const mine = journey.conn!.parts.filter(isRide).find((s) => (liveMs(s.to, 'arr') || 0) > now - 60000);
  if (mine && rides(j.parts) === rides(journey.conn!.parts) && lineKey(mine.legs[0].line) === lineKey(o.trip.line)) {
    // earlier or later: both runs' departures from the station the plan boards at (else neither is said)
    const at = o.trip.calls.find((c) => c.quay?.stationId === mine.from.quay?.stationId);
    const dep = at && KANTE_LIVE.liveDep(at), planDep = liveMs(mine.from, 'dep');
    const which = dep == null || planDep == null || Math.abs(dep * 1000 - planDep) < 30000 ? 'another' : dep * 1000 > planDep ? 'a later' : 'an earlier';
    return { title: [`Looks like you're on ${which} `, badge], body: `Update the times? ${when}`, go: 'Update times' };
  }
  return { title: [`Looks like you're on ${mode === 'Train' ? '' : mode.toLowerCase() + ' '}`, badge, ...(o.trip.headsign ? [' to ', nameSpan(o.trip.headsign)] : [])],
    body: `Update the route? ${when}`, go: 'Update route' };
}
function showNote(o: RideOffer) {
  const el = noteEl(), w = wording(o), p = noteParts!;
  p.title.replaceChildren(...w.title);
  p.body.textContent = w.body;
  p.go.textContent = w.go;
  el.hidden = false;
  document.body.classList.add('ride-note-on');
  document.body.style.setProperty('--ride-note-h', el.offsetHeight + 'px');
  // it goes by itself (not as a no) when the journey changes, or the vehicle has not been seen to fit for a minute
  clearInterval(noteTimer);
  noteTimer = setInterval(() => {
    if (!offer || offer.req !== journey.req || !journey.conn || Date.now() - offer.heldAt > 60000) hideNote();
  }, 5000);
}
function hideNote() {
  offer = null;
  clearInterval(noteTimer);
  if (!note) return;
  note.hidden = true;
  document.body.classList.remove('ride-note-on');
}
// "Update route": asked again (where you are now, the trip's newest times), then shown
async function accept() {
  const o = offer;
  hideNote();
  if (!o || o.req !== journey.req || o.dest !== journey.dest || !KANTE || accepting) return;
  // (the via as it was asked for, with what is left of its stay; done with it by GPS, it goes only once you say so:
  // asked, unanswered it stays)
  const v = viaOnBoard();
  if (!v.done) { void take(o, v.via, v.keep); return; }
  askViaDone(journey.via!, () => o.req === journey.req && o.dest === journey.dest && following(),
    (a) => { const x = viaAnswered(v, a); void take(o, x.via, x.keep); });
}
// (`via` as the journey from on board asks for it, the stay left; `keep`, journey.via as it is to be: tracking.ts
// viaForReplan())
async function take(o: RideOffer, via: JourneyVia | null, keep: JourneyVia | null) {
  if (o.req !== journey.req || o.dest !== journey.dest || accepting) return;
  // (as it is to be at once, as asked: GPS may have you get there while the engine answers, the via kept then)
  if (journey.via && keep !== journey.via) setVia(keep, false);
  accepting = true;
  seen = null;
  let opts: JourneyOptions | null = null, down = false, trip = o.trip;
  try {
    let at = o.tripAt;
    const fresh = await KANTE.trip(trip.tripId, trip.serviceDate).catch(() => null);
    if (fresh) { trip = fresh; at = Date.now(); tripCache.set(o.key, { trip, at }); }
    try { opts = await KanteJourney.onboard(trip, at, o.match.lastSeq, o.match.nextSeq, o.dest, nowMs() / 1000, via); }
    catch (e) { down = true; }
  } finally { accepting = false; }
  if (o.req !== journey.req || o.dest !== journey.dest || !following()) return;
  if (!opts || !sensible(opts.best, o.match, o.key)) {
    const r0 = opts && opts.best.parts.find(isRide);
    showToast(down ? (developerMode() ? 'The Kante engine isn’t answering: route not changed' : 'Couldn’t update the route. Try again.')
      : `${lineLabel(r0 ? r0.line : KANTE_LIVE.journeyLike(trip.line))} no longer gets you there in time: route not changed`, 5000);
    return;
  }
  // shown as a journey picked from the list is (sheet-content.ts showOption())
  const id = ++journey.req;
  journey.options = opts;
  journey.tab = 'pt';
  journey.list = false;
  journey.more = null;
  journey.query = { mode: 'dep', date: '', time: '' };
  openDirs.clear();
  openStops.clear();
  openWays.clear();
  renderJourney(opts.best, o.dest.title);
  refineJourney(id);
  livePoll();
  showToast('Route updated', 3000);
}

const jBar = document.getElementById('jBar')!;
const SVG_NS = 'http://www.w3.org/2000/svg';
const svgEl = <K extends keyof SVGElementTagNameMap>(tag: K, attrs: Record<string, string | number>) => { const e = document.createElementNS(SVG_NS, tag); for (const k in attrs) e.setAttribute(k, attrs[k] as string); return e; };
const BAR = { pad: 6, lineY: 33, textY: 21, dot: 8, ball: 2.5, node: 4.2, inset: 4 }; // ball: walking dots, node: ends of a ride (the bar is the pill's height, 54 px)
// → { segs: [{ kind, a, b, x0, x1, label }], t0, t1, W, x(t), tAt(px) }
/** A part of the bar: from when to when (ms), its least width, and (once laid out) its width and where it is, px. */
interface BarPart { a: number; b: number; min: number; w: number; x0: number; x1: number }
interface BarRide extends BarPart { kind: 'ride'; label: string; ride: JourneyRide }
interface BarGap extends BarPart { kind: 'gap' }
type BarSeg = BarRide | BarGap;
function barLayout() {
  const t0 = journeyStart(), t1 = Math.max(journey.conn!.t1, journeyEnd());
  const W = jBar.clientWidth, L = W - 2 * BAR.pad;
  const segs: BarSeg[] = [];
  let cursor = t0, rides = 0;
  journey.conn!.parts.filter(isRide).forEach((s) => {
    const a = Math.max(cursor, liveMs(s.from, 'dep')!), b = Math.max(a, liveMs(s.to, 'arr')!);
    if (a > cursor || rides) segs.push({ kind: 'gap', a: cursor, b: a, min: rides ? 16 : 17 } as BarGap); // a change, or the walk to the first stop
    segs.push({ kind: 'ride', a, b, min: 26, label: lineLabel(s.line), ride: s } as BarRide);
    cursor = b;
    rides++;
  });
  if (t1 > cursor || !rides) segs.push({ kind: 'gap', a: cursor, b: Math.max(cursor, t1), min: 17 } as BarGap);
  // widths in proportion to time, but never below each part's minimum; when the minimums alone are more than the bar
  // (many rides on a narrow phone), all of them smaller alike: the bar never runs past its end (a tap there would be
  // the arrival time's, or nothing's). Taps: bar-targets.ts.
  const sumMin = segs.reduce((s, g) => s + g.min, 0);
  if (sumMin >= L) segs.forEach((g) => { g.min *= L / sumMin; });
  let fixed = new Set<BarSeg>(sumMin >= L ? segs : []);
  for (let pass = 0; pass < 4; pass++) {
    const freeMs = segs.reduce((s, g) => s + (fixed.has(g) ? 0 : g.b - g.a), 0);
    const freePx = L - segs.reduce((s, g) => s + (fixed.has(g) ? g.min : 0), 0);
    segs.forEach((g) => { g.w = fixed.has(g) ? g.min : freeMs ? ((g.b - g.a) / freeMs) * freePx : freePx / segs.length; });
    const low = segs.filter((g) => !fixed.has(g) && g.w < g.min);
    if (!low.length) break;
    low.forEach((g) => fixed.add(g));
  }
  let px = BAR.pad;
  segs.forEach((g) => { g.x0 = px; px += Math.max(0, g.w); g.x1 = px; });
  const x = (t: number) => {
    if (t <= t0) return BAR.pad;
    const g = segs.find((s) => t <= s.b) || segs[segs.length - 1];
    return g.x0 + (g.x1 - g.x0) * (g.b > g.a ? Math.min(1, Math.max(0, (t - g.a) / (g.b - g.a))) : 1);
  };
  const tAt = (p: number) => {
    const g = segs.find((s) => p <= s.x1) || segs[segs.length - 1];
    return g.a + (g.b - g.a) * (g.x1 > g.x0 ? Math.min(1, Math.max(0, (p - g.x0) / (g.x1 - g.x0))) : 0);
  };
  return { segs, t0, t1, W, x, tAt };
}
function drawBarArt(g: SVGGElement, { segs }: { segs: BarSeg[] }) {
  const first = segs[0], last = segs[segs.length - 1];
  const dot = (cx: number, r: number) => g.appendChild(svgEl('circle', { cx, cy: BAR.lineY, r, fill: 'currentColor' }));
  segs.forEach((s) => {
    if (s.kind === 'ride') {
      // a big dot where the ride starts and where it ends, the line between them
      const xa = s === first ? s.x0 : s.x0 + BAR.inset, xb = Math.max(xa, s === last ? s.x1 : s.x1 - BAR.inset);
      // (thicker: the ride whose vehicle the map follows, vehicle-follow.ts)
      g.appendChild(svgEl('line', { x1: xa, y1: BAR.lineY, x2: xb, y2: BAR.lineY, stroke: 'currentColor', 'stroke-width': followsRide(s.ride) ? 7 : 4, 'stroke-linecap': 'round' }));
      if (s !== first) dot(xa, BAR.node);
      if (s !== last) dot(xb, BAR.node);
      return;
    }
    // walking / changing / waiting: evenly spaced dots, clear of the big dots on either side
    const xa = s.x0 + (s === first ? 10 : 6), xb = s.x1 - (s === last ? 10 : 6);
    const n = Math.max(1, Math.floor(Math.max(0, xb - xa) / BAR.dot) + 1);
    const start = (xa + xb) / 2 - ((n - 1) * BAR.dot) / 2;
    for (let k = 0; k < n; k++) dot(start + k * BAR.dot, BAR.ball);
  });
  g.appendChild(svgEl('circle', { cx: first.x0, cy: BAR.lineY, r: 3.6, class: 'j-bar-start', 'stroke-width': 2, stroke: 'currentColor' }));
  dot(last.x1, BAR.node);
}
/** The bar as drawn: what its drawing depends on (key), and the parts that follow the time (the line between done
 *  and ahead, the faded line names, the dot of now). renderBar() runs with every GPS fix: the rest is drawn again
 *  only when it would come out different. */
let barDrawn: { key: string; svg: SVGSVGElement; ahead: SVGRectElement; done: SVGRectElement; names: [SVGTextElement, number][]; now: SVGCircleElement[] } | null = null;
export function renderBar() {
  if (!journey.conn || !jBar.clientWidth) { jBar.replaceChildren(); barDrawn = null; return; }
  const geo = barLayout();
  const pt = progressTime(); // GPS when it follows you, else the clock
  const now = pt.t, live = pt.gps ? now < geo.t1 : now > geo.t0 && now < geo.t1;
  const nx = now <= geo.t0 ? 0 : now >= geo.t1 ? geo.W : geo.x(now);
  const H = jBar.clientHeight;
  // (the fonts: a line name that did not fit may fit once they are in)
  const key = [geo.W, H, document.fonts ? document.fonts.status : '',
    ...geo.segs.map((s) => `${s.kind} ${s.x0} ${s.x1}` + (s.kind === 'ride' ? ` ${s.label} ${followsRide(s.ride)}` : ''))].join('|');
  if (!barDrawn || barDrawn.key !== key || !barDrawn.svg.isConnected) {
    jBar.replaceChildren();
    const svg = svgEl('svg', { viewBox: `0 0 ${geo.W} ${H}`, 'aria-hidden': 'true' });
    const clip = (id: string) => {
      const c = svgEl('clipPath', { id });
      return [c, c.appendChild(svgEl('rect', { y: -10, height: 80 }))] as const;
    };
    const [aheadClip, ahead] = clip('jBarAhead'), [doneClip, done] = clip('jBarDone');
    const defs = svgEl('defs', {});
    defs.append(aheadClip, doneClip);
    const aheadArt = svgEl('g', { 'clip-path': 'url(#jBarAhead)' });
    const doneArt = svgEl('g', { 'clip-path': 'url(#jBarDone)', opacity: '.32' });
    svg.append(defs, doneArt, aheadArt);
    jBar.appendChild(svg);
    drawBarArt(aheadArt, geo);
    drawBarArt(doneArt, geo);
    // line names, where they fit; faded once that ride is over
    const names: [SVGTextElement, number][] = [];
    geo.segs.forEach((s, i) => {
      if (s.kind !== 'ride') return;
      const text = svgEl('text', { x: (s.x0 + s.x1) / 2, y: BAR.textY, 'text-anchor': 'middle', fill: 'currentColor' });
      text.textContent = s.label;
      svg.appendChild(text);
      if (text.getComputedTextLength() > s.x1 - s.x0 + 8) text.remove();
      else names.push([text, i]); // (its end read on every draw: a delay moves it without changing the key)
    });
    barDrawn = { key, svg, ahead, done, names, now: [] };
  }
  const d = barDrawn;
  const set = (el: Element, k: string, v: string | number) => { if (el.getAttribute(k) !== String(v)) el.setAttribute(k, String(v)); };
  set(d.ahead, 'x', nx);
  set(d.ahead, 'width', Math.max(0, geo.W + 10 - nx));
  set(d.done, 'x', -10);
  set(d.done, 'width', Math.max(0, nx + 10));
  for (const [text, i] of d.names) set(text, 'opacity', now >= geo.segs[i].b ? '.32' : '1');
  if (live && !d.now.length) {
    d.now = [svgEl('circle', { cy: BAR.lineY, r: 9, opacity: '.18', class: 'j-bar-halo' }), svgEl('circle', { cy: BAR.lineY, r: 5, class: 'j-bar-now', 'stroke-width': 2.5 })];
    d.svg.append(...d.now);
  } else if (!live && d.now.length) {
    d.now.forEach((c) => c.remove());
    d.now = [];
  }
  for (const c of d.now) set(c, 'cx', nx);
}

export function updateProgress() {
  if (!journey.conn) return;
  const viaAt = journey.via?.at;
  trackJourney();
  if (journey.via && journey.via.at !== viaAt) planKept(); // (got to the via: kept for a reload, tracking.ts keepVia())
  checkRide(); // on another vehicle than planned? (pill.ts checkRide())
  renderBar();
  renderLive();
  if (journey.steps.length) { redrawRoute(); updateNowMarker(); }
}
// Every few seconds during a trip: move things along, and keep GPS fixes coming while you stand still
let gpsPolling = false;
function tick() {
  updateProgress();
  refreshList();
  if (!journey.conn || gpsPolling || fixAge() < 25000 || !tripLive() || !window.isSecureContext || !navigator.geolocation) return;
  gpsPolling = true;
  navigator.geolocation.getCurrentPosition((pos) => { gpsPolling = false; onPosition(pos); }, () => { gpsPolling = false; },
    { enableHighAccuracy: true, maximumAge: 10000, timeout: 15000 });
}

export function updatePillTimes() {
  const plan = journey.conn!.t1, live = journeyEnd();
  const el = document.getElementById('jArr')!;
  el.textContent = fmtTime(live);
  el.classList.toggle('late', live - plan >= 60000);
}
// The sender's pace (shared.options) for planning a shared journey with: walking speed, longest walk, change margin and
// modes; the rest (stairs, lifts, escalators, hills) the receiver's own. null without (or with nothing usable).
function paceOf(s: SharedOptions | undefined): RoutingOptions | null {
  if (!s) return null;
  const pace: RoutingOptions = { ...KanteJourney.options() };
  const num = (v: unknown, lo: number, hi: number) => typeof v === 'number' && Number.isFinite(v) && v >= lo && v <= hi;
  let any = false;
  if (num(s.walkSpeed, 0.3, 3)) { pace.walkSpeed = s.walkSpeed as number; any = true; }
  if (num(s.maxWalkMin, 1, 180)) { pace.maxWalkMin = Math.round(s.maxWalkMin as number); any = true; }
  if (num(s.transferMarginS, 0, 1800)) { pace.transferMarginS = Math.round(s.transferMarginS as number); any = true; }
  // (the modes as the engine's, or as words: a link from before the engine's API was protobuf)
  const modes = Array.isArray(s.modes) ? (s.modes as unknown[]).map((m) => (typeof m === 'number' ? m : engineMode(String(m)))) : null;
  if (modes && modes.length && modes.every((m) => m > 0)) { pace.modes = modes; any = true; }
  else if (!modes || !modes.length) delete pace.modes;
  return any ? pace : null;
}
export function renderJourney(conn: Journey, destTitle: string) {
  stopFollowing(); // (a vehicle of the journey before)
  const sh = journey.shared;
  if (sh && !makesRides(ridesOf(conn), sh.rides) && !(sh.core && makesRides(ridesOf(conn), sh.core))) journey.shared = null;
  // (a reload's or a saved journey is not shown as shared: the one found at the sender's pace is still timed for them)
  const theirs = journey.options?.shared;
  if (!journey.shared && !(theirs && ridesOf(theirs) === ridesOf(conn))) journey.sharedBySender = null;
  journey.conn = conn;
  journey.steps = buildSteps(conn, destTitle);
  rowTimesInto(conn, journey.steps); // the walks' times its row of the list has (routing.ts rowSteps()): the two agree
  journey.platKey = platSig();
  journey.step = 0;
  journey.overview = true;
  tracking.track = null;
  tracking.autoStep = 0;
  sheet.focus = null;
  sheet.msg = '';
  sheet.retry = false;
  document.getElementById('jDep')!.textContent = fmtTime(journeyStart());
  updatePillTimes();
  trackJourney();
  renderBar();
  renderSheet();
  redrawRoute(true);
  vehUpdate(); // the vehicles of its rides, live (the one coming to your stop too)
  updateNowMarker();
  refreshRouteHighlight();
  if (!followCamOn() && !vehicleFollowing()) fitJourney(); // the whole journey first; a step picked in the sheet (or reached by GPS) zooms in on it
  journeyShown(); // (Back: the step picked before is gone; the history entries name this journey: journey-nav.ts)
}

// Show one step of the trip on the map (the rest dims); auto: moved there by GPS, not by you; keepCamera: the map is
// left as it is (a ride whose vehicle is to be followed: vehicle-follow.ts moves it)
export function goToStep(i: number, auto?: boolean, keepCamera?: boolean) {
  if (!journey.steps.length) return;
  if (!auto) { tracking.userPickedAt = nowMs(); pauseFollowCam(); }
  if (!auto && !keepCamera) stopFollowing(); // you picked another step: the map shows it, not the vehicle
  journey.step = Math.min(journey.steps.length - 1, Math.max(0, i));
  journey.overview = false;
  if (!auto) stepLayer.open(); // Back: the whole journey again
  sheet.focus = null;
  refreshRouteHighlight();
  if (!followCamOn() && !keepCamera && !vehicleFollowing()) fitStep(journey.step); // (the follow camera shows where you are on it)
  if (!auto && sheetDetent === 'full') setDetent('mid');
  renderSheet();
  if (!auto && !keepCamera) focusOn(sheetDetent === 'low'
    ? (jHead.querySelector<HTMLElement>('h1, h2, [role="heading"], .jhead-times b') || jHandle)
    : jBody.querySelector<HTMLElement>('.overview-btn'), journeyEl);
}

// Keep what the camera shows clear of the top bar and of the sheet where it rests
export function mapPadding() {
  const hgt = window.innerHeight;
  // under way the menu button hangs below the pill; otherwise it is beside the card
  // (with room for a pin, which stands above its point)
  const top = document.body.classList.contains('following') ? 150 : Math.max(56, topUiBottom()) + 48;
  // the journey sheet, or the place sheet (place-sheet.ts): never both
  const covered = document.body.classList.contains('journey-mode') ? Math.max(0, hgt - sheet.y) : placeView.covered;
  const bottom = Math.max(40, Math.min(covered + 24, hgt - top - 120));
  const side = window.innerWidth >= 700 && (covered || placeView.side) ? 444 : 48; // wide screens: the sheet is a panel on the left
  return { top, bottom: Math.max(side > 48 ? 40 : bottom, mapBarSpace() + 12), left: side, right: 48 };
}
export function fitCoords(coords: LngLat[], maxZoom = 17) {
  if (!coords.length) return;
  const b = coords.reduce((bb, c) => bb.extend(c), new maplibregl.LngLatBounds(coords[0], coords[0]));
  map.fitBounds(b, { padding: mapPadding(), absolutePadding: true, maxZoom, bearing: 0, pitch: 0, duration: 700 });
}
export function fitJourney() {
  const all: LngLat[] = [];
  journey.steps.forEach((st) => all.push(...stepCoords(st)));
  requestAnimationFrame(() => { if (journey.overview && !sheet.focus) fitCoords(all); });
}
export function fitStep(i: number) {
  const st = journey.steps[i];
  if (st) fitCoords(stepCoords(st));
}

/** The trip whose start is being asked for (startJourney(): no fix, and the map's centre no place you chose). */
let askedStartFor: JourneyDest | null = null;
// origin: where the trip starts and what it is called; left out: the start, else your position, else the map centre
// shared: a shared journey to find among the trip's and open (a link); with `restore`, the journey that was open in a
// history entry a reload opens again (found the same way, but not shown as shared: journey-nav.ts)
export async function startJourney(r: JourneyDest, keepQuery?: boolean, origin?: JourneyOrigin, shared?: SharedJourney, restore?: boolean) {
  const id = ++journey.req;
  closeLine(); // a line chosen in the search gives way to the trip
  stopFollowing();
  if (!keepQuery) journey.query = { mode: 'dep', date: '', time: '' };
  forgetVia(r);
  journey.dest = r;
  SLOTS.render('journey.started', (fn) => fn(r)); // (the add-ons that keep something for one destination: the hike's trail)
  journey.shared = (!restore && shared) || null;
  if (!restore) restoreDropped(); // another trip: a reload's journey still to be opened is given up
  if (!restore) plannedTo(r.title); // (the bell's reminder of a trip elsewhere goes: trip-reminders.ts)
  journey.sharedBySender = null;
  journey.conn = null;
  const viaEnd = viaEndLL(); // (where the trip before got to the via: for one from there, below)
  journey.steps = [];
  journey.options = null;
  journey.list = false;
  journey.more = null;
  // (from the map's centre, read now: not planned before, no start picked, no fix; and whether that centre is a place
  // of yours, before the map flies to the destination: not when the map shows a whole region, nor while it shows
  // the app's default view, Bern, which you have not moved: location off, nothing saved of where you were; nor when
  // it is the destination itself, as after the map has flown there)
  const prevOrigin = keepQuery ? journey.origin : null;
  const centreNow = !origin && !prevOrigin && !searchState.tripStart && !userLngLat;
  const centre = map.getCenter().toArray() as LngLat;
  const noPlace = map.getZoom() < 11 || (openedOnFallback && !viewChosenYet()) || distM(centre, r.lngLat) < 200;
  // While the first fix is waited for, or the start asked for (below), the trip has no start yet: not the map's
  // centre, which a reload, Back, ⇅ or another time meanwhile would take for one
  const waitFix = centreNow && fixComing();
  const asking = !waitFix && !origin && !searchState.tripStart && !userLngLat && ((centreNow && noPlace) || askedStartFor === r);
  journey.origin = waitFix || asking ? null : origin || planOrigin(prevOrigin, searchState.tripStart, userLngLat, () => centre);
  journey.from = journey.origin ? journey.origin.label : waitFix ? 'Your location' : '';
  planOpened(); // its history entry (journey-nav.ts)
  updateWhenChip();
  sheet.focus = null;
  openDirs.clear();
  openStops.clear();
  openWays.clear();
  refreshOverlays(); // hide events and places: only the trip and the destination
  SLOTS.render('journey.changed', (fn) => fn()); // (an add-on's part of the last trip may not be this one's: the way on skis)
  const wasOpen = document.body.classList.contains('journey-mode');
  setPlanOpen(true);
  document.body.classList.add('journey-mode');
  setMenu(false);
  document.getElementById('jBar')!.innerHTML = '';
  document.getElementById('jDep')!.textContent = '--:--';
  document.getElementById('jArr')!.textContent = '--:--';
  sheet.msg = 'Finding a connection…';
  sheet.retry = false;
  tracking.track = null;
  placeUserDot(); // plain GPS until the new trip follows you
  renderSheet();
  if (!wasOpen) openSheet();
  else if (sheetDetent === 'full' && overSearch()) placeSheet('low', true); // (planned again on a short screen: the card shows while it plans)
  if (shared) placeSheet('mid', true);
  vehMarker.remove();
  nowMarker.remove();
  setRoute([]);
  if (!keepQuery) map.flyTo({ center: r.lngLat, zoom: 14, bearing: 0, pitch: 0, speed: 1.4 }); // between the card above and the sheet below
  clearInterval(journey.progressTimer);
  journey.progressTimer = setInterval(tick, 5000);
  clearInterval(journey.liveTimer);
  journey.liveTimer = setInterval(livePoll, 30000); // live times from the Kante engine every 30 s while the trip is on
  vehStop(); // the map shows only the trip

  // From where you are, before the first fix of this visit (the app opened by a shortcut or a shared place: a fix takes
  // a few seconds): that fix first, 5 s at most and once a visit (whenLocated(), as a reload's trip waits:
  // journey-nav.ts), rather than the map's centre
  if (waitFix) {
    sheet.msg = 'Finding where you are…';
    renderSheet();
    inputs.from.placeholder = 'Your location'; // (what it waits for; the map's centre again if it does not come)
    await whenLocated(5000);
    if (id !== journey.req) return;
    // where you are; else the map's centre as it was before the map flew to the destination, if a place of yours
    journey.origin = userLngLat ? { ll: userLngLat, label: 'Your location' } : noPlace ? null : { ll: centre, label: 'Map centre' };
    if (!userLngLat) inputs.from.placeholder = 'Map centre';
    if (journey.origin) {
      journey.from = journey.origin.label;
      planOpened(); // (its history entry: from where it starts now, as a reload plans it again)
      sheet.msg = 'Finding a connection…';
      renderSheet();
    } else journey.from = '';
  }
  // Without a start, a fix, or a map centre that is a place of yours (location off: the app's default view, a whole
  // region, the destination itself): nothing is planned from the map's centre. Where from is asked instead: the
  // start's field, which lists your saved places and recent searches. Asked again as the same trip is planned again
  // (another time) until a start is picked; planned by itself once a fix comes.
  if (!journey.origin) {
    const first = askedStartFor !== r;
    askedStartFor = r;
    sheet.msg = 'Where are you starting from? Pick a start above, or turn on location.';
    renderSheet();
    inputs.from.placeholder = 'Where from?'; // (not "Map centre": it is not planned from there)
    if (first) {
      // the destination on the map (a trip planned quietly, a shared place, has not flown there)
      if (keepQuery) map.flyTo({ center: r.lngLat, zoom: Math.max(map.getZoom(), 14), bearing: 0, pitch: 0, speed: 1.4 });
      uncoverSearch();
      inputs.from.focus();
      // (after the fix is taken in, or left out: outside Switzerland, too rough; this trip given up meanwhile: no more)
      const off = onFix(() => setTimeout(() => {
        if (askedStartFor !== r || journey.dest !== r || journey.conn) { off(); return; }
        if (userLngLat) { off(); startJourney(r, true); }
      }, 0));
    }
    return;
  }
  askedStartFor = null;
  // an engine without via stations would plan as if there were none: planned without the via (a link's, a reload's),
  // which says so; so with a via that is no station with one that plans through stations alone ("via_place": any
  // place). (Its features are waited for: a link or a reload plans before the meta has answered. Still unknown, the
  // meta not answering, the same: the plan may come from an older engine all the same.) The via stays, for the next
  // plan: the app never takes it away.
  if (journey.via && !KANTE.ok()) { await KANTE.ready(true); if (id !== journey.req) return; }
  const noVia = !!journey.via && (!KANTE.has('via') || !(KANTE.has('via_place') || !!journey.via.kanteId?.startsWith('st:')));
  if (noVia) showToast("Via stops aren't available right now");
  const from = journey.origin.ll;
  let asked = journey.origin.query || journey.query; // (a start reached first: its own time)
  // from the via place, its stay running (a Replan there, a reload): the engine takes no via where the trip starts, so
  // from there without it, not before its stay is over; the via stays (tracking.ts viaAtStart()). Else through it,
  // with the stay left from when it counts from (viaAsked(): a reload, another time, after getting there)
  const stayEnd = noVia ? null : viaAtStart(from, viaEnd), via = noVia || stayEnd != null ? null : viaAsked(journey.via);
  // (from there, when its whole stay counts from: from getting there, else from now; kept, so that planned again it is
  // not all of it from then again, and as the trip's own: it starts at its via (`since`: a journey saved or shared,
  // saved-journeys-ui.ts, journey-actions.ts). Planned through it, that goes, all of its stay asked for. Both for
  // this trip's destination: stampVia())
  const v0 = journey.via;
  if (v0 && !noVia && (stayEnd != null ? v0.since == null : v0.since != null)) {
    journey.via = stayEnd != null ? { ...v0, since: stayEnd - v0.stayS * 1000 } : (({ since: _, ...o }) => o)(v0);
    planKept();
  }
  const stamped = journey.via && stampVia(journey.via, r);
  if (stamped && stamped !== journey.via) { journey.via = stamped; planKept(); }
  // its earliest departure, whatever time is asked (another time, a stay changed, a reload's, a shared journey's
  // looked for from earlier, Earlier): leaving now or sooner, then; no journey that leaves sooner is offered. At a via
  // station GPS had you get to, the ride boarded there, its stay running (the engine counts it from when the trip
  // asked for gets there: from an earlier time, from Earlier's, too soon)
  const v1 = journey.via, viaSt = !noVia && v1?.kanteId?.startsWith('st:') && v1.at != null && v1.at + v1.stayS * 1000 > nowMs() ? v1 : null;
  const deadline = stayEnd ?? (viaSt ? viaSt.at! + viaSt.stayS * 1000 : null), boardAt = viaSt?.kanteId;
  const notBefore = deadline != null && deadline > nowMs() ? Math.floor(deadline / 1000) : null;
  const atLeast = (q: JourneyQuery): JourneyQuery => {
    if (notBefore == null || q.mode !== 'dep') return q;
    const now = nowMs(), t = q.date || q.time ? fromSwiss(q.date || swissDate(now), q.time || swissHm(now), q.at) : now;
    // (at a station, looked for from a few minutes before: the walk to its platform comes first)
    const soonest = (notBefore - (boardAt ? 300 : 0)) * 1000;
    if (t >= soonest) return q;
    const at = Math.ceil(soonest / 60000) * 60000;
    return { mode: 'dep', date: swissDate(at), time: swissHm(at), at };
  };
  if (atLeast(asked) !== asked) {
    const was = asked;
    asked = atLeast(asked);
    if (was === journey.query) { journey.query = asked; updateWhenChip(); }
  }
  try {
    startPlatforms(); // the platform dots on the map (the journey's boarding points come from the engine)
    const planned = KanteJourney.plans(from, r, asked, shared && { rides: shared.rides, core: shared.core }, via, notBefore, boardAt);
    // meanwhile: the station models at either end and at the via, ready for their walks
    warmStations(via ? [from, via.lngLat, r.lngLat] : [from, r.lngLat], asked.date);
    let opts = await planned;
    if (id !== journey.req) return;
    if (shared && !opts?.shared) {
      // Planned with the receiver's settings, a slower walk to the first stop leaves before the time shared (a faster
      // one after it; arriving by, the other way round): the connection is looked for on the next page too (the
      // engine answers a few journeys a page), then from earlier on (up to an hour: the longest walk there is).
      // A walk all the way is a walk at any time: only the sender's pace can find it.
      // Not there, it is planned at the sender's pace (walking speed, longest walk, change margin, modes), never
      // with their stairs or lifts: the receiver's own access needs stay. Only that journey is at their pace: the
      // others on offer stay the receiver's own.
      const own = opts, dir = shared.mode === 'arr' ? 'earlier' : 'later';
      const tries: [number, RoutingOptions?][] = shared.rides ? [[0], [20], [60]] : [];
      const pace = paceOf(shared.options);
      if (pace) tries.push([0, pace], [30, pace]);
      for (const [shift, routing] of tries) {
        const query = atLeast(sharedQuery(shared, shift));
        // (a reload's journey was planned at the trip's time, maybe "now": it is looked for at its own time first)
        const asked = !shift && !routing && (!restore || JSON.stringify(query) === JSON.stringify(journey.query));
        // (a shift past the timetable's last day finds nothing there: the journey already found stays)
        const again = !asked ? await KanteJourney.plans(from, r, query, { rides: shared.rides, core: shared.core, options: routing }, via, notBefore, boardAt)
          .catch((e) => { if (noTimetable(e)) return null; throw e; }) : own;
        if (id !== journey.req) return;
        if (again && !again.shared && again[dir]) {
          await KanteJourney.more(again, dir);
          if (id !== journey.req) return;
        }
        const found = again?.shared;
        if (!again || !found) continue;
        journey.sharedBySender = (routing && shared.options) || null;
        if (!routing) {
          opts = again;
          // the time picker says what was asked: confirmed unchanged, it finds this journey again
          journey.query = query;
          updateWhenChip();
        } else if (own) {
          const isWalk = found === again.walk;
          opts = { ...own, best: found, shared: found, walk: isWalk ? found : own.walk,
            list: isWalk ? own.list : [...own.list, found].sort((a, b) => a.dep - b.dep) };
        } else {
          // nothing at the receiver's pace: the shared journey alone, not the sender's others
          const isWalk = found === again.walk;
          opts = { ...again, list: isWalk ? [] : [found], walk: isWalk ? found : null, earlier: false, later: false };
        }
        break;
      }
    }
    if (!opts) {
      const asked = journey.query.date || swissDate(nowMs());
      const meta = await KANTE.ready(true).catch(() => null);
      if (id !== journey.req) return;
      const outOfRange = !!(meta && ((meta.validFrom && asked < meta.validFrom) || (meta.validTo && asked > meta.validTo)));
      sheet.msg = outOfRange ? timetableMessage(meta) : 'No public transport connection found for this trip.';
      renderSheet();
      if (sheetDetent !== 'low') placeSheet('low', true);
      if (restore) restored(false, true);
      return;
    }
    // More than one way to go: the list to choose from, with the best one on the map. (Under way, a new
    // plan goes straight to its best journey.)
    journey.options = opts;
    const found = !!(shared && opts.shared);
    const selected = shared && !restore ? opts.shared : found ? opts.shared : opts.best;
    if (!selected) {
      sheet.msg = 'The shared connection is no longer offered.';
      renderSheet();
      return;
    }
    journey.tab = selected === opts.walk ? 'walk' : 'pt';
    journey.list = !found && !(shared && !restore) && optionCount() > 1 && !document.body.classList.contains('following');
    // room for the first rows (held sideways on a short screen, the middle shows none: the whole column)
    if (journey.list && sheetDetent === 'low') placeSheet(overSearch() ? 'full' : 'mid', true);
    renderJourney(selected, r.title);
    if (restore) restored(found);
    refineJourney(id); // swap straight lines for real walking paths and tracks/roads
    livePoll(); // live times for its rides at once
  } catch (e) {
    if (id !== journey.req) return;
    // the engine is switched off or cannot be reached: say so, and (when it can come back) offer to ask again
    const why = engineFailure(e), days = noTimetable(e);
    // not the engine's answer (a mistake of the page's own): said as such, not as a connection that failed (known
    // bugs P2: no request had failed), and kept in the console
    const ours = !days && !why && !(KANTE && KANTE.failure(e));
    if (ours) console.error('Planning the journey failed:', e);
    const meta = days ? await KANTE.ready(true) : null; // (asked again: a tab open since before a new timetable has its old dates)
    if (id !== journey.req) return;
    sheet.msg = days ? timetableMessage(meta) : why ? engineMessage(why, 'Journeys')
      : ours ? 'Something went wrong while looking for connections.' : 'No public transport connection found for this trip.';
    sheet.retry = why !== 'off' && !days;
    renderSheet();
    if (sheetDetent !== 'low' && !jBody.querySelector('.jcopy')) placeSheet('low', true);
    if (restore && !sheet.retry) restored(false, true); // (with "Try again" a reload's journey stays wanted: it plans for it again, journey-nav.ts)
  }
}
// The trip's day is not in the engine's timetable (a new one comes in December): which days it has, by its meta
function timetableMessage(meta: Meta | null) {
  const day = (d: string) => dayLabel(fromSwiss(d, '12:00')).replace(/^(Today|Tomorrow|Yesterday)$/, (w) => w.toLowerCase());
  const asked = journey.query.date || swissDate(nowMs());
  const what = `The timetable for ${day(asked)} isn't available`;
  if (meta?.validTo && asked > meta.validTo) return `${what} yet — it covers trips until ${day(meta.validTo)}.`;
  if (meta?.validFrom && asked < meta.validFrom) return `${what} — it covers trips from ${day(meta.validFrom)}.`;
  return `${what}.`;
}
// "Try again" after the engine could not be reached: the same trip, from the same place, at the same time (the
// first try has moved the map, so the map centre is no longer where it started)
export function retryJourney() {
  if (!journey.dest) return;
  const want = restoring(); // a reload's trip that failed: its journey is looked for again
  startJourney(journey.dest, true, journey.origin || undefined, want || journey.shared || undefined, !!want);
}

export function start() {
  if (window.ResizeObserver) new ResizeObserver(() => renderBar()).observe(jBar);
  // the trip could not be planned for want of a connection: asked again as soon as there is one
  addEventListener('online', () => { if (sheet.retry && sheet.msg && journey.dest && !journey.conn) retryJourney(); });
  jBar.addEventListener('click', (e) => {
    if (!journey.conn || !journey.steps.length) return;
    const geo = barLayout();
    const x = e.clientX - jBar.getBoundingClientRect().left;
    // a ride: follow its vehicle (again: stop); a wide walk or wait between rides, that step. Rides too narrow to
    // hit alone share a stretch: it is for the one followed (to stop), else the first not over yet.
    const zone = barTargets(geo.segs, geo.W).find((z) => x < z.hi);
    if (zone && zone.kind === 'ride') {
      const rides = zone.parts.map((i) => geo.segs[i] as BarRide), now = progressTime().t;
      const seg = rides.find((s) => followsRide(s.ride)) || rides.find((s) => s.b > now) || rides[rides.length - 1];
      const k = journey.steps.findIndex((st) => st.type === 'ride' && st.s === seg.ride);
      if (k >= 0) { toggleRide(k); return; }
    }
    const t = geo.tAt(x);
    let i = 0;
    journey.steps.forEach((st, k) => { if (st.t0 != null && st.t0 <= t) i = k; });
    if (t >= geo.t1 - 1000) i = journey.steps.length - 1;
    goToStep(i);
  });
}
