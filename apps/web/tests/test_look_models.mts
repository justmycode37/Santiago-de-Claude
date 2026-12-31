// The vehicles and landmarks on the map (docs/models-3d.md): which vehicle runs where, how it keeps out of others' way, how high the way over a landmark's bridge is.
//   node apps/web/tests/test_look_models.mts
import fs from 'node:fs';
import path from 'node:path';
import { Fleet, lineNumber, type FleetCar, type FleetTable } from '../src/app/fleet.ts';
import { landmarkShape, openLandmark, type LandmarkIndex, type Shape } from '../src/app/model-format.ts';
import { deckOf } from '../src/app/models-worker.ts';
import { distKm } from '../src/geo.ts';
import { HOP_PRECISION, Mode, encodePath } from '../src/kante-api.ts';
import { VehicleFleet, lengthOf, makeOf, type LayoutVehicle } from '../src/live.ts';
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

// Shared badge collisions and room transitions are exercised in kante-map vehicles/tests.rs.
group("Out of each other's way");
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
