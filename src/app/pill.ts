import { SETTINGS } from '../settings.ts';
import { remainingRides, TransferCycle, type FasterChange } from '../live-transfer.ts';
import * as maplibregl from 'maplibre-gl';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE } from '../live.ts';
import { bearingDeg, boxAround, cumKm, distM, projectOnto } from '../geo.ts';
import { ll, lls, modeOf as engineMode, type Line, type StopCall, type Trip } from '../kante-api.ts';
import { RIDE_DETECT, RIDE, type RideCandidate, type RideDecision, type RideFix, type RideMatch, type RideSeen } from './ride-detect.ts';
import { developerMode } from '../dom.ts';
import { KanteJourney, noTimetable, ridesOf, viaLeftOut, type Journey, type JourneyOptions, type JourneyRide, type JourneyWalk, type RoutingOptions } from '../engine-journey.ts';
import { makesRides, sharedQuery, type SharedJourney, type SharedOptions } from '../shared-journey.ts';
import { showToast } from '../toast.ts';
import { fixComing, gpsOn, fixAge, onFix, onPosition, recentFixList, userLngLat, viewChosenYet, whenLocated } from './location.ts';
import { speedOf } from '../gps-filter.ts';
import { kDurExact, stopName, viaStep, buildSteps, dayLabel, fmtTime, isRide, journeyEnd, journeyStart, lineColor, lineLabel, liveMs, modeOf, stepCoords, type JourneyRideStep } from './journey-steps.ts';
import { boarded, askViaDone, nowMarker, placeUserDot, progressTime, sayViaLeftOut, stopKms, trackJourney, tripLive, updateNowMarker, vehMarker, viaDone } from './tracking.ts';
import { refineJourney, rowTimesInto } from './routing.ts';
import { livePoll, platSig } from './live-engine.ts';
import { MODE_NAME, h, kBadge, kIcon, nameSpan, openDirs, openStops, openWays, openSheet, overSearch, placeSheet, setDetent, sheetDetent, uncoverSearch } from './sheet.ts';
import { journey, placeView, planOrigin, searchState, sheet, tracking, type JourneyDest, type JourneyOrigin } from './state.ts';
import { map, openedOnFallback } from './map.ts';
import { refreshOverlays, setMenu } from './overlays.ts';
import { mapBarSpace } from './map-bar.ts';
import { SLOTS } from '../extensions/slots.ts';
import { dropVia, setPlanOpen, topUiBottom, updateWhenChip } from './trip-ends.ts';
import { inputs } from './search.ts';
import { engineFailure, engineMessage, startPlatforms } from './platforms.ts';
import { warmStations } from './station-walk.ts';
import { jBody, jHandle, jHead, journeyEl, refreshRouteHighlight, setRoute } from './journey-map.ts';
import { focusOn } from '../announce.ts';
import { brokenChange, redrawRoute, renderLive } from './live-line.ts';
import { vehStop, vehUpdate } from './live-vehicles.ts';
import { optionCount, refreshList, renderSheet } from './sheet-content.ts';
import { followCamOn, pauseFollowCam } from './follow-cam.ts';
import { closeLine, followsRide, stopFollowing, toggleRide, vehicleFollowing } from './vehicle-follow.ts';
import { barTargets } from '../geom2d.ts';
import { journeyShown, planOpened, restoreDropped, restored, restoring, stepLayer } from './journey-nav.ts';
import { nowMs, toNow } from '../now.ts';
import { fromSwiss, swissDate } from '../swiss-time.ts';
import type { Meta } from '../gen/kante/v1/engine_pb.js';
import { plannedTo } from './trip-reminders.ts';

export const tripKey = (x: { tripId: string; serviceDate: string }) => `${x.tripId}|${x.serviceDate}`;
export const lineKey = (l: Line | null | undefined) => `${l?.mode}|${l?.category}|${l?.name}`;
export const tripCache = new Map<string, { trip: Trip; at: number }>();
const byId = (id: string) => document.getElementById(id)!, bodyCls = document.body.classList;
const tripIsLive = (t: Trip) => KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(t));
const clearOpen = () => [openDirs, openStops, openWays].forEach((s) => s.clear());
const ridesOfConn = (c: Journey) => c.parts.filter(isRide);
const flyTo = (center: LngLat, zoom: number) => map.flyTo({ center, zoom, bearing: 0, pitch: 0, speed: 1.4 });
const angleDiff = (a: number, b: number, d = Math.abs(((a - b) % 360 + 360) % 360)) => Math.min(d, 360 - d);
const setA = <E extends Element>(el: E, attrs: Record<string, string | number>) =>
  (Object.entries(attrs).forEach(([k, v]) => el.getAttribute(k) !== String(v) && el.setAttribute(k, String(v))), el);
async function tripOf(v: { tripId: string; serviceDate: string }): Promise<Trip | null> {
  const k = tripKey(v), had = tripCache.get(k);
  if (had && Date.now() - had.at <= 60000) return had.trip;
  const trip = KANTE ? await KANTE.trip(v.tripId, v.serviceDate).catch(() => null) : null;
  if (trip) {
    tripCache.set(k, { trip, at: Date.now() });
    if (tripCache.size > 30) tripCache.delete(tripCache.keys().next().value!);
  }
  return trip;
}
export function candidateOf(trip: Trip): RideCandidate | null {
  const calls = trip.calls || [];
  if (calls.length < 2 || trip.cancelled) return null;
  const way = lls(trip.path), useWay = trip.pathAt.length === calls.length && way.length > 1;
  const path = useWay ? way : calls.map((c) => ll(c.quay?.pos)), cum = cumKm(path);
  const kms = useWay ? trip.pathAt.map((i) => cum[Math.min(i, cum.length - 1)]) : cum;
  return {
    key: tripKey(trip), line: lineKey(trip.line), live: tripIsLive(trip), path,
    stops: calls.flatMap((c, i) => (c.skipped ? [] : [{ seq: c.seq, km: kms[i], arr: c.arr ?? null, dep: c.dep ?? null }])),
  };
}
function toHop(p: LngLat, a: LngLat, b: LngLat, path?: string) {
  let cs: LngLat[] = [a, b];
  try { if (path) cs = ((d) => (d.length > 1 ? d : cs))(KANTE_LIVE.decodePolyline(path)); } catch { /* straight */ }
  return projectOnto(cs, cumKm(cs), p)?.d ?? Infinity;
}
export async function nearTrips(here: LngLat, heading: number | null, half: number, max: number, wide?: { wayM: number; dest: LngLat | null })
  : Promise<{ trips: { trip: Trip; at: number }[]; crowded: boolean; missing: number } | null> {
  if (!KANTE?.base || !KANTE.ok()) return null;
  const res = await KANTE.vehicles(KANTE_LIVE.bboxOf(boxAround(here, half))).catch(() => null);
  if (!res) return null;
  const toward = heading ?? (wide?.dest ? bearingDeg(here, wide.dest) : null);
  const picks = (res.vehicles || []).filter((v) => !v.extra).map((v) => {
    const from = ll(v.from), to = ll(v.to), onTo = v.onward ? ll(v.onward.to) : null;
    const d = Math.min(toHop(here, from, to, v.way?.path), onTo ? toHop(here, to, onTo, v.onward?.way?.path) : Infinity,
      v.behind ? toHop(here, from, from, v.behind.path) : Infinity, v.point ? distM(here, ll(v.point)) : Infinity);
    const hd = v.heading ?? (from[0] === to[0] && from[1] === to[1] ? (onTo ? bearingDeg(to, onTo) : null) : bearingDeg(from, to));
    const away = wide && hd != null && toward != null ? 300 * (1 - Math.cos((angleDiff(hd, toward) * Math.PI) / 180)) : 0;
    return { v, d, hd, rank: d + (wide ? away + 0.25 * distM(here, ll(v.point || v.from)) : 0) };
  }).filter((x) => (wide ? x.d <= wide.wayM : x.d <= 400 && (heading == null || x.hd == null || angleDiff(x.hd, heading) <= 100))).sort((p, q) => p.rank - q.rank);
  const now = Date.now();
  for (const [k, t] of tripCache) if (now - t.at > 60000) tripCache.delete(k);
  const got = await Promise.all(picks.slice(0, max).map(async ({ v }) => ((trip) => (trip ? { trip, at: tripCache.get(tripKey(v))?.at ?? Date.now() } : null))(await tripOf(v))));
  const trips = got.filter((x): x is { trip: Trip; at: number } => !!x);
  return { trips, crowded: picks.filter((x) => x.d <= 150).length > max, missing: got.length - trips.length };
}
const { decide, confirm, headingOf, motion, recentFixes } = RIDE_DETECT;
const secs = (ms: number | null | undefined) => (ms == null ? null : ms / 1000);
interface RideOffer { key: string; trip: Trip; tripAt: number; req: number; dest: JourneyDest; match: RideMatch; heldAt: number; opts: JourneyOptions }
type Notice = RideOffer | (Omit<RideOffer, 'match' | 'tripAt'> & { route: string });
const R = {
  lastFixAt: 0, fixesFrom: 0, planning: false, accepting: false, noteTimer: 0,
  seen: null as RideSeen | null, forDest: null as JourneyDest | null, named: null as { key: string; at: number } | null,
  offer: null as Notice | null, note: null as HTMLElement | null,
  noteParts: null as { title: HTMLElement; body: HTMLElement; go: HTMLButtonElement; spare?: HTMLElement } | null,
};
const dismissed = new Set<string>(), failed = new Map<string, number>();
const near = { cands: [] as RideCandidate[], busy: false, next: 0, idle: 0, hit: false, crowded: false, req: -1 };
const isFollowing = () => !!journey.conn && !!journey.dest && !journey.list && tripLive() && gpsOn()
  && !tracking.track?.arrived && !(searchState.tripStart && !tracking.track?.onRoute);
const sameOffer = (o: Notice | null) => !!o && o.req === journey.req && o.dest === journey.dest;
const planOnboard = (trip: Trip, at: number, m: RideMatch, dest: JourneyDest, via: typeof journey.via) =>
  KanteJourney.onboard(trip, at, m.lastSeq, m.nextSeq, dest, nowMs() / 1000, via);
const plannedCands = (): RideCandidate[] => journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride').flatMap((st) => {
  const kms = stopKms(st), list = st.s.stops;
  const stops = (st.stopIdx || [])
    .flatMap((k, m) => (kms[m] != null ? [{ seq: list[k].seq, km: kms[m], arr: secs(liveMs(list[k], 'arr')), dep: secs(liveMs(list[k], 'dep')) }] : []));
  return st.path.length < 2 || stops.length < 2 ? []
    : [{ key: tripKey(st.s.legs[0]), line: lineKey(st.s.legs[0].line), planned: true, live: st.s.live.some((k) => !!k.trip && tripIsLive(k.trip)), path: st.path, stops }];
});
async function lookAround(win: RideFix[]) {
  if (near.busy || Date.now() < near.next || document.hidden || !KANTE?.base || !KANTE.ok()) return;
  const req = journey.req, z = win.at(-1)!;
  if (near.req === req) near.idle = near.hit ? 0 : near.idle + 1;
  Object.assign(near, { hit: false, busy: true });
  const res = await nearTrips(z.ll, headingOf(win), Math.min(3000, Math.max(900, (speedOf(win) ?? 0) * 120)), 6);
  near.busy = false;
  if (req !== journey.req) return;
  near.next = Date.now() + 20000 * (1 + Math.min(2, near.idle));
  if (!res) return void (near.req = -1);
  const cands = res.trips.map((t) => candidateOf(t.trip)).filter((c): c is RideCandidate => !!c);
  Object.assign(near, { cands, crowded: res.crowded || !!res.missing || cands.length !== res.trips.length, req });
}
function sensible(j: Journey, m: RideMatch, key: string) {
  const rides = ridesOfConn(j), first = rides[0];
  if (!first || j.arr * 1000 > Math.max(journeyEnd(), nowMs()) + 30 * 60000) return false;
  if (ridesOfConn(journey.conn!).some((s) => s.legs.some((l) => tripKey(l) === key))) return true;
  const at = (c: StopCall): LngLat => ll(c.quay?.pos), was = at(first.from), leg = first.legs[0];
  return !(rides.length > 1 && first.legs.length === 1 && (m.nextSeq == null || (leg.to?.seq ?? 0) <= m.nextSeq) && rides[1].stops.some((c) => distM(at(c), was) < 200));
}
// A better connection on the vehicle we already know. This shares the notice
// with wrong-vehicle recovery, but never the motion detector or its request.
const cycle = new TransferCycle();
const declined = new Set<string>();
let comparing = -1;
function transferPosition() {
  const t = tracking.track, now = nowMs(), st = t && journey.steps[t.i];
  if (!isFollowing() || document.hidden || navigator.onLine === false || !bodyCls.contains('following') || !journey.conn || !journey.dest
    || !t || t.guess || t.offCount || !boarded(t, now) || st?.type !== 'ride' || fixAge() > 15000
    || R.seen || R.planning || (R.offer && !R.offer.opts.faster) || journey.sharedBySender || SETTINGS.prefs().lessOutside
    || brokenChange(now, t.i)) return null;
  const kms = stopKms(st), ride = st.s;
  // The next call stays eligible at the platform until departure. Stop
  // sequence, not the station name, disambiguates loops and repeated stops.
  const pos = st.stopIdx.findIndex((idx, m) => idx > 0 && kms[m] >= t.kmIn - .03 && !ride.stops[idx].skipped
    && (liveMs(ride.stops[idx], 'dep') ?? liveMs(ride.stops[idx], 'arr') ?? 0) >= now);
  if (pos < 0) return null;
  const idx = st.stopIdx[pos], n = ride.seqIdx.findIndex((map) => [...map.values()].includes(idx));
  if (n < 0) return null;
  const { trip, at, fails } = ride.live[n], info = trip && KANTE_LIVE.liveInfoOf(trip);
  if (!trip || trip.cancelled || fails || now - at > 60000 || !KANTE_LIVE.isLive(info) || info?.inaccurate) return null;
  // At a through service boundary the displayed call combines two trips.
  const next = [...ride.seqIdx[n]].find(([, k]) => k === idx)![0];
  if ((info?.observedSeq ?? -1) > next || KANTE_LIVE.depMeasured(info, next)) return null;
  const last = trip.calls.findLast((c) => c.seq < next && !c.skipped);
  if (!last) return null;
  const via = viaDone() ? null : journey.via;
  const point = via && viaStep(journey.steps, via.kanteId);
  if (via && (!point || point.i < t.i)) return null;
  const stayAfter = point ? journey.steps.slice(0, point.i + 1).findLast((x) => x.type === 'ride')?.s : undefined;
  if (journey.steps.slice(t.i).some((x) => x.reroute)) return null;
  const continuation = remainingRides(journey.conn.parts, ride, n, stayAfter, via?.stayS ?? 0);
  if (!continuation.length) return null;
  const key = tripKey(trip);
  const route = JSON.stringify([journey.req, key, via, KanteJourney.options(), continuation]);
  const position = JSON.stringify([route, next]), atStop = Math.abs(kms[pos] - t.kmIn) <= .03;
  return { req: journey.req, dest: journey.dest, conn: journey.conn, trip, at, last: last.seq, next, via, key, route, position, atStop, continuation };
}

function clearTransfer() {
  cycle.clear();
  if (R.offer?.opts.faster) hideNote();
}

function actionable(o: Notice, p: ReturnType<typeof transferPosition>) {
  const f = o.opts.faster;
  if (!p || !f || !('route' in o) || o.route !== p.route || o.dest !== p.dest || declined.has(f.key)
    || Date.now() - o.heldAt > 40000 || nowMs() / 1000 > f.deadline) return false;
  return o.opts.best.parts.find(isRide)!.legs[0].to!.seq >= p.next;
}

export async function checkTransfer(refresh = false, acceptKey?: string) {
  if (R.accepting && !acceptKey) return;
  if (comparing !== journey.req) { comparing = journey.req; declined.clear(); clearTransfer(); }
  const p = transferPosition();
  if (!p) { clearTransfer(); return; }
  if (R.offer?.opts.faster && !actionable(R.offer, p)) hideNote();
  const finish = cycle.begin(p.position, refresh, p.at, p.atStop, !!acceptKey);
  if (!finish) return;
  const shown = acceptKey ?? R.offer?.opts.faster?.key;
  const opts = await KanteJourney.onboard(p.trip, Date.now() - (nowMs() - p.at), p.last, p.next, p.dest, nowMs() / 1000,
    p.via, { continuation: p.continuation, dismissed: declined, shown }).catch(() => null);
  if (!finish() || p.conn !== journey.conn || p.req !== journey.req || p.dest !== journey.dest) return;
  const current = transferPosition(), f = opts?.faster;
  if (!current || current.position !== p.position || !opts || !f || (acceptKey && acceptKey !== f.key)
    || (shown !== f.key && f.deadline - nowMs() / 1000 < 30)) {
    if (R.offer?.opts.faster) hideNote();
    return;
  }
  const o = { key: p.key, route: p.route, req: p.req, dest: p.dest, trip: p.trip, opts, heldAt: Date.now() };
  if (!actionable(o, current)) { if (R.offer?.opts.faster) hideNote(); return; }
  if (acceptKey) {
    if (!p.via && journey.via) dropVia(false);
    useRoute(opts, p.dest);
    return true;
  }
  R.offer = o;
  showNote(o);
}

function hideNote() {
  R.offer = null;
  clearInterval(R.noteTimer);
  if (!R.note) return;
  R.note.hidden = true;
  bodyCls.remove('ride-note-on');
}
// Only the spare time changes during a dwell. Leave the stop names, badges and button in place.
function updateSpare(el: HTMLElement, f: FasterChange) {
  const seconds = Math.max(0, Math.floor(f.walkBy - Math.max(f.exit, nowMs() / 1000)));
  el.hidden = seconds >= 120;
  if (!el.hidden) {
    const text = `${kDurExact(seconds)} to spare`;
    if (el.textContent !== text) el.textContent = text;
  }
}

function showChange(p: NonNullable<typeof R.noteParts>, j: Journey, f: FasterChange) {
  const [current, next] = j.parts.filter(isRide);
  const off = stopName(current.to), on = stopName(next.from);
  const badge = (ride: JourneyRide) => kBadge(ride.line, 'lg', modeOf(ride.line.category) !== 'train');
  const stop = (action: string, name: string) => h('div', 'change-stop', h('span', 'sr-only', action), nameSpan(name));
  const spare = h('span', 'change-spare');
  p.spare = spare;
  spare.setAttribute('aria-live', 'off');
  updateSpare(spare, f);
  const detail = h('div', 'change-detail', f.walkM ? h('span', 'change-walk', h('span', 'sr-only', 'Walk '), `${f.walkM} m`) : null, spare);
  if (!f.walkM && off === on) {
    p.title.replaceChildren(h('div', 'change-lines', badge(current), kIcon('right', 15), badge(next)), stop('Change at ', off), detail);
  } else {
    p.title.replaceChildren(badge(current), stop('Get off at ', off),
      kIcon(f.walkM ? 'walk' : 'down', 19), detail, badge(next), stop('Board at ', on));
  }
  p.body.replaceChildren(h('strong', null, h('span', 'sr-only', 'Arrive '), fmtTime(j.arr * 1000)), h('span', null, `${kDurExact(f.gain)} earlier`));
  p.go.textContent = 'Update route';
}

function showNote(o: Notice) {
  if (!R.note) {
    const go = Object.assign(h('button', 'pace-note-go', 'Update route'), { type: 'button' });
    const x = setA(Object.assign(h('button', 'pace-note-x'), {
      type: 'button',
      innerHTML: '<svg viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="2.4"'
        + ' stroke-linecap="round" aria-hidden="true"><path d="M2.5 2.5l9 9M11.5 2.5l-9 9" /></svg>',
    }), { 'aria-label': 'No, keep the route' });
    const ic = setA(h('span', 'set-ic', kIcon('refresh', 20)), { 'aria-hidden': 'true' });
    ic.style.setProperty('--c', 'var(--user-blue)');
    R.noteParts = { title: h('div', 'kj ride-title'), body: h('div', 'ride-summary'), go };
    R.note = setA(Object.assign(h('div', 'pace-note ride-note', ic, h('div', 'pace-note-text', R.noteParts.title, R.noteParts.body, go), x), { hidden: true }), { role: 'status' });
    go.addEventListener('click', accept);
    x.addEventListener('click', () => {
      if (R.offer?.opts.faster) declined.add(R.offer.opts.faster.key);
      else if (R.offer) dismissed.add(R.offer.key);
      hideNote();
    });
    document.body.appendChild(R.note);
  }
  const p = R.noteParts!, f = o.opts.faster;
  R.note.classList.toggle('faster-change', !!f);
  if (f) showChange(p, o.opts.best, f);
  else showVehicle(o, p);
  R.note.hidden = false;
  bodyCls.add('ride-note-on');
  document.body.style.setProperty('--ride-note-h', R.note.offsetHeight + 'px');
  clearInterval(R.noteTimer);
  R.noteTimer = setInterval(() => {
    if (!R.offer || R.offer.req !== journey.req || !journey.conn || Date.now() - R.offer.heldAt > 60000) hideNote();
    else if (R.offer.opts.faster) {
      if (!actionable(R.offer, transferPosition())) hideNote();
      else if (p.spare && nowMs() >= R.offer.opts.faster.exit * 1000) updateSpare(p.spare, R.offer.opts.faster);
    }
  }, o.opts.faster ? 1000 : 5000);
}
function showVehicle(o: Notice, p: NonNullable<typeof R.noteParts>) {
  p.spare = undefined;
  const j = o.opts.best, now = nowMs(), r0 = j.parts.find(isRide);
  const line = r0 ? r0.line : KANTE_LIVE.journeyLike(o.trip.line, o.trip.headsign), mode = MODE_NAME[modeOf(line.category)] || 'Vehicle', badge = kBadge(line);
  const arr = j.arr * 1000, dt = Math.round((arr - journeyEnd()) / 60000);
  const when = `Arrive ${fmtTime(arr)}${dt >= 1 ? ` (${dt} min later)` : dt <= -1 ? ` (${-dt} min earlier)` : ''}`;
  const ridesSig = (parts: (JourneyRide | JourneyWalk)[]) =>
    parts.filter(isRide).filter((s) => (liveMs(s.to, 'arr') || 0) > now - 60000).map((s) => `${lineKey(s.legs[0].line)}>${s.to.quay?.stationId}`).join(' ');
  const curRides = ridesOfConn(journey.conn!), legKeys = new Set(curRides.flatMap((s) => s.legs.map(tripKey)));
  const mine = curRides.find((s) => (liveMs(s.to, 'arr') || 0) > now - 60000);
  let title: (string | HTMLElement)[], body = `Update the route? ${when}`, go = 'Update route';
  if (legKeys.has(o.key)) [title, body] = [['Still on ', badge, '?'], `Update the route from here? ${when}`];
  else if (mine && ridesSig(j.parts) === ridesSig(journey.conn!.parts) && lineKey(mine.legs[0].line) === lineKey(o.trip.line)) {
    const at = o.trip.calls.find((c) => c.quay?.stationId === mine.from.quay?.stationId);
    const dep = at && KANTE_LIVE.liveDep(at), planDep = liveMs(mine.from, 'dep');
    const which = dep == null || planDep == null || Math.abs(dep * 1000 - planDep) < 30000 ? 'another' : dep * 1000 > planDep ? 'a later' : 'an earlier';
    [title, body, go] = [[`Looks like you're on ${which} `, badge], `Update the times? ${when}`, 'Update times'];
  } else title = [`Looks like you're on ${mode === 'Train' ? '' : mode.toLowerCase() + ' '}`, badge, ...(o.trip.headsign ? [' to ', nameSpan(o.trip.headsign)] : [])];
  p.title.replaceChildren(...title);
  p.body.textContent = body;
  p.go.textContent = go;
}
async function propose(trip: Trip, tripAt: number, m: RideMatch) {
  const key = tripKey(trip), req = journey.req, dest = journey.dest!;
  R.planning = true;
  const opts = await planOnboard(trip, tripAt, m, dest, journey.via).catch(() => null);
  R.planning = false;
  if (req !== journey.req || dest !== journey.dest || !isFollowing()) return;
  if (!opts || !sensible(opts.best, m, key)) return void failed.set(key, Date.now() + 120000);
  if (R.seen?.key !== key || dismissed.has(key) || R.named?.key !== key || Date.now() - R.named.at > 20000) return;
  showNote((R.offer = { key, trip, tripAt, req, dest, match: m, heldAt: Date.now(), opts }));
}
async function accept() {
  const o = R.offer;
  hideNote();
  if (!o || !sameOffer(o) || !KANTE || R.accepting) return;
  if ('route' in o) {
    const update = async () => {
      if (R.accepting || o.req !== journey.req || o.dest !== journey.dest) return;
      R.accepting = true;
      try {
        if ((!actionable(o, transferPosition()) || !await checkTransfer(true, o.opts.faster!.key)) && o.req === journey.req)
          showToast('That faster connection could not be confirmed. Keeping your route.', 5000);
      } finally { R.accepting = false; }
    };
    if (journey.via && viaDone()) {
      askViaDone(journey.via, () => o.req === journey.req && o.dest === journey.dest && isFollowing(), (gone) => { if (gone) void update(); });
    } else void update();
    return;
  }
  if (!viaDone(true)) return void take(o, false);
  askViaDone(journey.via!, () => sameOffer(o) && isFollowing(), (a) => void take(o, !!a));
}
async function take(o: RideOffer, gone: boolean) {
  if (!sameOffer(o) || R.accepting) return;
  if (gone) dropVia(false);
  Object.assign(R, { accepting: true, seen: null });
  let opts: JourneyOptions | null = null, down = false, trip = o.trip;
  try {
    let at = o.tripAt;
    const fresh = await KANTE.trip(trip.tripId, trip.serviceDate).catch(() => null);
    if (fresh) tripCache.set(o.key, { trip: (trip = fresh), at: (at = Date.now()) });
    try { opts = await planOnboard(trip, at, o.match, o.dest, journey.via); } catch { down = true; }
  } finally { R.accepting = false; }
  if (!sameOffer(o) || !isFollowing()) return;
  if (!opts || !sensible(opts.best, o.match, o.key)) {
    const r0 = opts?.best.parts.find(isRide);
    return showToast(down ? (developerMode() ? 'The Kante engine isn’t answering: route not changed' : 'Couldn’t update the route. Try again.')
      : `${lineLabel(r0 ? r0.line : KANTE_LIVE.journeyLike(trip.line))} no longer gets you there in time: route not changed`, 5000);
  }
  useRoute(opts, o.dest);
}
function useRoute(opts: JourneyOptions, dest: JourneyDest) {
  const id = ++journey.req;
  Object.assign(journey, { options: opts, tab: 'pt', list: false, more: null, query: { mode: 'dep', date: '', time: '' } });
  clearOpen();
  renderJourney(opts.best, dest.title);
  refineJourney(id);
  livePoll();
  if (viaLeftOut(opts)) sayViaLeftOut();
  else showToast('Route updated', 3000);
}
export function checkRide() {
  if (R.offer && !sameOffer(R.offer)) hideNote();
  if (!isFollowing() || !journey.conn || !journey.dest) return void ((R.seen = R.named = null), R.offer && hideNote());
  if (journey.dest !== R.forDest) {
    [dismissed, failed].forEach((m) => m.clear());
    Object.assign(R, { forDest: journey.dest, seen: null, named: null, fixesFrom: Math.max(recentFixList().at(-1)?.t || 0, R.lastFixAt + 1) });
    Object.assign(near, { cands: [], next: 0, idle: 0, hit: false, crowded: false, req: -1 });
  }
  const fixes = recentFixList().filter((f) => f.t >= R.fixesFrom), at = fixes.at(-1)?.t || 0;
  if (!at || at <= R.lastFixAt) return;
  R.lastFixAt = at;
  const now = nowMs(), fx = fixes.map((f) => ({ ...f, t: toNow(f.t) })), win = recentFixes(fx, now);
  if (!motion(win, now)) return void (R.seen = null);
  const planned = plannedCands(), local = decide(fx, planned, now);
  if ((local.kind === 'planned' && local.score < RIDE.rivalS) || local.kind === 'unsure') return void ((R.seen = null), R.offer && !R.offer.opts.faster && hideNote());
  if (!R.offer || R.offer.opts.faster) lookAround(win);
  const curRides = ridesOfConn(journey.conn), firstKeys = new Set(planned.map((c) => c.key)), legKeys = new Set(curRides.flatMap((s) => s.legs.map(tripKey)));
  const others = near.req === journey.req ? near.cands.filter((c) => !legKeys.has(c.key) || firstKeys.has(c.key)) : [];
  const d: RideDecision = near.crowded && near.req === journey.req ? { kind: 'unsure' } : decide(fx, [...planned, ...others], now);
  if (d.kind === 'unsure' || (d.kind === 'ride' && !dismissed.has(d.cand.key) && !((failed.get(d.cand.key) || 0) > Date.now()))) near.hit = true;
  const c = confirm(R.seen, d, at);
  R.seen = c.seen;
  if (d.kind === 'ride') R.named = { key: d.cand.key, at: Date.now() };
  if (d.kind === 'ride') clearTransfer();
  if (R.offer && d.kind === 'ride' && d.cand.key === R.offer.key) Object.assign(R.offer, { match: d.match, heldAt: Date.now() });
  if (!c.sure || d.kind !== 'ride' || R.offer || R.planning || R.accepting) return;
  const key = d.cand.key, had = tripCache.get(key), mine = curRides.find((s) => tripKey(s.legs[0]) === key);
  if (dismissed.has(key) || (failed.get(key) || 0) > Date.now() || !had || (mine && d.match.lastSeq < (mine.legs[0].to?.seq ?? 0))) return;
  void propose(had.trip, had.at, d.match);
}
const jBar = byId('jBar'), BAR = { pad: 6, lineY: 33, textY: 21, dot: 8, ball: 2.5, node: 4.2, inset: 4 };
const svgEl = <K extends keyof SVGElementTagNameMap>(tag: K, attrs: Record<string, string | number>) =>
  setA(document.createElementNS('http://www.w3.org/2000/svg', tag), attrs);
interface BarPart { a: number; b: number; min: number; w: number; x0: number; x1: number }
type BarRide = BarPart & { kind: 'ride'; label: string; ride: JourneyRide };
type BarSeg = BarRide | (BarPart & { kind: 'gap' });
function barLayout() {
  const t0 = journeyStart(), t1 = Math.max(journey.conn!.t1, journeyEnd()), W = jBar.clientWidth, L = W - 2 * BAR.pad, segs: BarSeg[] = [];
  let cursor = t0, rides = 0;
  const seg = (a: number, b: number, min: number) => ({ a, b, min, w: 0, x0: 0, x1: 0 });
  for (const s of ridesOfConn(journey.conn!)) {
    const a = Math.max(cursor, liveMs(s.from, 'dep')!), b = Math.max(a, liveMs(s.to, 'arr')!);
    if (a > cursor || rides) segs.push({ kind: 'gap', ...seg(cursor, a, rides ? 16 : 17) });
    segs.push({ kind: 'ride', ...seg(a, b, 26), label: lineLabel(s.line), ride: s });
    [cursor, rides] = [b, rides + 1];
  }
  if (t1 > cursor || !rides) segs.push({ kind: 'gap', ...seg(cursor, Math.max(cursor, t1), 17) });
  const sumMin = segs.reduce((s, g) => s + g.min, 0), fixed = new Set<BarSeg>(sumMin >= L ? segs : []);
  if (sumMin >= L) segs.forEach((g) => { g.min *= L / sumMin; });
  for (let pass = 0; pass < 4; pass++) {
    const freeMs = segs.reduce((s, g) => s + (fixed.has(g) ? 0 : g.b - g.a), 0), freePx = L - segs.reduce((s, g) => s + (fixed.has(g) ? g.min : 0), 0);
    segs.forEach((g) => { g.w = fixed.has(g) ? g.min : freeMs ? ((g.b - g.a) / freeMs) * freePx : freePx / segs.length; });
    const low = segs.filter((g) => !fixed.has(g) && g.w < g.min);
    if (!low.length) break;
    low.forEach((g) => fixed.add(g));
  }
  let px = BAR.pad;
  for (const g of segs) [g.x0, g.x1] = [px, (px += Math.max(0, g.w))];
  const lerpSeg = (v: number, f0: 'a' | 'x0', f1: 'b' | 'x1', t0k: 'a' | 'x0', t1k: 'b' | 'x1', empty: number, g = segs.find((s) => v <= s[f1]) || segs.at(-1)!) =>
    g[t0k] + (g[t1k] - g[t0k]) * (g[f1] > g[f0] ? Math.min(1, Math.max(0, (v - g[f0]) / (g[f1] - g[f0]))) : empty);
  return { segs, t0, t1, W, x: (t: number) => (t <= t0 ? BAR.pad : lerpSeg(t, 'a', 'b', 'x0', 'x1', 1)), tAt: (p: number) => lerpSeg(p, 'x0', 'x1', 'a', 'b', 0) };
}
function drawBarArt(g: SVGGElement, segs: BarSeg[]) {
  const first = segs[0], last = segs.at(-1)!, dot = (cx: number, r: number) => g.appendChild(svgEl('circle', { cx, cy: BAR.lineY, r, fill: 'currentColor' }));
  for (const s of segs) {
    if (s.kind === 'ride') {
      const xa = s === first ? s.x0 : s.x0 + BAR.inset, xb = Math.max(xa, s === last ? s.x1 : s.x1 - BAR.inset), color = lineColor(s.ride.line);
      const line = svgEl('line', { x1: xa, y1: BAR.lineY, x2: xb, y2: BAR.lineY, 'stroke-width': followsRide(s.ride) ? 7 : 5, 'stroke-linecap': 'round' });
      [['--line-day', color.line], ['--line-night', color.dline]].forEach(([k, v]) => line.style.setProperty(k, v));
      g.appendChild(line);
      if (s !== first) dot(xa, BAR.node);
      if (s !== last) dot(xb, BAR.node);
    } else {
      const xa = s.x0 + (s === first ? 10 : 6), xb = s.x1 - (s === last ? 10 : 6), n = Math.max(1, Math.floor(Math.max(0, xb - xa) / BAR.dot) + 1);
      for (let k = 0, start = (xa + xb) / 2 - ((n - 1) * BAR.dot) / 2; k < n; k++) dot(start + k * BAR.dot, BAR.ball);
    }
  }
  g.appendChild(svgEl('circle', { cx: first.x0, cy: BAR.lineY, r: 3.6, class: 'j-bar-start', 'stroke-width': 2, stroke: 'currentColor' }));
  dot(last.x1, BAR.node);
}
let barDrawn: { key: string; svg: SVGSVGElement; ahead: SVGRectElement; done: SVGRectElement; names: [SVGTextElement, number][]; now: SVGCircleElement[] } | null = null;
export function renderBar() {
  if (!journey.conn || !jBar.clientWidth) {
    barDrawn = null;
    return jBar.replaceChildren();
  }
  const geo = barLayout(), pt = progressTime(), now = pt.t, H = jBar.clientHeight;
  const live = pt.gps ? now < geo.t1 : now > geo.t0 && now < geo.t1, nx = now <= geo.t0 ? 0 : now >= geo.t1 ? geo.W : geo.x(now);
  const key = [geo.W, H, document.fonts?.status || '', ...geo.segs.map((s) =>
    `${s.kind} ${s.x0} ${s.x1}` + (s.kind === 'ride' ? ` ${s.label} ${lineColor(s.ride.line).bg} ${followsRide(s.ride)}` : ''))].join('|');
  if (!barDrawn || barDrawn.key !== key || !barDrawn.svg.isConnected) {
    const svg = svgEl('svg', { viewBox: `0 0 ${geo.W} ${H}`, 'aria-hidden': 'true' }), defs = svgEl('defs', {});
    const [ahead, done] = (['jBarAhead', 'jBarDone'] as const).map((id) =>
      defs.appendChild(svgEl('clipPath', { id })).appendChild(svgEl('rect', { y: -10, height: 80 })));
    const aheadArt = svgEl('g', { 'clip-path': 'url(#jBarAhead)' }), doneArt = svgEl('g', { 'clip-path': 'url(#jBarDone)', opacity: '.32' });
    svg.append(defs, doneArt, aheadArt);
    jBar.replaceChildren(svg);
    [aheadArt, doneArt].forEach((art) => drawBarArt(art, geo.segs));
    const names = geo.segs.flatMap((s, i): [SVGTextElement, number][] => {
      if (s.kind !== 'ride') return [];
      const text = Object.assign(svgEl('text', { x: (s.x0 + s.x1) / 2, y: BAR.textY, 'text-anchor': 'middle', fill: 'currentColor' }), { textContent: s.label });
      svg.appendChild(text);
      return text.getComputedTextLength() > s.x1 - s.x0 + 8 ? (text.remove(), []) : [[text, i]];
    });
    barDrawn = { key, svg, ahead, done, names, now: [] };
  }
  const d = barDrawn;
  setA(d.ahead, { x: nx, width: Math.max(0, geo.W + 10 - nx) });
  setA(d.done, { x: -10, width: Math.max(0, nx + 10) });
  for (const [text, i] of d.names) setA(text, { opacity: now >= geo.segs[i].b ? '.32' : '1' });
  if (live && !d.now.length) {
    d.now = [svgEl('circle', { cy: BAR.lineY, r: 9, opacity: '.18', class: 'j-bar-halo' }), svgEl('circle', { cy: BAR.lineY, r: 5, class: 'j-bar-now', 'stroke-width': 2.5 })];
    d.svg.append(...d.now);
  } else if (!live && d.now.length) {
    d.now.forEach((c) => c.remove());
    d.now = [];
  }
  for (const c of d.now) setA(c, { cx: nx });
}
export function updateProgress() {
  if (!journey.conn) return;
  for (const fn of [trackJourney, checkRide, checkTransfer, renderBar, renderLive]) fn();
  if (!journey.steps.length) return;
  redrawRoute();
  updateNowMarker();
}
let gpsPolling = false;
function tick() {
  updateProgress();
  refreshList();
  if (!journey.conn || gpsPolling || fixAge() < 25000 || !tripLive() || !window.isSecureContext || !navigator.geolocation) return;
  gpsPolling = true;
  navigator.geolocation.getCurrentPosition((pos) => {
    gpsPolling = false;
    onPosition(pos);
  }, () => { gpsPolling = false; }, { enableHighAccuracy: true, maximumAge: 10000, timeout: 15000 });
}
export function updatePillTimes() {
  const live = journeyEnd(), el = byId('jArr');
  el.textContent = fmtTime(live);
  el.classList.toggle('late', live - journey.conn!.t1 >= 60000);
}
function paceOf(s: SharedOptions | undefined): RoutingOptions | null {
  if (!s) return null;
  const pace: RoutingOptions = { ...KanteJourney.options() }, num = (v: unknown, lo: number, hi: number) => typeof v === 'number' && Number.isFinite(v) && v >= lo && v <= hi;
  let any = false;
  for (const [k, lo, hi, rnd] of [['walkSpeed', 0.3, 3, false], ['maxWalkMin', 1, 180, true], ['transferMarginS', 0, 1800, true]] as const)
    if (num(s[k], lo, hi)) [pace[k], any] = [rnd ? Math.round(s[k] as number) : (s[k] as number), true];
  const modes = Array.isArray(s.modes) ? (s.modes as unknown[]).map((m) => (typeof m === 'number' ? m : engineMode(String(m)))) : null;
  if (modes?.length && modes.every((m) => m > 0)) [pace.modes, any] = [modes, true];
  else if (!modes?.length) delete pace.modes;
  return any ? pace : null;
}
export function renderJourney(conn: Journey, destTitle: string) {
  stopFollowing();
  const sh = journey.shared, theirs = journey.options?.shared;
  if (sh && !makesRides(ridesOf(conn), sh.rides) && !(sh.core && makesRides(ridesOf(conn), sh.core))) journey.shared = null;
  if (!journey.shared && !(theirs && ridesOf(theirs) === ridesOf(conn))) journey.sharedBySender = null;
  Object.assign(journey, { conn, steps: buildSteps(conn, destTitle), platKey: platSig(), step: 0, overview: true });
  rowTimesInto(conn, journey.steps);
  Object.assign(tracking, { track: null, autoStep: 0 });
  Object.assign(sheet, { focus: null, msg: '', retry: false });
  byId('jDep').textContent = fmtTime(journeyStart());
  for (const fn of [updatePillTimes, trackJourney, renderBar, renderSheet, () => redrawRoute(true), vehUpdate, updateNowMarker, refreshRouteHighlight]) fn();
  if (!followCamOn() && !vehicleFollowing()) fitJourney();
  journeyShown();
}
export function goToStep(i: number, auto?: boolean, keepCamera?: boolean) {
  if (!journey.steps.length) return;
  if (!auto) {
    tracking.userPickedAt = nowMs();
    pauseFollowCam();
    if (!keepCamera) stopFollowing();
    stepLayer.open();
  }
  Object.assign(journey, { step: Math.min(journey.steps.length - 1, Math.max(0, i)), overview: false });
  sheet.focus = null;
  refreshRouteHighlight();
  if (!followCamOn() && !keepCamera && !vehicleFollowing()) fitStep(journey.step);
  if (!auto && sheetDetent === 'full') setDetent('mid');
  renderSheet();
  if (!auto && !keepCamera) {
    const head = jHead.querySelector<HTMLElement>('h1, h2, [role="heading"], .jhead-times b') || jHandle;
    focusOn(sheetDetent === 'low' ? head : jBody.querySelector<HTMLElement>('.overview-btn'), journeyEl);
  }
}
export function mapPadding() {
  if (bodyCls.contains('home-open')) return { top: 0, bottom: 0, left: 0, right: 0, ...map.getPadding() };
  const hgt = window.innerHeight, top = Math.max(56, topUiBottom()) + 40;
  const covered = bodyCls.contains('journey-mode') ? Math.max(0, hgt - sheet.y) : placeView.covered;
  const bottom = Math.max(40, Math.min(covered + 64, hgt - top - 76)), side = window.innerWidth >= 700 && (covered || placeView.side) ? 444 : 48;
  return { top, bottom: Math.max(side > 48 ? 40 : bottom, mapBarSpace() + 12), left: side, right: 48 };
}
export function fitCoords(coords: LngLat[], maxZoom = 17) {
  if (coords.length) map.fitBounds(coords.reduce((bb, c) => bb.extend(c), new maplibregl.LngLatBounds(coords[0], coords[0])),
    { padding: mapPadding(), absolutePadding: true, maxZoom, bearing: 0, pitch: 0, duration: 700 });
}
export function fitJourney() {
  const steps = journey.steps, all = steps.flatMap(stepCoords);
  requestAnimationFrame(() => { if (journey.steps === steps && journey.overview && !sheet.focus) fitCoords(all, steps.some((st) => st.type === 'ride') ? 15.5 : 17); });
}
export const fitStep = (i: number) => ((st) => st && fitCoords(stepCoords(st), st.type === 'ride' ? 15.5 : 17))(journey.steps[i]);
function timetableMessage(meta: Meta | null) {
  const day = (d: string) => dayLabel(fromSwiss(d, '12:00')).replace(/^(Today|Tomorrow|Yesterday)$/, (w) => w.toLowerCase());
  const asked = journey.query.date || swissDate(nowMs()), what = `The timetable for ${day(asked)} isn't available`;
  return meta?.validTo && asked > meta.validTo ? `${what} yet — it covers trips until ${day(meta.validTo)}.`
    : meta?.validFrom && asked < meta.validFrom ? `${what} — it covers trips from ${day(meta.validFrom)}.` : `${what}.`;
}
function showPlanFail(msg: string, retry: boolean, restore?: boolean, allowCopy = false) {
  Object.assign(sheet, { msg, retry });
  renderSheet();
  if (sheetDetent !== 'low' && (!allowCopy || !jBody.querySelector('.jcopy'))) placeSheet('low', true);
  if (restore && !retry) restored(false, true);
}
let askedStartFor: JourneyDest | null = null;
export async function startJourney(r: JourneyDest, keepQuery?: boolean, origin?: JourneyOrigin, shared?: SharedJourney, restore?: boolean) {
  const id = ++journey.req, stale = () => id !== journey.req;
  const setMsg = (msg: string, retry = false) => {
    Object.assign(sheet, { msg, retry });
    renderSheet();
  };
  closeLine();
  stopFollowing();
  const prevOrigin = keepQuery ? journey.origin : null, centre = map.getCenter().toArray() as LngLat;
  const centreNow = !origin && !prevOrigin && !searchState.tripStart && !userLngLat;
  const noPlace = map.getZoom() < 11 || (openedOnFallback && !viewChosenYet()) || distM(centre, r.lngLat) < 200, waitFix = centreNow && fixComing();
  const asking = !waitFix && !origin && !searchState.tripStart && !userLngLat && ((centreNow && noPlace) || askedStartFor === r);
  const pickedOrigin = waitFix || asking ? null : origin || planOrigin(prevOrigin, searchState.tripStart, userLngLat, () => centre);
  Object.assign(journey, {
    dest: r, ...(keepQuery ? {} : { query: { mode: 'dep', date: '', time: '' } }), shared: (!restore && shared) || null,
    sharedBySender: null, conn: null, steps: [], options: null, list: false, more: null,
    origin: pickedOrigin, from: pickedOrigin ? pickedOrigin.label : waitFix ? 'Your location' : '',
  });
  SLOTS.render('journey.started', (fn) => fn(r));
  if (!restore) {
    restoreDropped();
    plannedTo(r.title);
  }
  const wasOpen = bodyCls.contains('journey-mode'), following = bodyCls.contains('following');
  [sheet.focus, tracking.track] = [null, null];
  for (const fn of [planOpened, updateWhenChip, clearOpen, refreshOverlays, () => SLOTS.render('journey.changed', (f) => f()), () => setPlanOpen(true),
    () => bodyCls.add('journey-mode'), () => setMenu(false), placeUserDot]) fn();
  jBar.innerHTML = '';
  byId('jDep').textContent = byId('jArr').textContent = '--:--';
  setMsg('Finding a connection…');
  const showResults = !!shared || (!!journey.origin && !restore && !following);
  if (!wasOpen) openSheet(showResults ? 'mid' : 'low');
  else if (sheetDetent === 'full' && overSearch()) placeSheet('low', true);
  else if (showResults && sheetDetent === 'low') placeSheet('mid', true);
  [vehMarker, nowMarker].forEach((m) => m.remove());
  setRoute([]);
  if (!keepQuery) flyTo(r.lngLat, 14);
  [journey.progressTimer, journey.liveTimer].forEach(clearInterval);
  Object.assign(journey, { progressTimer: setInterval(tick, 5000), liveTimer: setInterval(livePoll, 30000) });
  vehStop();
  if (waitFix) {
    setMsg('Finding where you are…');
    inputs.from.placeholder = 'Your location';
    await whenLocated(5000);
    if (stale()) return;
    journey.origin = userLngLat ? { ll: userLngLat, label: 'Your location' } : noPlace ? null : { ll: centre, label: 'Map centre' };
    if (!userLngLat) inputs.from.placeholder = 'Map centre';
    journey.from = journey.origin ? journey.origin.label : '';
    if (journey.origin) {
      planOpened();
      setMsg('Finding a connection…');
    }
  }
  if (!journey.origin) {
    const first = askedStartFor !== r;
    askedStartFor = r;
    setMsg('Where are you starting from? Pick a start above, or turn on location.');
    inputs.from.placeholder = 'Where from?';
    if (first) {
      if (keepQuery) flyTo(r.lngLat, Math.max(map.getZoom(), 14));
      uncoverSearch();
      inputs.from.focus();
      const off = onFix(() => setTimeout(() => {
        if (askedStartFor !== r || journey.dest !== r || journey.conn) return off();
        if (userLngLat) {
          off();
          void startJourney(r, true);
        }
      }, 0));
    }
    return;
  }
  askedStartFor = null;
  if (journey.via && !KANTE.ok()) {
    await KANTE.ready(true);
    if (stale()) return;
  }
  const noVia = !!journey.via && KANTE.ok() && (!KANTE.has('via') || !(KANTE.has('via_place') || !!journey.via.kanteId?.startsWith('st:')));
  if (noVia) showToast("Via stops aren't available right now");
  const from = journey.origin.ll, asked = journey.origin.query || journey.query, via = noVia ? null : journey.via;
  try {
    startPlatforms();
    const planned = KanteJourney.plans(from, r, asked, shared && { rides: shared.rides, core: shared.core }, via);
    warmStations(via ? [from, via.lngLat, r.lngLat] : [from, r.lngLat], asked.date);
    let opts = await planned;
    if (stale()) return;
    if (shared && !opts?.shared) {
      const own = opts, dir = shared.mode === 'arr' ? 'earlier' : 'later', pace = paceOf(shared.options);
      const tries: [number, RoutingOptions?][] = [...(shared.rides ? [[0], [20], [60]] as [number][] : []), ...(pace ? [[0, pace], [30, pace]] as [number, RoutingOptions][] : [])];
      for (const [shift, routing] of tries) {
        const query = sharedQuery(shared, shift), already = !shift && !routing && (!restore || JSON.stringify(query) === JSON.stringify(journey.query));
        const again = already ? own : await KanteJourney.plans(from, r, query, { rides: shared.rides, core: shared.core, options: routing }, via)
          .catch((e) => {
            if (noTimetable(e)) return null;
            throw e;
          });
        if (stale()) return;
        if (again && !again.shared && again[dir]) await KanteJourney.more(again, dir);
        if (stale()) return;
        const found = again?.shared;
        if (!again || !found) continue;
        journey.sharedBySender = (routing && shared.options) || null;
        if (!routing) {
          [opts, journey.query] = [again, query];
          updateWhenChip();
        } else {
          const isWalk = found === again.walk;
          opts = own
            ? { ...own, best: found, shared: found, walk: isWalk ? found : own.walk, list: isWalk ? own.list : [...own.list, found].sort((a, b) => a.dep - b.dep) }
            : { ...again, list: isWalk ? [] : [found], walk: isWalk ? found : null, earlier: false, later: false };
        }
        break;
      }
    }
    if (viaLeftOut(opts)) sayViaLeftOut();
    if (!opts) {
      const day = journey.query.date || swissDate(nowMs()), meta = await KANTE.ready(true).catch(() => null);
      if (stale()) return;
      const outOfRange = !!(meta && ((meta.validFrom && day < meta.validFrom) || (meta.validTo && day > meta.validTo)));
      return showPlanFail(outOfRange ? timetableMessage(meta) : 'No public transport connection found for this trip.', false, restore);
    }
    journey.options = opts;
    const found = !!(shared && opts.shared), selected = shared && !restore ? opts.shared : found ? opts.shared : opts.best;
    if (!selected) return setMsg('The shared connection is no longer offered.');
    const nowFollowing = bodyCls.contains('following');
    Object.assign(journey, { tab: selected === opts.walk ? 'walk' : 'pt', list: !found && !(shared && !restore) && optionCount() > 1 && !nowFollowing });
    if (sheetDetent === 'low' && (!showResults || innerHeight < 520) && (journey.list || (!restore && !shared && !nowFollowing)))
      placeSheet(overSearch() ? 'full' : 'mid', true);
    renderJourney(selected, r.title);
    if (restore) restored(found);
    refineJourney(id);
    livePoll();
  } catch (e) {
    if (stale()) return;
    const why = engineFailure(e), days = noTimetable(e), ours = !days && !why && !KANTE?.failure(e);
    if (ours) console.error('Planning the journey failed:', e);
    const meta = days ? await KANTE.ready(true) : null;
    if (stale()) return;
    const msg = days ? timetableMessage(meta) : why ? engineMessage(why, 'Journeys')
      : ours ? 'Something went wrong while looking for connections.' : 'No public transport connection found for this trip.';
    showPlanFail(msg, why !== 'off' && !days, restore, true);
  }
}
export function retryJourney() {
  if (!journey.dest) return;
  const want = restoring();
  void startJourney(journey.dest, true, journey.origin || undefined, want || journey.shared || undefined, !!want);
}
export function start() {
  if (window.ResizeObserver) new ResizeObserver(() => renderBar()).observe(jBar);
  addEventListener('online', () => { if (sheet.retry && sheet.msg && journey.dest && !journey.conn) retryJourney(); });
  jBar.addEventListener('click', (e) => {
    if (!journey.conn || !journey.steps.length) return;
    const geo = barLayout(), x = e.clientX - jBar.getBoundingClientRect().left, zone = barTargets(geo.segs, geo.W).find((z) => x < z.hi);
    if (zone?.kind === 'ride') {
      const rides = zone.parts.map((i) => geo.segs[i] as BarRide), now = progressTime().t;
      const seg = rides.find((s) => followsRide(s.ride)) || rides.find((s) => s.b > now) || rides.at(-1)!;
      const k = journey.steps.findIndex((st) => st.type === 'ride' && st.s === seg.ride);
      if (k >= 0) return toggleRide(k);
    }
    const t = geo.tAt(x), i = journey.steps.reduce((best, st, k) => (st.t0 != null && st.t0 <= t ? k : best), 0);
    goToStep(t >= geo.t1 - 1000 ? journey.steps.length - 1 : i);
  });
}
