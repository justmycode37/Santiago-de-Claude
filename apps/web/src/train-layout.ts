// Train, tram and bus placement along station platforms and stops (model metres), plus whole-ride coach selection.
import { StationRoute, type StationRouteEndpoint, type StationRoutePrefs } from './station-route.ts';
import {
  coachesAt,
  coachesFor,
  formationFor,
  type RideEnd,
  type Station3DTrain,
  type TrainCoach,
  type TrainEngine,
  type TrainPickMissing,
} from './train-formation.ts';
import { cumLength, nearestOnLine, pointAtLength, segAt } from './geom2d.ts';
import { clamp } from './geo.ts';
export const FILLER = 1000,
  DOOR_IN_M = 2.9,
  NOSE_DOOR_M = 4.4;
const COACH_M = 26.5,
  ONE_SECTOR_M = 50,
  TRACK_NEAR_M = 14,
  DOOR_SIDE_M = 2.6,
  RELAXED_S = 1e5,
  RETRY_MS = 3e3,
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
const dedupe = (pts: XY[]) => pts.filter((p, i) => !i || len(sub(p, pts[i - 1])) > 0.05);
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
const tracksOf = (model: StationModel, key: string, level: number | null) =>
  ((all) => ({ tagged: all.filter((t) => t.ref != null && pk(t.ref) === key), all }))(
    (model.tracks || []).filter(
      (t) => t.line?.length >= 2 && t.kind !== 'tram' && (level == null || Math.round(t.level) === Math.round(level)),
    ),
  );
type EdgeLine = { pts: XY[]; secs: { name: string; s0: number; s1: number }[] };
function edgeOf(model: StationModel, key: string): EdgeLine | null {
  const spans = (model.sectorSpans || []).filter((s) => pk(s.ref) === key && s.a && s.b);
  if (spans.length) {
    const chain: StationSectorSpan[] = [],
      pts: XY[] = [];
    for (
      let cur = spans.find((s) => !spans.some((o) => o !== s && len(sub(o.b, s.a)) < 1)) || spans[0];
      cur;
      cur = spans.find((o) => len(sub(o.a, cur!.b)) < 1)!
    )
      chain.push(...spans.splice(spans.indexOf(cur), 1));
    let s = 0;
    const secs = [...chain, ...spans].map((sp) => {
      const line = sp.line && sp.line.length >= 2 ? sp.line : [sp.a, sp.b],
        s0 = (s += pts.length ? len(sub(line[0], pts.at(-1)!)) : 0);
      pts.push(...line);
      return { name: sp.name, s0, s1: (s += cumLength(line).pop()!) };
    });
    return pts.length >= 2 ? { pts: dedupe(pts), secs } : null;
  }
  const marks = (model.sectors || []).filter((s) => pk(s.ref) === key && s.xy);
  if (marks.length <= 1)
    return !marks.length
      ? null
      : (([m], { tagged, all }) =>
          ((t) =>
            t
              ? ((d) => ({ pts: [sub(m.xy, d), add(m.xy, d)], secs: [{ name: m.name, s0: 0, s1: ONE_SECTOR_M }] }))(
                  mul(unit(sub(t.line[t.i + 1], t.line[t.i])), ONE_SECTOR_M / 2),
                )
              : null)(
            closestLine(
              tagged.map((x) => x.line),
              m.xy,
              TRACK_NEAR_M * 2,
            ) ||
              closestLine(
                all.map((x) => x.line),
                m.xy,
                TRACK_NEAR_M,
              ),
          ))(marks, tracksOf(model, key, null));
  const mid = mul(
    marks.reduce((acc, m) => add(acc, m.xy), [0, 0] as XY),
    1 / marks.length,
  );
  const end = marks.reduce((f, m) => (len(sub(m.xy, mid)) > len(sub(f.xy, mid)) ? m : f));
  const c = marks.sort((a, b) => len(sub(a.xy, end.xy)) - len(sub(b.xy, end.xy))).map((m) => m.xy);
  const pts: XY[] = [add(c[0], mul(sub(c[0], c[1]), 0.5)), ...c, add(c.at(-1)!, mul(sub(c.at(-1)!, c.at(-2)!), 0.5))],
    acc = cumLength(pts),
    last = marks.length - 1;
  return {
    pts,
    secs: marks.map((m, i) => ({
      name: m.name,
      s0: i ? (acc[i] + acc[i + 1]) / 2 : acc[0],
      s1: i === last ? acc[i + 2] : (acc[i + 1] + acc[i + 2]) / 2,
    })),
  };
}
function lineOfStop(model: StationModel, key: string, stop: StationStop | undefined): EdgeLine | null {
  const ns = (stop?.nodes || [])
    .map((n) => model.graph.nodes[n])
    .filter(Boolean)
    .map((n) => [n[0], n[1]] as XY);
  const { tagged, all } = stop && ns.length >= 2 ? tracksOf(model, key, stop.level ?? null) : { tagged: [], all: [] };
  const line =
    stop && ns.length >= 2
      ? closestLine(
          (tagged.length ? tagged : all).map((x) => x.line),
          stop.xy,
          TRACK_NEAR_M * 2,
        )?.line
      : null;
  if (!line) return null;
  const acc = cumLength(line),
    ss = ns.map((p) => nearestOnLine(line, acc, p[0], p[1])!.s),
    s0 = Math.min(...ss),
    s1 = Math.max(...ss);
  const pts =
    s1 - s0 >= 20
      ? dedupe([
          pointAtLength(line, acc, s0) as XY,
          ...line.filter((_, i) => acc[i] > s0 && acc[i] < s1),
          pointAtLength(line, acc, s1) as XY,
        ])
      : [];
  return pts.length >= 2 ? { pts, secs: [{ name: '', s0: 0, s1: s1 - s0 }] } : null;
}
export function layoutTrain(
  model: StationModel,
  ref: string,
  o: { coaches: TrainCoach[] | null; sectors: string[]; approx?: boolean; around?: XY | null; maxLen?: number },
): TrainLayout | null {
  const key = pk(ref),
    stop = (model.stops || []).find((s) => s.mode === 'train' && pk(s.ref) === key);
  const exact = edgeOf(model, key),
    approx = !exact && !!o.approx,
    edge = exact || (approx ? lineOfStop(model, key, stop) : null);
  if (!edge) return null;
  const level = stop?.level ?? 0,
    E = edge.pts,
    acc = cumLength(E),
    { tagged, all } = tracksOf(model, key, level);
  const minD = (t: StationTrack) => Math.min(...E.map((p) => closestLine([t.line], p)!.d)),
    own = tagged.filter((t) => minD(t) < TRACK_NEAR_M * 2);
  const used = own.length
    ? own
    : all
        .map((t) => ({ t, d: minD(t) }))
        .filter((x) => x.d < TRACK_NEAR_M)
        .sort((a, b) => a.d - b.d)
        .slice(0, 1)
        .map((x) => x.t);
  const lines = used.map((t) => t.line),
    offs = E.map((p, i) =>
      ((b) =>
        !b || b.end
          ? null
          : ((d) => ((n: XY) => mul(n, (b.q[0] - p[0]) * n[0] + (b.q[1] - p[1]) * n[1]))([-d[1], d[0]]))(
              unit(sub(E[Math.min(E.length - 1, i + 1)], E[Math.max(0, i - 1)])),
            ))(closestLine(lines, p, TRACK_NEAR_M * 2)),
    );
  const found = offs.filter((x): x is XY => !!x),
    guessed = !found.length || approx,
    narrow = used.some((t) => t.kind === 'narrow_gauge');
  const mean: XY = found.length ? mul(found.reduce(add), 1 / found.length) : [0, 0],
    off = offs.map((x) => x || mean);
  const at = (s: number, i = segAt(acc, s) - 1, t = (s - acc[i]) / (acc[i + 1] - acc[i] || 1)): XY =>
    add(add(E[i], mul(sub(E[i + 1], E[i]), t)), add(off[i], mul(sub(off[i + 1], off[i]), clamp(t, 0, 1))));
  const dir = (s: number): XY => unit(sub(E[segAt(acc, s)], E[segAt(acc, s) - 1]));
  const side: XY = len(mean) > 0.3 ? mul(mean, -1 / len(mean)) : ((d) => [-d[1], d[0]] as XY)(dir(acc.at(-1)! / 2));
  const lo = edge.secs[0].s0,
    hi = edge.secs.at(-1)!.s1,
    secByName = new Map(edge.secs.map((s) => [s.name.toUpperCase(), s]));
  const sectors: TrainSector[] = edge.secs.map((s) => ({ ...s, a: at(s.s0), b: at(s.s1), mid: at((s.s0 + s.s1) / 2) }));
  const span = (names: string[]): [number, number] | null =>
    ((ss) => (ss.length ? [Math.min(...ss.map((x) => x.s0)), Math.max(...ss.map((x) => x.s1))] : null))(
      approx
        ? edge.secs
        : names.map((n) => secByName.get(n.toUpperCase())).filter((x): x is EdgeLine['secs'][number] => !!x),
    );
  const mkCar = (coach: TrainCoach | null, idx: number, p: number, q: number): TrainCar => ({
    coach,
    idx,
    s0: Math.min(p, q),
    s1: Math.max(p, q),
    a: at(Math.min(p, q)),
    b: at(Math.max(p, q)),
    noseA: false,
    noseB: false,
  });
  const coaches = o.coaches || [],
    target = coaches.map((c) => span(c.sectors));
  let cars: TrainCar[] = [];
  if (approx && coaches.length) {
    let u = (lo + hi) / 2 - coaches.reduce((t, c) => t + c.len, 0) / 2;
    cars = coaches.map((c, i) => mkCar(c, i, u, (u += c.len)));
  } else if (coaches.length && target.some(Boolean)) {
    let total = 0;
    const U = coaches.map((c) => (total += c.len) - c.len),
      pairs = coaches.flatMap((c, i) => (target[i] ? [[U[i] + c.len / 2, (target[i]![0] + target[i]![1]) / 2]] : []));
    const mu = pairs.reduce((t, p) => t + p[0], 0) / pairs.length,
      mc = pairs.reduce((t, p) => t + p[1], 0) / pairs.length;
    const sgn = pairs.reduce((t, p) => t + (p[0] - mu) * (p[1] - mc), 0) < 0 ? -1 : 1;
    let s0 = mc - sgn * mu;
    const a = Math.min(s0, s0 + sgn * total),
      b = Math.max(s0, s0 + sgn * total);
    if (total <= hi - lo) s0 += a < lo ? lo - a : b > hi ? hi - b : 0;
    cars = coaches.map((c, i) => mkCar(c, i, s0 + sgn * U[i], s0 + sgn * (U[i] + c.len)));
  } else {
    let st = span(o.sectors);
    if (st && approx)
      st = ((m, h) => [m - h, m + h])(
        (st[0] + st[1]) / 2,
        Math.min(o.around && o.maxLen ? Infinity : 160, Math.max(10, (st[1] - st[0]) / 2 - 6)),
      );
    if (st && o.around && o.maxLen && st[1] - st[0] > o.maxLen)
      st = ((h, c) => [c - h, c + h])(
        o.maxLen / 2,
        clamp(
          nearestOnLine(E, acc, o.around[0], o.around[1])?.s ?? (st[0] + st[1]) / 2,
          st[0] + o.maxLen / 2,
          st[1] - o.maxLen / 2,
        ),
      );
    if (st)
      cars = ((n, L) =>
        Array.from({ length: n }, (_, i) => mkCar(null, FILLER + i, st![0] + i * L, st![0] + (i + 1) * L)))(
        Math.max(2, Math.round((st[1] - st[0]) / COACH_M)),
        (st[1] - st[0]) / Math.max(2, Math.round((st[1] - st[0]) / COACH_M)),
      );
  }
  cars
    .sort((x, y) => x.s0 - y.s0)
    .forEach((c, i) =>
      Object.assign(c, {
        noseA: c.coach?.kind === 'loco' || i === 0,
        noseB: c.coach?.kind === 'loco' || i === cars.length - 1,
      }),
    );
  return { kind: 'train', ref, level, sectors: approx ? [] : sectors, cars, side, at, dir, guessed, approx, narrow };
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
const rank = (r: { seconds: number; relaxed?: unknown[] | null }) => r.seconds + (r.relaxed?.length ? RELAXED_S : 0);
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
const bestWalk = <T>(items: T[], run: (x: T) => { seconds: number; relaxed?: unknown[] | null } | null) =>
  items.reduce<{ item: T; seconds: number; rank: number } | null>(
    (b, item) => ((r) => (r && (!b || rank(r) < b.rank) ? { item, seconds: r.seconds, rank: rank(r) } : b))(run(item)),
    null,
  );
export function doorsOf(layout: TrainLayout, idx: number): Door[] {
  const car = layout.cars.find((c) => c.idx === idx);
  if (!car || (!car.coach && car.idx < FILLER) || (car.coach && /^(loco|luggage|other)$/.test(car.coach.kind)))
    return [];
  const ia = car.noseA ? NOSE_DOOR_M : DOOR_IN_M,
    ib = car.noseB ? NOSE_DOOR_M : DOOR_IN_M;
  return (car.s1 - car.s0 > ia + ib + 2 ? [car.s0 + ia, car.s1 - ib] : [(car.s0 + car.s1) / 2]).map((s) =>
    ((p, sec) => ({
      s,
      xy: [p[0] + layout.side[0] * DOOR_SIDE_M, p[1] + layout.side[1] * DOOR_SIDE_M] as XY,
      inside: p,
      sector: sec?.name ?? null,
    }))(
      layout.at(s),
      layout.sectors.find((x) => s >= Math.min(x.s0, x.s1) && s <= Math.max(x.s0, x.s1)),
    ),
  );
}
export function pickCoach(cands: { id: string; inS: number | null; outS: number | null }[]): string | null {
  const wIn = cands.some((c) => c.inS != null),
    wOut = cands.some((c) => c.outS != null);
  const ok = cands.filter((c) => (!wIn || Number.isFinite(c.inS)) && (!wOut || Number.isFinite(c.outS)));
  const tot = (c: { inS: number | null; outS: number | null }) => (wIn ? c.inS! : 0) + (wOut ? c.outS! : 0);
  return ok.length
    ? ok.reduce((b, c) =>
        tot(c) < tot(b) - 0.5 || (Math.abs(tot(c) - tot(b)) <= 0.5 && (c.inS ?? 0) < (b.inS ?? 0)) ? c : b,
      ).id
    : null;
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
  if (!atB) return at.missing === 'failed' || at.missing === 'pending' ? 'retry' : null;
  const atA = t.through
    ? coachesAt(f, { ...t, role: 'alight', uic: t.alight.uic, ref: t.alight.ref, sectors: t.alight.sectors }).coaches
    : null;
  const fit = coachesFor(atB, ctx.cls, !!ctx.prefs?.wheelchair);
  if (fit.missing) return { missing: fit.missing };
  const picks = fit.picks
    .map((i) => ({ i, id: atB[i].id, ia: atA ? atA.findIndex((x) => x.id === atB[i].id) : -1 }))
    .filter((p) => !atA || p.ia >= 0);
  return picks.length ? { t, atB, atA, picks } : { missing: 'unmatched' };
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
  if (!first && !last && changes.every((c) => !c)) return out;
  const INF = { cost: Infinity, path: [] as Stage['picks'] };
  let dp = S[0].picks.map((p) => ({ cost: first ? (first.best(p.i)?.rank ?? Infinity) : 0, path: [p] }));
  for (let k = 1; k < n; k++)
    dp = S[k].picks.map((pb) =>
      dp.reduce(
        (b, prev) =>
          ((c) => (c < b.cost ? { cost: c, path: [...prev.path, pb] } : b))(
            Number.isFinite(prev.cost)
              ? prev.cost + (changes[k - 1] ? (changes[k - 1]!.walk(prev.path[k - 1].ia, pb.i)?.rank ?? Infinity) : 0)
              : Infinity,
          ),
        INF,
      ),
    );
  const win = dp
    .map((x) => ({ cost: x.cost + (last ? (last.best(x.path[n - 1].ia)?.rank ?? Infinity) : 0), path: x.path }))
    .reduce((b, x) => (x.cost < b.cost ? x : b), INF);
  if (!Number.isFinite(win.cost)) return out;
  for (let k = 0; k < n; k++) {
    const st = S[k],
      p = win.path[k],
      inW = k ? null : first?.best(p.i),
      outW = k < n - 1 ? null : last?.best(p.ia);
    const chIn = k ? changes[k - 1]?.walk(win.path[k - 1].ia, p.i) : null,
      chOut = k < n - 1 ? changes[k]?.walk(p.ia, win.path[k + 1].i) : null;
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
  const c = cands.find((x) => x.id === pickCoach(cands)),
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
  if (
    t.mode !== 'train' ||
    t.role !== 'board' ||
    (coaches && (missing === 'portion' || missing === 'unmatched')) ||
    (t.section && !coaches?.some((c) => c.reaches))
  )
    return null;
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
  const lay = coaches ? null : known ? { sectors, around: null } : { sectors: all, around, maxLen: 4 * 26.5 };
  const layout = layoutTrain(model, t.board.ref, coaches ? { coaches, sectors: [] } : { coaches: null, ...lay! });
  if (!layout || layout.guessed || !layout.cars.length) return null;
  const reach = coaches?.some((c) => c.reaches === true),
    prefs = { ...(ctx.prefs || {}) };
  const okCar = (c: TrainLayout['cars'][number]) =>
    !coaches ||
    (!!c.coach &&
      !c.coach.closed &&
      /^(coach|sleeper)$/.test(c.coach.kind) &&
      c.coach.reaches !== false &&
      (!reach || c.coach.reaches === true));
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
