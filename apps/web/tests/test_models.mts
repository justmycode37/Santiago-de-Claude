// The vehicles and landmarks for the browser (tools/convert-ios-models.py, docs/models-3d.md): reads every file with apps/web/src/app/model-format.ts.
//   node apps/web/tests/test_models.mts [folder that holds vehicles3d/ and landmarks3d/]
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import {
  LANDMARK_CORNER,
  VEHICLE_CORNER,
  landmarkShape,
  openLandmark,
  openVehicle,
  shapeBuffers,
  vehicleShape,
  type FileNote,
  type LandmarkIndex,
  type Shape,
  type VehicleIndex,
} from '../src/app/model-format.ts';
import { ROOT, assert, eq, finish, group, near, testAsync } from './test-util.mts';

const HOME = path.resolve(process.argv[2] ?? path.join(ROOT, 'data'));
const read = (name: string) => fs.readFileSync(path.join(HOME, name));
const json = <T,>(name: string): T => JSON.parse(read(name).toString()) as T;
const hash = (b: Uint8Array) => crypto.createHash('sha256').update(b).digest('hex').slice(0, 16);
const vehicles = json<VehicleIndex>('vehicles3d/index.json'),
  landmarks = json<LandmarkIndex>('landmarks3d/index.json');
const cars = json<{ cars: { id: string; length: number; width: number; height: number }[] }>(
  'vehicles3d/vehicles.json',
).cars;
const fleet = json<{ formations: Record<string, { cars: [number, number][] }>; rules: { use: string[] }[] }>(
  'vehicles3d/fleet.json',
);

/** The file's bytes in a buffer of their own, once they are what the index says. */
function noted(name: string, note: FileNote): ArrayBuffer {
  const b = read(name);
  assert(b.length === note.bytes && hash(b) === note.hash, `${name} is not the file its index speaks of`);
  return new Uint8Array(b).buffer;
}
/** The box of its corners, after looking at every corner and number. */
function look(name: string, s: Shape, want: { corners: number; numbers: number }, stride: number, materials: number) {
  const n = s.corners.length / stride,
    places = new Int16Array(s.corners.buffer),
    looks = new Int8Array(s.corners.buffer);
  assert(
    n === want.corners && s.numbers.length === want.numbers && want.numbers % 3 === 0 && want.numbers > 0,
    `${name}: counts`,
  );
  assert(n < 65536, `${name}: more corners than 16 bits name`);
  const seen = new Uint8Array(n),
    low = [Infinity, Infinity, Infinity],
    high = [-Infinity, -Infinity, -Infinity];
  for (const k of s.numbers) {
    assert(k < n, `${name}: a number without a corner`);
    seen[k] = 1;
  }
  assert(!seen.includes(0), `${name}: a corner no triangle has`);
  for (let i = 0; i < n; i++) {
    for (let a = 0; a < 3; a++) {
      const v = places[(i * stride) / 2 + a];
      if (v < low[a]) low[a] = v;
      if (v > high[a]) high[a] = v;
    }
    const at = i * stride,
      long = Math.hypot(looks[at + 8], looks[at + 9], looks[at + 10]);
    assert(long > 120 && long < 134, `${name}: a normal ${long} long`);
    assert(s.corners[at + 6] < materials, `${name}: material ${s.corners[at + 6]}`);
  }
  return { low, high };
}
const filesOf = (folder: string) => fs.readdirSync(path.join(HOME, folder)).sort();

group('Vehicles');
await testAsync('the folder has what the index names, and nothing else', async () => {
  const want = [
    'index.json',
    ...Object.keys(vehicles.lists),
    ...Object.entries(vehicles.models).flatMap(([id, m]) => [`${id}.bin`, ...m.pages.map((_, i) => `${id}-${i}.webp`)]),
  ];
  eq(filesOf('vehicles3d'), want.sort());
  for (const [name, h] of Object.entries(vehicles.lists)) eq(hash(read(`vehicles3d/${name}`)), h);
});
await testAsync(
  `the shapes of all ${Object.keys(vehicles.models).length} vehicles: hashes, counts, bounds`,
  async () => {
    const names: string[] = [];
    const sizes = new Map(cars.map((c) => [c.id, c]));
    for (const [id, note] of Object.entries(vehicles.models)) {
      const file = openVehicle(noted(`vehicles3d/${id}.bin`, note));
      eq(file.id, id);
      for (const [i, car] of file.cars.entries()) {
        const name = `${id}/${car.name}`,
          listed = sizes.get(name),
          low = [0, 0, 0].fill(Infinity),
          high = [0, 0, 0].fill(-Infinity);
        names.push(name);
        assert(
          listed && listed.length === car.length && listed.width === car.width && listed.height === car.height,
          `${name}: not as vehicles.json has it`,
        );
        assert(
          car.page < note.pages.length && car.levels.length === 2 && car.levels[1].numbers <= car.levels[0].numbers,
          `${name}: page or levels`,
        );
        for (const [k, l] of car.levels.entries()) {
          const box = look(`${name} ${k}`, await vehicleShape(file, i, k), l, VEHICLE_CORNER.stride, 4);
          for (let a = 0; a < 3; a++) {
            low[a] = Math.min(low[a], box.low[a]);
            high[a] = Math.max(high[a], box.high[a]);
          }
        }
        eq([low, high], [car.low, car.high], `${name}: box`);
        // (a chair of a lift is shorter than the room it takes; mirrors and bogies shared with the next car reach out)
        const long = (high[0] - low[0]) / 1000 / car.length,
          wider = (high[1] - low[1]) / 1000 - car.width;
        assert(long > 0.65 && long < 1.25 && Math.abs(wider) < 0.7, `${name}: a box of another size than the car`);
      }
    }
    eq(names.sort(), cars.map((c) => c.id).sort(), 'the cars of vehicles.json');
  },
);
await testAsync('every formation has its cars, every rule its formations', async () => {
  for (const [name, f] of Object.entries(fleet.formations))
    assert(f.cars.length && f.cars.every(([c]) => cars[c]), `${name}: no such car`);
  for (const r of fleet.rules) for (const u of r.use) assert(fleet.formations[u], `no formation ${u}`);
});
await testAsync('every page is a WebP without loss, 1024 × 1024', async () => {
  for (const [id, m] of Object.entries(vehicles.models))
    for (const [i, note] of m.pages.entries()) {
      const name = `vehicles3d/${id}-${i}.webp`,
        b = Buffer.from(noted(name, note)),
        size = b.readUInt32LE(21);
      assert(
        b.toString('latin1', 0, 4) === 'RIFF' &&
          b.readUInt32LE(4) === b.length - 8 &&
          b.toString('latin1', 8, 16) === 'WEBPVP8L' &&
          b[20] === 0x2f,
        `${name}: another kind of file`,
      );
      eq([(size & 0x3fff) + 1, ((size >>> 14) & 0x3fff) + 1], [1024, 1024], name);
    }
});

group('Landmarks');
await testAsync('the folder has what the index names, and nothing else', async () => {
  eq(filesOf('landmarks3d'), ['index.json', ...landmarks.landmarks.map((l) => `${l.id}.bin`)].sort());
});
await testAsync(`the shapes of all ${landmarks.landmarks.length} landmarks: hashes, counts, bounds`, async () => {
  for (const l of landmarks.landmarks) {
    const file = openLandmark(noted(`landmarks3d/${l.id}.bin`, l));
    assert(
      file.id === l.id &&
        Math.abs(file.lat - l.lat) < 1e-5 &&
        Math.abs(file.lon - l.lon) < 1e-5 &&
        Math.abs(file.top - l.top) < 0.06 &&
        Math.abs(file.foot - l.foot) < 0.06,
      `${l.id}: not as the list has it`,
    );
    eq(file.levels.length, 3, l.id);
    const low = [0, 0, 0].fill(Infinity),
      high = [0, 0, 0].fill(-Infinity);
    for (const [k, level] of file.levels.entries()) {
      const box = look(
        `${l.id} ${k}`,
        await landmarkShape(file, k),
        level,
        LANDMARK_CORNER.stride,
        landmarks.materials.length,
      );
      assert(
        !k || (level.numbers <= file.levels[k - 1].numbers && level.error > file.levels[k - 1].error),
        `${l.id}: level ${k} is no simpler`,
      );
      for (let a = 0; a < 3; a++) {
        low[a] = Math.min(low[a], box.low[a]);
        high[a] = Math.max(high[a], box.high[a]);
      }
    }
    // (the box of the app's file, which goes round all three)
    for (let a = 0; a < 3; a++) {
      near(file.middle[a] + file.step * low[a], file.low[a], file.step + 1e-3, `${l.id}: low`);
      near(file.middle[a] + file.step * high[a], file.high[a], file.step + 1e-3, `${l.id}: high`);
    }
  }
});

group('The reader');
const bus = Object.keys(vehicles.models)[0],
  tower = landmarks.landmarks[0].id;
const file = (name: string) => new Uint8Array(read(name)).buffer;
const refused = async (f: () => unknown) => {
  try {
    await f();
  } catch {
    return true;
  }
  return false;
};
await testAsync('a file of another kind, one cut off and one with a changed byte are refused', async () => {
  const a = file(`vehicles3d/${bus}.bin`),
    b = file(`landmarks3d/${tower}.bin`);
  assert(
    (await refused(() => openVehicle(b))) &&
      (await refused(() => openLandmark(a))) &&
      (await refused(() => openVehicle(new ArrayBuffer(3)))),
    'another kind',
  );
  const last = openVehicle(a).cars.length - 1;
  assert(await refused(() => vehicleShape(openVehicle(a.slice(0, -9)), last, 1)), 'a vehicle cut off');
  assert(await refused(() => landmarkShape(openLandmark(b.slice(0, -9)), 0)), 'a landmark cut off');
  const wrong = openVehicle(a);
  wrong.cars[0].levels[0].corners--;
  assert(await refused(() => vehicleShape(wrong, 0, 0)), 'a head that says something else');
});
await testAsync('a browser that cannot unpack by itself gets the same', async () => {
  const v = openVehicle(file(`vehicles3d/${bus}.bin`)),
    l = openLandmark(file(`landmarks3d/${tower}.bin`)),
    here = [await vehicleShape(v, 0, 0), await landmarkShape(l, 2)];
  const own = globalThis.DecompressionStream;
  Object.assign(globalThis, {
    DecompressionStream: class {
      constructor() {
        throw new TypeError('no such format');
      }
    },
  });
  try {
    const there = [await vehicleShape(v, 0, 0), await landmarkShape(l, 2)];
    for (const [i, s] of here.entries())
      assert(
        hash(s.corners) === hash(there[i].corners) &&
          hash(new Uint8Array(s.numbers.buffer)) === hash(new Uint8Array(there[i].numbers.buffer)),
        'another shape',
      );
  } finally {
    Object.assign(globalThis, { DecompressionStream: own });
  }
});
await testAsync('a shape can be handed over from a worker', async () => {
  const s = await vehicleShape(openVehicle(file(`vehicles3d/${bus}.bin`)), 0, 0),
    n = s.corners.length,
    there = structuredClone(s, { transfer: shapeBuffers(s) });
  assert(there.corners.length === n && !s.corners.length && !s.numbers.length, 'it was copied');
});
finish();
