// All floors of a station as triangles, after the iPhone's LevelMesh.swift: from the 3D view's model, at true heights, and open above. Made in one go, in a worker (worker.ts).
import { rulesNow } from '../../rules.ts';
import { stationPolygon } from '../../station-architecture.ts';
import { inRing, type XY } from '../../geom2d.ts';
import { Field, REACH, areaOf, beside, gridOver, outline, rooms, whole, type P, type Ring, type Way } from './field.ts';
import { distance, type Level, type Plan } from './plan.ts';

/** What a face is made of: the shader's table (shaders.ts) has the same order. */
export const TONES = [
  ...['floor', 'platform', 'side', 'wall', 'top', 'room', 'roof', 'step', 'riser', 'belt', 'arrow', 'rail', 'track'],
  ...['line', 'post', 'pane', 'pillar', 'rim', 'soil', 'earth', 'lip'],
] as const;
export type Tone = number;
const T = Object.fromEntries(TONES.map((t, n) => [t, n])) as Record<string, Tone>;
/** Metres of one step of a corner's place: enough for 1 km either way. A corner has 16 bytes: x, y, z in steps (int16), its tone, nothing, its normal (int8), nothing, and u, v (int16):
 *  of a track 1/32 m along and 1/512 of half the gauge across; of all else v is the height over the floor, 1/32 m. */
export const STEP = 1 / 32,
  STRIDE = 16;
/** How high walls are drawn: lower than they are, so that one looks into the corridors. */
export const WALL = 2;
const WALL_WIDE = 0.24,
  SLAB = 0.35,
  RAILING = 1.05;
/** Metres between two points of the fields, how far the outline of the deepest floor goes beyond it, and half of what a track takes. */
const CELL = 1,
  MARGIN = 7,
  BED = 2.6;
/** How far a track's bed goes on after its end, and how far beyond its platforms a tunnel is open. */
const BUFFER = 8,
  TUNNEL = 45,
  /** (a grid of a million places at most) */
  CELLS = 1_000_000;

export interface Floor {
  id: number;
  z: number;
  /** The ground between its corridors: under its floor, or under its tracks. */
  soil: number;
  /** How high the ground goes on beside the floor: a man's height over it, cut through there as the walls are; on the street to its foot. */
  top: number;
  /** Its triangles, of what is solid and of what is glass: the first of `indices`, and how many. */
  solid: [from: number, count: number];
  glass: [from: number, count: number];
  /** What one looks into. */
  field: Field;
  /** Where there is no such ground: on its floors and tracks, and where a flight goes up or down. None over the street. */
  room: Field | null;
  /** How far it is on it to the next thing that stands there: a wall, a block, a flight up. */
  near: Field;
  /** The floors its stairs lead down to, from the lowest on; of one above the street all between that and it. */
  under: number[];
}
export interface Mesh {
  vertices: ArrayBuffer;
  indices: Uint32Array;
  floors: Floor[];
}

type V3 = readonly [number, number, number];
const v3 = (p: P, z: number): V3 => [p[0], p[1], z],
  plus = (a: V3, b: V3, k = 1): V3 => [a[0] + b[0] * k, a[1] + b[1] * k, a[2] + b[2] * k],
  length = (a: V3) => Math.hypot(a[0], a[1], a[2]);
const crossOf = (a: V3, b: V3): V3 => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const short = (v: number) => Math.max(-32767, Math.min(32767, Math.round(v))),
  far = (a: P, b: P) => Math.hypot(b[0] - a[0], b[1] - a[1]);
/** Pairs of a line, one after the other. */
function* pairs<T>(l: readonly T[]): Generator<[T, T]> {
  for (let k = 1; k < l.length; k++) yield [l[k - 1], l[k]];
}
const flightWide = (c: StationSolidSlopeConnector) => Math.min(2.6, Math.max(1, c.width || 1.5));

/** Corners, as many as come. */
class Corners {
  count = 0;
  private short = new Int16Array(1 << 17);
  private byte = new Int8Array(this.short.buffer);
  add(p: V3, scale: P, n: V3, tone: Tone, u: number, v: number): number {
    if ((this.count + 1) * 8 > this.short.length) {
      const more = new Int16Array(this.short.length * 2);
      more.set(this.short);
      [this.short, this.byte] = [more, new Int8Array(more.buffer)];
    }
    const s = this.count * 8,
      b = s * 2;
    this.short[s] = short((p[0] * scale[0]) / STEP);
    this.short[s + 1] = short((p[1] * scale[1]) / STEP);
    this.short[s + 2] = short(p[2] / STEP);
    this.byte[b + 6] = tone;
    this.byte[b + 8] = Math.round(n[0] * 127);
    this.byte[b + 9] = Math.round(n[1] * 127);
    this.byte[b + 10] = Math.round(n[2] * 127);
    this.short[s + 6] = short(u);
    this.short[s + 7] = short(v);
    return this.count++;
  }
  done = () => this.short.buffer.slice(0, this.count * STRIDE) as ArrayBuffer;
}

/** Whether a ring comes as near as that to a line, or to another ring. */
function isNear(r: Ring, line: Ring, isRing: boolean, d: number): boolean {
  const x0 = Math.min(...r.map((p) => p[0])) - d,
    x1 = Math.max(...r.map((p) => p[0])) + d,
    y0 = Math.min(...r.map((p) => p[1])) - d,
    y1 = Math.max(...r.map((p) => p[1])) + d;
  for (let k = 0; k < (isRing ? line.length : line.length - 1); k++) {
    const p = line[k],
      q = line[(k + 1) % line.length];
    if (Math.min(p[0], q[0]) >= x1 || Math.max(p[0], q[0]) <= x0) continue;
    if (Math.min(p[1], q[1]) >= y1 || Math.max(p[1], q[1]) <= y0) continue;
    for (let i = 0; i < r.length; i++) {
      const a = r[i],
        b = r[(i + 1) % r.length];
      if (distance(a, p, q) < d || distance([(a[0] + b[0]) / 2, (a[1] + b[1]) / 2], p, q) < d || distance(p, a, b) < d)
        return true;
    }
  }
  return false;
}
/** The slabs of the street that are the station's: those at its tracks, large ones, and what lies against them. */
function ownSlabs(all: StationSolidSlab[], tracks: StationSolidTrack[]): StationSolidSlab[] {
  const mine = all.filter(
    ({ rings: [r] }) =>
      Math.abs(areaOf(r)) >= 800 || tracks.some((t) => t.line.length > 1 && isNear(r, t.line, false, 8)),
  );
  if (!mine.length) return all;
  let rest = all.filter((s) => !mine.includes(s));
  for (;;) {
    const more = rest.filter((s) => mine.some((m) => isNear(s.rings[0], m.rings[0], true, 3)));
    if (!more.length) return mine;
    mine.push(...more);
    rest = rest.filter((s) => !more.includes(s));
  }
}
/** What of a track lies at these platforms, or a little beyond. */
function pieces(t: StationSolidTrack, platforms: Ring[]): StationSolidTrack[] {
  const out: StationSolidTrack[] = [];
  let line: XY[] = [];
  const close = () => (line.length > 1 && out.push({ ...t, line }), (line = []));
  for (let n = 1; n < t.line.length; n++) {
    const [a, b] = [t.line[n - 1], t.line[n]],
      steps = Math.max(1, Math.ceil(far(a, b) / 6));
    for (let k = n === 1 ? 0 : 1; k <= steps; k++) {
      const p: XY = [a[0] + ((b[0] - a[0]) * k) / steps, a[1] + ((b[1] - a[1]) * k) / steps];
      if (platforms.some((r) => isNear([p], r, true, TUNNEL) || inRing(p[0], p[1], r))) line.push(p);
      else close();
    }
  }
  close();
  return out;
}
/** A line that goes on straight at both ends. */
function longer(l: readonly XY[], by: number): XY[] {
  if (l.length < 2) return [...l];
  const on = (p: XY, from: XY): XY => {
    const n = far(from, p);
    return n > 1e-6 ? [p[0] + ((p[0] - from[0]) / n) * by, p[1] + ((p[1] - from[1]) / n) * by] : p;
  };
  return [on(l[0], l[1]), ...l, on(l[l.length - 1], l[l.length - 2])];
}
/** A hole in a floor is open where stairs lead down through it, and a small one always; the others are what the corridors go round. */
function isOpen(hole: Ring, down: StationSolidSlopeConnector[]): boolean {
  const size = Math.abs(areaOf(hole));
  if (size < 30) return true;
  const flights = down.filter(({ pts }) =>
    inRing(pts.reduce((s, p) => s + p[0], 0) / pts.length, pts.reduce((s, p) => s + p[1], 0) / pts.length, hole),
  );
  return (
    size <
    14 * flights.reduce((s, c) => s + flightWide(c) * [...pairs(c.pts)].reduce((l, [a, b]) => l + far(a, b), 0), 0)
  );
}

/** @param scale from the model's metres to the map's round its origin
 *  @param cell metres between two points of the fields (the tests look at the large stations a little coarser) */
export function levelMesh(plan: Plan, offered: readonly Level[], scale: P, cell = CELL): Mesh | null {
  const { solid } = plan,
    levels = plan.levels.filter((l) => offered.some((o) => o.id === l.id)),
    tracks = new Map<number, StationSolidTrack[]>();
  for (const t of solid.tracks)
    if (t.kind !== 'tram' && t.line.length > 1)
      ((l) => (tracks.get(l) ?? tracks.set(l, []).get(l)!).push(t))(plan.trackLevel(t));
  // (a tunnel is looked into at its platforms, not all along)
  for (const [l, all] of tracks)
    if (l < 0) {
      const platforms = plan
        .slabs(l)
        .map((s) => s.rings[0])
        .filter((r) => Math.abs(areaOf(r)) > 100);
      tracks.set(
        l,
        all.flatMap((t) => pieces(t, platforms)),
      );
    }
  const flights = solid.connectors.filter(
    (c): c is StationSolidSlopeConnector => c.kind !== 'elevator' && c.pts.length > 1,
  );
  // (the stops on the street beside a station are the map's own)
  const slabs = new Map(
    levels.map((l) => [l.id, l.id ? plan.slabs(l.id) : ownSlabs(plan.slabs(0), tracks.get(0) ?? [])] as const),
  );
  const all: P[] = [
    ...[...slabs.values()].flatMap((s) => s.flatMap((b) => b.rings[0])),
    ...levels.flatMap((l) => (tracks.get(l.id) ?? []).flatMap((t) => t.line)),
    ...flights.flatMap((c) => c.pts),
    ...solid.rooms.flatMap((r) => r.ring),
  ];
  if (!all.length || !levels.length) return null;
  const room = MARGIN + REACH + BUFFER,
    low: XY = [Infinity, Infinity],
    high: XY = [-Infinity, -Infinity];
  for (const p of all)
    for (const n of [0, 1])
      (low[n] = Math.min(low[n], p[n] * scale[n])), (high[n] = Math.max(high[n], p[n] * scale[n]));
  for (const n of [0, 1]) (low[n] -= room), (high[n] += room);
  const g = gridOver(low, high, Math.max(cell, Math.sqrt(((high[0] - low[0]) * (high[1] - low[1])) / CELLS)));

  const on = (r: Ring): XY[] => r.map((p) => [p[0] * scale[0], p[1] * scale[1]]);
  // (a track ends some metres before what stops the trains: its bed goes on up to that)
  const ways = (l: number): Way[] =>
      (tracks.get(l) ?? []).map((t) => ({ line: on(longer(t.line, BUFFER)), half: BED })),
    way = (c: StationSolidSlopeConnector): Way => ({ line: on(c.pts), half: flightWide(c) / 2 + 0.2 });
  const shapes = (l: number): Ring[] => [
    ...(slabs.get(l) ?? []).filter((s) => l >= 0 || Math.abs(areaOf(s.rings[0])) > 30).map((s) => on(s.rings[0])),
    ...(solid.av?.fills ?? []).filter((f) => f.level === l).map((f) => on(f.ring)),
  ];
  const b = new Builder(plan, scale),
    indices: number[] = [],
    floors: Floor[] = [];
  const take = (some: number[]): [number, number] => {
    const from = indices.length;
    for (const i of some) indices.push(i);
    return [from, some.length];
  };
  levels.forEach((lv, n) => {
    const own = slabs.get(lv.id) ?? [],
      through = flights.filter((c) => c.pts.some((p) => p[2] < lv.z - 0.6) && c.pts.some((p) => p[2] > lv.z - 0.7)),
      stairs = flights.filter((c) => c.pts.some((p) => Math.abs(p[2] - lv.z) < 0.8)),
      blocks = solid.rooms.filter((r) => r.level === lv.id && r.ring.length > 2).map((r) => on(r.ring));
    const isOwn = (p: P) => own.some((s) => isNear([p], s.rings[0], true, 2));
    // (a lift beside its floor belongs to it)
    const lifts = solid.connectors.flatMap((c) => {
      if (lv.id < 0 || c.kind !== 'elevator' || !c.zs.some((z) => Math.abs(z - lv.z) < 0.8) || !isOwn(c.xy)) return [];
      const [x, y] = c.xy;
      return [
        on([
          [x - 1.2, y - 1.2],
          [x + 1.2, y - 1.2],
          [x + 1.2, y + 1.2],
          [x - 1.2, y + 1.2],
        ]),
      ]; // prettier-ignore
    });
    const upTo = levels.filter((l) => l.id >= 0 && l.id <= lv.id);
    const field =
      lv.id < 0
        ? // (nothing stands between the eye and it, whatever the depth: so a little room round it is enough; a landing by itself, far off in the ground, is no place to look into)
          outline(
            g,
            [...shapes(lv.id), ...blocks],
            [...ways(lv.id), ...stairs.map(way)],
            12,
            Math.min(MARGIN, 3 - lv.z * 0.4),
            60,
          )
        : whole(
            g,
            [...upTo.flatMap((l) => shapes(l.id)), ...lifts],
            [
              ...upTo.flatMap((l) => ways(l.id)),
              ...stairs.filter((c) => c.pts.some((p) => Math.abs(p[2] - lv.z) < 0.8 && isOwn(p))).map(way),
            ],
            0.6,
            5000,
          );
    const down = stairs.filter((c) => c.pts.some((p) => p[2] < lv.z - 0.6)),
      floor = own.map((s) => ({ ...s, rings: s.rings.filter((r, k) => !k || r.length > 2) }));
    const f: Floor = {
      id: lv.id,
      z: lv.z,
      soil: Math.min(lv.z - SLAB - 0.02, Math.min(...(tracks.get(lv.id) ?? []).map((t) => t.z)) - 0.12),
      top: lv.id < 0 ? lv.z + WALL - 0.04 : lv.z - 0.06,
      solid: [0, 0],
      glass: [0, 0],
      field,
      room: null,
      near: field,
      under: levels.flatMap((l, k) =>
        k < n && (lv.id > 0 ? l.id >= 0 : down.some((c) => c.pts.some((p) => Math.abs(p[2] - l.z) < 0.8))) ? [k] : [],
      ),
    };
    if (lv.id <= 0)
      f.room = rooms(
        g,
        [...floor.map((s) => s.rings.filter((r, k) => !k || !isOpen(r, through)).map(on)), ...blocks.map((r) => [r])],
        ways(lv.id),
        stairs.map(way),
        0.12,
      );
    const walls = plan.walls(lv),
      upright = [
        ...walls.map((l) => ({ line: on(l), half: WALL_WIDE / 2 })),
        ...stairs.filter((c) => c.pts.some((p) => p[2] > lv.z + 0.6)).map(way),
      ];
    f.near = beside(
      g,
      blocks.map((r) => [r]),
      upright,
      f.room,
    );
    const part = b.floor(lv, floor, walls, tracks.get(lv.id) ?? [], f);
    [f.solid, f.glass] = [take(part.solid), take(part.glass)];
    floors.push(f);
  });
  return { vertices: b.corners.done(), indices: Uint32Array.from(indices), floors };
}

class Builder {
  readonly corners = new Corners();
  private readonly plan: Plan;
  private readonly scale: P;
  private solid: number[] = [];
  private glass: number[] = [];
  /** The floor `v` is counted from. */
  private foot = 0;
  /** Flights are the same on each of their floors: made once. */
  private readonly flights = new Map<StationSolidConnector, number[]>();
  constructor(plan: Plan, scale: P) {
    this.plan = plan;
    this.scale = scale;
  }
  private corner(p: V3, n: V3, tone: Tone, u = 0, v = (p[2] - this.foot) * 32) {
    return this.corners.add(p, this.scale, n, tone, u, v);
  }
  private quad(a: V3, b: V3, c: V3, d: V3, tone: Tone, into = this.solid) {
    let n = crossOf(plus(b, a, -1), plus(d, a, -1));
    if (length(n) <= 1e-9) n = crossOf(plus(c, b, -1), plus(a, b, -1));
    const l = length(n);
    if (l <= 1e-9) return;
    const m: V3 = [n[0] / l, n[1] / l, n[2] / l],
      i = [a, b, c, d].map((p) => this.corner(p, m, tone));
    into.push(i[0], i[1], i[2], i[0], i[2], i[3]);
  }
  private area(rings: readonly Ring[], z: number, tone: Tone) {
    const { triangles: t } = stationPolygon(rulesNow()!, rings);
    const vertices = new Map<string, number>();
    for (let i = 0; i < t.length; i += 2) {
      const x = t[i],
        y = t[i + 1],
        key = x + ',' + y;
      let index = vertices.get(key);
      if (index === undefined) {
        index = this.corner([x, y, z], [0, 0, 1], tone);
        vertices.set(key, index);
      }
      this.solid.push(index);
    }
  }
  /** Its sides, from `low` up to `high`, seen from outside. */
  private sides(rings: readonly Ring[], low: number, high: number, tone: Tone) {
    rings.forEach((ring, n) => {
      if (ring.length < 3) return;
      const r = areaOf(ring) > 0 === (n === 0) ? ring : [...ring].reverse();
      r.forEach((a, k) => {
        const b = r[(k + 1) % r.length];
        this.quad(v3(a, low), v3(b, low), v3(b, high), v3(a, high), tone);
      });
    });
  }
  /** A bar between two points, `wide` across and from `low` to `high` over them. */
  private bar(a: V3, b: V3, wide: number, low: number, high: number, side: Tone, top: Tone, more = 0) {
    const l = far(a, b);
    if (l <= 0.02) return;
    const d: V3 = [(b[0] - a[0]) / l, (b[1] - a[1]) / l, 0],
      s: V3 = [(-d[1] * wide) / 2, (d[0] * wide) / 2, 0],
      [p, q] = [plus(a, d, -more), plus(b, d, more)];
    const at = (o: V3, k: number, z: number): V3 => [o[0] + s[0] * k, o[1] + s[1] * k, o[2] + z];
    this.quad(at(p, -1, high), at(q, -1, high), at(q, 1, high), at(p, 1, high), top);
    this.quad(at(p, -1, low), at(q, -1, low), at(q, -1, high), at(p, -1, high), side);
    this.quad(at(q, 1, low), at(p, 1, low), at(p, 1, high), at(q, 1, high), side);
    this.quad(at(q, -1, low), at(q, 1, low), at(q, 1, high), at(q, -1, high), side);
    this.quad(at(p, 1, low), at(p, -1, low), at(p, -1, high), at(p, 1, high), side);
  }

  /** @param slabs those of its floor that are the station's
   *  @param f where it is looked into: what stands beside that is left out */
  floor(lv: Level, slabs: StationSolidSlab[], walls: XY[][], tracks: StationSolidTrack[], f: Floor) {
    [this.solid, this.glass, this.foot] = [[], [], lv.z];
    const { plan, scale } = this,
      { solid } = plan,
      at = (p: P) => f.field.at(p[0] * scale[0], p[1] * scale[1]),
      isIn = (p: P) => at(p) > -0.5,
      isRingIn = (r: Ring) =>
        r.length > 2 && isIn([r.reduce((s, p) => s + p[0], 0) / r.length, r.reduce((s, p) => s + p[1], 0) / r.length]);
    const isPlatform = plan.trackLevels.has(lv.id),
      tone = isPlatform ? T.platform : T.floor,
      thick = isPlatform ? plan.bedDepth(lv.id) + 0.1 : SLAB;
    for (const s of slabs) {
      this.area(s.rings, lv.z, tone);
      this.sides(s.rings, lv.z - thick, lv.z, T.side);
    }
    if (isPlatform) this.edges(lv, isIn);
    for (const l of walls)
      for (const [a, b] of pairs(l))
        if (isIn(a) && isIn(b)) this.bar(v3(a, lv.z), v3(b, lv.z), WALL_WIDE, 0, WALL, T.wall, T.top, WALL_WIDE / 2);
    for (const r of solid.rooms)
      if (r.level === lv.id && isRingIn(r.ring)) {
        this.sides([r.ring], lv.z, lv.z + WALL - 0.1, T.room);
        this.area([r.ring], lv.z + WALL - 0.1, T.roof);
      }
    for (const p of solid.av?.pillars ?? [])
      if (p.level === lv.id && isRingIn(p.ring)) {
        this.sides([p.ring], lv.z, lv.z + WALL, T.pillar);
        this.area([p.ring], lv.z + WALL, T.top);
      }
    for (const t of tracks) {
      this.track(t);
      this.bed(longer(t.line, BUFFER), f.soil);
    }
    for (const w of solid.walls) if (w.kind === 'rail' && w.level === lv.id) this.railing(w.line, lv.z, isIn);
    for (const c of solid.connectors) {
      if (c.kind === 'elevator') {
        if (isIn(c.xy) && c.zs.some((z) => Math.abs(z - lv.z) < 0.8)) this.lift(c.xy, lv.z);
        continue;
      }
      if (!c.pts.length) continue;
      const [lo, hi] = [Math.min(...c.pts.map((p) => p[2])), Math.max(...c.pts.map((p) => p[2]))];
      if (lo - 0.6 >= lv.z || hi + 0.6 <= lv.z || !c.pts.every((p) => at(p) > 0.3)) continue;
      // (the floor goes on under the stairs up)
      if (lo > lv.z - 0.6)
        this.bed(
          c.pts.map((p) => [p[0], p[1]]),
          lv.z - 0.03,
          flightWide(c) / 2 + 0.6,
          tone,
        );
      let own = this.flights.get(c);
      if (!own) {
        const was = this.solid;
        this.solid = [];
        this.flight(c);
        this.flights.set(c, (own = this.solid));
        this.solid = was;
      }
      for (const i of own) this.solid.push(i);
    }
    this.banks(f);
    return { solid: this.solid, glass: this.glass };
  }
  /** Where the ground beside a floor ends: upright, from under the floor to its top. */
  private banks(f: Floor) {
    for (const e of f.room?.edge() ?? []) {
      if (f.field.at(e.a[0], e.a[1]) <= 0 && f.field.at(e.b[0], e.b[1]) <= 0) continue;
      const at = [
        [e.a, e.na],
        [e.b, e.nb],
      ].flatMap(([p, n]) =>
        [f.soil, f.top].map((z) =>
          this.corner([p[0] / this.scale[0], p[1] / this.scale[1], z], [n[0], n[1], 0], T.wall),
        ),
      );
      this.solid.push(at[0], at[2], at[3], at[0], at[3], at[1]);
    }
  }
  /** The ground along a line. */
  private bed(line: readonly XY[], z: number, half = BED + 0.2, tone = T.soil) {
    for (const [a, b] of pairs(line)) {
      const l = far(a, b);
      if (l <= 0.02) continue;
      const d = [((b[0] - a[0]) / l) * half, ((b[1] - a[1]) / l) * half],
        p = [a[0] - d[0] * 0.4, a[1] - d[1] * 0.4],
        q = [b[0] + d[0] * 0.4, b[1] + d[1] * 0.4];
      this.quad(
        [p[0] + d[1], p[1] - d[0], z],
        [q[0] + d[1], q[1] - d[0], z],
        [q[0] - d[1], q[1] + d[0], z],
        [p[0] - d[1], p[1] + d[0], z],
        tone,
      );
    }
  }
  /** The white line along the platforms' edges. */
  private edges(lv: Level, isIn: (p: P) => boolean) {
    for (const run of this.plan.platformEdges(lv.id))
      for (const [a, b] of pairs(run)) {
        const l = far(a, b);
        if (l < 0.3 || !isIn(a)) continue;
        const f = [(b[0] - a[0]) / l, (b[1] - a[1]) / l],
          m = [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2];
        // (against the clock the floor is on its left; not all outlines go round that way)
        const k = [1, -1].find((s) => this.plan.isOnFloor(lv.id, m[0] - f[1] * s, m[1] + f[0] * s));
        if (!k) continue;
        const at = (p: P, by: number): V3 => [p[0] - f[1] * k * by, p[1] + f[0] * k * by, lv.z + 0.02],
          [p, q] = k > 0 ? [a, b] : [b, a];
        this.quad(at(p, 0.85), at(q, 0.85), at(q, 1.03), at(p, 1.03), T.line);
      }
  }
  private track(t: StationSolidTrack) {
    const half = 1.6,
      over = (512 * half) / 0.7175,
      z = t.z + 0.1;
    let along = 0;
    for (const [a, b] of pairs(t.line)) {
      const l = far(a, b);
      if (l <= 0.02) continue;
      const s = [(-(b[1] - a[1]) / l) * half, ((b[0] - a[0]) / l) * half];
      const at = (p: P, k: number, d: number) =>
        this.corner([p[0] + s[0] * k, p[1] + s[1] * k, z], [0, 0, 1], T.track, d * 32, over * k);
      const i = [at(a, -1, along), at(b, -1, along + l), at(b, 1, along + l), at(a, 1, along)];
      this.solid.push(i[0], i[1], i[2], i[0], i[2], i[3]);
      along += l;
      // (as many sleepers as fit into the numbers)
      if (along > 900) along = 0;
    }
  }
  private railing(line: readonly XY[], z: number, isIn: (p: P) => boolean) {
    for (const [a, b] of pairs(line)) {
      if (far(a, b) <= 0.02 || !isIn(a) || !isIn(b)) continue;
      this.quad(v3(a, z), v3(b, z), v3(b, z + RAILING), v3(a, z + RAILING), T.pane, this.glass);
      this.bar(v3(a, z), v3(b, z), 0.07, RAILING, RAILING + 0.06, T.post, T.post);
    }
  }
  private lift(p: P, z: number) {
    const r = 1.05,
      high = 2.4,
      c = [
        [-r, -r],
        [r, -r],
        [r, r],
        [-r, r],
      ].map((d): XY => [p[0] + d[0], p[1] + d[1]]); // prettier-ignore
    this.area([c], z + 0.03, T.riser);
    c.forEach((a, k) => {
      const b = c[(k + 1) % 4],
        d = [((p[0] - a[0]) / far(p, a)) * 0.1, ((p[1] - a[1]) / far(p, a)) * 0.1];
      this.quad(v3(a, z), v3(b, z), v3(b, z + high), v3(a, z + high), T.pane, this.glass);
      this.bar(v3(a, z), v3(b, z), 0.14, high, high + 0.12, T.post, T.post, 0.07);
      this.bar([a[0] - d[0], a[1] - d[1], z], [a[0] + d[0], a[1] + d[1], z], 0.2, 0, high, T.post, T.post);
    });
  }
  private flight(c: StationSolidSlopeConnector) {
    const [a, b] = [c.pts[0], c.pts[c.pts.length - 1]],
      rise = Math.max(1e-3, Math.abs(b[2] - a[2])),
      was = this.foot,
      wide = flightWide(c);
    this.foot = Math.min(a[2], b[2]);
    for (const [p, q] of pairs(c.pts)) {
      const up = Math.abs(q[2] - p[2]);
      if (length(plus(q, p, -1)) < 0.05) continue;
      if (c.kind === 'escalator' && up > 0.05) this.escalator(p, q, c.dir);
      else if (c.kind === 'stairs' && up > 0.05)
        this.stairs(p, q, wide, ((c.steps ?? Math.trunc(rise / 0.17)) * up) / rise);
      else this.ramp(p, q, wide);
    }
    this.foot = was;
  }
  private ramp(p: V3, q: V3, wide: number) {
    const l = far(p, q);
    if (l <= 0.02) return;
    const s = [((-(q[1] - p[1]) / l) * wide) / 2, (((q[0] - p[0]) / l) * wide) / 2],
      at = (o: V3, k: number, z: number): V3 => [o[0] + s[0] * k, o[1] + s[1] * k, o[2] + z];
    this.quad(at(p, -1, 0.03), at(q, -1, 0.03), at(q, 1, 0.03), at(p, 1, 0.03), T.step);
    this.quad(at(p, -1, -0.35), at(q, -1, -0.35), at(q, -1, 0.03), at(p, -1, 0.03), T.side);
    this.quad(at(q, 1, -0.35), at(p, 1, -0.35), at(p, 1, 0.03), at(q, 1, 0.03), T.side);
  }
  private stairs(p: V3, q: V3, wide: number, steps: number) {
    const [lo, hi] = q[2] >= p[2] ? [p, q] : [q, p],
      len = far(lo, hi),
      fall = hi[2] - lo[2];
    if (len <= 0.2) return;
    const n = Math.max(2, Math.min(Math.round(steps), 40, Math.trunc(len / 0.26))),
      run = [hi[0] - lo[0], hi[1] - lo[1]],
      s = [((-run[1] / len) * wide) / 2, ((run[0] / len) * wide) / 2],
      thick = Math.min(0.4, fall / 2);
    const at = (f: number, z: number, k: number): V3 => [
      lo[0] + run[0] * f + s[0] * k,
      lo[1] + run[1] * f + s[1] * k,
      z,
    ];
    for (let k = 0; k < n; k++) {
      const [f0, f1] = [k / n, (k + 1) / n],
        z0 = lo[2] + fall * f0,
        z1 = lo[2] + fall * f1 + (k === n - 1 ? 0.01 : 0);
      this.quad(at(f0, z0, 1), at(f0, z0, -1), at(f0, z1, -1), at(f0, z1, 1), T.riser);
      this.quad(at(f0, z1, -1), at(f1, z1, -1), at(f1, z1, 1), at(f0, z1, 1), T.step);
    }
    // Its cheeks: a hand higher than the steps.
    const out = 1 + 0.16 / wide,
      inner = out - 0.24 / wide,
      up = 0.22;
    for (const k of [-1, 1]) {
      const a0 = at(0, lo[2] - 0.05, out * k),
        b0 = at(1, hi[2] - thick, out * k),
        a1 = at(0, lo[2] + up, out * k),
        b1 = at(1, hi[2] + up, out * k),
        [a2, b2] = [at(0, lo[2] + up, inner * k), at(1, hi[2] + up, inner * k)],
        [a3, b3] = [at(0, lo[2], inner * k), at(1, hi[2], inner * k)];
      for (const [e, f, g, h] of [
        [a0, b0, b1, a1],
        [a1, b1, b2, a2],
        [b2, a2, a3, b3],
      ])
        k < 0 ? this.quad(e, f, g, h, T.side) : this.quad(f, e, h, g, T.side);
    }
    this.quad(
      at(1, hi[2] - thick, -1),
      at(0, lo[2] - 0.05, -1),
      at(0, lo[2] - 0.05, 1),
      at(1, hi[2] - thick, 1),
      T.side,
    );
  }
  private escalator(p: V3, q: V3, dir?: string) {
    const [lo, hi] = q[2] >= p[2] ? [p, q] : [q, p],
      len = far(lo, hi),
      way = plus(hi, lo, -1),
      l = length(way);
    if (len <= 0.2) return;
    const f: V3 = [way[0] / l, way[1] / l, way[2] / l],
      side = [-way[1] / len, way[0] / len],
      half = 0.52,
      at = (o: V3, by: number, z: number): V3 => [o[0] + side[0] * by, o[1] + side[1] * by, o[2] + z];
    this.quad(at(lo, -half, 0.1), at(hi, -half, 0.1), at(hi, half, 0.1), at(lo, half, 0.1), T.belt);
    // Arrows the way it runs.
    if (dir) {
      const s = dir === 'up' ? 1 : -1,
        from = s > 0 ? lo : hi,
        go: V3 = [f[0] * s, f[1] * s, f[2] * s],
        w = 0.36 * s;
      for (let k = 0; k < Math.trunc((l - 0.4) / 1.5); k++) {
        const tip = (back: number, by: number) => at(plus(from, go, k * 1.5 + 1.2 - back), by, 0.13);
        this.quad(tip(0.64, -w), tip(0.24, 0), tip(0, 0), tip(0.4, -w), T.arrow);
        this.quad(tip(0.24, 0), tip(0.64, w), tip(0.4, w), tip(0, 0), T.arrow);
      }
    }
    for (const k of [-1, 1]) {
      const [i, o] = [half * k, (half + 0.16) * k],
        [low, top] = [-0.75, 0.95],
        [a, b] = k < 0 ? [lo, hi] : [hi, lo];
      this.quad(at(a, o, low), at(b, o, low), at(b, o, top), at(a, o, top), T.side);
      this.quad(at(b, i, 0), at(a, i, 0), at(a, i, top), at(b, i, top), T.side);
      const [r, t] = k < 0 ? [o, i] : [i, o];
      this.quad(at(lo, r, top), at(hi, r, top), at(hi, t, top), at(lo, t, top), T.rail);
      for (const [e, n] of [
        [lo, -1],
        [hi, 1],
      ] as const) {
        const [c, d] = k * n > 0 ? [i, o] : [o, i];
        this.quad(at(e, d, low), at(e, c, low), at(e, c, top), at(e, d, top), T.side);
      }
    }
  }
}
