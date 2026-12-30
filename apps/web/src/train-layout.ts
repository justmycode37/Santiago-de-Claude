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
import { segAt } from './geom2d.ts';
import { clamp } from './geo.ts';
export const FILLER = 1000,
  DOOR_IN_M = 2.9,
  NOSE_DOOR_M = 4.4;
const RETRY_MS = 3e3,
  pk = StationRoute.platformKey;
const VEHICLE: Record<'tram' | 'bus', number[]> = { tram: [9, 9, 9, 9], bus: [11, 7] };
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
  at(s: number): XY;
  dir(s: number): XY;
  guessed: boolean;
  approx?: boolean;
  narrow?: boolean;
}
export interface StopPose {
  uic: string;
  ref: string;
  ll: LngLat | null;
  heading: number | null;
  level?: number | null;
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
const sub = (a: XY, b: XY): XY => [a[0] - b[0], a[1] - b[1]],
  add = (a: XY, b: XY): XY => [a[0] + b[0], a[1] + b[1]];
const mul = (a: XY, k: number): XY => [a[0] * k, a[1] * k],
  len = (a: XY) => Math.hypot(a[0], a[1]),
  unit = (a: XY): XY => mul(a, 1 / (len(a) || 1));
function closestLine(lines: XY[][], p: XY, within = Infinity) {
  let best: { q: XY; d: number; end: boolean; i: number; line: XY[] } | null = null;
  for (const line of lines)
    for (let i = 0; i < line.length - 1; i++) {
      const a = line[i],
        ab = sub(line[i + 1], a),
        raw = ((p[0] - a[0]) * ab[0] + (p[1] - a[1]) * ab[1]) / (ab[0] * ab[0] + ab[1] * ab[1] || 1e-9);
      const q = add(a, mul(ab, clamp(raw, 0, 1))),
        d = len(sub(p, q));
      if (d < (best ? best.d : within))
        best = { q, d, end: (i === 0 && raw < 0) || (i === line.length - 2 && raw > 1), i, line };
    }
  return best;
}
export function layoutTrain(
  model: StationModel,
  ref: string,
  o: { coaches: TrainCoach[] | null; sectors: string[]; approx?: boolean; around?: XY | null; maxLen?: number },
): TrainLayout | null {
  const key = pk(ref),
    stop = (model.stops || []).find((s) => s.mode === 'train' && pk(s.ref) === key);
  const level = stop?.level ?? 0;
  const data = rulesNow()?.<{
    edge: XY[];
    acc: number[];
    off: XY[];
    side: XY;
    sectors: TrainSector[];
    cars: Omit<TrainCar, 'coach'>[];
    guessed: boolean;
    approx: boolean;
    narrow: boolean;
  } | null>('formation', {
    layout: {
      ...o,
      coaches: o.coaches ?? [],
      level,
      stop: stop?.xy,
      nodes: (stop?.nodes ?? [])
        .map((i) => model.graph.nodes[i])
        .filter(Boolean)
        .map(([x, y]) => [x, y]),
      spans: (model.sectorSpans ?? []).filter((s) => pk(s.ref) === key && s.a && s.b),
      marks: (model.sectors ?? []).filter((s) => pk(s.ref) === key && s.xy),
      tracks: (model.tracks ?? [])
        .filter((t) => t.line?.length)
        .map((t) => ({
          line: t.line,
          level: t.level ?? 0,
          kind: t.kind,
          tagged: t.ref != null && pk(t.ref) === key,
        })),
    },
  });
  if (!data) return null;
  // The renderer interpolates arbitrary points along the fitted track.
  const { edge, acc, off, side, sectors, guessed, approx, narrow } = data;
  const at = (s: number, i = segAt(acc, s) - 1, t = (s - acc[i]) / (acc[i + 1] - acc[i] || 1)): XY =>
    add(add(edge[i], mul(sub(edge[i + 1], edge[i]), t)), add(off[i], mul(sub(off[i + 1], off[i]), clamp(t, 0, 1))));
  const dir = (s: number): XY => unit(sub(edge[segAt(acc, s)], edge[segAt(acc, s) - 1]));
  const cars = data.cars.map((car) => ({ ...car, coach: o.coaches?.[car.idx] ?? null }));
  return { kind: 'train', ref, level, sectors, cars, side, at, dir, guessed, approx, narrow };
}
export function layoutAtStop(model: StationModel, kind: 'tram' | 'bus', o: StopPose): TrainLayout | null {
  const stops = (model.stops || []).filter((s) => String(s.uic) === String(o.uic) && s.mode !== 'train'),
    loc = o.ll ? StationRoute.toLocal(model, o.ll) : null;
  const stop =
      stops.find((s) => o.ref && pk(s.ref) === pk(o.ref)) ||
      (loc ? stops.sort((a, b) => len(sub(a.xy, loc)) - len(sub(b.xy, loc)))[0] : stops[0]),
    pole = stop?.xy || loc;
  if (!pole || o.heading == null) return null;
  const level = stop?.level ?? o.level ?? 0,
    h: XY = [Math.sin((o.heading * Math.PI) / 180), Math.cos((o.heading * Math.PI) / 180)];
  const rails =
    kind === 'tram'
      ? (model.tracks || []).filter(
          (t) => (t.kind === 'tram' || t.kind === 'light_rail') && Math.abs(t.level - level) < 0.6,
        )
      : [];
  const best = closestLine(
      rails.map((t) => t.line),
      pole,
      12,
    ),
    d = best ? unit(sub(best.line[best.i + 1], best.line[best.i])) : h;
  const dir: XY = best && d[0] * h[0] + d[1] * h[1] < 0 ? mul(d, -1) : d,
    parts = VEHICLE[kind],
    L = parts.reduce((a, b) => a + b, 0);
  const proj = (Array.isArray(stop?.nodes) ? stop!.nodes : [])
    .map((n) => model.graph.nodes[n])
    .filter(Boolean)
    .map((p) => (p[0] - pole[0]) * dir[0] + (p[1] - pole[1]) * dir[1]);
  const front = add(
    best ? best.q : add(pole, mul([-h[1], h[0]], 1.7)),
    mul(dir, proj.length > 1 && Math.max(...proj) - Math.min(...proj) >= 10 ? Math.max(...proj) : 0),
  );
  const at = (s: number): XY => add(front, mul(dir, s - L));
  let s = 0;
  const cars = parts.map(
    (m, i): TrainCar => ({
      coach: null,
      idx: -1,
      s0: s,
      s1: s + m,
      a: at(s),
      b: at((s += m)),
      noseA: kind === 'tram' && i === 0,
      noseB: kind === 'tram' && i === parts.length - 1,
    }),
  );
  return {
    kind,
    ref: o.ref,
    level,
    sectors: [],
    cars,
    side: [dir[1], -dir[0]],
    at,
    dir: () => dir,
    guessed: !best && kind === 'tram',
  };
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
