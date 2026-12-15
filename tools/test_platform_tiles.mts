// Tests for the two sources of platforms (docs/stop-positions.md, "Platforms from the engine's tiles"): a tile of the format "pf1"
// (src/platform-tile.ts: written (tools/platform-tile-writer.mts) and read back, read as protobuf's own writer makes it, a station of which only the
// stop is known), the engine's tiles as a source (src/platform-tiles.ts: one request for a station, an area's
// tiles, the tiles kept bounded, requests for tiles the map has left cancelled, 204, a path that is gone, a failure)
// and the Swiss file as one (src/platform-file.ts). Offline; exit code 1 on any failure.
//
//   node tools/test_platform_tiles.mts
import { BinaryWriter } from '@bufbuild/protobuf/wire';
import { PLATFORM_TILE_FORMAT, sourceFor, tileBox, tileOf, tileUrl, type Box, type TileSetInfo } from '../src/platform-source.ts';
import fs from 'node:fs';
import { dotEdges, edgeNamed, modeOf, platformTileStations, readPlatformTile } from '../src/platform-tile.ts';
import { QuayPrecision as PRECISION } from '../src/gen/kante/v1/engine_api.js';
import { writePlatformTile } from './platform-tile-writer.mts';
import { tilePlatformSource, type TileSourceHost } from '../src/platform-tiles.ts';
import { anyEdgeIn, edgesIn, filePlatformSource } from '../src/platform-file.ts';
import { PlatformIndex } from '../src/platform-index.ts';
import { packPlatforms, unpackPlatforms } from '../src/platform-pack.ts';
import { stationId, type StationId } from '../src/station-id.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);
const sid = (s: string) => s as StationId;

// ---------------------------------------------------------------- the format
console.log('a tile');
const BERLIN = { id: 'st:de:11000:900003201', name: 'S+U Berlin Hauptbahnhof', pos: [13.369545, 52.525592] as [number, number], modes: [1, 4, 2, 3],
  edges: [
    { id: 'de:11000:900003201:2:8', sloid: 'de:11000:900003201:2:8', label: '8', sectors: 'AB', pos: [13.36892, 52.52493] as [number, number], bearing: 91.5, level: -2, precision: PRECISION.EDGE, source: 'zhv' },
    { id: 'de:11000:900003201:1:50', sloid: 'de:11000:900003201:1:50', label: '', pos: [13.3701, 52.5262] as [number, number], precision: PRECISION.EDGE, source: 'osm' },
    // named, but the feed places it at the station: its name is real, its place is not its own
    { id: 'delfi:900003201:x', label: '13', pos: [13.369545, 52.525592] as [number, number], precision: PRECISION.EDGE_AT_STATION, source: 'feed' },
    // the station's own stop: no edge
    { id: 'de:11000:900003201', pos: [13.369545, 52.525592] as [number, number], precision: PRECISION.STATION },
  ] };
const DORF = { id: 'st:de:08335:6554', name: 'Dorf, Rathaus', pos: [9.01, 47.71] as [number, number], modes: [3], edges: [{ id: 'de:08335:6554', pos: [9.01, 47.71] as [number, number], precision: PRECISION.STATION }] };
const bytes = writePlatformTile([BERLIN, DORF]);
const raw = readPlatformTile(bytes);
check(raw.length === 2 && raw[0].id === BERLIN.id && raw[0].name === BERLIN.name && same(raw[0].modes, [1, 4, 2, 3]) && raw[0].edges.length === 4, 'written and read: the stations and their boarding points');
check(Math.abs(raw[0].pos[0] - 13.369545) < 1e-7 && Math.abs(raw[0].pos[1] - 52.525592) < 1e-7, 'a position to 10⁻⁷ of a degree');
check(same([raw[0].edges[0].label, raw[0].edges[0].sectors, raw[0].edges[0].sloid, raw[0].edges[0].bearing, raw[0].edges[0].level, raw[0].edges[0].precision, raw[0].edges[0].source], ['8', 'AB', 'de:11000:900003201:2:8', 91.5, -2, 1, 'zhv']), 'an edge with everything');
check(raw[0].edges[1].bearing === null && raw[0].edges[1].level === null && raw[0].edges[1].label === '', 'what is not said is not made up: no bearing, no floor, no name');
const [berlin, dorf] = platformTileStations(bytes);
check(berlin.mode === 'train' && dorf.mode === 'bus' && modeOf([]) === 'bus' && modeOf([5, 3]) === 'boat' && modeOf([7]) === 'cable' && modeOf([2, 3]) === 'tram', 'how a station is served, from what stops there');
check(berlin.edges.length === 3 && same(berlin.edges.map((e) => e.ref), ['8', '', '13']), 'the station\'s own stop is no edge');
check(same(berlin.edges[0], { ref: '8', key: '8', bearing: 91.5, level: -2, ll: berlin.edges[0].ll, id: 'de:11000:900003201:2:8', registry: 'de:11000:900003201:2:8', source: 'zhv', sectors: 'AB' }), 'an edge as the app reads it');
check(berlin.edges[2].placed === false && berlin.edges[0].placed === undefined, 'an edge the feed places at its station says so');
check(dorf.edges.length === 0 && same(dorf.ll, [9.01, 47.71]), 'a station of which only the stop is known: no edge, its own point');
check(platformTileStations(writePlatformTile([{ id: '', pos: [1, 1] }, { id: 'x', pos: [1, 1] }])).length === 0, 'a station without an id of the engine is left out');
check(platformTileStations(new Uint8Array()).length === 0, 'an empty tile');
// as protobuf's own writer makes the message (docs/engine-contract.md, "Platform tiles"): the same bytes, and fields this app does not
// know passed over
{
  const coord = (ll: readonly [number, number]) => new BinaryWriter().tag(1, 5).sfixed32(Math.round(ll[1] * 1e7)).tag(2, 5).sfixed32(Math.round(ll[0] * 1e7)).finish();
  const edge = (e: (typeof BERLIN.edges)[number], extra = false) => {
    const w = new BinaryWriter();
    w.tag(1, 2).string(e.id);
    if ('sloid' in e && e.sloid) w.tag(2, 2).string(e.sloid);
    if (e.label) w.tag(3, 2).string(e.label);
    if ('sectors' in e && e.sectors) w.tag(4, 2).string(e.sectors);
    w.tag(5, 2).bytes(coord(e.pos));
    if ('bearing' in e && e.bearing != null) w.tag(6, 5).float(e.bearing);
    if ('level' in e && e.level != null) w.tag(7, 5).float(e.level);
    w.tag(8, 0).int32(e.precision);
    if ('source' in e && e.source) w.tag(9, 2).string(e.source);
    if (extra) w.tag(20, 2).string('later').tag(21, 0).uint64(1n << 40n).tag(22, 1).double(1.5).tag(23, 5).fixed32(7);
    return w.finish();
  };
  const station = (s: typeof BERLIN, extra = false, packed = true) => {
    const w = new BinaryWriter();
    w.tag(1, 2).string(s.id).tag(2, 2).string(s.name).tag(3, 2).bytes(coord(s.pos));
    if (packed) { const m = new BinaryWriter(); for (const x of s.modes) m.int32(x); w.tag(4, 2).bytes(m.finish()); } else for (const x of s.modes) w.tag(4, 0).int32(x);
    for (const e of s.edges) w.tag(5, 2).bytes(edge(e, extra));
    if (extra) w.tag(30, 2).string('more');
    return w.finish();
  };
  const tile = (extra: boolean, packed = true) => new BinaryWriter().tag(1, 2).bytes(station(BERLIN, extra, packed)).tag(1, 2).bytes(station(DORF as unknown as typeof BERLIN, extra, packed)).finish();
  check(Buffer.from(tile(false)).equals(Buffer.from(bytes)), 'the writer here writes what protobuf\'s writer does, byte for byte');
  check(same(platformTileStations(tile(true)), platformTileStations(bytes)), 'fields added later are passed over');
  check(same(platformTileStations(tile(false, false)), platformTileStations(bytes)), 'the modes one by one, not packed: the same');
}
for (const cut of [1, 7, 40, bytes.length - 1]) {
  let threw = false;
  try { readPlatformTile(bytes.subarray(0, cut)); } catch { threw = true; }
  check(threw, `a tile cut short at ${cut} bytes is refused, not half read`);
}

// ---------------------------------------------------------------- the tiles as a source
console.log('the tiles as a source');
const SET: TileSetInfo = { kind: 'platforms', path: '/tiles/platforms/aaaa000011112222', zoom: 12, format: PLATFORM_TILE_FORMAT, bounds: [5.7, 45.6, 17.2, 55.1] };
const ENGINE = 'https://kante.example';
/** An engine's tiles: by address, the bytes, 204 (null), a status, or a promise the test settles. */
function engine(files: Record<string, Uint8Array | null | number | 'slow' | 'down'>, { tiles, others, ...opts }: Partial<TileSourceHost> & { tiles?: TileSetInfo | null; others?: 'slow' } = {}) {
  const asked: string[] = [], aborted: string[] = [], slow = new Map<string, () => void>();
  let set: TileSetInfo | null = tiles === undefined ? SET : tiles, refreshed = 0;
  const host: TileSourceHost = {
    engine: () => ENGINE, set: () => set,
    refresh: async () => { refreshed++; return set; },
    fetch: (url, { signal }) => new Promise((ok, no) => {
      asked.push(url.replace(ENGINE, ''));
      const f = files[url.replace(ENGINE, '')] ?? others;
      const answer = (v: Uint8Array | null | number | undefined) => ok(v === undefined ? { status: 204, ok: true, arrayBuffer: async () => new ArrayBuffer(0) }
        : v === null ? { status: 204, ok: true, arrayBuffer: async () => new ArrayBuffer(0) }
        : typeof v === 'number' ? { status: v, ok: false, arrayBuffer: async () => new ArrayBuffer(0) }
        : { status: 200, ok: true, arrayBuffer: async () => v.buffer.slice(v.byteOffset, v.byteOffset + v.byteLength) as ArrayBuffer });
      signal.addEventListener('abort', () => { aborted.push(url.replace(ENGINE, '')); no(new Error('aborted')); });
      if (f === 'down') no(new TypeError('Failed to fetch'));
      else if (f === 'slow') slow.set(url.replace(ENGINE, ''), () => answer(null));
      else answer(f);
    }),
    ...opts,
  };
  return { src: tilePlatformSource(host), asked, aborted, slow, setSet: (s: TileSetInfo | null) => { set = s; }, refreshed: () => refreshed };
}
const at = (set: TileSetInfo, ll: readonly [number, number]) => tileUrl('', set, tileOf(ll, set.zoom));
const BERLIN_TILE = at(SET, BERLIN.pos), DORF_TILE = at(SET, DORF.pos);
{
  const e = engine({ [BERLIN_TILE]: writePlatformTile([BERLIN]), [DORF_TILE]: writePlatformTile([DORF]) });
  check(e.src.covers(sid(BERLIN.id), BERLIN.pos) && !e.src.covers(sid(BERLIN.id), null) && !e.src.covers(sid('st:x'), [2.35, 48.86]), 'it covers a station inside its bounds whose place is known');
  check(e.src.stationNow(sid(BERLIN.id), BERLIN.pos) === undefined && e.asked.length === 0, 'nothing loaded yet, and nothing asked by looking');
  const st = await e.src.station(sid(BERLIN.id), BERLIN.pos);
  check(st?.name === BERLIN.name && st.edges.length === 3 && same(e.asked, [BERLIN_TILE]), 'a station: one request, for the tile of its own place');
  check((await e.src.station(sid(BERLIN.id), BERLIN.pos)) === st && e.src.stationNow(sid(BERLIN.id), null) === st && e.asked.length === 1, 'again, and without its place: from what is loaded');
  check((await e.src.station(sid('st:de:11000:1'), BERLIN.pos)) === null && e.src.stationNow(sid('st:de:11000:1'), BERLIN.pos) === null && e.asked.length === 1, 'a station the tile does not have: none, without another request');
  check((await e.src.station(sid('st:de:11000:2'), [13.9, 52.9])) === null && e.asked.length === 2, 'an empty tile (204): none');
  check((await e.src.station(sid('st:de:11000:3'), [13.9, 52.9])) === null && e.asked.length === 2, 'and it is kept as empty');
  const d = await e.src.station(sid(DORF.id), DORF.pos);
  check(d?.edges.length === 0 && same(d.ll, DORF.pos), 'a station of which only the stop is known comes as its point');
  const kept = e.src.loaded();
  check(e.asked.length === 3 && kept.length === 2 && kept.reduce((n, s) => n + s.edges.length, 0) === 3, 'three tiles asked; their two stations and three edges kept');
}
{
  // an area: the tiles its box touches (widened by a station's reach), the stations with an edge in it
  const t = tileOf(BERLIN.pos, 12), b = tileBox(t);
  const box: Box = [BERLIN.pos[0] - 0.004, BERLIN.pos[1] - 0.002, BERLIN.pos[0] + 0.004, BERLIN.pos[1] + 0.002];
  const far = { id: 'st:de:11000:77', name: 'Far', pos: [b[0] + 0.001, b[1] + 0.001] as [number, number], modes: [3], edges: [{ id: 'q', label: 'A', pos: [b[0] + 0.001, b[1] + 0.001] as [number, number], precision: 1 }] };
  const e = engine({ [BERLIN_TILE]: writePlatformTile([BERLIN, far]) });
  let told = 0;
  e.src.onLoaded(() => told++);
  check(same(e.src.areaNow(box), { stations: [], complete: false }) && e.asked.length === 0, 'an area not loaded: nothing now, and nothing asked by looking');
  const got = await e.src.area(box);
  check(got.length === 1 && got[0].id === BERLIN.id, 'an area: the stations with an edge inside it, not the others of the tile');
  check(e.asked.includes(BERLIN_TILE) && e.asked.length >= 1 && e.asked.length <= 4, 'asked: the tiles the box touches');
  await new Promise((r) => setTimeout(r, 0));
  check(told >= 1, 'who draws is told that more has loaded');
  check(e.src.areaNow(box).complete && e.src.areaNow(box).stations.length === 1, 'and now it is there, whole');
  const before = e.asked.length;
  await e.src.area(box);
  check(e.asked.length === before, 'the same area again: no request');
  check((await e.src.area([5, 45, 18, 55])).length === 0 && e.asked.length === before, 'a map zoomed out to countries asks for no tiles');
}
{
  // the map moves on: the requests for the tiles it has left end
  const a: Box = [13.36, 52.52, 13.38, 52.53], b: Box = [11.55, 48.13, 11.57, 48.15];
  const e = engine({}, { others: 'slow' }); // (no tile answers until the test lets it)
  const first = e.src.area(a);
  await new Promise((r) => setTimeout(r, 0));
  const askedA = [...e.asked];
  const held = e.src.station(sid(BERLIN.id), BERLIN.pos); // (someone waits for a station in one of them)
  const second = e.src.area(b);
  await new Promise((r) => setTimeout(r, 0));
  const askedB = e.asked.filter((k) => !askedA.includes(k));
  check(askedA.length > 1 && askedA.every((k) => k === BERLIN_TILE || e.aborted.includes(k)), 'the tiles the map has left are cancelled');
  check(askedB.length >= 1 && !askedB.some((k) => e.aborted.includes(k)), 'those of where it is now go on');
  for (const k of askedB) e.slow.get(k)?.();
  await second;
  check(!e.aborted.includes(BERLIN_TILE), 'but not one a station is waited for in');
  e.slow.get(BERLIN_TILE)?.();
  check((await held) === null && (await first).length === 0, 'the waiting ends with what came');
  const n = e.asked.length;
  void e.src.area(a);
  await new Promise((r) => setTimeout(r, 0));
  check(e.asked.length > n && e.asked.slice(n).every((k) => e.aborted.includes(k)), 'a cancelled tile is asked again as the map comes back: it is no failure, held back for a while');
  // a station nobody waits for any more
  const e2 = engine({ [BERLIN_TILE]: 'slow' });
  const stop = new AbortController();
  const gone = e2.src.station(sid(BERLIN.id), BERLIN.pos, stop.signal).catch(() => 'cancelled');
  await new Promise((r) => setTimeout(r, 0));
  stop.abort();
  check((await gone) === 'cancelled' && same(e2.aborted, [BERLIN_TILE]), 'a station given up (its card closed): its request ends');
}
{
  // bounded: the tiles kept are a fixed number, the least recently used going first
  const files: Record<string, Uint8Array> = {}, places: [number, number][] = [];
  for (let i = 0; i < 12; i++) {
    const ll: [number, number] = [8 + i * 0.2, 50];
    places.push(ll);
    files[at(SET, ll)] = writePlatformTile([{ id: 'st:de:1:' + i, name: 'S' + i, pos: ll, modes: [3], edges: [{ id: 'q' + i, pos: ll, precision: 1 }] }]);
  }
  const e = engine(files, { keep: 4 });
  for (const [i, ll] of places.entries()) await e.src.station(sid('st:de:1:' + i), ll);
  check(e.src.loaded().length === 4, 'twelve tiles loaded, four kept');
  check(e.src.stationNow(sid('st:de:1:11'), null) !== undefined && e.src.stationNow(sid('st:de:1:0'), null) === undefined, 'the newest are there, the oldest gone (and its stations with it)');
  await e.src.station(sid('st:de:1:8'), places[8]); // used again
  await e.src.station(sid('st:de:1:0'), places[0]);
  check(e.src.stationNow(sid('st:de:1:8'), null) !== undefined && e.src.stationNow(sid('st:de:1:9'), null) === undefined, 'one used again stays; the least recently used goes');
  check(e.asked.length === 13, 'one dropped is asked for again when it is needed');
  // the area on show is never dropped
  const box: Box = [places[0][0] - 0.001, 49.999, places[0][0] + 0.001, 50.001];
  const shown = (await e.src.area(box)).length;
  for (const [i, ll] of places.entries()) if (i > 0) await e.src.station(sid('st:de:1:' + i), ll);
  check(shown === 1 && e.src.areaNow(box).complete && e.src.loaded().length <= 4 + 4, 'the tiles of the area on show stay while others come and go');
}
{
  // a path that is gone: the engine has another build. Its meta is asked again, once, and the tiles are under the new path
  const NEW: TileSetInfo = { ...SET, path: '/tiles/platforms/bbbb000011112222' };
  const e = engine({ [BERLIN_TILE]: 404, [DORF_TILE]: 404, [at(NEW, BERLIN.pos)]: writePlatformTile([BERLIN]), [at(NEW, DORF.pos)]: writePlatformTile([DORF]) },
    { refresh: async () => { n++; e.setSet(NEW); return NEW; } });
  let n = 0;
  const [a, b] = await Promise.all([e.src.station(sid(BERLIN.id), BERLIN.pos), e.src.station(sid(DORF.id), DORF.pos)]);
  check(a?.id === BERLIN.id && b?.id === DORF.id, 'a path that is gone: the stations come from the path the meta lists now');
  check(n === 1, 'the meta is asked once for both');
  check(same(e.asked.slice().sort(), [BERLIN_TILE, DORF_TILE, at(NEW, BERLIN.pos), at(NEW, DORF.pos)].sort()), 'each tile asked once under each path');
  // the meta lists the same path still: the tile is missing, and is not asked for again at once
  const e2 = engine({ [BERLIN_TILE]: 404 });
  const r = await e2.src.station(sid(BERLIN.id), BERLIN.pos).then(() => 'answered', () => 'failed');
  const r2 = await e2.src.station(sid(BERLIN.id), BERLIN.pos).then(() => 'answered', () => 'failed');
  check(r === 'failed' && r2 === 'failed' && e2.asked.length === 1 && e2.refreshed() === 1 , 'a tile missing under the path listed: a failure, not asked again at once');
  check(e2.src.stationNow(sid(BERLIN.id), BERLIN.pos) === undefined, 'and not taken for "the station has no platforms"');
  // the engine cannot be reached
  const e3 = engine({ [BERLIN_TILE]: 'down', [DORF_TILE]: writePlatformTile([DORF]) });
  check((await e3.src.station(sid(BERLIN.id), BERLIN.pos).then(() => 'answered', () => 'failed')) === 'failed', 'no connection: the station\'s asking fails (the caller says so, or does without)');
  check((await e3.src.area([DORF.pos[0] - 0.001, DORF.pos[1] - 0.001, DORF.pos[0] + 0.001, DORF.pos[1] + 0.001])).length === 1, 'an area gives what could be loaded');
  // a tile that is not one
  const e4 = engine({ [BERLIN_TILE]: new Uint8Array([0x0a, 0x7f, 1, 2]) });
  check((await e4.src.station(sid(BERLIN.id), BERLIN.pos).then(() => 'answered', () => 'failed')) === 'failed' && e4.src.loaded().length === 0, 'bytes that are no tile are not kept');
}
{
  // no tiles listed, another format, no engine: the source covers nothing and asks nothing
  for (const [what, opts] of [['no set listed', { tiles: null }], ['a format this app does not read', { tiles: { ...SET, format: 'pf2' } }], ['no engine', { engine: () => '' }]] as const) {
    const e = engine({}, opts);
    check(!e.src.covers(sid(BERLIN.id), BERLIN.pos) && (await e.src.station(sid(BERLIN.id), BERLIN.pos)) === null && (await e.src.area([13.3, 52.5, 13.4, 52.6])).length === 0 && e.asked.length === 0, what + ': nothing covered, nothing asked');
  }
}

// ---------------------------------------------------------------- what the app keeps of a tile where its file draws
console.log('the stations a host does not take (the app: those its file has)');
{
  const both = writePlatformTile([BERLIN, { ...DORF, pos: BERLIN.pos }]);
  const fetchOf = (bytes: Uint8Array): TileSourceHost['fetch'] => async () => ({ status: 200, ok: true, arrayBuffer: async () => bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer });
  const box: Box = [BERLIN.pos[0] - 0.01, BERLIN.pos[1] - 0.01, BERLIN.pos[0] + 0.01, BERLIN.pos[1] + 0.01];
  let fetched = 0;
  const picky = engine({}, { fetch: (url, o) => { fetched++; return fetchOf(both)!(url, o); }, take: (st) => st.id !== BERLIN.id }).src;
  const got = await picky.area(box);
  check(same([...new Set(got.map((s) => s.id))], [DORF.id]) && (await picky.station(sid(BERLIN.id), BERLIN.pos)) === null && picky.stationNow(sid(BERLIN.id), BERLIN.pos) === null,
    'stations the host does not take are not kept: not in the area, not found by id');
  // (the fake engine answers every tile of the area with the same two stations: one kept of each)
  const n = fetched;
  await picky.area(box);
  check(picky.areaNow(box).complete && fetched === n, 'the tile counts as loaded all the same (it is not asked for again)');
}

// ---------------------------------------------------------------- the Swiss file as a source
console.log('the Swiss file as a source');
{
  const data = { date: '2026-12-01', stops: {
    '8503000': ['Zürich HB', 't', [[853910, 4737790, '3', 300], [853920, 4737800, '4', 300, -1]]],
    '8507000': ['Bern', 't', [[743902, 4694909, '2', 90], [743913, 4694883, '', null]]],
    '8591187': ['Zürich, Hallenbad Oerlikon', 'b', [[854361, 4742289, 'A', 10]]],
  } } as unknown as PlatformData;
  const pack = unpackPlatforms(packPlatforms(data))!;
  const index = new PlatformIndex();
  let loaded: typeof pack | null = null, started = 0, done!: () => void;
  const ready = new Promise<void>((r) => { done = r; });
  const src = filePlatformSource({ index, pack: () => loaded, start: () => { started++; }, ready });
  const bern = stationId(8507000)!, berlinId = stationId('de:11000:900003201')!;
  const newStop = sid('st:Parentch:1:sloid:99999'); // (a Swiss stop newer than the file)
  check(src.covers(bern, null) && src.covers(sid('st:8507000'), null) && !src.covers(berlinId, [13.37, 52.53]) && !src.covers(sid('st:Parent8014586'), null), 'it covers the stations with a Swiss number');
  check(src.covers(newStop, null), 'before the file has come, any Swiss number is its own to answer for');
  check(src.stationNow(bern, null) === undefined && same(src.areaNow([7, 46, 8, 47]), { stations: [], complete: false }) && started === 0, 'before the file has come: not loaded, and looking starts nothing');
  const asked = src.station(bern, null);
  check(started === 1, 'asking starts the file');
  let told = 0;
  src.onLoaded(() => told++);
  index.load(pack); loaded = pack; done();
  const st = await asked;
  check(st?.id === 'st:Parentch:1:sloid:7000' && st.name === 'Bern' && st.mode === 'train' && st.edges.length === 2 && st.edges[0].ref === '2' && st.edges[0].bearing === 90, 'a station: the file\'s stop, by its number');
  check(st!.edges === index.get('8507000')!.edges && src.stationNow(bern, null) === st, 'its edges are the file\'s own (the same indices), and it is one object');
  check(Math.abs(st!.ll[0] - 7.439075) < 1e-6, 'its place: the middle of its edges');
  check(told === 1, 'who draws is told when the file has come');
  check(src.stationNow(sid('st:Parentch:1:sloid:99999'), null) === null && (await src.station(berlinId, null)) === null, 'a station the file does not have: none');
  const zh = await src.area([8.5, 47.3, 8.6, 47.5]);
  check(same(zh.map((s) => s.name), ['Zürich HB', 'Zürich, Hallenbad Oerlikon']) && src.areaNow([8.5, 47.3, 8.6, 47.5]).complete, 'an area: the stops with an edge in it, in the order of the file');
  check(same(edgesIn(pack, [743000, 4694000, 744000, 4695000]), [2, 3]), 'the edges of an area, by their places in the file');
  check(anyEdgeIn(pack, [743000, 4694000, 744000, 4695000]) && !anyEdgeIn(pack, [1336000, 5252000, 1338000, 5253000]) && !anyEdgeIn(pack, [743000, 4695000, 744000, 4696000]), 'whether the file has anything in an area: Bern, not Berlin, not the next square');
  // which source: the file for the Swiss stops it has, as ever; the engine's tiles for every other station
  const tiles = engine({}).src;
  check(sourceFor([src], bern, [7.44, 46.95])?.kind === 'file' && sourceFor([src], berlinId, [13.37, 52.53]) === null, 'the file alone: as the app is today');
  check(sourceFor([src, tiles], bern, [7.44, 46.95])?.kind === 'file' && sourceFor([src, tiles], bern, null)?.kind === 'file' && sourceFor([src, tiles], stationId(8503000)!, [8.54, 47.38])?.kind === 'file',
    'with tiles: a Swiss stop of the file stays the file\'s');
  check(sourceFor([src, tiles], berlinId, [13.37, 52.53])?.kind === 'tiles' && sourceFor([src, tiles], sid('st:Parent8014586'), [9.177, 47.659])?.kind === 'tiles', 'a station without a Swiss number: the tiles\'');
  check(!src.covers(newStop, null) && sourceFor([src, tiles], newStop, [7.5, 46.9])?.kind === 'tiles' && sourceFor([src], newStop, [7.5, 46.9]) === null, 'a Swiss number the file has not: the tiles\', and nobody\'s without them');
}

// ---------------------------------------------------------------- what the timetable's boarding points ask of who draws them
console.log('sector parts and names (docs/stop-positions.md)');
{
  const P = (label: string, sectors: string, lng: number, extra: object = {}) => ({ id: `q:${label}:${sectors}`, label, sectors, pos: [lng, 47.05] as [number, number], precision: PRECISION.EDGE, ...extra });
  // Luzern's track 3 as the timetable has it: its parts first, the track as a whole among them; Zürich HB's 41/42
  const [st] = platformTileStations(writePlatformTile([{ id: 'st:x:1', name: 'X', pos: [8.31, 47.05], modes: [1], edges: [
    P('3', 'B', 8.3101), P('3', '', 8.3100), P('3', 'B-D', 8.3102), P('4', 'AB', 8.3110), P('4', 'CD', 8.3111),
    P('41/42', '', 8.3120), P('41', '', 8.3130), P('A', '', 8.3140, { id: 'a1' }), P('A', '', 8.3150, { id: 'a2' }), P('', '', 8.3160, { id: 'n1' }), P('', '', 8.3161, { id: 'n2' }),
    P('18', '', 8.31, { precision: PRECISION.EDGE_AT_STATION }), { id: 'whole', pos: [8.31, 47.05] as [number, number], precision: PRECISION.STATION }] }]));
  const dots = dotEdges(st.edges);
  check(same(dots.map((d) => [d.edge.ref, d.edge.sectors ?? '']), [['3', ''], ['4', 'AB'], ['41/42', ''], ['41', ''], ['A', ''], ['A', ''], ['', ''], ['', '']]),
    'one dot per track: the part without sectors (the track as a whole), else the first; in the station\'s order');
  check(same(dots[0].ids, ['q:3:B', 'q:3:', 'q:3:B-D']) && same(dots[1].ids, ['q:4:AB', 'q:4:CD']) && dots[0].edge.ll[0] === 8.31, 'the dot stands for every part (their ids), at the whole track\'s place');
  check(dots.filter((d) => d.edge.ref === 'A').length === 2 && dots.filter((d) => !d.edge.ref).length === 2, 'edges of one name that are no parts of a track, and those without a name: a dot each, as in the Swiss file');
  check(!dots.some((d) => d.edge.ref === '18') && st.edges.some((e) => e.ref === '18' && e.placed === false), 'a track named but placed at the station is no dot');
  check(edgeNamed(st, '41/42')?.id === 'q:41/42:' && edgeNamed(st, '41')?.id === 'q:41:' && edgeNamed(st, ' 41/42 ')?.id === 'q:41/42:', 'a name is matched as the timetable writes it: "41/42" is not "41" (their keys are the same)');
  check(edgeNamed(st, '3')?.id === 'q:3:' && edgeNamed(st, 'Gleis 3')?.id === 'q:3:' && edgeNamed(st, '4')?.id === 'q:4:AB', 'a track by its name: as a whole before its parts; by its key when not written the same');
  check(edgeNamed(st, '18') === null && edgeNamed(st, '99') === null, 'no edge for one that has no place of its own, or is not there');
  const [again] = readPlatformTile(writePlatformTile([{ id: 'st:x:2', pos: [8, 47], edges: [{ id: 'm', pos: [8, 47], modes: [1, 4] }] }]));
  check(same(again.edges[0].modes, [1, 4]), 'a boarding point\'s own modes (field 10) are read');
}
console.log('a tile of the engine\'s Swiss build (tools/fixtures/platforms-12-2156-1443.pf1)');
{
  const bytes = new Uint8Array(fs.readFileSync(new URL('./fixtures/platforms-12-2156-1443.pf1', import.meta.url)));
  const raw = readPlatformTile(bytes), stations = platformTileStations(bytes);
  const count = (f: (e: (typeof raw)[0]['edges'][0]) => unknown) => raw.reduce((n, s) => n + s.edges.filter(f).length, 0);
  check(raw.length === 97 && count(() => true) === 233 && stations.reduce((n, s) => n + s.edges.length, 0) === 182, '97 stations, 233 boarding points, 182 of them edges (the rest are the stations\' own points)');
  check(count((e) => e.sectors) === 7 && count((e) => e.level != null) === 29 && count((e) => e.bearing != null) === 96 && count((e) => e.sloid) === 233 && count((e) => e.modes.length) === 233,
    'every field: 7 sector parts, 29 floors, 96 bearings, a registry id and modes on every boarding point');
  const chur = stations.find((s) => s.id === 'st:Parentch:1:sloid:9000')!;
  check(chur.name === 'Chur' && chur.mode === 'train' && chur.edges[0].id === 'ch:1:sloid:9000:1:1' && chur.edges[0].ref === '1' && chur.edges[0].registry === 'ch:1:sloid:9000:1:1' && chur.edges[0].source === 'atlas', 'Chur, as the engine wrote it');
  const dots = dotEdges(chur.edges);
  check(chur.edges.length === 19 && same(dots.map((d) => d.edge.ref), ['1', '2', '4', '5', '7', '8', '10', '9', '11', '12', '13', '14']) && dots.every((d) => !d.edge.sectors),
    'Chur\'s 19 boarding points are 12 dots: one per track, the track as a whole');
  check(same(dots.find((d) => d.edge.ref === '11')!.ids.length, 4) && edgeNamed(chur, '12')?.id === 'ch:1:sloid:9000:6:12', 'tracks 11 and 12 stand for their sector parts too');
  check(new Set(raw.flatMap((s) => s.edges.map((e) => e.precision))).size === 3 && stations.some((s) => !s.edges.length) && stations.some((s) => s.mode === 'bus') && stations.some((s) => s.mode === 'cable'),
    'all three precisions; stations that are their own point only; bus, rail and cable');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
