// Train, tram and bus placement along station platforms and stops (model metres).
import { StationRoute } from './station-route.ts';
import type { TrainCoach } from './train-formation.ts';
import { cumLength, nearestOnLine, pointAtLength, segAt } from './geom2d.ts';

export const FILLER = 1000;
const COACH_M = 26.5, ONE_SECTOR_M = 50, TRACK_NEAR_M = 14, pk = StationRoute.platformKey;
const VEHICLE: Record<'tram' | 'bus', number[]> = { tram: [9, 9, 9, 9], bus: [11, 7] };

export interface TrainSector { name: string; s0: number; s1: number; a: XY; b: XY; mid: XY }
export interface TrainCar { coach: TrainCoach | null; idx: number; s0: number; s1: number; a: XY; b: XY; noseA: boolean; noseB: boolean }
export interface TrainLayout {
  kind: 'train' | 'tram' | 'bus'; ref: string; level: number; sectors: TrainSector[]; cars: TrainCar[]; side: XY;
  at(s: number): XY; dir(s: number): XY; guessed: boolean; approx?: boolean; narrow?: boolean;
}
export interface StopPose { uic: string; ref: string; ll: LngLat | null; heading: number | null; level?: number | null }

const sub = (a: XY, b: XY): XY => [a[0] - b[0], a[1] - b[1]];
const add = (a: XY, b: XY): XY => [a[0] + b[0], a[1] + b[1]];
const mul = (a: XY, k: number): XY => [a[0] * k, a[1] * k];
const len = (a: XY) => Math.hypot(a[0], a[1]);
const unit = (a: XY): XY => mul(a, 1 / (len(a) || 1));
const dedupe = (pts: XY[]) => pts.filter((p, i) => !i || len(sub(p, pts[i - 1])) > 0.05);

function closestLine(lines: XY[][], p: XY, within = Infinity) {
  let best: { q: XY; d: number; end: boolean; i: number; line: XY[] } | null = null;
  for (const line of lines) for (let i = 0; i < line.length - 1; i++) {
    const a = line[i], ab = sub(line[i + 1], a), raw = ((p[0] - a[0]) * ab[0] + (p[1] - a[1]) * ab[1]) / (ab[0] * ab[0] + ab[1] * ab[1] || 1e-9);
    const q = add(a, mul(ab, Math.max(0, Math.min(1, raw)))), d = len(sub(p, q));
    if (d < (best ? best.d : within)) best = { q, d, end: (i === 0 && raw < 0) || (i === line.length - 2 && raw > 1), i, line };
  }
  return best;
}
function tracksOf(model: StationModel, key: string, level: number | null) {
  const all = (model.tracks || []).filter((t) => t.line?.length >= 2 && t.kind !== 'tram' && (level == null || Math.round(t.level) === Math.round(level)));
  return { tagged: all.filter((t) => t.ref != null && pk(t.ref) === key), all };
}
type EdgeLine = { pts: XY[]; secs: { name: string; s0: number; s1: number }[] };
function edgeOf(model: StationModel, key: string): EdgeLine | null {
  const spans = (model.sectorSpans || []).filter((s) => pk(s.ref) === key && s.a && s.b);
  if (spans.length) {
    const chain: StationSectorSpan[] = [];
    for (let cur = spans.find((s) => !spans.some((o) => o !== s && len(sub(o.b, s.a)) < 1)) || spans[0]; cur; cur = spans.find((o) => len(sub(o.a, cur!.b)) < 1)!)
      chain.push(...spans.splice(spans.indexOf(cur), 1));
    let s = 0;
    const pts: XY[] = [], secs = [...chain, ...spans].map((sp) => {
      const line = sp.line && sp.line.length >= 2 ? sp.line : [sp.a, sp.b];
      const s0 = s += pts.length ? len(sub(line[0], pts[pts.length - 1])) : 0;
      pts.push(...line);
      return { name: sp.name, s0, s1: s += cumLength(line).pop()! };
    });
    return pts.length >= 2 ? { pts: dedupe(pts), secs } : null;
  }
  const marks = (model.sectors || []).filter((s) => pk(s.ref) === key && s.xy);
  if (!marks.length) return null;
  if (marks.length === 1) {
    const m = marks[0], { tagged, all } = tracksOf(model, key, null);
    const t = closestLine(tagged.map((x) => x.line), m.xy, TRACK_NEAR_M * 2) || closestLine(all.map((x) => x.line), m.xy, TRACK_NEAR_M);
    const d = t ? mul(unit(sub(t.line[t.i + 1], t.line[t.i])), ONE_SECTOR_M / 2) : null;
    return d ? { pts: [sub(m.xy, d), add(m.xy, d)], secs: [{ name: m.name, s0: 0, s1: ONE_SECTOR_M }] } : null;
  }
  const mid = mul(marks.reduce((acc, m) => add(acc, m.xy), [0, 0] as XY), 1 / marks.length);
  const end = marks.reduce((f, m) => (len(sub(m.xy, mid)) > len(sub(f.xy, mid)) ? m : f));
  const c = marks.sort((a, b) => len(sub(a.xy, end.xy)) - len(sub(b.xy, end.xy))).map((m) => m.xy);
  const pts: XY[] = [add(c[0], mul(sub(c[0], c[1]), 0.5)), ...c, add(c[c.length - 1], mul(sub(c[c.length - 1], c[c.length - 2]), 0.5))];
  const acc = cumLength(pts), last = marks.length - 1;
  return { pts, secs: marks.map((m, i) => ({ name: m.name, s0: i ? (acc[i] + acc[i + 1]) / 2 : acc[0], s1: i === last ? acc[i + 2] : (acc[i + 1] + acc[i + 2]) / 2 })) };
}
function lineOfStop(model: StationModel, key: string, stop: StationStop | undefined): EdgeLine | null {
  const ns = (stop?.nodes || []).map((n) => model.graph.nodes[n]).filter(Boolean).map((n) => [n[0], n[1]] as XY);
  if (!stop || ns.length < 2) return null;
  const { tagged, all } = tracksOf(model, key, stop.level ?? null);
  const line = closestLine((tagged.length ? tagged : all).map((x) => x.line), stop.xy, TRACK_NEAR_M * 2)?.line;
  if (!line) return null;
  const acc = cumLength(line), ss = ns.map((p) => nearestOnLine(line, acc, p[0], p[1])!.s), s0 = Math.min(...ss), s1 = Math.max(...ss);
  const pts = s1 - s0 >= 20 ? dedupe([pointAtLength(line, acc, s0) as XY, ...line.filter((_, i) => acc[i] > s0 && acc[i] < s1), pointAtLength(line, acc, s1) as XY]) : [];
  return pts.length >= 2 ? { pts, secs: [{ name: '', s0: 0, s1: s1 - s0 }] } : null;
}

export function layoutTrain(
  model: StationModel, ref: string,
  o: { coaches: TrainCoach[] | null; sectors: string[]; approx?: boolean; around?: XY | null; maxLen?: number },
): TrainLayout | null {
  const key = pk(ref), stop = (model.stops || []).find((s) => s.mode === 'train' && pk(s.ref) === key);
  const exact = edgeOf(model, key), approx = !exact && !!o.approx, edge = exact || (approx ? lineOfStop(model, key, stop) : null);
  if (!edge) return null;
  const level = stop?.level ?? 0, E = edge.pts, acc = cumLength(E), { tagged, all } = tracksOf(model, key, level);
  const minD = (t: StationTrack) => Math.min(...E.map((p) => closestLine([t.line], p)!.d));
  const own = tagged.filter((t) => minD(t) < TRACK_NEAR_M * 2);
  const used = own.length ? own : all.map((t) => ({ t, d: minD(t) })).filter((x) => x.d < TRACK_NEAR_M)
    .sort((a, b) => a.d - b.d).slice(0, 1).map((x) => x.t);
  const lines = used.map((t) => t.line);
  // Cross-track offset only; points beyond track ends inherit the mean offset.
  const offs = E.map((p, i) => {
    const b = closestLine(lines, p, TRACK_NEAR_M * 2);
    if (!b || b.end) return null;
    const d = unit(sub(E[Math.min(E.length - 1, i + 1)], E[Math.max(0, i - 1)])), n: XY = [-d[1], d[0]];
    return mul(n, (b.q[0] - p[0]) * n[0] + (b.q[1] - p[1]) * n[1]);
  });
  const found = offs.filter((x): x is XY => !!x), guessed = !found.length || approx, narrow = used.some((t) => t.kind === 'narrow_gauge');
  const mean: XY = found.length ? mul(found.reduce(add), 1 / found.length) : [0, 0], off = offs.map((x) => x || mean);
  const at = (s: number): XY => {
    const i = segAt(acc, s) - 1, t = (s - acc[i]) / (acc[i + 1] - acc[i] || 1);
    return add(add(E[i], mul(sub(E[i + 1], E[i]), t)), add(off[i], mul(sub(off[i + 1], off[i]), Math.max(0, Math.min(1, t)))));
  };
  const dir = (s: number): XY => unit(sub(E[segAt(acc, s)], E[segAt(acc, s) - 1]));
  const side: XY = len(mean) > 0.3 ? mul(mean, -1 / len(mean)) : ((d) => [-d[1], d[0]] as XY)(dir(acc[acc.length - 1] / 2));
  const lo = edge.secs[0].s0, hi = edge.secs[edge.secs.length - 1].s1, secByName = new Map(edge.secs.map((s) => [s.name.toUpperCase(), s]));
  const sectors: TrainSector[] = edge.secs.map((s) => ({ ...s, a: at(s.s0), b: at(s.s1), mid: at((s.s0 + s.s1) / 2) }));
  const span = (names: string[]): [number, number] | null => {
    const ss = approx ? edge.secs : names.map((n) => secByName.get(n.toUpperCase())).filter((x): x is EdgeLine['secs'][number] => !!x);
    return ss.length ? [Math.min(...ss.map((x) => x.s0)), Math.max(...ss.map((x) => x.s1))] : null;
  };
  const mkCar = (coach: TrainCoach | null, idx: number, p: number, q: number): TrainCar =>
    ({ coach, idx, s0: Math.min(p, q), s1: Math.max(p, q), a: at(Math.min(p, q)), b: at(Math.max(p, q)), noseA: false, noseB: false });
  const coaches = o.coaches || [], target = coaches.map((c) => span(c.sectors));
  let cars: TrainCar[] = [];
  if (approx && coaches.length) {
    let u = (lo + hi) / 2 - coaches.reduce((t, c) => t + c.len, 0) / 2;
    cars = coaches.map((c, i) => mkCar(c, i, u, u += c.len));
  } else if (coaches.length && target.some(Boolean)) {
    // Least-squares fit of coach middles to sector middles, clamped onto platform when it fits.
    let total = 0;
    const U = coaches.map((c) => (total += c.len) - c.len);
    const pairs = coaches.flatMap((c, i) => (target[i] ? [[U[i] + c.len / 2, (target[i]![0] + target[i]![1]) / 2]] : []));
    const mu = pairs.reduce((t, p) => t + p[0], 0) / pairs.length, mc = pairs.reduce((t, p) => t + p[1], 0) / pairs.length;
    const sgn = pairs.reduce((t, p) => t + (p[0] - mu) * (p[1] - mc), 0) < 0 ? -1 : 1;
    let s0 = mc - sgn * mu;
    const a = Math.min(s0, s0 + sgn * total), b = Math.max(s0, s0 + sgn * total);
    if (total <= hi - lo) s0 += a < lo ? lo - a : b > hi ? hi - b : 0;
    cars = coaches.map((c, i) => mkCar(c, i, s0 + sgn * U[i], s0 + sgn * (U[i] + c.len)));
  } else {
    let st = span(o.sectors);
    if (st && approx) {
      const m = (st[0] + st[1]) / 2, h = Math.min(o.around && o.maxLen ? Infinity : 160, Math.max(10, (st[1] - st[0]) / 2 - 6));
      st = [m - h, m + h];
    }
    if (st && o.around && o.maxLen && st[1] - st[0] > o.maxLen) {
      const h = o.maxLen / 2, c = Math.max(st[0] + h, Math.min(st[1] - h, nearestOnLine(E, acc, o.around[0], o.around[1])?.s ?? (st[0] + st[1]) / 2));
      st = [c - h, c + h];
    }
    if (st) {
      const n = Math.max(2, Math.round((st[1] - st[0]) / COACH_M)), L = (st[1] - st[0]) / n;
      cars = Array.from({ length: n }, (_, i) => mkCar(null, FILLER + i, st![0] + i * L, st![0] + (i + 1) * L));
    }
  }
  cars.sort((x, y) => x.s0 - y.s0).forEach((c, i) => Object.assign(c, { noseA: c.coach?.kind === 'loco' || i === 0, noseB: c.coach?.kind === 'loco' || i === cars.length - 1 }));
  return { kind: 'train', ref, level, sectors: approx ? [] : sectors, cars, side, at, dir, guessed, approx, narrow };
}

export function layoutAtStop(model: StationModel, kind: 'tram' | 'bus', o: StopPose): TrainLayout | null {
  const stops = (model.stops || []).filter((s) => String(s.uic) === String(o.uic) && s.mode !== 'train'), loc = o.ll ? StationRoute.toLocal(model, o.ll) : null;
  const stop = stops.find((s) => o.ref && pk(s.ref) === pk(o.ref)) || (loc ? stops.sort((a, b) => len(sub(a.xy, loc)) - len(sub(b.xy, loc)))[0] : stops[0]), pole = stop?.xy || loc;
  if (!pole || o.heading == null) return null;
  const level = stop?.level ?? o.level ?? 0, h: XY = [Math.sin(o.heading * Math.PI / 180), Math.cos(o.heading * Math.PI / 180)];
  const rails = kind === 'tram' ? (model.tracks || []).filter((t) => (t.kind === 'tram' || t.kind === 'light_rail') && Math.abs(t.level - level) < 0.6) : [];
  const best = closestLine(rails.map((t) => t.line), pole, 12);
  const d = best ? unit(sub(best.line[best.i + 1], best.line[best.i])) : h, dir: XY = best && d[0] * h[0] + d[1] * h[1] < 0 ? mul(d, -1) : d;
  const parts = VEHICLE[kind], L = parts.reduce((a, b) => a + b, 0);
  const proj = (Array.isArray(stop?.nodes) ? stop!.nodes : []).map((n) => model.graph.nodes[n]).filter(Boolean).map((p) => (p[0] - pole[0]) * dir[0] + (p[1] - pole[1]) * dir[1]);
  const front = add(best ? best.q : add(pole, mul([-h[1], h[0]], 1.7)), mul(dir, proj.length > 1 && Math.max(...proj) - Math.min(...proj) >= 10 ? Math.max(...proj) : 0));
  const at = (s: number): XY => add(front, mul(dir, s - L));
  let s = 0;
  const cars = parts.map((m, i): TrainCar => ({
    coach: null, idx: -1, s0: s, s1: s + m, a: at(s), b: at(s += m),
    noseA: kind === 'tram' && i === 0, noseB: kind === 'tram' && i === parts.length - 1,
  }));
  return { kind, ref: o.ref, level, sectors: [], cars, side: [dir[1], -dir[0]], at, dir: () => dir, guessed: !best && kind === 'tram' };
}
