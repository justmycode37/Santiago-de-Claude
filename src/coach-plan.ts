// Which coach to take on a train ride, chosen once for the whole ride: the one with the shortest walk to its door
// where you get on plus from its door where you get off, among the coaches that suit you (your class, open, a
// wheelchair space when you need one, in the part of a train that splits that goes where you get off). The same
// choice is shown wherever the 3D view opens: at the boarding platform (the walk leads into the coach), at the
// alighting platform (the walk starts from it) and at a change (from the coach you arrive in to the one you take).
// docs/train-formation.md
//
//   planCoach(train, ctx) → Promise<CoachPlan | null>     null: not a train, or nothing to choose from
//   pickCoach(candidates) → id | null                      (pure: the tests use it)
//   doorsOf(layout, idx) → Door[]                          a coach's doors on the platform, as the view draws them
//
// Crowding does not take part: the occupancy forecast is one figure per class for the whole train (no open source
// has it per coach), so it cannot tell two coaches of your class apart. The card shows it as it is.
import { coachesAt, coachesFor, formationFor, type Station3DTrain, type TrainCoach, type TrainEngine, type TrainPickMissing } from './train-formation.ts';
import { FILLER, layoutTrain, type TrainLayout } from './train-layout.ts';
import type { StationRoute, StationRouteEndpoint, StationRoutePrefs } from './station-route.ts';

/** A door's middle from the end of its coach (m; from a driving end with its sloped nose, NOSE_DOOR_M), and its spot
 *  on the platform from the middle of the track (m). The renderer draws the doors at the same places. */
export const DOOR_IN_M = 2.9;
export const NOSE_DOOR_M = 4.4;
const DOOR_SIDE_M = 2.6;

/** A coach door: where along the platform (s), the spot on the platform in front of it, and the coach's inside. */
interface Door { s: number; xy: XY; inside: XY; sector: string | null }
/** Where you get on or off the chosen coach, and the walk weighed there (seconds; null: not weighed). */
export interface CoachEnd { idx: number; door: Door | null; seconds: number | null }
export interface CoachPlan {
  coachId: string | null;
  board: CoachEnd | null;
  alight: CoachEnd | null;
  /** Why no coach is chosen. */
  missing: TrainPickMissing | 'unreachable' | 'unmatched' | null;
  /** The walks the choice weighed: to the train ('in'), from it ('out'). */
  weighed: ('in' | 'out')[];
  /** Not a coach of your class, but the nearest door of the train (planNearestDoor): 'formation': the nearest open
   *  coach of the known formation (none of your class or with what you need); the order of its coaches is not known
   *  ('sectors': where the timetable says it stops; 'arrival': not even that, round where the way reaches the
   *  platform). */
  nearest?: 'formation' | 'sectors' | 'arrival';
  /** With `nearest`: how the train was laid out for it (the view lays it out the same, so the coach is the same). */
  lay?: { sectors: string[]; around: XY | null; maxLen?: number };
}
export interface CoachPlanContext {
  engine: TrainEngine;
  /** A station model and the router (Station3D.loadData); null when it cannot be had. */
  loadModel(key: string): Promise<StationModel | null>;
  router(): typeof StationRoute | null;
  cls: 1 | 2;
  prefs: StationRoutePrefs | null;
}

/** The doors of coach `idx` (an index into the coaches the layout was made from): none for a locomotive. */
export function doorsOf(layout: TrainLayout, idx: number): Door[] {
  const car = layout.cars.find((c) => c.idx === idx);
  // a coach of the formation with seats, or one of a train laid out without it (its kind is not known: any has doors)
  if (!car || (!car.coach && car.idx < FILLER) || (car.coach && (car.coach.kind === 'loco' || car.coach.kind === 'luggage' || car.coach.kind === 'other'))) return [];
  const L = car.s1 - car.s0, ia = car.noseA ? NOSE_DOOR_M : DOOR_IN_M, ib = car.noseB ? NOSE_DOOR_M : DOOR_IN_M;
  const at = L > ia + ib + 2 ? [car.s0 + ia, car.s1 - ib] : [(car.s0 + car.s1) / 2];
  return at.map((s) => {
    const p = layout.at(s);
    const sec = layout.sectors.find((x) => s >= Math.min(x.s0, x.s1) && s <= Math.max(x.s0, x.s1));
    return { s, xy: [p[0] + layout.side[0] * DOOR_SIDE_M, p[1] + layout.side[1] * DOOR_SIDE_M] as XY, inside: p, sector: sec ? sec.name : null };
  });
}

/** The candidate with the shortest walk in plus out. A side weighed for some candidates rules out those it has no
 *  way for (Infinity); a side weighed for none (null everywhere) does not count. Ties: the shorter walk in, then
 *  the order given. */
export function pickCoach(cands: { id: string; inS: number | null; outS: number | null }[]): string | null {
  const weighIn = cands.some((c) => c.inS != null), weighOut = cands.some((c) => c.outS != null);
  const ok = cands.filter((c) => (!weighIn || (c.inS != null && Number.isFinite(c.inS))) && (!weighOut || (c.outS != null && Number.isFinite(c.outS))));
  if (!ok.length) return null;
  const tot = (c: { inS: number | null; outS: number | null }) => (weighIn ? c.inS! : 0) + (weighOut ? c.outS! : 0);
  let best = ok[0];
  for (const c of ok.slice(1)) if (tot(c) < tot(best) - 0.5 || (Math.abs(tot(c) - tot(best)) <= 0.5 && (c.inS ?? 0) < (best.inS ?? 0))) best = c;
  return best.id;
}

const plans = new Map<string, Promise<CoachPlan | null>>();
const prefsKey = (ctx: CoachPlanContext) => { const p = ctx.prefs || {}; return [ctx.cls, p.wheelchair ? 'w' : '', p.stepFree ? 's' : '', p.fewerStairs ? 'f' : '', p.noEscalators ? 'e' : ''].join(''); };
/** The coach for this ride (whichever end the view shows), chosen once per ride, class and access settings. A ride
 *  that is one of several trains in a row (changes from train to train, `t.chain`) is chosen with the others. */
export function planCoach(t: Station3DTrain, ctx: CoachPlanContext): Promise<CoachPlan | null> {
  const id = [t.id, prefsKey(ctx)].join('|');
  if (!plans.has(id)) {
    const chain = t.chain && t.chain.length > 1 ? t.chain : null;
    // a ride of a chain not planned yet (a formation failed or not published) is planned on its own, kept only a moment (RETRY_MS): the chain is tried again at the next opening
    let keep = true;
    const job = (chain ? planChain(chain, ctx).then((m) => m?.get(t.id) || (keep = !!m, plan(t, ctx))) : plan(t, ctx)).catch((e) => { console.warn(e); return null; });
    plans.set(id, job);
    const drop = () => { if (plans.get(id) === job) plans.delete(id); };
    job.then((r) => { if (!keep) setTimeout(drop, RETRY_MS); else if (!r) drop(); });
  }
  return plans.get(id)!;
}

/** What a ride offers to choose from: its coaches at both ends, the ones that suit you, and how each is laid out. */
interface Stage { t: Station3DTrain; atB: TrainCoach[]; atA: TrainCoach[] | null; picks: number[]; idxA(c: TrainCoach): number }
/** 'retry': the formation failed or is not published yet (asked again later). */
async function stageOf(t: Station3DTrain, ctx: CoachPlanContext): Promise<Stage | { missing: CoachPlan['missing'] } | 'retry' | null> {
  const boardT: Station3DTrain = { ...t, role: 'board', uic: t.board.uic, ref: t.board.ref, sectors: t.board.sectors, toUic: t.alight.uic, toName: t.alight.name };
  const f = await formationFor(boardT, ctx.engine);
  const at = coachesAt(f, boardT), atB = at.coaches;
  if (!atB) return at.missing === 'failed' || at.missing === 'pending' ? 'retry' : null;
  const atA = t.through ? coachesAt(f, { ...t, role: 'alight', uic: t.alight.uic, ref: t.alight.ref, sectors: t.alight.sectors }).coaches : null;
  const fit = coachesFor(atB, ctx.cls, !!(ctx.prefs && ctx.prefs.wheelchair));
  if (fit.missing) return { missing: fit.missing };
  // the coach must be there at the other end too (a coach that is not would be one left on the way)
  const idxA = (c: TrainCoach) => (atA ? atA.findIndex((x) => x.id === c.id) : -1);
  const picks = atA ? fit.picks.filter((i) => idxA(atB[i]) >= 0) : fit.picks;
  if (!picks.length) return { missing: 'unmatched' };
  return { t, atB, atA, picks, idxA };
}

const chains = new Map<string, Promise<Map<string, CoachPlan> | null>>();
/** How long a chain not planned yet (and the rides planned on their own meanwhile) is kept before it is tried again. */
const RETRY_MS = 3e3;
/** Several trains in a row, changing from one to the next: the coaches chosen together, for the shortest walk over
 *  all of it (to the first train, from coach to coach at each change, from the last train), not one ride at a time.
 *  A change whose walk cannot be weighed (no model, or no way) counts as nothing; a ride that cannot take part (no
 *  formation, another class missing, …) leaves the others to be chosen on their own. */
function planChain(chain: Station3DTrain[], ctx: CoachPlanContext): Promise<Map<string, CoachPlan> | null> {
  const id = chain.map((t) => t.id).join('>') + '|' + prefsKey(ctx);
  if (!chains.has(id)) {
    const job = chainPlan(chain, ctx).catch((e) => { console.warn(e); return null; });
    chains.set(id, job);
    // not planned (a formation failed or not published yet): planned again at the next opening, as loadTrain does
    // (kept a moment: the same opening asks for it more than once)
    job.then((m) => { if (!m) setTimeout(() => { if (chains.get(id) === job) chains.delete(id); }, RETRY_MS); });
  }
  return chains.get(id)!;
}
/** Null: a formation failed or not published yet (and no ride that can never take part): to be tried again. */
async function chainPlan(chain: Station3DTrain[], ctx: CoachPlanContext): Promise<Map<string, CoachPlan> | null> {
  const out = new Map<string, CoachPlan>();
  const stages = await Promise.all(chain.map((t) => stageOf({ ...t, role: "board" }, ctx)));
  // a ride that can never take part: each on its own (kept); else a formation failed or not published yet: tried again
  if (stages.some((s) => s !== 'retry' && (!s || 'missing' in s || !s.atA))) return out;
  if (stages.includes('retry')) return null;
  const S = stages as (Stage & { atA: TrainCoach[] })[], n = S.length;
  const SR = ctx.router();
  if (!SR) return out;
  const prefs = Object.assign({}, ctx.prefs || {});
  // the walk to the first train and from the last one
  const first = await side(ctx, S[0].t.board.key, S[0].t.board.uic, S[0].t.board.ref, S[0].atB, 'in', S[0].t.board.walk);
  const last = await side(ctx, S[n - 1].t.alight.key, S[n - 1].t.alight.uic, S[n - 1].t.alight.ref, S[n - 1].atA, 'out', S[n - 1].t.alight.walk);
  // each change: from every door of a coach of the train before to every door of one of the next
  const changes = await Promise.all(S.slice(0, -1).map(async (a, k) => {
    const b = S[k + 1], key = a.t.alight.key;
    if (!key || key !== b.t.board.key) return null;
    const model = await ctx.loadModel(key);
    const LA = model && layoutTrain(model, a.t.alight.ref, { coaches: a.atA, sectors: [] });
    const LB = model && layoutTrain(model, b.t.board.ref, { coaches: b.atB, sectors: [] });
    if (!model || !LA || !LB || LA.guessed || LB.guessed) return null;
    const memo = new Map<string, { from: Door; to: Door; seconds: number; rank: number } | null>();
    return {
      LA, LB,
      walk(ia: number, ib: number) {
        const mk = ia + '>' + ib;
        if (memo.has(mk)) return memo.get(mk)!;
        let best: { from: Door; to: Door; seconds: number; rank: number } | null = null;
        for (const da of doorsOf(LA, ia)) for (const db of doorsOf(LB, ib)) {
          const r = SR.route(model, { stop: { uic: a.t.alight.uic, ref: a.t.alight.ref, at: da.xy, sector: da.sector } },
            { stop: { uic: b.t.board.uic, ref: b.t.board.ref, at: db.xy, sector: db.sector } }, prefs);
          if (r && !r.incomplete && (!best || rank(r) < best.rank)) best = { from: da, to: db, seconds: r.seconds, rank: rank(r) };
        }
        memo.set(mk, best);
        return best;
      },
    };
  }));
  if (!first && !last && changes.every((c) => !c)) return out;   // nothing weighed: each on its own
  // shortest total, stage by stage (dynamic programming over the coaches of each train)
  type Cell = { cost: number; prev: number };
  const table: Cell[][] = [];
  table[0] = S[0].picks.map((i) => {
    const b = first ? first.best(i) : null;
    return { cost: first ? (b ? b.rank : Infinity) : 0, prev: -1 };
  });
  for (let k = 1; k < n; k++) {
    const ch = changes[k - 1];
    table[k] = S[k].picks.map((ib) => {
      let cell: Cell = { cost: Infinity, prev: -1 };
      S[k - 1].picks.forEach((i, j) => {
        const before = table[k - 1][j].cost;
        if (!Number.isFinite(before)) return;
        const w = ch ? ch.walk(S[k - 1].idxA(S[k - 1].atB[i]), ib) : null;
        const c = before + (ch ? (w ? w.rank : Infinity) : 0);
        if (c < cell.cost) cell = { cost: c, prev: j };
      });
      return cell;
    });
  }
  let end = -1, total = Infinity;
  S[n - 1].picks.forEach((i, j) => {
    const a = last ? last.best(S[n - 1].idxA(S[n - 1].atB[i])) : null;
    const c = table[n - 1][j].cost + (last ? (a ? a.rank : Infinity) : 0);
    if (c < total) { total = c; end = j; }
  });
  if (end < 0 || !Number.isFinite(total)) return out;
  // back from the end: the coach of each train
  const pick: number[] = [];
  for (let k = n - 1, j = end; k >= 0; k--) { pick[k] = j; j = table[k][j].prev; }
  for (let k = 0; k < n; k++) {
    const st = S[k], i = st.picks[pick[k]], ia = st.idxA(st.atB[i]);
    const inW = k === 0 ? (first ? first.best(i) : null) : null;
    const chIn = k > 0 && changes[k - 1] ? changes[k - 1]!.walk(S[k - 1].idxA(S[k - 1].atB[S[k - 1].picks[pick[k - 1]]]), i) : null;
    const chOut = k < n - 1 && changes[k] ? changes[k]!.walk(ia, S[k + 1].picks[pick[k + 1]]) : null;
    const outW = k === n - 1 ? (last ? last.best(ia) : null) : null;
    const LB = k === 0 ? (first ? first.layout : await layoutAt(ctx, st.t.board.key, st.t.board.ref, st.atB)) : changes[k - 1] ? changes[k - 1]!.LB : await layoutAt(ctx, st.t.board.key, st.t.board.ref, st.atB);
    const LA = k === n - 1 ? (last ? last.layout : await layoutAt(ctx, st.t.alight.key, st.t.alight.ref, st.atA)) : changes[k] ? changes[k]!.LA : await layoutAt(ctx, st.t.alight.key, st.t.alight.ref, st.atA);
    const boardDoor = inW ? inW.door : chIn ? chIn.to : LB ? doorsOf(LB, i)[0] || null : null;
    const alightDoor = outW ? outW.door : chOut ? chOut.from : LA ? doorsOf(LA, ia)[0] || null : null;
    const weighed: ('in' | 'out')[] = [...((k === 0 ? first : changes[k - 1]) ? ['in' as const] : []), ...((k === n - 1 ? last : changes[k]) ? ['out' as const] : [])];
    out.set(st.t.id, {
      coachId: st.atB[i].id, missing: null, weighed,
      board: { idx: i, door: boardDoor, seconds: inW ? inW.seconds : chIn ? chIn.seconds : null },
      alight: { idx: ia, door: alightDoor, seconds: outW ? outW.seconds : chOut ? chOut.seconds : null },
    });
  }
  return out;
}

async function plan(t: Station3DTrain, ctx: CoachPlanContext): Promise<CoachPlan | null> {
  if (t.mode !== 'train') return null;
  // the end you board is the one the coach is chosen at; across trips (staying seated on another train number) only
  // the end shown can be weighed, so only a boarding view chooses then
  if (!t.through && t.role === 'alight') return null;
  const stage = await stageOf(t, ctx);
  if (!stage || stage === 'retry') return null;
  if ('missing' in stage) return { coachId: null, board: null, alight: null, missing: stage.missing, weighed: [] };
  const { atB, atA, picks, idxA } = stage;

  const sideB = await side(ctx, t.board.key, t.board.uic, t.board.ref, atB, 'in', await anchorIn(t, ctx));
  const sideA = t.through && atA ? await side(ctx, t.alight.key, t.alight.uic, t.alight.ref, atA, 'out', t.alight.walk) : null;
  const cands = picks.map((i) => {
    const c = atB[i], ia = idxA(c);
    const b = sideB ? sideB.best(i) : null, a = sideA && ia >= 0 ? sideA.best(ia) : null;
    return { id: c.id, i, ia, b, a, inS: sideB ? (b ? b.rank : Infinity) : null, outS: sideA ? (a ? a.rank : Infinity) : null };
  });
  const chosen = pickCoach(cands);
  const weighed: ('in' | 'out')[] = [...(sideB ? ['in' as const] : []), ...(sideA ? ['out' as const] : [])];
  if (!chosen) return { coachId: null, board: null, alight: null, missing: 'unreachable', weighed };
  const c = cands.find((x) => x.id === chosen)!;
  // the door you take: the walk's best door; without a walk weighed, the middle door of the coach as drawn
  const doorOr = (L: TrainLayout | null, idx: number, got: { door: Door } | null) => (got ? got.door : L ? doorsOf(L, idx)[0] || null : null);
  return {
    coachId: chosen,
    board: { idx: c.i, door: doorOr(sideB ? sideB.layout : await layoutAt(ctx, t.board.key, t.board.ref, atB), c.i, c.b), seconds: c.b ? c.b.seconds : null },
    alight: atA && c.ia >= 0 ? { idx: c.ia, door: doorOr(sideA ? sideA.layout : await layoutAt(ctx, t.alight.key, t.alight.ref, atA), c.ia, c.a), seconds: c.a ? c.a.seconds : null } : null,
    missing: null, weighed,
  };
}

/** Where the walk to the train starts: the door of the coach you arrive in (a change from another train), else the
 *  walk's own start. */
async function anchorIn(t: Station3DTrain, ctx: CoachPlanContext): Promise<StationRouteEndpoint | null> {
  const via = t.board.via;
  if (via && via.alight.key === t.board.key) {
    // with the chain it is in, as its own view asks for it (the same plan, kept or not kept the same way)
    const chain = via.chain || (t.chain && t.chain.some((c) => c.id === via.id) ? t.chain : null);
    const vp = await planCoach({ ...via, role: 'alight', chain }, ctx);
    const d = vp && vp.alight && vp.alight.door;
    if (d) return { stop: { uic: via.alight.uic, ref: via.alight.ref, at: d.xy, sector: d.sector } };
  }
  return t.board.walk;
}

async function layoutAt(ctx: CoachPlanContext, key: string | null, ref: string, coaches: TrainCoach[]): Promise<TrainLayout | null> {
  const model = key ? await ctx.loadModel(key) : null;
  const layout = model ? layoutTrain(model, ref, { coaches, sectors: [] }) : null;
  return layout && !layout.guessed ? layout : null;   // no door is planned where the train's place is a guess
}

/** One end of the ride in a station model: the walk to (in) or from (out) each door of the coaches asked about. */
async function side(ctx: CoachPlanContext, key: string | null, uic: string, ref: string, coaches: TrainCoach[], dir: 'in' | 'out', anchor: StationRouteEndpoint | null) {
  if (!key || !anchor) return null;
  const model = await ctx.loadModel(key);
  const SR = ctx.router();
  if (!model || !SR) return null;
  const layout = layoutTrain(model, ref, { coaches, sectors: [] });
  if (!layout || layout.guessed) return null;
  const prefs = Object.assign({}, ctx.prefs || {});
  const memo = new Map<number, { door: Door; seconds: number; rank: number } | null>();
  return {
    layout,
    /** The best door of coach idx; `rank`: its seconds, plus RELAXED_S where the walk had to break your access settings. */
    best(idx: number) {
      if (memo.has(idx)) return memo.get(idx)!;
      let best: { door: Door; seconds: number; rank: number } | null = null;
      for (const door of doorsOf(layout, idx)) {
        const at: StationRouteEndpoint = { stop: { uic, ref, at: door.xy, sector: door.sector } };
        const r = dir === 'in' ? SR.route(model, anchor, at, prefs) : SR.route(model, at, anchor, prefs);
        // a way that ends short (closed), or one that could not even find the sector, says nothing about this door
        const reached = r && !r.incomplete && (dir === 'in' ? r.toAt || (r.toSectors && r.toSectors.length) : r.fromAt || (r.fromSectors && r.fromSectors.length));
        if (r && reached && (!best || rank(r) < best.rank)) best = { door, seconds: r.seconds, rank: rank(r) };
      }
      memo.set(idx, best);
      return best;
    },
  };
}

/** How a walk to a door ranks: one that keeps your access settings (step-free, no escalators, …) before any that
 *  had to break them (route.relaxed), then the shortest. The seconds shown stay the walk's own. */
const RELAXED_S = 1e5;
const rank = (r: { seconds: number; relaxed?: unknown[] | null }) => r.seconds + (r.relaxed && r.relaxed.length ? RELAXED_S : 0);
/** The walk ends at the door itself (the router could aim at the point in front of it), not merely in its sector. */
const atDoor = (r: { toAt?: boolean; points: XYL[] }, door: Door) => {
  const e = r.points[r.points.length - 1];
  return !!r.toAt && Math.hypot(e[0] - door.xy[0], e[1] - door.xy[1]) < 9;
};

/** No coach of your class can be chosen: the door of the train nearest to where the walk comes from, so the way
 *  still leads into the train.
 *  - the formation is known (`coaches`), but no coach suits ('class', 'wheelchair', 'unreachable'): the nearest door of
 *    an open coach with seats, laid out as the formation has them (never a locomotive or a closed coach); a train that
 *    splits where the data does not say which part goes on ('portion', 'unmatched'): none (it could be the wrong part);
 *  - not known: the train laid over the sectors the timetable gives it (`sectors`); without them, four coaches round
 *    where the way reaches the platform (`around`).
 *  Null where the model has no sectors at that platform (where the train stands would be a guess), or no door can be
 *  walked to. */
export async function planNearestDoor(t: Station3DTrain, ctx: CoachPlanContext, sectors: string[], around: XY | null,
  coaches: TrainCoach[] | null = null, missing: CoachPlan['missing'] = null): Promise<CoachPlan | null> {
  if (t.mode !== 'train' || t.role !== 'board') return null;
  if (coaches && (missing === 'portion' || missing === 'unmatched')) return null;
  const key = t.board.key, model = key ? await ctx.loadModel(key) : null, SR = ctx.router();
  if (!model || !SR) return null;
  const anchor = await anchorIn(t, ctx);
  if (!anchor) return null;
  const known = sectors.length > 0;
  const pk = SR.platformKey;
  const all = [...new Set((model.sectors || []).filter((x) => pk(x.ref) === pk(t.board.ref)).map((x) => x.name))];
  const lay = coaches ? null : known ? { sectors, around: null } : { sectors: all, around, maxLen: 4 * 26.5 };
  const layout = coaches ? layoutTrain(model, t.board.ref, { coaches, sectors: [] }) : layoutTrain(model, t.board.ref, { coaches: null, ...lay! });
  if (!layout || layout.guessed || !layout.cars.length) return null;
  // an open coach with seats, in the part of the train that goes where you get off (as coachesFor has it)
  const reach = coaches && coaches.some((c) => c.reaches === true);
  const boardable = (car: TrainLayout['cars'][number]) => !coaches || (!!car.coach && !car.coach.closed && (car.coach.kind === 'coach' || car.coach.kind === 'sleeper')
    && car.coach.reaches !== false && (!reach || car.coach.reaches === true));
  const prefs = Object.assign({}, ctx.prefs || {});
  let best: { idx: number; door: Door; seconds: number; rank: number } | null = null;
  for (const car of layout.cars) {
    if (!boardable(car)) continue;
    for (const door of doorsOf(layout, car.idx)) {
      const r = SR.route(model, anchor, { stop: { uic: t.board.uic, ref: t.board.ref, at: door.xy, sector: door.sector } }, prefs);
      if (!r || r.incomplete || !atDoor(r, door)) continue;
      if (!best || rank(r) < best.rank) best = { idx: car.idx, door, seconds: r.seconds, rank: rank(r) };
    }
  }
  if (!best) return null;
  const board = { idx: best.idx, door: best.door, seconds: best.seconds };
  return { coachId: coaches ? coaches[best.idx].id : null, board, alight: null, missing: null, weighed: ['in'], nearest: coaches ? 'formation' : known ? 'sectors' : 'arrival', lay: lay || undefined };
}
