// What the levels on the map need of a station's model, pure geometry in the model's metres, after the iPhone's StationPlan.swift: its floors, the tracks on each, the walls with their doorways,
// and which floors one can look at.
import { inRing, segDist, SegmentGrid, type XY } from '../../geom2d.ts';
import { stationArchitecture, type StationStorey } from '../../station-architecture.ts';
import { rulesNow } from '../../rules.ts';
import { z } from '../../station-route.ts';
import type { P, Ring } from './field.ts';

/** A floor with the number it has on the platforms' signs and in the timetable. */
export type Level = StationLevel & { number: number };
export const numbered = (levels: readonly StationLevel[]): Level[] =>
  levels.map((l) => ({ ...l, number: l.number ?? l.id }));

/** The floors one can look at, the lowest first. None: there is nothing to choose, and no button. */
export const offered = (solid: StationSolid): Level[] =>
  numbered(solid.levels).filter((l) => solid.offered.includes(l.id));

const BED = 1.1;
const grid = (lines: readonly Ring[]) => {
  const g = new SegmentGrid(6);
  for (const l of lines) g.addLine(l);
  return g;
};
const isNear = (g: SegmentGrid, x: number, y: number, r: number) => g.near(x, y, r, (i) => g.dist(i, x, y) < r);

export class Plan {
  private readonly architecture: Map<number, StationStorey>;
  readonly model: StationModel;
  readonly solid: StationSolid;
  /** The lowest first. */
  readonly levels: Level[];
  /** Those trains stop at. */
  readonly trackLevels: Set<number>;
  private readonly tracksOn = new Map<number, SegmentGrid>();
  constructor(model: StationModel, solid: StationSolid) {
    this.model = model;
    this.solid = solid;
    this.levels = numbered(solid.levels);
    this.trackLevels = new Set(solid.tracks.filter((t) => t.kind !== 'tram').map((t) => t.level));
    const all = () => true;
    this.architecture = stationArchitecture(
      rulesNow()!,
      model,
      solid,
      [],
      'levels',
      (id) => z(solid, id),
      all,
      all,
      all,
    );
  }
  bedDepth(level: number): number {
    return this.solid.trackBedDepths?.[Math.round(level)] ?? BED;
  }
  slabs(level: number): StationSolidSlab[] {
    return this.solid.slabs.filter((s) => s.level === level && s.rings.length);
  }
  tracks(level: number): SegmentGrid {
    return (
      this.tracksOn.get(level) ??
      this.tracksOn.set(level, grid(this.solid.tracks.filter((t) => t.level === level).map((t) => t.line))).get(level)!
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
  /** Shared with the eye-height view, including all measured doors and passage heights. */
  walls(lv: Level): XY[][] {
    return this.architecture.get(lv.id)!.walls;
  }
  /** The edges of the platforms, where the white line goes along. */
  platformEdges(level: number): XY[][] {
    const near = this.tracks(level);
    return this.edgeRuns(level, (x, y) => isNear(near, x, y, 3.2));
  }
}
export const distance = (p: P, a: P, b: P) => segDist(p[0], p[1], a[0], a[1], b[0], b[1]);
