// Live walking rerouting when GPS departs from the routed footpath.
import { KANTE, type KanteAsk, type KanteFloorChange } from '../engine.ts';
import { KanteJourney } from '../engine-journey.ts';
import { applyLiveTimes, footPieces, liveMs, spareOf, splitLine, type JourneyChangeStep, type JourneyStep, type JourneyWalkStep, type WalkedPiece } from './journey-steps.ts';
import { fixAge, fixTime, takenFix, userAccuracy, userLngLat } from './location.ts';
import { walkCourse } from './heading.ts';
import { distKm, lengthKm } from '../geo.ts';
import { newWalkRev, walkGoal, type RoutedWalk, type WalkEnd } from './routing.ts';
import { queueSheet } from './sheet-content.ts';
import { scheduleProgress } from './live-line.ts';
import { nearestOnLine, tripLayout, type TrackState, type TripSnap } from './tracking.ts';
import { journey, sheet, tracking } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { nowMs, toNow } from '../now.ts';
import { coord, type Walk, type WalkRequestSchema } from '../kante-api.ts';

type FootStep = JourneyWalkStep | JourneyChangeStep;

const MAX_ACC = 60;
const COARSE_ACC = 30;
const HOLD_MS = 15000;
const FLIGHT_MS = 10000;
const END_M = 30;
const CONFIRM = { farN: 2, farMs: 2000, n: 3, ms: 3000, movedM: 10, gapMs: 10000 };
const CONFIRM_COARSE = { farN: 3, farMs: 5000, n: 5, ms: 8000, movedM: 25, movedAcc: 0.6, gapMs: 15000, backM: 5 };
const WAIT = { taken: 10000, refused: 20000, down: 30000, movedMs: 5000, movedM: 30 };

const gpsAcc = () => Math.max(takenFix()?.acc ?? userAccuracy, userAccuracy);
const enterTol = (acc: number) => Math.max(20, acc) + 12;
const clearTol = (acc: number) => Math.max(15, acc);

interface Candidate {
  st: FootStep;
  lines: LngLat[][];
  n: number;
  firstAt: number;
  firstLL: LngLat;
  firstD: number;
  lastAt: number;
  farN: number;
  farAt: number;
  fromKm: number;
}
interface Flight { st: FootStep; rev: number | undefined; lines: LngLat[][]; at: number; from: LngLat; fromKm: number }

const R = {
  steps: null as JourneyStep[] | null,
  lastOn: null as { st: FootStep; km: number; at: number; v: number } | null,
  cand: null as Candidate | null,
  offSince: 0,
  flight: null as Flight | null,
  waitUntil: 0,
  waitFor: '' as '' | 'taken' | 'refused' | 'down',
  refusedAt: null as { ll: LngLat; at: number } | null,
  etaKey: '',
};

const isFoot = (st: JourneyStep | undefined): st is FootStep => !!st && (st.type === 'walk' || st.type === 'change');
const walkedKm = (st: FootStep) => (st.walked || []).reduce((sum, pc) => sum + lengthKm(pc.coords), 0);
const lastEnd = (st: FootStep): WalkEnd => (st.ends?.at(-1) || [])[1] || {};
const movedOn = (p: LngLat) => R.waitFor === 'refused' && !!R.refusedAt && Date.now() - R.refusedAt.at >= WAIT.movedMs && distKm(R.refusedAt.ll, p) * 1000 >= WAIT.movedM;
const mayAsk = (p: LngLat) => !R.flight && (Date.now() >= R.waitUntil || movedOn(p));

export function noteFix(s: TripSnap, fresh: boolean, fixAt: number, tol: number): boolean {
  if (R.steps !== journey.steps) {
    Object.assign(R, { steps: journey.steps, lastOn: null, cand: null, offSince: 0, flight: null, waitUntil: 0, waitFor: '', refusedAt: null });
  }
  const st = journey.steps[s.i];
  const p = userLngLat;
  if (!p || !isFoot(st)) { R.cand = null; R.offSince = 0; return holding(null, p); }
  if (st.reroute && fresh) followEta(st, s, fixAt);
  const ok = eligible(st, s, p);
  if (ok === 'coarse') return holding(st, p);
  if (!ok) { R.cand = null; R.offSince = 0; return holding(st, p); }
  const acc = gpsAcc();
  const coarse = acc > COARSE_ACC;
  const C = coarse ? CONFIRM_COARSE : CONFIRM;
  const done = walkedKm(st);
  const near = nearestOnLine(st.lines.flat(), p);
  if (near.d <= clearTol(acc)) {
    R.lastOn = { st, km: done + near.km, at: fixAt, v: tracking.geoVersion };
    Object.assign(R, { cand: null, offSince: 0, flight: null });
    return holding(st, p);
  }
  if (near.d <= enterTol(acc) || !fresh) return holding(st, p);
  if (!R.offSince) R.offSince = Date.now();
  let c = R.cand;
  if (!c || c.st !== st || c.lines !== st.lines || fixAt - c.lastAt > C.gapMs) {
    const on = R.lastOn;
    const fromKm = on && on.st === st && on.v === tracking.geoVersion && fixAt - on.at < 60000 && on.km <= done + near.km ? on.km : done + near.km;
    c = R.cand = { st, lines: st.lines, n: 0, firstAt: fixAt, firstLL: p, firstD: near.d, lastAt: fixAt, farN: 0, farAt: fixAt, fromKm };
  }
  c.n++;
  c.lastAt = fixAt;
  if (near.d > tol) { if (!c.farN) c.farAt = fixAt; c.farN++; } else c.farN = 0;
  const movedM = coarse ? Math.max(CONFIRM_COARSE.movedM, CONFIRM_COARSE.movedAcc * acc) : CONFIRM.movedM;
  const sure = (c.farN >= C.farN && fixAt - c.farAt >= C.farMs)
    || (c.n >= C.n && fixAt - c.firstAt >= C.ms && distKm(c.firstLL, p) * 1000 >= movedM && (!coarse || near.d >= c.firstD - CONFIRM_COARSE.backM));
  if (sure && mayAsk(p)) ask(st, c, p);
  return holding(st, p);
}

function holding(st: FootStep | null, p: LngLat | null) {
  if (!st || tracking.track?.off) return false;
  if (R.flight) return R.flight.st === st && Date.now() - R.flight.at < FLIGHT_MS;
  if (!R.cand || R.cand.st !== st || !R.offSince || Date.now() - R.offSince >= HOLD_MS) return false;
  return R.waitFor === 'taken' || Date.now() >= R.waitUntil || (!!p && movedOn(p));
}

function eligible(st: FootStep, s: TripSnap, p: LngLat): boolean | 'coarse' {
  const t = tracking.track;
  if (s.guess || t?.arrived || t?.missed || tracking.arrivedAt === journey.steps) return false;
  if (fixAge() > 20000 || !st.lines.length || st._modelDrawn) return false;
  if (st._askFor === st.lines && st._netFor !== st.lines) return false;
  if (!(st.walks || []).some((w) => w?.net && !w.approx)) return false;
  const end = st.lines.at(-1)!.at(-1)!;
  if (!((tripLayout().lens[s.i] - s.kmIn) * 1000 > END_M && distKm(p, end) * 1000 > END_M)) return false;
  return gpsAcc() > 0 && gpsAcc() <= MAX_ACC ? true : 'coarse';
}

function ask(st: FootStep, c: Candidate, p: LngLat) {
  const now = nowMs();
  const lines = st.lines;
  const goal = walkGoal(st, lines.at(-1)!.at(-1)!);
  const to = lastEnd(st);
  const { limitS } = rerouteAsk(st, now);
  const f: Flight = { st, rev: st.walkRev, lines, at: Date.now(), from: p, fromKm: c.fromKm };
  R.flight = f;
  R.cand = null;
  const deg = walkCourse(fixTime());
  const body: KanteAsk<typeof WalkRequestSchema> = {
    from: { pos: coord(p), ...(deg != null ? { heading: Math.round(deg) } : {}) },
    to: { pos: coord(goal), ...(to.quay ? { quay: to.quay } : {}), ...(to.exact ? { exact: true } : {}) },
    options: KanteJourney.options(),
    time: Math.floor(now / 1000),
    ...(limitS != null ? { limitS } : {}),
  };
  KANTE.walk(body).then((w) => answered(f, w), (e) => failed(f, e));
}

export function rerouteAsk(st: FootStep, now = nowMs()): { time: number; limitS: number | null } {
  const ride = st.type === 'change' || !st.final ? st.nextRide : null;
  const dep = ride ? liveMs(ride.s.from, 'dep') : null;
  const extra = st.type === 'change' ? ((SETTINGS.prefs ? SETTINGS.prefs().extraChangeMin : 0) || 0) * 60 : 0;
  return { time: Math.floor(now / 1000), limitS: dep != null ? Math.max(0, Math.round((dep - now) / 1000 - extra)) : null };
}

function answered(f: Flight, w: Walk) {
  if (R.flight !== f) return;
  R.flight = null;
  const r = KanteJourney.routed(w);
  if (!current(f) || !(gpsAcc() > 0 && gpsAcc() <= MAX_ACC)) { scheduleProgress(); return; }
  if (!r || r.approx || r.noPath || (r.approxTo != null && r.approxTo > 0)) { refused(f.from); return; }
  if (nearestOnLine(r.coords, userLngLat!).d > enterTol(gpsAcc())) { scheduleProgress(); return; }
  apply(f, r);
}

function failed(f: Flight, e: unknown) {
  if (R.flight !== f) return;
  R.flight = null;
  if (KANTE.failure(e) === 'refused') { refused(f.from); return; }
  Object.assign(R, { waitUntil: Date.now() + WAIT.down, waitFor: 'down' });
  scheduleProgress();
}

function refused(ll: LngLat) {
  const now = Date.now();
  Object.assign(R, { waitUntil: now + WAIT.refused, waitFor: 'refused', refusedAt: { ll, at: now } });
  scheduleProgress();
}

function current(f: Flight) {
  const t = tracking.track;
  const i = journey.steps.indexOf(f.st);
  return i >= 0 && R.steps === journey.steps && f.st.walkRev === f.rev && f.st.lines === f.lines
    && !!t && t.i === i && !t.arrived && !t.missed && tracking.arrivedAt !== journey.steps && fixAge() < 20000 && !!userLngLat;
}

function apply(f: Flight, r: RoutedWalk & { floors: KanteFloorChange[] }) {
  const st = f.st;
  const i = journey.steps.indexOf(st);
  const to = lastEnd(st);
  const walked = cutPieces(st, f.fromKm);
  const left = walked.at(-1)?.coords.at(-1) || st.lines[0][0];
  const junction = r.coords[0];
  if (distKm(left, junction) > 0.001) walked.push({ coords: [left, junction], guess: true });
  Object.assign(st, { walked, lines: [r.coords], walks: [r], floors: r.floors.length ? r.floors : null, kanteWalk: true, _modelDrawn: false, ends: [[{}, to]] });
  newWalkRev(st).done();
  tracking.geoVersion++;
  const near = nearestOnLine(r.coords, userLngLat!);
  const lay = tripLayout();
  const kmIn = walkedKm(st) + near.km;
  const t: TrackState = { ...tracking.track!, i, kmIn, km: lay.km0[i] + kmIn, d: near.d, v: tracking.geoVersion, offCount: 0, off: false };
  delete t.guess;
  delete t.walkedKmIn;
  tracking.track = t;
  R.lastOn = { st, km: kmIn, at: fixTime(), v: tracking.geoVersion };
  Object.assign(R, { waitUntil: Date.now() + WAIT.taken, waitFor: 'taken', refusedAt: null, offSince: 0 });
  rerouteTimes(st, near.km);
  if (sheet.focus?.step === i) sheet.focus = null;
  journey.routeKey = '';
  queueSheet(true);
  scheduleProgress();
}

function cutPieces(st: FootStep, km: number): WalkedPiece[] {
  const out = (st.walked || []).slice();
  let left = km - walkedKm(st);
  for (const pc of footPieces(st)) {
    if (left <= 0) break;
    const len = lengthKm(pc.coords);
    if (len <= left) { out.push(pc); left -= len; continue; }
    out.push({ coords: splitLine(pc.coords, left / len)[0], guess: pc.guess });
    break;
  }
  return out;
}

export function rerouteTimes(st: FootStep, kmOn?: number) {
  const pace = KanteJourney.options().walkSpeed;
  const walks = st.walks || [];
  let remS = 0;
  let remM = 0;
  let remKm = 0;
  st.lines.forEach((l, k) => {
    const w = walks[k];
    const km = lengthKm(l);
    remKm += km;
    remM += w?.dist != null ? w.dist : km * 1000;
    remS += w?.walkS != null ? w.walkS : (km * 1000 * 1.35) / pace;
  });
  const t = tracking.track;
  const i = journey.steps.indexOf(st);
  const onIt = !!t && t.i === i && !!userLngLat;
  const on = kmOn != null ? kmOn : onIt ? nearestOnLine(st.lines.flat(), userLngLat!).km : 0;
  const sPerM = remS / Math.max(1, remKm * 1000);
  const at = fixAge() < 20000 ? toNow(fixTime()) : nowMs();
  const past = !!t && i >= 0 && t.i > i && !!st.reroute;
  st.reroute = { sPerM, eta: past ? st.reroute!.eta : at + Math.max(0, remKm - on) * 1e6 * sPerM };
  const doneM = walkedKm(st) * 1000;
  st.walkS = Math.round(doneM / pace + remS);
  st.walkEst = !walks.every((w) => w?.walkS != null);
  const min = Math.round(KanteJourney.walkSecs({ distanceM: doneM + remM, durationS: st.walkS }) / 60);
  if (st.type === 'change') st.walkMin = min;
  else st.min = min;
  applyLiveTimes(journey.steps);
  R.etaKey = etaKey(st);
}

const etaKey = (st: FootStep) => `${Math.floor(st.reroute!.eta / 60000)}|${st.type === 'change' ? spareOf(st).level : ''}`;

function followEta(st: FootStep, s: TripSnap, fixAt: number) {
  const left = Math.max(0, tripLayout().lens[s.i] - s.kmIn) * 1000;
  st.reroute!.eta = toNow(fixAt) + left * st.reroute!.sPerM * 1000;
  applyLiveTimes(journey.steps);
  const k = etaKey(st);
  if (k !== R.etaKey) { R.etaKey = k; queueSheet(true); }
}
