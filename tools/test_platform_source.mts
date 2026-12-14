// Tests for where the platforms come from (src/platform-source.ts): the tiles' addresses (the web map's grid, a
// station in the tile of its own place, a box widened by a station's reach), the set a meta lists, and the choice
// between sources. Offline; exit code 1 on any failure.
//
//   node tools/test_platform_source.mts
import { create } from '@bufbuild/protobuf';
import { MetaSchema } from '../src/gen/kante/v1/engine_pb.js';
import { PLATFORM_TILE_FORMAT, platformTiles, sourceFor, tileBox, tileOf, tileOfStation, tilesOfBox, tileUrl, type PlatformSource, type SourceStation, type TileSetInfo } from '../src/platform-source.ts';
import { stationId, uicOf, type StationId } from '../src/station-id.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);

// ---- the grid: the web map's (the same tiles as the base map's at that zoom)
check(same(tileOf([7.4391, 46.9488], 12), { z: 12, x: 2132, y: 1441 }), 'Bern at zoom 12');
check(same(tileOf([13.3695, 52.5251], 12), { z: 12, x: 2200, y: 1343 }), 'Berlin Hbf at zoom 12');
check(same(tileOf([0, 0], 0), { z: 0, x: 0, y: 0 }) && same(tileOf([180, -89], 3), { z: 3, x: 7, y: 7 }) && same(tileOf([-180, 89], 3), { z: 3, x: 0, y: 0 }), 'the ends of the world stay on the grid');
const t = tileOf([7.4391, 46.9488], 12), b = tileBox(t);
check(b[0] <= 7.4391 && 7.4391 < b[2] && b[1] <= 46.9488 && 46.9488 < b[3], 'a tile\'s box holds the place it was found by');
check(same(tileOf([(b[0] + b[2]) / 2, (b[1] + b[3]) / 2], 12), t), 'and its middle is in it');

// ---- a box: the tiles it touches once widened by a station's reach
const inside: [number, number, number, number] = [b[0] + 0.03, b[1] + 0.02, b[2] - 0.03, b[3] - 0.02];
check(same(tilesOfBox(inside, 12), [t]), 'a box well inside a tile: that tile');
const atEdge: [number, number, number, number] = [b[0] + 0.001, b[1] + 0.02, b[0] + 0.01, b[3] - 0.02];
check(same(tilesOfBox(atEdge, 12), [{ z: 12, x: t.x - 1, y: t.y }, t]), 'a box a hundred metres from the tile\'s edge: the neighbour too (a station filed there may reach in)');
check(same(tilesOfBox(atEdge, 12, 0), [t]), 'without the reach: that tile only');
check(tilesOfBox([7.3, 46.9, 7.6, 47.0], 12, 0).length === 12 && tilesOfBox([7.3, 46.9, 7.6, 47.0], 12).length === 15, 'a view of Bern: 4 by 3 tiles, and a column more for the reach (its west edge is 80 m from a tile\'s)');

// ---- addresses
const set: TileSetInfo = { kind: 'platforms', path: '/tiles/platforms/5f3a9c0e1b7d4a26', zoom: 12, format: 'pf1', bounds: null };
check(tileUrl('https://kante.example', set, t) === 'https://kante.example/tiles/platforms/5f3a9c0e1b7d4a26/12/2132/1441.pf1', 'a tile\'s address');
check(same(tileOfStation([7.4391, 46.9488], set), t), 'a station is in the tile of its own place');

// ---- the set a meta lists
const coord = (lat: number, lon: number) => ({ latE7: Math.round(lat * 1e7), lonE7: Math.round(lon * 1e7) });
const meta = (tiles: object[]) => create(MetaSchema, { tiles } as object);
const listed = platformTiles(meta([{ kind: 'places', path: '/tiles/places/aa', zoom: 10, format: 'pl1' },
  { kind: 'platforms', path: '/tiles/platforms/5f3a9c0e1b7d4a26', zoom: 12, format: PLATFORM_TILE_FORMAT, bounds: { southWest: coord(45.6, 5.7), northEast: coord(55.1, 17.2) } }]));
check(same(listed, { ...set, bounds: [5.7, 45.6, 17.2, 55.1] }), 'the platform tiles of a meta');
check(platformTiles(meta([])) === null && platformTiles(null) === null, 'none listed: the file is the source');
check(platformTiles(meta([{ kind: 'platforms', path: '/tiles/platforms/aa', zoom: 12, format: 'pf2' }])) === null, 'a format this app does not read is not used');
check(platformTiles(meta([{ kind: 'platforms', path: 'https://elsewhere.example/x', zoom: 12, format: 'pf1' }])) === null && platformTiles(meta([{ kind: 'platforms', path: '/tiles/x/', zoom: 12, format: 'pf1' }])) === null, 'a path that is not one under the engine is not used');

// ---- which source: the tiles where they are, the Swiss file for Swiss stations
const fake = (kind: string, covers: PlatformSource['covers']): PlatformSource => ({
  kind, covers,
  station: async () => null, stationNow: () => undefined, area: async (): Promise<SourceStation[]> => [], areaNow: () => ({ stations: [], complete: false }), onLoaded: () => () => {},
});
const file = fake('file', (id) => uicOf(id) !== null);
const tiles = fake('tiles', (_id, ll) => !!ll && ll[0] >= 5.7 && ll[0] <= 17.2 && ll[1] >= 45.6 && ll[1] <= 55.1);
const bern = stationId('8507000') as StationId, berlin = stationId('de:11000:900003201') as StationId;
check(sourceFor([file], bern, null)?.kind === 'file' && sourceFor([file], berlin, [13.37, 52.53]) === null, 'the file alone: Swiss stations, and none for Berlin');
check(sourceFor([tiles, file], bern, [7.44, 46.95])?.kind === 'tiles' && sourceFor([tiles, file], berlin, [13.37, 52.53])?.kind === 'tiles', 'with tiles before the file: the tiles');
check(sourceFor([tiles, file], bern, null)?.kind === 'file', 'a Swiss station whose place is not known: the file still has it');

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
