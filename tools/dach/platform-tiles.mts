// Platform tiles (pf1: src/platform-tile.ts, docs/dach/contracts.md) made from the Swiss platform file, for trying and
// measuring the app's tile source (src/platform-tiles.ts) before the engine writes tiles of its own (stream T). The
// same stops and edges the page reads from platforms.bin, each station in the tile of its own place.
//
//   node tools/dach/platform-tiles.mts <out dir> [--world tools/dach/world-dach.mjs]
//
// --world: the stations a module lists (`tileStations()`: hand-made ones of Germany and Austria) beside the Swiss
// ones, and the set's bounds widened to them.
//
// Writes <out>/tiles/platforms/<hash>/<zoom>/<x>/<y>.pf1 and <out>/tileset.json: the set as an engine's meta lists
// it ({ kind, path, zoom, format, bounds }), which tools/dach/mock-engine.mjs serves. Prints what it made.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import zlib from 'node:zlib';
import { packPlatforms, unpackPlatforms } from '../../src/platform-pack.ts';
import { PlatformIndex } from '../../src/platform-index.ts';
import { writePlatformTile, PRECISION } from '../../src/platform-tile.ts';
import { PLATFORM_TILE_FORMAT, tileOf } from '../../src/platform-source.ts';
import { stationOfUic } from '../../src/station-id.ts';
import { pathToFileURL } from 'node:url';

const ZOOM = 12;
// (the API's Mode: RAIL 1, TRAM 2, BUS 3, BOAT 5, CABLEWAY 7)
const MODE: Record<string, number> = { train: 1, tram: 2, bus: 3, boat: 5, cable: 7 };

const out = process.argv[2];
if (!out) { console.error('node tools/dach/platform-tiles.mts <out dir>'); process.exit(2); }
const sandbox = { window: {} as { PLATFORM_DATA?: PlatformData } };
vm.runInNewContext(fs.readFileSync(new URL('../../platforms.js', import.meta.url), 'utf8'), sandbox);
const index = new PlatformIndex();
index.load(unpackPlatforms(packPlatforms(sandbox.window.PLATFORM_DATA!))!);

type Station = Parameters<typeof writePlatformTile>[0][number];
const tiles = new Map<string, Station[]>();
let stations = 0, edges = 0;
const box = [Infinity, Infinity, -Infinity, -Infinity];
for (const [uic, stop] of index) {
  const id = stationOfUic(uic);
  if (!id || !stop.edges.length) continue;
  const n = stop.edges.length;
  const pos: [number, number] = [stop.edges.reduce((s, e) => s + e.ll[0], 0) / n, stop.edges.reduce((s, e) => s + e.ll[1], 0) / n];
  const t = tileOf(pos, ZOOM), key = `${t.z}/${t.x}/${t.y}`;
  const list = tiles.get(key) ?? [];
  if (!list.length) tiles.set(key, list);
  list.push({ id, name: stop.name, pos, modes: [MODE[stop.mode] ?? 3],
    edges: stop.edges.map((e) => ({ label: e.ref, pos: e.ll, bearing: e.bearing, level: e.level, precision: PRECISION.EDGE, source: 'atlas' })) });
  stations++; edges += n;
  for (const e of stop.edges) { box[0] = Math.min(box[0], e.ll[0]); box[1] = Math.min(box[1], e.ll[1]); box[2] = Math.max(box[2], e.ll[0]); box[3] = Math.max(box[3], e.ll[1]); }
}
const worldAt = process.argv.indexOf('--world');
if (worldAt > 0) {
  const world = await import(pathToFileURL(path.resolve(process.argv[worldAt + 1])).href) as { tileStations(): Station[] };
  for (const s of world.tileStations()) {
    const t = tileOf(s.pos, ZOOM), key = `${t.z}/${t.x}/${t.y}`;
    const list = tiles.get(key) ?? [];
    if (!list.length) tiles.set(key, list);
    list.push(s);
    stations++; edges += s.edges?.length ?? 0;
    for (const p of [s.pos, ...(s.edges ?? []).map((e) => e.pos)]) { box[0] = Math.min(box[0], p[0]); box[1] = Math.min(box[1], p[1]); box[2] = Math.max(box[2], p[0]); box[3] = Math.max(box[3], p[1]); }
  }
}
const made = [...tiles].sort(([a], [b]) => (a < b ? -1 : 1)).map(([key, list]) => ({ key, bytes: writePlatformTile(list) }));
const hash = crypto.createHash('sha256');
for (const t of made) { hash.update(t.key); hash.update(t.bytes); }
const set = { kind: 'platforms', path: `/tiles/platforms/${hash.digest('hex').slice(0, 16)}`, zoom: ZOOM, format: PLATFORM_TILE_FORMAT,
  bounds: [Math.floor(box[0] * 100) / 100, Math.floor(box[1] * 100) / 100, Math.ceil(box[2] * 100) / 100, Math.ceil(box[3] * 100) / 100] };
let raw = 0, zipped = 0, biggest = { key: '', bytes: 0, gz: 0 };
for (const t of made) {
  const file = path.join(out, set.path.slice(1), `${t.key}.${set.format}`);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, t.bytes);
  const gz = zlib.gzipSync(t.bytes, { level: 9 }).length;
  raw += t.bytes.length; zipped += gz;
  if (t.bytes.length > biggest.bytes) biggest = { key: t.key, bytes: t.bytes.length, gz };
}
fs.writeFileSync(path.join(out, 'tileset.json'), JSON.stringify(set, null, 2) + '\n');
console.log(JSON.stringify({ set, tiles: made.length, stations, edges, bytes: raw, gzip: zipped, biggest }, null, 2));
