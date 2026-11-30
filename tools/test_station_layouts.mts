import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';
import { loadRailLayout } from '../src/station-layout.ts';

const root = new URL('../', import.meta.url);
const win = {} as typeof globalThis;
Object.assign(globalThis, { window: win });
for (const file of ['platforms.js', 'stations3d/index.js', 'stations3d/layouts/index.js']) {
  vm.runInNewContext(await readFile(new URL(file, root), 'utf8'), { window: win });
}
const rail = Object.entries(win.PLATFORM_DATA!.stops).filter(([, stop]) => stop[1] === 't').map(([id]) => id);
const reviewed = JSON.parse(await readFile(new URL('tools/station3d_data/platform-outlines.geojson', root), 'utf8')) as {
  features: { properties: { uic: string; level: number; credit: string } }[];
};
const expected = rail.filter(id => !win.STATION3D_INDEX[id]);
assert.deepEqual([...win.STATION_LAYOUT_IDS!].sort(), expected.sort());
globalThis.fetch = async url => new Response(await readFile(new URL(String(url), root), 'utf8'));
for (const uic of expected) {
  const key = 'rail-' + uic;
  await loadRailLayout(key);
  const solid = win.STATION3D_SOLID![key], model = win.STATION3D![key];
  assert.equal(model.name, win.PLATFORM_DATA!.stops[uic][0]);
  assert(model.layoutNote && solid.levels.length && solid.labels.length, uic);
  assert(solid.tracks.length > 0, 'No mapped railway for ' + uic);
  for (const shell of solid.shell) {
    assert(shell.ring.length >= 3 && shell.ring.flat().every(Number.isFinite), uic);
    assert(Number.isFinite(shell.top) && shell.top > shell.base, uic);
  }
  assert.equal(model.graph.edges.length, 0);
  for (const slab of solid.slabs) {
    assert(solid.levels.some(l => l.id === slab.level));
    for (const ring of slab.rings) assert(ring.length >= 3 && ring.flat().every(Number.isFinite), uic);
  }
  for (const track of solid.tracks) assert(track.line.length >= 2 && track.line.flat().every(Number.isFinite), uic);
}
for (const uic of new Set(reviewed.features.map(f => f.properties.uic))) {
  const features = reviewed.features.filter(f => f.properties.uic === uic);
  const pack = JSON.parse(await readFile(new URL('stations3d/layouts/' + uic.slice(0, 5) + '.json', root), 'utf8'));
  const indices: number[] = pack.stations[uic].officialSlabs;
  const solid = win.STATION3D_SOLID!['rail-' + uic];
  assert.equal(indices?.length, features.length, uic);
  assert.equal(new Set(indices).size, indices.length, uic);
  for (const [i, { properties }] of features.entries()) {
    assert.equal(solid.slabs[indices[i]]?.level, properties.level, uic);
    assert(solid.attribution?.includes(properties.credit), uic);
  }
}
console.log(expected.length + ' generated station layouts loaded and checked');
