// Validate the shipped pack index and exercise the requests a cold map view makes.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { loadStationExterior } from '../src/station-exterior.ts';

const root = new URL('../stations3d/exterior/', import.meta.url);
const read = (name: string) => fs.readFileSync(new URL(name + '.json', root), 'utf8');
const index = JSON.parse(read('index')) as { keys: string[]; packs: Record<string, string[]> };
interface Station { key: string; ground: number; scale: number; meshes: StationShellMesh[] }
const files = new Map<string, string>();
function check(st: Station, file: string) {
  assert(!files.has(st.key), st.key);
  files.set(st.key, file);
  assert(st.meshes.length && Number.isFinite(st.ground) && st.scale > 0, st.key);
  for (const { positions, indices } of st.meshes) {
    assert(positions.length % 3 === 0 && positions.every(Number.isSafeInteger), st.key);
    assert(indices.length > 0 && indices.length % 3 === 0, st.key);
    assert(indices.every((i) => Number.isInteger(i) && i >= 0 && i < positions.length / 3), st.key);
  }
}
for (const name of fs.readdirSync(root).filter((f) => f !== 'index.json').map((f) => f.slice(0, -5))) {
  const raw = read(name);
  if (!name.startsWith('rails-')) {
    const station = JSON.parse(raw) as Station;
    assert.equal(station.key, name);
    check(station, name);
    continue;
  }
  const { stations } = JSON.parse(raw) as { stations: Record<string, Station> };
  const members = Object.keys(stations);
  assert.deepEqual(members, index.packs[name], name);
  assert(members.length === 1 || Buffer.byteLength(raw) <= 64_000, name);
  for (const key of members) {
    assert.equal(stations[key].key, key);
    check(stations[key], name);
  }
}
assert.deepEqual([...files.keys()].sort(), index.keys);
assert.deepEqual([...new Set(files.values())].filter((f) => f.startsWith('rails-')).sort(), Object.keys(index.packs).sort());

const [name, [first, second]] = Object.entries(index.packs).find(([, keys]) => keys.length >= 2)!;
let unavailable = true;
const requests: string[] = [];
globalThis.fetch = async (url) => {
  const file = String(url).split('/').at(-1)!.slice(0, -5);
  requests.push(file);
  return unavailable ? new Response(null, { status: 503 }) : new Response(read(file));
};
assert.equal(await loadStationExterior(first), undefined);
unavailable = false;
assert.deepEqual(await loadStationExterior('unlisted'), []);
assert.deepEqual(requests.splice(0), ['index', 'index']);
unavailable = true;
assert.equal(await loadStationExterior(first), undefined);
unavailable = false;
const [a, b] = await Promise.all([loadStationExterior(first), loadStationExterior(second)]);
assert(a?.length && b?.length);
assert.deepEqual(requests, [name, name]);
const station = (JSON.parse(read(name)) as { stations: Record<string, Station> }).stations[first];
assert.deepEqual(a[0].positions, station.meshes[0].positions.map((v) => v * station.scale));
console.log(`Checked ${files.size} station exteriors, pack sizes, selective loading and retry.`);
