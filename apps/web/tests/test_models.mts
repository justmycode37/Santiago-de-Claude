// The landmarks for the browser (tools/convert-ios-models.py, docs/models-3d.md): reads every file with apps/web/src/app/model-format.ts.
//   node apps/web/tests/test_models.mts [folder that holds landmarks3d/]
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import {
  LANDMARK_CORNER,
  landmarkShape,
  openLandmark,
  shapeBuffers,
  type FileNote,
  type LandmarkIndex,
  type Shape,
} from '../src/app/model-format.ts';
import { ROOT, assert, eq, finish, group, near, testAsync } from './test-util.mts';

const HOME = path.resolve(process.argv[2] ?? path.join(ROOT, 'data'));
const read = (name: string) => fs.readFileSync(path.join(HOME, name));
const json = <T,>(name: string): T => JSON.parse(read(name).toString()) as T;
const hash = (b: Uint8Array) => crypto.createHash('sha256').update(b).digest('hex').slice(0, 16);
const landmarks = json<LandmarkIndex>('landmarks3d/index.json');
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
const tower = landmarks.landmarks[0].id;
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
  const b = file(`landmarks3d/${tower}.bin`);
  assert(
    (await refused(() => openLandmark(file('landmarks3d/index.json')))) &&
      (await refused(() => openLandmark(new ArrayBuffer(3)))),
    'another kind',
  );
  assert(await refused(() => landmarkShape(openLandmark(b.slice(0, -9)), 0)), 'a landmark cut off');
  const wrong = openLandmark(b);
  wrong.levels[0].corners--;
  assert(await refused(() => landmarkShape(wrong, 0)), 'a head that says something else');
});
await testAsync('a browser that cannot unpack by itself gets the same', async () => {
  const l = openLandmark(file(`landmarks3d/${tower}.bin`)),
    here = await landmarkShape(l, 2);
  const own = globalThis.DecompressionStream;
  Object.assign(globalThis, {
    DecompressionStream: class {
      constructor() {
        throw new TypeError('no such format');
      }
    },
  });
  try {
    const there = await landmarkShape(l, 2);
    assert(
      hash(here.corners) === hash(there.corners) &&
        hash(new Uint8Array(here.numbers.buffer)) === hash(new Uint8Array(there.numbers.buffer)),
      'another shape',
    );
  } finally {
    Object.assign(globalThis, { DecompressionStream: own });
  }
});
await testAsync('a shape can be handed over from a worker', async () => {
  const s = await landmarkShape(openLandmark(file(`landmarks3d/${tower}.bin`)), 2),
    n = s.corners.length,
    there = structuredClone(s, { transfer: shapeBuffers(s) });
  assert(there.corners.length === n && !s.corners.length && !s.numbers.length, 'it was copied');
});
finish();
