import * as maplibregl from 'maplibre-gl';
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
import { buildSteps, dayLabel, fmtTime, isRide, journeyEnd, journeyStart, lineLabel, liveMs, modeOf, stepCoords, type JourneyRideStep } from './journey-steps.ts';
import { nowMarker, placeUserDot, progressTime, stopKms, trackJourney, tripLive, updateNowMarker, vehMarker } from './tracking.ts';
import { refineJourney, rowTimesInto } from './routing.ts';
import { livePoll, platSig } from './live-engine.ts';
import { MODE_NAME, h, kBadge, kIcon, openDirs, openStops, openWays, openSheet, overSearch, placeSheet, setDetent, sheetDetent, uncoverSearch } from './sheet.ts';
import { journey, placeView, planOrigin, searchState, sheet, tracking, type JourneyDest, type JourneyOrigin } from './state.ts';
import { map, openedOnFallback } from './map.ts';
import { refreshOverlays } from './overlays.ts';
import { setMenu } from './menu.ts';
import { mapBarSpace } from './map-bar.ts';
import { SLOTS } from '../extensions/slots.ts';
import { setPlanOpen, topUiBottom } from './trip-ends.ts';
import { inputs } from './search.ts';
import { engineFailure, engineMessage, startPlatforms } from './platforms.ts';
import { warmStations } from './station-walk.ts';
import { jBody, jHandle, jHead, journeyEl, refreshRouteHighlight, setRoute } from './journey-map.ts';
import { focusOn } from '../announce.ts';
import { redrawRoute, renderLive } from './live-line.ts';
import { vehStop, vehUpdate } from './live-vehicles.ts';
import { optionCount, refreshList, renderSheet } from './sheet-content.ts';
import { updateWhenChip } from './time-picker.ts';
import { followCamOn, pauseFollowCam } from './follow-cam.ts';
import { closeLine, followsRide, stopFollowing, toggleRide, vehicleFollowing } from './vehicle-follow.ts';
import { barTargets } from './bar-targets.ts';
import { journeyShown, planOpened, restoreDropped, restored, restoring, stepLayer } from './journey-nav.ts';
import { nowMs, toNow } from '../now.ts';
import { fromSwiss, swissDate } from '../swiss-time.ts';
import type { Meta } from '../gen/kante/v1/engine_pb.js';
import { plannedTo } from './trip-reminders.ts';

export const tripKey = (x: { tripId: string; serviceDate: string }) => `${x.tripId}|${x.serviceDate}`;
export const lineKey = (l: Line | null | undefined) => `${l?.mode}|${l?.category}|${l?.name}`;
export const tripCache = new Map<string, { trip: Trip; at: number }>();
const tripIsLive = (t: Trip) => KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(t));
const clearOpen = () => { openDirs.clear(); openStops.clear(); openWays.clear(); };
const ridesOfConn = (c: Journey) => c.parts.filter(isRide);

async function tripOf(v: { tripId: string; serviceDate: string }): Promise<Trip | null> {
  const k = tripKey(v), had = tripCache.get(k);
  if (had && Date.now() - had.at <= 60000) return had.trip;
  if (!KANTE) return null;
  const trip = await KANTE.trip(v.tripId, v.serviceDate).catch(() => null);
  if (trip) {
    tripCache.set(k, { trip, at: Date.now() });
    while (tripCache.size > 30) tripCache.delete(tripCache.keys().next().value!);
  }
  return trip;
}
export function candidateOf(trip: Trip): RideCandidate | null {
  const calls = trip.calls || [];
  if (calls.length < 2 || trip.cancelled) return null;
  const way = lls(trip.path), useWay = trip.pathAt.length === calls.length && way.length > 1;
  const path = useWay ? way : calls.map((c) => ll(c.quay?.pos)), cum = cumKm(path);
  const kms = useWay ? trip.pathAt.map((i) => cum[Math.min(i, cum.length - 1)]) : cum;
  const stops = calls.flatMap((c, i) => (c.skipped ? [] : [{ seq: c.seq, km: kms[i], arr: c.arr ?? null, dep: c.dep ?? null }]));
  return { key: tripKey(trip), line: lineKey(trip.line), live: tripIsLive(trip), path, stops };
}
function toHop(p: LngLat, a: LngLat, b: LngLat, path?: string) {
  let cs: LngLat[] = [a, b];
  if (path) {
    try {
      const d = KANTE_LIVE.decodePolyline(path);
      if (d.length > 1) cs = d;
    } catch { /* straight */ }
  }
  return projectOnto(cs, cumKm(cs), p)?.d ?? Infinity;
}
const angleDiff = (a: number, b: number) => {
  const d = Math.abs(((a - b) % 360 + 360) % 360);
  return Math.min(d, 360 - d);
};
interface NearTrips { trips: { trip: Trip; at: number }[]; crowded: boolean; missing: number }
export async function nearTrips(
  here: LngLat, heading: number | null, half: number, max: number, wide?: { wayM: number; dest: LngLat | null },
): Promise<NearTrips | null> {
  if (!KANTE?.base || !KANTE.ok()) return null;
  const res = await KANTE.vehicles(KANTE_LIVE.bboxOf(boxAround(here, half))).catch(() => null);
  if (!res) return null;
  const toward = heading ?? (wide?.dest ? bearingDeg(here, wide.dest) : null);
  const picks = (res.vehicles || []).filter((v) => !v.extra).map((v) => {
    const from = ll(v.from), to = ll(v.to), onTo = v.onward ? ll(v.onward.to) : null;
    const d = Math.min(
      toHop(here, from, to, v.way?.path),
      onTo ? toHop(here, to, onTo, v.onward?.way?.path) : Infinity,
      v.behind ? toHop(here, from, from, v.behind.path) : Infinity,
      v.point ? distM(here, ll(v.point)) : Infinity,
    );
    const standing = from[0] === to[0] && from[1] === to[1];
    const hd = v.heading != null ? v.heading : standing ? (onTo ? bearingDeg(to, onTo) : null) : bearingDeg(from, to);
    return { v, d, hd };
  }).filter((x) => (wide ? x.d <= wide.wayM : x.d <= 400 && (heading == null || x.hd == null || angleDiff(x.hd, heading) <= 100)))
    .map((x) => {
      const away = wide && x.hd != null && toward != null ? 300 * (1 - Math.cos(angleDiff(x.hd, toward) * Math.PI / 180)) : 0;
      return { ...x, rank: x.d + (wide ? away + 0.25 * distM(here, ll(x.v.point || x.v.from)) : 0) };
    }).sort((p, q) => p.rank - q.rank);
  const now = Date.now();
  for (const [k, t] of tripCache) if (now - t.at > 60000) tripCache.delete(k);
  const got = await Promise.all(picks.slice(0, max).map(async ({ v }) => {
    const trip = await tripOf(v);
    return trip ? { trip, at: tripCache.get(tripKey(v))?.at ?? Date.now() } : null;
  }));
  const trips = got.filter((x): x is { trip: Trip; at: number } => !!x);
  return { trips, crowded: picks.filter((x) => x.d <= 150).length > max, missing: got.length - trips.length };
}

const { decide, confirm, headingOf, motion, recentFixes } = RIDE_DETECT;
const secs = (ms: number | null | undefined) => (ms == null ? null : ms / 1000);
interface RideOffer { key: string; trip: Trip; tripAt: number; req: number; dest: JourneyDest; match: RideMatch; heldAt: number; opts: JourneyOptions }

let lastFixAt = 0, fixesFrom = 0, planning = false, accepting = false, noteTimer = 0;
let seen: RideSeen | null = null, forDest: JourneyDest | null = null, named: { key: string; at: number } | null = null;
let offer: RideOffer | null = null, note: HTMLElement | null = null;
let noteParts: { title: HTMLElement; body: HTMLElement; go: HTMLButtonElement } | null = null;
const dismissed = new Set<string>(), failed = new Map<string, number>();
const near = { cands: [] as RideCandidate[], busy: false, next: 0, idle: 0, hit: false, crowded: false, req: -1 };
const isFollowing = () => !!journey.conn && !!journey.dest && !journey.list && tripLive() && gpsOn()
  && !tracking.track?.arrived && !(searchState.tripStart && !tracking.track?.onRoute);

function plannedCands(): RideCandidate[] {
  return journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride').flatMap((st) => {
    const kms = stopKms(st), list = st.s.stops;
    const stops = (st.stopIdx || [])
      .map((k, m) => ({ seq: list[k].seq, km: kms[m], arr: secs(liveMs(list[k], 'arr')), dep: secs(liveMs(list[k], 'dep')) }))
      .filter((s) => s.km != null);
    if (st.path.length < 2 || stops.length < 2) return [];
    const live = st.s.live.some((k) => !!k.trip && tripIsLive(k.trip));
    return [{ key: tripKey(st.s.legs[0]), line: lineKey(st.s.legs[0].line), planned: true, live, path: st.path, stops }];
  });
}
async function lookAround(win: RideFix[]) {
  if (near.busy || Date.now() < near.next || document.hidden || !KANTE?.base || !KANTE.ok()) return;
  const req = journey.req, z = win[win.length - 1];
  if (near.req === req) near.idle = near.hit ? 0 : near.idle + 1;
  near.hit = false;
  near.busy = true;
  const res = await nearTrips(z.ll, headingOf(win), Math.min(3000, Math.max(900, (speedOf(win) ?? 0) * 120)), 6);
  near.busy = false;
  if (req !== journey.req) return;
  near.next = Date.now() + 20000 * (1 + Math.min(2, near.idle));
  if (!res) return void (near.req = -1);
  near.cands = res.trips.map((t) => candidateOf(t.trip)).filter((c): c is RideCandidate => !!c);
  near.crowded = res.crowded || !!res.missing || near.cands.length !== res.trips.length;
  near.req = req;
}
function sensible(j: Journey, m: RideMatch, key: string) {
  if (j.arr * 1000 > Math.max(journeyEnd(), nowMs()) + 30 * 60000) return false;
  const rides = ridesOfConn(j), first = rides[0];
  if (!first) return false;
  if (ridesOfConn(journey.conn!).some((s) => s.legs.some((l) => tripKey(l) === key))) return true;
  const at = (c: StopCall): LngLat => ll(c.quay?.pos), was = at(first.from), leg = first.legs[0];
  return !(rides.length > 1 && first.legs.length === 1 && (m.nextSeq == null || (leg.to?.seq ?? 0) <= m.nextSeq)
    && rides[1].stops.some((c) => distM(at(c), was) < 200));
}
function hideNote() {
  offer = null;
  clearInterval(noteTimer);
  if (!note) return;
  note.hidden = true;
  document.body.classList.remove('ride-note-on');
}
function showNote(o: RideOffer) {
  if (!note) {
    const go = Object.assign(h('button', 'pace-note-go', 'Update route'), { type: 'button' });
    const x = Object.assign(h('button', 'pace-note-x'), { type: 'button' });
    x.setAttribute('aria-label', 'No, keep the route');
    x.innerHTML = '<svg viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="2.4"'
      + ' stroke-linecap="round" aria-hidden="true"><path d="M2.5 2.5l9 9M11.5 2.5l-9 9" /></svg>';
    const ic = h('span', 'set-ic', kIcon('refresh', 20));
    ic.style.setProperty('--c', 'var(--user-blue)');
    ic.setAttribute('aria-hidden', 'true');
    noteParts = { title: h('b'), body: h('span'), go };
    note = h('div', 'pace-note ride-note', ic, h('div', 'pace-note-text', noteParts.title, noteParts.body, go), x);
    note.setAttribute('role', 'status');
    note.hidden = true;
    go.addEventListener('click', accept);
    x.addEventListener('click', () => {
      if (offer) dismissed.add(offer.key);
      hideNote();
    });
    document.body.appendChild(note);
  }
  const j = o.opts.best, now = nowMs(), r0 = j.parts.find(isRide);
  const line = r0 ? r0.line : KANTE_LIVE.journeyLike(o.trip.line, o.trip.headsign);
  const mode = MODE_NAME[modeOf(line.category)] || 'Vehicle', badge = kBadge(line);
  const arr = j.arr * 1000, dt = Math.round((arr - journeyEnd()) / 60000);
  const when = `Arrive ${fmtTime(arr)}${dt >= 1 ? ` (${dt} min later)` : dt <= -1 ? ` (${-dt} min earlier)` : ''}`;
  const ridesSig = (parts: (JourneyRide | JourneyWalk)[]) => parts.filter(isRide)
    .filter((s) => (liveMs(s.to, 'arr') || 0) > now - 60000)
    .map((s) => `${lineKey(s.legs[0].line)}>${s.to.quay?.stationId}`).join(' ');
  const curRides = ridesOfConn(journey.conn!), legKeys = new Set(curRides.flatMap((s) => s.legs.map(tripKey)));
  const mine = curRides.find((s) => (liveMs(s.to, 'arr') || 0) > now - 60000);
  let title: (string | HTMLElement)[], body = `Update the route? ${when}`, go = 'Update route';
  if (legKeys.has(o.key)) {
    title = ['Still on ', badge, '?'];
    body = `Update the route from here? ${when}`;
  } else if (mine && ridesSig(j.parts) === ridesSig(journey.conn!.parts) && lineKey(mine.legs[0].line) === lineKey(o.trip.line)) {
    const at = o.trip.calls.find((c) => c.quay?.stationId === mine.from.quay?.stationId);
    const dep = at && KANTE_LIVE.liveDep(at), planDep = liveMs(mine.from, 'dep');
    const which = dep == null || planDep == null || Math.abs(dep * 1000 - planDep) < 30000 ? 'another' : dep * 1000 > planDep ? 'a later' : 'an earlier';
    title = [`Looks like you're on ${which} `, badge];
    body = `Update the times? ${when}`;
    go = 'Update times';
  } else {
    title = [`Looks like you're on ${mode === 'Train' ? '' : mode.toLowerCase() + ' '}`, badge, o.trip.headsign ? ` to ${o.trip.headsign}` : ''];
  }
  noteParts!.title.replaceChildren(...title);
  noteParts!.body.textContent = body;
  noteParts!.go.textContent = go;
  note.hidden = false;
  document.body.classList.add('ride-note-on');
  document.body.style.setProperty('--ride-note-h', note.offsetHeight + 'px');
  clearInterval(noteTimer);
  noteTimer = setInterval(() => { if (!offer || offer.req !== journey.req || !journey.conn || Date.now() - offer.heldAt > 60000) hideNote(); }, 5000);
}
async function propose(trip: Trip, tripAt: number, m: RideMatch) {
  const key = tripKey(trip), req = journey.req, dest = journey.dest!;
  planning = true;
  const opts = await KanteJourney.onboard(trip, tripAt, m.lastSeq, m.nextSeq, dest, nowMs() / 1000).catch(() => null);
  planning = false;
  if (req !== journey.req || dest !== journey.dest || !isFollowing()) return;
  if (!opts || !sensible(opts.best, m, key)) return void failed.set(key, Date.now() + 120000);
  if (!seen || seen.key !== key || dismissed.has(key) || !named || named.key !== key || Date.now() - named.at > 20000) return;
  offer = { key, trip, tripAt, req, dest, match: m, heldAt: Date.now(), opts };
  showNote(offer);
}
async function accept() {
  const o = offer;
  hideNote();
  if (!o || o.req !== journey.req || o.dest !== journey.dest || !KANTE || accepting) return;
  accepting = true;
  seen = null;
  let opts: JourneyOptions | null = null, down = false, trip = o.trip;
  try {
    let at = o.tripAt;
    const fresh = await KANTE.trip(trip.tripId, trip.serviceDate).catch(() => null);
    if (fresh) {
      trip = fresh;
      at = Date.now();
      tripCache.set(o.key, { trip, at });
    }
    try { opts = await KanteJourney.onboard(trip, at, o.match.lastSeq, o.match.nextSeq, o.dest, nowMs() / 1000); } catch { down = true; }
  } finally { accepting = false; }
  if (o.req !== journey.req || o.dest !== journey.dest || !isFollowing()) return;
  if (!opts || !sensible(opts.best, o.match, o.key)) {
    const r0 = opts?.best.parts.find(isRide);
    return showToast(down ? (developerMode() ? 'The Kante engine isn’t answering: route not changed' : 'Couldn’t update the route. Try again.')
      : `${lineLabel(r0 ? r0.line : KANTE_LIVE.journeyLike(trip.line))} no longer gets you there in time: route not changed`, 5000);
  }
  const id = ++journey.req;
  Object.assign(journey, { options: opts, tab: 'pt', list: false, more: null, query: { mode: 'dep', date: '', time: '' } });
  clearOpen();
  renderJourney(opts.best, o.dest.title);
  refineJourney(id);
  livePoll();
  showToast('Route updated', 3000);
}
export function checkRide() {
  if (offer && (offer.req !== journey.req || offer.dest !== journey.dest)) hideNote();
  if (!isFollowing() || !journey.conn || !journey.dest) {
    seen = named = null;
    if (offer) hideNote();
    return;
  }
  if (journey.dest !== forDest) {
    forDest = journey.dest;
    dismissed.clear();
    failed.clear();
    seen = named = null;
    const log = recentFixList();
    fixesFrom = Math.max(log.length ? log[log.length - 1].t : 0, lastFixAt + 1);
    Object.assign(near, { cands: [], next: 0, idle: 0, hit: false, crowded: false, req: -1 });
  }
  const fixes = recentFixList().filter((f) => f.t >= fixesFrom), at = fixes.length ? fixes[fixes.length - 1].t : 0;
  if (!at || at <= lastFixAt) return;
  lastFixAt = at;
  const now = nowMs(), fx = fixes.map((f) => ({ ...f, t: toNow(f.t) })), win = recentFixes(fx, now);
  if (!motion(win, now)) return void (seen = null);
  const planned = plannedCands(), local = decide(fx, planned, now);
  if ((local.kind === 'planned' && local.score < RIDE.rivalS) || local.kind === 'unsure') {
    seen = null;
    if (offer) hideNote();
    return;
  }
  if (!offer) lookAround(win);
  const curRides = ridesOfConn(journey.conn), firstKeys = new Set(planned.map((c) => c.key));
  const legKeys = new Set(curRides.flatMap((s) => s.legs.map(tripKey)));
  const others = near.req === journey.req ? near.cands.filter((c) => !legKeys.has(c.key) || firstKeys.has(c.key)) : [];
  const d: RideDecision = near.crowded && near.req === journey.req ? { kind: 'unsure' } : decide(fx, [...planned, ...others], now);
  if (d.kind === 'unsure' || (d.kind === 'ride' && !dismissed.has(d.cand.key) && !((failed.get(d.cand.key) || 0) > Date.now()))) near.hit = true;
  const c = confirm(seen, d, at);
  seen = c.seen;
  if (d.kind === 'ride') named = { key: d.cand.key, at: Date.now() };
  if (offer && d.kind === 'ride' && d.cand.key === offer.key) {
    offer.match = d.match;
    offer.heldAt = Date.now();
  }
  if (!c.sure || d.kind !== 'ride' || offer || planning || accepting) return;
  const key = d.cand.key, had = tripCache.get(key);
  if (dismissed.has(key) || (failed.get(key) || 0) > Date.now() || !had) return;
  const mine = curRides.find((s) => tripKey(s.legs[0]) === key);
  if (mine && d.match.lastSeq < (mine.legs[0].to?.seq ?? 0)) return;
  void propose(had.trip, had.at, d.match);
}

// ---- Timeline progress bar ----
const jBar = document.getElementById('jBar')!;
const svgEl = <K extends keyof SVGElementTagNameMap>(tag: K, attrs: Record<string, string | number>) => {
  const e = document.createElementNS('http://www.w3.org/2000/svg', tag);
  for (const k in attrs) e.setAttribute(k, String(attrs[k]));
  return e;
};
const BAR = { pad: 6, lineY: 33, textY: 21, dot: 8, ball: 2.5, node: 4.2, inset: 4 };
interface BarPart { a: number; b: number; min: number; w: number; x0: number; x1: number }
interface BarRide extends BarPart { kind: 'ride'; label: string; ride: JourneyRide }
interface BarGap extends BarPart { kind: 'gap' }
type BarSeg = BarRide | BarGap;

function barLayout() {
  const t0 = journeyStart(), t1 = Math.max(journey.conn!.t1, journeyEnd()), W = jBar.clientWidth, L = W - 2 * BAR.pad;
  const segs: BarSeg[] = [];
  let cursor = t0, rides = 0;
  for (const s of ridesOfConn(journey.conn!)) {
    const a = Math.max(cursor, liveMs(s.from, 'dep')!), b = Math.max(a, liveMs(s.to, 'arr')!);
    if (a > cursor || rides) segs.push({ kind: 'gap', a: cursor, b: a, min: rides ? 16 : 17, w: 0, x0: 0, x1: 0 });
    segs.push({ kind: 'ride', a, b, min: 26, w: 0, x0: 0, x1: 0, label: lineLabel(s.line), ride: s });
    cursor = b;
    rides++;
  }
  if (t1 > cursor || !rides) segs.push({ kind: 'gap', a: cursor, b: Math.max(cursor, t1), min: 17, w: 0, x0: 0, x1: 0 });
  const sumMin = segs.reduce((s, g) => s + g.min, 0);
  if (sumMin >= L) segs.forEach((g) => { g.min *= L / sumMin; });
  const fixed = new Set<BarSeg>(sumMin >= L ? segs : []);
  for (let pass = 0; pass < 4; pass++) {
    const freeMs = segs.reduce((s, g) => s + (fixed.has(g) ? 0 : g.b - g.a), 0);
    const freePx = L - segs.reduce((s, g) => s + (fixed.has(g) ? g.min : 0), 0);
    segs.forEach((g) => { g.w = fixed.has(g) ? g.min : freeMs ? ((g.b - g.a) / freeMs) * freePx : freePx / segs.length; });
    const low = segs.filter((g) => !fixed.has(g) && g.w < g.min);
    if (!low.length) break;
    low.forEach((g) => fixed.add(g));
  }
  let px = BAR.pad;
  for (const g of segs) {
    g.x0 = px;
    px += Math.max(0, g.w);
    g.x1 = px;
  }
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
function drawBarArt(g: SVGGElement, segs: BarSeg[]) {
  const first = segs[0], last = segs[segs.length - 1];
  const dot = (cx: number, r: number) => g.appendChild(svgEl('circle', { cx, cy: BAR.lineY, r, fill: 'currentColor' }));
  for (const s of segs) {
    if (s.kind === 'ride') {
      const xa = s === first ? s.x0 : s.x0 + BAR.inset, xb = Math.max(xa, s === last ? s.x1 : s.x1 - BAR.inset);
      g.appendChild(svgEl('line', {
        x1: xa, y1: BAR.lineY, x2: xb, y2: BAR.lineY, stroke: 'currentColor',
        'stroke-width': followsRide(s.ride) ? 7 : 4, 'stroke-linecap': 'round',
      }));
      if (s !== first) dot(xa, BAR.node);
      if (s !== last) dot(xb, BAR.node);
    } else {
      const xa = s.x0 + (s === first ? 10 : 6), xb = s.x1 - (s === last ? 10 : 6);
      const n = Math.max(1, Math.floor(Math.max(0, xb - xa) / BAR.dot) + 1);
      const start = (xa + xb) / 2 - ((n - 1) * BAR.dot) / 2;
      for (let k = 0; k < n; k++) dot(start + k * BAR.dot, BAR.ball);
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
  const live = pt.gps ? now < geo.t1 : now > geo.t0 && now < geo.t1;
  const nx = now <= geo.t0 ? 0 : now >= geo.t1 ? geo.W : geo.x(now);
  const key = [
    geo.W, H, document.fonts?.status || '',
    ...geo.segs.map((s) => `${s.kind} ${s.x0} ${s.x1}` + (s.kind === 'ride' ? ` ${s.label} ${followsRide(s.ride)}` : '')),
  ].join('|');
  if (!barDrawn || barDrawn.key !== key || !barDrawn.svg.isConnected) {
    jBar.replaceChildren();
    const svg = svgEl('svg', { viewBox: `0 0 ${geo.W} ${H}`, 'aria-hidden': 'true' });
    const clip = (id: string) => {
      const c = svgEl('clipPath', { id });
      return [c, c.appendChild(svgEl('rect', { y: -10, height: 80 }))] as const;
    };
    const [aheadClip, ahead] = clip('jBarAhead'), [doneClip, done] = clip('jBarDone'), defs = svgEl('defs', {});
    defs.append(aheadClip, doneClip);
    const aheadArt = svgEl('g', { 'clip-path': 'url(#jBarAhead)' }), doneArt = svgEl('g', { 'clip-path': 'url(#jBarDone)', opacity: '.32' });
    svg.append(defs, doneArt, aheadArt);
    jBar.appendChild(svg);
    drawBarArt(aheadArt, geo.segs);
    drawBarArt(doneArt, geo.segs);
    const names: [SVGTextElement, number][] = [];
    geo.segs.forEach((s, i) => {
      if (s.kind !== 'ride') return;
      const text = svgEl('text', { x: (s.x0 + s.x1) / 2, y: BAR.textY, 'text-anchor': 'middle', fill: 'currentColor' });
      text.textContent = s.label;
      svg.appendChild(text);
      if (text.getComputedTextLength() > s.x1 - s.x0 + 8) text.remove();
      else names.push([text, i]);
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
    d.now = [
      svgEl('circle', { cy: BAR.lineY, r: 9, opacity: '.18', class: 'j-bar-halo' }),
      svgEl('circle', { cy: BAR.lineY, r: 5, class: 'j-bar-now', 'stroke-width': 2.5 }),
    ];
    d.svg.append(...d.now);
  } else if (!live && d.now.length) {
    d.now.forEach((c) => c.remove());
    d.now = [];
  }
  for (const c of d.now) set(c, 'cx', nx);
}
export function updateProgress() {
  if (!journey.conn) return;
  trackJourney();
  checkRide();
  renderBar();
  renderLive();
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
  navigator.geolocation.getCurrentPosition(
    (pos) => { gpsPolling = false; onPosition(pos); },
    () => { gpsPolling = false; },
    { enableHighAccuracy: true, maximumAge: 10000, timeout: 15000 },
  );
}
export function updatePillTimes() {
  const plan = journey.conn!.t1, live = journeyEnd(), el = document.getElementById('jArr')!;
  el.textContent = fmtTime(live);
  el.classList.toggle('late', live - plan >= 60000);
}

// ---- Journey lifecycle & camera fitting ----
function paceOf(s: SharedOptions | undefined): RoutingOptions | null {
  if (!s) return null;
  const pace: RoutingOptions = { ...KanteJourney.options() };
  const num = (v: unknown, lo: number, hi: number) => typeof v === 'number' && Number.isFinite(v) && v >= lo && v <= hi;
  let any = false;
  if (num(s.walkSpeed, 0.3, 3)) { pace.walkSpeed = s.walkSpeed as number; any = true; }
  if (num(s.maxWalkMin, 1, 180)) { pace.maxWalkMin = Math.round(s.maxWalkMin as number); any = true; }
  if (num(s.transferMarginS, 0, 1800)) { pace.transferMarginS = Math.round(s.transferMarginS as number); any = true; }
  const modes = Array.isArray(s.modes) ? (s.modes as unknown[]).map((m) => (typeof m === 'number' ? m : engineMode(String(m)))) : null;
  if (modes?.length && modes.every((m) => m > 0)) { pace.modes = modes; any = true; }
  else if (!modes?.length) delete pace.modes;
  return any ? pace : null;
}
export function renderJourney(conn: Journey, destTitle: string) {
  stopFollowing();
  const sh = journey.shared;
  if (sh && !makesRides(ridesOf(conn), sh.rides) && !(sh.core && makesRides(ridesOf(conn), sh.core))) journey.shared = null;
  const theirs = journey.options?.shared;
  if (!journey.shared && !(theirs && ridesOf(theirs) === ridesOf(conn))) journey.sharedBySender = null;
  journey.conn = conn;
  journey.steps = buildSteps(conn, destTitle);
  rowTimesInto(conn, journey.steps);
  Object.assign(journey, { platKey: platSig(), step: 0, overview: true });
  Object.assign(tracking, { track: null, autoStep: 0 });
  Object.assign(sheet, { focus: null, msg: '', retry: false });
  document.getElementById('jDep')!.textContent = fmtTime(journeyStart());
  updatePillTimes();
  trackJourney();
  renderBar();
  renderSheet();
  redrawRoute(true);
  vehUpdate();
  updateNowMarker();
  refreshRouteHighlight();
  if (!followCamOn() && !vehicleFollowing()) fitJourney();
  journeyShown();
}
export function goToStep(i: number, auto?: boolean, keepCamera?: boolean) {
  if (!journey.steps.length) return;
  if (!auto) {
    tracking.userPickedAt = nowMs();
    pauseFollowCam();
  }
  if (!auto && !keepCamera) stopFollowing();
  journey.step = Math.min(journey.steps.length - 1, Math.max(0, i));
  journey.overview = false;
  if (!auto) stepLayer.open();
  sheet.focus = null;
  refreshRouteHighlight();
  if (!followCamOn() && !keepCamera && !vehicleFollowing()) fitStep(journey.step);
  if (!auto && sheetDetent === 'full') setDetent('mid');
  renderSheet();
  if (!auto && !keepCamera) {
    focusOn(
      sheetDetent === 'low' ? (jHead.querySelector<HTMLElement>('h1, h2, [role="heading"], .jhead-times b') || jHandle)
        : jBody.querySelector<HTMLElement>('.overview-btn'),
      journeyEl,
    );
  }
}
export function mapPadding() {
  const hgt = window.innerHeight;
  const top = document.body.classList.contains('following') ? 150 : Math.max(56, topUiBottom()) + 48;
  const covered = document.body.classList.contains('journey-mode') ? Math.max(0, hgt - sheet.y) : placeView.covered;
  const bottom = Math.max(40, Math.min(covered + 24, hgt - top - 120));
  const side = window.innerWidth >= 700 && (covered || placeView.side) ? 444 : 48;
  return { top, bottom: Math.max(side > 48 ? 40 : bottom, mapBarSpace() + 12), left: side, right: 48 };
}
export function fitCoords(coords: LngLat[], maxZoom = 17) {
  if (!coords.length) return;
  const b = coords.reduce((bb, c) => bb.extend(c), new maplibregl.LngLatBounds(coords[0], coords[0]));
  map.fitBounds(b, { padding: mapPadding(), absolutePadding: true, maxZoom, bearing: 0, pitch: 0, duration: 700 });
}
export function fitJourney() {
  const all = journey.steps.flatMap(stepCoords);
  requestAnimationFrame(() => { if (journey.overview && !sheet.focus) fitCoords(all); });
}
export function fitStep(i: number) {
  const st = journey.steps[i];
  if (st) fitCoords(stepCoords(st));
}
function timetableMessage(meta: Meta | null) {
  const day = (d: string) => dayLabel(fromSwiss(d, '12:00')).replace(/^(Today|Tomorrow|Yesterday)$/, (w) => w.toLowerCase());
  const asked = journey.query.date || swissDate(nowMs()), what = `The timetable for ${day(asked)} isn't available`;
  if (meta?.validTo && asked > meta.validTo) return `${what} yet — it covers trips until ${day(meta.validTo)}.`;
  if (meta?.validFrom && asked < meta.validFrom) return `${what} — it covers trips from ${day(meta.validFrom)}.`;
  return `${what}.`;
}
function showPlanFail(msg: string, retry: boolean, restore?: boolean, allowCopy = false) {
  Object.assign(sheet, { msg, retry });
  renderSheet();
  if (sheetDetent !== 'low' && (!allowCopy || !jBody.querySelector('.jcopy'))) placeSheet('low', true);
  if (restore && !retry) restored(false, true);
}

let askedStartFor: JourneyDest | null = null;
export async function startJourney(r: JourneyDest, keepQuery?: boolean, origin?: JourneyOrigin, shared?: SharedJourney, restore?: boolean) {
  const id = ++journey.req;
  closeLine();
  stopFollowing();
  if (!keepQuery) journey.query = { mode: 'dep', date: '', time: '' };
  journey.dest = r;
  SLOTS.render('journey.started', (fn) => fn(r));
  journey.shared = (!restore && shared) || null;
  if (!restore) {
    restoreDropped();
    plannedTo(r.title);
  }
  Object.assign(journey, { sharedBySender: null, conn: null, steps: [], options: null, list: false, more: null });
  const prevOrigin = keepQuery ? journey.origin : null;
  const centreNow = !origin && !prevOrigin && !searchState.tripStart && !userLngLat;
  const centre = map.getCenter().toArray() as LngLat;
  const noPlace = map.getZoom() < 11 || (openedOnFallback && !viewChosenYet()) || distM(centre, r.lngLat) < 200;
  const waitFix = centreNow && fixComing();
  const asking = !waitFix && !origin && !searchState.tripStart && !userLngLat && ((centreNow && noPlace) || askedStartFor === r);
  journey.origin = waitFix || asking ? null : origin || planOrigin(prevOrigin, searchState.tripStart, userLngLat, () => centre);
  journey.from = journey.origin ? journey.origin.label : waitFix ? 'Your location' : '';
  planOpened();
  updateWhenChip();
  sheet.focus = null;
  clearOpen();
  refreshOverlays();
  SLOTS.render('journey.changed', (fn) => fn());
  const wasOpen = document.body.classList.contains('journey-mode');
  setPlanOpen(true);
  document.body.classList.add('journey-mode');
  setMenu(false);
  jBar.innerHTML = '';
  document.getElementById('jDep')!.textContent = '--:--';
  document.getElementById('jArr')!.textContent = '--:--';
  Object.assign(sheet, { msg: 'Finding a connection…', retry: false });
  tracking.track = null;
  placeUserDot();
  renderSheet();
  if (!wasOpen) openSheet();
  else if (sheetDetent === 'full' && overSearch()) placeSheet('low', true);
  if (shared) placeSheet('mid', true);
  vehMarker.remove();
  nowMarker.remove();
  setRoute([]);
  if (!keepQuery) map.flyTo({ center: r.lngLat, zoom: 14, bearing: 0, pitch: 0, speed: 1.4 });
  clearInterval(journey.progressTimer);
  journey.progressTimer = setInterval(tick, 5000);
  clearInterval(journey.liveTimer);
  journey.liveTimer = setInterval(livePoll, 30000);
  vehStop();
  if (waitFix) {
    sheet.msg = 'Finding where you are…';
    renderSheet();
    inputs.from.placeholder = 'Your location';
    await whenLocated(5000);
    if (id !== journey.req) return;
    journey.origin = userLngLat ? { ll: userLngLat, label: 'Your location' } : noPlace ? null : { ll: centre, label: 'Map centre' };
    if (!userLngLat) inputs.from.placeholder = 'Map centre';
    if (journey.origin) {
      journey.from = journey.origin.label;
      planOpened();
      sheet.msg = 'Finding a connection…';
      renderSheet();
    } else journey.from = '';
  }
  if (!journey.origin) {
    const first = askedStartFor !== r;
    askedStartFor = r;
    sheet.msg = 'Where are you starting from? Pick a start above, or turn on location.';
    renderSheet();
    inputs.from.placeholder = 'Where from?';
    if (first) {
      if (keepQuery) map.flyTo({ center: r.lngLat, zoom: Math.max(map.getZoom(), 14), bearing: 0, pitch: 0, speed: 1.4 });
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
  const from = journey.origin.ll, asked = journey.origin.query || journey.query;
  try {
    startPlatforms();
    const planned = KanteJourney.plans(from, r, asked, shared && { rides: shared.rides, core: shared.core });
    warmStations([from, r.lngLat], asked.date);
    let opts = await planned;
    if (id !== journey.req) return;
    if (shared && !opts?.shared) {
      const own = opts, dir = shared.mode === 'arr' ? 'earlier' : 'later';
      const tries: [number, RoutingOptions?][] = shared.rides ? [[0], [20], [60]] : [];
      const pace = paceOf(shared.options);
      if (pace) tries.push([0, pace], [30, pace]);
      for (const [shift, routing] of tries) {
        const query = sharedQuery(shared, shift);
        const already = !shift && !routing && (!restore || JSON.stringify(query) === JSON.stringify(journey.query));
        const again = !already ? await KanteJourney.plans(from, r, query, { rides: shared.rides, core: shared.core, options: routing })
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
          journey.query = query;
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
    if (!opts) {
      const day = journey.query.date || swissDate(nowMs()), meta = await KANTE.ready(true).catch(() => null);
      if (id !== journey.req) return;
      const outOfRange = !!(meta && ((meta.validFrom && day < meta.validFrom) || (meta.validTo && day > meta.validTo)));
      return showPlanFail(outOfRange ? timetableMessage(meta) : 'No public transport connection found for this trip.', false, restore);
    }
    journey.options = opts;
    const found = !!(shared && opts.shared), selected = shared && !restore ? opts.shared : found ? opts.shared : opts.best;
    if (!selected) {
      sheet.msg = 'The shared connection is no longer offered.';
      return renderSheet();
    }
    journey.tab = selected === opts.walk ? 'walk' : 'pt';
    journey.list = !found && !(shared && !restore) && optionCount() > 1 && !document.body.classList.contains('following');
    if (journey.list && sheetDetent === 'low') placeSheet(overSearch() ? 'full' : 'mid', true);
    renderJourney(selected, r.title);
    if (restore) restored(found);
    refineJourney(id);
    livePoll();
  } catch (e) {
    if (id !== journey.req) return;
    const why = engineFailure(e), days = noTimetable(e), ours = !days && !why && !KANTE?.failure(e);
    if (ours) console.error('Planning the journey failed:', e);
    const meta = days ? await KANTE.ready(true) : null;
    if (id !== journey.req) return;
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
    const geo = barLayout(), x = e.clientX - jBar.getBoundingClientRect().left;
    const zone = barTargets(geo.segs, geo.W).find((z) => x < z.hi);
    if (zone?.kind === 'ride') {
      const rides = zone.parts.map((i) => geo.segs[i] as BarRide), now = progressTime().t;
      const seg = rides.find((s) => followsRide(s.ride)) || rides.find((s) => s.b > now) || rides[rides.length - 1];
      const k = journey.steps.findIndex((st) => st.type === 'ride' && st.s === seg.ride);
      if (k >= 0) return toggleRide(k);
    }
    const t = geo.tAt(x);
    let i = 0;
    journey.steps.forEach((st, k) => { if (st.t0 != null && st.t0 <= t) i = k; });
    if (t >= geo.t1 - 1000) i = journey.steps.length - 1;
    goToStep(i);
  });
}
