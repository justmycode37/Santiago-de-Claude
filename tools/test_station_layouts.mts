import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';
import { loadRailLayout } from '../src/station-layout.ts';
import { StationRoute } from '../src/station-route.ts';
import { stationJourneyRoute } from '../src/station-journey-route.ts';
import { stationLayoutFile } from '../scripts/build.mts';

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
// a station's own file as the build makes it from its pack (scripts/build.mts; without the build's define, the page
// asks for stations3d/layouts/<uic>.json)
globalThis.fetch = async url => {
  const one = /^stations3d\/layouts\/(\d{7})\.json$/.exec(String(url));
  if (!one) return new Response(await readFile(new URL(String(url), root), 'utf8'));
  const pack = JSON.parse(await readFile(new URL('stations3d/layouts/' + one[1].slice(0, 5) + '.json', root), 'utf8'));
  return new Response(stationLayoutFile(pack, one[1]));
};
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
// (a station with a detailed model has no layout: its reviewed outlines are not used)
for (const uic of new Set(reviewed.features.map(f => f.properties.uic).filter(uic => !win.STATION3D_INDEX[uic]))) {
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

// A boarding walk enters from outside the model, crosses the underpass and takes the
// stairs. The final straight line to the registry point is a guess and must stay out.
const model = { ...win.STATION3D!['rail-8509251'], bbox: [-20, -20, 20, 20] as StationModel['bbox'] };
const coords = [-50, -12, -7, 0, 5, 14, 15].map(x => StationRoute.toLngLat(model, [x, 0]));
const walk = { coords, approxFrom: 5, levels: [-1, null, -1, -1, 0, null, null],
  dirs: [{ kind: 'stairs-up' as const, text: 'Take the stairs up', connector: 'stairs', coords: structuredClone(coords.slice(3, 5)) }] };
const route = stationJourneyRoute(model, { walks: [walk], boarding: true })!;
assert(Math.abs(route.points[0][0] + 32) < .01);
assert(Math.abs(route.points.at(-1)![0] - 14) < .01);
assert.deepEqual(route.points.map(p => p[2]), [-1, -1, -1, -1, 0, 0]);
assert.deepEqual(route.steps.map(s => [s.kind, s.dir]), [['walk', null], ['stairs', 'up'], ['walk', null], ['arrive', null]]);
const reversed = { coords: [...coords].reverse(), levels: [null, null, 0, -1, -1, null, -1], approxTo: 1,
  dirs: [{ kind: 'stairs-down' as const, text: 'Take the stairs down', connector: 'stairs', coords: coords.slice(3, 5).reverse() }] };
assert.equal(stationJourneyRoute(model, { walks: [reversed], boarding: false })!.steps.find(s => s.kind === 'stairs')?.dir, 'down');
const gap = { coords, approx: true };
assert.equal(stationJourneyRoute(model, { walks: [gap], boarding: true }), null);
const walks = [{ coords: coords.slice(0, 2) }, gap, { coords: coords.slice(4) }];
assert(stationJourneyRoute(model, { walks, boarding: false })!.points.at(-1)![0] < 0);
assert(stationJourneyRoute(model, { walks, boarding: true })!.points[0][0] > 0);
