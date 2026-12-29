// What the levels on the map need of a station's model, pure geometry in the model's metres, after the iPhone's StationPlan.swift: its floors, the tracks on each, the walls with their doorways,
// and which floors one can look at.
import { inRing, segDist, SegmentGrid, type XY } from '../../geom2d.ts';
import { withDoors, type Crossing } from '../../station-walls.ts';
import { areaOf, type P, type Ring } from './field.ts';

/** A floor with the number it has on the platforms' signs and in the timetable (`LEVEL_NUMBERS`). */
export type Level = StationLevel & { number: number };
type Track = StationSolidTrack & { line: XY[] };

/** A level has one number in the whole app: the one of OpenStreetMap, which the journey planner's platforms and steps have too. The models count the floors they are built of; here is what those are
 *  called that have another number. The same as the iPhone's LevelNumbers.swift. */
export const LEVEL_NUMBERS: Record<string, Record<number, number>> = {
  // Löwenstrasse, Museumstrasse; the SZU's platforms, on the second level down as the passages are
  zurich: { [-5]: -4, [-4]: -3, [-3]: -2 },
  burgdorf: { [-2]: -1 },
  'interlaken-west': { [-2]: -1 },
  langenthal: { [-3]: -1, [-2]: -1 },
  // (nobody numbers the galleries under the hill: they go on from there)
  lugano: { [-4]: -3, [-3]: -2, [-2]: -1 },
};
export const numbered = (key: string, levels: readonly StationLevel[]): Level[] =>
  [...levels].sort((a, b) => a.id - b.id).map((l) => ({ ...l, number: LEVEL_NUMBERS[key]?.[l.id] ?? l.id }));

/** Stations that have a plan but no model, and whose floors' heights are known all the same: of the street above the sea, and of each floor over it, metres.
 *  (Zürich Flughafen: docs/station3d-solid.md. Some of its lifts and stairs end on −3, which is the same floor: a hand lower, so that a height still says which level it is.) */
export const MEASURED: Record<string, { street: number; floors: Record<number, number> }> = {
  'rail-8503016': { street: 430.5, floors: { [-3]: -17.6, [-2]: -17.5, [-1]: -6, 0: 0, 0.5: 2.2, 1: 4.5, 2: 9 } },
};
/** A plan at its true heights, with the platforms its labels name. All else stays as it is. */
export function placed(model: StationModel, solid: StationSolid): { model: StationModel; solid: StationSolid } {
  const own = MEASURED[solid.key];
  if (!own) return { model, solid };
  const uic = solid.key.slice(5),
    nearest = (z: number) => solid.levels.reduce((a, b) => (Math.abs(b.z - z) < Math.abs(a.z - z) ? b : a));
  const stops: StationStop[] = model.stops.length
    ? model.stops
    : solid.labels
        .filter((l) => l.kind === 'platform')
        .map((l) => ({
          uic,
          ref: l.text,
          mode: 'train',
          name: solid.name,
          level: nearest(l.z).id,
          xy: [l.x, l.y],
          node: -1,
          nodes: [],
        }));
  const known = solid.levels
    .filter((l) => own.floors[l.id] !== undefined)
    .map((l) => ({ was: l.z, is: own.floors[l.id] }))
    .sort((a, b) => a.was - b.was);
  const z = (v: number) => {
    const n = known.findIndex((k) => k.was >= v);
    if (n <= 0) return n ? known.at(-1)!.is + v - known.at(-1)!.was : known[0].is + v - known[0].was;
    const [a, b] = [known[n - 1], known[n]];
    return a.is + ((b.is - a.is) * (v - a.was)) / (b.was - a.was);
  };
  const up = <T extends { z: number }>(some: T[]) => some.map((s) => ({ ...s, z: z(s.z) }));
  return {
    model: { ...model, stops, levels: up(model.levels) },
    solid: {
      ...solid,
      levels: up(solid.levels),
      slabs: up(solid.slabs),
      walls: up(solid.walls),
      rooms: up(solid.rooms),
      labels: up(solid.labels),
      // (a track lies so far under its platforms in every plan)
      tracks: solid.tracks.map((t) => ((deep) => ({ ...t, z: z(t.z + deep) - deep }))(t.kind === 'tram' ? 0 : 1.1)),
      connectors: solid.connectors.map((c) =>
        c.kind === 'elevator'
          ? { ...c, zs: c.zs.map(z) }
          : { ...c, pts: c.pts.map(([x, y, h]): StationSolidXYZ => [x, y, z(h)]) },
      ),
    },
  };
}

/** Smaller than this a floor is no place to look at, square metres. */
const LEAST = 60;
/** The floors one can look at, the lowest first: those the model has a floor of. Fewer than two: there is nothing to choose, and no button. */
export function offered(solid: StationSolid): Level[] {
  const some = numbered(solid.key, solid.levels).filter(
    (l) =>
      solid.slabs.reduce((s, b) => s + (b.level === l.id && b.rings.length ? Math.abs(areaOf(b.rings[0])) : 0), 0) >=
      LEAST,
  );
  return some.length > 1 ? some : [];
}

/** Metres of a height between two floors, or beyond them. */
export function heightOf(levels: readonly StationLevel[], l: number): number {
  const n = levels.findIndex((x) => x.id >= l);
  if (n < 0) return levels.at(-1)?.z ?? 0;
  if (!n || levels[n].id === l) return levels[n].z;
  const [a, b] = [levels[n - 1], levels[n]];
  return a.z + ((b.z - a.z) * (l - a.id)) / (b.id - a.id);
}

const DOOR_M = 1.8,
  ROOM_MAX = 3.4,
  SLAB = 0.4,
  TRACK_SLAB = 1.2,
  BED = 1.1;
const grid = (lines: readonly Ring[]) => {
  const g = new SegmentGrid(6);
  for (const l of lines) g.addLine(l);
  return g;
};
const isNear = (g: SegmentGrid, x: number, y: number, r: number) => g.near(x, y, r, (i) => g.dist(i, x, y) < r);

export class Plan {
  readonly model: StationModel;
  readonly solid: StationSolid;
  /** The lowest first. */
  readonly levels: Level[];
  /** Those trains stop at. */
  readonly trackLevels: Set<number>;
  private readonly bedLevels: Map<number, number>;
  private readonly tracksOn = new Map<number, SegmentGrid>();
  constructor(model: StationModel, solid: StationSolid) {
    this.model = model;
    this.solid = solid;
    this.levels = numbered(solid.key, solid.levels);
    this.bedLevels = new Map(this.levels.map((l) => [Math.round((l.z - this.bedDepth(l.id)) * 100), l.id]));
    this.trackLevels = new Set(solid.tracks.filter((t) => t.kind !== 'tram').map((t) => this.trackLevel(t)));
  }
  bedDepth(level: number): number {
    return this.solid.trackBedDepths?.[Math.round(level)] ?? BED;
  }
  levelAt(z: number): number {
    return this.levels.reduce((a, b) => (Math.abs(b.z - z) < Math.abs(a.z - z) ? b : a), this.levels[0])?.id ?? 0;
  }
  trackLevel(t: StationSolidTrack): number {
    return t.kind === 'tram'
      ? this.levelAt(t.z)
      : (this.bedLevels.get(Math.round(t.z * 100)) ?? this.levelAt(t.z + BED));
  }
  slabs(level: number): StationSolidSlab[] {
    return this.solid.slabs.filter((s) => s.level === level && s.rings.length);
  }
  tracks(level: number): SegmentGrid {
    return (
      this.tracksOn.get(level) ??
      this.tracksOn
        .set(level, grid((this.solid.tracks as Track[]).filter((t) => this.trackLevel(t) === level).map((t) => t.line)))
        .get(level)!
    );
  }
  isOnFloor(level: number, x: number, y: number): boolean {
    return this.slabs(level).some((s) => inRing(x, y, s.rings[0]));
  }
  /** Pieces of the floors' edges, about 2 m each, for which a test holds. */
  edgeRuns(level: number, test: (x: number, y: number) => boolean): XY[][] {
    const out: XY[][] = [];
    for (const { rings } of this.slabs(level)) {
      let run: XY[] = [];
      const flush = () => (run.length > 1 && out.push(run), (run = []));
      rings[0].forEach((a, k, r) => {
        const b = r[(k + 1) % r.length],
          l = Math.hypot(b[0] - a[0], b[1] - a[1]);
        if (l < 0.05) return;
        const n = Math.max(1, Math.ceil(l / 2)),
          at = (f: number): XY => [a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f];
        for (let j = 0; j < n; j++)
          if (test(...at((j + 0.5) / n))) {
            if (!run.length) run.push(at(j / n));
            run.push(at((j + 1) / n));
          } else flush();
      });
      flush();
    }
    return out;
  }
  /** How high the walls of a floor are looked at for what passes through them. */
  private roomHeight(lv: Level): number {
    const pts: XY[] = [];
    for (const { rings } of this.slabs(lv.id)) {
      const r = rings[0],
        [x0, x1] = [Math.min(...r.map((p) => p[0])), Math.max(...r.map((p) => p[0]))],
        [y0, y1] = [Math.min(...r.map((p) => p[1])), Math.max(...r.map((p) => p[1]))],
        step = Math.max(4, Math.sqrt(((x1 - x0) * (y1 - y0)) / 60));
      for (let x = x0 + step / 2; x < x1; x += step)
        for (let y = y0 + step / 2; y < y1; y += step) if (inRing(x, y, r)) pts.push([x, y]);
    }
    const up =
      pts.length &&
      this.levels.find((l) => {
        if (l.id <= lv.id) return false;
        const over = this.slabs(l.id);
        return pts.filter(([x, y]) => over.some((s) => inRing(x, y, s.rings[0]))).length >= Math.max(1, pts.length / 6);
      });
    if (!up) return Math.min(ROOM_MAX, 2.4);
    const room = up.z - lv.z - (this.trackLevels.has(up.id) ? TRACK_SLAB : SLAB) - 0.05;
    return Math.min(ROOM_MAX, room > 0.5 ? room : 2.4);
  }
  /** The ways, stairs and escalators through a floor's height band: walls open where they pass. */
  private crossings(lv: Level): Crossing[] {
    const out: Crossing[] = [],
      z0 = lv.z - 0.5,
      z1 = lv.z + this.roomHeight(lv),
      z = (l: number) => heightOf(this.levels, l);
    const clip = (a: P, za: number, b: P, zb: number, gap: number) => {
      let t0 = 0,
        t1 = 1;
      if (Math.abs(zb - za) > 1e-6) {
        const ta = (z0 - za) / (zb - za),
          tb = (z1 - za) / (zb - za);
        [t0, t1] = [Math.max(0, Math.min(ta, tb)), Math.min(1, Math.max(ta, tb))];
      } else if (za < z0 || za > z1) return;
      const at = (t: number): XY => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
      if (t1 > t0) out.push([...at(t0), ...at(t1), gap]);
    };
    const { nodes, edges } = this.model.graph;
    for (const e of edges) {
      const [a, b] = [nodes[e.a], nodes[e.b]];
      if (e.inferred || !a || !b) continue;
      const [da, db] = [a[2] - lv.id, b[2] - lv.id];
      if (Math.abs(da) <= 1.2 || Math.abs(db) <= 1.2 || da * db <= 0) clip(a, z(a[2]), b, z(b[2]), DOOR_M);
    }
    for (const c of this.solid.connectors)
      if (c.kind !== 'elevator')
        for (let k = 1; k < c.pts.length; k++)
          clip(c.pts[k - 1], c.pts[k - 1][2], c.pts[k], c.pts[k][2], Math.max(DOOR_M, (c.width || 1.5) + 0.8));
    return out;
  }
  /** The walls of a floor with their doorways. */
  walls(lv: Level): XY[][] {
    const { walls, av } = this.solid,
      lines = walls.filter((w) => w.kind === 'wall' && w.level === lv.id).map((w) => w.line);
    if (lv.id < 0) {
      const inside = (av?.walls ?? []).filter((w) => w.level === lv.id).map((w) => w.line),
        known = grid(inside);
      lines.push(
        ...inside,
        ...this.edgeRuns(lv.id, (x, y) => !(isNear(known, x, y, 1.8) || isNear(this.tracks(lv.id), x, y, 4.5))),
      );
    } else lines.push(...walls.filter((w) => w.kind === 'edge' && w.level === lv.id).map((w) => w.line));
    return withDoors(lines, this.crossings(lv)).filter((l) => l.length > 1);
  }
  /** The edges of the platforms, where the white line goes along. */
  platformEdges(level: number): XY[][] {
    const near = this.tracks(level);
    return this.edgeRuns(level, (x, y) => isNear(near, x, y, 3.2));
  }
}
export const distance = (p: P, a: P, b: P) => segDist(p[0], p[1], a[0], a[1], b[0], b[1]);
