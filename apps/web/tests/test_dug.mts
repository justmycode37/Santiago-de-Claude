// What is dug into the ground: the iPhone's files cut into squares (scripts/dug.mts), and the shapes made of them (src/dug.ts).
import fs from 'node:fs';
import path from 'node:path';
import { dugTiles, fewer, inPieces, readFronts, readWalls } from '../scripts/dug.mts';
import { CELL_Z, CORNER, TONE, dig, opening, rampAt, type DugCell, type DugFront } from '../src/dug.ts';
import { distM, tileKey } from '../src/geo.ts';
import { ROOT, check, eq, finish, group, near, test } from './test-util.mts';

const file = (name: string) => fs.readFileSync(path.join(ROOT, 'apps/ios/Santiago/Resources/Data/Map', name)),
  [shores, walls, tunnels] = ['shores.bin', 'walls.bin', 'tunnels.bin'].map(file);
/** The numbers of `solids` with one tone, a corner each. */
const corners = (a: Float32Array, tone?: number) =>
  Array.from({ length: a.length / CORNER }, (_, i) => [...a.subarray(i * CORNER, (i + 1) * CORNER)]).filter(
    (c) => tone === undefined || c[4] === tone,
  );

group('The files');
const fronts = readFronts(tunnels),
  tiles = dugTiles(shores, walls, tunnels),
  cells = new Map<string, DugCell>();
for (const [name, text] of tiles)
  if (name !== 'index.json')
    for (const [key, cell] of Object.entries(JSON.parse(text))) cells.set(key, cell as DugCell);
test('fronts lie in Switzerland and have openings one can pass', () => {
  check(fronts.length > 1000, `${fronts.length} fronts`);
  check(
    fronts.every((f) => f.at[0] > 5.8 && f.at[0] < 10.6 && f.at[1] > 45.7 && f.at[1] < 47.9),
    'all within the country',
  );
  check(
    fronts.every((f) => f.holes.every((h) => h.wide > 0.5 && h.wide < 60 && h.high > 1 && h.line.length > 1)),
    'every opening has a width, a height and a way in',
  );
});
test('no front is lost, and each is in the square it stands in', () => {
  const kept = [...cells].flatMap(([key, c]) => c.fronts.map((f) => [key, f] as const));
  eq(kept.length, fronts.length);
  check(
    kept.every(([key, f]) => tileKey(f.at, CELL_Z) === key),
    'by their place',
  );
});
test('the list names every file, and none is large', () => {
  eq((JSON.parse(tiles.get('index.json')!) as string[]).length, tiles.size - 1);
  const most = Math.max(...[...tiles.values()].map((t) => t.length));
  check(most < 80_000, `the largest has ${most} bytes`);
});
test('a wall with fewer points keeps its ends', () => {
  const all = readWalls(shores).find((w) => w.length > 20)!,
    some = fewer(all, 0.25);
  check(some.length < all.length, `${all.length} → ${some.length}`);
  near(distM(some[0].ll, all[0].ll), 0, 1e-6);
  near(distM(some.at(-1)!.ll, all.at(-1)!.ll), 0, 1e-6);
});
test('a long wall comes in pieces and is still the same', () => {
  const far = (w: ReturnType<typeof readWalls>[number]) => Math.max(...w.slice(1).map((p, i) => distM(p.ll, w[i].ll)));
  const all = readWalls(walls).sort((a, b) => far(b) - far(a))[0],
    some = inPieces(all);
  check(far(all) > 100 && far(some) <= 40.5, `${far(all).toFixed(0)} m → ${far(some).toFixed(0)} m`);
  check(
    all.every((p) => some.includes(p)),
    'its own points stay',
  );
});

group('The shapes');
/** A street that goes through under flat land: its floor 5 m down, the way to it 12 m long. */
const under = (kind = 128 + 3): DugFront => ({
  at: [8, 47],
  sea: 395,
  turn: 0,
  top: 5,
  left: [6, 5],
  right: [6, 5],
  wings: [],
  holes: [
    {
      kind,
      wide: 8,
      high: 4,
      before: [0, -12, 1],
      tracks: kind & 7 ? [] : [0],
      line: [
        [0, 0, 0, 0],
        [0, 30, 0, 0],
      ],
    },
  ],
});
const flat = () => 400,
  at0 = () => [0, 0] as [number, number];
const made = dig({ walls: [], fronts: [under()] }, at0, flat);
test('an underpass has a lid over its way, a floor, a front and a tube', () => {
  check(made.lids.length > 0 && made.linings.length > 0, 'lid and tube');
  const floor = corners(made.solids, TONE.road),
    low = Math.min(...floor.map((c) => c[2]));
  near(low, 395, 1, 'its floor lies at the bottom');
  check(
    floor.every((c) => c[2] <= 400.06),
    'the way never comes out of the land',
  );
  check(
    [made.lids, made.solids, made.linings].every((a) => a.every(Number.isFinite)),
    'all of it numbers',
  );
});
test('the lid is as large as the way below it', () => {
  const ys = Array.from({ length: made.lids.length / 3 }, (_, i) => made.lids[i * 3 + 1]);
  near(Math.max(...ys), 0, 0.01, 'up to the front');
  check(Math.min(...ys) < -12, 'and out to where the way has come up');
});
test('a tube does not come out of land that is lower behind the front', () => {
  const low = dig({ walls: [], fronts: [under()] }, at0, (_x, y) => (y > 6 ? 397 : 400));
  check(
    corners(low.linings).every((c) => c[1] <= 6.1 || c[2] <= 397),
    'nothing over the land',
  );
});
test('without land there is no shape, and with only some of it none either: it waits for the rest', () => {
  for (const land of [() => undefined, () => 0, (_x: number, y: number) => (y < -8 ? undefined : 400)]) {
    const none = dig({ walls: [], fronts: [under()] }, at0, land);
    eq(none.lids.length + none.solids.length + none.linings.length + none.ramps.length, 0);
    eq(none.misses, true);
  }
  eq(made.misses, false);
});
test('rails lie in a railway tunnel, not in a street', () => {
  check(corners(dig({ walls: [], fronts: [under(128)] }, at0, flat).solids, TONE.track).length > 0, 'rails');
  eq(corners(made.solids, TONE.track).length, 0);
});
const street = { rail: false, road: true, to: [0, 1] as [number, number] },
  at = (y: number, by: Parameters<typeof rampAt>[4] = street, x = 0) => rampAt(made.ramps, x, y, y > 0, by);
test('what drives there goes down, and level in the tube', () => {
  near(at(-0.1)!.z, 395, 0.9);
  check(at(-10)!.z > at(-2)!.z, 'up again outwards');
  eq(at(-2, street, 30), undefined, 'beside it: nothing');
  eq(rampAt(made.ramps, 0, 12, false, street), undefined, 'over the tube: nothing');
  near(at(5)!.z, Math.min(...corners(made.linings).map((c) => c[2])), 0.01, 'in the tube: its floor');
});
test('only what is on that way: no train on a street, nothing that goes across', () => {
  eq(at(-2, { rail: true, road: false, to: [0, 1] }), undefined, 'a train');
  eq(at(-2, { ...street, to: [1, 0] }), undefined, 'across');
  check(at(-2, { rail: true, road: true, to: [0, -1] }), 'a tram, the other way round');
  const two = [made.ramps[0], { ...made.ramps[0], x: 5, z: made.ramps[0].z.map((r) => r.map(() => 380)) }];
  check(
    rampAt(two, 0.5, -2, false, street)!.z > 390 && rampAt(two.reverse(), 0.5, -2, false, street)!.z > 390,
    'the closest one, not the first',
  );
});
test('it goes over into the land and into the tunnel without a step', () => {
  const r = made.ramps[0];
  for (const s of [r.s[0] + 0.01, r.s.at(-1)! - 0.01])
    check(at(-s)!.share < 0.01, `nothing of it counts at ${s.toFixed(0)} m`);
  eq(at(-2)!.share, 1);
  eq(at(5)!.share, 1);
});
test('on sloping land it has the height of the floor that is drawn', () => {
  const slope = dig({ walls: [], fronts: [under()] }, at0, (x, y) => 397 - y * 0.02 + x * 0.35),
    // (without the face at its end, which goes up to the land)
    end = -slope.ramps[0].s.at(-1)! + 0.01,
    floor = corners(slope.solids, TONE.road).filter((c) => Math.abs(c[0]) < 3.9 && c[1] < -0.5 && c[1] > end);
  check(floor.length > 20, `${floor.length} corners`);
  for (const [x, y, z] of floor) near(rampAt(slope.ramps, x, y, false, street)?.z ?? NaN, z, 0.02);
});
test('a floor knows the land over it, for the line of a journey to go down with it', () => {
  const end = -made.ramps[0].s.at(-1)! + 0.01;
  for (const c of corners(made.solids, TONE.road)) if (c[1] > end) near(c[2] + c[3], 400, 0.02);
});
test('an arch is round at the top and as wide as told', () => {
  const o = opening({ wide: 8, high: 6, kind: 8 });
  near(Math.max(...o.map((p) => p[1])), 6, 1e-6);
  near(o.at(-1)![0] - o[0][0], 8, 1e-6);
});
test('every square of Bern and Zürich can be built, with no hole in the numbers', () => {
  let n = 0;
  for (const [key, cell] of cells) {
    const f = cell.fronts[0];
    if (
      !f ||
      !(
        (f.at[0] > 7.38 && f.at[0] < 7.5 && f.at[1] > 46.92 && f.at[1] < 46.98) ||
        (f.at[0] > 8.48 && f.at[0] < 8.58 && f.at[1] > 47.34 && f.at[1] < 47.42)
      )
    )
      continue;
    const m = Math.cos((f.at[1] * Math.PI) / 180) * 111_320,
      d = dig(
        cell,
        (p) => [(p[0] - f.at[0]) * m, (p[1] - f.at[1]) * 111_320],
        () => f.sea + f.top,
      );
    if (![d.lids, d.solids, d.linings].every((a) => a.every(Number.isFinite))) throw new Error(key);
    n++;
  }
  check(n > 10, `${n} squares`);
});
finish('dug');
