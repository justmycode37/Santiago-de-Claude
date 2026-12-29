// The tracks of a station, to tell which of its levels a vehicle is on, after the iPhone's LevelRails.swift: two stations lie one below the other at Zürich HB.
// Places are metres round the station, heights metres over its level 0.
import { distance } from './plan.ts';
import type { P } from './field.ts';

export interface Rail {
  line: P[];
  up: number;
  floor: number;
}
type Boxed = Rail & { low: P; high: P };
/** Metres a vehicle may be beside its track, and over or under it. */
export const BESIDE = 4,
  OVER = 6;
const boxed = (r: Rail): Boxed => {
  const x = r.line.map((p) => p[0]),
    y = r.line.map((p) => p[1]);
  return {
    ...r,
    low: [Math.min(...x) - BESIDE, Math.min(...y) - BESIDE],
    high: [Math.max(...x) + BESIDE, Math.max(...y) + BESIDE],
  };
};
const away = (r: Rail, p: P) => {
  let d = Infinity;
  for (let i = 1; i < r.line.length; i++) d = Math.min(d, distance(p, r.line[i - 1], r.line[i]));
  return d;
};
const isIn = (r: Boxed, p: P) => p[0] > r.low[0] && p[1] > r.low[1] && p[0] < r.high[0] && p[1] < r.high[1];
const smooth = (t: number) => t * t * (3 - 2 * t);

/** From where a track ends straight on to where the land is closed again: the station's plan ends before its pit does. */
export function leadOut(rails: readonly Rail[], isOpen: (floor: number, p: P) => boolean): Rail[] {
  return rails.flatMap((r) =>
    [
      [r.line[0], r.line[1]],
      [r.line.at(-1)!, r.line.at(-2)!],
    ].flatMap(([end, before]) => {
      const l = Math.hypot(end[0] - before[0], end[1] - before[1]);
      if (!l || !isOpen(r.floor, end)) return [];
      const at = (d: number): P => [end[0] + ((end[0] - before[0]) / l) * d, end[1] + ((end[1] - before[1]) / l) * d];
      for (let d = 5; d <= 200; d += 5)
        if (!isOpen(r.floor, at(d))) return [{ line: [end, at(d)], up: r.up, floor: r.floor }];
      return [];
    }),
  );
}

export class Rails {
  private readonly rails: Boxed[];
  private readonly all: Boxed[];
  constructor(rails: readonly Rail[], onward: readonly Rail[]) {
    this.rails = rails.map(boxed);
    this.all = [...this.rails, ...onward.map(boxed)];
  }
  /** The track nearest to a place in or before the station, as far as `reach` metres away, and how far that is. */
  nearest(p: P, up: number, isOne: (floor: number) => boolean, reach: number) {
    let best: { cost: number; floor: number; up: number; away: number } | null = null;
    for (const r of this.all) {
      if (!isOne(r.floor) || Math.abs(up - r.up) >= OVER * 2) continue;
      // (of two stations one below the other it is the one as high)
      const high = Math.abs(up - r.up) * 2,
        least = Math.hypot(
          Math.max(r.low[0] - p[0], p[0] - r.high[0], 0),
          Math.max(r.low[1] - p[1], p[1] - r.high[1], 0),
        );
      if (least >= reach || least + high >= (best?.cost ?? Infinity)) continue;
      const d = away(r, p);
      if (d < reach && d + high < (best?.cost ?? Infinity))
        best = { cost: d + high, floor: r.floor, up: r.up, away: d };
    }
    return best;
  }
  /** The track a vehicle is on: the nearest, and of two one above the other the one nearer to its height. */
  rail(p: P, up: number): { floor: number; up: number } | null {
    let best: { cost: number; floor: number; up: number } | null = null;
    for (const r of this.rails) {
      if (!isIn(r, p) || Math.abs(up - r.up) >= OVER) continue;
      const d = away(r, p),
        cost = d + Math.abs(up - r.up) / 2;
      if (d < BESIDE && cost < (best?.cost ?? Infinity)) best = { cost, floor: r.floor, up: r.up };
    }
    return best;
  }
  /** The same on the flat map, where only the place is known, and whether that is in a tunnel. */
  floor(p: P, isOn: (floor: number) => boolean): number | null {
    let best: { away: number; floor: number } | null = null;
    for (const r of this.rails) {
      if (!isOn(r.floor) || !isIn(r, p)) continue;
      const d = away(r, p);
      if (d < Math.min(BESIDE, best?.away ?? Infinity)) best = { away: d, floor: r.floor };
    }
    return best?.floor ?? null;
  }
}

/** What a sight needs of the station (`Scene`), and where the eye is: metres round the station, and over its level 0; null: the map lies flat. */
export interface Sighted {
  rails: Rails;
  floors: readonly {
    id: number;
    z: number;
    top: number;
    at(x: number, y: number): number;
    holds(x: number, y: number): boolean;
  }[];
}
export interface Part {
  a: readonly [number, number, number];
  b: readonly [number, number, number];
}
/** How a part of a vehicle is seen: how much of it is there, whether it is as clear as above the ground, and how high its ends are. */
export type Seen = { there: number; clear: boolean; za: number; zb: number };
/** Metres over which a train comes from its own height to that of the level's track. */
const RAMP = 100;

/** What of the vehicles is seen while one looks at a level: those on it stand on its tracks, those on the others are not in the way. */
export class Sight {
  private readonly s: Sighted;
  readonly floor: number;
  private readonly eye: readonly [number, number, number] | null;
  constructor(s: Sighted, floor: number, eye: readonly [number, number, number] | null) {
    [this.s, this.floor, this.eye] = [s, floor, eye];
  }
  private get f() {
    return this.s.floors[this.floor];
  }
  /** Whether it is between the eye and the level: a tram on the street before a pit. */
  before(x: number, y: number, up: number): boolean {
    const { f, eye } = this;
    if (!eye || up <= f.top + 0.1 || eye[2] <= up + 0.1) return false;
    const k = (eye[2] - f.top) / (eye[2] - up);
    return f.holds(eye[0] + (x - eye[0]) * k, eye[1] + (y - eye[1]) * k);
  }
  /** Whether something at a place, that high, is there to be seen. */
  sees(x: number, y: number, up: number): boolean {
    if (!this.f.holds(x, y)) return !this.before(x, y, up);
    const r = this.s.rails.rail([x, y], up);
    return r ? r.floor === this.floor : Math.abs(up - this.f.z) < 1.5;
  }
  /** The same on the flat map, by whether it is in a tunnel. */
  seesFlat(x: number, y: number, isUnder: boolean): boolean {
    if (!this.f.holds(x, y)) return true;
    const on = this.s.rails.floor([x, y], (n) => this.s.floors[n].id < 0 === isUnder);
    return on === null ? !isUnder && this.f.id === 0 : on === this.floor;
  }
  /** Whether what stands on the land there has to go: the land is open there, or it is between the eye and the level. */
  hides(x: number, y: number, land: number): boolean {
    return this.f.holds(x, y) || this.before(x, y, land);
  }
  /** The parts of a vehicle that are seen; null: this one is not touched at all. A train is on one level with all of it: on this one it stays whole, on the level's tracks in here and from there on in its own
   *  tunnel. One on another level goes where this one is open. */
  parts(all: readonly Part[]): (Seen | null)[] | null {
    const { floors, rails } = this.s,
      { f } = this;
    const mid = all.map(({ a, b }) => [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2, (a[2] + b[2]) / 2] as const),
      isIn = mid.map((p) => f.holds(p[0], p[1])),
      votes = new Map<number, number>();
    mid.forEach((p, i) => {
      const r = isIn[i] && rails.rail(p, p[2]);
      if (r) votes.set(r.floor, (votes.get(r.floor) ?? 0) + 1);
    });
    let rail: number | null = [...votes].sort((a, b) => b[1] - a[1] || a[0] - b[0])[0]?.[0] ?? null;
    if (rail === null && f.id < 0) {
      // (one that is under the ground and only comes, or has nearly left, is on the level of the track it goes to)
      let best = Infinity;
      for (const { a, b } of all)
        for (const e of [a, b])
          if (e[2] < -3) {
            const n = rails.nearest(e, e[2], (k) => floors[k].id < 0, RAMP + BESIDE);
            if (n && n.away < best) [best, rail] = [n.away, n.floor];
          }
    }
    const asIs = (i: number): Seen => ({ there: 1, clear: false, za: all[i].a[2], zb: all[i].b[2] });
    if (rail === null && !isIn.includes(true)) {
      const cut = mid.map((p) => this.before(...p));
      return cut.includes(true) ? all.map((_, i) => (cut[i] ? null : asIs(i))) : null;
    }
    // (a tram over the square has no track among the station's: that goes by its height)
    const on = rail ?? (Math.abs(mid[isIn.indexOf(true)][2] - f.z) < 1.5 ? this.floor : -1);
    if (on !== this.floor)
      return all.map((_, i) =>
        isIn[i] || this.before(...mid[i])
          ? null
          : // (softly: at the edge there is none of it)
            { ...asIs(i), there: Math.min(1, Math.max(0, -f.at(mid[i][0], mid[i][1]) / 6)) },
      );
    // (each end by itself, and only by where it is: two parts that meet are as high there, and nothing jumps as it goes)
    const lifted = (v: readonly [number, number, number]) => {
      const r = rail === null ? null : rails.nearest(v, v[2], (k) => k === rail, RAMP + BESIDE);
      return r ? v[2] + (r.up - v[2]) * (1 - smooth(Math.max(0, r.away - BESIDE) / RAMP)) : v[2];
    };
    return all.map(({ a, b }) => ({ there: 1, clear: true, za: lifted(a), zb: lifted(b) }));
  }
}
