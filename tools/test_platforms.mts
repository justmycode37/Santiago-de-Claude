// Tests for platform tiles (src/platform-tiles.ts), platformKey (src/util.ts), and boarding-point words (src/platform-word.ts).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { create, toBinary } from '@bufbuild/protobuf';
import { BinaryWriter } from '@bufbuild/protobuf/wire';
import { MetaSchema, PlatformTileSchema } from '../src/gen/kante/v1/engine_pb.js';
import { QuayNoun, QuayPrecision as PRECISION } from '../src/gen/kante/v1/engine_api.js';
import {
  PLATFORM_TILE_FORMAT,
  anyEdgeIn,
  dotEdges,
  edgeNamed,
  edgesIn,
  filePlatformSource,
  modeOf,
  platformTileStations,
  platformTiles,
  readPlatformTile,
  sourceFor,
  tileBox,
  tileOf,
  tileOfStation,
  tilePlatformSource,
  tileUrl,
  tilesOfBox,
  type Box,
  type PlatformSource,
  type SourceStation,
  type TileSetInfo,
  type TileSourceHost,
} from '../src/platform-tiles.ts';
import { PlatformIndex } from '../src/platform-index.ts';
import { packPlatforms, unpackPlatforms } from '../src/platform-pack.ts';
import { kindWord, platformWordOf } from '../src/platform-word.ts';
import { categoryMode } from '../src/line-colors.ts';
import { stationId, uicOf, type StationId } from '../src/station-id.ts';
import { platformKey } from '../src/util.ts';
import type { VehicleKind } from '../src/vehicle-kind.ts';

const sid = (s: string) => s as StationId;
const pbCoord = ([lon, lat]: readonly [number, number]) => ({
  latE7: Math.round(lat * 1e7),
  lonE7: Math.round(lon * 1e7),
});

type InEdge = {
  id?: string;
  sloid?: string;
  label?: string;
  sectors?: string;
  pos: readonly [number, number];
  bearing?: number;
  level?: number;
  precision?: number;
  source?: string;
  modes?: number[];
};

type InStation = {
  id: string;
  name?: string;
  pos: readonly [number, number];
  modes?: number[];
  edges?: InEdge[];
};

function encodeTile(stations: InStation[]): Uint8Array {
  return toBinary(
    PlatformTileSchema,
    create(PlatformTileSchema, {
      stations: stations.map((s) => ({
        id: s.id,
        name: s.name ?? '',
        pos: pbCoord(s.pos),
        modes: s.modes ?? [],
        edges: (s.edges ?? []).map((e) => ({
          id: e.id ?? '',
          sloid: e.sloid ?? '',
          label: e.label ?? '',
          sectors: e.sectors ?? '',
          pos: pbCoord(e.pos),
          bearing: e.bearing,
          level: e.level,
          precision: e.precision ?? 0,
          source: e.source ?? '',
          modes: e.modes ?? [],
        })),
      })),
    }),
  );
}

// ---- grid, addressing, meta, sourceFor ----
{
  const bernTile = tileOf([7.4391, 46.9488], 12);
  assert.deepStrictEqual(bernTile, { z: 12, x: 2132, y: 1441 }, 'Bern at zoom 12');
  assert.deepStrictEqual(tileOf([13.3695, 52.5251], 12), { z: 12, x: 2200, y: 1343 }, 'Berlin Hbf at zoom 12');
  assert.deepStrictEqual(tileOf([0, 0], 0), { z: 0, x: 0, y: 0 }, 'zoom 0 origin');
  assert.deepStrictEqual(tileOf([180, -89], 3), { z: 3, x: 7, y: 7 }, 'south-east world edge clamped to grid');
  assert.deepStrictEqual(tileOf([-180, 89], 3), { z: 3, x: 0, y: 0 }, 'north-west world edge clamped to grid');

  const bb = tileBox(bernTile);
  assert.ok(
    bb[0] <= 7.4391 && 7.4391 < bb[2] && bb[1] <= 46.9488 && 46.9488 < bb[3],
    'tile box contains the point it was derived from',
  );
  assert.deepStrictEqual(
    tileOf([(bb[0] + bb[2]) / 2, (bb[1] + bb[3]) / 2], 12),
    bernTile,
    'tile box midpoint maps back to the same tile',
  );

  const inside: Box = [bb[0] + 0.03, bb[1] + 0.02, bb[2] - 0.03, bb[3] - 0.02];
  assert.deepStrictEqual(tilesOfBox(inside, 12), [bernTile], 'box well inside a tile: that tile only');

  const atEdge: Box = [bb[0] + 0.001, bb[1] + 0.02, bb[0] + 0.01, bb[3] - 0.02];
  assert.deepStrictEqual(
    tilesOfBox(atEdge, 12),
    [{ z: 12, x: bernTile.x - 1, y: bernTile.y }, bernTile],
    'box 100 m from tile edge includes west neighbour for station reach',
  );
  assert.deepStrictEqual(tilesOfBox(atEdge, 12, 0), [bernTile], 'without reach: only the tile itself');
  assert.strictEqual(tilesOfBox([7.3, 46.9, 7.6, 47.0], 12, 0).length, 12, 'view of Bern without reach: 4x3 tiles');
  assert.strictEqual(tilesOfBox([7.3, 46.9, 7.6, 47.0], 12).length, 15, 'view of Bern with reach: +1 west column');

  const set: TileSetInfo = {
    kind: 'platforms',
    path: '/tiles/platforms/5f3a9c0e1b7d4a26',
    zoom: 12,
    format: PLATFORM_TILE_FORMAT,
    bounds: null,
  };
  assert.strictEqual(
    tileUrl('https://kante.example', set, bernTile),
    'https://kante.example/tiles/platforms/5f3a9c0e1b7d4a26/12/2132/1441.pf1',
    'tile URL format',
  );
  assert.deepStrictEqual(tileOfStation([7.4391, 46.9488], set), bernTile, 'station maps to tile of its own position');

  const meta = (tiles: object[]) => create(MetaSchema, { tiles } as object);
  const listed = platformTiles(
    meta([
      { kind: 'places', path: '/tiles/places/aa', zoom: 10, format: 'pl1' },
      {
        kind: 'platforms',
        path: set.path,
        zoom: 12,
        format: PLATFORM_TILE_FORMAT,
        bounds: { southWest: pbCoord([5.7, 45.6]), northEast: pbCoord([17.2, 55.1]) },
      },
    ]),
  );
  assert.deepStrictEqual(listed, { ...set, bounds: [5.7, 45.6, 17.2, 55.1] }, 'platformTiles picks pf1 platforms set');
  assert.strictEqual(platformTiles(meta([])), null, 'empty meta tile list returns null');
  assert.strictEqual(platformTiles(null), null, 'null meta returns null');
  assert.strictEqual(
    platformTiles(meta([{ kind: 'platforms', path: '/tiles/platforms/aa', zoom: 12, format: 'pf2' }])),
    null,
    'unknown tile format pf2 is rejected',
  );
  assert.strictEqual(
    platformTiles(meta([{ kind: 'platforms', path: 'https://elsewhere.example/x', zoom: 12, format: 'pf1' }])),
    null,
    'external URL path is rejected',
  );
  assert.strictEqual(
    platformTiles(meta([{ kind: 'platforms', path: '/tiles/x/', zoom: 12, format: 'pf1' }])),
    null,
    'trailing-slash path is rejected',
  );

  const fake = (kind: PlatformSource['kind'], covers: PlatformSource['covers']): PlatformSource => ({
    kind,
    covers,
    station: async () => null,
    stationNow: () => undefined,
    area: async (): Promise<SourceStation[]> => [],
    areaNow: () => ({ stations: [], complete: false }),
    onLoaded: () => () => {},
  });
  const file = fake('file', (id) => uicOf(id) !== null);
  const tiles = fake(
    'tiles',
    (_id, ll) => !!ll && ll[0] >= 5.7 && ll[0] <= 17.2 && ll[1] >= 45.6 && ll[1] <= 55.1,
  );
  const bern = stationId('8507000') as StationId;
  const berlin = stationId('de:11000:900003201') as StationId;
  assert.strictEqual(sourceFor([file], bern, null)?.kind, 'file', 'file alone covers Bern');
  assert.strictEqual(sourceFor([file], berlin, [13.37, 52.53]), null, 'file alone does not cover Berlin');
  assert.strictEqual(sourceFor([tiles, file], bern, [7.44, 46.95])?.kind, 'tiles', 'tiles first picks tiles for Bern with coords');
  assert.strictEqual(sourceFor([tiles, file], berlin, [13.37, 52.53])?.kind, 'tiles', 'tiles first picks tiles for Berlin');
  assert.strictEqual(sourceFor([tiles, file], bern, null)?.kind, 'file', 'Swiss station without coords falls back to file');
}

// ---- pf1 decoder, independent wire encoding, unknown fields, unpacked modes, truncation ----
const BERLIN: InStation = {
  id: 'st:de:11000:900003201',
  name: 'S+U Berlin Hauptbahnhof',
  pos: [13.369545, 52.525592],
  modes: [1, 4, 2, 3],
  edges: [
    {
      id: 'de:11000:900003201:2:8',
      sloid: 'de:11000:900003201:2:8',
      label: '8',
      sectors: 'AB',
      pos: [13.36892, 52.52493],
      bearing: 91.5,
      level: -2,
      precision: PRECISION.EDGE,
      source: 'zhv',
    },
    {
      id: 'de:11000:900003201:1:50',
      sloid: 'de:11000:900003201:1:50',
      label: '',
      pos: [13.3701, 52.5262],
      precision: PRECISION.EDGE,
      source: 'osm',
    },
    {
      id: 'delfi:900003201:x',
      label: '13',
      pos: [13.369545, 52.525592],
      precision: PRECISION.EDGE_AT_STATION,
      source: 'feed',
    },
    {
      id: 'de:11000:900003201',
      pos: [13.369545, 52.525592],
      precision: PRECISION.STATION,
    },
  ],
};

const DORF: InStation = {
  id: 'st:de:08335:6554',
  name: 'Dorf, Rathaus',
  pos: [9.01, 47.71],
  modes: [3],
  edges: [{ id: 'de:08335:6554', pos: [9.01, 47.71], precision: PRECISION.STATION }],
};

{
  const bytes = encodeTile([BERLIN, DORF]);
  const raw = readPlatformTile(bytes);
  assert.strictEqual(raw.length, 2, 'two raw stations decoded');
  assert.strictEqual(raw[0].id, BERLIN.id, 'Berlin station id');
  assert.strictEqual(raw[0].name, BERLIN.name, 'Berlin station name');
  assert.deepStrictEqual(raw[0].modes, [1, 4, 2, 3], 'Berlin station modes');
  assert.strictEqual(raw[0].edges.length, 4, 'Berlin raw edge count includes station stop');
  assert.ok(
    Math.abs(raw[0].pos[0] - 13.369545) < 1e-7 && Math.abs(raw[0].pos[1] - 52.525592) < 1e-7,
    'station position accurate to 1e-7 deg',
  );
  assert.deepStrictEqual(
    [
      raw[0].edges[0].label,
      raw[0].edges[0].sectors,
      raw[0].edges[0].sloid,
      raw[0].edges[0].bearing,
      raw[0].edges[0].level,
      raw[0].edges[0].precision,
      raw[0].edges[0].source,
    ],
    ['8', 'AB', 'de:11000:900003201:2:8', 91.5, -2, 1, 'zhv'],
    'raw edge with all fields populated',
  );
  assert.strictEqual(raw[0].edges[1].bearing, null, 'omitted bearing stays null');
  assert.strictEqual(raw[0].edges[1].level, null, 'omitted level stays null');
  assert.strictEqual(raw[0].edges[1].label, '', 'omitted label stays empty string');

  const [berlin, dorf] = platformTileStations(bytes);
  assert.strictEqual(berlin.mode, 'train', 'Berlin mode');
  assert.strictEqual(dorf.mode, 'bus', 'Dorf mode');
  assert.strictEqual(modeOf([]), 'bus', 'empty modes default to bus');
  assert.strictEqual(modeOf([5, 3]), 'boat', 'ferry mode maps to boat');
  assert.strictEqual(modeOf([7]), 'cable', 'cable mode maps to cable');
  assert.strictEqual(modeOf([2, 3]), 'tram', 'tram mode maps to tram');
  assert.deepStrictEqual(
    berlin.edges.map((e) => e.ref),
    ['8', '', '13'],
    'station-precision stop is excluded from edges',
  );
  assert.strictEqual(berlin.edges[2].placed, false, 'EDGE_AT_STATION marks placed=false');
  assert.strictEqual(berlin.edges[0].placed, undefined, 'EDGE leaves placed undefined');
  assert.deepStrictEqual(
    berlin.edges[0],
    {
      ref: '8',
      key: '8',
      bearing: 91.5,
      level: -2,
      ll: berlin.edges[0].ll,
      id: 'de:11000:900003201:2:8',
      registry: 'de:11000:900003201:2:8',
      source: 'zhv',
      sectors: 'AB',
    },
    'converted first edge shape matches app contract',
  );
  assert.strictEqual(dorf.edges.length, 0, 'station-only stop has no edges');
  assert.deepStrictEqual(dorf.ll, [9.01, 47.71], 'station-only stop keeps its coordinates');
  assert.strictEqual(
    platformTileStations(encodeTile([{ id: '', pos: [1, 1] }, { id: 'x', pos: [1, 1] }])).length,
    0,
    'stations without valid engine ids are skipped',
  );
  assert.strictEqual(platformTileStations(new Uint8Array()).length, 0, 'empty tile yields no stations');

  // Independent BinaryWriter wire encoding: byte-for-byte equality, unknown fields inside every edge/station, unpacked modes
  const wireCoord = (ll: readonly [number, number]) =>
    new BinaryWriter().tag(1, 5).sfixed32(Math.round(ll[1] * 1e7)).tag(2, 5).sfixed32(Math.round(ll[0] * 1e7)).finish();
  const wireEdge = (e: InEdge, extra = false) => {
    const w = new BinaryWriter();
    w.tag(1, 2).string(e.id ?? '');
    if (e.sloid) w.tag(2, 2).string(e.sloid);
    if (e.label) w.tag(3, 2).string(e.label);
    if (e.sectors) w.tag(4, 2).string(e.sectors);
    w.tag(5, 2).bytes(wireCoord(e.pos));
    if (e.bearing != null) w.tag(6, 5).float(e.bearing);
    if (e.level != null) w.tag(7, 5).float(e.level);
    w.tag(8, 0).int32(e.precision ?? 0);
    if (e.source) w.tag(9, 2).string(e.source);
    if (extra) w.tag(20, 2).string('later').tag(21, 0).uint64(1n << 40n).tag(22, 1).double(1.5).tag(23, 5).fixed32(7);
    return w.finish();
  };
  const wireStation = (s: InStation, extra = false, packed = true) => {
    const w = new BinaryWriter();
    w.tag(1, 2).string(s.id).tag(2, 2).string(s.name ?? '').tag(3, 2).bytes(wireCoord(s.pos));
    if (packed) {
      const m = new BinaryWriter();
      for (const x of s.modes ?? []) m.int32(x);
      w.tag(4, 2).bytes(m.finish());
    } else {
      for (const x of s.modes ?? []) w.tag(4, 0).int32(x);
    }
    for (const e of s.edges ?? []) w.tag(5, 2).bytes(wireEdge(e, extra));
    if (extra) w.tag(30, 2).string('more');
    return w.finish();
  };
  const wireTile = (extra: boolean, packed = true) =>
    new BinaryWriter()
      .tag(1, 2)
      .bytes(wireStation(BERLIN, extra, packed))
      .tag(1, 2)
      .bytes(wireStation(DORF, extra, packed))
      .finish();

  assert.ok(
    Buffer.from(wireTile(false)).equals(Buffer.from(bytes)),
    'independent BinaryWriter matches protobuf schema encoding byte for byte',
  );
  assert.deepStrictEqual(
    platformTileStations(wireTile(true)),
    platformTileStations(bytes),
    'unknown fields 20-23 on every edge and 30 on every station are skipped',
  );
  assert.deepStrictEqual(
    platformTileStations(wireTile(false, false)),
    platformTileStations(bytes),
    'unpacked repeated modes decode identically to packed modes',
  );

  for (const cut of [1, 7, 40, bytes.length - 1]) {
    assert.throws(() => readPlatformTile(bytes.subarray(0, cut)), `truncated tile at ${cut} bytes throws`);
  }
}

// ---- tilePlatformSource ----
const SET: TileSetInfo = {
  kind: 'platforms',
  path: '/tiles/platforms/aaaa000011112222',
  zoom: 12,
  format: PLATFORM_TILE_FORMAT,
  bounds: [5.7, 45.6, 17.2, 55.1],
};
const ENGINE = 'https://kante.example';
const atUrl = (set: TileSetInfo, ll: readonly [number, number]) => tileUrl('', set, tileOf(ll, set.zoom));
const BERLIN_TILE = atUrl(SET, BERLIN.pos);
const DORF_TILE = atUrl(SET, DORF.pos);

function fakeEngine(
  files: Record<string, Uint8Array | null | number | 'slow' | 'down'>,
  { tiles, others, ...opts }: Partial<TileSourceHost> & { tiles?: TileSetInfo | null; others?: 'slow' } = {},
) {
  const asked: string[] = [];
  const aborted: string[] = [];
  const slow = new Map<string, () => void>();
  let set: TileSetInfo | null = tiles === undefined ? SET : tiles;
  let refreshed = 0;
  const host: TileSourceHost = {
    engine: () => ENGINE,
    set: () => set,
    refresh: async () => {
      refreshed++;
      return set;
    },
    fetch: (url, { signal }) =>
      new Promise((ok, no) => {
        const p = url.replace(ENGINE, '');
        asked.push(p);
        const f = files[p] ?? others;
        const answer = (v: Uint8Array | null | number | undefined) =>
          ok(
            v == null
              ? { status: 204, ok: true, arrayBuffer: async () => new ArrayBuffer(0) }
              : typeof v === 'number'
                ? { status: v, ok: false, arrayBuffer: async () => new ArrayBuffer(0) }
                : {
                    status: 200,
                    ok: true,
                    arrayBuffer: async () => v.buffer.slice(v.byteOffset, v.byteOffset + v.byteLength) as ArrayBuffer,
                  },
          );
        signal.addEventListener('abort', () => {
          aborted.push(p);
          no(new Error('aborted'));
        });
        if (f === 'down') no(new TypeError('Failed to fetch'));
        else if (f === 'slow') slow.set(p, () => answer(null));
        else answer(f);
      }),
    ...opts,
  };
  return {
    src: tilePlatformSource(host),
    asked,
    aborted,
    slow,
    setSet: (s: TileSetInfo | null) => {
      set = s;
    },
    refreshed: () => refreshed,
  };
}

// single station lookups, 204 caching, loaded()
{
  const e = fakeEngine({ [BERLIN_TILE]: encodeTile([BERLIN]), [DORF_TILE]: encodeTile([DORF]) });
  assert.strictEqual(e.src.covers(sid(BERLIN.id), BERLIN.pos), true, 'covers station inside bounds');
  assert.strictEqual(e.src.covers(sid(BERLIN.id), null), false, 'does not cover station without coords');
  assert.strictEqual(e.src.covers(sid('st:x'), [2.35, 48.86]), false, 'does not cover Paris outside bounds');
  assert.strictEqual(e.src.stationNow(sid(BERLIN.id), BERLIN.pos), undefined, 'unloaded station returns undefined');
  assert.strictEqual(e.asked.length, 0, 'stationNow triggers no request');

  const st = await e.src.station(sid(BERLIN.id), BERLIN.pos);
  assert.strictEqual(st?.name, BERLIN.name, 'fetched Berlin station name');
  assert.strictEqual(st?.edges.length, 3, 'fetched Berlin edge count');
  assert.deepStrictEqual(e.asked, [BERLIN_TILE], 'one request for Berlin tile');
  assert.strictEqual(await e.src.station(sid(BERLIN.id), BERLIN.pos), st, 'repeat lookup returns cached object');
  assert.strictEqual(e.src.stationNow(sid(BERLIN.id), null), st, 'loaded station found without coords');
  assert.strictEqual(e.asked.length, 1, 'repeat lookup triggers no second request');

  assert.strictEqual(await e.src.station(sid('st:de:11000:1'), BERLIN.pos), null, 'missing station in loaded tile returns null');
  assert.strictEqual(e.src.stationNow(sid('st:de:11000:1'), BERLIN.pos), null, 'missing station in loaded tile is null synchronously');
  assert.strictEqual(e.asked.length, 1, 'missing station in loaded tile triggers no request');

  assert.strictEqual(await e.src.station(sid('st:de:11000:2'), [13.9, 52.9]), null, '204 empty tile returns null');
  assert.strictEqual(e.asked.length, 2, 'empty tile fetched once');
  assert.strictEqual(await e.src.station(sid('st:de:11000:3'), [13.9, 52.9]), null, 'cached 204 tile returns null');
  assert.strictEqual(e.asked.length, 2, 'cached 204 tile is not re-fetched');

  const d = await e.src.station(sid(DORF.id), DORF.pos);
  assert.strictEqual(d?.edges.length, 0, 'station-only stop has 0 edges');
  assert.deepStrictEqual(d?.ll, DORF.pos, 'station-only stop keeps its coordinates');
  const kept = e.src.loaded();
  assert.strictEqual(e.asked.length, 3, 'three tiles fetched total');
  assert.strictEqual(kept.length, 2, 'two stations cached');
  assert.strictEqual(
    kept.reduce((n, s) => n + s.edges.length, 0),
    3,
    'three edges cached across loaded stations',
  );
}

// area lookups, onLoaded, caching, oversized box refusal
{
  const t = tileOf(BERLIN.pos, 12);
  const b = tileBox(t);
  const box: Box = [BERLIN.pos[0] - 0.004, BERLIN.pos[1] - 0.002, BERLIN.pos[0] + 0.004, BERLIN.pos[1] + 0.002];
  const far: InStation = {
    id: 'st:de:11000:77',
    name: 'Far',
    pos: [b[0] + 0.001, b[1] + 0.001],
    modes: [3],
    edges: [{ id: 'q', label: 'A', pos: [b[0] + 0.001, b[1] + 0.001], precision: 1 }],
  };
  const e = fakeEngine({ [BERLIN_TILE]: encodeTile([BERLIN, far]) });
  let told = 0;
  e.src.onLoaded(() => told++);
  assert.deepStrictEqual(e.src.areaNow(box), { stations: [], complete: false }, 'unloaded areaNow is empty and incomplete');
  assert.strictEqual(e.asked.length, 0, 'areaNow makes no request');

  const got = await e.src.area(box);
  assert.deepStrictEqual(
    got.map((s) => s.id),
    [BERLIN.id],
    'area returns only stations with an edge inside the box',
  );
  assert.ok(e.asked.includes(BERLIN_TILE) && e.asked.length >= 1 && e.asked.length <= 4, 'area fetches touching tiles');
  await new Promise((r) => setTimeout(r, 0));
  assert.ok(told >= 1, 'onLoaded listener notified');
  const now = e.src.areaNow(box);
  assert.strictEqual(now.complete, true, 'areaNow reports complete after load');
  assert.strictEqual(now.stations.length, 1, 'areaNow returns the loaded station');

  const before = e.asked.length;
  await e.src.area(box);
  assert.strictEqual(e.asked.length, before, 'same area again makes no request');
  assert.strictEqual((await e.src.area([5, 45, 18, 55])).length, 0, 'country-sized box returns empty');
  assert.strictEqual(e.asked.length, before, 'country-sized box fetches no tiles');
}

// aborting left tiles, keeping held station tiles, re-requesting aborted tiles immediately (no backoff), caller abort
{
  const a: Box = [13.36, 52.52, 13.38, 52.53];
  const b: Box = [11.55, 48.13, 11.57, 48.15];
  const e = fakeEngine({}, { others: 'slow' });
  const first = e.src.area(a);
  await new Promise((r) => setTimeout(r, 0));
  const askedA = [...e.asked];
  const held = e.src.station(sid(BERLIN.id), BERLIN.pos);
  const second = e.src.area(b);
  await new Promise((r) => setTimeout(r, 0));
  const askedB = e.asked.filter((k) => !askedA.includes(k));

  assert.ok(
    askedA.length > 1 && askedA.every((k) => k === BERLIN_TILE || e.aborted.includes(k)),
    'tiles left behind by map pan are aborted',
  );
  assert.ok(askedB.length >= 1 && !askedB.some((k) => e.aborted.includes(k)), 'tiles of new viewport continue');
  for (const k of askedB) e.slow.get(k)?.();
  await second;
  assert.strictEqual(e.aborted.includes(BERLIN_TILE), false, 'tile with waiting station caller is not aborted');
  e.slow.get(BERLIN_TILE)?.();
  assert.strictEqual(await held, null, 'held station resolves once its tile arrives');
  assert.strictEqual((await first).length, 0, 'aborted area resolves cleanly with loaded subset');

  const n = e.asked.length;
  void e.src.area(a);
  await new Promise((r) => setTimeout(r, 0));
  assert.ok(
    e.asked.length > n && e.asked.slice(n).every((k) => e.aborted.includes(k)),
    'aborted tiles are re-requested immediately on return (not backed off)',
  );

  const e2 = fakeEngine({ [BERLIN_TILE]: 'slow' });
  const stop = new AbortController();
  const gone = e2.src.station(sid(BERLIN.id), BERLIN.pos, stop.signal).catch(() => 'cancelled');
  await new Promise((r) => setTimeout(r, 0));
  stop.abort();
  assert.strictEqual(await gone, 'cancelled', 'station request aborts when caller signal aborts');
  assert.deepStrictEqual(e2.aborted, [BERLIN_TILE], 'underlying tile fetch is aborted');
}

// LRU eviction and keeping tiles of active viewport pinned
{
  const files: Record<string, Uint8Array> = {};
  const places: [number, number][] = [];
  for (let i = 0; i < 12; i++) {
    const ll: [number, number] = [8 + i * 0.2, 50];
    places.push(ll);
    files[atUrl(SET, ll)] = encodeTile([
      { id: 'st:de:1:' + i, name: 'S' + i, pos: ll, modes: [3], edges: [{ id: 'q' + i, pos: ll, precision: 1 }] },
    ]);
  }
  const e = fakeEngine(files, { keep: 4 });
  for (const [i, ll] of places.entries()) await e.src.station(sid('st:de:1:' + i), ll);
  assert.strictEqual(e.src.loaded().length, 4, 'twelve tiles loaded, four kept');
  assert.notStrictEqual(e.src.stationNow(sid('st:de:1:11'), null), undefined, 'newest station stays cached');
  assert.strictEqual(e.src.stationNow(sid('st:de:1:0'), null), undefined, 'oldest station evicted');

  await e.src.station(sid('st:de:1:8'), places[8]);
  await e.src.station(sid('st:de:1:0'), places[0]);
  assert.notStrictEqual(e.src.stationNow(sid('st:de:1:8'), null), undefined, 'recently reused tile stays cached');
  assert.strictEqual(e.src.stationNow(sid('st:de:1:9'), null), undefined, 'least recently used tile evicted');
  assert.strictEqual(e.asked.length, 13, 'evicted tile triggers request 13 when asked again');

  const box: Box = [places[0][0] - 0.001, 49.999, places[0][0] + 0.001, 50.001];
  const shown = (await e.src.area(box)).length;
  for (const [i, ll] of places.entries()) if (i > 0) await e.src.station(sid('st:de:1:' + i), ll);
  assert.strictEqual(shown, 1, 'active viewport area loaded 1 station');
  assert.strictEqual(e.src.areaNow(box).complete, true, 'active viewport tiles are never evicted');
  assert.ok(e.src.loaded().length <= 8, 'cache remains bounded alongside pinned viewport tiles');
}

// 404 refresh recovery, missing tile backoff, network down, corrupt bytes, disabled host, take filter
{
  const NEW: TileSetInfo = { ...SET, path: '/tiles/platforms/bbbb000011112222' };
  let n = 0;
  const e = fakeEngine(
    {
      [BERLIN_TILE]: 404,
      [DORF_TILE]: 404,
      [atUrl(NEW, BERLIN.pos)]: encodeTile([BERLIN]),
      [atUrl(NEW, DORF.pos)]: encodeTile([DORF]),
    },
    {
      refresh: async () => {
        n++;
        e.setSet(NEW);
        return NEW;
      },
    },
  );
  const [a, b] = await Promise.all([
    e.src.station(sid(BERLIN.id), BERLIN.pos),
    e.src.station(sid(DORF.id), DORF.pos),
  ]);
  assert.strictEqual(a?.id, BERLIN.id, 'Berlin recovered after tile path rotation');
  assert.strictEqual(b?.id, DORF.id, 'Dorf recovered after tile path rotation');
  assert.strictEqual(n, 1, 'meta refreshed only once for concurrent 404s');
  assert.deepStrictEqual(
    e.asked.slice().sort(),
    [BERLIN_TILE, DORF_TILE, atUrl(NEW, BERLIN.pos), atUrl(NEW, DORF.pos)].sort(),
    'each tile requested once under old path and once under new path',
  );

  const e2 = fakeEngine({ [BERLIN_TILE]: 404 });
  await assert.rejects(() => e2.src.station(sid(BERLIN.id), BERLIN.pos), 'persistent 404 fails');
  await assert.rejects(() => e2.src.station(sid(BERLIN.id), BERLIN.pos), 'backed-off 404 fails immediately');
  assert.strictEqual(e2.asked.length, 1, 'persistent 404 not re-fetched during backoff');
  assert.strictEqual(e2.refreshed(), 1, 'meta refreshed once on 404');
  assert.strictEqual(e2.src.stationNow(sid(BERLIN.id), BERLIN.pos), undefined, 'failed tile is not cached as empty');

  const e3 = fakeEngine({ [BERLIN_TILE]: 'down', [DORF_TILE]: encodeTile([DORF]) });
  await assert.rejects(() => e3.src.station(sid(BERLIN.id), BERLIN.pos), 'network failure rejects station lookup');
  assert.strictEqual(
    (await e3.src.area([DORF.pos[0] - 0.001, DORF.pos[1] - 0.001, DORF.pos[0] + 0.001, DORF.pos[1] + 0.001])).length,
    1,
    'area still returns tiles that loaded',
  );

  const e4 = fakeEngine({ [BERLIN_TILE]: new Uint8Array([0x0a, 0x7f, 1, 2]) });
  await assert.rejects(() => e4.src.station(sid(BERLIN.id), BERLIN.pos), 'corrupt tile rejects');
  assert.strictEqual(e4.src.loaded().length, 0, 'corrupt tile is not cached');

  for (const [label, opts] of [
    ['no set listed', { tiles: null }],
    ['unsupported format pf2', { tiles: { ...SET, format: 'pf2' } }],
    ['missing engine', { engine: () => '' }],
  ] as const) {
    const ex = fakeEngine({}, opts);
    assert.strictEqual(ex.src.covers(sid(BERLIN.id), BERLIN.pos), false, `${label}: covers is false`);
    assert.strictEqual(await ex.src.station(sid(BERLIN.id), BERLIN.pos), null, `${label}: station returns null`);
    assert.deepStrictEqual(await ex.src.area([13.3, 52.5, 13.4, 52.6]), [], `${label}: area returns empty`);
    assert.strictEqual(ex.asked.length, 0, `${label}: no network requests made`);
  }

  // take filter: stations rejected by host are not kept, but tile still counts as loaded
  const both = encodeTile([BERLIN, { ...DORF, pos: BERLIN.pos }]);
  const fetchOf = (tileBytes: Uint8Array): TileSourceHost['fetch'] => async () => ({
    status: 200,
    ok: true,
    arrayBuffer: async () => tileBytes.buffer.slice(tileBytes.byteOffset, tileBytes.byteOffset + tileBytes.byteLength) as ArrayBuffer,
  });
  const box: Box = [BERLIN.pos[0] - 0.01, BERLIN.pos[1] - 0.01, BERLIN.pos[0] + 0.01, BERLIN.pos[1] + 0.01];
  let fetched = 0;
  const picky = fakeEngine(
    {},
    {
      fetch: (url, o) => {
        fetched++;
        return fetchOf(both)!(url, o);
      },
      take: (st) => st.id !== BERLIN.id,
    },
  ).src;
  const got = await picky.area(box);
  assert.deepStrictEqual([...new Set(got.map((s) => s.id))], [DORF.id], 'take filter excludes Berlin from area');
  assert.strictEqual(await picky.station(sid(BERLIN.id), BERLIN.pos), null, 'take filter excludes Berlin from station()');
  assert.strictEqual(picky.stationNow(sid(BERLIN.id), BERLIN.pos), null, 'take filter excludes Berlin from stationNow()');
  const fetchedBefore = fetched;
  await picky.area(box);
  assert.strictEqual(picky.areaNow(box).complete, true, 'filtered tile still marks area complete');
  assert.strictEqual(fetched, fetchedBefore, 'filtered tile is not re-fetched');
}

// ---- Swiss file as a source ----
{
  const data = {
    date: '2026-12-01',
    stops: {
      '8503000': ['Zürich HB', 't', [[853910, 4737790, '3', 300], [853920, 4737800, '4', 300, -1]]],
      '8507000': ['Bern', 't', [[743902, 4694909, '2', 90], [743913, 4694883, '', null]]],
      '8591187': ['Zürich, Hallenbad Oerlikon', 'b', [[854361, 4742289, 'A', 10]]],
    },
  } as unknown as PlatformData;
  const pack = unpackPlatforms(packPlatforms(data))!;
  const index = new PlatformIndex();
  let loaded: typeof pack | null = null;
  let started = 0;
  let done!: () => void;
  const ready = new Promise<void>((r) => {
    done = r;
  });
  const src = filePlatformSource({
    index,
    pack: () => loaded,
    start: () => {
      started++;
    },
    ready,
  });

  const bern = stationId(8507000)!;
  const berlinId = stationId('de:11000:900003201')!;
  const newStop = sid('st:Parentch:1:sloid:99999');

  assert.strictEqual(src.covers(bern, null), true, 'file covers Swiss sloid before load');
  assert.strictEqual(src.covers(sid('st:8507000'), null), true, 'file covers Swiss UIC id');
  assert.strictEqual(src.covers(berlinId, [13.37, 52.53]), false, 'file does not cover German station');
  assert.strictEqual(src.covers(sid('st:Parent8014586'), null), false, 'file does not cover German UIC');
  assert.strictEqual(src.covers(newStop, null), true, 'before load, file claims any Swiss number');
  assert.strictEqual(src.stationNow(bern, null), undefined, 'before load, stationNow is undefined');
  assert.deepStrictEqual(src.areaNow([7, 46, 8, 47]), { stations: [], complete: false }, 'before load, areaNow is incomplete');
  assert.strictEqual(started, 0, 'inspection before load does not trigger file load');

  const asked = src.station(bern, null);
  assert.strictEqual(started, 1, 'station() starts lazy file load');
  let told = 0;
  src.onLoaded(() => told++);
  index.load(pack);
  loaded = pack;
  done();
  const st = await asked;

  assert.strictEqual(st?.id, 'st:Parentch:1:sloid:7000', 'file source returns canonical Swiss station id');
  assert.strictEqual(st?.name, 'Bern', 'file source returns station name');
  assert.strictEqual(st?.mode, 'train', 'file source returns station mode');
  assert.strictEqual(st?.edges.length, 2, 'file source returns station edges');
  assert.strictEqual(st?.edges[0].ref, '2', 'file source edge ref');
  assert.strictEqual(st?.edges[0].bearing, 90, 'file source edge bearing');
  assert.strictEqual(st?.edges, index.get('8507000')!.edges, 'edges share identity with PlatformIndex');
  assert.strictEqual(src.stationNow(bern, null), st, 'stationNow returns cached SourceStation instance');
  assert.ok(Math.abs(st!.ll[0] - 7.439075) < 1e-6, 'station centre is midpoint of its edges');
  assert.strictEqual(told, 1, 'onLoaded fires once when file resolves');
  assert.strictEqual(src.stationNow(newStop, null), null, 'unknown Swiss stop returns null after load');
  assert.strictEqual(await src.station(berlinId, null), null, 'German stop returns null from file source');

  const zh = await src.area([8.5, 47.3, 8.6, 47.5]);
  assert.deepStrictEqual(
    zh.map((s) => s.name),
    ['Zürich HB', 'Zürich, Hallenbad Oerlikon'],
    'area returns stops in file order',
  );
  assert.strictEqual(src.areaNow([8.5, 47.3, 8.6, 47.5]).complete, true, 'areaNow is complete after load');
  assert.deepStrictEqual(edgesIn(pack, [743000, 4694000, 744000, 4695000]), [2, 3], 'edgesIn returns Bern edge indices');
  assert.strictEqual(anyEdgeIn(pack, [743000, 4694000, 744000, 4695000]), true, 'anyEdgeIn true for Bern');
  assert.strictEqual(anyEdgeIn(pack, [1336000, 5252000, 1338000, 5253000]), false, 'anyEdgeIn false for Berlin');
  assert.strictEqual(anyEdgeIn(pack, [743000, 4695000, 744000, 4696000]), false, 'anyEdgeIn false for adjacent cell');

  const tiles = fakeEngine({}).src;
  assert.strictEqual(sourceFor([src], bern, [7.44, 46.95])?.kind, 'file', 'file alone serves Bern');
  assert.strictEqual(sourceFor([src], berlinId, [13.37, 52.53]), null, 'file alone returns null for Berlin');
  assert.strictEqual(sourceFor([src, tiles], bern, [7.44, 46.95])?.kind, 'file', 'file wins over tiles for Bern');
  assert.strictEqual(sourceFor([src, tiles], bern, null)?.kind, 'file', 'file serves Bern without coords');
  assert.strictEqual(sourceFor([src, tiles], stationId(8503000)!, [8.54, 47.38])?.kind, 'file', 'file serves Zürich HB');
  assert.strictEqual(sourceFor([src, tiles], berlinId, [13.37, 52.53])?.kind, 'tiles', 'tiles serve Berlin');
  assert.strictEqual(sourceFor([src, tiles], sid('st:Parent8014586'), [9.177, 47.659])?.kind, 'tiles', 'tiles serve Konstanz');
  assert.strictEqual(src.covers(newStop, null), false, 'after load, file no longer claims missing Swiss stop');
  assert.strictEqual(sourceFor([src, tiles], newStop, [7.5, 46.9])?.kind, 'tiles', 'newer Swiss stop falls through to tiles');
  assert.strictEqual(sourceFor([src], newStop, [7.5, 46.9]), null, 'newer Swiss stop has no source without tiles');
}

// ---- dotEdges, edgeNamed, edge modes, Chur fixture ----
{
  const P = (label: string, sectors: string, lng: number, extra: Partial<InEdge> = {}): InEdge => ({
    id: `q:${label}:${sectors}`,
    label,
    sectors,
    pos: [lng, 47.05],
    precision: PRECISION.EDGE,
    ...extra,
  });
  const [st] = platformTileStations(
    encodeTile([
      {
        id: 'st:x:1',
        name: 'X',
        pos: [8.31, 47.05],
        modes: [1],
        edges: [
          P('3', 'B', 8.3101),
          P('3', '', 8.31),
          P('3', 'B-D', 8.3102),
          P('4', 'AB', 8.311),
          P('4', 'CD', 8.3111),
          P('41/42', '', 8.312),
          P('41', '', 8.313),
          P('A', '', 8.314, { id: 'a1' }),
          P('A', '', 8.315, { id: 'a2' }),
          P('', '', 8.316, { id: 'n1' }),
          P('', '', 8.3161, { id: 'n2' }),
          P('18', '', 8.31, { precision: PRECISION.EDGE_AT_STATION }),
          { id: 'whole', pos: [8.31, 47.05], precision: PRECISION.STATION },
        ],
      },
    ]),
  );
  const dots = dotEdges(st.edges);
  assert.deepStrictEqual(
    dots.map((d) => [d.edge.ref, d.edge.sectors ?? '']),
    [['3', ''], ['4', 'AB'], ['41/42', ''], ['41', ''], ['A', ''], ['A', ''], ['', ''], ['', '']],
    'one dot per track: whole track preferred over sectors, preserving order',
  );
  assert.deepStrictEqual(dots[0].ids, ['q:3:B', 'q:3:', 'q:3:B-D'], 'track 3 dot holds all sector part ids');
  assert.deepStrictEqual(dots[1].ids, ['q:4:AB', 'q:4:CD'], 'track 4 dot holds both sector part ids');
  assert.strictEqual(dots[0].edge.ll[0], 8.31, 'track 3 dot placed at whole track coordinates');
  assert.strictEqual(dots.filter((d) => d.edge.ref === 'A').length, 2, 'non-sector duplicate ref A gets two dots');
  assert.strictEqual(dots.filter((d) => !d.edge.ref).length, 2, 'unnamed edges each get a dot');
  assert.strictEqual(dots.some((d) => d.edge.ref === '18'), false, 'EDGE_AT_STATION track 18 produces no dot');
  assert.strictEqual(
    st.edges.some((e) => e.ref === '18' && e.placed === false),
    true,
    'track 18 remains in station edges with placed === false',
  );

  assert.strictEqual(edgeNamed(st, '41/42')?.id, 'q:41/42:', 'exact match for 41/42');
  assert.strictEqual(edgeNamed(st, '41')?.id, 'q:41:', 'exact match for 41 distinct from 41/42');
  assert.strictEqual(edgeNamed(st, ' 41/42 ')?.id, 'q:41/42:', 'trimmed exact match for 41/42');
  assert.strictEqual(edgeNamed(st, '3')?.id, 'q:3:', 'track 3 resolves to whole track over sector');
  assert.strictEqual(edgeNamed(st, 'Gleis 3')?.id, 'q:3:', 'key fallback matches Gleis 3');
  assert.strictEqual(edgeNamed(st, '4')?.id, 'q:4:AB', 'track 4 resolves to first sector when no whole track');
  assert.strictEqual(edgeNamed(st, '18'), null, 'unplaced track 18 returns exact null');
  assert.strictEqual(edgeNamed(st, '99'), null, 'unknown track 99 returns exact null');

  const [withModes] = readPlatformTile(
    encodeTile([{ id: 'st:x:2', pos: [8, 47], edges: [{ id: 'm', pos: [8, 47], modes: [1, 4] }] }]),
  );
  assert.deepStrictEqual(withModes.edges[0].modes, [1, 4], 'edge own modes (field 10) decoded');

  // Swiss engine fixture (Chur tile)
  const churBytes = new Uint8Array(fs.readFileSync(new URL('./fixtures/platforms-12-2156-1443.pf1', import.meta.url)));
  const churRaw = readPlatformTile(churBytes);
  const churStations = platformTileStations(churBytes);
  const countEdges = (f: (e: (typeof churRaw)[0]['edges'][0]) => unknown) =>
    churRaw.reduce((n, s) => n + s.edges.filter(f).length, 0);

  assert.strictEqual(churRaw.length, 97, 'Chur tile has 97 stations');
  assert.strictEqual(countEdges(() => true), 233, 'Chur tile has 233 raw boarding points');
  assert.strictEqual(
    churStations.reduce((n, s) => n + s.edges.length, 0),
    182,
    'Chur tile has 182 converted edges',
  );
  assert.strictEqual(countEdges((e) => e.sectors), 7, 'Chur tile has 7 sector parts');
  assert.strictEqual(countEdges((e) => e.level != null), 29, 'Chur tile has 29 edges with floor level');
  assert.strictEqual(countEdges((e) => e.bearing != null), 96, 'Chur tile has 96 edges with bearing');
  assert.strictEqual(countEdges((e) => e.sloid), 233, 'all 233 Chur boarding points have sloid');
  assert.strictEqual(countEdges((e) => e.modes.length), 233, 'all 233 Chur boarding points have modes');

  const chur = churStations.find((s) => s.id === 'st:Parentch:1:sloid:9000')!;
  assert.strictEqual(chur.name, 'Chur', 'Chur station name');
  assert.strictEqual(chur.mode, 'train', 'Chur station mode');
  assert.strictEqual(chur.edges.length, 19, 'Chur has 19 edges');
  assert.strictEqual(chur.edges[0].id, 'ch:1:sloid:9000:1:1', 'Chur first edge id');
  assert.strictEqual(chur.edges[0].ref, '1', 'Chur first edge ref');
  assert.strictEqual(chur.edges[0].registry, 'ch:1:sloid:9000:1:1', 'Chur first edge registry');
  assert.strictEqual(chur.edges[0].source, 'atlas', 'Chur first edge source');

  const churDots = dotEdges(chur.edges);
  assert.deepStrictEqual(
    churDots.map((d) => d.edge.ref),
    ['1', '2', '4', '5', '7', '8', '10', '9', '11', '12', '13', '14'],
    'Chur 19 boarding points collapse to 12 track dots',
  );
  assert.strictEqual(
    churDots.every((d) => !d.edge.sectors),
    true,
    'no Chur dot represents a sector-only edge',
  );
  assert.strictEqual(churDots.find((d) => d.edge.ref === '11')!.ids.length, 4, 'Chur track 11 covers 4 sector parts');
  assert.strictEqual(edgeNamed(chur, '12')?.id, 'ch:1:sloid:9000:6:12', 'Chur track 12 resolves to whole track');
  assert.strictEqual(
    new Set(churRaw.flatMap((s) => s.edges.map((e) => e.precision))).size,
    3,
    'Chur fixture exercises all 3 precisions',
  );
  assert.strictEqual(churStations.some((s) => !s.edges.length), true, 'Chur fixture includes 0-edge stations');
  assert.strictEqual(churStations.some((s) => s.mode === 'bus'), true, 'Chur fixture includes bus stations');
  assert.strictEqual(churStations.some((s) => s.mode === 'cable'), true, 'Chur fixture includes cable stations');
}

// ---- platformKey ----
{
  const keyCases: readonly [string, string][] = [
    ['', ''],
    ['7A-D', '7'],
    ['Kante H', 'H'],
    ['K1', 'K1'],
    ['–', ''],
    ['Gleis 12', '12'],
    ['Gl. 3', '3'],
    ['Perron 2', '2'],
    ['Voie 4', '4'],
    ['Binario 5', '5'],
    ['Steg 1', '1'],
    ['Bahnsteig 5', '5'],
    ['Bstg. 3', '3'],
    ['Bstg 3', '3'],
    ['Steig B', 'B'],
    ['Bussteig 4', '4'],
    ['Steig 12a', '12'],
    ['Steigerweg', 'STEIGERWEG'],
  ];
  for (const [ref, want] of keyCases) {
    assert.strictEqual(platformKey(ref), want, `platformKey(${JSON.stringify(ref)})`);
  }
}

// ---- platformWordOf & kindWord ----
{
  const BY_KIND: Record<VehicleKind, string> = {
    train: 'Platform',
    cable: 'Platform',
    boat: 'Pier',
    tram: 'Bay',
    bus: 'Bay',
  };
  for (const kind of Object.keys(BY_KIND) as VehicleKind[]) {
    assert.strictEqual(kindWord(kind), BY_KIND[kind], `kindWord(${kind})`);
    assert.strictEqual(platformWordOf({ noun: QuayNoun.TRACK }, kind).word, 'Platform', `TRACK -> Platform (${kind})`);
    assert.strictEqual(platformWordOf({ noun: QuayNoun.BAY }, kind).word, 'Bay', `BAY -> Bay (${kind})`);
    assert.strictEqual(platformWordOf({ noun: QuayNoun.PIER }, kind).word, 'Pier', `PIER -> Pier (${kind})`);
    for (const [label, quay] of [
      ['null', null],
      ['undefined', undefined],
      ['empty', {}],
      ['UNSPECIFIED', { noun: QuayNoun.UNSPECIFIED }],
      ['STOP', { noun: QuayNoun.STOP }],
      ['EDGE', { noun: QuayNoun.EDGE }],
    ] as const) {
      assert.strictEqual(
        platformWordOf(quay, kind).word,
        BY_KIND[kind],
        `${label} falls back to kindWord(${kind})`,
      );
    }
  }

  const seenCases: readonly [string, string, QuayNoun, string, string][] = [
    ['Wien Hauptbahnhof U1', 'U', QuayNoun.TRACK, 'Platform', 'Bay'],
    ['München Marienplatz U6', 'U', QuayNoun.TRACK, 'Platform', 'Bay'],
    ['Renens VD M1', 'M', QuayNoun.TRACK, 'Platform', 'Bay'],
    ['Zürich Hegibachplatz tram 4/5', 'T', QuayNoun.TRACK, 'Platform', 'Bay'],
    ['Bern Zytglogge tram 6', 'T', QuayNoun.BAY, 'Bay', 'Bay'],
    ['Zürich Stadelhofen tram 4', 'T', QuayNoun.BAY, 'Bay', 'Bay'],
    ['Berlin Hbf RE 1', 'RE', QuayNoun.TRACK, 'Platform', 'Platform'],
    ['Basel Bad Bf RE 7', 'RE', QuayNoun.TRACK, 'Platform', 'Platform'],
    ['Zürich Bürkliplatz boat', 'BAT', QuayNoun.PIER, 'Pier', 'Pier'],
    ['Konstanz Bahnhof Swiss train', 'S', QuayNoun.STOP, 'Platform', 'Platform'],
    ['Bern Bahnhof bus 10', 'B', QuayNoun.BAY, 'Bay', 'Bay'],
  ];
  for (const [where, category, noun, word, before] of seenCases) {
    const mode = categoryMode(category);
    assert.strictEqual(platformWordOf({ noun }, mode).word, word, `${where}: quay word`);
    assert.strictEqual(kindWord(mode), before, `${where}: category-only word`);
  }

  assert.strictEqual(
    platformWordOf({ noun: QuayNoun.TRACK, stationId: 'st:Parentch:1:sloid:7000' }, 'train').country,
    'ch',
    'country from Swiss stationId',
  );
  assert.strictEqual(
    platformWordOf({ noun: QuayNoun.TRACK, stationId: 'st:de:11000:900003201' }, 'train').country,
    'de',
    'country from German stationId',
  );
  assert.strictEqual(
    platformWordOf({ noun: QuayNoun.BAY, stationId: 'st:at:49:1349' }, 'bus').country,
    'at',
    'country from Austrian bus stationId',
  );
  assert.strictEqual(
    platformWordOf({ noun: QuayNoun.BAY, sloid: 'ch:1:sloid:7000:1:1' }, 'bus').country,
    'ch',
    'country from Swiss bus sloid',
  );
  assert.strictEqual(platformWordOf({ noun: QuayNoun.TRACK }, 'train').country, null, 'missing station/sloid gives null country');
  assert.strictEqual(platformWordOf(null, 'train').country, null, 'null quay gives null country');
  assert.strictEqual(platformWordOf({ noun: QuayNoun.TRACK }, 'train', 'at').country, 'at', 'caller country override');
}

console.log('platforms: ok');
