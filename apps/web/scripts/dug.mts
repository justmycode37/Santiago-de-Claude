// Quays, retaining walls and the mouths of tunnels and underpasses for the website's 3D map: from the files the iPhone's app carries
// (apps/ios/scripts/make-shores.py, make-walls.py, make-tunnels.py say what is in them) into small tiles (docs/map-terrain.md).
import zlib from 'node:zlib';
import { distM, kxAt, M_PER_DEG, tileKey } from '../src/geo.ts';
import { CELL_Z, DUG_Z, type DugCell, type DugFront, type DugWall } from '../src/dug.ts';

/** The columns of such a file one after the other, each with its length before it. */
function columns(file: Buffer, magic: string, version: number) {
  if (file.toString('latin1', 0, 4) !== magic || file.readUInt32LE(4) !== version)
    throw new Error(`not a ${magic} file of version ${version}`);
  const raw = zlib.inflateRawSync(file.subarray(12));
  if (raw.length !== file.readUInt32LE(8)) throw new Error(`${magic}: damaged`);
  let at = 0;
  const word = () => ((at += 4), raw.readUInt32LE(at - 4));
  return {
    word,
    done: () => at === raw.length,
    next(n: number, folded = false): number[] {
      const end = at + 4 + raw.readUInt32LE(at),
        out: number[] = [];
      at += 4;
      for (let i = 0; i < n; i++) {
        let v = 0;
        for (let by = 1, b = 128; b > 127; by *= 128) v += ((b = raw[at++]) & 127) * by;
        out.push(folded ? (v % 2 ? -(v + 1) / 2 : v / 2) : v);
      }
      if (at !== end) throw new Error(`${magic}: a column of another length`);
      return out;
    },
  };
}
const summed = (steps: number[], v = 0) => steps.map((d) => (v += d));

type Point = { ll: LngLat; level: number; high: number; land: number; water: number };
export function readWalls(file: Buffer): Point[][] {
  const c = columns(file, 'SNSH', 1),
    [n, m] = [c.word(), c.word()],
    long = c.next(n).map((v) => v >> 1);
  const [x, y, level, high, land, water] = Array.from({ length: 6 }, () => summed(c.next(m, true)));
  if (!c.done()) throw new Error('SNSH: more than it should have');
  let i = 0;
  return long.map((k) =>
    Array.from({ length: k }, () => ({
      ll: [x[i] / 2e6, y[i] / 2e6] as LngLat,
      level: level[i] / 20,
      high: high[i] / 20,
      land: land[i] / 2,
      water: water[i++] / 2,
    })),
  );
}
/** The points a wall needs to stay where it is, and as high, to within `most` metres. */
export function fewer(p: Point[], most: number): Point[] {
  const keep = new Set([0, p.length - 1]),
    todo = [[0, p.length - 1]];
  for (let r = todo.pop(); r; r = todo.pop()) {
    const [a, b] = r,
      kx = kxAt(p[a].ll[1]),
      [wx, wy] = [(p[b].ll[0] - p[a].ll[0]) * kx, (p[b].ll[1] - p[a].ll[1]) * M_PER_DEG],
      long = Math.max(1e-6, wx * wx + wy * wy);
    let [worst, at] = [most, -1];
    for (let i = a + 1; i < b; i++) {
      const [ex, ey] = [(p[i].ll[0] - p[a].ll[0]) * kx, (p[i].ll[1] - p[a].ll[1]) * M_PER_DEG],
        t = Math.max(0, Math.min(1, (ex * wx + ey * wy) / long)),
        of = (f: (q: Point) => number) => Math.abs(f(p[i]) - f(p[a]) - (f(p[b]) - f(p[a])) * t) / 2;
      const off = Math.max(
        Math.hypot(ex - wx * t, ey - wy * t),
        of((q) => q.level),
        of((q) => q.level + q.high),
      );
      if (off > worst) [worst, at] = [off, i];
    }
    if (at > 0) keep.add(at), todo.push([a, at], [at, b]);
  }
  return [...keep].sort((a, b) => a - b).map((i) => p[i]);
}
export function readFronts(file: Buffer): DugFront[] {
  const c = columns(file, 'SNTN', 6),
    n = Array.from({ length: 12 }, c.word);
  const [lon, lat, sea] = [0, 0, 0].map(() => summed(c.next(n[0], true)));
  const [turn, top, left, leftUp, right, rightUp, , parts] = Array.from({ length: 8 }, () => c.next(n[0]));
  const wingAt = c.next(n[1] * 4, true),
    wingUp = c.next(n[1] * 2, true);
  const [kind, wide, high, , , many] = Array.from({ length: 6 }, () => c.next(n[2]));
  const before = c.next(n[2] * 2, true),
    beforeUp = c.next(n[2], true),
    beside = c.next(n[3], true),
    way = c.next(n[4] * 2, true),
    wayUp = c.next(n[4], true),
    lower = c.next(n[4]);
  // (what follows are galleries' roofs, long road tunnels and the ways over underpasses: the website draws none of them)
  let [wing, hole, track, point] = [0, 0, 0, 0];
  return lon.map((x, i) => ({
    at: [x / 4e6, lat[i] / 4e6] as LngLat,
    sea: sea[i] / 100,
    turn: turn[i] / 100,
    top: top[i] / 100,
    left: [left[i] / 100, leftUp[i] / 100] as [number, number],
    right: [right[i] / 100, rightUp[i] / 100] as [number, number],
    wings: Array.from({ length: parts[i] & 3 }, () => {
      const w = wing++;
      return [
        ...[wingAt[w * 4], wingAt[w * 4 + 1], wingUp[w * 2]],
        ...[wingAt[w * 4 + 2], wingAt[w * 4 + 3], wingUp[w * 2 + 1]],
      ].map((v) => v / 100);
    }),
    holes: Array.from({ length: parts[i] >> 2 }, () => {
      const h = hole++,
        at = [0, 0, 0];
      return {
        kind: kind[h],
        wide: wide[h] / 100,
        high: high[h] / 100,
        before: [before[h * 2], before[h * 2 + 1], beforeUp[h]].map((v) => v / 100),
        tracks: Array.from({ length: many[h] & 7 }, () => beside[track++] / 100),
        line: Array.from({ length: many[h] >> 3 }, () => {
          const j = point++;
          [way[j * 2], way[j * 2 + 1], wayUp[j]].forEach((d, k) => (at[k] += d));
          return [...at, lower[j]].map((v) => v / 100);
        }),
      };
    }),
  }));
}
/** Metres of a tube one looks into: its line goes on no further than that. */
const LOOKED_INTO = 26;
/** Metres a quay may be beside its place, and a retaining wall: there are few of those. */
const LOOSE = [0.25, 0.1];
/** No piece longer than that: it goes into the square its middle is in, and is not to reach far out of it. */
const LONGEST = 40;
export const inPieces = (all: Point[]): Point[] =>
  all.flatMap((q, i) => {
    const p = all[i - 1],
      n = p ? Math.ceil(distM(p.ll, q.ll) / LONGEST) : 1,
      at = (a: number, b: number, k: number) => a + ((b - a) * k) / n;
    return Array.from({ length: Math.max(1, n) }, (_, j): Point => {
      if (j + 1 >= n) return q;
      const of = (key: 'level' | 'high' | 'land' | 'water') => at(p[key], q[key], j + 1);
      return {
        ll: [at(p.ll[0], q.ll[0], j + 1), at(p.ll[1], q.ll[1], j + 1)],
        ...{ level: of('level'), high: of('high'), land: of('land'), water: of('water') },
      };
    });
  });
/** Everything by its place: a file for each square of level 12, in it what stands in each of level 15. */
export function dugTiles(shores: Buffer, walls: Buffer, tunnels: Buffer): Map<string, string> {
  const files = new Map<string, Record<string, DugCell>>();
  const cell = (ll: LngLat): DugCell => {
    const key = tileKey(ll, CELL_Z),
      [x, y] = key.split('/').map(Number),
      by = 2 ** (CELL_Z - DUG_Z),
      name = `${Math.floor(x / by)}-${Math.floor(y / by)}`;
    const file = files.get(name) ?? files.set(name, {}).get(name)!;
    return (file[key] ??= { walls: [], fronts: [] });
  };
  for (const [dry, file] of [shores, walls].entries())
    for (const all of readWalls(file)) {
      let run: DugWall | null = null,
        into: DugCell | null = null,
        last: number[] = [];
      const put = ({ ll, ...q }: Point) => {
        const v = [ll[0] * 1e6, ll[1] * 1e6, q.level * 20, q.high * 20, q.land * 2, q.water * 2].map(Math.round);
        run!.p.push(...v.map((x, i) => x - (last[i] ?? 0)));
        last = v;
      };
      inPieces(fewer(all, LOOSE[dry])).forEach((p, i, some) => {
        const q = some[i + 1];
        if (!q || distM(p.ll, q.ll) < 0.01) return;
        const here = cell([(p.ll[0] + q.ll[0]) / 2, (p.ll[1] + q.ll[1]) / 2]);
        if (here !== into || !run) {
          into = here;
          last = [];
          here.walls.push((run = { dry, p: [] }));
          put(p);
        }
        put(q);
      });
    }
  for (const f of readFronts(tunnels)) {
    for (const h of f.holes) {
      let gone = 0;
      const end = h.line.findIndex(
        (p, i) => i > 0 && (gone += Math.hypot(p[0] - h.line[i - 1][0], p[1] - h.line[i - 1][1])) > LOOKED_INTO,
      );
      if (end > 0) h.line.length = end + 1;
    }
    cell(f.at).fronts.push(f);
  }
  const out = new Map([...files].map(([name, cells]) => [`${name}.json`, JSON.stringify(cells)]));
  return out.set('index.json', JSON.stringify([...files.keys()].sort()));
}
