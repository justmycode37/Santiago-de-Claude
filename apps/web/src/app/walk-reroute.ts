import { KANTE, type KanteAsk } from '../engine.ts';
import { KanteJourney } from '../engine-journey.ts';
import {
  applyLiveTimes,
  footEnd,
  gotAt,
  footPieces,
  liveMs,
  spareOf,
  splitLine,
  wayKnown,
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
import { nearestOnLine, tripLayout, type TrackState } from './tracking.ts';
import { journey, sheet, tracking } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { nowMs, toNow } from '../now.ts';
import { coord, type Walk, type WalkRequestSchema } from '../kante-api.ts';

type FootStep = JourneyWalkStep | JourneyChangeStep;
export interface WalkDecision {
  state: string;
  id: number;
  fromKm: number | null;
  anchor: { d: number; onKm: number; kmIn: number } | null;
  budget: { time: number; limitS: number | null } | null;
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
  const out = rules<WalkDecision>('guidance', {
    state: walk.state,
    step,
    version: tracking.geoVersion,
    now: nowMs(),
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
export function walkInput() {
  return {
    marginS: (SETTINGS.prefs?.().extraChangeMin || 0) * 60,
    state:
      run?.steps === journey.steps && run.lines === run.st.lines && run.rev === run.st.walkRev ? run.state : undefined,
  };
}
/** The clock or the routing settings changed: no answer asked for before counts. */
export function resetWalk() {
  run = undefined;
}
export function applyWalk(
  decision: WalkDecision | null,
  eta: { step: number; at: number } | null,
  t: TrackState | null,
) {
  const st = t && journey.steps[t.i];
  if (eta) {
    const walk = journey.steps[eta.step];
    if (walk.type === 'walk' || walk.type === 'change') followEta(walk, eta.at);
  }
  if (!t) {
    if (run && decision) run.state = decision.state;
    return;
  }
  if (!decision || !st || (st.type !== 'walk' && st.type !== 'change') || !userLngLat) {
    run = undefined;
    return;
  }
  if (!run || run.steps !== journey.steps || run.st !== st || run.lines !== st.lines || run.rev !== st.walkRev)
    run = { steps: journey.steps, st, lines: st.lines, rev: st.walkRev };
  run.state = decision.state;
  if (decision.budget && decision.fromKm != null) ask(run, decision.id, decision.fromKm, userLngLat, decision.budget);
}
function ask(walk: Run, id: number, fromKm: number, p: LngLat, budget: NonNullable<WalkDecision['budget']>) {
  const { st } = walk;
  const goal = walkGoal(st, st.lines.at(-1)!.at(-1)!),
    to = lastEnd(st);
  const { time, limitS } = budget;
  const deg = walkCourse(fixTime());
  const body: KanteAsk<typeof WalkRequestSchema> = {
    from: { pos: coord(p), ...(deg != null && { heading: Math.round(deg) }) },
    to: { pos: coord(goal), ...(to.quay && { quay: to.quay }), ...(to.exact && { exact: true }) },
    options: KanteJourney.options(),
    time,
    ...(limitS != null && { limitS }),
  };
  KANTE.walk(body).then(
    (w) => settle(walk, id, fromKm, w),
    (e) => settle(walk, id, fromKm, undefined, e),
  );
}
export function rerouteAsk(st: FootStep, now = nowMs()) {
  const dep = st.nextRide ? liveMs(st.nextRide.s.from, 'dep') : null;
  return rulesNow()?.<{ time: number; limitS: number | null }>('ways', {
    reroute: {
      nowS: now / 1000,
      departureS: dep == null ? null : dep / 1000,
      change: st.type === 'change',
      finalWalk: !!st.final,
      marginS: (SETTINGS.prefs?.().extraChangeMin || 0) * 60,
    },
  });
}
function settle(walk: Run, id: number, fromKm: number, w?: Walk, err?: unknown) {
  if (run !== walk) return;
  const { st } = walk,
    i = journey.steps.indexOf(st),
    t = tracking.track;
  if (i < 0 || walk.steps !== journey.steps) return;
  const r = w && KanteJourney.routed(w);
  const walked = cutPieces(st, fromKm),
    left = walked.at(-1)?.coords.at(-1) || st.lines[0]?.[0],
    first = r?.coords[0];
  if (left && first && distKm(left, first) > 0.001) walked.push({ coords: [left, first], guess: true });
  const answer = {
    id,
    current: t?.i,
    superseded: st.walkRev !== walk.rev || st.lines !== walk.lines,
    arrived: !!t?.arrived || tracking.arrivedAt === journey.steps,
    missed: !!t?.missed,
    refused: !w && KANTE.failure(err) === 'refused',
    approximate: !!r?.approx || !!r?.noPath,
    start: r?.approxTo,
    line: w ? (r?.coords.map(([lon, lat]) => [lat, lon]) ?? []) : undefined,
    point: userLngLat && [userLngLat[1], userLngLat[0]],
    at: toNow(fixTime()),
    acc: gpsAcc(),
    doneKm: walked.reduce((km, pc) => km + lengthKm(pc.coords), 0),
  };
  walk.rev = st.walkRev;
  const near = decide(walk, i, { answer })?.anchor;
  if (!near || !r || !t) return scheduleProgress();
  const { kmIn } = near;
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
  rerouteTimes(st, near.onKm);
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
interface WalkTimes {
  eta: number;
  sPerM: number;
  at: number;
  leftM: number;
  walkS: number;
  minutes: number;
}
export function rerouteTimes(st: FootStep, kmOn?: number) {
  const walks = st.walks || [],
    t = tracking.track,
    i = journey.steps.indexOf(st),
    onIt = !!t && t.i === i && !!userLngLat,
    past = !!t && i >= 0 && t.i > i && !!st.reroute;
  const times = rulesNow()?.<WalkTimes>('tracking', {
    walk: {
      pieces: st.lines.map((line, k) => ({
        km: lengthKm(line),
        metres: walks[k]?.dist,
        seconds: walks[k]?.walkS,
        straight: walks[k]?.walkS == null,
      })),
      pace: KanteJourney.options().walkSpeed,
      doneKm: walkedKm(st),
      onKm: kmOn ?? (onIt ? nearestOnLine(st.lines.flat(), userLngLat!).km : 0),
      now: nowMs(),
      fixAt: Number.isFinite(fixAge()) ? toNow(fixTime()) : null,
      pastEta: past ? st.reroute!.eta : null,
    },
  });
  if (!times) return;
  const { eta, sPerM, walkS, minutes: min } = times;
  st.reroute = { sPerM, eta };
  if (!past && onIt) progress(st, times.leftM, times.at);
  Object.assign(st, { walkS, ...wayKnown(st, walks) }, st.type === 'change' ? { walkMin: min } : { min });
  applyLiveTimes(journey.steps);
  lastEta = etaKey(st);
}
function progress(st: FootStep, leftM: number, at: number, sPerM?: number) {
  const end = footEnd(st);
  const result = rulesNow()?.<{ got: number | null; eta: number | null }>('tracking', {
    progress: {
      at,
      leftM,
      sPerM,
      endM: end && userLngLat && gotAt(st) == null ? distKm(userLngLat, end) * 1000 : null,
      scheduled: st.t1,
      seen: st.seen,
    },
  });
  if (result?.got != null && end) st.got = { at: result.got, ll: end };
  if (result?.eta != null && st.reroute) st.reroute.eta = result.eta;
}
function followEta(st: FootStep, at: number) {
  if (!st.reroute) return;
  st.reroute.eta = at;
  applyLiveTimes(journey.steps);
  const k = etaKey(st);
  if (k === lastEta) return;
  lastEta = k;
  queueSheet(true);
}
