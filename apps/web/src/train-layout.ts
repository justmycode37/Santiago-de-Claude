// Train, tram and bus placement along station platforms and stops (model metres), plus whole-ride coach selection.
import { StationRoute, type StationRouteEndpoint, type StationRoutePrefs } from './station-route.ts';
import {
  coachesAt,
  formationFor,
  type RideEnd,
  type Station3DTrain,
  type TrainCoach,
  type TrainEngine,
  type TrainPickMissing,
} from './train-formation.ts';
import { rulesNow } from './rules.ts';
import { shared } from './station-wire.ts';
const RETRY_MS = 3e3;
export interface TrainSector {
  name: string;
  s0: number;
  s1: number;
  a: XY;
  b: XY;
  mid: XY;
}
export interface TrainCar {
  coach: TrainCoach | null;
  idx: number;
  s0: number;
  s1: number;
  a: XY;
  b: XY;
  noseA: boolean;
  noseB: boolean;
  doors?: Door[];
}
export interface TrainLayout {
  kind: 'train' | 'tram' | 'bus';
  ref: string;
  level: number;
  sectors: TrainSector[];
  cars: TrainCar[];
  side: XY;
  guessed: boolean;
  approx: boolean;
  narrow: boolean;
}
export interface StopPose {
  uic: string;
  ref: string;
  ll: LngLat | null;
  heading: number | null;
}
interface Door {
  s: number;
  xy: XY;
  inside: XY;
  sector: string | null;
}
export interface CoachEnd {
  idx: number;
  door: Door | null;
  seconds: number | null;
}
export interface CoachPlan {
  coachId: string | null;
  board: CoachEnd | null;
  alight: CoachEnd | null;
  missing: TrainPickMissing | 'unreachable' | 'unmatched' | null;
  weighed: ('in' | 'out')[];
  nearest?: 'formation' | 'sectors' | 'arrival';
  lay?: { sectors: string[]; around: XY | null; maxLen?: number };
}
export interface CoachPlanContext {
  engine: TrainEngine;
  loadModel(key: string): Promise<StationModel | null>;
  router(): typeof StationRoute | null;
  cls: 1 | 2;
  prefs: StationRoutePrefs | null;
}
const placed = <L extends TrainLayout>(layout: L, coaches?: TrainCoach[] | null): L => ({
  ...layout,
  cars: layout.cars.map((car) => ({ ...car, coach: coaches?.[car.idx] ?? null })),
});
/** Without coaches the train fills `sectors`, or `maxLen` of them nearest to `around`. `approx`: to draw only. */
export function layoutTrain(
  model: StationModel,
  ref: string,
  o: { coaches: TrainCoach[] | null; sectors: string[]; approx?: boolean; around?: XY | null; maxLen?: number },
): TrainLayout | null {
  const { layout } = StationRoute.vehicles(model, 'train', { ref, ...o });
  return layout ? placed(layout, o.coaches) : null;
}
export function layoutAtStop(model: StationModel, kind: 'tram' | 'bus', o: StopPose): TrainLayout | null {
  const { ref, heading } = o,
    at = o.ll && StationRoute.toLocal(model, o.ll);
  const { layout } = StationRoute.vehicles(model, 'vehicle', { kind, uic: String(o.uic), ref, at, heading });
  return layout ? placed(layout) : null;
}
export type UsualTrain = TrainLayout & { role: 'board' | 'alight' };
/** The usual trains at the rail ends of a way, but at the platforms of the trains `shown`. */
export const usualTrains = (
  model: StationModel,
  ends: { role: UsualTrain['role']; mode: string; ref: string; at: XY }[],
  shown: string[],
): UsualTrain[] => (StationRoute.vehicles(model, 'usual', { ends, shown }).layouts ?? []).map((t) => placed(t));
/** Whether both vehicles of a change stand at the same track or stop. */
export function sameBerth(alight: Station3DTrain, board: Station3DTrain): boolean {
  const rules = rulesNow(),
    berth = ({ mode }: Station3DTrain, { key, uic, ref }: RideEnd) => ({ mode, key, uic: String(uic), ref });
  return !!rules && shared(rules, { alight: berth(alight, alight.alight), board: berth(board, board.board) });
}
const stopAt = (end: Pick<RideEnd, 'uic' | 'ref'>, d: Door): StationRouteEndpoint => ({
  stop: { uic: end.uic, ref: end.ref, at: d.xy, sector: d.sector },
});
const prefsKey = ({ cls, prefs: p }: CoachPlanContext) =>
  `${cls}${p?.wheelchair ? 'w' : ''}${p?.stepFree ? 's' : ''}${p?.fewerStairs ? 'f' : ''}${p?.noEscalators ? 'e' : ''}`;
const cached = <K, V>(m: Map<K, V>, k: K, f: () => V): V => (m.has(k) ? m.get(k)! : m.set(k, f()).get(k)!);
const weighedOf = (i: unknown, o: unknown): ('in' | 'out')[] => [
  ...(i ? ['in' as const] : []),
  ...(o ? ['out' as const] : []),
];
function bestWalk<T>(items: T[], run: (x: T) => { seconds: number; relaxed?: unknown[] | null } | null) {
  const routes = items.map(run);
  const win = rulesNow()?.<{ index: number; rank: number } | null>('formation', {
    walk: routes.map((r) => r && { seconds: r.seconds, relaxed: !!r.relaxed?.length }),
  });
  return win ? { item: items[win.index], seconds: routes[win.index]!.seconds, rank: win.rank } : null;
}
export function doorsOf(layout: TrainLayout, idx: number): Door[] {
  return layout.cars.find((c) => c.idx === idx)?.doors ?? [];
}
export function pickCoach(cands: { id: string; inS: number | null; outS: number | null }[]): string | null {
  const cost = (s: number | null) => (s == null || Number.isFinite(s) ? s : -1);
  return (
    rulesNow()?.<string | null>('formation', {
      pick: cands.map(({ id, inS, outS }) => ({ id, inS: cost(inS), outS: cost(outS) })),
    }) ?? null
  );
}
const plans = new Map<string, Promise<CoachPlan | null>>(),
  chains = new Map<string, Promise<Map<string, CoachPlan> | null>>();
function memoTask<T>(
  map: Map<string, Promise<T | null>>,
  id: string,
  run: () => Promise<T | null>,
  dropMs: (v: T | null) => number,
) {
  let job = map.get(id);
  if (job) return job;
  map.set(id, (job = run().catch((e) => (console.warn(e), null))));
  job.then((v) =>
    ((ms, del) => ms >= 0 && (ms ? setTimeout(del, ms) : del()))(dropMs(v), () => {
      if (map.get(id) === job) map.delete(id);
    }),
  );
  return job;
}
export function planCoach(t: Station3DTrain, ctx: CoachPlanContext): Promise<CoachPlan | null> {
  const pkKey = prefsKey(ctx),
    ch = t.chain && t.chain.length > 1 ? t.chain : null;
  let keep = true;
  const run = () =>
    ch
      ? memoTask(
          chains,
          `${ch.map((x) => x.id).join('>')}|${pkKey}`,
          () => chainPlan(ch, ctx),
          (m) => (m ? -1 : RETRY_MS),
        ).then((m) => m?.get(t.id) || ((keep = !!m), plan(t, ctx)))
      : plan(t, ctx);
  return memoTask(plans, `${t.id}|${pkKey}`, run, (r) => (!keep ? RETRY_MS : r ? -1 : 0));
}
type Stage = {
  t: Station3DTrain;
  atB: TrainCoach[];
  atA: TrainCoach[] | null;
  picks: { i: number; ia: number; id: string }[];
};
async function stageOf(
  t: Station3DTrain,
  ctx: CoachPlanContext,
): Promise<Stage | { missing: CoachPlan['missing'] } | 'retry' | null> {
  const bT: Station3DTrain = {
    ...t,
    role: 'board',
    uic: t.board.uic,
    ref: t.board.ref,
    sectors: t.board.sectors,
    toUic: t.alight.uic,
    toName: t.alight.name,
  };
  const f = await formationFor(bT, ctx.engine),
    at = coachesAt(f, bT),
    atB = at.coaches;
  if (!atB) return at.missing === 'failed' ? 'retry' : null;
  const atA = t.through
    ? coachesAt(f, { ...t, role: 'alight', uic: t.alight.uic, ref: t.alight.ref, sectors: t.alight.sectors }).coaches
    : null;
  const fit = rulesNow()?.<{ matches: Stage['picks']; missing: CoachPlan['missing'] }>('formation', {
    picks: { coaches: atB, cls: ctx.cls, wheelchair: !!ctx.prefs?.wheelchair, alight: atA?.map((c) => c.id) },
  });
  if (!fit) return null;
  return fit.missing ? { missing: fit.missing } : { t, atB, atA, picks: fit.matches };
}
const loadLayout = async (ctx: CoachPlanContext, end: RideEnd, coaches: TrainCoach[]) =>
  ((model) =>
    ((layout) => (model && layout && !layout.guessed ? { model, layout } : null))(
      model ? layoutTrain(model, end.ref, { coaches, sectors: [] }) : null,
    ))(end.key ? await ctx.loadModel(end.key) : null);
const makeEnd = async (
  ctx: CoachPlanContext,
  end: RideEnd,
  coaches: TrainCoach[],
  layout: TrainLayout | null | undefined,
  idx: number,
  door?: Door | null,
  seconds?: number | null,
): Promise<CoachEnd> =>
  ((L) => ({ idx, door: door ?? (L ? doorsOf(L, idx)[0] || null : null), seconds: seconds ?? null }))(
    layout || (await loadLayout(ctx, end, coaches))?.layout || null,
  );
async function anchorIn(t: Station3DTrain, ctx: CoachPlanContext): Promise<StationRouteEndpoint | null> {
  const via = t.board.via,
    ch = via?.chain || (via && t.chain?.some((c) => c.id === via.id) ? t.chain : null);
  const d =
    via && via.alight.key === t.board.key
      ? (await planCoach({ ...via, role: 'alight', chain: ch }, ctx))?.alight?.door
      : null;
  return d ? stopAt(via!.alight, d) : t.board.walk;
}
async function side(ctx: CoachPlanContext, end: RideEnd, coaches: TrainCoach[], dir: 'in' | 'out', anchor = end.walk) {
  const SR = ctx.router(),
    got = anchor ? await loadLayout(ctx, end, coaches) : null;
  if (!SR || !got || !anchor) return null;
  const { model, layout } = got,
    prefs = { ...(ctx.prefs || {}) },
    memo = new Map<number, ReturnType<typeof bestWalk<Door>>>();
  return {
    layout,
    best: (idx: number) =>
      cached(memo, idx, () =>
        bestWalk(doorsOf(layout, idx), (door) =>
          ((at) =>
            ((r) =>
              r && !r.incomplete && (dir === 'in' ? r.toAt || r.toSectors?.length : r.fromAt || r.fromSectors?.length)
                ? r
                : null)(dir === 'in' ? SR.route(model, anchor, at, prefs) : SR.route(model, at, anchor, prefs)))(
            stopAt(end, door),
          ),
        ),
      ),
  };
}
async function chainPlan(chain: Station3DTrain[], ctx: CoachPlanContext): Promise<Map<string, CoachPlan> | null> {
  const out = new Map<string, CoachPlan>(),
    stages = await Promise.all(chain.map((t) => stageOf({ ...t, role: 'board' }, ctx)));
  if (stages.some((s) => s !== 'retry' && (!s || 'missing' in s || !s.atA))) return out;
  if (stages.includes('retry')) return null;
  const S = stages as (Stage & { atA: TrainCoach[] })[],
    n = S.length,
    SR = ctx.router(),
    prefs = { ...(ctx.prefs || {}) };
  if (!SR) return out;
  const [first, last] = await Promise.all([
    side(ctx, S[0].t.board, S[0].atB, 'in'),
    side(ctx, S[n - 1].t.alight, S[n - 1].atA, 'out'),
  ]);
  const changes = await Promise.all(
    S.slice(0, -1).map(async (a, k) => {
      const b = S[k + 1],
        model = a.t.alight.key && a.t.alight.key === b.t.board.key ? await ctx.loadModel(a.t.alight.key) : null;
      const LA = model && layoutTrain(model, a.t.alight.ref, { coaches: a.atA, sectors: [] }),
        LB = model && layoutTrain(model, b.t.board.ref, { coaches: b.atB, sectors: [] });
      if (!model || !LA || !LB || LA.guessed || LB.guessed) return null;
      const memo = new Map<string, ReturnType<typeof bestWalk<{ from: Door; to: Door }>>>();
      return {
        LA,
        LB,
        walk: (ia: number, ib: number) =>
          cached(memo, `${ia}>${ib}`, () =>
            bestWalk(
              doorsOf(LA, ia).flatMap((from) => doorsOf(LB, ib).map((to) => ({ from, to }))),
              ({ from, to }) =>
                ((r) => (r && !r.incomplete ? r : null))(
                  SR.route(model, stopAt(a.t.alight, from), stopAt(b.t.board, to), prefs),
                ),
            ),
          ),
      };
    }),
  );
  const indices = rulesNow()?.<number[] | null>('formation', {
    chain: {
      counts: S.map((s) => s.picks.length),
      first: first && S[0].picks.map((p) => first.best(p.i)?.rank),
      last: last && S[n - 1].picks.map((p) => last.best(p.ia)?.rank),
      changes: changes.map(
        (change, k) => change && S[k].picks.map((a) => S[k + 1].picks.map((b) => change.walk(a.ia, b.i)?.rank)),
      ),
    },
  });
  if (!indices) return out;
  const path = indices.map((index, k) => S[k].picks[index]);
  for (let k = 0; k < n; k++) {
    const st = S[k],
      p = path[k],
      inW = k ? null : first?.best(p.i),
      outW = k < n - 1 ? null : last?.best(p.ia);
    const chIn = k ? changes[k - 1]?.walk(path[k - 1].ia, p.i) : null,
      chOut = k < n - 1 ? changes[k]?.walk(p.ia, path[k + 1].i) : null;
    out.set(st.t.id, {
      coachId: p.id,
      missing: null,
      weighed: weighedOf(k ? changes[k - 1] : first, k < n - 1 ? changes[k] : last),
      board: await makeEnd(
        ctx,
        st.t.board,
        st.atB,
        k ? changes[k - 1]?.LB : first?.layout,
        p.i,
        inW?.item ?? chIn?.item.to,
        inW?.seconds ?? chIn?.seconds,
      ),
      alight: await makeEnd(
        ctx,
        st.t.alight,
        st.atA,
        k < n - 1 ? changes[k]?.LA : last?.layout,
        p.ia,
        outW?.item ?? chOut?.item.from,
        outW?.seconds ?? chOut?.seconds,
      ),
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
  const cands = picks.map((p) =>
    ((b, a) => ({ ...p, b, a, inS: sideB ? (b?.rank ?? Infinity) : null, outS: sideA ? (a?.rank ?? Infinity) : null }))(
      sideB?.best(p.i) ?? null,
      sideA && p.ia >= 0 ? sideA.best(p.ia) : null,
    ),
  );
  const id = pickCoach(cands),
    c = cands.find((x) => x.id === id),
    weighed = weighedOf(sideB, sideA);
  return c
    ? {
        coachId: c.id,
        missing: null,
        weighed,
        board: await makeEnd(ctx, t.board, atB, sideB?.layout, c.i, c.b?.item, c.b?.seconds),
        alight:
          atA && c.ia >= 0 ? await makeEnd(ctx, t.alight, atA, sideA?.layout, c.ia, c.a?.item, c.a?.seconds) : null,
      }
    : { coachId: null, board: null, alight: null, missing: 'unreachable', weighed };
}
export async function planNearestDoor(
  t: Station3DTrain,
  ctx: CoachPlanContext,
  sectors: string[],
  around: XY | null,
  coaches: TrainCoach[] | null = null,
  missing: CoachPlan['missing'] = null,
): Promise<CoachPlan | null> {
  if (t.mode !== 'train' || t.role !== 'board') return null;
  const nearest = rulesNow()?.<{ indices: number[]; maxLen: number } | null>('formation', {
    nearest: { coaches, section: !!t.section, missing },
  });
  if (!nearest) return null;
  const model = t.board.key ? await ctx.loadModel(t.board.key) : null,
    SR = ctx.router(),
    anchor = model && SR ? await anchorIn(t, ctx) : null;
  if (!model || !SR || !anchor) return null;
  const known = sectors.length > 0,
    all = [
      ...new Set(
        (model.sectors || []).filter((x) => SR.platformKey(x.ref) === SR.platformKey(t.board.ref)).map((x) => x.name),
      ),
    ];
  const lay = coaches ? null : known ? { sectors, around: null } : { sectors: all, around, maxLen: nearest.maxLen };
  const layout = layoutTrain(model, t.board.ref, coaches ? { coaches, sectors: [] } : { coaches: null, ...lay! });
  if (!layout || layout.guessed || !layout.cars.length) return null;
  const prefs = { ...(ctx.prefs || {}) };
  const okCar = (c: TrainCar) => !coaches || nearest.indices.includes(c.idx);
  const best = bestWalk(
    layout.cars.filter(okCar).flatMap((c) => doorsOf(layout, c.idx).map((door) => ({ idx: c.idx, door }))),
    ({ door }) =>
      ((r) =>
        ((e) => (r && !r.incomplete && r.toAt && e && Math.hypot(e[0] - door.xy[0], e[1] - door.xy[1]) < 9 ? r : null))(
          r?.points.at(-1),
        ))(SR.route(model, anchor, stopAt(t.board, door), prefs)),
  );
  return best
    ? {
        coachId: coaches ? coaches[best.item.idx].id : null,
        board: { idx: best.item.idx, door: best.item.door, seconds: best.seconds },
        alight: null,
        missing: null,
        weighed: ['in'],
        nearest: coaches ? 'formation' : known ? 'sectors' : 'arrival',
        lay: lay || undefined,
      }
    : null;
}
