// Tests for platform tiles (src/platform-tiles.ts), platformKey (src/util.ts), and boarding-point words (src/platform-word.ts).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { create } from '@bufbuild/protobuf';
import { BinaryWriter } from '@bufbuild/protobuf/wire';
import { MetaSchema } from '../src/gen/kante/v1/engine_pb.js';
import { QuayNoun, QuayPrecision as PRECISION } from '../src/gen/kante/v1/engine_api.js';
import {
  PLATFORM_TILE_FORMAT, anyEdgeIn, dotEdges, edgeNamed, edgesIn, filePlatformSource, modeOf, platformTileStations,
  platformTiles, readPlatformTile, sourceFor, tileBox, tileOf, tileOfStation, tilePlatformSource, tileUrl, tilesOfBox,
  type Box, type PlatformSource, type SourceStation, type TileSetInfo, type TileSourceHost,
} from '../src/platform-tiles.ts';
import { PlatformIndex } from '../src/platform-index.ts';
import { packPlatforms, unpackPlatforms } from '../src/platform-pack.ts';
import { kindWord, platformWordOf } from '../src/platform-word.ts';
import { categoryMode } from '../src/line-colors.ts';
import { stationId, uicOf, type StationId } from '../src/station-id.ts';
import { platformKey } from '../src/util.ts';
import type { VehicleKind } from '../src/vehicle-kind.ts';
import { BERLIN_ST as BERLIN, DORF_ST as DORF, checkDeep, checkEq, checkFn, checkFnN, encodeTile, pbCoord, tick, type InEdge, type InStation } from './dach-test-helpers.mts';

const sid = (s: string) => s as StationId;

// ---- grid, addressing, meta, sourceFor ----
{
  const bernTile = tileOf([7.4391, 46.9488], 12), bb = tileBox(bernTile);
  const inside: Box = [bb[0] + 0.03, bb[1] + 0.02, bb[2] - 0.03, bb[3] - 0.02], atEdge: Box = [bb[0] + 0.001, bb[1] + 0.02, bb[0] + 0.01, bb[3] - 0.02];
  const set: TileSetInfo = { kind: 'platforms', path: '/tiles/platforms/5f3a9c0e1b7d4a26', zoom: 12, format: PLATFORM_TILE_FORMAT, bounds: null };
  const meta = (tiles: object[]) => create(MetaSchema, { tiles } as object);
  const fake = (kind: PlatformSource['kind'], covers: PlatformSource['covers']): PlatformSource => ({
    kind, covers, station: async () => null, stationNow: () => undefined, area: async () => [], areaNow: () => ({ stations: [], complete: false }), onLoaded: () => () => {},
  });
  const file = fake('file', (id) => uicOf(id) !== null), tiles = fake('tiles', (_id, ll) => !!ll && ll[0] >= 5.7 && ll[0] <= 17.2 && ll[1] >= 45.6 && ll[1] <= 55.1);
  const bern = stationId('8507000')!, berlin = stationId('de:11000:900003201')!;
  checkFnN(tileOf, [
    [[[7.4391, 46.9488], 12], { z: 12, x: 2132, y: 1441 }], [[[13.3695, 52.5251], 12], { z: 12, x: 2200, y: 1343 }],
    [[[0, 0], 0], { z: 0, x: 0, y: 0 }], [[[180, -89], 3], { z: 3, x: 7, y: 7 }], [[[-180, 89], 3], { z: 3, x: 0, y: 0 }],
    [[[(bb[0] + bb[2]) / 2, (bb[1] + bb[3]) / 2], 12], bernTile],
  ], 'tileOf');
  checkFn(platformTiles, [
    [meta([{ kind: 'places', path: '/tiles/places/aa', zoom: 10, format: 'pl1' }, { kind: 'platforms', path: set.path, zoom: 12, format: PLATFORM_TILE_FORMAT, bounds: { southWest: pbCoord([5.7, 45.6]), northEast: pbCoord([17.2, 55.1]) } }]), { ...set, bounds: [5.7, 45.6, 17.2, 55.1] }],
    [meta([]), null], [null, null], [meta([{ kind: 'platforms', path: '/tiles/platforms/aa', zoom: 12, format: 'pf2' }]), null],
    [meta([{ kind: 'platforms', path: 'https://elsewhere.example/x', zoom: 12, format: 'pf1' }]), null], [meta([{ kind: 'platforms', path: '/tiles/x/', zoom: 12, format: 'pf1' }]), null],
  ], 'platformTiles');
  checkFnN((s: PlatformSource[], id: StationId, ll: [number, number] | null) => sourceFor(s, id, ll)?.kind, [
    [[[file], bern, null], 'file'], [[[file], berlin, [13.37, 52.53]], undefined], [[[tiles, file], bern, [7.44, 46.95]], 'tiles'],
    [[[tiles, file], berlin, [13.37, 52.53]], 'tiles'], [[[tiles, file], bern, null], 'file'],
  ], 'sourceFor');
  checkDeep([
    [tilesOfBox(inside, 12), [bernTile], 'box inside tile'], [tilesOfBox(atEdge, 12), [{ z: 12, x: bernTile.x - 1, y: bernTile.y }, bernTile], 'box near edge includes neighbour'],
    [tilesOfBox(atEdge, 12, 0), [bernTile], 'zero reach'], [tileOfStation([7.4391, 46.9488], set), bernTile, 'station maps to tile'],
  ]);
  checkEq([
    [bb[0] <= 7.4391 && 7.4391 < bb[2] && bb[1] <= 46.9488 && 46.9488 < bb[3], true, 'tile box holds point'],
    [tilesOfBox([7.3, 46.9, 7.6, 47.0], 12, 0).length, 12, 'Bern 4x3 without reach'], [tilesOfBox([7.3, 46.9, 7.6, 47.0], 12).length, 15, 'Bern +1 col with reach'],
    [tileUrl('https://kante.example', set, bernTile), 'https://kante.example/tiles/platforms/5f3a9c0e1b7d4a26/12/2132/1441.pf1', 'tile URL'],
  ]);
}

// ---- pf1 decoder, independent wire encoding, unknown fields, unpacked modes, truncation ----
{
  const bytes = encodeTile([BERLIN, DORF]), raw = readPlatformTile(bytes), [berlin, dorf] = platformTileStations(bytes);
  checkFn(modeOf, [[[], 'bus'], [[5, 3], 'boat'], [[7], 'cable'], [[2, 3], 'tram']], 'modeOf');
  checkEq([
    [raw.length, 2, '2 raw stations'], [raw[0].id, BERLIN.id, 'Berlin id'], [raw[0].name, BERLIN.name, 'Berlin name'], [raw[0].edges.length, 4, 'raw edges incl station'],
    [Math.abs(raw[0].pos[0] - 13.369545) < 1e-7 && Math.abs(raw[0].pos[1] - 52.525592) < 1e-7, true, 'pos accurate to 1e-7'],
    [raw[0].edges[1].bearing, null, 'omitted bearing'], [raw[0].edges[1].level, null, 'omitted level'], [raw[0].edges[1].label, '', 'omitted label'],
    [berlin.mode, 'train', 'Berlin mode'], [dorf.mode, 'bus', 'Dorf mode'], [berlin.edges[2].placed, false, 'EDGE_AT_STATION placed=false'],
    [berlin.edges[0].placed, undefined, 'EDGE placed undefined'], [dorf.edges.length, 0, 'station-only 0 edges'],
    [platformTileStations(encodeTile([{ id: '', pos: [1, 1] }, { id: 'x', pos: [1, 1] }])).length, 0, 'invalid ids skipped'],
    [platformTileStations(new Uint8Array()).length, 0, 'empty tile'],
  ]);
  checkDeep([
    [raw[0].modes, [1, 4, 2, 3], 'Berlin modes'],
    [raw[0].edges[0], { id: 'de:11000:900003201:2:8', sloid: 'de:11000:900003201:2:8', label: '8', sectors: 'AB', pos: raw[0].edges[0].pos, bearing: 91.5, level: -2, precision: 1, source: 'zhv', modes: [] }, 'raw edge 0'],
    [berlin.edges.map((e) => e.ref), ['8', '', '13'], 'station stop excluded'], [dorf.ll, [9.01, 47.71], 'station-only coords'],
    [berlin.edges[0], { ref: '8', key: '8', bearing: 91.5, level: -2, ll: berlin.edges[0].ll, id: 'de:11000:900003201:2:8', registry: 'de:11000:900003201:2:8', source: 'zhv', sectors: 'AB' }, 'converted edge 0'],
  ]);
  const wireCoord = (ll: readonly [number, number]) => new BinaryWriter().tag(1, 5).sfixed32(Math.round(ll[1] * 1e7)).tag(2, 5).sfixed32(Math.round(ll[0] * 1e7)).finish();
  const wireEdge = (e: InEdge, extra = false) => {
    const w = new BinaryWriter().tag(1, 2).string(e.id ?? '');
    if (e.sloid) w.tag(2, 2).string(e.sloid); if (e.label) w.tag(3, 2).string(e.label); if (e.sectors) w.tag(4, 2).string(e.sectors);
    w.tag(5, 2).bytes(wireCoord(e.pos));
    if (e.bearing != null) w.tag(6, 5).float(e.bearing); if (e.level != null) w.tag(7, 5).float(e.level);
    w.tag(8, 0).int32(e.precision ?? 0); if (e.source) w.tag(9, 2).string(e.source);
    return (extra ? w.tag(20, 2).string('later').tag(21, 0).uint64(1n << 40n).tag(22, 1).double(1.5).tag(23, 5).fixed32(7) : w).finish();
  };
  const wireStation = (s: InStation, extra = false, packed = true) => {
    const w = new BinaryWriter().tag(1, 2).string(s.id).tag(2, 2).string(s.name ?? '').tag(3, 2).bytes(wireCoord(s.pos));
    if (packed) { const m = new BinaryWriter(); for (const x of s.modes ?? []) m.int32(x); w.tag(4, 2).bytes(m.finish()); }
    else for (const x of s.modes ?? []) w.tag(4, 0).int32(x);
    for (const e of s.edges ?? []) w.tag(5, 2).bytes(wireEdge(e, extra));
    return (extra ? w.tag(30, 2).string('more') : w).finish();
  };
  const wireTile = (extra: boolean, packed = true) => new BinaryWriter().tag(1, 2).bytes(wireStation(BERLIN, extra, packed)).tag(1, 2).bytes(wireStation(DORF, extra, packed)).finish();
  assert.ok(Buffer.from(wireTile(false)).equals(Buffer.from(bytes)), 'BinaryWriter matches byte for byte');
  checkDeep([[platformTileStations(wireTile(true)), platformTileStations(bytes), 'unknown fields skipped'], [platformTileStations(wireTile(false, false)), platformTileStations(bytes), 'unpacked modes match packed']]);
  for (const cut of [1, 7, 40, bytes.length - 1]) assert.throws(() => readPlatformTile(bytes.subarray(0, cut)), `truncated at ${cut} throws`);
}

// ---- tilePlatformSource ----
const SET: TileSetInfo = { kind: 'platforms', path: '/tiles/platforms/aaaa000011112222', zoom: 12, format: PLATFORM_TILE_FORMAT, bounds: [5.7, 45.6, 17.2, 55.1] };
const ENGINE = 'https://kante.example', atUrl = (set: TileSetInfo, ll: readonly [number, number]) => tileUrl('', set, tileOf(ll, set.zoom));
const BERLIN_TILE = atUrl(SET, BERLIN.pos), DORF_TILE = atUrl(SET, DORF.pos);
const toRes = (v: Uint8Array | null | number | undefined) => v == null ? { status: 204, ok: true, arrayBuffer: async () => new ArrayBuffer(0) }
  : typeof v === 'number' ? { status: v, ok: false, arrayBuffer: async () => new ArrayBuffer(0) }
    : { status: 200, ok: true, arrayBuffer: async () => v.buffer.slice(v.byteOffset, v.byteOffset + v.byteLength) as ArrayBuffer };

function fakeEngine(files: Record<string, Uint8Array | null | number | 'slow' | 'down'>, { tiles, others, ...opts }: Partial<TileSourceHost> & { tiles?: TileSetInfo | null; others?: 'slow' } = {}) {
  const asked: string[] = [], aborted: string[] = [], slow = new Map<string, () => void>();
  let set: TileSetInfo | null = tiles === undefined ? SET : tiles, refreshed = 0;
  const src = tilePlatformSource({
    engine: () => ENGINE, set: () => set, refresh: async () => (++refreshed, set),
    fetch: (url, { signal }) => new Promise((ok, no) => {
      const p = url.replace(ENGINE, ''), f = files[p] ?? others;
      asked.push(p); signal.addEventListener('abort', () => { aborted.push(p); no(new Error('aborted')); });
      if (f === 'down') no(new TypeError('Failed to fetch')); else if (f === 'slow') slow.set(p, () => ok(toRes(null))); else ok(toRes(f));
    }),
    ...opts,
  });
  return { src, asked, aborted, slow, setSet: (s: TileSetInfo | null) => { set = s; }, refreshed: () => refreshed };
}

{
  const e = fakeEngine({ [BERLIN_TILE]: encodeTile([BERLIN]), [DORF_TILE]: encodeTile([DORF]) });
  checkEq([
    [e.src.covers(sid(BERLIN.id), BERLIN.pos), true, 'covers inside'], [e.src.covers(sid(BERLIN.id), null), false, 'no coords'],
    [e.src.covers(sid('st:x'), [2.35, 48.86]), false, 'outside bounds'], [e.src.stationNow(sid(BERLIN.id), BERLIN.pos), undefined, 'unloaded stationNow'], [e.asked.length, 0, 'no req'],
  ]);
  const st = await e.src.station(sid(BERLIN.id), BERLIN.pos), st2 = await e.src.station(sid(BERLIN.id), BERLIN.pos);
  const miss = await e.src.station(sid('st:de:11000:1'), BERLIN.pos), empty1 = await e.src.station(sid('st:de:11000:2'), [13.9, 52.9]);
  const empty2 = await e.src.station(sid('st:de:11000:3'), [13.9, 52.9]), d = await e.src.station(sid(DORF.id), DORF.pos), kept = e.src.loaded();
  checkEq([
    [st?.name, BERLIN.name, 'Berlin name'], [st?.edges.length, 3, 'Berlin edges'], [st2, st, 'repeat cached'],
    [e.src.stationNow(sid(BERLIN.id), null), st, 'stationNow no coords'], [miss, null, 'missing station'], [e.src.stationNow(sid('st:de:11000:1'), BERLIN.pos), null, 'missing stationNow'],
    [empty1, null, '204 empty'], [empty2, null, 'cached 204'], [d?.edges.length, 0, 'station-only 0 edges'], [e.asked.length, 3, '3 tiles fetched'],
    [kept.length, 2, '2 cached'], [kept.reduce((n, s) => n + s.edges.length, 0), 3, '3 edges cached'],
  ]);
  assert.deepStrictEqual(d?.ll, DORF.pos, 'station-only coords');
}

{
  const b = tileBox(tileOf(BERLIN.pos, 12)), box: Box = [BERLIN.pos[0] - 0.004, BERLIN.pos[1] - 0.002, BERLIN.pos[0] + 0.004, BERLIN.pos[1] + 0.002];
  const far: InStation = { id: 'st:de:11000:77', name: 'Far', pos: [b[0] + 0.001, b[1] + 0.001], modes: [3], edges: [{ id: 'q', label: 'A', pos: [b[0] + 0.001, b[1] + 0.001], precision: 1 }] };
  const e = fakeEngine({ [BERLIN_TILE]: encodeTile([BERLIN, far]) });
  let told = 0; e.src.onLoaded(() => told++);
  assert.deepStrictEqual(e.src.areaNow(box), { stations: [], complete: false }, 'unloaded areaNow');
  const got = await e.src.area(box); await tick();
  const before = e.asked.length; await e.src.area(box);
  const huge = await e.src.area([5, 45, 18, 55]);
  assert.deepStrictEqual(got.map((s) => s.id), [BERLIN.id], 'area returns stations inside box');
  checkEq([
    [e.asked.includes(BERLIN_TILE) && e.asked.length <= 4, true, 'area fetches touching tiles'], [told >= 1, true, 'onLoaded'],
    [e.src.areaNow(box).complete, true, 'areaNow complete'], [e.src.areaNow(box).stations.length, 1, 'areaNow station'],
    [huge.length, 0, 'country box empty'], [e.asked.length, before, 'repeat & huge make no reqs'],
  ]);
}

{
  const a: Box = [13.36, 52.52, 13.38, 52.53], b: Box = [11.55, 48.13, 11.57, 48.15], e = fakeEngine({}, { others: 'slow' });
  const first = e.src.area(a); await tick();
  const askedA = [...e.asked], held = e.src.station(sid(BERLIN.id), BERLIN.pos), second = e.src.area(b); await tick();
  const askedB = e.asked.filter((k) => !askedA.includes(k));
  for (const k of askedB) e.slow.get(k)?.();
  await second; e.slow.get(BERLIN_TILE)?.();
  const n = e.asked.length; void e.src.area(a); await tick();
  const e2 = fakeEngine({ [BERLIN_TILE]: 'slow' }), stop = new AbortController();
  const gone = e2.src.station(sid(BERLIN.id), BERLIN.pos, stop.signal).catch(() => 'cancelled');
  await tick(); stop.abort();
  checkEq([
    [askedA.length > 1 && askedA.every((k) => k === BERLIN_TILE || e.aborted.includes(k)), true, 'left-behind aborted'],
    [askedB.length >= 1 && !askedB.some((k) => e.aborted.includes(k)), true, 'new viewport continues'],
    [e.aborted.includes(BERLIN_TILE), false, 'held tile not aborted'], [await held, null, 'held resolves'],
    [(await first).length, 0, 'aborted area empty'], [e.asked.length > n && e.asked.slice(n).every((k) => e.aborted.includes(k)), true, 'aborted re-requested'],
    [await gone, 'cancelled', 'caller signal aborts'],
  ]);
  assert.deepStrictEqual(e2.aborted, [BERLIN_TILE], 'underlying fetch aborted');
}

{
  const files: Record<string, Uint8Array> = {}, places: [number, number][] = Array.from({ length: 12 }, (_, i) => [8 + i * 0.2, 50]);
  places.forEach((ll, i) => { files[atUrl(SET, ll)] = encodeTile([{ id: 'st:de:1:' + i, name: 'S' + i, pos: ll, modes: [3], edges: [{ id: 'q' + i, pos: ll, precision: 1 }] }]); });
  const e = fakeEngine(files, { keep: 4 });
  for (const [i, ll] of places.entries()) await e.src.station(sid('st:de:1:' + i), ll);
  checkEq([[e.src.loaded().length, 4, '4 kept'], [e.src.stationNow(sid('st:de:1:11'), null) !== undefined, true, 'newest kept'], [e.src.stationNow(sid('st:de:1:0'), null), undefined, 'oldest evicted']]);
  await e.src.station(sid('st:de:1:8'), places[8]); await e.src.station(sid('st:de:1:0'), places[0]);
  checkEq([[e.src.stationNow(sid('st:de:1:8'), null) !== undefined, true, 'reused kept'], [e.src.stationNow(sid('st:de:1:9'), null), undefined, 'LRU evicted'], [e.asked.length, 13, 'req 13']]);
  const box: Box = [places[0][0] - 0.001, 49.999, places[0][0] + 0.001, 50.001], shown = (await e.src.area(box)).length;
  for (const [i, ll] of places.entries()) if (i > 0) await e.src.station(sid('st:de:1:' + i), ll);
  checkEq([[shown, 1, 'viewport loaded 1'], [e.src.areaNow(box).complete, true, 'viewport never evicted'], [e.src.loaded().length <= 8, true, 'cache bounded']]);
}

{
  const NEW: TileSetInfo = { ...SET, path: '/tiles/platforms/bbbb000011112222' };
  let n = 0;
  const e = fakeEngine({ [BERLIN_TILE]: 404, [DORF_TILE]: 404, [atUrl(NEW, BERLIN.pos)]: encodeTile([BERLIN]), [atUrl(NEW, DORF.pos)]: encodeTile([DORF]) }, { refresh: async () => (++n, e.setSet(NEW), NEW) });
  const [a, b] = await Promise.all([e.src.station(sid(BERLIN.id), BERLIN.pos), e.src.station(sid(DORF.id), DORF.pos)]);
  checkEq([[a?.id, BERLIN.id, 'Berlin recovered'], [b?.id, DORF.id, 'Dorf recovered'], [n, 1, 'refreshed once']]);
  assert.deepStrictEqual(e.asked.slice().sort(), [BERLIN_TILE, DORF_TILE, atUrl(NEW, BERLIN.pos), atUrl(NEW, DORF.pos)].sort(), 'asked old & new');
  const e2 = fakeEngine({ [BERLIN_TILE]: 404 });
  await assert.rejects(() => e2.src.station(sid(BERLIN.id), BERLIN.pos), '404 fails');
  await assert.rejects(() => e2.src.station(sid(BERLIN.id), BERLIN.pos), 'backed-off fails');
  checkEq([[e2.asked.length, 1, 'backoff no refetch'], [e2.refreshed(), 1, 'refreshed once'], [e2.src.stationNow(sid(BERLIN.id), BERLIN.pos), undefined, 'failed not cached']]);
  const e3 = fakeEngine({ [BERLIN_TILE]: 'down', [DORF_TILE]: encodeTile([DORF]) });
  await assert.rejects(() => e3.src.station(sid(BERLIN.id), BERLIN.pos), 'down rejects');
  assert.strictEqual((await e3.src.area([DORF.pos[0] - 0.001, DORF.pos[1] - 0.001, DORF.pos[0] + 0.001, DORF.pos[1] + 0.001])).length, 1, 'area loaded subset');
  const e4 = fakeEngine({ [BERLIN_TILE]: new Uint8Array([0x0a, 0x7f, 1, 2]) });
  await assert.rejects(() => e4.src.station(sid(BERLIN.id), BERLIN.pos), 'corrupt rejects');
  assert.strictEqual(e4.src.loaded().length, 0, 'corrupt not cached');
  for (const [label, opts] of [['no set', { tiles: null }], ['pf2', { tiles: { ...SET, format: 'pf2' } }], ['no engine', { engine: () => '' }]] as const) {
    const ex = fakeEngine({}, opts);
    checkEq([[ex.src.covers(sid(BERLIN.id), BERLIN.pos), false, `${label}: covers`], [await ex.src.station(sid(BERLIN.id), BERLIN.pos), null, `${label}: station`], [(await ex.src.area([13.3, 52.5, 13.4, 52.6])).length, 0, `${label}: area`], [ex.asked.length, 0, `${label}: no reqs`]]);
  }
  const both = encodeTile([BERLIN, { ...DORF, pos: BERLIN.pos }]), box: Box = [BERLIN.pos[0] - 0.01, BERLIN.pos[1] - 0.01, BERLIN.pos[0] + 0.01, BERLIN.pos[1] + 0.01];
  let fetched = 0;
  const picky = fakeEngine({}, { fetch: async () => (++fetched, toRes(both)), take: (st) => st.id !== BERLIN.id }).src;
  const got = await picky.area(box), fetchedBefore = fetched; await picky.area(box);
  assert.deepStrictEqual([...new Set(got.map((s) => s.id))], [DORF.id], 'take excludes Berlin');
  checkEq([[await picky.station(sid(BERLIN.id), BERLIN.pos), null, 'take station()'], [picky.stationNow(sid(BERLIN.id), BERLIN.pos), null, 'take stationNow()'], [picky.areaNow(box).complete, true, 'filtered complete'], [fetched, fetchedBefore, 'not re-fetched']]);
}

// ---- Swiss file as a source ----
{
  const data = { date: '2026-12-01', stops: { '8503000': ['Zürich HB', 't', [[853910, 4737790, '3', 300], [853920, 4737800, '4', 300, -1]]], '8507000': ['Bern', 't', [[743902, 4694909, '2', 90], [743913, 4694883, '', null]]], '8591187': ['Zürich, Hallenbad Oerlikon', 'b', [[854361, 4742289, 'A', 10]]] } } as unknown as PlatformData;
  const pack = unpackPlatforms(packPlatforms(data))!, index = new PlatformIndex();
  let loaded: typeof pack | null = null, started = 0, told = 0, done!: () => void;
  const src = filePlatformSource({ index, pack: () => loaded, start: () => { started++; }, ready: new Promise<void>((r) => { done = r; }) });
  const bern = stationId(8507000)!, berlinId = stationId('de:11000:900003201')!, newStop = sid('st:Parentch:1:sloid:99999');
  checkFnN((id: StationId, ll: [number, number] | null) => src.covers(id, ll), [[[bern, null], true], [[sid('st:8507000'), null], true], [[berlinId, [13.37, 52.53]], false], [[sid('st:Parent8014586'), null], false], [[newStop, null], true]], 'file.covers before load');
  checkEq([[src.stationNow(bern, null), undefined, 'stationNow before load'], [started, 0, 'no load started']]);
  assert.deepStrictEqual(src.areaNow([7, 46, 8, 47]), { stations: [], complete: false }, 'areaNow incomplete');
  const asked = src.station(bern, null); src.onLoaded(() => told++); index.load(pack); loaded = pack; done();
  const st = await asked, tiles = fakeEngine({}).src;
  checkEq([
    [started, 1, 'lazy load'], [st?.id, 'st:Parentch:1:sloid:7000', 'Swiss id'], [st?.name, 'Bern', 'name'], [st?.mode, 'train', 'mode'],
    [st?.edges.length, 2, 'edge count'], [st?.edges[0].ref, '2', 'edge ref'], [st?.edges[0].bearing, 90, 'bearing'],
    [st?.edges, index.get('8507000')!.edges, 'edges identity'], [src.stationNow(bern, null), st, 'stationNow cached'], [told, 1, 'onLoaded'],
    [src.stationNow(newStop, null), null, 'unknown Swiss'], [await src.station(berlinId, null), null, 'DE null'],
    [Math.abs(st!.ll[0] - 7.439075) < 1e-6, true, 'centre midpoint'], [src.areaNow([8.5, 47.3, 8.6, 47.5]).complete, true, 'areaNow complete'], [src.covers(newStop, null), false, 'stops claiming missing'],
  ]);
  checkFn((b: [number, number, number, number]) => anyEdgeIn(pack, b), [[[743000, 4694000, 744000, 4695000], true], [[1336000, 5252000, 1338000, 5253000], false], [[743000, 4695000, 744000, 4696000], false]], 'anyEdgeIn');
  checkFnN((s: PlatformSource[], id: StationId, ll: [number, number] | null) => sourceFor(s, id, ll)?.kind, [
    [[[src], bern, [7.44, 46.95]], 'file'], [[[src], berlinId, [13.37, 52.53]], undefined], [[[src, tiles], bern, [7.44, 46.95]], 'file'],
    [[[src, tiles], bern, null], 'file'], [[[src, tiles], stationId(8503000)!, [8.54, 47.38]], 'file'], [[[src, tiles], berlinId, [13.37, 52.53]], 'tiles'],
    [[[src, tiles], sid('st:Parent8014586'), [9.177, 47.659]], 'tiles'], [[[src, tiles], newStop, [7.5, 46.9]], 'tiles'], [[[src], newStop, [7.5, 46.9]], undefined],
  ], 'sourceFor');
  checkDeep([[(await src.area([8.5, 47.3, 8.6, 47.5])).map((s) => s.name), ['Zürich HB', 'Zürich, Hallenbad Oerlikon'], 'area order'], [edgesIn(pack, [743000, 4694000, 744000, 4695000]), [2, 3], 'edgesIn Bern']]);
}

// ---- dotEdges, edgeNamed, edge modes, Chur fixture ----
{
  const P = (label: string, sectors: string, lng: number, extra: Partial<InEdge> = {}): InEdge => ({ id: `q:${label}:${sectors}`, label, sectors, pos: [lng, 47.05], precision: PRECISION.EDGE, ...extra });
  const [st] = platformTileStations(encodeTile([{
    id: 'st:x:1', name: 'X', pos: [8.31, 47.05], modes: [1],
    edges: [P('3', 'B', 8.3101), P('3', '', 8.31), P('3', 'B-D', 8.3102), P('4', 'AB', 8.311), P('4', 'CD', 8.3111), P('41/42', '', 8.312), P('41', '', 8.313), P('A', '', 8.314, { id: 'a1' }), P('A', '', 8.315, { id: 'a2' }), P('', '', 8.316, { id: 'n1' }), P('', '', 8.3161, { id: 'n2' }), P('18', '', 8.31, { precision: PRECISION.EDGE_AT_STATION }), { id: 'whole', pos: [8.31, 47.05], precision: PRECISION.STATION }],
  }]));
  const dots = dotEdges(st.edges), churBytes = new Uint8Array(fs.readFileSync(new URL('./fixtures/platforms-12-2156-1443.pf1', import.meta.url)));
  const churRaw = readPlatformTile(churBytes), churStations = platformTileStations(churBytes);
  const countEdges = (f: (e: (typeof churRaw)[0]['edges'][0]) => unknown) => churRaw.reduce((n, s) => n + s.edges.filter(f).length, 0);
  const chur = churStations.find((s) => s.id === 'st:Parentch:1:sloid:9000')!, churDots = dotEdges(chur.edges);
  const [withModes] = readPlatformTile(encodeTile([{ id: 'st:x:2', pos: [8, 47], edges: [{ id: 'm', pos: [8, 47], modes: [1, 4] }] }]));
  checkFn((name: string) => edgeNamed(st, name)?.id ?? null, [['41/42', 'q:41/42:'], ['41', 'q:41:'], [' 41/42 ', 'q:41/42:'], ['3', 'q:3:'], ['Gleis 3', 'q:3:'], ['4', 'q:4:AB'], ['18', null], ['99', null]], 'edgeNamed');
  checkDeep([
    [dots.map((d) => [d.edge.ref, d.edge.sectors ?? '']), [['3', ''], ['4', 'AB'], ['41/42', ''], ['41', ''], ['A', ''], ['A', ''], ['', ''], ['', '']], 'one dot per track'],
    [dots[0].ids, ['q:3:B', 'q:3:', 'q:3:B-D'], 'track 3 sector ids'], [dots[1].ids, ['q:4:AB', 'q:4:CD'], 'track 4 sector ids'],
    [withModes.edges[0].modes, [1, 4], 'edge own modes'], [churDots.map((d) => d.edge.ref), ['1', '2', '4', '5', '7', '8', '10', '9', '11', '12', '13', '14'], 'Chur 12 dots'],
    [[churRaw.length, countEdges(() => true), churStations.reduce((n, s) => n + s.edges.length, 0), countEdges((e) => e.sectors), countEdges((e) => e.level != null), countEdges((e) => e.bearing != null), countEdges((e) => e.sloid), countEdges((e) => e.modes.length)], [97, 233, 182, 7, 29, 96, 233, 233], 'Chur counts'],
    [[chur.name, chur.mode, chur.edges.length, chur.edges[0].id, chur.edges[0].ref, chur.edges[0].registry, chur.edges[0].source], ['Chur', 'train', 19, 'ch:1:sloid:9000:1:1', '1', 'ch:1:sloid:9000:1:1', 'atlas'], 'Chur first edge'],
  ]);
  checkEq([
    [dots[0].edge.ll[0], 8.31, 'track 3 at whole track'], [dots.filter((d) => d.edge.ref === 'A').length, 2, 'two A dots'], [dots.filter((d) => !d.edge.ref).length, 2, 'two unnamed'],
    [dots.some((d) => d.edge.ref === '18'), false, 'unplaced 18 omitted'], [st.edges.some((e) => e.ref === '18' && e.placed === false), true, '18 placed=false'],
    [churDots.every((d) => !d.edge.sectors), true, 'no Chur sector-only'], [churDots.find((d) => d.edge.ref === '11')!.ids.length, 4, 'Chur 11 has 4 sectors'],
    [edgeNamed(chur, '12')?.id, 'ch:1:sloid:9000:6:12', 'Chur 12'], [new Set(churRaw.flatMap((s) => s.edges.map((e) => e.precision))).size, 3, '3 precisions'],
    [churStations.some((s) => !s.edges.length) && churStations.some((s) => s.mode === 'bus') && churStations.some((s) => s.mode === 'cable'), true, 'Chur covers 0-edge/bus/cable'],
  ]);
}

// ---- platformKey & platformWordOf ----
{
  checkFn(platformKey, [
    ['', ''], ['7A-D', '7'], ['Kante H', 'H'], ['K1', 'K1'], ['–', ''], ['Gleis 12', '12'], ['Gl. 3', '3'], ['Perron 2', '2'], ['Voie 4', '4'],
    ['Binario 5', '5'], ['Steg 1', '1'], ['Bahnsteig 5', '5'], ['Bstg. 3', '3'], ['Bstg 3', '3'], ['Steig B', 'B'], ['Bussteig 4', '4'], ['Steig 12a', '12'], ['Steigerweg', 'STEIGERWEG'],
  ], 'platformKey');
  const BY_KIND: Record<VehicleKind, string> = { train: 'Platform', cable: 'Platform', boat: 'Pier', tram: 'Bay', bus: 'Bay' };
  for (const kind of Object.keys(BY_KIND) as VehicleKind[]) {
    checkEq([[kindWord(kind), BY_KIND[kind], `kindWord(${kind})`], [platformWordOf({ noun: QuayNoun.TRACK }, kind).word, 'Platform', `TRACK(${kind})`], [platformWordOf({ noun: QuayNoun.BAY }, kind).word, 'Bay', `BAY(${kind})`], [platformWordOf({ noun: QuayNoun.PIER }, kind).word, 'Pier', `PIER(${kind})`]]);
    for (const q of [null, undefined, {}, { noun: QuayNoun.UNSPECIFIED }, { noun: QuayNoun.STOP }, { noun: QuayNoun.EDGE }]) assert.strictEqual(platformWordOf(q, kind).word, BY_KIND[kind], `fallback(${kind})`);
  }
  for (const [where, cat, noun, word, before] of [
    ['Wien U1', 'U', QuayNoun.TRACK, 'Platform', 'Bay'], ['München U6', 'U', QuayNoun.TRACK, 'Platform', 'Bay'], ['Renens M1', 'M', QuayNoun.TRACK, 'Platform', 'Bay'],
    ['Zürich tram 4/5', 'T', QuayNoun.TRACK, 'Platform', 'Bay'], ['Bern tram 6', 'T', QuayNoun.BAY, 'Bay', 'Bay'], ['Zürich tram 4', 'T', QuayNoun.BAY, 'Bay', 'Bay'],
    ['Berlin RE 1', 'RE', QuayNoun.TRACK, 'Platform', 'Platform'], ['Basel Bad RE 7', 'RE', QuayNoun.TRACK, 'Platform', 'Platform'],
    ['Zürich boat', 'BAT', QuayNoun.PIER, 'Pier', 'Pier'], ['Konstanz S', 'S', QuayNoun.STOP, 'Platform', 'Platform'], ['Bern bus 10', 'B', QuayNoun.BAY, 'Bay', 'Bay'],
  ] as const) { const m = categoryMode(cat); checkEq([[platformWordOf({ noun }, m).word, word, `${where}: quay`], [kindWord(m), before, `${where}: kind`]]); }
  checkFnN((q: Parameters<typeof platformWordOf>[0], k: VehicleKind, ov?: string | null) => platformWordOf(q, k, ov).country, [
    [[{ noun: QuayNoun.TRACK, stationId: 'st:Parentch:1:sloid:7000' }, 'train'], 'ch'], [[{ noun: QuayNoun.TRACK, stationId: 'st:de:11000:900003201' }, 'train'], 'de'],
    [[{ noun: QuayNoun.BAY, stationId: 'st:at:49:1349' }, 'bus'], 'at'], [[{ noun: QuayNoun.BAY, sloid: 'ch:1:sloid:7000:1:1' }, 'bus'], 'ch'],
    [[{ noun: QuayNoun.TRACK }, 'train'], null], [[null, 'train'], null], [[{ noun: QuayNoun.TRACK }, 'train', 'at'], 'at'],
  ], 'platformWordOf.country');
}

console.log('platforms: ok');
