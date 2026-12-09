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

// Published again while the page is open: the station's pack is gone (404), and a fresh index (past the browser's
// cache) puts the station in another pack, which is read.
const newIndex = {
  ...index,
  packs: { ...Object.fromEntries(Object.entries(index.packs).map(([f, keys]) => [f, keys.filter((k) => k !== first)])), moved: [first] },
};
requests.length = 0;
globalThis.fetch = async (url, init) => {
  const file = String(url).split('/').at(-1)!.slice(0, -5);
  requests.push(file + (init?.cache === 'no-cache' ? ' (fresh)' : ''));
  if (file === name) return new Response(null, { status: 404 });
  if (file === 'index') return new Response(JSON.stringify(newIndex));
  if (file === 'moved') return new Response(JSON.stringify({ stations: { [first]: station } }));
  return new Response(read(file));
};
assert.deepEqual(await loadStationExterior(first), a);
assert.deepEqual(requests.splice(0), [name, 'index (fresh)', 'moved (fresh)']);
// Still gone after the fresh index: no exterior now, and no loop of requests.
globalThis.fetch = async (url) => {
  requests.push(String(url).split('/').at(-1)!.slice(0, -5));
  return new Response(null, { status: 404 });
};
assert.equal(await loadStationExterior(second), undefined);
assert(requests.length <= 3, requests.join());
// Two stations whose packs went at the same time: one fresh index between them, and their new pack read once.
const stationB = (JSON.parse(read(name)) as { stations: Record<string, Station> }).stations[second];
const together = {
  ...index,
  packs: { ...Object.fromEntries(Object.entries(index.packs).map(([f, keys]) => [f, keys.filter((k) => k !== first && k !== second)])), together: [first, second] },
};
requests.length = 0;
globalThis.fetch = async (url, init) => {
  const file = String(url).split('/').at(-1)!.slice(0, -5), fresh = init?.cache === 'no-cache';
  requests.push(file + (fresh ? ' (fresh)' : ''));
  await new Promise((r) => setTimeout(r, file === 'index' && fresh ? 20 : 1));
  if (file === 'index') return new Response(JSON.stringify(fresh ? together : newIndex));
  if (file === 'together') return new Response(JSON.stringify({ stations: { [first]: station, [second]: stationB } }));
  return new Response(null, { status: 404 });
};
const [c, d] = await Promise.all([loadStationExterior(first), loadStationExterior(second)]);
assert(c?.length && d?.length);
assert.deepEqual(requests.sort(), ['index', 'index (fresh)', 'moved', name, 'together (fresh)'].sort());
console.log(`Checked ${files.size} station exteriors, pack sizes, selective loading and retry.`);
