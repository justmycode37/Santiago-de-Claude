import { KANTE } from '../engine.ts';
import { KanteJourney, type Journey, type JourneyOptions, type JourneyRide } from '../engine-journey.ts';
import { KANTE_LIVE } from '../live.ts';
import { loadTrain, type TrainCoach, type TrainCrowd, type TrainShown } from '../train-formation.ts';
import { gpsOn, recentFixList, userLngLat } from './location.ts';
import { RIDE_DETECT, type RideMatch, type RidePace } from './ride-detect.ts';
import { journey, searchState, sheet, tracking, type JourneyDest, type JourneyMoreDir, type JourneyTab } from './state.ts';
import { appSettingsAction, showToast } from '../toast.ts';
import { fromSwiss, swissDate } from '../swiss-time.ts';
import { jBody, jFoot, jHead, journeyEl, refreshRouteHighlight } from './journey-map.ts';
import {
  dayLabel, endOf, fmtTime, hasForecast, isRide, journeyEnd, journeyStart, kDur, kDurExact, lateMin,
  levelChange, lineLabel, lineVars, liveMs, modeOf, planMs, spareOf, startOf, stopName,
  type JourneyChangeStep, type JourneyDirection, type JourneyRideStep, type JourneyStep, type JourneyWalkStep, type LineLike, type StopTime,
} from './journey-steps.ts';
import { liveParts, replan } from './live-line.ts';
import { buzzAtStop } from '../alight-buzz.ts';
import { livePoll, liveStale, rideTrip } from './live-engine.ts';
import { ACCESS, STEP_FREE_UNKNOWN, continuesAs, earlyText, headwayText, officialShort, rowNotes, stepFreeUnknown, topAlerts, walkAlerts, walkFeatures } from './journey-notes.ts';
import { developerMode } from '../dom.ts';
import { fmtDist } from '../util.ts';
import { lengthKm } from '../geo.ts';
import { cap, compassWord, levelShort } from './live-vehicles.ts';
import {
  MODE_K, MODE_NAME, STEP_K, chainIcon, h, kBadge, kBtn, kDelay, kIcon, kPlat, kSaid, kSeen,
  openDirs, openStops, openWays, overSearch, placeSheet, quayOf, setDetent, sheetDetent, type KIconName, type Quay,
} from './sheet.ts';
import { fareRow, focusDir, journeyHeadline, overview, shareJourney, sharedWhen, showQuay, startFollowing, ticketLink } from './journey-actions.ts';
import { copyFor, planChanged, type JourneyCopy } from './journey-copy.ts';
import { candidateOf, fitJourney, goToStep, nearTrips, renderBar, renderJourney, retryJourney, startJourney, tripKey, updatePillTimes } from './pill.ts';
import { followsRide, stopFollowing, toggleRide } from './vehicle-follow.ts';
import { endJourney, refineJourney, rowSteps } from './routing.ts';
import { trainAtRide } from './station-walk.ts';
import { SETTINGS } from '../settings.ts';
import { loadShelter, outside as outsideOf, shelterKnown, type OutsideWait } from '../outside.ts';
import { PRICING_HISTORY } from '../pricing-history.ts';
import { SLOTS } from '../extensions/slots.ts';
import { refreshSave, saveButton } from './saved-journeys-ui.ts';
import { followLayer, tripClosed, tripOpened } from './journey-nav.ts';
import { setFollowing } from './trip-ends.ts';
import { nowMs, toNow } from '../now.ts';
import * as reminders from './trip-reminders.ts';
import { speedOf } from '../gps-filter.ts';
import { AlertSeverity, Mode, WalkKind, type ChangeStop, type Line, type OtherWay, type StopCall, type Trip } from '../kante-api.ts';
import { announce, focusOn } from '../announce.ts';
import { LAYERS } from '../layers.ts';
import { rememberMode } from './time-picker.ts';

// ---- Boarding strip (train coach order & crowding) ----
const COACH_KINDS = { coach: 'Coach', loco: 'Loco', restaurant: 'Dining', sleeper: 'Sleeper', luggage: 'Luggage', other: 'Unit' } as const;
const RETRY_MS = [2000, 6000, 15000, 40000];
interface Strip { key: string; el: HTMLElement; expires: number; resume: (() => void) | null }
const strips = new WeakMap<JourneyRideStep, Strip>();

function coachCell(c: TrainCoach) {
  const kind = COACH_KINDS[c.kind];
  const cls = c.cls === 12 ? '1/2' : c.cls ? String(c.cls) : '';
  const label = c.kind === 'coach' && cls ? cls : [kind, cls].filter(Boolean).join(' ');
  const sector = h('small', null, c.sectors.join('·') || '—');
  const big = h('b', c.cls === 1 || c.cls === 12 ? 'first' : null, label);
  sector.translate = false;
  if (c.kind === 'coach' && cls) big.translate = false;
  sector.setAttribute('aria-hidden', 'true');
  big.setAttribute('aria-hidden', 'true');
  const cell = h('div', 'coach-cell', sector, big,
    c.business ? h('small', null, 'Business') : null,
    c.closed || c.declassed ? h('small', null, c.closed ? 'Closed' : 'Open to all') : null);
  cell.title = [c.number ? `Coach ${c.number}` : kind, cls && `Class ${cls}`,
    c.sectors.length ? 'Sector ' + c.sectors.join(', ') : 'Sector unknown'].filter(Boolean).join(', ');
  cell.setAttribute('role', 'listitem');
  return cell;
}

function crowdLevel(cls: string, level: TrainCrowd | null) {
  if (!level) return null;
  const bars = h('span', 'crowd-bars', [1, 2, 3].map((n) => h('i', n <= level ? 'filled' : null)));
  bars.setAttribute('aria-hidden', 'true');
  return h('span', 'crowd-level', bars, `${cls} ${['', 'low', 'moderate', 'high'][level]}`);
}

const hhmmFuture = (iso?: string | null) => {
  const d = iso ? new Date(iso) : null;
  return d && !isNaN(+d) && +d > Date.now() ? d.toLocaleTimeString('de-CH', { timeZone: 'Europe/Zurich', hour: '2-digit', minute: '2-digit' }) : '';
};

function showTrain(el: HTMLElement, data: TrainShown, retrying: boolean, again: () => void) {
  const coaches = data.coaches || data.unplacedCoaches;
  const heading = data.coaches ? 'Platform sector · Coach class' : 'Coach order · Sectors unknown';
  const order = coaches ? h('div', 'coach-order', coaches.map(coachCell)) : null;
  if (order) { order.tabIndex = 0; order.setAttribute('role', 'list'); order.setAttribute('aria-label', heading); }
  const crowd = data.crowd, failed = data.missing === 'failed';
  const retryBtn = () => {
    const b = h('button', 'coach-retry', 'Try again');
    b.type = 'button';
    b.onclick = (e) => { e.stopPropagation(); again(); };
    return b;
  };
  if (!coaches && !crowd && !data.retry && (data.missing === 'operator' || data.missing === 'none' || data.missing === 'nokey')) {
    el.replaceChildren(h('div', 'coach-caption', 'No coach order or crowding forecast is published for this train'));
    return;
  }
  const avail = hhmmFuture(data.availableFrom);
  const status = coaches ? heading
    : data.missing === 'pending' ? `Coach order is published about 3 hours before the train starts${avail ? ` (from ${avail})` : ''}`
    : failed ? (retrying ? 'Loading coach order…' : 'Coach order couldn’t be loaded')
    : 'No coach order is published for this train';
  el.replaceChildren(h('div', 'coach-caption', status, (failed || data.missing === 'pending') && !retrying ? retryBtn() : null));
  if (order) el.append(order);
  el.append(crowd
    ? h('div', 'coach-caption crowd-forecast', 'Expected crowding', crowdLevel('1st', crowd.first), crowdLevel('2nd', crowd.second))
    : data.crowdFailed
      ? h('div', 'coach-caption', retrying ? 'Loading crowding…' : 'Crowding couldn’t be loaded', retrying || failed || data.missing === 'pending' ? null : retryBtn())
      : h('div', 'coach-caption', 'No crowding forecast for this train'));
}

function boardingStrip(st: JourneyRideStep) {
  const leg = st.s.legs[0];
  if (!leg?.line || leg.line.mode !== Mode.RAIL) return null;
  const stop = st.s.from;
  const key = [leg.tripId, leg.serviceDate, stop.aimedDep ?? stop.dep, stop.quay?.label, stop.quay?.sectors].join('|');
  const cached = strips.get(st);
  if (cached?.key === key && cached.expires > Date.now()) {
    const resume = cached.resume;
    cached.resume = null;
    if (resume) setTimeout(resume, 0);
    return cached.el;
  }
  const train = trainAtRide(st, 'board');
  if (!train) return null;
  const el = h('div', 'boarding-strip');
  const strip: Strip = { key, el, expires: Date.now() + 180000, resume: null };
  strips.set(st, strip);
  el.append(h('div', 'coach-caption', 'Loading coach order…'));
  const current = () => strips.get(st) === strip;
  let timer: ReturnType<typeof setTimeout> | null = null, asked = 0;
  const ask = (n: number, fresh = false) => {
    if (timer) { clearTimeout(timer); timer = null; }
    strip.resume = null;
    const mine = ++asked;
    void loadTrain(train, KANTE, fresh).then((data) => {
      if (!current() || mine !== asked) return;
      const retrying = !!data.retry && n < RETRY_MS.length;
      showTrain(el, data, retrying, () => { el.replaceChildren(h('div', 'coach-caption', 'Loading coach order…')); ask(0, true); });
      const later = (ms: number, next: number) => {
        timer = setTimeout(() => {
          timer = null;
          if (!current() || mine !== asked) return;
          if (el.isConnected) ask(next); else strip.resume = () => ask(next);
        }, ms);
      };
      if (retrying) later(RETRY_MS[n], n + 1);
      else if (data.missing === 'pending' && data.availableFrom) {
        const wait = Date.parse(data.availableFrom) + 20000 - Date.now();
        if (wait > 0 && wait < 3 * 3600e3) later(wait, 0);
      }
    });
  };
  ask(0);
  return el;
}

// ---- Leeway (other ways & shared-stop ladders) ----
interface Way { kind: 'ride' | 'stay' | 'walk'; line?: Line; headsign?: string; board?: StopCall; alight?: StopCall; walkS: number; dep: number; arr: number }
type Shared = ChangeStop & { alight: StopCall; board: StopCall };
type Lane = { line: LineLike; kind: 'full' | 'in' | 'out' | 'end'; dot?: boolean } | null;

const spareText = (s: number) => (s < 0 ? 'too late' : s < 60 ? 'tight' : `${Math.floor(s / 60)} min to spare`);
const wayOf = (w: OtherWay): Way => {
  const base = { walkS: w.walkS, dep: w.dep, arr: w.arr };
  if (w.way.case === 'ride') { const v = w.way.value; return { ...base, kind: 'ride', line: v.line, headsign: v.headsign, board: v.board, alight: v.alight }; }
  if (w.way.case === 'stay') { const v = w.way.value; return { ...base, kind: 'stay', line: v.line, headsign: v.headsign, alight: v.alight }; }
  return { ...base, kind: 'walk' };
};
const otherWaysOf = (st: JourneyRideStep): Way[] => (st.s.legs.length === 1 ? (st.s.legs[0].otherWays || []).map(wayOf) : []);

function ladderOf(st: JourneyChangeStep): Shared[] {
  const all = (st.prev.legs[st.prev.legs.length - 1].changeStops || []).filter((c): c is Shared => !!c.alight && !!c.board);
  return all.filter((c) => c.planned || c.spareS >= 0).length > 1 || all.some((c) => c.planned && c.walkS === 0) ? all : [];
}

function laddersAround(steps: { type: string }[], i: number) {
  const at = (k: number) => (steps[k]?.type === 'change' ? ladderOf(steps[k] as JourneyChangeStep) : []);
  const before = at(i - 1), after = at(i + 1);
  return { before: before.length ? before : null, after: after.length ? after : null };
}

function ownStops(s: JourneyRide, before: Shared[] | null, after: Shared[] | null): [number, number] {
  let lo = 1, hi = s.stops.length - 1;
  if (before) lo = Math.max(lo, (s.seqIdx[0].get(before[before.length - 1].board.seq) ?? 0) + 1);
  if (after) hi = Math.min(hi, s.seqIdx[s.legs.length - 1].get(after[0].alight.seq) ?? hi);
  return [lo, Math.max(lo, hi)];
}

function leewayToggle(key: string, rerender: () => void, ...kids: (Node | string | null)[]) {
  const open = openWays.has(key);
  const b = kBtn('expander leeway', null, () => {
    if (open) openWays.delete(key); else openWays.add(key);
    rerender();
  }, kIcon(open ? 'up' : 'down', 16), ...kids);
  b.setAttribute('aria-expanded', String(open));
  return b;
}

function rideWays(st: JourneyRideStep, i: number, last: boolean, rerender: () => void) {
  const ways = otherWaysOf(st);
  if (!ways.length) return null;
  const gs: { key: string; ways: Way[] }[] = [];
  for (const w of ways) {
    const key = w.kind === 'ride' ? `ride|${w.line!.category}|${w.line!.name}|${w.board ? stopName(w.board) : ''}|${w.alight ? stopName(w.alight) : ''}` : w.kind;
    const g = gs.find((x) => x.key === key);
    if (g) g.ways.push(w); else gs.push({ key, ways: [w] });
  }
  const badgeOf = (w: Way) => kBadge(KanteJourney.line(w.line!, w.headsign || ''));
  const seen = new Set<string>(), marks: (Node | string)[] = [];
  for (const g of gs) {
    const w = g.ways[0];
    if (w.kind === 'walk') continue;
    const id = `${w.line!.category}|${w.line!.name}`;
    if (seen.has(id) || seen.size >= 4) continue;
    seen.add(id);
    marks.push(badgeOf(w));
  }
  const key = 'w' + i, walk = gs.some((g) => g.key === 'walk');
  const btn = leewayToggle(key, rerender, h('span', null, 'Or'), ...marks, walk ? h('span', null, marks.length ? '· walk' : 'walk') : null);
  if (!openWays.has(key)) return btn;
  const nextDep = st.nextRide ? liveMs(st.nextRide.s.from, 'dep') : null;
  const depSec = nextDep != null ? nextDep / 1000 : null;
  const endOf = (x: Way) => (last ? `there ${fmtTime(x.arr * 1000)}` : depSec != null ? spareText(depSec - x.arr) : '');
  const rows = gs.map((g) => {
    const w = g.ways[0], end = endOf(w), onFoot = w.walkS >= 60 ? `${kDur(w.walkS)} on foot` : '';
    if (w.kind === 'ride') {
      const later = g.ways.slice(1).map((x) => `${fmtTime(x.dep * 1000)} (${endOf(x)})`);
      return h('li', 'way', h('div', 'way-head', badgeOf(w), h('b', null, fmtTime(w.dep * 1000))),
        h('div', 'way-meta', [`${stopName(w.board!)} → ${stopName(w.alight!)}`, onFoot, end, later.length ? `also ${later.join(', ')}` : ''].filter(Boolean).join(' · ')));
    }
    const head = w.kind === 'stay' ? [badgeOf(w), h('b', null, `Stay on to ${stopName(w.alight!)}`)] : [kIcon('walk', 16), h('b', null, `Walk ${kDur(w.walkS)}`)];
    return h('li', 'way', h('div', 'way-head', ...head), h('div', 'way-meta', [w.kind === 'stay' && onFoot ? `then ${onFoot}` : '', end].filter(Boolean).join(' · ')));
  });
  return h('div', 'leeway-box', btn, h('p', 'ways-note', last ? 'Each gets you there about as soon' : 'Each still makes the next connection'), h('ol', 'ways', rows));
}

const laneEl = (l: Lane, n: number) => (l ? lineVars(h('i', `lad-lane l${n} ${l.kind}`, l.dot ? h('i', 'tl-stopdot') : null), l.line) : null);
const ladRow = (time: string, lanes: [Lane, Lane], main: (Node | string | null)[], cls = '', swap: string | null = null) =>
  h('div', 'lad-row' + (cls ? ' ' + cls : ''), h('span', 'tl-time', time ? h('b', null, time) : null),
    h('span', 'lad-rails', laneEl(lanes[0], 0), laneEl(lanes[1], 1), swap ? h('i', 'lad-swap ' + swap) : null),
    h('div', 'lad-main', ...main));

function ladderBlock(st: JourneyChangeStep, i: number, head: Node, extras: Node[], active: boolean, rerender: () => void, warn: Node | null = null) {
  const ladder = ladderOf(st), a = st.prev, b = st.next, aLeg = a.legs[a.legs.length - 1], lb = b.line;
  const la = a.legs.length > 1 ? KanteJourney.line(aLeg.line, aLeg.headsign) : a.line, aTo = aLeg.headsign;
  const works = ladder.filter((c) => c.planned || c.spareS >= 0);
  const planned = ladder.find((c) => c.planned) || works[0];
  const key = 'c' + i, folded = works.length > 2 && !openWays.has(key);
  const ends = stopName(ladder[ladder.length - 1].alight) === aTo;
  const li = h('li', 'tl-ladder' + (active ? ' active' : ''));
  li.append(ladRow('', [{ line: la, kind: 'full' }, { line: lb, kind: 'in' }], [head]));
  let warned = false;
  const row = (c: Shared, last: boolean) => {
    const ok = c.planned || c.spareS >= 0, there = stopName(c.alight), board = stopName(c.board);
    const arr = liveMs(c.alight, 'arr'), dep = liveMs(c.board, 'dep');
    const lanes: [Lane, Lane] = [{ line: la, kind: last && ends ? 'end' : 'full', dot: true }, { line: lb, kind: 'full', dot: true }];
    if (!ok) {
      const why = dep != null && arr != null && dep < arr ? `${lineLabel(lb)} leaves first` : `${lineLabel(lb)} ${fmtTime(dep)} · ${spareText(c.spareS)}`;
      return ladRow(fmtTime(arr), lanes, [h('span', 'lad-only', there), h('small', 'lad-meta', why)], 'mid no');
    }
    const said = c.planned && warn;
    if (said) warned = true;
    const walk = c.walkS > 0 ? h('span', 'chain-walk lad-walk', kIcon('walk', 14), kDur(c.walkS)) : null;
    const status = h('span', 'lad-spare', ...(c.planned ? [h('span', 'tag strong', 'Planned'), said ? '' : ' ' + spareText(c.spareS)] : [spareText(c.spareS)]));
    return ladRow(fmtTime(arr), lanes, [
      h('div', c.planned ? 'lad-name plan' : 'lad-name', there),
      h('div', 'lad-meta', walk, `${lineLabel(lb)} ${fmtTime(dep)}${board !== there ? ' from ' + board : ''} · `, status),
      said ? warn : null,
    ], '', (c.planned ? 'plan' : 'ok') + (walk ? ' walk' : ''));
  };
  if (folded) {
    li.append(row(planned, false));
    const others = works.filter((c) => c !== planned).map((c) => stopName(c.alight));
    li.append(ladRow('', [{ line: la, kind: 'full' }, { line: lb, kind: 'full' }], [leewayToggle(key, rerender, h('span', null, `Also at ${others.join(', ')}`))], 'fold'));
  } else {
    const own = [...b.seqIdx[0].entries()].map(([seq, k]) => ({ seq, call: b.stops[k] }));
    ladder.forEach((c, n) => {
      const prior = n ? ladder[n - 1].board.seq : -1;
      for (const o of own) {
        if (o.seq > prior && o.seq < c.board.seq && !ladder.some((x) => x.board.seq === o.seq)) {
          li.append(ladRow('', [{ line: la, kind: 'full' }, { line: lb, kind: 'full', dot: true }],
            [h('span', 'lad-only', stopName(o.call)), h('small', 'lad-meta', `${lineLabel(lb)} only`)], 'mid'));
        }
      }
      li.append(row(c, n === ladder.length - 1));
    });
    if (works.length > 2) li.append(ladRow('', [ends ? null : { line: la, kind: 'full' }, { line: lb, kind: 'full' }], [leewayToggle(key, rerender, h('span', null, 'Fewer stops'))], 'fold'));
  }
  if (warn && !warned) extras = [warn, ...extras];
  const gone = ends && !folded;
  if (extras.length) li.append(ladRow('', [gone ? null : { line: la, kind: 'full' }, { line: lb, kind: 'full' }], extras));
  li.append(ladRow('', [gone ? null : { line: la, kind: 'out' }, { line: lb, kind: 'full' }],
    [h('small', 'lad-meta', `${lineLabel(la)} ${ends ? 'ends at' : 'goes on to'} ${aTo}`)], 'tail'));
  const jog = lineVars(h('div', 'lad-jog'), lb);
  jog.innerHTML = '<svg width="42" height="24" viewBox="0 0 42 24" aria-hidden="true"><path d="M34 0 C34 12 8 12 8 24" fill="none" style="stroke: var(--Lbar); stroke-width: 16px"/></svg>';
  li.append(jog);
  return li;
}

// ---- "Already on board?" ----
const { rank, recentFixes, headingOf, snapshot } = RIDE_DETECT;
export interface OnboardPick {
  trip: Trip; at: number; match: RideMatch; next: string | null;
  distM: number | null; track: boolean; turn: number | null; toward: boolean | null;
}
type OnboardState =
  | { kind: 'idle' }
  | { kind: 'busy'; what: 'find' | 'plan' }
  | { kind: 'pick'; picks: OnboardPick[]; walkFirst: boolean }
  | { kind: 'fail'; why: 'gps' | 'down' | 'noroute'; line?: Line }
  | { kind: 'chosen'; conn: Journey; pick: OnboardPick };

let run: { key: JourneyOptions | JourneyDest; dest: JourneyDest; state: OnboardState; seq: number } | null = null;
const onboardConns = new WeakSet<Journey>();
const planKey = () => journey.options || journey.dest;
const onboardLayer = LAYERS.kind('onboard', { within: ['plan'], close: () => resetOnboard() });

function current() {
  const key = planKey();
  if (!key || !journey.dest) return null;
  if (!run || run.key !== key || run.dest !== journey.dest) {
    run = { key, dest: journey.dest, state: { kind: 'idle' }, seq: 0 };
    onboardLayer.closed();
  }
  return run;
}

const setOnboard = (r: NonNullable<typeof run>, state: OnboardState) => {
  r.state = state;
  if (state.kind === 'idle' || state.kind === 'chosen') onboardLayer.closed(); else onboardLayer.open();
  renderSheet();
};
const wanted = (r: NonNullable<typeof run>, seq: number) => run === r && seq === r.seq && r.dest === journey.dest && r.key === planKey();

export const canOnboard = () => !!journey.dest && !searchState.tripStart && !journey.origin?.query && !journey.query.date && !journey.query.time && !!userLngLat
  && !document.body.classList.contains('following');
export const onboardState = (): OnboardState => current()?.state || { kind: 'idle' };
export const isOnboard = (conn: Journey | null | undefined) => !!conn && onboardConns.has(conn);
export function chosenOnboard(): Journey | null {
  const s = run && run.key === planKey() && run.dest === journey.dest ? run.state : null;
  return s?.kind === 'chosen' ? s.conn : null;
}
export function resetOnboard() { const r = current(); if (r) { r.seq++; setOnboard(r, { kind: 'idle' }); } }
export function walkingOnboard() { resetOnboard(); }
export const lineOf = (trip: Trip) => KANTE_LIVE.journeyLike(trip.line, trip.headsign);

function walkFirst(pace: RidePace, picks: OnboardPick[]) {
  return !picks.some((p) => p.track) && (pace === 'walk' || (pace === 'still' && !picks.some((p) => p.distM != null && p.distM <= 150)));
}

export async function findOnboard() {
  const r = current();
  if (!r || r.state.kind === 'busy') return;
  const seq = ++r.seq;
  if (!gpsOn() || !userLngLat) { setOnboard(r, { kind: 'fail', why: 'gps' }); return; }
  setOnboard(r, { kind: 'busy', what: 'find' });
  const win = recentFixes(recentFixList(), Date.now());
  const heading = headingOf(win), speed = speedOf(win) ?? 0;
  const half = Math.min(4000, Math.max(1500, speed * 180)), dest = r.dest.lngLat;
  const res = await nearTrips(userLngLat, heading, half, 12, { wayM: 800, dest });
  if (!wanted(r, seq)) return;
  if (!res || (!res.trips.length && res.missing)) { setOnboard(r, { kind: 'fail', why: 'down' }); return; }
  const byKey = new Map(res.trips.map((t) => [tripKey(t.trip), t]));
  const cands = res.trips.map((t) => candidateOf(t.trip)).filter((c) => !!c);
  const ranking = rank(recentFixList().map((f) => ({ ...f, t: toNow(f.t) })), cands, nowMs(), dest);
  const picks = ranking.ranked.map((x): OnboardPick | null => {
    const t = byKey.get(x.cand.key);
    if (!t) return null;
    const next = x.match.nextSeq == null ? null : (t.trip.calls || []).find((c) => c.seq === x.match.nextSeq)?.quay?.stationName ?? null;
    return { trip: t.trip, at: t.at, match: x.match, next, distM: x.distM, track: x.track, turn: x.turn, toward: x.toward };
  }).filter((p): p is OnboardPick => !!p);
  setOnboard(r, { kind: 'pick', picks, walkFirst: walkFirst(ranking.pace, picks) });
}

export async function pickOnboard(p: OnboardPick) {
  const r = current();
  if (!r || r.state.kind === 'busy') return;
  const seq = ++r.seq;
  setOnboard(r, { kind: 'busy', what: 'plan' });
  let { trip, at, match } = p;
  if (Date.now() - at > 20000) {
    const fresh = KANTE ? await KANTE.trip(trip.tripId, trip.serviceDate).catch(() => null) : null;
    if (!wanted(r, seq)) return;
    if (fresh) {
      trip = fresh; at = Date.now();
      const c = candidateOf(trip);
      const s = c && snapshot(recentFixList().map((f) => ({ ...f, t: toNow(f.t) })), c, nowMs());
      if (s && s.match.lastSeq >= match.lastSeq) match = s.match;
    }
  }
  let opts: JourneyOptions | null = null, down = false;
  try { opts = await KanteJourney.onboard(trip, at, match.lastSeq, match.nextSeq, r.dest, nowMs() / 1000); }
  catch { down = true; }
  if (!wanted(r, seq)) return;
  if (!opts) { setOnboard(r, { kind: 'fail', why: down ? 'down' : 'noroute', line: trip.line }); return; }
  const conn = opts.best;
  onboardConns.add(conn);
  r.state = { kind: 'chosen', conn, pick: { ...p, trip, at, match } };
  openJourney(conn);
}

// ---- Walk helpers & formatting ----
function walkTarget(st: JourneyStep) {
  const r = st.type === 'change' || !st.final ? st.nextRide : null;
  if (!r) return st.toName || journey.dest?.title || 'your destination';
  const q = quayOf(r, 'dep');
  return q.label ? `${q.word} ${q.label}` : stopName(r.s.from);
}
function walkDist(st: JourneyStep) {
  const lines = st.lines || [];
  if (!lines.length) return 0;
  const ws = st.walks || [], walked = (st.walked || []).reduce((sum, pc) => sum + lengthKm(pc.coords), 0) * 1000;
  return lines.every((_, k) => ws[k]?.dist != null) ? Math.round(walked + ws.reduce((sum, w) => sum + (w ? w.dist! : 0), 0)) : null;
}
const walkMinOf = (st: JourneyStep) => (st.type === 'change' ? st.walkMin || 0 : st.min || 0);
function walkClimb(st: JourneyStep) {
  const m = (st.walks || []).reduce((sum, w) => sum + (w?.climb || 0), 0);
  return m >= 10 ? Math.round(m / 5) * 5 : 0;
}

export function walkDirections(st: JourneyStep) {
  if (st._dirsV === tracking.geoVersion) return st._dirs!;
  const out: JourneyDirection[] = [];
  for (const w of st.walks || []) if (w?.dirs) out.push(...w.dirs);
  const lvl = st.floors ? null : levelChange(st);
  if (lvl) {
    const item: JourneyDirection = { kind: lvl.to < lvl.from ? 'stairs-down' : 'stairs-up', text: lvl.text, from: lvl.from, to: lvl.to, coords: lvl.at ? [lvl.at] : null };
    if (st.type === 'walk' && st.final) out.unshift(item);
    else if (st.type === 'walk') out.push(item);
    else out.splice(Math.ceil(out.length / 2), 0, item);
  }
  if (out.length) {
    const cs = (st.lines || []).flat();
    out.push({ kind: 'arrive', text: `Arrive at ${walkTarget(st)}`, coords: cs.length ? [cs[cs.length - 1]] : null });
  }
  st._dirs = out;
  st._dirsV = tracking.geoVersion;
  return out;
}

const leavePhrase = (s: number, walkFirst: boolean) =>
  s < -45 ? `Left ${kDur(-s)} ago` : s < 60 ? (walkFirst ? 'Leave now' : 'Leaves now') : s < 3600 ? `${walkFirst ? 'Leave' : 'Leaves'} in ${kDur(Math.floor(s / 60) * 60)}` : '';

function firstAction(now: number, start: number | null) {
  const first = journey.steps[0], ride = journey.steps.find((st) => st.type === 'ride');
  if (ride && isOnboard(journey.conn) && ride.t1 != null && now <= ride.t1 + 60000) {
    return { text: `On board · get off at ${stopName(ride.s.to)}`, state: 'plain', delay: 0, quay: null };
  }
  const walkFirst = start != null || first?.type === 'walk';
  const when = start ?? (first?.type === 'walk' ? first.t0 : ride ? ride.t0 : null);
  if (when == null) return { text: '', quay: ride && quayOf(ride, 'dep') };
  const s = (when - now) / 1000, late = ride ? lateMin(ride.s.from, 'dep') : 0;
  const forecast = ride && hasForecast(ride.s.from, 'dep');
  return { text: leavePhrase(s, walkFirst), gone: s < -45, state: !forecast ? 'plain' : late > 0 ? 'late' : 'ok', delay: late, quay: ride && quayOf(ride, 'dep') };
}

function chainWalk(m: number, cls = 'chain-walk') {
  const e = h('span', cls, kIcon('walk', 14), String(m));
  e.setAttribute('role', 'img');
  e.setAttribute('aria-label', `Walk ${m} min`);
  return e;
}
const chainSep = () => [kIcon('right', 12, 'chain-sep'), kSaid(', ')];
function chainMore(n: number) {
  const e = h('span', 'chain-more', `+${n}`);
  e.setAttribute('role', 'img');
  e.setAttribute('aria-label', `and ${n} more`);
  return e;
}
function legChain() {
  const rides = journey.steps.some((st) => st.type === 'ride');
  const items = journey.steps.filter((st) => st.type === 'ride' || ((st.type === 'walk' || st.type === 'change') && (!rides || walkMinOf(st) > 3)));
  const cut = items.length > 7 ? items.slice(0, 6) : items;
  const chain = h('span', 'chain');
  chain.setAttribute('role', 'heading');
  chain.setAttribute('aria-level', '2');
  cut.forEach((st, i) => {
    if (i) chain.append(...chainSep());
    chain.append(st.type === 'ride' ? kBadge(st.s.line, null, chainIcon(st.s.line)) : chainWalk(walkMinOf(st)));
  });
  if (cut.length < items.length) chain.append(chainMore(items.length - cut.length));
  return chain;
}
const withAct = <T extends HTMLElement>(b: T, key: string): T => { b.dataset.act = key; return b; };
const sheetActions = () => h('span', 'sheet-actions', withAct(kBtn('round-btn', 'Close journey', () => endJourney(), kIcon('close', 18)), 'close'));

function stepNav(): HTMLDivElement {
  const st = journey.steps[sheet.focus!.step], dirs = st ? walkDirections(st) : [], k = sheet.focus!.dir, d = dirs[k];
  if (!d) { sheet.focus = null; return buildHead(); }
  const prev = withAct(kBtn('round-btn', 'Previous direction', () => focusDir(sheet.focus!.step, k - 1), kIcon('back', 18)), 'prev');
  const next = withAct(kBtn('round-btn', 'Next direction', () => focusDir(sheet.focus!.step, k + 1), kIcon('go', 18)), 'next');
  prev.disabled = k === 0;
  next.disabled = k === dirs.length - 1;
  return h('div', 'stepnav', prev, h('div', 'stepnav-text', h('small', null, `${k + 1} of ${dirs.length}`), h('strong', 'trunc2', d.text)),
    next, withAct(kBtn('round-btn', 'Show full journey', overview, kIcon('close', 18)), 'overview'));
}

// ---- Journeys list ----
export const optionCount = () => (journey.options ? journey.options.list.length + (journey.options.walk ? 1 : 0) : 0) + (chosenOnboard() ? 1 : 0);
let shelterAsked = false;
function outside(conn: Journey) {
  if (!shelterKnown() && !shelterAsked) {
    shelterAsked = true;
    loadShelter().then(() => {
      if (!shelterKnown()) { setTimeout(() => { shelterAsked = false; }, 60000); return; }
      shelterAsked = false;
      if (journey.conn) queueSheet(true);
    });
  }
  return outsideOf(conn);
}

const stepsOf = (c: Journey) => rowSteps(c, journey.dest?.title || '');
export const connStart = (c: Journey) => startOf(stepsOf(c), c);
export const connEnd = (c: Journey) => endOf(stepsOf(c), c);
function spanOf(conn: Journey, t0: number, t1: number) {
  const s = SLOTS.render('journey.span', (span) => span(conn))[0];
  return { t0: s?.start ?? t0, t1: s?.end ?? t1, own: s?.start != null };
}
const connSecs = (c: Journey) => { const s = spanOf(c, connStart(c), connEnd(c)); return Math.max(0, s.t1 - s.t0) / 1000; };
export const rideCancelled = (c: Pick<Journey, 'parts'>) => c.parts.some((s) => isRide(s) && s.legs.some((l, n) => l.cancelled || rideTrip(s, n, true)?.cancelled));

function optionRow(conn: Journey, now: number) {
  const rides = conn.parts.filter(isRide), first = rides[0];
  const steps = stepsOf(conn), span = spanOf(conn, startOf(steps, conn), endOf(steps, conn)), t0 = span.t0, t1 = Math.max(span.t1, t0 + 60000);
  const chain = h('span', 'chain'), long = KanteJourney.longWalks(conn);
  const add = (node: HTMLElement) => { if (chain.childNodes.length) chain.append(...chainSep()); chain.append(node); };
  for (const st of steps) {
    if (st.type === 'ride') add(kBadge(st.s.line, null, chainIcon(st.s.line)));
    else if ((st.type === 'walk' || st.type === 'change') && walkMinOf(st) > 3) {
      add(chainWalk(walkMinOf(st), 'chain-walk' + ((st.engineWalks || []).some((w) => long.has(w.kind)) ? ' over' : '')));
    }
  }
  const bar = h('span', 'tbar', h('i', 'tbar-base'));
  bar.setAttribute('aria-hidden', 'true');
  const pct = (t: number) => Math.min(100, Math.max(0, ((t - t0) / (t1 - t0)) * 100));
  rides.forEach((s, k) => {
    const a = pct(liveMs(s.from, 'dep')!), b = pct(liveMs(s.to, 'arr')!);
    const ride = lineVars(h('i', 'tbar-ride'), s.line);
    ride.style.left = a + '%';
    ride.style.width = Math.max(4, b - a) + '%';
    bar.append(ride);
    if (!k) return;
    const change = h('i', 'tbar-change');
    change.style.left = pct((liveMs(rides[k - 1].to, 'arr')! + liveMs(s.from, 'dep')!) / 2) + '%';
    bar.append(change);
  });
  const out = SETTINGS.prefs().lessOutside ? outside(conn) : null;
  if (out) {
    for (const sp of out.spans) {
      if (sp.cover !== 'open' && sp.cover !== 'roof') continue;
      const a = pct(sp.t0 * 1000), b = pct(sp.t1 * 1000);
      if (b - a < 0.5) continue;
      const seg = h('i', 'tbar-out' + (sp.cover === 'roof' ? ' roof' : ''));
      seg.style.left = a + '%';
      seg.style.width = (b - a) + '%';
      bar.append(seg);
    }
  }
  bar.append(h('i', 'tbar-end a'), h('i', 'tbar-end b'));
  const walkFirst = span.own || steps[0]?.type === 'walk';
  const secs = ((walkFirst || !first ? t0 : liveMs(first.from, 'dep')!) - now) / 1000;
  const aboard = isOnboard(conn), gone = !aboard && secs < -45;
  const text = aboard ? 'On board' : leavePhrase(secs, walkFirst);
  const late = first ? lateMin(first.from, 'dep') : 0, forecast = first && hasForecast(first.from, 'dep');
  const notes = rowNotes(conn, SETTINGS.prefs().extraChangeMin || 0, steps.filter((st): st is JourneyChangeStep => st.type === 'change').map(spareOf));
  if (rideCancelled(conn)) notes.cancelled = true;
  const gaps = rides.slice(1).map((s, k) => Math.max(0, Math.floor((liveMs(s.from, 'dep')! - liveMs(rides[k].to, 'arr')!) / 60000)));
  const mins = h('span', null, kSeen(`· ${gaps.length === 1 ? '' : '≥ '}`), kSaid(gaps.length === 1 ? ', ' : ', at least '), `${Math.min(...gaps)} min`, kSaid(' to change'));
  const changes = !rides.length ? ['On foot'] : !gaps.length ? ['Direct']
    : [notes.flag === 'tight' ? 'Tight' : notes.flag === 'missed' ? 'Missed' : '',
      `${notes.flag ? '· ' : ''}${gaps.length} ${gaps.length === 1 ? 'change' : 'changes'}`, notes.flag === 'missed' ? '' : mins];
  const act = notes.cancelled && !aboard ? h('span', 'jrow-act late', 'Cancelled')
    : text ? h('span', 'jrow-act ' + (gone ? 'gone' : !forecast ? 'plain' : late > 0 ? 'late' : 'ok'), text, gone ? null : kDelay(late)) : null;
  const row = kBtn('jrow' + (gone || (notes.cancelled && !aboard) ? ' gone' : '') + (conn === journey.conn ? ' shown' : ''), null, () => openOption(conn),
    h('span', 'jrow-l1', chain, h('b', 'jrow-dur', kDur((t1 - t0) / 1000))),
    h('span', 'jrow-l2', h('b', 'jrow-time', fmtTime(t0)), kSaid(' to '), bar, h('b', 'jrow-time end', fmtTime(span.t1))),
    h('span', 'jrow-l3', h('span', 'jrow-plat', first ? kPlat(quayOf({ s: first }, 'dep')) : null),
      h('span', 'jrow-mid', act, h('span', 'jrow-chg' + (notes.flag ? ' ' + notes.flag : ''), changes.filter(Boolean).map((t) => (typeof t === 'string' ? h('span', null, t) : t))))),
    notes.alert ? h('span', 'jrow-alert ' + notes.alert.severity, kIcon('alert', 15), h('span', 'trunc', notes.alert.text)) : null,
    out ? h('span', 'jrow-out', kIcon('temp', 15), `${Math.round(out.secs / 60)} min outside`) : null);
  if (conn === journey.conn) row.setAttribute('aria-current', 'true');
  return row;
}

function walkCard(conn: Journey) {
  const span = spanOf(conn, connStart(conn), connEnd(conn));
  return kBtn('walkcard', null, () => openOption(conn),
    h('span', 'walkcard-big', h('b', null, kDur(connSecs(conn))), h('span', null, conn.walkM ? fmtDist(conn.walkM) : '')),
    h('span', 'walkcard-sub', `${fmtTime(span.t0)} – ${fmtTime(span.t1)}`),
    h('span', 'walkcard-cta', 'Walking directions', kIcon('right', 16)));
}

let onboardSaid = '';
const sayOnboard = (text: string) => { if (text && text !== onboardSaid) announce(text); onboardSaid = text; };
const walkRow = () => h('li', null, kBtn('ob-pick', null, walkingOnboard, h('span', 'ob-ic sm', kIcon('walk', 18)),
  h('span', 'ob-main', h('span', 'ob-head trunc', 'I’m walking'), h('small', 'ob-next trunc', 'Not on a vehicle · journeys from here')), kIcon('right', 16, 'ob-go')));

function pickDetail(p: OnboardPick) {
  const way = p.track ? 'moving with you' : p.turn != null ? (p.turn <= 45 ? 'your way' : p.turn >= 135 ? 'the other way' : null)
    : p.toward != null ? (p.toward ? 'heading your way' : 'heading away') : null;
  return [p.next ? `Next: ${p.next}` : null, p.distM != null ? fmtDist(p.distM) : null, way].filter(Boolean).join(' · ');
}

function onboardCard(): HTMLElement | null {
  const st = onboardState();
  if (!canOnboard() && st.kind !== 'chosen') { sayOnboard(''); return null; }
  const card = h('div', 'obcard'), icon = () => h('span', 'ob-ic', kIcon('tram', 20));
  if (st.kind !== 'fail') sayOnboard(st.kind === 'busy' ? (st.what === 'find' ? 'Finding your vehicle…' : 'Planning from on board…')
    : st.kind === 'pick' ? (st.picks.length ? 'Which one are you on?' : 'No vehicle found around you') : '');
  if (st.kind === 'idle') {
    card.append(kBtn('ob-ask', null, findOnboard, icon(),
      h('span', 'ob-text', h('b', null, 'Already on board?'), h('small', null, 'Find your vehicle and where to get off')), kIcon('right', 16, 'ob-go')));
  } else if (st.kind === 'busy') {
    card.append(h('div', 'ob-ask busy', icon(), h('span', 'ob-text', h('b', null, st.what === 'find' ? 'Finding your vehicle…' : 'Planning from on board…'))));
  } else if (st.kind === 'pick') {
    const walk = walkRow();
    const rows = st.picks.map((p) => h('li', null, kBtn('ob-pick', null, () => pickOnboard(p), kBadge(lineOf(p.trip)),
      h('span', 'ob-main', h('span', 'ob-head trunc', p.trip.headsign), h('small', 'ob-next', pickDetail(p))), kIcon('right', 16, 'ob-go'))));
    card.append(h('div', 'ob-q', h('b', null, st.picks.length ? 'Which one are you on?' : 'No vehicle found around you'),
      h('span', 'ob-acts', kBtn('ob-x', 'Look again', findOnboard, kIcon('refresh', 16)), kBtn('ob-x', 'Close', resetOnboard, kIcon('close', 16)))),
      h('ul', 'ob-picks', st.walkFirst ? [walk, ...rows] : [...rows, walk]));
  } else if (st.kind === 'fail') {
    const msg = st.why === 'gps' ? 'Waiting for your location' : st.why === 'down' ? (developerMode() ? 'The Kante engine isn’t answering' : 'Live vehicles unavailable right now')
      : `No way on from ${st.line ? lineLabel(KANTE_LIVE.journeyLike(st.line)) : 'that vehicle'}`;
    sayOnboard(msg);
    card.append(h('div', 'ob-q', h('span', null, msg),
      h('span', 'ob-acts', kBtn('pill-btn small', null, findOnboard, kIcon('refresh', 16), 'Try again'), kBtn('ob-x', 'Close', resetOnboard, kIcon('close', 16)))),
      ...(st.why !== 'noroute' ? [h('ul', 'ob-picks', walkRow())] : []));
  } else {
    card.classList.add('chosen');
    card.append(optionRow(st.conn, nowMs()), kBtn('ob-link', null, findOnboard, 'Not this vehicle?'));
  }
  return card;
}

export function openJourney(conn: Journey) { openOption(conn); }

function listHead() {
  const o = journey.options!;
  let title = h('h2', 'trunc', 'Journeys');
  if (o.walk && o.list.length) {
    const tab = (key: JourneyTab, icon: KIconName, secs: number, label: string) => {
      const b = kBtn(journey.tab === key ? 'on' : '', `${label}, ${kDur(secs)}`, () => setJourneyTab(key), kIcon(icon, 20), kDur(secs));
      b.setAttribute('role', 'tab');
      b.setAttribute('aria-selected', String(journey.tab === key));
      return withAct(b, 'tab-' + key);
    };
    title = h('div', 'tabs', tab('pt', 'rail', Math.min(...o.list.map(connSecs)), 'Public transport'), tab('walk', 'walk', connSecs(o.walk), 'On foot'));
    title.setAttribute('role', 'tablist');
    title.setAttribute('aria-label', 'How to travel');
  }
  const when = withAct(kBtn('round-btn when-btn', 'Change the time: ' + (document.getElementById('whenText')?.textContent || 'Leave now'),
    () => document.getElementById('whenChip')?.click(), kIcon('clock', 18)), 'when');
  const acts = sheetActions();
  acts.prepend(when);
  return h('div', 'jhead', h('div', 'sheet-title', title, acts));
}

function listBody() {
  const o = journey.options!, now = nowMs(), frag = document.createDocumentFragment();
  const ob = onboardCard();
  if (ob) frag.append(ob);
  if (journey.tab === 'walk' && o.walk) { frag.append(walkCard(o.walk), h('div', 'list-end')); return frag; }
  const more = (dir: JourneyMoreDir) => {
    const b = kBtn('more', null, () => loadMoreJourneys(dir), kIcon(dir === 'earlier' ? 'up' : 'down', 16),
      journey.more === dir ? `Loading ${dir} journeys…` : cap(dir));
    b.disabled = !!journey.more;
    return b;
  };
  if (journey.origin && journey.dest) {
    const trip = { origin: journey.origin, dest: journey.dest, query: journey.query, options: o };
    frag.append(...SLOTS.render('journey.optionRows', (row) => row(trip)));
  }
  if (o.earlier) frag.append(more('earlier'));
  const ol = h('ol', 'journeys');
  let lastDay = 'Today';
  for (const conn of o.list) {
    const day = dayLabel(conn.t0);
    ol.append(h('li', null, day !== lastDay ? h('div', 'day-sep', day) : null, optionRow(conn, now)));
    lastDay = day;
  }
  frag.append(ol);
  if (o.later) frag.append(more('later'));
  frag.append(h('div', 'list-end'));
  return frag;
}

function showOption(conn: Journey) {
  if (conn === journey.conn || !journey.dest) return;
  const id = ++journey.req;
  openDirs.clear(); openStops.clear(); openWays.clear();
  renderJourney(conn, journey.dest.title);
  refineJourney(id);
  livePoll();
}

function openOption(conn: Journey) { showPicked(conn); tripOpened(); }

export function showPicked(conn: Journey) {
  journey.list = false;
  if (conn === journey.conn) renderSheet(); else showOption(conn);
  setDetent('low', true);
}

export function showOptions() {
  if (optionCount() < 2) { tripClosed(); return; }
  stopFollowing();
  journey.list = true;
  tripClosed();
  sheet.focus = null;
  if (!journey.overview) { journey.overview = true; refreshRouteHighlight(); }
  renderSheet();
  if (sheetDetent === 'low') setDetent(overSearch() ? 'full' : 'mid', true); else fitJourney();
}

function setJourneyTab(tab: JourneyTab) {
  const o = journey.options;
  if (!o || tab === journey.tab) return;
  journey.tab = tab;
  const conn = tab === 'walk' ? o.walk : o.best !== o.walk && !rideCancelled(o.best) ? o.best : o.list.find((c) => !rideCancelled(c)) || o.list[0];
  if (conn && conn !== journey.conn) showOption(conn); else renderSheet();
}

async function loadMoreJourneys(dir: JourneyMoreDir) {
  const o = journey.options;
  if (!o || journey.more) return;
  journey.more = dir;
  renderBody();
  const had = new Set(o.list.map((c) => c.id));
  let failed = false;
  try { await KanteJourney.more(o, dir); } catch { failed = true; showToast(`${cap(dir)} journeys could not be loaded.`); }
  const last = o.list[o.list.length - 1];
  const meta = !failed && dir === 'later' && !o.list.some((c) => !had.has(c.id)) && last ? await KANTE.ready().catch(() => null) : null;
  const ends = last && meta?.validTo && swissDate(last.t0) >= meta.validTo
    ? dayLabel(fromSwiss(meta.validTo, '12:00')).replace(/^(Today|Tomorrow)$/, (w) => w.toLowerCase()) : null;
  if (o !== journey.options) return;
  journey.more = null;
  if (ends) {
    o.later = false;
    if (o.request) o.request.later = null;
    showToast(`No later journeys: the timetable ends on ${ends}.`);
  }
  if (journey.list) renderBody();
}

export function refreshList() {
  if (!journey.list || !journey.options) return;
  const fresh = document.createElement('div');
  fresh.append(buildBody());
  if (fresh.innerHTML !== jBody.innerHTML) renderBody();
}

// ---- Sheet header, body & footer ----
function buildHead(): HTMLDivElement {
  if (journey.list && journey.options) return listHead();
  if (sheet.focus) return stepNav();
  const head = h('div', 'jhead');
  if (!journey.conn) {
    head.append(h('div', 'sheet-title', h('h1', 'trunc', journey.dest ? journey.dest.title : 'Journey'), sheetActions()));
    const busy = sheet.msg === 'Finding a connection…' || sheet.msg === 'Finding where you are…';
    const action = sheet.retry && journey.dest
      ? withAct(kBtn('pill-btn small', null, retryJourney, kIcon('refresh', 16), 'Try again'), 'retry')
      : !busy && journey.dest && journey.origin && !!KANTE.base && (journey.query.date || journey.query.time)
        ? withAct(kBtn('pill-btn small', null, () => {
          journey.query = { mode: 'dep', date: '', time: '' };
          rememberMode('dep');
          planChanged();
          startJourney(journey.dest!, true);
        }, 'Leave now'), 'now') : null;
    if (sheet.msg) head.append(h('div', 'jhead-act', h('span', 'jrow-act gone', sheet.msg), action));
    return head;
  }
  const now = nowMs(), { t0: start, t1: end, own } = spanOf(journey.conn, journeyStart(), journeyEnd());
  const rides = journey.steps.filter((st) => st.type === 'ride'), tr = Math.max(0, rides.length - 1);
  const onFoot = () => { const d = walkDist(journey.steps[0]); return d ? `${fmtDist(d)} on foot` : 'On foot'; };
  const following = document.body.classList.contains('following');
  head.append(h('div', 'sheet-title', optionCount() > 1 && !following ? withAct(kBtn('round-btn', 'All journeys', showOptions, kIcon('back', 18)), 'all') : null, legChain(), sheetActions()));
  if (!following) {
    head.append(h('div', 'jhead-times', h('b', null, `${fmtTime(start)} – ${fmtTime(end)}`),
      h('span', null, `${kDur((end - start) / 1000)} · ${!rides.length ? onFoot() : tr === 0 ? 'Direct' : `${tr} ${tr === 1 ? 'change' : 'changes'}`}`
        + (SETTINGS.prefs().lessOutside ? ` · ${Math.round(outside(journey.conn).secs / 60)} min outside` : ''))));
  }
  const act = h('div', 'jhead-act'), lp = liveParts(now);
  if (lp?.alight && lp.alightKey && journey.conn) buzzAtStop(journey.conn, lp.alightKey, following, SETTINGS.prefs().alightBuzz);
  const rideNow = rides.some((st) => st.t0 != null && now >= st.t0 && now <= st.t1!);
  const set = reminders.leaveSet();
  const bell = !following && reminders.offerLeave(now)
    ? withAct(kBtn('round-btn bell' + (set ? ' on' : ''), set ? 'Reminder set: cancel it' : 'Remind me when to leave', () => {
      void reminders.toggleLeave().then((r) => {
        if (r === 'refused') showToast('Notifications are off for this app: allow them in Android’s settings to be reminded.', 8000, appSettingsAction());
        renderHead(true);
      });
    }, kIcon('bell', 18)), 'bell') : null;
  const ending = (...items: (HTMLElement | null | undefined)[]) => {
    const got = items.filter((x): x is HTMLElement => !!x);
    if (got.length > 1) act.append(h('span', 'jhead-end', ...got));
    else if (got.length) act.append(got[0]);
  };
  if (now > end + 120000) act.append(h('span', 'jrow-act gone', 'This journey has ended'));
  else if (lp?.kind === 'off') {
    act.append(h('span', 'jrow-act late', lp.parts));
    ending(withAct(kBtn('pill-btn small', null, replan, kIcon('refresh', 16), 'Replan'), 'replan'), bell);
  } else if (lp && (lp.kind === 'gps' || (lp.kind === 'est' && rideNow))) {
    act.append(h('span', 'jrow-act' + (lp.alight ? ' alight' : ''), lp.parts));
    ending(lp.rest ? h('span', 'jhead-rest' + (lp.restLevel ? ' hurry-' + lp.restLevel : ''), lp.rest) : null, bell);
  } else {
    const a = firstAction(now, own ? start : null);
    if (a.text) act.append(h('span', 'jrow-act ' + (a.gone ? 'gone' : a.state), a.text, a.gone ? null : kDelay(a.delay!)));
    else if (a.quay || bell) act.append(h('span'));
    ending(a.quay && kPlat(a.quay, true), bell);
  }
  reminders.syncLeave();
  const stale = now <= end + 120000 && (following || rideNow) ? liveStale(now) : null;
  if (following) reminders.syncOngoing(act, stale);
  if (act.childNodes.length) head.append(act);
  if (stale) head.append(h('div', 'jhead-stale', stale));
  return head;
}

let headKind = '', stepSaid = '', msgSaid = '';
export function renderHead(force?: boolean) {
  const node = buildHead(), key = node.outerHTML;
  if (!force && key === sheet.headKey) return;
  if (!sheet.headKey) headKind = stepSaid = msgSaid = '';
  sheet.headKey = key;
  const was = document.activeElement instanceof HTMLElement && jHead.contains(document.activeElement) ? document.activeElement : null;
  jHead.replaceChildren(node);
  if (was && !was.isConnected) {
    const same = was.dataset.act ? node.querySelector<HTMLButtonElement>(`[data-act="${was.dataset.act}"]`) : null;
    const heading = node.querySelector<HTMLElement>('h1, h2, [role="heading"]');
    if (same && !same.disabled) same.focus({ preventScroll: true });
    else if (heading) focusOn(heading);
    else node.querySelector<HTMLButtonElement>('[data-act]:not(:disabled)')?.focus({ preventScroll: true });
  }
  const dir = node.querySelector('.stepnav-text');
  const pos = dir?.querySelector('small')?.textContent || '', text = dir?.querySelector('strong')?.textContent || '';
  const dirText = dir ? `${pos}. ${text}` : '';
  if (dirText && dirText !== stepSaid) announce([`${pos}.`, text]);
  stepSaid = dirText;
  const kind = !journey.dest ? '' : journey.list && journey.options ? 'list' : sheet.focus ? 'step'
    : !journey.conn ? (sheet.msg ? 'msg' : 'wait') : document.body.classList.contains('following') ? 'follow' : 'open';
  if (kind === 'msg' && sheet.msg !== msgSaid) announce(sheet.msg);
  msgSaid = kind === 'msg' ? sheet.msg : '';
  if (kind === headKind) return;
  headKind = kind;
  if (kind && kind !== 'wait' && kind !== 'step') {
    focusOn(node.querySelector<HTMLElement>('[role="tab"][aria-selected="true"], h1, h2, [role="heading"]'), [jHead.closest('section'), jFoot]);
  }
}

export function placeRow(t: number | null | undefined, name: string, kind: 'from' | 'to') {
  return h('li', 'tl-row tl-place ' + kind, h('span', 'tl-time', h('b', null, fmtTime(t))),
    h('span', 'tl-rail', h('i', kind === 'from' ? 'od-ring' : 'od-pin')), h('span', 'tl-name', h('strong', null, name)));
}

const slashBreaks = (name: string): (Node | string)[] => name.split(/(?<=\/)(?=.)/).flatMap((part, k) => (k ? [document.createElement('wbr'), part] : [part]));
const nameSpan = (name: string) => { const e = h('span', null, slashBreaks(name)); e.setAttribute('translate', 'no'); return e; };

function spareLine(st: JourneyChangeStep) {
  const { s, level, extra, short, est, text } = spareOf(st);
  const note = short ? ` — less than your ${extra} min extra change time` : est ? ' — the walk is estimated' : '';
  return h('div', 'spare ' + level, kIcon(level === 'ok' ? 'check' : 'alert', 15),
    level === 'missed' ? h('span', null, h('b', null, est ? `Change may be missed — about ${Math.max(1, Math.round(-s / 60))} min short` : `Missed change — ${kDurExact(-s)} too late`))
      : h('span', null, h('b', null, text), note ? h('small', null, note) : null));
}

function stepRow(d: JourneyDirection, active: boolean, onClick: () => void) {
  const b = kBtn('step' + (active ? ' active' : '') + ' k-' + d.kind, null, (e) => {
    const had = document.activeElement === e.currentTarget;
    onClick();
    if (had) jBody.querySelector<HTMLElement>('.steps .step[aria-current="step"]')?.focus({ preventScroll: true });
  }, h('span', 'step-icon', kIcon(STEP_K[d.kind] || 'walk', 18)), h('span', 'step-text', d.text),
    d.from != null && d.to != null ? h('span', 'tag lvl', levelShort(d.from), kIcon('go', 11), levelShort(d.to)) : null);
  if (active) b.setAttribute('aria-current', 'step');
  return h('li', null, b);
}

function walkExtras(st: JourneyWalkStep | JourneyChangeStep, i: number): HTMLElement[] {
  const out: HTMLElement[] = [];
  const views = h('div', 'step-views', ...SLOTS.render('journey.stepViews', (view) => view(st, i)));
  if (views.childNodes.length) out.push(views);
  const dirs = walkDirections(st), expanded = openDirs.has(i) || sheet.focus?.step === i;
  if (dirs.length > 1) {
    const toggle = kBtn('expander', null, () => {
      if (expanded) { openDirs.delete(i); if (sheet.focus?.step === i) sheet.focus = null; } else openDirs.add(i);
      renderSheet();
      jBody.querySelector<HTMLElement>(`.expander[data-dirs="${i}"]`)?.focus({ preventScroll: true });
    }, kIcon(expanded ? 'up' : 'down', 16), expanded ? 'Hide directions' : `Walking directions (${dirs.length})`);
    toggle.setAttribute('aria-expanded', String(expanded));
    toggle.dataset.dirs = String(i);
    out.push(toggle);
    if (expanded) out.push(h('ol', 'steps', dirs.map((d, k) => stepRow(d, sheet.focus?.step === i && sheet.focus.dir === k, () => focusDir(i, k)))));
  }
  return out;
}

function waitText(w: OutsideWait) {
  if (w.secs < 120) return '';
  if (w.refuge) return `Wait indoors, ${Math.max(1, Math.round(w.refugeS! / 60))} min away`;
  return w.cover === 'indoor' ? 'Stop indoors' : w.cover === 'under' ? 'Stop underground' : w.cover === 'roof' ? 'Roof at the stop' : 'No roof known at the stop';
}

function walkNotes(st: JourneyWalkStep | JourneyChangeStep, spare: ReturnType<typeof spareOf> | null) {
  const out: HTMLElement[] = [], stepFreeAsked = !!SETTINGS.prefs().stepFree;
  const legs = st.engineWalks || [], lastLeg = legs[legs.length - 1];
  const depMs = st.type === 'change' ? liveMs(st.next.from, 'dep') : null;
  const official = st.type === 'change' ? officialShort(st.t0 != null && depMs != null ? (depMs - st.t0) / 1000 : null, lastLeg?.officialMinS) : '';
  if (official) out.push(spare && !spare.easy ? h('div', 'quiet-line', official) : h('div', 'quiet-line warn', kIcon('alert', 14), official));
  if (st.type === 'change' && journey.conn && SETTINGS.prefs().lessOutside) {
    const k = journey.conn.parts.filter(isRide).indexOf(st.next), w = outside(journey.conn).waits.find((x) => x.ride === k);
    const text = w && waitText(w);
    if (text) out.push(h('div', 'quiet-line', kIcon(w!.refuge || w!.cover !== 'open' ? 'shelter' : 'temp', 14), h('span', null, text)));
  }
  if (st.type === 'walk' && !st.final && st.nextRide && !st.reroute && st.t0 != null) {
    const early = earlyText(st.t1, liveMs(st.nextRide.s.from, 'dep'));
    if (early) out.push(h('div', 'quiet-line', `Leave by ${fmtTime(st.t0)} ${early}`));
  }
  const said = journey.conn ? walkAlerts(journey.conn, legs) : [];
  for (const a of said) out.push(h('div', 'quiet-line' + (a.severity <= AlertSeverity.INFO ? '' : ' warn'), kIcon(a.severity <= AlertSeverity.INFO ? 'info' : 'alert', 14), h('span', null, a.text)));
  if (!said.some((a) => a.severity > AlertSeverity.INFO) && st.walks && stepFreeUnknown(st.walks, stepFreeAsked)) {
    out.push(h('div', 'quiet-line warn', kIcon('alert', 14), STEP_FREE_UNKNOWN));
  }
  return out;
}

function ladder(st: JourneyChangeStep, i: number) {
  const n = st.next, spare = spareOf(st);
  const head = kBtn('walk-sum', `Change to ${MODE_NAME[modeOf(n.line.category)] || ''} ${lineLabel(n.line)} to ${n.headsign}. Show on map`, () => goToStep(i),
    h('strong', 'lad-head', 'Change to ', kBadge(n.line), h('span', 'lad-to', '→ ', nameSpan(n.headsign))));
  head.dataset.step = String(i);
  const feats = walkFeatures(st.walks || [], !!SETTINGS.prefs().stepFree);
  const on = feats.text.length || feats.stepFree ? h('div', 'quiet-line', feats.text.join(', ') || null, feats.stepFree ? h('span', 'tag ok', 'Step-free') : null) : null;
  return ladderBlock(st, i, head, [...(on ? [on] : []), ...walkNotes(st, spare), ...walkExtras(st, i)], !journey.overview && journey.step === i, renderBody,
    spare.easy ? null : spareLine(st));
}

function walkBlock(st: JourneyWalkStep | JourneyChangeStep, i: number) {
  const transfer = st.type === 'change', mins = walkMinOf(st), secs = mins ? mins * 60 : st.walkS || 0;
  const pq = (transfer && quayOf(st.prevRide!, 'arr')) as Quay, nq = (transfer && quayOf(st.nextRide!, 'dep')) as Quay;
  if (transfer && !mins && !st.lines?.length && stopName(st.prev.to) === stopName(st.next.from) && pq.label && pq.word === nq.word && pq.label === nq.label) {
    return h('li', 'tl-row tl-walk same', h('span', 'tl-time'), h('span', 'tl-rail walk'),
      h('div', 'tl-main', h('strong', null, `Change at the same ${nq.word.toLowerCase()}`), spareLine(st)));
  }
  const dist = walkDist(st), climb = walkClimb(st), lvl = levelChange(st);
  const spare = st.type === 'change' ? spareOf(st) : null, feats = walkFeatures(st.walks || [], !!SETTINGS.prefs().stepFree);
  const meta = [
    !mins && transfer && pq.label && nq.label ? (pq.word === nq.word ? `${pq.word} ${pq.label} → ${nq.label}` : `${pq.short} ${pq.label} → ${nq.short} ${nq.label}`) : '',
    dist ? fmtDist(dist) : '', climb ? `↑ ${climb} m` : '', lvl ? lvl.text.replace(/^Go /, '') : '', feats.text.join(', '), spare?.easy ? spare.text : '',
  ].filter(Boolean).join(' · ');
  const title = `${transfer ? 'Change to' : 'Walk to'} ${walkTarget(st)}`;
  const sum = kBtn('walk-sum', `${title}, ${kDur(secs)}${dist ? ', ' + fmtDist(dist) : ''}${climb ? `, ${climb} m uphill` : ''}${feats.text.length ? ', ' + feats.text.join(', ') : ''}${feats.stepFree ? ', step-free' : ''}. Show on map`, () => goToStep(i),
    h('strong', null, title), meta || feats.stepFree ? h('span', 'walk-meta', meta || null, feats.stepFree ? h('span', 'tag ok', 'Step-free') : null) : null);
  sum.dataset.step = String(i);
  const main = h('div', 'tl-main', sum);
  if (st.type === 'change' && !spare!.easy) main.append(spareLine(st));
  main.append(...walkNotes(st, spare));
  if (st.type === 'walk' && journey.conn && KanteJourney.longWalks(journey.conn).has(st.final ? WalkKind.EGRESS : WalkKind.ACCESS)) {
    main.append(h('div', 'spare tight', kIcon('alert', 15), h('span', null, h('b', null, 'Longer than your maximum walk'), h('small', null, ` — ${SETTINGS.prefs().maxWalkMin} min`))));
  }
  main.append(...walkExtras(st, i));
  return h('li', 'tl-row tl-walk' + (!journey.overview && journey.step === i ? ' active' : ''),
    h('span', 'tl-time', h('small', null, kDur(secs))), h('span', 'tl-rail walk', kIcon('walk', 18)), main);
}

function standCard(st: JourneyRideStep, i: number) {
  const q = quayOf(st, 'dep'), edge = q.edge, bearing = q.travel;
  const side = edge?.side ? cap(edge.side) : '', level = edge?.level ? `Level ${levelShort(edge.level)}` : '';
  const next = st.s.stops[1] && stopName(st.s.stops[1]);
  const acc = SETTINGS.prefs().stepFree && st.s.from.quay?.access ? ACCESS[st.s.from.quay.access] ?? null : null;
  let compass = null;
  if (next && bearing != null) {
    compass = h('span', 'stand-compass', kIcon('arrow', 14));
    compass.style.transform = `rotate(${bearing}deg)`;
    compass.setAttribute('role', 'img');
    compass.setAttribute('aria-label', `Leaves towards the ${compassWord(bearing)}`);
  }
  const nextEl = next ? h('b', 'stop-name', slashBreaks(next)) : null;
  if (nextEl) nextEl.translate = false;
  const info = h('span', 'stand-info',
    side ? h('span', 'stand-side', side) : null,
    q.sectors || level || acc ? h('span', 'stand-tags',
      q.sectors ? h('span', 'tag strong', `${q.sectors.replace(/[^A-Za-z0-9]/g, '').length === 1 ? 'Sector' : 'Sectors'} `, nameSpan(q.sectors)) : null,
      level ? h('span', 'tag', level) : null, acc ? h('span', 'tag' + (acc.ok ? ' ok' : ' warn'), acc.text) : null) : null,
    nextEl ? h('span', 'stand-dir', compass, h('span', null, 'Then stops at ', nextEl)) : null,
    q.planned ? h('span', 'stand-note warn', kIcon('alert', 16), `Changed today: ${q.word} ${q.label} (was ${q.planned})`) : null,
    !edge ? h('span', 'stand-note', kIcon('info', 16), 'Platform or bay unknown. Map pin shows the stop.') : null);
  if (!info.childNodes.length) return null;
  const card = kBtn('stand', null, () => showQuay(i), info, kIcon('map', 18, 'stand-go'));
  card.title = 'Show on map';
  card.dataset.step = String(i);
  return card;
}

const copyCard = (c: JourneyCopy) => h('div', 'jcopy', h('p', 'jcopy-head', `Your journey as it was at ${fmtTime(c.at)}`),
  h('ol', 'jcopy-list', c.rides.map((r) => h('li', null,
    h('span', null, h('b', null, r.dep), ' ', h('b', null, r.line), ' from ', nameSpan(r.from), r.fromAt ? `, ${r.fromAt}` : ''),
    h('span', null, h('b', null, r.arr), ' at ', nameSpan(r.to), r.toAt ? `, ${r.toAt}` : '')))));

function callTime(stop: StopCall, which: StopTime, strong?: boolean) {
  const t = planMs(stop, which) || planMs(stop, which === 'dep' ? 'arr' : 'dep');
  return t ? h('span', 'tl-time', strong ? h('b', null, fmtTime(t)) : h('span', null, fmtTime(t)), kDelay(lateMin(stop, which))) : h('span', 'tl-time');
}

function rideLine(st: JourneyRideStep, i: number) {
  const j = st.s.line, on = followsRide(st.s), mode = modeOf(j.category);
  const label = `${mode === 'train' ? '' : (MODE_NAME[mode] || 'Bus') + ' '}${lineLabel(j)} to ${st.s.headsign}`;
  const head = h('span', 'ride-head', slashBreaks(st.s.headsign));
  head.setAttribute('translate', 'no');
  const b = kBtn('ride-line follow' + (on ? ' on' : ''), `Follow ${label} on the map`, () => toggleRide(i),
    kBadge(j, 'lg'), kIcon('go', 14), head, h('span', 'follow-cue', on ? 'Following' : 'Follow'));
  b.setAttribute('aria-pressed', String(on));
  b.dataset.followStep = String(i);
  return b;
}

function rideBlock(st: JourneyRideStep, i: number) {
  const s = st.s, j = s.line, mode = modeOf(j.category), list = s.stops;
  const { before, after } = laddersAround(journey.steps, i), [lo, hi] = ownStops(s, before, after);
  const t0 = before ? liveMs(before[before.length - 1].board, 'dep') : st.t0, t1 = after ? liveMs(after[0].alight, 'arr') : st.t1;
  const aboard = isOnboard(journey.conn) && journey.steps.find((x) => x.type === 'ride') === st;
  const li = lineVars(h('li', 'tl-ride' + (before ? ' from-ladder' : '') + (after ? ' into-ladder' : '')), j);
  if (!before) {
    li.append(h('div', 'tl-row board', aboard ? h('span', 'tl-time', h('b', null, 'Now')) : callTime(s.from, 'dep', true),
      h('span', 'tl-rail ride first', h('i', 'tl-node', kIcon(MODE_K[mode] || 'bus', 15))),
      aboard ? h('span', 'tl-name', h('strong', null, 'Already on ', kBadge(j)), h('small', 'tl-cue', `since ${stopName(s.from)}`))
        : h('span', 'tl-name', h('strong', null, slashBreaks(stopName(s.from)))),
      aboard ? null : kPlat(quayOf(st, 'dep'))));
  }
  const cancelled = rideCancelled({ parts: [s] }), headway = headwayText(s);
  const turns = continuesAs(s, (l) => lineLabel(KanteJourney.line(l.line, l.headsign)))
    .map((l) => ({ k: s.seqIdx[s.legs.indexOf(l)].get(l.from!.seq) ?? -1, line: KanteJourney.line(l.line, l.headsign), to: l.headsign }));
  const shown = turns.filter((t) => t.k >= lo && t.k < hi), goesOn = turns.filter((t) => !shown.includes(t));
  const lineAt = (k: number) => turns.filter((t) => t.k <= k).pop()?.line || j;
  const asLine = <E extends HTMLElement>(row: E, k: number) => (lineAt(k) === j ? row : lineVars(row, lineAt(k)));
  const part = (n: number) => {
    const a = n ? shown[n - 1].k + 1 : lo, b = n < shown.length ? shown[n].k : hi, key = n ? `${i}.${n}` : i, open = openStops.has(key);
    const count = b - a + (n < shown.length || !(before || after) ? 1 : 0);
    const from = n ? liveMs(list[shown[n - 1].k], 'dep') : t0, to = n < shown.length ? liveMs(list[shown[n].k], 'arr') : t1;
    const dur = kDur(Math.max(0, ((to || 0) - (from || 0)) / 1000));
    const sum = b > a ? kBtn('expander', null, () => {
      if (open) openStops.delete(key); else openStops.add(key);
      renderBody();
      jBody.querySelector<HTMLElement>(`.expander[data-stops="${key}"]`)?.focus({ preventScroll: true });
    }, kIcon(open ? 'up' : 'down', 16), `${count} ${count === 1 ? 'stop' : 'stops'} · ${dur}`) : h('span', 'quiet-line', count ? `Non-stop · ${dur}` : dur);
    if (sum instanceof HTMLButtonElement) { sum.setAttribute('aria-expanded', String(open)); sum.dataset.stops = String(key); }
    const rows = open ? list.slice(a, b).map((stop, m) => asLine(h('div', 'tl-row mid',
      h('span', 'tl-time', h('span', null, fmtTime(liveMs(stop, 'arr') || liveMs(stop, 'dep')))),
      h('span', 'tl-rail ride', h('i', 'tl-stopdot')), h('span', 'tl-name', slashBreaks(stopName(stop))),
      stop.onRequest ? h('small', 'tl-note', 'On request') : null), a + m)) : [];
    return { sum, rows };
  };
  const first = part(0), pred = hasForecast(s.from, 'dep') || hasForecast(s.to, 'arr');
  const liveTag = h('span', 'live-tag ' + (pred ? 'predicted' : 'timetable'), pred ? h('i', 'live-dot') : kIcon('clock', 12), pred ? 'Live times' : 'Timetable');
  li.append(h('div', 'tl-row', h('span', 'tl-time'), h('span', 'tl-rail ride'),
    h('div', 'tl-main',
      cancelled ? h('div', 'spare missed', kIcon('alert', 15), h('b', null, 'Cancelled')) : null,
      aboard ? null : standCard(st, i), aboard ? null : boardingStrip(st), rideLine(st, i),
      goesOn.map((g) => h('div', 'quiet-line', h('span', null, 'Stay on board, it goes on as'), kBadge(g.line), kIcon('go', 12), nameSpan(g.to))),
      headway ? h('div', 'quiet-line', kIcon('clock', 14), headway) : null,
      h('div', 'ride-sum', first.sum, liveTag),
      aboard ? null : rideWays(st, i, !journey.steps.slice(i + 1).some((x) => x.type === 'ride'), renderBody))),
    ...first.rows);
  shown.forEach((t, n) => {
    const next = part(n + 1), head = h('span', 'ride-head', slashBreaks(t.to));
    head.setAttribute('translate', 'no');
    li.append(
      lineVars(h('div', 'tl-row turn', callTime(list[t.k], 'arr', true),
        lineVars(h('span', 'tl-rail ride turn', h('i', 'tl-stay', kIcon('stay', 15))), lineAt(t.k - 1)),
        h('span', 'tl-name', h('strong', 'stay-head', 'Stay on board'), h('span', 'stay-at', 'at ', h('b', null, slashBreaks(stopName(list[t.k])))))), t.line),
      lineVars(h('div', 'tl-row', h('span', 'tl-time'), h('span', 'tl-rail ride'),
        h('div', 'tl-main', h('div', 'ride-line follow then', kBadge(t.line, 'lg'), kIcon('go', 14), head), h('div', 'ride-sum', next.sum))), t.line),
      ...next.rows);
  });
  if (!after) {
    li.append(asLine(h('div', 'tl-row alight', callTime(s.to, 'arr', true), h('span', 'tl-rail ride last', h('i', 'tl-enddot')),
      h('span', 'tl-name', h('small', 'tl-cue', 'Get off at'), h('strong', null, slashBreaks(stopName(s.to)))), kPlat(quayOf(st, 'arr'))), list.length - 1));
  }
  return li;
}

function footNote() {
  const walks = journey.steps.filter((st) => st.type === 'walk' || st.type === 'change');
  const mins = walks.reduce((sum, st) => sum + walkMinOf(st), 0);
  if (mins <= 0) return null;
  const dists = walks.map(walkDist), dist = dists.every((d) => d != null) ? dists.reduce((a, b) => a + b, 0) : null;
  return h('p', 'foot-note', `Total walking: ${kDur(mins * 60)}${dist ? ` (${fmtDist(dist)})` : ''}`);
}

function buildBody() {
  if (journey.list && journey.options) return listBody();
  const frag = document.createDocumentFragment(), shared = journey.shared;
  const senderNote = "Timed with the sender's settings: your walks and changes may take longer.";
  if (shared) {
    frag.append(h('div', 'shared-summary', h('strong', null, 'Shared journey'), h('span', null, journey.conn ? journeyHeadline() : shared.description || sharedWhen(shared)),
      shared.to.subtitle ? h('span', null, shared.to.subtitle) : null, journey.conn && journey.sharedBySender ? h('span', null, senderNote) : null));
  } else if (journey.conn && journey.sharedBySender) frag.append(h('p', 'foot-note', senderNote));
  if (!journey.conn) {
    if (shared) {
      frag.append(h('div', 'shared-acts', journey.options ? kBtn('pill-btn', null, () => {
        const opts = journey.options;
        if (!opts) return;
        journey.shared = null;
        journey.list = optionCount() > 1;
        journey.tab = opts.best === opts.walk ? 'walk' : 'pt';
        showOption(opts.best);
      }, 'See available routes') : null, kBtn('pill-btn', null, shareJourney, kIcon('share', 18), 'Share journey')));
      return frag;
    }
    if (sheet.msg === 'Finding a connection…') for (let k = 0; k < 4; k++) frag.append(h('div', 'skeleton'));
    else if (journey.dest && sheet.retry) { const c = copyFor(journey.dest.title); if (c) frag.append(copyCard(c)); }
    else if (journey.dest && !sheet.retry) { const ob = onboardCard(); if (ob) frag.append(ob); }
    return frag;
  }
  if (optionCount() < 2) {
    if (!isOnboard(journey.conn) || onboardState().kind !== 'chosen') { const ob = onboardCard(); if (ob) frag.append(ob); }
    else if (canOnboard()) frag.append(kBtn('ob-link', null, findOnboard, 'Not this vehicle?'));
  }
  if (!journey.overview && !sheet.focus) frag.append(kBtn('pill-btn overview-btn', null, overview, kIcon('map', 16), 'Show full journey'));
  for (const a of topAlerts(journey.conn)) frag.append(h('p', 'notice ' + a.severity, kIcon('alert', 16), h('span', null, a.text)));
  const tl = h('ol', 'tl'), conn = journey.conn;
  const ends = (at: 'start' | 'end') => SLOTS.render('journey.ends', (rows) => rows({ conn, at, time: at === 'start' ? journeyStart() : journeyEnd() })).flat();
  tl.append(...ends('start'));
  if (journey.steps[0]?.type === 'walk') tl.append(placeRow(journey.steps[0].t0, journey.from, 'from'));
  journey.steps.forEach((st, i) => {
    if (st.type === 'ride') tl.append(rideBlock(st, i));
    else if (st.type === 'change' && ladderOf(st).length) tl.append(ladder(st, i));
    else if (st.type === 'walk' || st.type === 'change') tl.append(walkBlock(st, i));
  });
  const last = journey.steps.filter((st) => st.type !== 'arrive').pop();
  if (last?.type === 'walk' && last.final) tl.append(placeRow(journeyEnd(), journey.dest ? journey.dest.title : 'Destination', 'to'));
  tl.append(...ends('end'));
  const note = footNote();
  frag.append(tl, ...(note ? [note] : []), h('div', 'sheet-end'));
  return frag;
}

let bodyFor: JourneyOptions | null = null;
function renderBody() {
  if (!sheet.focus) jBody.style.paddingBottom = '';
  const sc = sheetDetent === 'full' && journeyEl.classList.contains('sheet-scroll-all') ? journeyEl : jBody;
  const top = sc.scrollTop;
  jBody.replaceChildren(buildBody());
  const fresh = journey.list && !!journey.options && journey.options !== bodyFor;
  if (journey.list) bodyFor = journey.options;
  sc.scrollTop = fresh ? 0 : top;
  if (fresh) requestAnimationFrame(() => showChosen());
}

function showChosen(raised = false) {
  const row = jBody.querySelector<HTMLElement>('.jrow.shown');
  if (!row || !journey.list) return;
  const sc = sheetDetent === 'full' && journeyEl.classList.contains('sheet-scroll-all') ? journeyEl : jBody;
  const b = sc.getBoundingClientRect(), r = row.getBoundingClientRect(), bottom = Math.min(b.bottom, window.innerHeight);
  if (row === jBody.querySelector('.jrow') || r.bottom <= bottom) return;
  const room = sc.scrollHeight - sc.clientHeight - sc.scrollTop;
  const need = Math.min(r.bottom - bottom + 12, r.top - b.top - (sc === journeyEl ? 34 : 8));
  if (need <= room || raised || sheetDetent === 'full') { sc.scrollTop += need; return; }
  setDetent('full');
  setTimeout(() => showChosen(true), 360);
}

let ticketFoot: { conn: Journey; tracking: boolean; following: boolean; slots: number; bar: HTMLElement; refresh?: () => void } | null = null;
export function renderFoot() {
  if (!journey.conn || journey.list) { jFoot.replaceChildren(); ticketFoot = null; return; }
  const trackingOn = SETTINGS.prefs().fareTracking, following = document.body.classList.contains('following'), slots = SLOTS.version;
  if (ticketFoot?.conn === journey.conn && ticketFoot.tracking === trackingOn && ticketFoot.following === following
    && ticketFoot.slots === slots && ticketFoot.bar.isConnected) { refreshSave(); return; }
  const ticket = ticketLink(), pricing = fareRow(!!ticket);
  const bar = h('div', 'actionbar',
    following ? kBtn('pill-btn', 'Stop following the trip', () => { if (followLayer.isOpen()) followLayer.close(); else setFollowing(false); }, 'Stop') : null,
    following ? kBtn('round-btn', 'Back to where you are', startFollowing, kIcon('nav', 18)) : kBtn('pill-btn start', null, startFollowing, kIcon('nav', 18), 'Start'),
    ...SLOTS.render('journey.actions', (action) => action()),
    ticket, kBtn('round-btn', 'Share journey', shareJourney, kIcon('share', 18)), saveButton(),
    pricing && !pricing.form ? pricing.row : null);
  const old = ticketFoot?.bar.isConnected ? ticketFoot.bar : null;
  const focused = old && document.activeElement instanceof HTMLElement && old.contains(document.activeElement)
    ? [...old.querySelectorAll('button, a')].indexOf(document.activeElement) : -1;
  const turned = !!ticketFoot && ticketFoot.following !== following;
  jFoot.replaceChildren(bar, ...(pricing?.form ? [pricing.row, pricing.form] : []));
  ticketFoot = { conn: journey.conn, tracking: trackingOn, following, slots, bar, refresh: pricing?.refresh };
  if (focused >= 0 && (!document.activeElement || document.activeElement === document.body)) {
    const all = bar.querySelectorAll<HTMLElement>('button, a');
    all[turned ? 0 : Math.min(focused, all.length - 1)]?.focus({ preventScroll: true });
  }
}

export function renderSheet() {
  renderHead(true);
  renderBody();
  renderFoot();
  if (document.body.classList.contains('journey-mode')) {
    if (!journey.conn && sheetDetent === 'low' && jBody.querySelector('.jcopy')) placeSheet(overSearch() ? 'full' : 'mid', true);
    else if (sheetDetent === 'low') placeSheet('low', true);
  }
}

let sheetQueued = false, timesQueued = false;
export function queueSheet(times?: boolean) {
  if (times) timesQueued = true;
  if (sheetQueued) return;
  sheetQueued = true;
  requestAnimationFrame(() => {
    const t = timesQueued;
    sheetQueued = timesQueued = false;
    if (!journey.conn) return;
    renderHead();
    renderBody();
    if (!t) return;
    document.getElementById('jDep')!.textContent = fmtTime(journeyStart());
    updatePillTimes();
    renderBar();
    renderFoot();
  });
}

export function start() {
  PRICING_HISTORY.onChange(() => { if (!ticketFoot?.bar.isConnected) return; renderFoot(); ticketFoot?.refresh?.(); });
  SLOTS.onChange(['journey.stepViews', 'journey.actions', 'journey.fare', 'journey.optionRows', 'journey.ends', 'journey.span'], () => { if (journey.conn) queueSheet(true); });
}
