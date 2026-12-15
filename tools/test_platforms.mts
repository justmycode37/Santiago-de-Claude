// Tests for platform tiles (src/platform-tiles.ts), platformKey (src/util.ts), and boarding-point words (src/platform-word.ts).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { create, toBinary } from '@bufbuild/protobuf';
import { BinaryWriter } from '@bufbuild/protobuf/wire';
import { MetaSchema, PlatformTileSchema } from '../src/gen/kante/v1/engine_pb.js';
import { QuayNoun, QuayPrecision as PRECISION } from '../src/gen/kante/v1/engine_api.js';
import { PLATFORM_TILE_FORMAT, dotEdges, edgeNamed, modeOf, platformTileStations, platformTiles, readPlatformTile, tileBox, tileOf, tilePlatformSource, tileUrl, tilesOfBox, type Box, type TileSetInfo, type TileSourceHost } from '../src/platform-tiles.ts';
import { kindWord, platformWordOf } from '../src/platform-word.ts';
import { categoryMode } from '../src/line-colors.ts';
import { platformKey } from '../src/util.ts';
import type { StationId } from '../src/station-id.ts';
import type { VehicleKind } from '../src/vehicle-kind.ts';

const sid = (s: string) => s as StationId, pbCoord = ([lon, lat]: readonly [number, number]) => ({ latE7: Math.round(lat * 1e7), lonE7: Math.round(lon * 1e7) });
type InEdge = { id?: string; sloid?: string; label?: string; sectors?: string; pos: readonly [number, number]; bearing?: number; level?: number; precision?: number; source?: string; modes?: number[] };
type InStation = { id: string; name?: string; pos: readonly [number, number]; modes?: number[]; edges?: InEdge[] };
const encodeTile = (stations: InStation[]) => toBinary(PlatformTileSchema, create(PlatformTileSchema, {
  stations: stations.map((s) => ({ id: s.id, name: s.name ?? '', pos: pbCoord(s.pos), modes: s.modes ?? [],
    edges: (s.edges ?? []).map((e) => ({ id: e.id ?? '', sloid: e.sloid ?? '', label: e.label ?? '', sectors: e.sectors ?? '', pos: pbCoord(e.pos), bearing: e.bearing, level: e.level, precision: e.precision ?? 0, source: e.source ?? '', modes: e.modes ?? [] })) })),
}));

// ---- grid, addressing, meta ----
const bernTile = tileOf([7.4391, 46.9488], 12), bb = tileBox(bernTile), atEdge: Box = [bb[0] + 0.001, bb[1] + 0.02, bb[0] + 0.01, bb[3] - 0.02];
assert.deepEqual([bernTile, tileOf([13.3695, 52.5251], 12), tileOf([0, 0], 0), tileOf([180, -89], 3), tileOf([-180, 89], 3)], [{ z: 12, x: 2132, y: 1441 }, { z: 12, x: 2200, y: 1343 }, { z: 0, x: 0, y: 0 }, { z: 3, x: 7, y: 7 }, { z: 3, x: 0, y: 0 }]);
assert.ok(bb[0] <= 7.4391 && 7.4391 < bb[2] && bb[1] <= 46.9488 && 46.9488 < bb[3]);
assert.deepEqual([tileOf([(bb[0] + bb[2]) / 2, (bb[1] + bb[3]) / 2], 12), tilesOfBox([bb[0] + 0.03, bb[1] + 0.02, bb[2] - 0.03, bb[3] - 0.02], 12), tilesOfBox(atEdge, 12), tilesOfBox(atEdge, 12, 0), tilesOfBox([7.3, 46.9, 7.6, 47], 12, 0).length, tilesOfBox([7.3, 46.9, 7.6, 47], 12).length],
  [bernTile, [bernTile], [{ z: 12, x: bernTile.x - 1, y: bernTile.y }, bernTile], [bernTile], 12, 15]);
const SET: TileSetInfo = { kind: 'platforms', path: '/tiles/platforms/aaaa000011112222', zoom: 12, format: PLATFORM_TILE_FORMAT, bounds: [5.7, 45.6, 17.2, 55.1] };
assert.equal(tileUrl('https://kante.example', SET, bernTile), 'https://kante.example/tiles/platforms/aaaa000011112222/12/2132/1441.pf1');
const meta = (tiles: object[]) => create(MetaSchema, { tiles } as object);
assert.deepEqual(platformTiles(meta([{ kind: 'places', path: '/tiles/places/aa', zoom: 10, format: 'pl1' }, { kind: 'platforms', path: SET.path, zoom: 12, format: 'pf1', bounds: { southWest: pbCoord([5.7, 45.6]), northEast: pbCoord([17.2, 55.1]) } }])), SET);
for (const bad of [meta([]), null, meta([{ kind: 'platforms', path: '/tiles/x', zoom: 12, format: 'pf2' }]), meta([{ kind: 'platforms', path: 'https://x/y', zoom: 12, format: 'pf1' }]), meta([{ kind: 'platforms', path: '/tiles/x/', zoom: 12, format: 'pf1' }])]) assert.equal(platformTiles(bad), null);

// ---- pf1 decoder, unknown fields, unpacked modes, truncation ----
const BERLIN: InStation = { id: 'st:de:11000:900003201', name: 'S+U Berlin Hauptbahnhof', pos: [13.369545, 52.525592], modes: [1, 4, 2, 3], edges: [
  { id: 'de:11000:900003201:2:8', sloid: 'de:11000:900003201:2:8', label: '8', sectors: 'AB', pos: [13.36892, 52.52493], bearing: 91.5, level: -2, precision: PRECISION.EDGE, source: 'zhv', modes: [1, 4] },
  { id: 'de:11000:900003201:1:50', sloid: 'de:11000:900003201:1:50', label: '', pos: [13.3701, 52.5262], precision: PRECISION.EDGE, source: 'osm' },
  { id: 'delfi:900003201:x', label: '13', pos: [13.369545, 52.525592], precision: PRECISION.EDGE_AT_STATION, source: 'feed' },
  { id: 'de:11000:900003201', pos: [13.369545, 52.525592], precision: PRECISION.STATION },
] };
const DORF: InStation = { id: 'st:de:08335:6554', name: 'Dorf, Rathaus', pos: [9.01, 47.71], modes: [3], edges: [{ id: 'de:08335:6554', pos: [9.01, 47.71], precision: PRECISION.STATION }] };
const bytes = encodeTile([BERLIN, DORF]), raw = readPlatformTile(bytes), [berlin, dorf] = platformTileStations(bytes);
assert.deepEqual([raw.length, raw[0].id, raw[0].name, raw[0].modes, raw[0].edges.length, raw[0].edges[0].label, raw[0].edges[0].sectors, raw[0].edges[0].bearing, raw[0].edges[0].level, raw[0].edges[0].modes, raw[0].edges[1].bearing, raw[0].edges[1].level, raw[0].edges[1].label],
  [2, BERLIN.id, BERLIN.name, [1, 4, 2, 3], 4, '8', 'AB', 91.5, -2, [1, 4], null, null, '']);
assert.ok(Math.abs(raw[0].pos[0] - 13.369545) < 1e-7 && Math.abs(raw[0].pos[1] - 52.525592) < 1e-7);
assert.deepEqual([berlin.mode, dorf.mode, modeOf([]), modeOf([5, 3]), modeOf([7]), modeOf([2, 3]), berlin.edges.map((e) => [e.ref, e.placed]), dorf.edges.length, dorf.ll, platformTileStations(encodeTile([{ id: '', pos: [1, 1] }, { id: 'x', pos: [1, 1] }])).length, platformTileStations(new Uint8Array()).length],
  ['train', 'bus', 'bus', 'boat', 'cable', 'tram', [['8', undefined], ['', undefined], ['13', false]], 0, [9.01, 47.71], 0, 0]);
assert.deepEqual(platformTileStations(new BinaryWriter().raw(bytes).tag(30, 2).string('more').tag(31, 0).uint64(1n << 40n).tag(32, 1).double(1.5).tag(33, 5).fixed32(7).finish()), platformTileStations(bytes));
assert.deepEqual(readPlatformTile(new BinaryWriter().tag(1, 2).bytes(new BinaryWriter().tag(1, 2).string('st:de:1:1').tag(4, 0).int32(1).tag(4, 0).int32(3).finish()).finish())[0].modes, [1, 3]);
for (const cut of [1, 7, 40, bytes.length - 1]) assert.throws(() => readPlatformTile(bytes.subarray(0, cut)));

// ---- dotEdges, edgeNamed, Chur fixture ----
const P = (label: string, sectors: string, lng: number, extra: Partial<InEdge> = {}): InEdge => ({ id: `q:${label}:${sectors}`, label, sectors, pos: [lng, 47.05], precision: PRECISION.EDGE, ...extra });
const [st] = platformTileStations(encodeTile([{ id: 'st:x:1', name: 'X', pos: [8.31, 47.05], modes: [1], edges: [P('3', 'B', 8.3101), P('3', '', 8.31), P('3', 'B-D', 8.3102), P('4', 'AB', 8.311), P('4', 'CD', 8.3111), P('41/42', '', 8.312), P('41', '', 8.313), P('A', '', 8.314, { id: 'a1' }), P('A', '', 8.315, { id: 'a2' }), P('', '', 8.316, { id: 'n1' }), P('', '', 8.3161, { id: 'n2' }), P('18', '', 8.31, { precision: PRECISION.EDGE_AT_STATION }), { id: 'whole', pos: [8.31, 47.05], precision: PRECISION.STATION }] }]));
const dots = dotEdges(st.edges);
assert.deepEqual([dots.map((d) => [d.edge.ref, d.edge.sectors ?? '']), dots[0].ids, dots[1].ids, dots[0].edge.ll[0]], [[['3', ''], ['4', 'AB'], ['41/42', ''], ['41', ''], ['A', ''], ['A', ''], ['', ''], ['', '']], ['q:3:B', 'q:3:', 'q:3:B-D'], ['q:4:AB', 'q:4:CD'], 8.31]);
for (const [q, id] of [['41/42', 'q:41/42:'], ['41', 'q:41:'], [' 41/42 ', 'q:41/42:'], ['3', 'q:3:'], ['Gleis 3', 'q:3:'], ['4', 'q:4:AB'], ['18', null], ['99', null]] as const) assert.equal(edgeNamed(st, q)?.id ?? null, id);
const churBytes = new Uint8Array(fs.readFileSync(new URL('./fixtures/platforms-12-2156-1443.pf1', import.meta.url))), churRaw = readPlatformTile(churBytes), churSt = platformTileStations(churBytes), chur = churSt.find((s) => s.id === 'st:Parentch:1:sloid:9000')!;
assert.deepEqual([churRaw.length, churRaw.reduce((n, s) => n + s.edges.length, 0), churSt.reduce((n, s) => n + s.edges.length, 0), dotEdges(chur.edges).map((d) => d.edge.ref), dotEdges(chur.edges).find((d) => d.edge.ref === '11')!.ids.length, edgeNamed(chur, '12')?.id],
  [97, 233, 182, ['1', '2', '4', '5', '7', '8', '10', '9', '11', '12', '13', '14'], 4, 'ch:1:sloid:9000:6:12']);

// ---- tilePlatformSource ----
const ENG = 'https://kante.example', atUrl = (s: TileSetInfo, ll: readonly [number, number]) => tileUrl('', s, tileOf(ll, s.zoom));
const BT = atUrl(SET, BERLIN.pos), DT = atUrl(SET, DORF.pos);
function eng(files: Record<string, Uint8Array | null | number | 'slow' | 'down'>, { tiles, others, ...opts }: Partial<TileSourceHost> & { tiles?: TileSetInfo | null; others?: 'slow' } = {}) {
  const asked: string[] = [], aborted: string[] = [], slow = new Map<string, () => void>();
  let set: TileSetInfo | null = tiles === undefined ? SET : tiles, refreshed = 0;
  const src = tilePlatformSource({ engine: () => ENG, set: () => set, refresh: async () => { refreshed++; return set; }, fetch: (url, { signal }) => new Promise((ok, no) => {
    const p = url.replace(ENG, ''), f = files[p] ?? others; asked.push(p);
    const ans = (v: Uint8Array | null | number | undefined) => ok(v == null ? { status: 204, ok: true, arrayBuffer: async () => new ArrayBuffer(0) } : typeof v === 'number' ? { status: v, ok: false, arrayBuffer: async () => new ArrayBuffer(0) } : { status: 200, ok: true, arrayBuffer: async () => v.buffer.slice(v.byteOffset, v.byteOffset + v.byteLength) as ArrayBuffer });
    signal.addEventListener('abort', () => { aborted.push(p); no(new Error('aborted')); });
    if (f === 'down') no(new TypeError('fail')); else if (f === 'slow') slow.set(p, () => ans(null)); else ans(f);
  }), ...opts });
  return { src, asked, aborted, slow, setSet: (s: TileSetInfo | null) => { set = s; }, refreshed: () => refreshed };
}
{
  const e = eng({ [BT]: encodeTile([BERLIN]), [DT]: encodeTile([DORF]) });
  assert.ok(e.src.covers(sid(BERLIN.id), BERLIN.pos) && !e.src.covers(sid(BERLIN.id), null) && !e.src.covers(sid('st:x'), [2.35, 48.86]) && e.src.stationNow(sid(BERLIN.id), BERLIN.pos) === undefined);
  const s1 = await e.src.station(sid(BERLIN.id), BERLIN.pos);
  assert.ok(s1 && s1.name === BERLIN.name && s1.edges.length === 3 && e.asked.length === 1 && await e.src.station(sid(BERLIN.id), BERLIN.pos) === s1 && e.src.stationNow(sid(BERLIN.id), null) === s1);
  assert.deepEqual([await e.src.station(sid('st:de:11000:1'), BERLIN.pos), await e.src.station(sid('st:de:11000:2'), [13.9, 52.9]), await e.src.station(sid('st:de:11000:3'), [13.9, 52.9]), e.asked.length, (await e.src.station(sid(DORF.id), DORF.pos))?.edges.length, e.src.loaded().length], [null, null, null, 2, 0, 2]);
}
{
  const box: Box = [BERLIN.pos[0] - 0.004, BERLIN.pos[1] - 0.002, BERLIN.pos[0] + 0.004, BERLIN.pos[1] + 0.002], tb = tileBox(tileOf(BERLIN.pos, 12));
  const e = eng({ [BT]: encodeTile([BERLIN, { id: 'st:de:11000:77', name: 'Far', pos: [tb[0] + 0.001, tb[1] + 0.001], modes: [3], edges: [{ id: 'q', label: 'A', pos: [tb[0] + 0.001, tb[1] + 0.001], precision: 1 }] }]) });
  let told = 0; e.src.onLoaded(() => told++);
  assert.deepEqual([e.src.areaNow(box), (await e.src.area(box)).map((s) => s.id)], [{ stations: [], complete: false }, [BERLIN.id]]);
  await new Promise((r) => setTimeout(r, 0)); const n = e.asked.length;
  assert.ok(told >= 1 && e.src.areaNow(box).complete && (await e.src.area([5, 45, 18, 55])).length === 0 && e.asked.length === n);
}
{
  const e = eng({}, { others: 'slow' }), p1 = e.src.area([13.36, 52.52, 13.38, 52.53]);
  await new Promise((r) => setTimeout(r, 0));
  const askedA = [...e.asked], held = e.src.station(sid(BERLIN.id), BERLIN.pos), p2 = e.src.area([11.55, 48.13, 11.57, 48.15]);
  await new Promise((r) => setTimeout(r, 0));
  assert.ok(askedA.every((k) => k === BT || e.aborted.includes(k)) && !e.aborted.includes(BT));
  for (const k of e.asked.filter((x) => !askedA.includes(x))) e.slow.get(k)?.();
  await p2; e.slow.get(BT)?.(); assert.deepEqual([await held, (await p1).length], [null, 0]);
  const e2 = eng({ [BT]: 'slow' }), ac = new AbortController(), gone = e2.src.station(sid(BERLIN.id), BERLIN.pos, ac.signal).catch(() => 'aborted');
  await new Promise((r) => setTimeout(r, 0)); ac.abort(); assert.deepEqual([await gone, e2.aborted], ['aborted', [BT]]);
}
{
  const files: Record<string, Uint8Array> = {}, places: [number, number][] = [];
  for (let i = 0; i < 12; i++) { const ll: [number, number] = [8 + i * 0.2, 50]; places.push(ll); files[atUrl(SET, ll)] = encodeTile([{ id: 'st:de:1:' + i, name: 'S' + i, pos: ll, modes: [3], edges: [{ id: 'q' + i, pos: ll, precision: 1 }] }]); }
  const e = eng(files, { keep: 4 });
  for (const [i, ll] of places.entries()) await e.src.station(sid('st:de:1:' + i), ll);
  assert.ok(e.src.loaded().length === 4 && e.src.stationNow(sid('st:de:1:11'), null) && !e.src.stationNow(sid('st:de:1:0'), null));
  await e.src.station(sid('st:de:1:8'), places[8]); await e.src.station(sid('st:de:1:0'), places[0]);
  assert.ok(e.src.stationNow(sid('st:de:1:8'), null) && !e.src.stationNow(sid('st:de:1:9'), null));
  const box: Box = [places[0][0] - 0.001, 49.999, places[0][0] + 0.001, 50.001];
  assert.equal((await e.src.area(box)).length, 1);
  for (const [i, ll] of places.entries()) if (i > 0) await e.src.station(sid('st:de:1:' + i), ll);
  assert.ok(e.src.areaNow(box).complete && e.src.loaded().length <= 8);
}
{
  const NEW: TileSetInfo = { ...SET, path: '/tiles/platforms/bbbb000011112222' }; let n = 0;
  const e = eng({ [BT]: 404, [DT]: 404, [atUrl(NEW, BERLIN.pos)]: encodeTile([BERLIN]), [atUrl(NEW, DORF.pos)]: encodeTile([DORF]) }, { refresh: async () => { n++; e.setSet(NEW); return NEW; } });
  const [a, b] = await Promise.all([e.src.station(sid(BERLIN.id), BERLIN.pos), e.src.station(sid(DORF.id), DORF.pos)]);
  assert.deepEqual([a?.id, b?.id, n], [BERLIN.id, DORF.id, 1]);
  const e2 = eng({ [BT]: 404 }); await assert.rejects(() => e2.src.station(sid(BERLIN.id), BERLIN.pos)); await assert.rejects(() => e2.src.station(sid(BERLIN.id), BERLIN.pos));
  assert.deepEqual([e2.asked.length, e2.refreshed(), e2.src.stationNow(sid(BERLIN.id), BERLIN.pos)], [1, 1, undefined]);
  const e3 = eng({ [BT]: 'down', [DT]: encodeTile([DORF]) }); await assert.rejects(() => e3.src.station(sid(BERLIN.id), BERLIN.pos));
  assert.equal((await e3.src.area([DORF.pos[0] - 0.001, DORF.pos[1] - 0.001, DORF.pos[0] + 0.001, DORF.pos[1] + 0.001])).length, 1);
  const e4 = eng({ [BT]: new Uint8Array([0x0a, 0x7f, 1, 2]) }); await assert.rejects(() => e4.src.station(sid(BERLIN.id), BERLIN.pos)); assert.equal(e4.src.loaded().length, 0);
  for (const opts of [{ tiles: null }, { tiles: { ...SET, format: 'pf2' } }, { engine: () => '' }] as const) { const ex = eng({}, opts); assert.ok(!ex.src.covers(sid(BERLIN.id), BERLIN.pos) && await ex.src.station(sid(BERLIN.id), BERLIN.pos) === null && !ex.asked.length); }
  const picky = eng({ [BT]: encodeTile([BERLIN, { ...DORF, pos: BERLIN.pos }]) }, { take: (s) => s.id !== BERLIN.id });
  assert.deepEqual([await picky.src.station(sid(BERLIN.id), BERLIN.pos), (await picky.src.station(sid(DORF.id), BERLIN.pos))?.id], [null, DORF.id]);
}

// ---- platformKey & platformWordOf ----
for (const [r, k] of [['', ''], ['Gleis 12', '12'], ['Gl. 3', '3'], ['Perron 2', '2'], ['Voie 4', '4'], ['Binario 5', '5'], ['Steg 1', '1'], ['Bahnsteig 5', '5'], ['Bstg. 3', '3'], ['Bstg 3', '3'], ['Steig B', 'B'], ['Bussteig 4', '4'], ['Steig 12a', '12'], ['Steigerweg', 'STEIGERWEG']] as const) assert.equal(platformKey(r), k);
const BY_KIND: Record<VehicleKind, string> = { train: 'Platform', cable: 'Platform', boat: 'Pier', tram: 'Bay', bus: 'Bay' };
for (const kind of Object.keys(BY_KIND) as VehicleKind[]) {
  assert.equal(kindWord(kind), BY_KIND[kind]);
  for (const [noun, word] of [[QuayNoun.TRACK, 'Platform'], [QuayNoun.BAY, 'Bay'], [QuayNoun.PIER, 'Pier']] as const) assert.equal(platformWordOf({ noun }, kind).word, word);
  for (const q of [null, undefined, {}, { noun: QuayNoun.UNSPECIFIED }, { noun: QuayNoun.STOP }, { noun: QuayNoun.EDGE }]) assert.equal(platformWordOf(q, kind).word, BY_KIND[kind]);
}
for (const [cat, noun, word] of [['U', QuayNoun.TRACK, 'Platform'], ['M', QuayNoun.TRACK, 'Platform'], ['T', QuayNoun.BAY, 'Bay'], ['RE', QuayNoun.TRACK, 'Platform'], ['BAT', QuayNoun.PIER, 'Pier'], ['S', QuayNoun.STOP, 'Platform']] as const) assert.equal(platformWordOf({ noun }, categoryMode(cat)).word, word);
for (const [q, cc, want] of [[{ noun: QuayNoun.TRACK, stationId: 'st:Parentch:1:sloid:7000' }, undefined, 'ch'], [{ noun: QuayNoun.TRACK, stationId: 'st:de:11000:900003201' }, undefined, 'de'], [{ noun: QuayNoun.BAY, stationId: 'st:at:49:1349' }, undefined, 'at'], [{ noun: QuayNoun.BAY, sloid: 'ch:1:sloid:7000:1:1' }, undefined, 'ch'], [{ noun: QuayNoun.TRACK }, undefined, null], [{ noun: QuayNoun.TRACK }, 'at', 'at']] as const) assert.equal(platformWordOf(q, 'train', cc).country, want);
console.log('platforms: ok');
