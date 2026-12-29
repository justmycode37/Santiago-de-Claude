import { KANTE, type KanteAsk } from '../engine.ts';
import { KanteJourney } from '../engine-journey.ts';
import {
  applyLiveTimes,
  footEnd,
  footPieces,
  liveMs,
  spareOf,
  splitLine,
  type JourneyChangeStep,
  type JourneyWalkStep,
  type WalkedPiece,
} from './journey-steps.ts';
import { fixAge, fixTime, takenFix, userAccuracy, userLngLat, walkCourse } from './location.ts';
import { cumOf, distKm, lengthKm, projectOnto } from '../geo.ts';
import { loadRules, rulesNow } from '../rules.ts';
import { newWalkRev, walkGoal, type WalkEnd } from './routing.ts';
import { queueSheet } from './sheet-content.ts';
import { scheduleProgress } from './live-line.ts';
import { nearestOnLine, tripLayout, type TrackState, type TripSnap } from './tracking.ts';
import { journey, sheet, tracking } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { nowMs, toNow } from '../now.ts';
import { coord, type Walk, type WalkRequestSchema } from '../kante-api.ts';

type FootStep = JourneyWalkStep | JourneyChangeStep;
interface Decision {
  state: string;
  id: number;
  fromKm: number | null;
  hold: boolean;
  take: boolean;
}
interface Run {
  steps: typeof journey.steps;
  st: FootStep;
  rev: number | undefined;
  lines: LngLat[][];
  state?: string;
}
let run: Run | undefined,
  lastEta = '';
function decide(walk: Run, step: number, event: object) {
  const rules = rulesNow();
  if (!rules) {
    void loadRules().catch(() => {});
    return;
  }
  const out = rules<Decision>('guidance', {
    state: walk.state,
    step,
    version: tracking.geoVersion,
    now: Date.now(),
    event,
  });
  walk.state = out.state;
  return out;
}
const gpsAcc = () => Math.max(takenFix()?.acc ?? userAccuracy, userAccuracy);
const walkedKm = (st: FootStep) => (st.walked || []).reduce((sum, pc) => sum + lengthKm(pc.coords), 0);
const lastEnd = (st: FootStep): WalkEnd => (st.ends?.at(-1) || [])[1] || {};
const etaKey = (st: FootStep) =>
  `${Math.floor(st.reroute!.eta / 60000)}|${st.type === 'change' ? spareOf(st).level : ''}`;
export function noteFix(s: TripSnap, fresh: boolean, fixAt: number, tol: number): boolean {
  const st = journey.steps[s.i],
    p = userLngLat,
    t = tracking.track;
  if (!p || !st || (st.type !== 'walk' && st.type !== 'change')) {
    run = undefined;
    return false;
  }
  if (st.reroute && fresh) followEta(st, s, fixAt);
  else if (fresh) st.got = there(st, Math.max(0, tripLayout().lens[s.i] - s.kmIn) * 1000, toNow(fixAt));
  if (
    s.guess ||
    t?.arrived ||
    t?.missed ||
    tracking.arrivedAt === journey.steps ||
    st._modelDrawn ||
    (st._askFor === st.lines && st._netFor !== st.lines) ||
    !st.walks?.some((w) => w?.net && !w.approx)
  ) {
    run = undefined;
    return false;
  }
  const line = st.lines.flat(),
    near = projectOnto(line, cumOf(line), p);
  if (!near) return false;
  if (!run || run.steps !== journey.steps || run.st !== st || run.lines !== st.lines || run.rev !== st.walkRev)
    run = { steps: journey.steps, st, lines: st.lines, rev: st.walkRev };
  const levels = st.walks.flatMap((w, k) => w?.levels ?? st.lines[k].map(() => null)),
    under = levels.length === line.length && Math.min(levels[near.i] ?? 0, levels[near.i + 1] ?? 0) < 0;
  const out = decide(run, s.i, {
    fix: {
      at: fixAt,
      fresh,
      p,
      acc: gpsAcc(),
      under,
      d: near.d,
      km: walkedKm(st) + near.km,
      tol,
      endM: Math.min(tripLayout().lens[s.i] - s.kmIn, distKm(p, line.at(-1)!)) * 1000,
      off: !!t?.off,
    },
  });
  if (out?.fromKm != null) ask(run, out.id, out.fromKm, p);
  return out?.hold ?? false;
}
function ask(walk: Run, id: number, fromKm: number, p: LngLat) {
  const { st } = walk;
  const now = nowMs(),
    goal = walkGoal(st, st.lines.at(-1)!.at(-1)!),
    to = lastEnd(st),
    { limitS } = rerouteAsk(st, now);
  const deg = walkCourse(fixTime());
  const body: KanteAsk<typeof WalkRequestSchema> = {
    from: { pos: coord(p), ...(deg != null && { heading: Math.round(deg) }) },
    to: { pos: coord(goal), ...(to.quay && { quay: to.quay }), ...(to.exact && { exact: true }) },
    options: KanteJourney.options(),
    time: Math.floor(now / 1000),
    ...(limitS != null && { limitS }),
  };
  KANTE.walk(body).then(
    (w) => settle(walk, id, fromKm, w),
    (e) => settle(walk, id, fromKm, undefined, e),
  );
}
export function rerouteAsk(st: FootStep, now = nowMs()): { time: number; limitS: number | null } {
  const ride = st.type === 'change' || !st.final ? st.nextRide : null,
    dep = ride ? liveMs(ride.s.from, 'dep') : null;
  const extra = st.type === 'change' ? ((SETTINGS.prefs ? SETTINGS.prefs().extraChangeMin : 0) || 0) * 60 : 0;
  return {
    time: Math.floor(now / 1000),
    limitS: dep != null ? Math.max(0, Math.round((dep - now) / 1000 - extra)) : null,
  };
}
function settle(walk: Run, id: number, fromKm: number, w?: Walk, err?: unknown) {
  if (run !== walk) return;
  const { st } = walk,
    i = journey.steps.indexOf(st),
    t = tracking.track;
  if (
    i < 0 ||
    walk.steps !== journey.steps ||
    st.lines !== walk.lines ||
    (t && t.i !== i) ||
    t?.arrived ||
    t?.missed ||
    tracking.arrivedAt === journey.steps
  ) {
    run = undefined;
    return scheduleProgress();
  }
  if (st.walkRev !== walk.rev) {
    // A newer request for the same line supersedes this answer. Keep fixes measured on that line.
    walk.rev = st.walkRev;
    decide(walk, i, { reply: { id, result: 'drop' } });
    return scheduleProgress();
  }
  const r = w && KanteJourney.routed(w);
  if (!r || r.approx || r.noPath || (r.approxTo ?? 0) > 0) {
    const result = w || KANTE.failure(err) === 'refused' ? 'refused' : 'down';
    decide(walk, i, { reply: { id, result } });
    return scheduleProgress();
  }
  if (!t || !userLngLat) {
    decide(walk, i, { reply: { id, result: 'drop' } });
    return scheduleProgress();
  }
  const near = nearestOnLine(r.coords, userLngLat),
    walked = cutPieces(st, fromKm),
    left = walked.at(-1)?.coords.at(-1) || st.lines[0][0];
  if (distKm(left, r.coords[0]) > 0.001) walked.push({ coords: [left, r.coords[0]], guess: true });
  const kmIn = walked.reduce((km, pc) => km + lengthKm(pc.coords), near.km);
  const reply = { id, result: 'way', at: fixTime(), acc: gpsAcc(), d: near.d, km: kmIn };
  if (!decide(walk, i, { reply })?.take) return scheduleProgress();
  Object.assign(st, {
    walked,
    lines: [r.coords],
    walks: [r],
    floors: r.floors.length ? r.floors : null,
    kanteWalk: true,
    _modelDrawn: false,
    ends: [[{}, lastEnd(st)]],
  });
  newWalkRev(st).done();
  tracking.geoVersion++;
  walk.lines = st.lines;
  walk.rev = st.walkRev;
  const { guess: _, walkedKmIn: __, aside: ___, ...base } = t;
  tracking.track = {
    ...base,
    i,
    kmIn,
    km: tripLayout().km0[i] + kmIn,
    d: near.d,
    v: tracking.geoVersion,
    offCount: 0,
    off: false,
  } as TrackState;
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
    out.push(len <= left ? pc : { coords: splitLine(pc.coords, left / len)[0], guess: pc.guess });
    left -= len;
  }
  return out;
}
export function rerouteTimes(st: FootStep, kmOn?: number) {
  const pace = KanteJourney.options().walkSpeed,
    walks = st.walks || [],
    lens = st.lines.map(lengthKm);
  const remKm = lens.reduce((a, b) => a + b, 0),
    remM = lens.reduce((a, km, k) => a + (walks[k]?.dist ?? km * 1000), 0);
  const remS = lens.reduce((a, km, k) => a + (walks[k]?.walkS ?? (km * 1000 * 1.35) / pace), 0);
  const t = tracking.track,
    i = journey.steps.indexOf(st),
    onIt = !!t && t.i === i && !!userLngLat;
  const on = kmOn ?? (onIt ? nearestOnLine(st.lines.flat(), userLngLat!).km : 0);
  const sPerM = remS / Math.max(1, remKm * 1000),
    at = fixAge() < 20000 ? toNow(fixTime()) : nowMs();
  const past = !!t && i >= 0 && t.i > i && !!st.reroute,
    leftM = Math.max(0, remKm - on) * 1000,
    doneM = walkedKm(st) * 1000;
  st.reroute = { sPerM, eta: past ? st.reroute!.eta : at + leftM * 1000 * sPerM };
  if (!past) st.got = there(st, onIt ? leftM : Infinity, at);
  const walkS = Math.round(doneM / pace + remS),
    min = Math.round(KanteJourney.walkSecs({ distanceM: doneM + remM, durationS: walkS }) / 60);
  Object.assign(
    st,
    { walkS, walkEst: !walks.every((w) => w?.walkS != null) },
    st.type === 'change' ? { walkMin: min } : { min },
  );
  applyLiveTimes(journey.steps);
  lastEta = etaKey(st);
}
const there = (st: FootStep, leftM: number, at: number, g = st.got, end = footEnd(st)): FootStep['got'] =>
  !end ||
  (g && distKm(g.ll, end) < 0.001) ||
  (userLngLat ? distKm(userLngLat, end) * 1000 : Infinity) >= 30 ||
  leftM >= 90
    ? g
    : { at: Math.min(at, Math.max(st.t1 ?? at, st.seen ?? -Infinity)), ll: end };
function followEta(st: FootStep, s: TripSnap, fixAt: number) {
  const left = Math.max(0, tripLayout().lens[s.i] - s.kmIn) * 1000,
    at = toNow(fixAt);
  st.reroute!.eta = at + left * st.reroute!.sPerM * 1000;
  st.got = there(st, left, at);
  applyLiveTimes(journey.steps);
  const k = etaKey(st);
  if (k === lastEta) return;
  lastEta = k;
  queueSheet(true);
}
