// The vehicles and landmarks on the new look's map (docs/models-3d.md): which vehicle runs where, which shape it is drawn with, how it keeps out of others' way.
//   node apps/web/tests/test_look_models.mts
import fs from 'node:fs';
import path from 'node:path';
import { Fleet, lineNumber, type FleetCar, type FleetTable } from '../src/app/fleet.ts';
import { Reach, mixture } from '../src/app/model-levels.ts';
import { landmarkShape, openLandmark, type LandmarkIndex, type Shape } from '../src/app/model-format.ts';
import { deckOf } from '../src/app/models-worker.ts';
import { hallsOf, isUnder } from '../src/app/halls.ts';
import { Tunnels, coachesOf } from '../src/app/traffic.ts';
import { ASIDE, CAB_FRONT, CAB_REAR, MODEL, TAIL } from '../src/app/model-shaders.ts';
import { Track } from '../src/app/vehicle-track.ts';
import { distKm } from '../src/geo.ts';
import { HOP_PRECISION, Mode, encodePath } from '../src/kante-api.ts';
import { KANTE_LIVE, VehicleFleet, lengthOf, makeOf, type LayoutVehicle } from '../src/live.ts';
import { C, ROOT, assert, deepEq, eq, finish, group, near, test, testAsync, way, withRules } from './test-util.mts';
import { loadRules } from '../src/rules.ts';

withRules();
await loadRules();
const json = <T,>(p: string) => JSON.parse(fs.readFileSync(path.join(ROOT, p), 'utf8')) as T;
const BERN: LngLat = [7.44, 46.95],
  ZURICH: LngLat = [8.54, 47.378];
const cars = json<{ cars: FleetCar[] }>('data/vehicles3d/vehicles.json').cars,
  table = json<FleetTable>('data/vehicles3d/fleet.json');
const fleet = () => new Fleet(cars, table),
  SBB = 'Schweizerische Bundesbahnen SBB',
  BERNMOBIL = 'Städtische Verkehrsbetriebe Bern';

group('Under a hall');
test("a car is under it with both sides of its track, not at its edge, in its yard or under a platform's roof", () => {
  // (metres round Bern, 100 m to each side with a yard of 30 m in the middle)
  const at = (x: number, y: number): LngLat => [BERN[0] + x / 76000, BERN[1] + y / 111320],
    square = (x: number, r: number) =>
      [
        [-r, -r],
        [r, -r],
        [r, r],
        [-r, r],
        [-r, -r],
      ].map(([a, b]) => at(x + a, b)),
    hall = (kind: string, type: 'Polygon' | 'MultiPolygon' = 'Polygon') => {
      const rings = [square(0, 100), square(0, 15)];
      return {
        properties: { class: kind },
        geometry: { type, coordinates: type === 'Polygon' ? rings : [rings] } as GeoJSON.Polygon,
      };
    },
    car = (x: number, y: number): [LngLat, LngLat] => [at(x - 12, y), at(x + 12, y)];
  for (const type of ['Polygon', 'MultiPolygon'] as const) {
    const halls = hallsOf([hall('building', type)]);
    assert(isUnder(car(50, 50), halls) && isUnder(car(0, 60), halls));
    assert(!isUnder(car(0, 95), halls), 'half of it looks out');
    assert(!isUnder(car(0, 0), halls), 'the yard');
    assert(!isUnder(car(0, 150), halls));
  }
  eq(hallsOf([hall('roof')]).length, 0);
  assert(!isUnder([at(50, 50), at(50, 50)], []));
});

group('Which vehicle');
test('every rule names a formation, and every formation has its cars', () => {
  const f = fleet();
  for (const r of table.rules) for (const name of r.use) assert(f.formation(name), name);
});
test("a line has its operator's own vehicles, the same trip the same one", () => {
  const f = fleet(),
    ids = (line: Parameters<Fleet['make']>[0], at: LngLat, trip: string) =>
      (f.make(line, at, trip).looks ?? []).map((l) => f.cars[l.car].id.split('/')[0]);
  assert(
    ids({ mode: Mode.TRAM, operator: BERNMOBIL, name: '9' }, BERN, 'a').every((id) => id.startsWith('bernmobil-')),
  );
  assert(
    ids({ mode: Mode.RAIL, category: 'S', operator: SBB, name: 'S9' }, ZURICH, 's9').every((id) =>
      id.startsWith('sbb-dpz'),
    ),
  );
  for (const trip of ['p', 'q', 'r'])
    deepEq(
      ids({ mode: Mode.TRAM, operator: BERNMOBIL, name: '6' }, BERN, trip),
      ids({ mode: Mode.TRAM, operator: BERNMOBIL, name: '6' }, ZURICH, trip),
    );
});
test('an unknown operator gets a neutral vehicle, and its parts are as long as its cars', () => {
  const f = fleet(),
    m = f.make({ mode: Mode.BUS, operator: 'Nobody knows them', name: '1' }, BERN, 'x');
  assert(m.road && !m.rail);
  (m.looks ?? []).forEach((l, i) => eq(f.cars[l.car].length, m.parts[i]));
});
test('the number of a line without its category', () =>
  deepEq(
    [
      ['IC3', 'IC'],
      ['IC 3', 'IC'],
      ['3', 'IC'],
      ['IC', 'IC'],
    ].map(([n, c]) => lineNumber(n, c)),
    ['3', '3', '3', 'IC'],
  ));

group('Which shape');
test("the shares of a car's shapes are 1 together, at most two at a time", () => {
  for (let a = 0; a <= 1; a += 0.1)
    for (let b = 0; b <= 1; b += 0.1) {
      const m = mixture(a, b),
        all = [m.near, m.middle, m.box];
      near(
        all.reduce((x, y) => x + y),
        1,
        1e-9,
      );
      assert(all.filter((x) => x > 0).length <= 2);
    }
});
test('with too many of them the finer shapes begin nearer, little by little, and come back when there is room', () => {
  const r = new Reach(),
    size = 20;
  eq(r.share(size, 17), 1);
  let last = r.by;
  for (let i = 0; i < 60; i++) {
    r.next(1.5);
    assert(r.by / last < 1.031);
    last = r.by;
  }
  eq(r.share(size, 17), 0);
  for (let i = 0; i < 400; i++) r.next(0.3);
  deepEq([r.by, r.next(0.3)], [1, false]);
  eq((r.next(0.8), r.by), 1); // (neither too many nor clearly room: it stays)
});
test('finer shapes that are too many as soon as they come back stay away, until something else is to be drawn', () => {
  // (three cars change their shape together: 0.6 of what there may be without the finer ones, 1.2 with them)
  const r = new Reach(),
    use = () => (r.share(20, 17) > 0 ? 1.2 : 0.6);
  let turns = 0,
    was = use();
  for (let i = 0; i < 3000; i++) {
    r.next(use());
    if (use() !== was) turns++, (was = use());
  }
  assert(turns <= 3, `${turns} changes`);
  deepEq([use(), r.next(0.6)], [0.6, false], 'and the map may rest');
  for (let i = 0; i < 400; i++) r.next(0.3);
  eq(r.by, 1, 'with less to draw they are back');
});

group('Where its parts are');
/** Sizes, slopes, cabs and joints are tested in engine/rust/crates/coach. */
const tram = (heights: [number, number][] | null, scale: number) => {
  const line = { mode: Mode.TRAM, operator: BERNMOBIL, name: '6' },
    m = fleet().make(line, BERN, 'x'),
    to: LngLat = [BERN[0], BERN[1] + 0.01],
    ways = way(encodePath([BERN, to], HOP_PRECISION)),
    v = {
      tripId: 'x',
      serviceDate: 'd',
      t: 0,
      line,
      from: C(BERN),
      to: C(to),
      dep: 0,
      arr: 100,
      nextSeq: 2,
      way: ways,
    },
    all = new VehicleFleet<LayoutVehicle>();
  all.makes = () => m;
  const { placed } = all.frame([v as unknown as LayoutVehicle], 50, 1, { zoom: 18 }),
    stood = all.coaches(
      placed,
      { zero: BERN, zoom: 18, scale },
      heights && placed.map((P) => P.cars!.map(() => heights[0])),
    );
  return { m, parts: stood[0] };
};
test('a tram: its parts from the rear to the front, joined, the cab at its head', () => {
  const { m, parts } = tram([[500, 500]], 40),
    all = coachesOf(parts, { colour: '#ff0000', there: 0.5, aside: true, shut: [1] });
  eq(all.length, m.parts.length);
  all.forEach((c, i) => {
    near(Math.hypot(c.bx - c.ax, c.by - c.ay), m.parts[i], 0.15);
    assert(c.flags & MODEL && c.flags & ASIDE && c.colour === 0xff0000 && c.az === 500);
    deepEq([c.car, c.width, c.there, c.shut], [m.looks![i].car, m.looks![i].width, 0.5, i ? 0 : 1]);
    eq(!!(c.flags & CAB_FRONT), i === all.length - 1);
    eq(!!(c.flags & TAIL), i === 0);
  });
  eq(!!(all[0].flags & CAB_REAR), m.cabs === 2);
  assert(all.slice(0, -1).every((c) => c.link > 0 && c.joint!.height > 1.5) && !all.at(-1)!.joint);
});
test('on a map that lies flat it stands on it, from far away wider', () => {
  const { m, parts } = tram(null, 1);
  assert(parts.every((c) => c.rear[2] === 0 && c.width > m.width));
});
test('it goes into a tunnel softly', () => {
  const t = new Tunnels(),
    keep = new Set(['a']),
    at = (ms: number, now: boolean) => (t.begin(ms, keep), t.of('a', [now])[0]);
  eq(at(0, false), 0);
  assert(at(100, true) > 0.2 && t.moving);
  eq((at(300, true), at(600, true)), 1);
});

// Shared badge collisions and room transitions are exercised in kante-map vehicles/tests.rs.
group("Out of each other's way");
const track = (line: [number, number][], body: number) => Track.of(line, body, 3)!;
test('two tracks beside each other do not meet, one that comes into the other does, where it really is', () => {
  eq(
    track(
      [
        [0, 0],
        [300, 0],
      ],
      100,
    ).meeting(
      track(
        [
          [0, 4],
          [300, 4],
        ],
        100,
      ),
    ),
    null,
  );
  const m = track(
    [
      [0, 0],
      [300, 0],
    ],
    100,
  ).meeting(
    track(
      [
        [200, 0],
        [400, 0],
      ],
      100,
    ),
  )!;
  assert(m.a?.deep && !m.ahead && m.a.turn > 0.99);
  near(m.a!.from, 197, 3);
  eq(m.b, null);
});
test('a train that comes up to one that stands stops behind it, without a jump', () => {
  const kx = 111320 * Math.cos((BERN[1] * Math.PI) / 180),
    at = (m: number): LngLat => [BERN[0] + m / kx, BERN[1]],
    line = { mode: Mode.RAIL, category: 'S', operator: 'x', name: 'S1' };
  const rec = (tripId: string, a: number, b: number, dep: number, arr: number): LayoutVehicle =>
    ({
      tripId,
      serviceDate: 'd',
      t: 0,
      line,
      from: C(at(a)),
      to: C(at(b)),
      dep,
      arr,
      nextSeq: 2,
      way: way(encodePath([at(a), at(b)], HOP_PRECISION)),
    }) as unknown as LayoutVehicle;
  const list = [rec('stands', 0, 1000, -60, 0), rec('comes', 0, 1000, 0, 60)],
    fleet = new VehicleFleet<LayoutVehicle>(),
    len = lengthOf(makeOf(line));
  let last = -Infinity,
    jump = 0,
    gap = Infinity;
  for (let ms = 20000; ms <= 75000; ms += 50) {
    const { placed: all } = fleet.frame(list, ms / 1000, ms / 1000, { zoom: 17 }),
      placed = new Map(all.map((P) => [P.v.tripId, P])),
      a = placed.get('stands')!.cars!,
      b = placed.get('comes')!.cars!,
      head = distKm(at(0), b.at(-1)![1]) * 1000;
    if (last > -Infinity) jump = Math.max(jump, Math.abs(head - last));
    last = head;
    if (ms > 70000) gap = Math.min(gap, (a[0][0][0] - b.at(-1)![1][0]) * kx);
  }
  assert(gap > 0 && gap < 12, `gap ${gap}, long ${len}`);
  assert(jump < 3, `jump ${jump}`);
  KANTE_LIVE.layBudget(Infinity);
});

group('Bridges among the landmarks');
await testAsync("the way over a landmark's bridge is as high as its roadway, and nothing beside it", async () => {
  const index = json<LandmarkIndex>('data/landmarks3d/index.json'),
    entry = index.landmarks.find((l) => l.id === 'kirchenfeldbruecke')!,
    raw = fs.readFileSync(path.join(ROOT, 'data/landmarks3d/kirchenfeldbruecke.bin'));
  assert(entry.bridge);
  const file = openLandmark(raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength) as ArrayBuffer),
    shape: Shape = await landmarkShape(file, file.levels.length - 1);
  const ways = index.materials.flatMap((m, i) => (/road|rail|way|asphalt|pav|track|deck/i.test(m.name) ? [i] : [])),
    deck = deckOf(file, shape, ways)!,
    high = [...deck.z].filter((z) => !Number.isNaN(z));
  assert(
    high.length > 200 && high.length < deck.z.length,
    `${high.length} of ${deck.z.length}, of ${index.materials.map((m) => m.name)}`,
  );
  assert(Math.max(...high) - Math.min(...high) < 12, `${Math.min(...high)}…${Math.max(...high)}`);
  eq(deckOf(file, shape, []), null);
});
finish();
