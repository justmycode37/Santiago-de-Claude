// Whole-ride coach selection by shortest combined walking time to boarding and from alighting doors.
import { coachesAt, coachesFor, formationFor, type RideEnd, type Station3DTrain, type TrainCoach, type TrainEngine, type TrainPickMissing } from './train-formation.ts';
import { FILLER, layoutTrain, type TrainLayout } from './train-layout.ts';
import type { StationRoute, StationRouteEndpoint, StationRoutePrefs } from './station-route.ts';

export const DOOR_IN_M = 2.9, NOSE_DOOR_M = 4.4;
const DOOR_SIDE_M = 2.6, RELAXED_S = 1e5, RETRY_MS = 3e3;
interface Door { s: number; xy: XY; inside: XY; sector: string | null }
export interface CoachEnd { idx: number; door: Door | null; seconds: number | null }
export interface CoachPlan {
  coachId: string | null; board: CoachEnd | null; alight: CoachEnd | null; missing: TrainPickMissing | 'unreachable' | 'unmatched' | null;
  weighed: ('in' | 'out')[]; nearest?: 'formation' | 'sectors' | 'arrival'; lay?: { sectors: string[]; around: XY | null; maxLen?: number };
}
export interface CoachPlanContext {
  engine: TrainEngine; loadModel(key: string): Promise<StationModel | null>;
  router(): typeof StationRoute | null; cls: 1 | 2; prefs: StationRoutePrefs | null;
}

const rank = (r: { seconds: number; relaxed?: unknown[] | null }) => r.seconds + (r.relaxed?.length ? RELAXED_S : 0);
const stopAt = (end: Pick<RideEnd, 'uic' | 'ref'>, d: Door): StationRouteEndpoint => ({ stop: { uic: end.uic, ref: end.ref, at: d.xy, sector: d.sector } });
const prefsKey = (ctx: CoachPlanContext) => {
  const p = ctx.prefs;
  return `${ctx.cls}${p?.wheelchair ? 'w' : ''}${p?.stepFree ? 's' : ''}${p?.fewerStairs ? 'f' : ''}${p?.noEscalators ? 'e' : ''}`;
};
const cached = <K, V>(m: Map<K, V>, k: K, f: () => V): V => (m.has(k) ? m.get(k)! : (m.set(k, f()), m.get(k)!));
const weighedOf = (i: unknown, o: unknown): ('in' | 'out')[] => [...(i ? ['in' as const] : []), ...(o ? ['out' as const] : [])];
const bestWalk = <T>(items: T[], run: (x: T) => { seconds: number; relaxed?: unknown[] | null } | null) =>
  items.reduce<{ item: T; seconds: number; rank: number } | null>((b, item) => {
    const r = run(item);
    return r && (!b || rank(r) < b.rank) ? { item, seconds: r.seconds, rank: rank(r) } : b;
  }, null);

export function doorsOf(layout: TrainLayout, idx: number): Door[] {
  const car = layout.cars.find((c) => c.idx === idx);
  if (!car || (!car.coach && car.idx < FILLER) || (car.coach && /^(loco|luggage|other)$/.test(car.coach.kind))) return [];
  const ia = car.noseA ? NOSE_DOOR_M : DOOR_IN_M, ib = car.noseB ? NOSE_DOOR_M : DOOR_IN_M;
  return (car.s1 - car.s0 > ia + ib + 2 ? [car.s0 + ia, car.s1 - ib] : [(car.s0 + car.s1) / 2]).map((s) => {
    const p = layout.at(s), sec = layout.sectors.find((x) => s >= Math.min(x.s0, x.s1) && s <= Math.max(x.s0, x.s1));
    return { s, xy: [p[0] + layout.side[0] * DOOR_SIDE_M, p[1] + layout.side[1] * DOOR_SIDE_M] as XY, inside: p, sector: sec?.name ?? null };
  });
}
export function pickCoach(cands: { id: string; inS: number | null; outS: number | null }[]): string | null {
  const wIn = cands.some((c) => c.inS != null), wOut = cands.some((c) => c.outS != null);
  const ok = cands.filter((c) => (!wIn || Number.isFinite(c.inS)) && (!wOut || Number.isFinite(c.outS)));
  const tot = (c: { inS: number | null; outS: number | null }) => (wIn ? c.inS! : 0) + (wOut ? c.outS! : 0);
  return ok.length ? ok.reduce((b, c) => (tot(c) < tot(b) - 0.5 || (Math.abs(tot(c) - tot(b)) <= 0.5 && (c.inS ?? 0) < (b.inS ?? 0)) ? c : b)).id : null;
}
const plans = new Map<string, Promise<CoachPlan | null>>(), chains = new Map<string, Promise<Map<string, CoachPlan> | null>>();
function memoTask<T>(map: Map<string, Promise<T | null>>, id: string, run: () => Promise<T | null>, dropMs: (v: T | null) => number) {
  let job = map.get(id);
  if (job) return job;
  map.set(id, job = run().catch((e) => (console.warn(e), null)));
  job.then((v) => {
    const ms = dropMs(v), del = () => { if (map.get(id) === job) map.delete(id); };
    if (ms >= 0) ms ? setTimeout(del, ms) : del();
  });
  return job;
}
export function planCoach(t: Station3DTrain, ctx: CoachPlanContext): Promise<CoachPlan | null> {
  const pk = prefsKey(ctx), ch = t.chain && t.chain.length > 1 ? t.chain : null;
  let keep = true;
  const run = () => (ch
    ? memoTask(chains, `${ch.map((x) => x.id).join('>')}|${pk}`, () => chainPlan(ch, ctx), (m) => (m ? -1 : RETRY_MS))
      .then((m) => m?.get(t.id) || (keep = !!m, plan(t, ctx)))
    : plan(t, ctx));
  return memoTask(plans, `${t.id}|${pk}`, run, (r) => (!keep ? RETRY_MS : r ? -1 : 0));
}
interface Stage { t: Station3DTrain; atB: TrainCoach[]; atA: TrainCoach[] | null; picks: { i: number; ia: number; id: string }[] }
async function stageOf(t: Station3DTrain, ctx: CoachPlanContext): Promise<Stage | { missing: CoachPlan['missing'] } | 'retry' | null> {
  const bT: Station3DTrain = { ...t, role: 'board', uic: t.board.uic, ref: t.board.ref, sectors: t.board.sectors, toUic: t.alight.uic, toName: t.alight.name };
  const f = await formationFor(bT, ctx.engine), at = coachesAt(f, bT), atB = at.coaches;
  if (!atB) return at.missing === 'failed' || at.missing === 'pending' ? 'retry' : null;
  const atA = t.through ? coachesAt(f, { ...t, role: 'alight', uic: t.alight.uic, ref: t.alight.ref, sectors: t.alight.sectors }).coaches : null;
  const fit = coachesFor(atB, ctx.cls, !!ctx.prefs?.wheelchair);
  if (fit.missing) return { missing: fit.missing };
  const picks = fit.picks.map((i) => ({ i, id: atB[i].id, ia: atA ? atA.findIndex((x) => x.id === atB[i].id) : -1 })).filter((p) => !atA || p.ia >= 0);
  return picks.length ? { t, atB, atA, picks } : { missing: 'unmatched' };
}
async function loadLayout(ctx: CoachPlanContext, end: RideEnd, coaches: TrainCoach[]) {
  const model = end.key ? await ctx.loadModel(end.key) : null, layout = model ? layoutTrain(model, end.ref, { coaches, sectors: [] }) : null;
  return model && layout && !layout.guessed ? { model, layout } : null;
}
async function makeEnd(
  ctx: CoachPlanContext, end: RideEnd, coaches: TrainCoach[], layout: TrainLayout | null | undefined,
  idx: number, door?: Door | null, seconds?: number | null,
): Promise<CoachEnd> {
  const L = layout || (await loadLayout(ctx, end, coaches))?.layout || null;
  return { idx, door: door ?? (L ? doorsOf(L, idx)[0] || null : null), seconds: seconds ?? null };
}
async function anchorIn(t: Station3DTrain, ctx: CoachPlanContext): Promise<StationRouteEndpoint | null> {
  const via = t.board.via;
  const ch = via?.chain || (via && t.chain?.some((c) => c.id === via.id) ? t.chain : null);
  const d = via && via.alight.key === t.board.key ? (await planCoach({ ...via, role: 'alight', chain: ch }, ctx))?.alight?.door : null;
  return d ? stopAt(via!.alight, d) : t.board.walk;
}
async function side(ctx: CoachPlanContext, end: RideEnd, coaches: TrainCoach[], dir: 'in' | 'out', anchor = end.walk) {
  const SR = ctx.router(), got = anchor ? await loadLayout(ctx, end, coaches) : null;
  if (!SR || !got || !anchor) return null;
  const { model, layout } = got, prefs = { ...(ctx.prefs || {}) }, memo = new Map<number, ReturnType<typeof bestWalk<Door>>>();
  return { layout, best: (idx: number) => cached(memo, idx, () => bestWalk(doorsOf(layout, idx), (door) => {
    const at = stopAt(end, door), r = dir === 'in' ? SR.route(model, anchor, at, prefs) : SR.route(model, at, anchor, prefs);
    return r && !r.incomplete && (dir === 'in' ? r.toAt || r.toSectors?.length : r.fromAt || r.fromSectors?.length) ? r : null;
  })) };
}
async function chainPlan(chain: Station3DTrain[], ctx: CoachPlanContext): Promise<Map<string, CoachPlan> | null> {
  const out = new Map<string, CoachPlan>(), stages = await Promise.all(chain.map((t) => stageOf({ ...t, role: 'board' }, ctx)));
  if (stages.some((s) => s !== 'retry' && (!s || 'missing' in s || !s.atA))) return out;
  if (stages.includes('retry')) return null;
  const S = stages as (Stage & { atA: TrainCoach[] })[], n = S.length, SR = ctx.router(), prefs = { ...(ctx.prefs || {}) };
  if (!SR) return out;
  const [first, last] = await Promise.all([side(ctx, S[0].t.board, S[0].atB, 'in'), side(ctx, S[n - 1].t.alight, S[n - 1].atA, 'out')]);
  const changes = await Promise.all(S.slice(0, -1).map(async (a, k) => {
    const b = S[k + 1], model = a.t.alight.key && a.t.alight.key === b.t.board.key ? await ctx.loadModel(a.t.alight.key) : null;
    const LA = model && layoutTrain(model, a.t.alight.ref, { coaches: a.atA, sectors: [] }), LB = model && layoutTrain(model, b.t.board.ref, { coaches: b.atB, sectors: [] });
    if (!model || !LA || !LB || LA.guessed || LB.guessed) return null;
    const memo = new Map<string, ReturnType<typeof bestWalk<{ from: Door; to: Door }>>>();
    return { LA, LB, walk: (ia: number, ib: number) => cached(memo, `${ia}>${ib}`, () => bestWalk(
      doorsOf(LA, ia).flatMap((from) => doorsOf(LB, ib).map((to) => ({ from, to }))),
      ({ from, to }) => ((r) => (r && !r.incomplete ? r : null))(SR.route(model, stopAt(a.t.alight, from), stopAt(b.t.board, to), prefs)))) };
  }));
  if (!first && !last && changes.every((c) => !c)) return out;
  // DP over coach choices across the chain.
  const INF = { cost: Infinity, path: [] as Stage['picks'] };
  let dp = S[0].picks.map((p) => ({ cost: first ? (first.best(p.i)?.rank ?? Infinity) : 0, path: [p] }));
  for (let k = 1; k < n; k++) {
    const ch = changes[k - 1];
    dp = S[k].picks.map((pb) => dp.reduce((b, prev) => {
      const c = Number.isFinite(prev.cost) ? prev.cost + (ch ? (ch.walk(prev.path[k - 1].ia, pb.i)?.rank ?? Infinity) : 0) : Infinity;
      return c < b.cost ? { cost: c, path: [...prev.path, pb] } : b;
    }, INF));
  }
  const win = dp.map((x) => ({ cost: x.cost + (last ? (last.best(x.path[n - 1].ia)?.rank ?? Infinity) : 0), path: x.path })).reduce((b, x) => (x.cost < b.cost ? x : b), INF);
  if (!Number.isFinite(win.cost)) return out;
  for (let k = 0; k < n; k++) {
    const st = S[k], p = win.path[k], inW = k ? null : first?.best(p.i), outW = k < n - 1 ? null : last?.best(p.ia);
    const chIn = k ? changes[k - 1]?.walk(win.path[k - 1].ia, p.i) : null, chOut = k < n - 1 ? changes[k]?.walk(p.ia, win.path[k + 1].i) : null;
    out.set(st.t.id, {
      coachId: p.id, missing: null, weighed: weighedOf(k ? changes[k - 1] : first, k < n - 1 ? changes[k] : last),
      board: await makeEnd(ctx, st.t.board, st.atB, k ? changes[k - 1]?.LB : first?.layout, p.i, inW?.item ?? chIn?.item.to, inW?.seconds ?? chIn?.seconds),
      alight: await makeEnd(ctx, st.t.alight, st.atA, k < n - 1 ? changes[k]?.LA : last?.layout, p.ia, outW?.item ?? chOut?.item.from, outW?.seconds ?? chOut?.seconds),
    });
  }
  return out;
}
async function plan(t: Station3DTrain, ctx: CoachPlanContext): Promise<CoachPlan | null> {
  const stage = t.mode === 'train' && (t.through || t.role !== 'alight') ? await stageOf(t, ctx) : null;
  if (!stage || stage === 'retry') return null;
  if ('missing' in stage) return { coachId: null, board: null, alight: null, missing: stage.missing, weighed: [] };
  const { atB, atA, picks } = stage;
  const [sideB, sideA] = await Promise.all([
    side(ctx, t.board, atB, 'in', await anchorIn(t, ctx)),
    t.through && atA ? side(ctx, t.alight, atA, 'out') : null,
  ]);
  const cands = picks.map((p) => {
    const b = sideB?.best(p.i) ?? null, a = sideA && p.ia >= 0 ? sideA.best(p.ia) : null;
    return { ...p, b, a, inS: sideB ? (b?.rank ?? Infinity) : null, outS: sideA ? (a?.rank ?? Infinity) : null };
  });
  const c = cands.find((x) => x.id === pickCoach(cands)), weighed = weighedOf(sideB, sideA);
  return c ? {
    coachId: c.id, missing: null, weighed,
    board: await makeEnd(ctx, t.board, atB, sideB?.layout, c.i, c.b?.item, c.b?.seconds),
    alight: atA && c.ia >= 0 ? await makeEnd(ctx, t.alight, atA, sideA?.layout, c.ia, c.a?.item, c.a?.seconds) : null,
  } : { coachId: null, board: null, alight: null, missing: 'unreachable', weighed };
}
export async function planNearestDoor(
  t: Station3DTrain, ctx: CoachPlanContext, sectors: string[], around: XY | null,
  coaches: TrainCoach[] | null = null, missing: CoachPlan['missing'] = null,
): Promise<CoachPlan | null> {
  if (t.mode !== 'train' || t.role !== 'board' || (coaches && (missing === 'portion' || missing === 'unmatched'))) return null;
  const model = t.board.key ? await ctx.loadModel(t.board.key) : null, SR = ctx.router(), anchor = model && SR ? await anchorIn(t, ctx) : null;
  if (!model || !SR || !anchor) return null;
  const known = sectors.length > 0;
  const all = [...new Set((model.sectors || []).filter((x) => SR.platformKey(x.ref) === SR.platformKey(t.board.ref)).map((x) => x.name))];
  const lay = coaches ? null : known ? { sectors, around: null } : { sectors: all, around, maxLen: 4 * 26.5 };
  const layout = layoutTrain(model, t.board.ref, coaches ? { coaches, sectors: [] } : { coaches: null, ...lay! });
  if (!layout || layout.guessed || !layout.cars.length) return null;
  const reach = coaches?.some((c) => c.reaches === true), prefs = { ...(ctx.prefs || {}) };
  const okCar = (c: TrainLayout['cars'][number]) => !coaches || (
    !!c.coach && !c.coach.closed && /^(coach|sleeper)$/.test(c.coach.kind) && c.coach.reaches !== false && (!reach || c.coach.reaches === true));
  const best = bestWalk(layout.cars.filter(okCar).flatMap((c) => doorsOf(layout, c.idx).map((door) => ({ idx: c.idx, door }))), ({ door }) => {
    const r = SR.route(model, anchor, stopAt(t.board, door), prefs), e = r?.points[r.points.length - 1];
    return r && !r.incomplete && r.toAt && e && Math.hypot(e[0] - door.xy[0], e[1] - door.xy[1]) < 9 ? r : null;
  });
  return best ? {
    coachId: coaches ? coaches[best.item.idx].id : null,
    board: { idx: best.item.idx, door: best.item.door, seconds: best.seconds }, alight: null, missing: null,
    weighed: ['in'], nearest: coaches ? 'formation' : known ? 'sectors' : 'arrival', lay: lay || undefined,
  } : null;
}
