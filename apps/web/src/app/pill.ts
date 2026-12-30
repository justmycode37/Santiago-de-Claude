import * as maplibregl from 'maplibre-gl';
import { KANTE } from '../engine.ts';
import { foregroundPlan, planDecision } from '../plan-flow.ts';
import { KANTE_LIVE } from '../live.ts';
import { bearingDeg, boxAround, cumKm, distM, mercX, mercY, projectOnto } from '../geo.ts';
import { ll, lls, type Line, type StopCall, type Trip, type WantedChange } from '../kante-api.ts';
import { RIDE_DETECT, type RideCandidate, type RideFix, type RideMatch, type RideSeen } from './ride-detect.ts';
import { developerMode } from '../dom.ts';
import {
  KanteJourney,
  noTimetable,
  ridesOf,
  viaLeftOut,
  viaRefusal,
  type Journey,
  type JourneyOptions,
  type JourneyRide,
  type JourneyWalk,
  type RoutingOptions,
} from '../engine-journey.ts';
import { joinPlans, meetingOf } from '../join-trip.ts';
import { viasOf, type SharedJourney } from '../shared-journey.ts';
import { showToast } from '../toast.ts';
import {
  fixComing,
  gpsOn,
  fixAge,
  fixTime,
  hereLately,
  hereNow,
  onFix,
  onPosition,
  requestPosition,
  recentFixList,
  userLngLat,
  viewChosenYet,
  whenLocated,
} from './location.ts';
import { speedOf } from '../gps-filter.ts';
import {
  arrivesLate,
  buildSteps,
  dayLabel,
  fmtTime,
  isOnboard,
  isRide,
  journeyEnd,
  journeyStart,
  lineColor,
  lineLabel,
  liveMs,
  modeOf,
  stepCoords,
  stopName,
  type JourneyRideStep,
  stepFeatures,
} from './journey-steps.ts';
import { currentTheme } from '../theme.ts';
import { painted, quickLine } from './quick-line.ts';
import {
  askViasDone,
  notOnItYet,
  nowMarker,
  placeUserDot,
  progressTime,
  sayViaLeftOut,
  stopKms,
  trackJourney,
  tripLive,
  updateNowMarker,
  vehMarker,
  aboardNow,
  fromStop,
  startAgain,
  type Aboard,
} from './tracking.ts';
import { refineJourney, rowTimesInto } from './routing.ts';
import { loadRules, rulesNow } from '../rules.ts';
import { livePoll, rideOn } from './live-engine.ts';
import {
  MODE_NAME,
  h,
  kBadge,
  kIcon,
  nameSpan,
  openDirs,
  openStops,
  openWays,
  openSheet,
  overSearch,
  placeSheet,
  setDetent,
  sheetDetent,
  uncoverSearch,
} from './sheet.ts';
import {
  journey,
  keptOrigin,
  placeView,
  planOrigin,
  searchState,
  sheet,
  tracking,
  type JourneyDest,
  type JourneyOrigin,
  type JourneyVia,
} from './state.ts';
import { map, openedOnFallback } from './map.ts';
import { refreshOverlays, setMenu } from './overlays.ts';
import { mapBarSpace } from './map-bar.ts';
import { SLOTS } from '../extensions/slots.ts';
import {
  dropVia,
  keepScreenOn,
  setField,
  setPlanOpen,
  setVia,
  syncViaPins,
  topUiBottom,
  updateWhenChip,
} from './trip-ends.ts';
import { inputs, startMarker } from './search.ts';
import { engineFailure, engineMessage, startPlatforms } from './platforms.ts';
import { linkedStation, publicRoute } from '../public-points.ts';
import { warmStations } from './station-walk.ts';
import { jBody, jHandle, jHead, journeyEl, refreshRouteHighlight, setRoute, friendPaths } from './journey-map.ts';
import { focusOn } from '../announce.ts';
import { redrawRoute, renderLive } from './live-line.ts';
import { vehStop, vehUpdate } from './live-vehicles.ts';
import { onboardState, optionCount, refreshList, renderSheet } from './sheet-content.ts';
import { TRIP } from '../shell/trip-seam.ts';
import { followCamOn, pauseFollowCam } from './follow-cam.ts';
import { closeLine, followsRide, stopFollowing, toggleRide, vehicleFollowing } from './vehicle-follow.ts';
import { barTargets } from '../geom2d.ts';
import {
  entriesNoted,
  joinPlanned,
  journeyShown,
  planOpened,
  restoreDropped,
  restored,
  restoring,
  stepLayer,
  tripLayer,
  tripOpened,
} from './journey-nav.ts';
import { mapSpace } from './map-space.ts';
import { nowMs, toNow } from '../now.ts';
import { fromSwiss, swissDate } from '../swiss-time.ts';
import type { Meta } from '../gen/kante/v1/engine_pb.js';

export const tripKey = (x: { tripId: string; serviceDate: string }) => `${x.tripId}|${x.serviceDate}`;
export const lineKey = (l: Line | null | undefined) => `${l?.mode}|${l?.category}|${l?.name}`;
export const tripCache = new Map<string, { trip: Trip; at: number }>();
const byId = (id: string) => document.getElementById(id)!,
  bodyCls = document.body.classList;
const tripIsLive = (t: Trip) => KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(t));
const clearOpen = () => [openDirs, openStops, openWays].forEach((s) => s.clear());
const ridesOfConn = (c: Journey) => c.parts.filter(isRide);
const flyTo = (center: LngLat, zoom: number) => map.flyTo({ center, zoom, bearing: 0, pitch: 0, speed: 1.4 });
const angleDiff = (a: number, b: number, d = Math.abs((((a - b) % 360) + 360) % 360)) => Math.min(d, 360 - d);
const setA = <E extends Element>(el: E, attrs: Record<string, string | number>) => (
  Object.entries(attrs).forEach(([k, v]) => el.getAttribute(k) !== String(v) && el.setAttribute(k, String(v))), el
);
async function tripOf(v: { tripId: string; serviceDate: string }): Promise<Trip | null> {
  const k = tripKey(v),
    had = tripCache.get(k);
  if (had && Date.now() - had.at <= 60000) return had.trip;
  const trip = KANTE ? await KANTE.cached.trip(v.tripId, v.serviceDate).catch(() => null) : null;
  if (trip) {
    tripCache.set(k, { trip, at: Date.now() });
    if (tripCache.size > 30) tripCache.delete(tripCache.keys().next().value!);
  }
  return trip;
}
export function candidateOf(trip: Trip): RideCandidate | null {
  const calls = trip.calls || [];
  if (calls.length < 2 || trip.cancelled) return null;
  const way = lls(trip.path),
    useWay = trip.pathAt.length === calls.length && way.length > 1;
  const path = useWay ? way : calls.map((c) => ll(c.quay?.pos)),
    cum = cumKm(path);
  const kms = useWay ? trip.pathAt.map((i) => cum[Math.min(i, cum.length - 1)]) : cum;
  return {
    key: tripKey(trip),
    live: tripIsLive(trip),
    path,
    stops: calls.flatMap((c, i) =>
      c.skipped ? [] : [{ seq: c.seq, km: kms[i], arr: c.arr ?? null, dep: c.dep ?? null }],
    ),
  };
}
function toHop(p: LngLat, a: LngLat, b: LngLat, path?: string) {
  let cs: LngLat[] = [a, b];
  try {
    if (path) cs = ((d) => (d.length > 1 ? d : cs))(KANTE_LIVE.decodePolyline(path));
  } catch {
    /* straight */
  }
  return projectOnto(cs, cumKm(cs), p)?.d ?? Infinity;
}
export async function nearTrips(
  here: LngLat,
  heading: number | null,
  half: number,
  max: number,
  wide?: { wayM: number; dest: LngLat | null },
): Promise<{ trips: { trip: Trip; at: number }[]; crowded: boolean; missing: number } | null> {
  if (!KANTE?.available()) return null;
  const res = await KANTE.vehicles(KANTE_LIVE.bboxOf(boxAround(here, half))).catch(() => null);
  if (!res) return null;
  const toward = heading ?? (wide?.dest ? bearingDeg(here, wide.dest) : null);
  const picks = (res.vehicles || [])
    .filter((v) => !v.extra)
    .map((v) => {
      const from = ll(v.from),
        to = ll(v.to),
        onTo = v.onward ? ll(v.onward.to) : null;
      const d = Math.min(
        toHop(here, from, to, v.way?.path),
        onTo ? toHop(here, to, onTo, v.onward?.way?.path) : Infinity,
        v.behind ? toHop(here, from, from, v.behind.path) : Infinity,
        v.point ? distM(here, ll(v.point)) : Infinity,
      );
      const hd =
        v.heading ??
        (from[0] === to[0] && from[1] === to[1] ? (onTo ? bearingDeg(to, onTo) : null) : bearingDeg(from, to));
      const away =
        wide && hd != null && toward != null ? 300 * (1 - Math.cos((angleDiff(hd, toward) * Math.PI) / 180)) : 0;
      return { v, d, hd, rank: d + (wide ? away + 0.25 * distM(here, ll(v.point || v.from)) : 0) };
    })
    .filter((x) =>
      wide ? x.d <= wide.wayM : x.d <= 400 && (heading == null || x.hd == null || angleDiff(x.hd, heading) <= 100),
    )
    .sort((p, q) => p.rank - q.rank);
  const now = Date.now();
  for (const [k, t] of tripCache) if (now - t.at > 60000) tripCache.delete(k);
  const got = await Promise.all(
    picks
      .slice(0, max)
      .map(async ({ v }) =>
        ((trip) => (trip ? { trip, at: tripCache.get(tripKey(v))?.at ?? Date.now() } : null))(await tripOf(v)),
      ),
  );
  const trips = got.filter((x): x is { trip: Trip; at: number } => !!x);
  return { trips, crowded: picks.filter((x) => x.d <= 150).length > max, missing: got.length - trips.length };
}
const secs = (ms: number | null | undefined) => (ms == null ? null : ms / 1000);
interface RideOffer {
  key: string;
  trip: Trip;
  tripAt: number;
  req: number;
  dest: JourneyDest;
  match: RideMatch;
  heldAt: number;
  opts: JourneyOptions;
}
const R = {
  lastFixAt: 0,
  fixesFrom: 0,
  planning: false,
  accepting: false,
  noteTimer: 0,
  seen: null as RideSeen | null,
  forDest: null as JourneyDest | null,
  named: null as { key: string; at: number } | null,
  /** The vehicle the journey goes by in place of the planned one, and which it is of its line. */
  taken: null as { key: string; which: string } | null,
  offer: null as RideOffer | null,
  note: null as HTMLElement | null,
  noteParts: null as { title: HTMLElement; body: HTMLElement; go: HTMLButtonElement } | null,
};
const dismissed = new Set<string>(),
  failed = new Map<string, number>();
const near = { cands: [] as RideCandidate[], busy: false, next: 0, idle: 0, hit: false, crowded: false, req: -1 };
const isFollowing = () =>
  !!journey.conn &&
  !!journey.dest &&
  !journey.list &&
  tripLive() &&
  gpsOn() &&
  !tracking.track?.arrived &&
  !notOnItYet();
const sameOffer = (o: RideOffer | null) => !!o && o.req === journey.req && o.dest === journey.dest;
const planOnboard = (
  trip: Trip,
  at: number,
  m: Pick<RideMatch, 'lastSeq' | 'nextSeq'>,
  dest: JourneyDest,
  via: typeof journey.via,
) => KanteJourney.onboard(trip, at, m.lastSeq, m.nextSeq, dest, nowMs() / 1000, via);
async function planAboard(on: Aboard, dest: JourneyDest, via: JourneyVia | null) {
  const trip = await tripOf(on.leg);
  return trip && planOnboard(trip, tripCache.get(tripKey(on.leg))?.at ?? Date.now(), on, dest, via);
}
const plannedCands = (): RideCandidate[] =>
  journey.steps
    .filter((st): st is JourneyRideStep => st.type === 'ride')
    .flatMap((st) => {
      const kms = stopKms(st),
        list = st.s.stops;
      const stops = (st.stopIdx || []).flatMap((k, m) =>
        kms[m] != null
          ? [{ seq: list[k].seq, km: kms[m], arr: secs(liveMs(list[k], 'arr')), dep: secs(liveMs(list[k], 'dep')) }]
          : [],
      );
      return st.path.length < 2 || stops.length < 2
        ? []
        : [
            {
              key: tripKey(st.s.legs[0]),
              planned: true,
              live: st.s.live.some((k) => !!k.trip && tripIsLive(k.trip)),
              path: st.path,
              stops,
            },
          ];
    });
async function lookAround(win: RideFix[], heading: number | null) {
  if (near.busy || Date.now() < near.next || document.hidden || !KANTE?.available()) return;
  const req = journey.req,
    z = win.at(-1)!;
  if (near.req === req) near.idle = near.hit ? 0 : near.idle + 1;
  Object.assign(near, { hit: false, busy: true });
  const res = await nearTrips(z.ll, heading, Math.min(3000, Math.max(900, (speedOf(win) ?? 0) * 120)), 6);
  near.busy = false;
  if (req !== journey.req) return;
  near.next = Date.now() + 20000 * (1 + Math.min(2, near.idle));
  if (!res) return void (near.req = -1);
  const cands = res.trips.map((t) => candidateOf(t.trip)).filter((c): c is RideCandidate => !!c);
  Object.assign(near, { cands, crowded: res.crowded || !!res.missing || cands.length !== res.trips.length, req });
}
function sensible(j: Journey, m: RideMatch, key: string) {
  const rides = ridesOfConn(j),
    first = rides[0];
  if (!first || j.arr * 1000 > Math.max(journeyEnd(), nowMs()) + 30 * 60000) return false;
  if (ridesOfConn(journey.conn!).some((s) => s.legs.some((l) => tripKey(l) === key))) return true;
  const at = (c: StopCall): LngLat => ll(c.quay?.pos),
    was = at(first.from),
    leg = first.legs[0];
  return !(
    rides.length > 1 &&
    first.legs.length === 1 &&
    (m.nextSeq == null || (leg.to?.seq ?? 0) <= m.nextSeq) &&
    rides[1].stops.some((c) => distM(at(c), was) < 200)
  );
}
function hideNote() {
  R.offer = null;
  clearInterval(R.noteTimer);
  if (!R.note) return;
  R.note.hidden = true;
  bodyCls.remove('ride-note-on');
}
function whichOf(trip: Trip, planned: JourneyRide) {
  const at = trip.calls.find((c) => c.quay?.stationId === planned.from.quay?.stationId),
    dep = at && KANTE_LIVE.liveDep(at),
    planDep = liveMs(planned.from, 'dep');
  return dep == null || planDep == null || Math.abs(dep * 1000 - planDep) < 30000
    ? 'another'
    : dep * 1000 > planDep
      ? 'a later'
      : 'an earlier';
}
/** The ride that `trip` makes as well, where you are on it between its stops, and have not got off it yet. */
const rideOnTrip = (trip: Trip, m: RideMatch) =>
  journey.steps.find((st): st is JourneyRideStep => {
    const leg = st.type === 'ride' && !st.got && m.nextSeq != null ? KanteJourney.legOn(st.s, trip) : null;
    return !!leg && m.lastSeq >= leg.from!.seq && m.nextSeq! <= leg.to!.seq;
  })?.s;
function showNote(o: RideOffer) {
  if (!R.note) {
    const go = Object.assign(h('button', 'pace-note-go', 'Update route'), { type: 'button' });
    const x = setA(
      Object.assign(h('button', 'pace-note-x'), {
        type: 'button',
        innerHTML:
          '<svg viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="2.4"' +
          ' stroke-linecap="round" aria-hidden="true"><path d="M2.5 2.5l9 9M11.5 2.5l-9 9" /></svg>',
      }),
      { 'aria-label': 'No, keep the route' },
    );
    const ic = setA(h('span', 'set-ic', kIcon('refresh', 20)), { 'aria-hidden': 'true' });
    ic.style.setProperty('--c', 'var(--user-blue)');
    R.noteParts = { title: h('b'), body: h('span'), go };
    R.note = setA(
      Object.assign(
        h('div', 'pace-note ride-note', ic, h('div', 'pace-note-text', R.noteParts.title, R.noteParts.body, go), x),
        { hidden: true },
      ),
      { role: 'status' },
    );
    go.addEventListener('click', accept);
    x.addEventListener('click', () => {
      if (R.offer) dismissed.add(R.offer.key);
      hideNote();
    });
    document.body.appendChild(R.note);
  }
  const j = o.opts.best,
    now = nowMs(),
    r0 = j.parts.find(isRide);
  const line = r0 ? r0.line : KANTE_LIVE.journeyLike(o.trip.line, o.trip.headsign),
    mode = MODE_NAME[modeOf(line.category)] || 'Vehicle',
    badge = kBadge(line);
  const arr = j.arr * 1000,
    dt = Math.round((arr - journeyEnd()) / 60000);
  const when = `Arrive ${fmtTime(arr)}${dt >= 1 ? ` (${dt} min later)` : dt <= -1 ? ` (${-dt} min earlier)` : ''}`;
  const ridesSig = (parts: (JourneyRide | JourneyWalk)[]) =>
    parts
      .filter(isRide)
      .filter((s) => (liveMs(s.to, 'arr') || 0) > now - 60000)
      .map((s) => `${lineKey(s.legs[0].line)}>${s.to.quay?.stationId}`)
      .join(' ');
  const curRides = ridesOfConn(journey.conn!),
    legKeys = new Set(curRides.flatMap((s) => s.legs.map(tripKey)));
  const mine = curRides.find((s) => (liveMs(s.to, 'arr') || 0) > now - 60000),
    on = (which: string) => [`Looks like you're on ${which} `, badge];
  let title: (string | HTMLElement)[],
    body = `Update the route? ${when}`,
    go = 'Update route';
  if (R.taken?.key === o.key) title = on(R.taken.which);
  else if (legKeys.has(o.key)) [title, body] = [['Still on ', badge, '?'], `Update the route from here? ${when}`];
  else if (
    mine &&
    ridesSig(j.parts) === ridesSig(journey.conn!.parts) &&
    lineKey(mine.legs[0].line) === lineKey(o.trip.line)
  ) {
    [title, body, go] = [on(whichOf(o.trip, mine)), `Update the times? ${when}`, 'Update times'];
  } else
    title = [
      `Looks like you're on ${mode === 'Train' ? '' : mode.toLowerCase() + ' '}`,
      badge,
      ...(o.trip.headsign ? [' to ', nameSpan(o.trip.headsign)] : []),
    ];
  R.noteParts!.title.replaceChildren(...title);
  R.noteParts!.body.textContent = body;
  R.noteParts!.go.textContent = go;
  R.note.hidden = false;
  bodyCls.add('ride-note-on');
  document.body.style.setProperty('--ride-note-h', R.note.offsetHeight + 'px');
  clearInterval(R.noteTimer);
  R.noteTimer = setInterval(() => {
    if (!sameOffer(R.offer) || !journey.conn || Date.now() - R.offer!.heldAt > 60000) hideNote();
  }, 5000);
}
async function propose(trip: Trip, tripAt: number, m: RideMatch) {
  const key = tripKey(trip),
    req = journey.req,
    dest = journey.dest!;
  R.planning = true;
  const opts = await planOnboard(trip, tripAt, m, dest, journey.via).catch(() => null);
  R.planning = false;
  if (req !== journey.req || dest !== journey.dest || !isFollowing()) return;
  const own = R.taken?.key === key; // (the ride has its times: only a way that gets there earlier is news)
  if (own && opts && opts.best.arr * 1000 > journeyEnd() - 60000) return;
  if (!opts || !sensible(opts.best, m, key)) return void failed.set(key, Date.now() + 120000);
  if (
    own
      ? dismissed.has(key)
      : R.seen?.key !== key || dismissed.has(key) || R.named?.key !== key || Date.now() - R.named.at > 20000
  )
    return;
  showNote((R.offer = { key, trip, tripAt, req, dest, match: m, heldAt: Date.now(), opts }));
}
async function accept() {
  const o = R.offer;
  hideNote();
  if (!sameOffer(o) || !KANTE || R.accepting) return;
  askViasDone(
    true,
    () => sameOffer(o) && isFollowing(),
    (been) => void take(o!, been),
  );
}
async function take(o: RideOffer, been: number) {
  if (!sameOffer(o) || R.accepting) return;
  if (been) dropVia(false, been);
  Object.assign(R, { accepting: true, seen: null });
  let opts: JourneyOptions | null = null,
    down = false,
    trip = o.trip;
  try {
    let at = o.tripAt;
    const fresh = await KANTE.cached.liveTrip(trip.tripId, trip.serviceDate).catch(() => null);
    if (fresh) tripCache.set(o.key, { trip: (trip = fresh), at: (at = Date.now()) });
    try {
      opts = await planOnboard(trip, at, o.match, o.dest, journey.via);
    } catch {
      down = true;
    }
  } finally {
    R.accepting = false;
  }
  if (!sameOffer(o) || !isFollowing()) return;
  if (!opts || !sensible(opts.best, o.match, o.key)) {
    const r0 = opts?.best.parts.find(isRide);
    return showToast(
      down
        ? developerMode()
          ? 'The Kante engine isn’t answering: route not changed'
          : 'Couldn’t update the route. Try again.'
        : `${lineLabel(r0 ? r0.line : KANTE_LIVE.journeyLike(trip.line))} no longer gets you there in time: route not changed`,
      5000,
    );
  }
  foregroundPlan.cancel();
  const id = ++journey.req;
  Object.assign(journey, {
    options: opts,
    tab: 'pt',
    list: false,
    more: null,
    query: { mode: 'dep', date: '', time: '' },
  });
  clearOpen();
  renderJourney(opts.best, o.dest.title);
  refineJourney(id);
  livePoll();
  if (viaLeftOut(opts)) sayViaLeftOut();
  else showToast('Route updated', 3000);
}
export function checkRide(): void {
  if (R.offer && !sameOffer(R.offer)) hideNote();
  if (!isFollowing() || !journey.conn || !journey.dest) return void ((R.seen = R.named = null), R.offer && hideNote());
  if (journey.dest !== R.forDest) {
    [dismissed, failed].forEach((m) => m.clear());
    Object.assign(R, {
      forDest: journey.dest,
      seen: null,
      named: null,
      taken: null,
      fixesFrom: Math.max(recentFixList().at(-1)?.t || 0, R.lastFixAt + 1),
    });
    Object.assign(near, { cands: [], next: 0, idle: 0, hit: false, crowded: false, req: -1 });
  }
  const fixes = recentFixList().filter((f) => f.t >= R.fixesFrom),
    at = fixes.at(-1)?.t || 0;
  if (!at || at <= R.lastFixAt) return;
  const rules = rulesNow();
  if (!rules) return void loadRules().then(checkRide, () => {});
  R.lastFixAt = at;
  const fx = fixes.map((f) => ({ ...f, t: toNow(f.t) })),
    planned = plannedCands(),
    curRides = ridesOfConn(journey.conn),
    firstKeys = new Set(planned.map((c) => c.key)),
    legKeys = new Set(curRides.flatMap((s) => s.legs.map(tripKey))),
    current = near.req === journey.req,
    others = current ? near.cands.filter((c) => !legKeys.has(c.key) || firstKeys.has(c.key)) : [],
    cands = [...planned, ...others];
  const result = RIDE_DETECT.detect(rules, fx, nowMs(), cands, {
    seen: R.seen,
    fixAt: at,
    crowded: current && near.crowded,
  });
  if (!result?.motion) return void (R.seen = null);
  const { local, decision: d } = result;
  // (the way on from the vehicle the ride goes by now stays offered)
  if (R.offer && local.kind === 'planned' && local.key === R.offer.key && R.taken?.key === local.key)
    return void ([R.seen, R.offer.heldAt] = [null, Date.now()]);
  if ((local.kind === 'planned' && local.strong) || local.kind === 'unsure')
    return void ((R.seen = null), R.offer && hideNote());
  if (!R.offer) lookAround(result.win, result.heading);
  R.seen = result.seen;
  if (d.kind === 'unsure') near.hit = true;
  if (d.kind !== 'ride') return;
  const key = cands[d.index].key;
  if (!dismissed.has(key) && (failed.get(key) || 0) <= Date.now()) near.hit = true;
  R.named = { key, at: Date.now() };
  if (R.offer && key === R.offer.key) Object.assign(R.offer, { match: d.match, heldAt: Date.now() });
  if (!result.sure || R.accepting) return;
  const had = tripCache.get(key),
    mine = curRides.find((s) => tripKey(s.legs[0]) === key),
    same = had && !legKeys.has(key) && rideOnTrip(had.trip, d.match);
  if (same) {
    // Another vehicle of the planned line, with the same stops: nothing to ask, the ride goes by its times
    hideNote();
    Object.assign(R, { seen: null, taken: { key, which: whichOf(had.trip, same) } });
    rideOn(same, had.trip, had.at);
    showToast([`Looks like you're on ${R.taken!.which}`, { asIs: lineLabel(same.line) }], 4000);
    if (same === curRides.at(-1)) return;
  }
  if (R.offer || R.planning) return;
  if (
    dismissed.has(key) ||
    (failed.get(key) || 0) > Date.now() ||
    !had ||
    (!same && mine && d.match.lastSeq < (mine.legs[0].to?.seq ?? 0))
  )
    return;
  if (!same && R.taken?.key === key) R.taken = null; // (they stayed on it past their stop)
  void propose(had.trip, had.at, d.match);
}
const jBar = byId('jBar'),
  BAR = { pad: 6, lineY: 33, textY: 21, dot: 8, ball: 2.5, node: 4.2, inset: 4 };
const svgEl = <K extends keyof SVGElementTagNameMap>(tag: K, attrs: Record<string, string | number>) =>
  setA(document.createElementNS('http://www.w3.org/2000/svg', tag), attrs);
interface BarPart {
  a: number;
  b: number;
  min: number;
  w: number;
  x0: number;
  x1: number;
}
type BarRide = BarPart & { kind: 'ride'; label: string; ride: JourneyRide };
type BarSeg = BarRide | (BarPart & { kind: 'gap' });
function barLayout() {
  const t0 = journeyStart(),
    t1 = Math.max(journey.conn!.t1, journeyEnd()),
    W = jBar.clientWidth,
    L = W - 2 * BAR.pad,
    segs: BarSeg[] = [];
  let cursor = t0,
    rides = 0;
  const seg = (a: number, b: number, min: number) => ({ a, b, min, w: 0, x0: 0, x1: 0 });
  for (const s of ridesOfConn(journey.conn!)) {
    const a = Math.max(cursor, liveMs(s.from, 'dep')!),
      b = Math.max(a, liveMs(s.to, 'arr')!);
    if (a > cursor || rides) segs.push({ kind: 'gap', ...seg(cursor, a, rides ? 16 : 17) });
    segs.push({ kind: 'ride', ...seg(a, b, 26), label: lineLabel(s.line), ride: s });
    [cursor, rides] = [b, rides + 1];
  }
  if (t1 > cursor || !rides) segs.push({ kind: 'gap', ...seg(cursor, Math.max(cursor, t1), 17) });
  const sumMin = segs.reduce((s, g) => s + g.min, 0),
    fixed = new Set<BarSeg>(sumMin >= L ? segs : []);
  if (sumMin >= L)
    segs.forEach((g) => {
      g.min *= L / sumMin;
    });
  for (let pass = 0; pass < 4; pass++) {
    const freeMs = segs.reduce((s, g) => s + (fixed.has(g) ? 0 : g.b - g.a), 0),
      freePx = L - segs.reduce((s, g) => s + (fixed.has(g) ? g.min : 0), 0);
    segs.forEach((g) => {
      g.w = fixed.has(g) ? g.min : freeMs ? ((g.b - g.a) / freeMs) * freePx : freePx / segs.length;
    });
    const low = segs.filter((g) => !fixed.has(g) && g.w < g.min);
    if (!low.length) break;
    low.forEach((g) => fixed.add(g));
  }
  let px = BAR.pad;
  for (const g of segs) [g.x0, g.x1] = [px, (px += Math.max(0, g.w))];
  const lerpSeg = (
    v: number,
    f0: 'a' | 'x0',
    f1: 'b' | 'x1',
    t0k: 'a' | 'x0',
    t1k: 'b' | 'x1',
    empty: number,
    g = segs.find((s) => v <= s[f1]) || segs.at(-1)!,
  ) => g[t0k] + (g[t1k] - g[t0k]) * (g[f1] > g[f0] ? Math.min(1, Math.max(0, (v - g[f0]) / (g[f1] - g[f0]))) : empty);
  return {
    segs,
    t0,
    t1,
    W,
    x: (t: number) => (t <= t0 ? BAR.pad : lerpSeg(t, 'a', 'b', 'x0', 'x1', 1)),
    tAt: (p: number) => lerpSeg(p, 'x0', 'x1', 'a', 'b', 0),
  };
}
/** The new look's: the rides as lines in their colours, small dots for the ways between them, nothing at the ends. */
function drawCalmBar(g: SVGGElement, segs: BarSeg[]) {
  for (const s of segs) {
    if (s.kind === 'ride') {
      const xa = s === segs[0] ? s.x0 : s.x0 + 3,
        xb = Math.max(xa + 3, s === segs.at(-1) ? s.x1 : s.x1 - 3),
        color = lineColor(s.ride.line);
      const line = svgEl('line', {
        x1: xa,
        y1: BAR.lineY,
        x2: xb,
        y2: BAR.lineY,
        'stroke-width': 6,
        'stroke-linecap': 'round',
      });
      [
        ['--line-day', color.line],
        ['--line-night', color.dline],
      ].forEach(([k, v]) => line.style.setProperty(k, v));
      g.appendChild(line);
    } else {
      const xa = s.x0 + 5,
        xb = s.x1 - 5,
        n = Math.max(1, Math.floor(Math.max(0, xb - xa) / BAR.dot) + 1),
        start = (xa + xb) / 2 - ((n - 1) * BAR.dot) / 2;
      for (let k = 0; k < n; k++)
        g.appendChild(svgEl('circle', { cx: start + k * BAR.dot, cy: BAR.lineY, r: 2, class: 'j-bar-way' }));
    }
  }
}
function drawBarArt(g: SVGGElement, segs: BarSeg[]) {
  if (TRIP.look) return drawCalmBar(g, segs);
  const first = segs[0],
    last = segs.at(-1)!,
    dot = (cx: number, r: number) => g.appendChild(svgEl('circle', { cx, cy: BAR.lineY, r, fill: 'currentColor' }));
  for (const s of segs) {
    if (s.kind === 'ride') {
      const xa = s === first ? s.x0 : s.x0 + BAR.inset,
        xb = Math.max(xa, s === last ? s.x1 : s.x1 - BAR.inset),
        color = lineColor(s.ride.line);
      const line = svgEl('line', {
        x1: xa,
        y1: BAR.lineY,
        x2: xb,
        y2: BAR.lineY,
        'stroke-width': followsRide(s.ride) ? 7 : 5,
        'stroke-linecap': 'round',
      });
      [
        ['--line-day', color.line],
        ['--line-night', color.dline],
      ].forEach(([k, v]) => line.style.setProperty(k, v));
      g.appendChild(line);
      if (s !== first) dot(xa, BAR.node);
      if (s !== last) dot(xb, BAR.node);
    } else {
      const xa = s.x0 + (s === first ? 10 : 6),
        xb = s.x1 - (s === last ? 10 : 6),
        n = Math.max(1, Math.floor(Math.max(0, xb - xa) / BAR.dot) + 1);
      for (let k = 0, start = (xa + xb) / 2 - ((n - 1) * BAR.dot) / 2; k < n; k++) dot(start + k * BAR.dot, BAR.ball);
    }
  }
  g.appendChild(
    svgEl('circle', {
      cx: first.x0,
      cy: BAR.lineY,
      r: 3.6,
      class: 'j-bar-start',
      'stroke-width': 2,
      stroke: 'currentColor',
    }),
  );
  dot(last.x1, BAR.node);
}
let barDrawn: {
  key: string;
  svg: SVGSVGElement;
  ahead: SVGRectElement;
  done: SVGRectElement;
  names: [SVGTextElement, number][];
  now: SVGCircleElement[];
} | null = null;
export function renderBar() {
  if (!journey.conn || !jBar.clientWidth) {
    barDrawn = null;
    return jBar.replaceChildren();
  }
  const geo = barLayout(),
    pt = progressTime(),
    now = pt.t,
    H = jBar.clientHeight;
  const live = pt.gps && !TRIP.look ? now < geo.t1 : now > geo.t0 && now < geo.t1,
    nx = now <= geo.t0 ? 0 : now >= geo.t1 ? geo.W : geo.x(now);
  const key = [
    geo.W,
    H,
    document.fonts?.status || '',
    ...geo.segs.map(
      (s) =>
        `${s.kind} ${s.x0} ${s.x1}` +
        (s.kind === 'ride' ? ` ${s.label} ${lineColor(s.ride.line).bg} ${followsRide(s.ride)}` : ''),
    ),
  ].join('|');
  if (!barDrawn || barDrawn.key !== key || !barDrawn.svg.isConnected) {
    const svg = svgEl('svg', { viewBox: `0 0 ${geo.W} ${H}`, 'aria-hidden': 'true' }),
      defs = svgEl('defs', {});
    const [ahead, done] = (['jBarAhead', 'jBarDone'] as const).map((id) =>
      defs.appendChild(svgEl('clipPath', { id })).appendChild(svgEl('rect', { y: -10, height: 80 })),
    );
    const aheadArt = svgEl('g', { 'clip-path': 'url(#jBarAhead)' }),
      doneArt = svgEl('g', { 'clip-path': 'url(#jBarDone)', opacity: '.32' });
    svg.append(defs, doneArt, aheadArt);
    jBar.replaceChildren(svg);
    [aheadArt, doneArt].forEach((art) => drawBarArt(art, geo.segs));
    const names = geo.segs.flatMap((s, i): [SVGTextElement, number][] => {
      if (s.kind !== 'ride') return [];
      const text = Object.assign(
        svgEl('text', { x: (s.x0 + s.x1) / 2, y: BAR.textY, 'text-anchor': 'middle', fill: 'currentColor' }),
        { textContent: s.label },
      );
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
    d.now = [
      svgEl('circle', {
        cy: BAR.lineY,
        r: TRIP.look ? 10 : 9,
        opacity: TRIP.look ? '.22' : '.18',
        class: 'j-bar-halo',
      }),
      svgEl('circle', { cy: BAR.lineY, r: 5, class: 'j-bar-now', 'stroke-width': 2.5 }),
    ];
    d.svg.append(...d.now);
  } else if (!live && d.now.length) {
    d.now.forEach((c) => c.remove());
    d.now = [];
  }
  for (const c of d.now) setA(c, { cx: nx });
}
export function updateProgress() {
  if (!journey.conn) return;
  for (const fn of [trackJourney, checkRide, renderBar, renderLive]) fn();
  // (there, or "This journey has ended": the screen may go off again)
  if (bodyCls.contains('following')) keepScreenOn(!tracking.track?.arrived && nowMs() <= journeyEnd() + 120000);
  if (!journey.steps.length) return;
  redrawRoute();
  updateNowMarker();
}
let gpsPolling = false;
function tick() {
  updateProgress();
  refreshList();
  if (
    !journey.conn ||
    gpsPolling ||
    fixAge() < 25000 ||
    !tripLive() ||
    !window.isSecureContext ||
    !navigator.geolocation
  )
    return;
  gpsPolling = true;
  requestPosition(
    (pos) => {
      gpsPolling = false;
      onPosition(pos);
    },
    () => {
      gpsPolling = false;
    },
    { enableHighAccuracy: true, maximumAge: 10000, timeout: 15000 },
  );
}
export function updatePillTimes() {
  const live = journeyEnd(),
    el = byId('jArr');
  byId('jDep').textContent = fmtTime(journeyStart());
  el.textContent = fmtTime(live);
  el.classList.toggle('late', TRIP.look ? arrivesLate(journey.steps) > 0 : live - journey.conn!.t1 >= 60000);
}
const changeText = ({ stop, dep, depNow, lineNow }: WantedChange) =>
  depNow == null
    ? `The ${fmtTime(dep * 1000)} from ${stop} no longer runs.`
    : lineNow != null
      ? `The ${fmtTime(dep * 1000)} from ${stop} is now line ${lineNow}`
      : `Now leaves ${stop} at ${fmtTime(depNow * 1000)} instead of ${fmtTime(dep * 1000)}`;
export function renderJourney(conn: Journey, destTitle: string) {
  stopFollowing();
  if (journey.shared && journey.shared.rides !== ridesOf(conn)) journey.shared = null;
  journey.conn = conn;
  journey.steps = buildSteps(conn, destTitle);
  if (!rulesNow())
    void loadRules().then(
      () => {
        if (journey.conn === conn) renderSheet();
      },
      () => {},
    );
  rowTimesInto(conn, journey.steps);
  Object.assign(journey, { step: 0, overview: true });
  Object.assign(tracking, { track: null, autoStep: 0 });
  drawJourney();
}
function drawJourney(still = false) {
  Object.assign(sheet, { focus: null, msg: '', retry: false });
  for (const fn of [
    updatePillTimes,
    trackJourney,
    syncViaPins,
    renderBar,
    renderSheet,
    () => redrawRoute(true),
    vehUpdate,
    updateNowMarker,
    refreshRouteHighlight,
  ])
    fn();
  if (!still && !followCamOn() && !vehicleFollowing()) fitJourney();
  journeyShown();
}
let mapAskedFor: JourneyOptions | null = null;
/** A trip known by its rides may have been told without the map, its walks guessed (docs/shared-trips.md#without-the-map). Until the full route is available it is asked for
 *  again, quietly: the page stays where it is and gets the real walks, and what else there is to choose from. */
export async function askWithMap() {
  const { req, conn, options } = journey,
    isGone = () => req !== journey.req || conn !== journey.conn || bodyCls.contains('following');
  if (!conn || !options || !rulesNow()) return;
  if (
    planDecision<string>({
      replan: {
        map: true,
        wanted: !!options.request?.choose?.wanted,
        realtime: !!options.realtime,
        shared: options.shared?.id,
        selected: conn.id,
        blocked: mapAskedFor === options || navigator.onLine === false || isGone(),
        approximate: conn.parts.some((p) => p.type === 'walk' && p.approximate),
      },
    }) !== 'replaceLive'
  )
    return;
  mapAskedFor = options;
  const now = await KanteJourney.again(options, conn).catch(() => null);
  mapAskedFor = null;
  if (isGone() || !now?.shared) return;
  const { step, overview, steps } = journey;
  journey.options = now;
  if (journey.shared) journey.shared = { ...journey.shared, rides: ridesOf(now.shared) };
  journey.conn = now.shared;
  journey.steps = buildSteps(now.shared, journey.dest!.title);
  rowTimesInto(now.shared, journey.steps);
  Object.assign(journey, journey.steps.length === steps.length ? { step, overview } : { step: 0, overview: true });
  Object.assign(tracking, { track: null, autoStep: 0 });
  drawJourney(true);
  refineJourney(req);
  void livePoll();
}
/** The journey on show as it is now; what it returns puts it back, once planning it again (`replan()`) got no answer. */
export function keepShown() {
  const { conn, steps, options, shared, origin, from, query, join, list } = journey,
    { track } = tracking;
  const start = searchState.tripStart,
    opened = tripLayer.isOpen();
  return () => {
    if (options?.request) {
      const snapshot =
        rulesNow() &&
        planDecision<{ allowed: boolean }>({
          restore: {
            list: options.list.map((j) => j.id),
            walk: options.walk?.id,
            selected: conn?.id,
            allowed: foregroundPlan.publicTrip,
            recorded: !!options.request.publicTrip,
          },
        });
      foregroundPlan.restore(options.request, snapshot?.allowed ?? false);
      options.request.publicTrip &&= foregroundPlan.publicTrip;
    }
    Object.assign(journey, {
      conn,
      steps,
      options,
      shared,
      origin,
      from,
      query,
      join,
      list,
      overview: journey.overview || !bodyCls.contains('following'),
    });
    tracking.track = track;
    if (start) {
      searchState.tripStart = start;
      setField('from', start.title);
      startMarker.setLngLat(start.lngLat).addTo(map);
    }
    updateWhenChip();
    drawJourney();
    if (opened && !tripLayer.isOpen()) tripOpened();
    entriesNoted();
    refineJourney(journey.req);
    livePoll();
    globalThis.dispatchEvent?.(new Event('app:live-changed'));
    showToast('Couldn’t replan. Your journey stays as it was.', 5000);
  };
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
  if (bodyCls.contains('home-open') && !bodyCls.contains('journey-mode'))
    return { top: 0, bottom: 0, left: 0, right: 0, ...map.getPadding() };
  const hgt = window.innerHeight,
    top = Math.max(56, topUiBottom()) + 40;
  const covered =
    bodyCls.contains('journey-mode') && !bodyCls.contains('trip-away') ? Math.max(0, hgt - sheet.y) : placeView.covered;
  const bottom = Math.max(40, Math.min(covered + 64, hgt - top - 76)),
    side = window.innerWidth >= 700 && (covered || placeView.side) ? mapSpace.sheet : mapSpace.side;
  return {
    top,
    bottom: Math.max(side > 48 ? 40 : bottom, mapBarSpace() + 12, mapSpace.foot),
    left: side + (TRIP.look && (TRIP.look.still() || (journey.list && side > 48)) ? 36 : 0),
    right: 48,
  };
}
const FLIGHT_ZOOMS = 3,
  LOOK_THERE_MS = 500,
  NEAR_PX = 28,
  CLEAR_PX = 16;
const boundsOf = (coords: LngLat[]) =>
  coords.reduce((bb, c) => bb.extend(c), new maplibregl.LngLatBounds(coords[0], coords[0]));
const fitOptions = (maxZoom: number) => ({
  padding: mapPadding(),
  absolutePadding: true,
  maxZoom,
  bearing: 0,
  pitch: 0,
});
export function fitCoords(coords: LngLat[], maxZoom = 17) {
  if (!coords.length) return;
  const box = boundsOf(coords),
    options = fitOptions(maxZoom),
    zoom = map.cameraForBounds?.(box, options)?.zoom ?? map.getZoom();
  // Far out or in it cuts: a flight asks for the tiles of every zoom it passes, megabytes nobody gets to see, before those it ends at
  map.fitBounds(box, { ...options, duration: Math.abs(zoom - map.getZoom()) > FLIGHT_ZOOMS ? 0 : 700 });
}
type Aim = { center?: maplibregl.LngLatLike; zoom?: number; padding?: Partial<maplibregl.PaddingOptions> };
/** Where the camera went as this journey was asked for: both its ends in view, whose tiles then come while the engine plans. */
let aimed: { req: number; at: Aim } | null = null;
export function fitEnds(from: LngLat, to: LngLat) {
  const at = map.cameraForBounds?.(boundsOf([from, to]), fitOptions(15.5));
  aimed = at ? { req: journey.req, at } : null;
  fitCoords([from, to], 15.5);
}
/** Whether that camera shows all of `coords`, about as large as it could and clear of the sheet as it now lies: no second flight then. */
function inAim(coords: LngLat[], maxZoom: number): boolean {
  const at = aimed?.req === journey.req && coords.length ? aimed.at : null;
  aimed = null;
  const box = at && boundsOf(coords),
    want = box && map.cameraForBounds(box, fitOptions(maxZoom));
  if (!at || !box || !want || want.zoom! - at.zoom! > 0.6) return false;
  // In px from the middle of the view it ends at, flat and north up, wherever the camera is on its way there
  const middle = maplibregl.LngLat.convert(at.center!),
    world = 512 * 2 ** at.zoom!;
  const away = ({ lng, lat }: maplibregl.LngLat) => ({
    x: (mercX(lng) - mercX(middle.lng)) * world,
    y: (mercY(lat) - mercY(middle.lat)) * world,
  });
  const off = away(map.getCenter());
  if (
    !map.isMoving() &&
    (Math.abs(map.getZoom() - at.zoom!) > 0.05 || Math.hypot(off.x, off.y) > 4 || map.getPitch() || map.getBearing())
  )
    return false; // moved by hand meanwhile
  const p = mapPadding(),
    is = { top: 0, bottom: 0, left: 0, right: 0, ...((map.isMoving() && at.padding) || map.getPadding()) }; // (where the middle lies)
  const x = (innerWidth + is.left - is.right) / 2,
    y = (innerHeight + is.top - is.bottom) / 2;
  const low = innerWidth < 700 ? sheet.y - CLEAR_PX : innerHeight - p.bottom + NEAR_PX; // (the sheet grows a little with its list: no reason to move)
  return [box.getNorthWest(), box.getSouthEast()]
    .map(away)
    .every(
      (q) =>
        x + q.x >= p.left - NEAR_PX &&
        x + q.x <= innerWidth - p.right + NEAR_PX &&
        y + q.y >= p.top - NEAR_PX &&
        y + q.y <= low,
    );
}
export function fitJourney() {
  const steps = journey.steps,
    all = [...steps.flatMap(stepCoords), ...(journey.list ? friendPaths().flat() : [])];
  requestAnimationFrame(() => {
    const zoom = steps.some((st) => st.type === 'ride') ? 15.5 : 17;
    if (journey.steps === steps && journey.overview && !sheet.focus && !inAim(all, zoom)) fitCoords(all, zoom);
  });
}
export const fitStep = (i: number) =>
  ((st) => st && fitCoords(stepCoords(st), st.type === 'ride' ? 15.5 : 17))(journey.steps[i]);
function timetableMessage(meta: Meta | null) {
  const day = (d: string) =>
    dayLabel(fromSwiss(d, '12:00')).replace(/^(Today|Tomorrow|Yesterday)$/, (w) => w.toLowerCase());
  const asked = journey.query.date || swissDate(nowMs()),
    what = `The timetable for ${day(asked)} isn't available`;
  return meta?.validTo && asked > meta.validTo
    ? `${what} yet — it covers trips until ${day(meta.validTo)}.`
    : meta?.validFrom && asked < meta.validFrom
      ? `${what} — it covers trips from ${day(meta.validFrom)}.`
      : `${what}.`;
}
function showPlanFail(msg: string, retry: boolean, restore?: boolean, allowCopy = false) {
  Object.assign(sheet, { msg, retry });
  renderSheet();
  if (sheetDetent !== 'low' && (!allowCopy || !jBody.querySelector('.jcopy'))) placeSheet('low', true);
  if (restore && !retry) restored(false, true);
}
let askedStartFor: JourneyDest | null = null;
export async function startJourney(
  r: JourneyDest,
  replanned?: boolean,
  origin?: JourneyOrigin,
  shared?: SharedJourney,
  restore?: boolean,
  back?: () => void,
  on?: Aboard | null,
  retry = false,
) {
  if (!retry) foregroundPlan.cancel();
  const id = ++journey.req,
    stale = () => id !== journey.req;
  const setMsg = (msg: string, retry = false) => {
    Object.assign(sheet, { msg, retry });
    renderSheet();
  };
  closeLine();
  stopFollowing();
  const prevOrigin = replanned ? keptOrigin(journey.origin) : null,
    centre = map.getCenter().toArray() as LngLat;
  const here = fixComing() ? null : hereLately(),
    fromYou = !origin && !searchState.tripStart && !here,
    centreNow = fromYou && !prevOrigin;
  const noPlace =
      !rulesNow() ||
      !planDecision<{ mapStart: boolean }>({
        launch: {
          zoom: map.getZoom(),
          mapChosen: !openedOnFallback || viewChosenYet(),
          distanceM: distM(centre, r.lngLat),
        },
      }).mapStart,
    waitFix = fromYou && (!prevOrigin || !!userLngLat) && fixComing();
  const asking = !waitFix && fromYou && ((centreNow && noPlace) || askedStartFor === r);
  const pickedOrigin =
    waitFix || asking ? null : origin || planOrigin(prevOrigin, searchState.tripStart, here, () => centre, fixTime());
  Object.assign(journey, {
    dest: r,
    shared: (!restore && shared) || null,
    conn: null,
    steps: [],
    options: null,
    list: false,
    more: null,
    origin: pickedOrigin,
    from: pickedOrigin ? pickedOrigin.label : waitFix ? 'Your location' : '',
  });
  SLOTS.render('journey.started', (fn) => fn(r));
  if (!restore) restoreDropped();
  const wasOpen = bodyCls.contains('journey-mode'),
    following = bodyCls.contains('following');
  [sheet.focus, tracking.track] = [null, null];
  for (const fn of [
    planOpened,
    updateWhenChip,
    clearOpen,
    refreshOverlays,
    () => SLOTS.render('journey.changed', (f) => f()),
    () => setPlanOpen(true),
    () => bodyCls.add('journey-mode'),
    () => setMenu(false),
    placeUserDot,
  ])
    fn();
  jBar.innerHTML = '';
  byId('jDep').textContent = byId('jArr').textContent = '--:--';
  setMsg('Finding a connection…');
  const showResults = !!shared || (!!journey.origin && !restore && !following);
  if (!wasOpen) openSheet(showResults ? 'mid' : 'low');
  else if (sheetDetent === 'full' && overSearch()) placeSheet('low', true);
  else if (showResults && sheetDetent === 'low') placeSheet('mid', true);
  [vehMarker, nowMarker].forEach((m) => m.remove());
  setRoute([]);
  // To the destination only while the start is not known: from the plan on, both are in view
  if (!replanned && !journey.origin)
    waitFix ? setTimeout(() => !stale() && !journey.origin && flyTo(r.lngLat, 14), LOOK_THERE_MS) : flyTo(r.lngLat, 14);
  [journey.progressTimer, journey.liveTimer].forEach(clearInterval);
  Object.assign(journey, { progressTimer: setInterval(tick, 5000), liveTimer: setInterval(livePoll, 30000) });
  vehStop();
  if (waitFix) {
    setMsg('Finding where you are…');
    inputs.from.placeholder = 'Your location';
    await whenLocated();
    if (stale()) return;
    const you = hereLately();
    journey.origin = you || prevOrigin || !noPlace ? planOrigin(prevOrigin, null, you, () => centre, fixTime()) : null;
    if (!you && !prevOrigin) inputs.from.placeholder = 'Map centre';
    journey.from = journey.origin ? journey.origin.label : '';
    if (journey.origin) {
      planOpened();
      setMsg('Finding a connection…');
      if (sheetDetent === 'low' && !restore && !following && innerHeight >= 520) placeSheet('mid', true); // as with a start known at once
    }
  }
  if (!journey.origin) {
    const first = askedStartFor !== r;
    askedStartFor = r;
    setMsg('Where are you starting from? Pick a start above, or turn on location.');
    inputs.from.placeholder = 'Where from?';
    if (first) {
      if (replanned) flyTo(r.lngLat, Math.max(map.getZoom(), 14));
      uncoverSearch();
      inputs.from.focus();
      const off = onFix(() =>
        setTimeout(() => {
          if (askedStartFor !== r || journey.dest !== r || journey.conn) return off();
          if (hereNow()) {
            off();
            void startJourney(r, true);
          }
        }, 0),
      );
    }
    return;
  }
  askedStartFor = null;
  // Not before the home sheet, which hears of the journey in a microtask, has kept its own view for Back and given its space free
  if (!replanned && !following) ((a) => queueMicrotask(() => !stale() && fitEnds(a, r.lngLat)))(journey.origin.ll);
  const join = journey.join;
  if (join) joinPlanned();
  const from = journey.origin.ll,
    asked = journey.origin.query || journey.query,
    via = journey.via,
    station = restore ? undefined : linkedStation(from, r, via),
    publicPoints = !shared && !restore && publicRoute(from, r.lngLat, viasOf(via));
  try {
    startPlatforms();
    const planned = join
      ? joinPlans(from, r, join.friend)
      : on
        ? planAboard(on, r, via)
        : KanteJourney.plans(
            station ?? from,
            r,
            { ...asked, strictWalk: true },
            shared,
            via,
            !!station || publicPoints,
            foregroundPlan,
            retry,
          );
    if (publicPoints && !join && !on)
      warmStations([from, ...viasOf(via).map((v) => v.lngLat), r.lngLat], asked.date, planned);
    const opts = await planned;
    if (stale()) return;
    if (!opts && back) return back();
    if (viaLeftOut(opts)) sayViaLeftOut();
    if (!opts) {
      const day = journey.query.date || swissDate(nowMs()),
        meta = await KANTE.ready(true).catch(() => null);
      if (stale()) return;
      const { outside: outOfRange } = planDecision<{ outside: boolean }>({
        outcome: { day, validFrom: meta?.validFrom, validTo: meta?.validTo, noRoute: true },
      });
      return showPlanFail(
        outOfRange
          ? timetableMessage(meta)
          : journey.query.windowS
            ? 'No journeys in this range. Try a wider time range or change your walking limit.'
            : 'No connection found. Try another time or change your walking limit.',
        false,
        restore,
      );
    }
    const found = !!(shared && opts.shared),
      // (a station that is no more has no name to say)
      changes = ((shared && opts.changes) || []).filter((c) => c.stop),
      gone = changes.filter((c) => c.depNow == null).map(changeText)[0];
    // (a link says no more of a line than to know it by)
    if (journey.shared && opts.shared) journey.shared = { ...journey.shared, rides: ridesOf(opts.shared) };
    const opening = planDecision<{ selected: string | null }>({
      open: {
        linked: !!shared,
        restoring: !!restore,
        shared: shared && opts.shared?.id,
        best: opts.best.id,
      },
    });
    const choices = new Map([opts.best, opts.shared].map((j) => [j?.id, j]));
    const selected = opening.selected == null ? null : choices.get(opening.selected);
    if (selected) {
      // its line first: the list and MapLibre's own line take far longer
      try {
        quickLine(stepFeatures(buildSteps(selected, r.title), false), currentTheme() === 'dark');
      } catch (e) {
        console.warn(e);
      }
      await painted();
      if (stale()) return;
    }
    journey.options = opts;
    if (join) {
      journey.query = opts.request.body.arriveBy ? join.query : { mode: 'dep', date: '', time: '' };
      updateWhenChip();
    }
    if (!selected) return setMsg(gone || 'The shared connection is no longer offered.');
    const nowFollowing = bodyCls.contains('following');
    Object.assign(journey, {
      tab: selected === opts.walk ? 'walk' : 'pt',
      list: !found && !(shared && !restore) && (optionCount() > 1 || !!join) && !nowFollowing,
    });
    if (
      sheetDetent === 'low' &&
      (!showResults || innerHeight < 520) &&
      (journey.list || (!restore && !shared && !nowFollowing))
    )
      placeSheet(overSearch() ? 'full' : 'mid', true);
    renderJourney(selected, r.title);
    if (join && !opts.list.some(meetingOf)) showToast('You can’t catch their trains from here');
    if (restore) restored(found, false, gone);
    if (found && changes.length) showToast(changeText(changes[0]), 8000);
    refineJourney(id);
    livePoll();
  } catch (e) {
    if (stale()) return;
    if (KANTE?.failure(e) === 'private') {
      const isSoon = KANTE?.isSoon(e);
      const msg = KANTE?.noPaths(e)
        ? isSoon
          ? 'The paths with few or no stairs are still loading on this device. Try again in a moment.'
          : 'The paths with few or no stairs could not be loaded on this device. Check the connection and free storage.'
        : isSoon
          ? 'The timetable is still loading on this device. Try again in a moment.'
          : 'This trip needs data that is not available on this device. Try choosing two stops in search.';
      if (back) return (back(), void showToast(msg, 8000));
      return showPlanFail(msg, true, restore, true);
    }
    const refusal =
        e instanceof Error && e.message === 'This engine does not support flexible journeys yet.'
          ? e.message
          : viaRefusal(e),
      why = engineFailure(e),
      days = noTimetable(e),
      ours = !days && !why && !KANTE?.failure(e);
    if (ours) console.error('Planning the journey failed:', e);
    const outcome = rulesNow()
      ? planDecision<{ restore: boolean; retry: boolean }>({
          outcome: { outside: days, refusal: !!refusal, unavailable: why === 'off', back: !!back },
        })
      : { restore: !!back, retry: true };
    if (back && outcome.restore) return (back(), void (refusal && showToast(refusal, 8000)));
    const meta = days ? await KANTE.ready(true) : null;
    if (stale()) return;
    const msg = days
      ? timetableMessage(meta)
      : refusal
        ? refusal
        : why
          ? engineMessage(why, 'Journeys')
          : ours
            ? 'Something went wrong while looking for connections.'
            : 'No public transport connection found for this trip.';
    showPlanFail(msg, outcome.retry, restore, true);
  }
}
/** What is planned next leaves now, and from where you are once you are on the trip, whatever start and time were picked. */
export function leaveFromHere(atStop = false) {
  journey.query = { mode: 'dep', date: '', time: '' };
  if (!searchState.tripStart || !(atStop || (tracking.track && gpsOn() && userLngLat))) return;
  searchState.tripStart = null;
  setField('from', '');
  startMarker.remove();
}
let viaPlan: { req: number; on: Aboard | null; from: JourneyOrigin | null; back: () => void } | null = null;
/** Under way, plans again as the via changed from `was`: on from the vehicle you are on, else from where you are (without GPS: `startAgain`). With no way on, the journey
 *  stays as it was. False when you are neither on a vehicle nor following the trip. */
export function replanVia(was: JourneyVia | null, origin?: JourneyOrigin): boolean {
  // (changed again before the last such plan is there: no journey is on show to tell the vehicle by)
  const last = !journey.conn && viaPlan?.req === journey.req ? viaPlan : null,
    on = last ? last.on : aboardNow();
  if (!last && !on && !(journey.conn && bodyCls.contains('following'))) return false;
  const back = last?.back ?? ((kept) => () => (setVia(was, false), kept()))(keepShown());
  const begun = !last && (!!on || nowMs() >= journeyStart()),
    from = last ? last.from : on ? fromStop(on.last) : begun ? startAgain() : null;
  if (begun) leaveFromHere(!!from);
  void startJourney(journey.dest!, true, from ?? origin, undefined, undefined, back, on);
  viaPlan = { req: journey.req, on, from, back };
  return true;
}
export function retryJourney() {
  if (!journey.dest) return;
  const want = restoring();
  void startJourney(
    journey.dest,
    true,
    (want ? journey.origin : keptOrigin(journey.origin)) || undefined,
    want || journey.shared || undefined,
    !!want,
    undefined,
    undefined,
    true,
  );
}
/** The list on show is "Leave now" and every departure on it has left: the phone was locked meanwhile. */
function listGone() {
  const { options, query, origin } = journey;
  if (!rulesNow() || !journey.dest || !options || !journey.list || journey.tab !== 'pt') return false;
  const departures = options.list.map((c) => {
    const ride = ridesOfConn(c)[0];
    return (ride && liveMs(ride.from, 'dep')) ?? c.t0;
  });
  return (
    planDecision<string>({
      replan: {
        blocked: document.hidden || navigator.onLine === false || !!(query.date || query.time || origin?.query),
        wanted: !!journey.shared,
        joined: !!journey.join,
        following: bodyCls.contains('following') || !!vehicleFollowing(),
        aboard: onboardState().kind !== 'idle' || !!isOnboard(journey.conn),
        departures,
        now: nowMs(),
      },
    }) === 'replace'
  );
}
async function replanGone() {
  const { req } = journey;
  if (!listGone()) return;
  // (where you were when it was locked is not where you leave from now: without a new position the list stays)
  if (!searchState.tripStart && userLngLat) await whenLocated();
  if (!searchState.tripStart && journey.origin?.label === 'Your location' && !hereNow()) return;
  if (req === journey.req && listGone())
    void startJourney(journey.dest!, true, undefined, undefined, undefined, keepShown(), undefined, true);
}
export function start() {
  if (window.ResizeObserver) new ResizeObserver(() => renderBar()).observe(jBar);
  addEventListener('online', () => {
    if (sheet.retry && sheet.msg && journey.dest && !journey.conn) retryJourney();
    else void replanGone();
  });
  document.addEventListener('visibilitychange', () => void replanGone());
  jBar.addEventListener('click', (e) => {
    if (!journey.conn || !journey.steps.length) return;
    const geo = barLayout(),
      x = e.clientX - jBar.getBoundingClientRect().left,
      zone = barTargets(geo.segs, geo.W).find((z) => x < z.hi);
    if (zone?.kind === 'ride') {
      const rides = zone.parts.map((i) => geo.segs[i] as BarRide),
        now = progressTime().t;
      const seg = rides.find((s) => followsRide(s.ride)) || rides.find((s) => s.b > now) || rides.at(-1)!;
      const k = journey.steps.findIndex((st) => st.type === 'ride' && st.s === seg.ride);
      if (k >= 0) return toggleRide(k);
    }
    const t = geo.tAt(x),
      i = journey.steps.reduce((best, st, k) => (st.t0 != null && st.t0 <= t ? k : best), 0);
    goToStep(t >= geo.t1 - 1000 ? journey.steps.length - 1 : i);
  });
}
