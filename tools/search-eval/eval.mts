// Search evaluation: page search, Kante Search, category search (--suite kinds),
// and reverse geocoding (--suite reverse) with offline replay.
//   node --experimental-test-module-mocks tools/search-eval/eval.mts
//     [--suite main|li|kinds|reverse] [--kante <url>] [--fresh] [--record] [--shard k/n]
//     [--photon] [--pace ms] [--parallel n] [--group g,...] [--style s] [--show n]
//     [--system site|kante] [--judge-out file] [--update-baseline] [--check]
import crypto from 'node:crypto';
import fs from 'node:fs';
import { mock } from 'node:test';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { create, fromBinary, fromJson, toBinary, toJson, type DescMessage, type JsonValue } from '@bufbuild/protobuf';
import { Code, ConnectError, createClient } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import {
  BBoxSchema, Engine, MetaSchema, PlaceSchema, ReverseRequestSchema,
  SearchRequestSchema, SearchResponseSchema, type Meta,
} from '../../src/gen/kante/v1/engine_pb.js';
import { PlaceKind, coord, ll, modeOf, modeWord, type Place, type SearchRequest, type SearchResponse } from '../../src/kante-api.ts';
import { rowsOfTile, tileFileName } from '../../src/map-places-file.ts';
import { platformKey } from '../../src/util.ts';
import { readJson, writeJson } from '../lib.mts';

export interface EvalCase {
  id: string; group: string; style: string; q: string; at: LngLat;
  viewKm: number; ll: LngLat[]; m: number; local: boolean; want: string; target: string; src: string;
}
export interface KindCase { id: string; group: string; place: string; src: string; at: LngLat; label: string; query: string }
export interface PinCase { id: string; group: string; at: LngLat; poi?: { name: string; tag: string; src: string } }
export interface PlaceSearchResult {
  id: string; title: string; lngLat: LngLat; distance: number | null;
  score?: number; photo?: string; hours?: string; website?: string; unnamed?: boolean;
}
type Via = { via?: 'engine' | 'photon' };
export interface PlacesModule {
  CATEGORIES: { label: string; words: string[]; tags: string[]; names?: RegExp }[];
  PlaceSearch: {
    search(
      text: string,
      o: { center: LngLat; origin: LngLat; radiusKm: number } & Via,
    ): Promise<{ category: string | null; results: PlaceSearchResult[] }>;
    enrich(list: PlaceSearchResult[]): Promise<PlaceSearchResult[]>;
    wantsDetails(list: PlaceSearchResult[]): boolean;
    reverse(ll: LngLat, o?: Via): Promise<{ title: string } | null>;
    matchCategory(text: string): string | null;
  };
  nearestFirst<T extends { lngLat: LngLat; unnamed?: boolean }>(list: T[], from: LngLat): T[];
  nearestPool<T extends { lngLat: LngLat; unnamed?: boolean }>(list: T[], from: LngLat, n?: number): T[];
}

const HERE = new URL('./', import.meta.url);
const ROOT = new URL('../../', import.meta.url);
const SRC = new URL('src/', ROOT);
const APP = new URL('app/', SRC);
const JUDGED = new URL('judged.jsonl', HERE);
const LIVE = 'https://kante.omniroute.app';
const args = process.argv.slice(2);
const opt = (name: string) => {
  const i = args.indexOf(name);
  return i >= 0 ? args[i + 1] : undefined;
};
function fail(msg: string, code = 1): never {
  console.error(msg);
  process.exit(code);
}
const SUITE = opt('--suite') || 'main';
if (!['main', 'li', 'kinds', 'reverse'].includes(SUITE)) fail(`no suite ${SUITE}: main, li, kinds or reverse`, 2);
const KANTE = (opt('--kante') || LIVE).replace(/\/+$/, '');
const IS_LIVE = KANTE === LIVE;
const FRESH = args.includes('--fresh');
const RECORD = args.includes('--record');
const CHECK = args.includes('--check');
const PAGE_SUITE = SUITE === 'main' || SUITE === 'li';
const PHOTON = args.includes('--photon') || !PAGE_SUITE;
const GROUP = opt('--group');
const STYLE = opt('--style');
const SHOW = Number(opt('--show') || 0);
const SHOW_SYSTEM = (opt('--system') || 'site') as SystemName;
const SHARD = opt('--shard') ? opt('--shard')!.split('/').map(Number) : null;
const PARALLEL = Math.max(1, Number(opt('--parallel') || (RECORD || FRESH ? 6 : 1)));
const BASELINE = new URL(`baseline${SUITE === 'main' ? '' : `-${SUITE}`}${PAGE_SUITE && PHOTON ? '-photon' : ''}.json`, HERE);
const baseName = decodeURIComponent(BASELINE.pathname.split('/').pop()!);

interface Answer { s: number; b: unknown }
const readAnswers = (p: string): Record<string, Answer> => (fs.existsSync(p) ? readJson<Record<string, Answer>>(p) : {});

class Store {
  data: Record<string, Answer> = {};
  dirty = false;
  readonly path: string;
  private shards: string[];
  constructor(file: URL) {
    this.path = fileURLToPath(file);
    const name = decodeURIComponent(file.pathname.split('/').pop()!).replace(/\.json\.gz$/, '');
    const re = new RegExp(`^${name.replace(/[.]/g, '\\.')}\\.\\d+\\.json\\.gz$`);
    this.shards = fs.readdirSync(HERE).filter((f) => re.test(f)).map((f) => fileURLToPath(new URL(f, HERE)));
    this.data = readAnswers(this.path);
    if (SHARD) {
      for (const f of this.shards.filter((f) => f.endsWith(`.${SHARD[0]}.json.gz`))) Object.assign(this.data, readAnswers(f));
    } else if (this.shards.length) {
      for (const f of this.shards) Object.assign(this.data, readAnswers(f));
      this.dirty = true;
    }
  }
  save() {
    if (!this.dirty) return;
    const sorted = Object.fromEntries(Object.keys(this.data).sort().map((k) => [k, this.data[k]]));
    writeJson(SHARD ? this.path.replace(/\.json\.gz$/, `.${SHARD[0]}.json.gz`) : this.path, sorted);
    if (!SHARD) for (const f of this.shards) fs.rmSync(f, { force: true });
    this.dirty = false;
  }
}

const STEM = SUITE === 'main' ? 'answers' : `answers-${SUITE}`;
const store = new Store(new URL(`${STEM}.json.gz`, HERE));
const engineStore = IS_LIVE ? store : new Store(new URL(`${STEM}.${new URL(KANTE).host.replace(/[^\w.-]/g, '_')}.json.gz`, HERE));
const saveAnswers = () => {
  store.save();
  engineStore.save();
};
let missing = 0;
let asked = 0;
const lacking: string[] = [];
const lack = (key: string) => {
  missing++;
  if (lacking.length < 10) lacking.push(key);
};
const pickKeys = <T extends object>(o: T, keys: string[]) =>
  Object.fromEntries(keys.filter((k) => k in o).map((k) => [k, (o as Record<string, unknown>)[k]]));
const PHOTON_KEYS = [
  'osm_type', 'osm_id', 'osm_key', 'osm_value', 'name', 'countrycode',
  'street', 'housenumber', 'city', 'town', 'village', 'locality', 'district',
];
const OSM_TAGS = [
  'website', 'contact:website', 'opening_hours', 'phone', 'contact:phone',
  'wheelchair', 'image', 'wikimedia_commons', 'wikidata', 'cuisine', 'stars',
];

function trim(url: string, body: unknown): unknown {
  const b = body as { results?: { attrs: object }[]; features?: { geometry: { coordinates: unknown }; properties?: object }[] };
  if (url.includes('api3.geo.admin.ch')) {
    return { results: (b.results || []).map((r) => ({ attrs: pickKeys(r.attrs, ['label', 'origin', 'lon', 'lat', 'objectclass']) })) };
  }
  if (url.includes('photon.komoot.io')) {
    return {
      features: (b.features || []).map((f) => ({
        geometry: { coordinates: f.geometry.coordinates },
        properties: pickKeys(f.properties || {}, PHOTON_KEYS),
      })),
    };
  }
  if (url.includes('api.openstreetmap.org') || url.includes('overpass-api.de')) {
    const e = body as { elements?: { type: string; id: number; tags?: Record<string, string> }[] };
    return {
      elements: (e.elements || []).map((x) => {
        const tags = x.tags || {};
        const kept = pickKeys(tags, OSM_TAGS) as Record<string, string>;
        Object.keys(tags).filter((k) => !(k in kept)).slice(0, 25).forEach((_, i) => { kept[`_${i}`] = ''; });
        return { type: x.type, id: x.id, tags: kept };
      }),
    };
  }
  if (url.includes('www.wikidata.org')) {
    const w = body as { entities?: Record<string, { claims?: Record<string, unknown> }> };
    return {
      entities: Object.fromEntries(
        Object.entries(w.entities || {}).map(([q, e]) => [q, { claims: pickKeys(e.claims || {}, ['P18', 'P154']) }]),
      ),
    };
  }
  return body;
}

const kanteHost = new URL(KANTE).host;
const GAP: Record<string, number> = {
  'photon.komoot.io': Math.max(1500, Number(opt('--pace') || 3000)), 'api3.geo.admin.ch': 120,
  [kanteHost]: /^(localhost|127\.|\[::1\])/.test(kanteHost) ? 5 : 120,
  'api.openstreetmap.org': 1000, 'overpass-api.de': 3000, 'www.wikidata.org': 6500,
};
const nextAt = new Map<string, Promise<void>>();
function paced(host: string) {
  const prev = nextAt.get(host) || Promise.resolve();
  nextAt.set(host, prev.then(() => new Promise<void>((ok) => setTimeout(ok, GAP[host] ?? 200))));
  return prev;
}
const netFetch = globalThis.fetch;
const UA = 'santiago-de-claude-search-eval/1.0';

async function ask(url: string, init?: RequestInit): Promise<Answer> {
  const host = new URL(url).host;
  for (let attempt = 0; ; attempt++) {
    await paced(host);
    asked++;
    try {
      const headers = { ...(init?.headers as Record<string, string> | undefined), 'User-Agent': UA };
      const res = await netFetch(url, { ...init, headers, signal: AbortSignal.timeout(host === 'photon.komoot.io' ? 60000 : 20000) });
      if ((res.status === 429 || res.status >= 500) && attempt < 2) throw new Error(`HTTP ${res.status}`);
      return { s: res.status, b: res.ok ? trim(url, await res.json()) : null };
    } catch (e) {
      if (attempt >= 2) return { s: 599, b: null };
      console.warn(`  ${host}: ${(e as Error).message}, again in ${2 ** attempt * 3} s`);
      await new Promise((ok) => setTimeout(ok, 2 ** attempt * 3000));
    }
  }
}

const failures = new Map<string, number>();
const used = new Set<string>();
const inFlight = new Set<Promise<Answer>>();
const respond = (a: Answer) => ({ ok: a.s >= 200 && a.s < 300, status: a.s, json: async () => structuredClone(a.b) });

async function replayFetch(input: string | URL, init?: RequestInit) {
  const url = String(input);
  if (url.startsWith(`${LIVE}/kante.v1.Engine/`)) return engineFetch(url, init);
  if (!PHOTON && url.startsWith('https://photon.komoot.io/')) return respond({ s: 599, b: null });
  const key = init?.body ? `${url} ${init.body}` : url;
  used.add(key);
  if (!store.data[key]) {
    const host = new URL(url).host;
    if (!RECORD || (failures.get(host) || 0) >= 5) {
      lack(key);
      return respond({ s: 599, b: null });
    }
    const asking = ask(url, init);
    inFlight.add(asking);
    const a = await asking.finally(() => inFlight.delete(asking));
    if (a.s === 599 || a.s === 429 || a.s >= 500) {
      failures.set(host, (failures.get(host) || 0) + 1);
      if (failures.get(host) === 5) {
        console.error(`  ${host} has not answered 5 times in a row: not asked again in this run (run --record again later)`);
      }
      lack(key);
      return respond(a);
    }
    failures.set(host, 0);
    store.data[key] = a;
    store.dirty = true;
  }
  return respond(store.data[key]);
}

const SEARCH_JSON_KINDS: Record<string, PlaceKind> = {
  station: PlaceKind.STATION, address: PlaceKind.ADDRESS, poi: PlaceKind.POI, coord: PlaceKind.COORD,
};
type LegacyPlace = {
  id?: string; kind?: string; name?: string; detail?: string; lat?: number; lon?: number;
  modes?: string[]; distM?: number; icon?: string; category?: string; info?: Record<string, string>;
};
function searchOf(b: unknown): SearchResponse {
  const x = b as { pb?: JsonValue; results?: LegacyPlace[] } | null;
  if (x?.pb) return fromJson(SearchResponseSchema, x.pb);
  return create(SearchResponseSchema, {
    results: (x?.results || []).map((p) => ({
      id: p.id || '', kind: SEARCH_JSON_KINDS[p.kind || ''] ?? PlaceKind.UNSPECIFIED, name: p.name || '', detail: p.detail,
      pos: coord([p.lon || 0, p.lat || 0]), modes: (p.modes || []).map(modeOf),
      distM: p.distM != null ? Math.round(p.distM) : undefined, icon: p.icon, category: p.category, info: p.info,
    })),
  });
}
function searchKey(q: SearchRequest, digits: number) {
  const p = new URLSearchParams({
    q: q.q, lat: (q.near ? ll(q.near)[1] : 0).toFixed(digits),
    lon: (q.near ? ll(q.near)[0] : 0).toFixed(digits), limit: String(q.limit ?? 10),
  });
  if (q.tags.length) p.set('tags', q.tags.join(','));
  if (q.within) p.set('within', JSON.stringify(toJson(BBoxSchema, q.within)));
  if (q.radiusM != null) p.set('radius_m', String(q.radiusM));
  return `${KANTE}/api/search?${p}`;
}
const engine = createClient(Engine, createGrpcWebTransport({
  baseUrl: KANTE, useBinaryFormat: true,
  fetch: (i, init) => netFetch(i, { ...init, headers: { ...Object.fromEntries(new Headers(init?.headers)), 'User-Agent': UA } }),
}));
const PASSING = new Set([
  Code.Unavailable, Code.DeadlineExceeded, Code.ResourceExhausted, Code.Aborted, Code.Unknown, Code.Canceled,
]);
const freshened = new Set<string>();

async function engineAnswer<S extends DescMessage>(
  key: string, schema: S, of: (b: unknown) => unknown, askLive: () => Promise<unknown>,
) {
  used.add(key);
  const st = engineStore.data;
  if (!st[key] || (FRESH && !freshened.has(key))) {
    const host = new URL(KANTE).host;
    if (!(RECORD || FRESH) || (failures.get(host) || 0) >= 5) {
      if (!st[key]) lack(key);
      return st[key]?.s === 200 ? of(st[key].b) : null;
    }
    await paced(host);
    asked++;
    try {
      st[key] = { s: 200, b: { pb: toJson(schema, (await askLive()) as never) } };
      failures.set(host, 0);
    } catch (e) {
      const err = ConnectError.from(e);
      if (PASSING.has(err.code)) {
        failures.set(host, (failures.get(host) || 0) + 1);
        if (failures.get(host) === 5) console.error(`  ${host} has not answered 5 times in a row: not asked again in this run`);
        lack(key);
        return null;
      }
      st[key] = { s: 400, b: { code: Code[err.code], message: err.rawMessage } };
    }
    freshened.add(key);
    engineStore.dirty = true;
  }
  return st[key].s === 200 ? of(st[key].b) : null;
}

const engineSearch = (q: SearchRequest, digits: number) =>
  engineAnswer(searchKey(q, digits), SearchResponseSchema, searchOf, () => engine.search(q)) as Promise<SearchResponse | null>;
const engineReverse = (pos: LngLat) => engineAnswer(
  `${KANTE}/api/reverse?lat=${pos[1].toFixed(6)}&lon=${pos[0].toFixed(6)}`, PlaceSchema,
  (b) => fromJson(PlaceSchema, (b as { pb: JsonValue }).pb),
  () => engine.reverse(create(ReverseRequestSchema, { pos: coord(pos) })),
) as Promise<Place | null>;
const engineMeta = () => engineAnswer(`${KANTE}/api/meta`, MetaSchema, (b) => {
  const x = b as { pb?: JsonValue; features?: string[] };
  return x.pb ? fromJson(MetaSchema, x.pb) : create(MetaSchema, { features: x.features || [] });
}, () => engine.getMeta({})) as Promise<Meta | null>;

const frame = (flag: number, body: Uint8Array) => {
  const out = new Uint8Array(5 + body.length);
  out[0] = flag;
  new DataView(out.buffer).setUint32(1, body.length);
  out.set(body, 5);
  return out;
};
async function engineFetch(url: string, init?: RequestInit) {
  const method = url.slice(`${LIVE}/kante.v1.Engine/`.length);
  const body = new Uint8Array(init?.body as ArrayBuffer | Uint8Array).subarray(5);
  let answer: { schema: DescMessage; m: unknown } | null = null;
  if (method === 'GetMeta') {
    const m = await engineMeta();
    if (m) answer = { schema: MetaSchema, m };
  } else if (method === 'Search') {
    const m = await engineSearch(fromBinary(SearchRequestSchema, body), 4);
    if (m) answer = { schema: SearchResponseSchema, m };
  } else if (method === 'Reverse') {
    const q = fromBinary(ReverseRequestSchema, body);
    const m = q.pos ? await engineReverse(ll(q.pos)) : null;
    if (m) answer = { schema: PlaceSchema, m };
  }
  const headers = { 'content-type': 'application/grpc-web+proto' };
  if (!answer) return new Response(null, { status: 200, headers: { ...headers, 'grpc-status': '14', 'grpc-message': 'not recorded' } });
  const payload = frame(0, toBinary(answer.schema, answer.m as never));
  const trailer = frame(0x80, new TextEncoder().encode('grpc-status: 0\r\n'));
  return new Response(new Uint8Array([...payload, ...trailer]), { status: 200, headers });
}

// ---- page stubs ----
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const mockMod = (spec: string, exports: Record<string, unknown>) =>
  mock.module(spec, (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const fake = (file: string, exports: Record<string, unknown>) => mockMod(new URL(file, APP).href, exports);
const nothing = () => {};
const view = { at: [7.4474, 46.9480] as LngLat, km: 1.5 };
const bounds = () => {
  const dLat = view.km / Math.SQRT2 / 111.195;
  const dLng = dLat / Math.cos((view.at[1] * Math.PI) / 180);
  const [w, s, e, n] = [view.at[0] - dLng, view.at[1] - dLat, view.at[0] + dLng, view.at[1] + dLat];
  return {
    getWest: () => w, getSouth: () => s, getEast: () => e, getNorth: () => n,
    getNorthEast: () => ({ toArray: () => [e, n] }),
    contains: (pt: LngLat) => pt[0] >= w && pt[0] <= e && pt[1] >= s && pt[1] <= n,
  };
};
const distKm = (a: readonly number[], b: readonly number[]) => {
  const r = Math.PI / 180;
  const dLat = (b[1] - a[1]) * r;
  const dLng = (b[0] - a[0]) * r;
  return 2 * 6371 * Math.asin(Math.sqrt(Math.sin(dLat / 2) ** 2 + Math.cos(a[1] * r) * Math.cos(b[1] * r) * Math.sin(dLng / 2) ** 2));
};
const distM = (a: LngLat, b: LngLat) => distKm(a, b) * 1000;
const element = (): Record<string, unknown> => ({
  querySelector: element, addEventListener: nothing, appendChild: nothing, setAttribute: nothing,
  classList: { add: nothing, remove: nothing, contains: () => false }, style: {},
});

const PLACES_DIR = new URL('map-places/', ROOT);
const placesIndex = readJson<MapPlacesIndex>(fileURLToPath(new URL('index.json', PLACES_DIR)));
const PLACES: MapPlaces = { generated: placesIndex.generated, sources: placesIndex.sources, cats: placesIndex.cats, items: [] };
const tilesLoaded = new Set<string>();
const loadBox = (w: number, s: number, e: number, n: number) => {
  for (const [key, tw, ts, te, tn] of placesIndex.tiles) {
    if (tilesLoaded.has(key) || !(tw < e && te > w && ts < n && tn > s)) continue;
    tilesLoaded.add(key);
    for (const r of rowsOfTile(readJson<MapPlaceTileFile>(fileURLToPath(new URL(tileFileName(key), PLACES_DIR))))!) PLACES.items.push(r);
  }
};
const loadAround = (pt: readonly number[], km: number) => {
  const dLat = km / 111;
  const dLng = km / (111 * Math.cos((pt[1] * Math.PI) / 180));
  loadBox(pt[0] - dLng, pt[1] - dLat, pt[0] + dLng, pt[1] + dLat);
};
const { MAP_LAYERS } = await import(new URL('map-layers.ts', SRC).href);
fake('map.ts', { map: { getCenter: () => ({ toArray: () => [...view.at] }), getBounds: bounds } });
fake('location.ts', { gpsOn: () => false, userLngLat: null });
fake('search-pins.ts', { render: nothing, filled: { field: null, street: '', place: '' } });
fake('map-places.ts', {
  PLACES, PLACES_NEAR_KM: 2,
  ensurePlacesNear: (pt: LngLat, km: number) => {
    loadAround(pt, km);
    return Promise.resolve(true);
  },
  loadPlaces: () => {
    const b = bounds();
    loadBox(b.getWest(), b.getSouth(), b.getEast(), b.getNorth());
    loadAround(view.at, 10);
    return Promise.resolve(true);
  },
  GROUP_BY_KEY: Object.fromEntries(MAP_LAYERS.GROUPS.map((g: { key: string }) => [g.key, g])),
});
fake('live-vehicles.ts', {
  fmtDist: (m: number) => (Math.round(m / 10) >= 100 ? `${(Math.round(m / 100) / 10).toFixed(1)} km` : `${Math.max(10, Math.round(m / 10) * 10)} m`),
});
fake('routing.ts', { distKm });
const pf: { window: { PLATFORM_DATA?: PlatformData } } = { window: {} };
vm.runInNewContext(fs.readFileSync(new URL('platforms.js', ROOT), 'utf8'), pf);
const PLATFORM_MODES: Record<string, string> = { t: 'train', m: 'tram', b: 'bus', s: 'boat', c: 'cable' };
const PLATFORMS = new Map(
  Object.entries(pf.window.PLATFORM_DATA!.stops).map(([id, [name, m, raw]]) => [id, {
    name, mode: PLATFORM_MODES[m] || 'bus',
    edges: raw.map(([x, y, ref = '']) => ({ ref: ref || '', key: platformKey(ref), ll: [x / 1e5, y / 1e5] as LngLat })),
  }]),
);
fake('platforms.ts', { PLATFORMS, platformKey });
Object.assign(globalThis, {
  window: globalThis, APP_CONFIG: {}, fetch: replayFetch, location: { search: '' },
  document: {
    getElementById: (id: string) => (id === 'bundle-files' ? null : element()),
    createElement: element, head: element(), querySelectorAll: () => [], baseURI: 'http://localhost/',
  },
});
mockMod('maplibre-gl', {
  Marker: class {
    setLngLat() { return this; }
    addTo() { return this; }
    remove() { return this; }
  },
});

interface Row { title: string; subtitle: string; kind: string; ll: LngLat }
interface PageResult { title: string; subtitle: string; kind: string; lngLat: LngLat }
const page: { search(text: string): Promise<void> } = await import(new URL('search-places.ts', APP).href);
const places: PlacesModule = await import(new URL('places.ts', SRC).href);
const state: { searchState: { field: string; results: PageResult[] } } = await import(new URL('state.ts', APP).href);
const fields: { inputs: Record<string, { value?: string }> } = await import(new URL('search.ts', APP).href);
const { KANTE: pageEngine }: { KANTE: { ready(): Promise<unknown> } } = await import(new URL('engine.ts', SRC).href);
await pageEngine.ready();

process.on('SIGINT', () => {
  saveAnswers();
  process.exit(130);
});
async function finish() {
  if (RECORD) {
    await new Promise((ok) => setTimeout(ok, 5000));
    while (inFlight.size) await Promise.allSettled([...inFlight]);
  }
  if (RECORD && !GROUP && !SHARD) {
    if (IS_LIVE) {
      for (const k of Object.keys(store.data)) {
        if (used.has(k) || (!PHOTON && k.startsWith('https://photon.komoot.io/')) || (!IS_LIVE && k.startsWith(`${LIVE}/`))) continue;
        delete store.data[k];
        store.dirty = true;
      }
    }
    if (engineStore !== store) {
      for (const k of Object.keys(engineStore.data)) {
        if (!used.has(k)) {
          delete engineStore.data[k];
          engineStore.dirty = true;
        }
      }
    }
  }
  saveAnswers();
}

const t0 = Date.now();
const fold = (s: string) => s.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
const pct = (x: number | null) => (x == null || Number.isNaN(x) ? '    –' : (x * 100).toFixed(1).padStart(5));
const mean = (xs: (number | null)[]) => {
  const v = xs.filter((x): x is number => x != null && !Number.isNaN(x));
  return v.length ? v.reduce((a, b) => a + b, 0) / v.length : null;
};
const share = <T,>(xs: T[], f: (x: T) => boolean) => (xs.length ? xs.filter(f).length / xs.length : null);

async function eachParallel<T>(list: T[], f: (x: T) => Promise<void>) {
  let next = 0;
  let done = 0;
  const worker = async () => {
    while (next < list.length) {
      await f(list[next++]);
      if ((RECORD || FRESH) && ++done % 25 === 0) {
        saveAnswers();
        console.log(`  ${done}/${list.length} cases, ${asked} requests, ${((Date.now() - t0) / 60000).toFixed(1)} min`);
      }
    }
  };
  await Promise.all(Array.from({ length: Math.min(PARALLEL, list.length) }, worker));
}

const lackingMsg = () =>
  `\n${missing} answers needed are not recorded (--record), such as\n${lacking.map((k) => `  ${k.slice(0, 160)}`).join('\n')}`;

function suiteGate(suite: string, ids: string[], scores: Record<string, unknown>, metric: string | null, of: (s: unknown) => number | null) {
  interface SuiteBaseline { note: string; kante: string; metric: string | null; scores: Record<string, unknown> }
  const err = (msg: string, code = 1) => {
    console.error(msg);
    return code;
  };
  const saved: SuiteBaseline | null = fs.existsSync(BASELINE) ? readJson<SuiteBaseline>(fileURLToPath(BASELINE)) : null;
  if (args.includes('--update-baseline')) {
    if (missing || SHARD) return err('\n--update-baseline needs the cases all recorded (no --shard)', 2);
    const payload = {
      note: `Scores per case of eval.mts --suite ${suite}, written by --update-baseline.`,
      kante: KANTE, metric, scores: { ...(GROUP && saved ? saved.scores : {}), ...scores },
    };
    fs.writeFileSync(BASELINE, JSON.stringify(payload) + '\n');
    console.log(`\n${baseName} written`);
  }
  if (!CHECK) return 0;
  if (!saved) return err(`\nNo baseline for this suite (${baseName}): --update-baseline first`);
  if (missing) return err(lackingMsg());
  if (!metric) return err(`\nThe engine ${KANTE} cannot answer this suite`);
  const miss = ids.filter((id) => !(id in saved.scores));
  if (miss.length) return err(`\n${baseName} has no score for ${miss.length} of these cases`);
  if (saved.metric !== metric) {
    console.log(`\n${baseName} has no ${metric} of an engine that could answer (made with ${saved.kante}): nothing to compare`);
    return 0;
  }
  const now = mean(ids.map((id) => of(scores[id])));
  const was = mean(ids.map((id) => of(saved.scores[id])));
  if (now != null && was != null && now < was - 1e-9) {
    return err(`\n${metric} fell from ${pct(was)} % (${saved.kante}) to ${pct(now)} %`);
  }
  return 0;
}

if (!PAGE_SUITE) {
  const all = readJson<(KindCase | PinCase)[]>(fileURLToPath(new URL(`cases-${SUITE}.json`, HERE)));
  const groups = GROUP?.split(',');
  const cases = all.filter(
    (c, i) => (!groups || groups.includes(c.group) || groups.includes((c as KindCase).label)) && (!SHARD || i % SHARD[1] === SHARD[0]),
  );
  if (!cases.length) fail(`no cases${GROUP ? ` in group ${GROUP}` : ''}`, 2);
  const features = (await engineMeta())?.features ?? null;

  if (SUITE === 'kinds') {
    type Info = [photo: number, hours: number, website: number, n: number];
    interface Item { id: string; name: string; ll: LngLat; photo: boolean; hours: boolean; website: boolean; unnamed: boolean }
    interface KindScore {
      ref: number; refInfo: Info; cand: number | null; candInfo: Info | null; recall: number | null; recallShown: number | null;
      pool: number | null; near5: number | null; near5named: number | null; unnamed: number | null; unnamed5: number | null;
      firstRef: number | null; firstCand: number | null; both: [Info, Info] | null;
    }
    const osmId = (id: string) => {
      const m = /^osm:([NWR])(\d+)$/i.exec(id);
      if (m) return m[1].toUpperCase() + m[2];
      const p = /^poi:(\d+)$/.exec(id);
      return p ? 'NWR'[Number(BigInt(p[1]) & 3n)] + String(BigInt(p[1]) >> 2n) : null;
    };
    const same = (a: Item, b: Item) => {
      const ia = osmId(a.id);
      const ib = osmId(b.id);
      if (ia && ib) return ia === ib;
      const na = fold(a.name);
      const nb = fold(b.name);
      return !!na && !!nb && (na === nb || na.includes(nb) || nb.includes(na)) && distM(a.ll, b.ll) <= 50;
    };
    const infoOf = (xs: Item[]): Info => [
      xs.filter((x) => x.photo).length, xs.filter((x) => x.hours).length, xs.filter((x) => x.website).length, xs.length,
    ];
    const cats = new Map(places.CATEGORIES.map((c) => [c.label, c]));
    const canTags = !!features?.includes('search-tags');
    const scores: Record<string, KindScore> = {};
    const kCases = cases as KindCase[];
    await eachParallel(kCases, async (c) => {
      const cat = cats.get(c.label);
      if (!cat) throw new Error(`${c.id}: no category ${c.label} in src/places.ts`);
      const answer = await places.PlaceSearch.search(c.query, { center: c.at, origin: c.at, radiusKm: 1.5, via: 'photon' })
        .catch(() => ({ category: c.label, results: [] }));
      if (answer.category !== c.label) throw new Error(`${c.id}: "${c.query}" is ${answer.category}, not ${c.label}`);
      const found = answer.results.slice().sort((a, b) => (a.distance ?? 0) - (b.distance ?? 0)).slice(0, 30);
      await places.PlaceSearch.enrich(found).catch(() => found);
      view.at = c.at;
      view.km = 1.5;
      const vBounds = bounds();
      const rank = (list: PlaceSearchResult[], lim: number) =>
        list
          .map((p) => ({
            p,
            s: (p.score || 0) - (distM(c.at, p.lngLat) / 1000) * 0.6 - (vBounds.contains(p.lngLat) ? 0 : 3)
              + (cat.label.startsWith('Town halls') && /migra|einwohner|integration|population/i.test(p.title) ? 4 : 0),
          }))
          .sort((a, b) => b.s - a.s)
          .slice(0, lim)
          .map((x) => x.p);
      const item = (p: PlaceSearchResult): Item => ({
        id: p.id, name: p.title, ll: p.lngLat, photo: !!p.photo, hours: !!p.hours, website: !!p.website, unnamed: !!p.unnamed,
      });
      const ref = answer.results.map(item);
      const refShown = rank(found, 15).slice(0, 10).map(item);
      const refNear = found.slice(0, 5).map(item);
      let cand: Item[] | null = null;
      let candShown: Item[] = [];
      let candPool: Item[] = [];
      if (canTags) {
        const mine = await places.PlaceSearch.search(c.query, { center: c.at, origin: c.at, radiusKm: 1.5, via: 'engine' }).catch(() => null);
        if (mine) {
          const nearest = places.nearestPool(mine.results, c.at, 30);
          if (places.PlaceSearch.wantsDetails(nearest)) await places.PlaceSearch.enrich(nearest).catch(() => nearest);
          cand = mine.results.map(item);
          candPool = nearest.map(item);
          candShown = rank(nearest, 10).map(item);
        }
      }
      const recallOf = (xs: Item[], pool: Item[]) => (xs.length ? xs.filter((x) => pool.some((y) => same(x, y))).length / xs.length : null);
      let both: [Info, Info] | null = null;
      if (cand) {
        const ps = found.map(item).map((x) => [x, cand!.find((y) => same(x, y))] as const).filter((p): p is readonly [Item, Item] => !!p[1]);
        both = [infoOf(ps.map((p) => p[0])), infoOf(ps.map((p) => p[1]))];
      }
      scores[c.id] = {
        ref: ref.length, refInfo: infoOf(refShown), cand: cand ? cand.length : null, candInfo: cand ? infoOf(candShown) : null,
        recall: cand ? recallOf(ref, cand.slice(0, 40)) : null, recallShown: cand ? recallOf(refShown, cand.slice(0, 40)) : null,
        pool: cand ? recallOf(ref, candPool) : null, near5: cand ? recallOf(refNear, cand.slice(0, 5)) : null,
        near5named: cand ? recallOf(refNear, cand.filter((x) => !x.unnamed).slice(0, 5)) : null,
        unnamed: cand ? cand.filter((x) => x.unnamed).length : null,
        unnamed5: cand ? cand.slice(0, 5).filter((x) => x.unnamed).length : null,
        both, firstRef: ref.length ? distM(c.at, ref[0].ll) : null, firstCand: cand?.length ? distM(c.at, cand[0].ll) : null,
      };
    });
    await finish();
    console.log(`\n${kCases.length} pairs (kind × place)${missing ? `, ${missing} answers not recorded (run with --record)` : ''}, engine ${KANTE}`);
    if (!canTags) {
      const noMeta = features ? '' : ': no meta recorded';
      console.log(`The engine cannot search by kind of place (GetMeta features lack "search-tags"${noMeta}): the candidate is not available there.`);
    }
    const info = (xs: KindScore[], k: 'refInfo' | 'candInfo') => {
      const v = xs.map((x) => x[k]).filter((x): x is Info => !!x);
      const n = v.reduce((a, x) => a + x[3], 0);
      return [0, 1, 2].map((j) => pct(n ? v.reduce((a, x) => a + x[j], 0) / n : null)).join(' ');
    };
    const row = (name: string, list: KindCase[]) => {
      const xs = list.map((c) => scores[c.id]);
      const ref = `${pct(share(xs, (x) => !x.ref))} ${(mean(xs.map((x) => x.ref)) ?? 0).toFixed(1).padStart(5)}  ${info(xs, 'refInfo')}`;
      const cand = canTags
        ? [
          pct(mean(xs.map((x) => x.recall))), pct(mean(xs.map((x) => x.recallShown))), pct(mean(xs.map((x) => x.pool))),
          pct(mean(xs.map((x) => x.near5))), pct(share(xs, (x) => !x.cand)),
          `${(mean(xs.map((x) => x.cand)) ?? 0).toFixed(1).padStart(5)}  ${info(xs, 'candInfo')}`,
        ].join(' ')
        : '   not available here';
      return `${name.slice(0, 22).padEnd(22)}${String(list.length).padStart(4)} │ ${ref} │ ${cand}`;
    };
    console.log([
      `\n${''.padEnd(26)} │ the app before (Photon)              │ the app on the engine's Search by tag`,
      `${'group'.padEnd(22)}   n │ empty  mean  photo hours   web │ rec40 rec10  pool near5 empty  mean  photo hours   web`,
      '─'.repeat(116),
    ].join('\n'));
    for (const g of [...new Set(kCases.map((c) => c.group))]) console.log(row(g, kCases.filter((c) => c.group === g)));
    console.log('─'.repeat(116));
    for (const l of [...new Set(kCases.map((c) => c.label))].sort()) console.log(row(`  ${l}`, kCases.filter((c) => c.label === l)));
    console.log(`${'─'.repeat(116)}\n${row('all', kCases)}`);
    if (canTags) {
      const sum = (xs: Info[]) => xs.reduce<Info>((a, x) => [a[0] + x[0], a[1] + x[1], a[2] + x[2], a[3] + x[3]], [0, 0, 0, 0]);
      const bothRef = sum(kCases.map((c) => scores[c.id].both?.[0]).filter((x): x is Info => !!x));
      const bothCand = sum(kCases.map((c) => scores[c.id].both?.[1]).filter((x): x is Info => !!x));
      const sh = (x: Info) => [0, 1, 2].map((j) => pct(x[3] ? x[j] / x[3] : null)).join(' / ');
      console.log(
        `\nOf the ${bothRef[3]} places both list (the app's 30 nearest that enrich() looked up), `
        + `photo / hours / website: before ${sh(bothRef)}, now ${sh(bothCand)}`,
      );
      const UTILITY = /^(Cash machines|Toilets|Drinking water|Parking|Charging stations|Bike rental|Petrol stations)$/;
      const med = (xs: (number | null)[]) => {
        const v = xs.filter((x): x is number => x != null).sort((a, b) => a - b);
        return v.length ? v[Math.floor(v.length / 2)] : null;
      };
      console.log(`\n${''.padEnd(26)}  unnamed unnamed/5 near5 near5named  pool  first before  first now`);
      const buckets = [
        ['utility kinds', kCases.filter((c) => UTILITY.test(c.label))],
        ['other kinds', kCases.filter((c) => !UTILITY.test(c.label))],
        ['all', kCases],
      ] as const;
      for (const [name, list] of buckets) {
        const xs = list.map((c) => scores[c.id]);
        const both = xs.filter((x) => x.firstRef != null && x.firstCand != null);
        const cols = [
          (mean(xs.map((x) => x.unnamed)) ?? 0).toFixed(1).padStart(7),
          (mean(xs.map((x) => x.unnamed5)) ?? 0).toFixed(1).padStart(9),
          pct(mean(xs.map((x) => x.near5))),
          pct(mean(xs.map((x) => x.near5named))).padStart(10),
          pct(mean(xs.map((x) => x.pool))),
          String(Math.round(med(both.map((x) => x.firstRef)) ?? 0)).padStart(12),
          String(Math.round(med(both.map((x) => x.firstCand)) ?? 0)).padStart(10),
        ];
        console.log(`${name.padEnd(22)}${String(list.length).padStart(4)}  ${cols.join(' ')}`);
      }
    }
    process.exit(suiteGate('kinds', kCases.map((c) => c.id), scores, canTags ? 'recall' : null, (s) => (s as KindScore).recall));
  }

  interface PinScore { ref: string | null; cand: string | null; exact: boolean; same: boolean; refPoi: boolean | null; candPoi: boolean | null }
  const core = (label: string) => fold(label.replace(/^Near /, ''));
  const streetOf = (label: string) => core(label).replace(/\s+\d+\s*\p{L}?$/u, '');
  const engineLabel = (p: Place | null, at: LngLat) =>
    (!p?.name ? null : ((p.distM ?? (p.kind === PlaceKind.COORD ? 0 : distM(at, ll(p.pos)))) > 80 ? `Near ${p.name}` : p.name));
  const scores: Record<string, PinScore> = {};
  const pCases = cases as PinCase[];
  await eachParallel(pCases, async (c) => {
    const ref = await places.PlaceSearch.reverse(c.at, { via: 'photon' }).catch(() => null);
    const cand = features?.includes('reverse-poi')
      ? (await places.PlaceSearch.reverse(c.at, { via: 'engine' }).catch(() => null))?.title ?? null
      : engineLabel(await engineReverse(c.at), c.at);
    const r = ref ? ref.title : null;
    const names = (l: string | null) => (c.poi && l ? core(l) === fold(c.poi.name) : null);
    scores[c.id] = {
      ref: r, cand, exact: !!r && r === cand,
      same: !!r && !!cand && (core(r) === core(cand) || streetOf(r) === streetOf(cand)),
      refPoi: names(r), candPoi: names(cand),
    };
  });
  await finish();
  const missNote = missing ? `, ${missing} answers not recorded (run with --record)` : '';
  const revNote = `The engine ${features?.includes('reverse-poi') ? 'has' : 'lacks'} "reverse-poi" (a named place under the pin first, dist_m)`;
  console.log(`\n${pCases.length} pins${missNote}, engine ${KANTE}\n${revNote}${features ? '' : ' (no meta recorded)'}.`);
  const row = (name: string, list: PinCase[]) => {
    const xs = list.map((c) => scores[c.id]);
    const poi = list.every((c) => c.poi) ? `${pct(share(xs, (x) => !!x.refPoi))} ${pct(share(xs, (x) => !!x.candPoi))}` : '    –     –';
    const agree = `${pct(share(xs, (x) => x.exact))} ${pct(share(xs, (x) => x.same))}`;
    const empty = `${pct(share(xs, (x) => !x.ref))} ${pct(share(xs, (x) => !x.cand))}`;
    return `${name.padEnd(10)}${String(list.length).padStart(5)} │ ${agree} │ ${empty} │ ${poi}`;
  };
  console.log([
    `\n${''.padEnd(15)} │ agreement   │ says nothing │ names the place`,
    `${'group'.padEnd(10)}${'n'.padStart(5)} │ exact  same │   app engine │   app engine`,
    '─'.repeat(64),
  ].join('\n'));
  for (const g of [...new Set(pCases.map((c) => c.group))]) console.log(row(g, pCases.filter((c) => c.group === g)));
  console.log(`${'─'.repeat(64)}\n${row('all', pCases)}`);
  if (SHOW) {
    const odd = pCases.filter((c) => !scores[c.id].same).slice(0, SHOW);
    console.log(`\n${odd.length} pins the two label differently:`);
    for (const c of odd) {
      const poi = c.poi ? `  (on ${JSON.stringify(c.poi.name)})` : '';
      console.log(`  ${c.id.padEnd(14)} ${c.at.join(', ')}  app ${JSON.stringify(scores[c.id].ref)}  engine ${JSON.stringify(scores[c.id].cand)}${poi}`);
    }
  }
  process.exit(suiteGate('reverse', pCases.map((c) => c.id), scores, 'same', (s) => ((s as PinScore).same ? 1 : 0)));
}

type SystemName = 'site' | 'kante';
const SYSTEMS: Record<SystemName, (c: EvalCase) => Promise<Row[]>> = {
  async site(c) {
    view.at = c.at;
    view.km = c.viewKm;
    state.searchState.field = 'to';
    fields.inputs.to.value = c.q;
    await page.search(c.q);
    for (let again = 0; RECORD && again < 3; again++) {
      const before = asked;
      while (inFlight.size) await Promise.allSettled([...inFlight]);
      await page.search(c.q);
      if (asked === before && !inFlight.size) break;
    }
    return state.searchState.results.map((r) => ({ title: r.title, subtitle: r.subtitle, kind: r.kind, ll: r.lngLat }));
  },
  async kante(c) {
    const body = await engineSearch(create(SearchRequestSchema, { q: c.q, near: coord([c.at[0], c.at[1]]), limit: 10 }), 5);
    return (body?.results || []).map((p) => ({
      title: p.name, subtitle: p.detail || p.modes.map(modeWord).join(', '),
      kind: (PlaceKind[p.kind] || '').toLowerCase(), ll: ll(p.pos),
    }));
  },
};

const isRight = (c: EvalCase, r: Row) => c.ll.some((p) => distM(p, r.ll) <= c.m);
const rankOf = (c: EvalCase, rows: Row[]) => {
  const i = rows.slice(0, 10).findIndex((r) => isRight(c, r));
  return i < 0 ? null : i + 1;
};
const all = readJson<EvalCase[]>(fileURLToPath(new URL(SUITE === 'li' ? 'cases-li.json' : 'cases.json', HERE)));
const cases = all.filter((c, i) => (!GROUP || GROUP.split(',').includes(c.group)) && (!SHARD || i % SHARD[1] === SHARD[0]));
if (!cases.length) fail(`no cases${GROUP ? ` in group ${GROUP}` : ''}`, 2);
const ranks: Record<SystemName, Record<string, number | null>> = { site: {}, kante: {} };
const empty: Record<SystemName, Record<string, boolean>> = { site: {}, kante: {} };
const rows: Record<SystemName, Record<string, Row[]>> = { site: {}, kante: {} };

for (const [i, c] of cases.entries()) {
  await Promise.all((['site', 'kante'] as SystemName[]).map(async (s) => {
    const r = await SYSTEMS[s](c);
    ranks[s][c.id] = rankOf(c, r);
    empty[s][c.id] = !r.length;
    rows[s][c.id] = r;
  }));
  if (RECORD && (i + 1) % 25 === 0) {
    saveAnswers();
    const min = (Date.now() - t0) / 60000;
    const rem = ((min / (i + 1)) * (cases.length - i - 1)).toFixed(0);
    console.log(`  ${i + 1}/${cases.length} cases, ${asked} requests, ${min.toFixed(1)} min (about ${rem} min to go)`);
  }
}
await finish();

const score = (s: SystemName, list: EvalCase[]) => {
  const r = list.map((c) => ranks[s][c.id]);
  const n = list.length || 1;
  const sh = (f: (x: number | null) => boolean) => r.filter(f).length / n;
  return {
    n: list.length, top1: sh((x) => x === 1), top3: sh((x) => x != null && x <= 3), top10: sh((x) => x != null),
    mrr: r.reduce<number>((a, x) => a + (x ? 1 / x : 0), 0) / n, empty: list.filter((c) => empty[s][c.id]).length / n,
  };
};
const groups = [...new Set(cases.map((c) => c.group))];
interface Baseline { photon?: boolean; kante?: string; systems: Record<SystemName, Record<string, number | null>> }
const saved: Baseline | null = fs.existsSync(BASELINE) ? readJson<Baseline>(fileURLToPath(BASELINE)) : null;
const base = saved && !!saved.photon === PHOTON ? saved : null;
const delta = (s: SystemName, list: EvalCase[]) => {
  if (!base?.systems[s] || list.some((c) => !(c.id in base.systems[s]))) return '';
  const was = list.filter((c) => {
    const x = base.systems[s][c.id];
    return x != null && x <= 3;
  }).length / list.length;
  const d = (score(s, list).top3 - was) * 100;
  return Math.abs(d) < 0.05 ? '     ' : `${d > 0 ? '+' : ''}${d.toFixed(1)}`.padStart(5);
};
const line = (name: string, list: EvalCase[]) => {
  const a = score('site', list);
  const k = score('kante', list);
  const sCols = `${pct(a.top1)} ${pct(a.top3)} ${delta('site', list).padStart(5)} ${pct(a.top10)} ${a.mrr.toFixed(3)} ${pct(a.empty)}`;
  const kCols = `${pct(k.top1)} ${pct(k.top3)} ${pct(k.top10)} ${k.mrr.toFixed(3)}`;
  return `${name.padEnd(14)}${String(a.n).padStart(5)} │ ${sCols} │ ${kCols}`;
};
console.log([
  `\n${cases.length} cases${missing ? `, ${missing} answers not recorded (run with --record)` : ''}${IS_LIVE ? '' : `, engine ${KANTE}`}`,
  '',
  `${''.padEnd(14)}      │ the page's search (%)                    │ Kante Search alone (%)`,
  `${'group'.padEnd(14)}${'n'.padStart(5)} │  top1  top3     Δ top10   MRR  empty │  top1  top3 top10   MRR`,
  '─'.repeat(97),
].join('\n'));
for (const g of groups) console.log(line(g, cases.filter((c) => c.group === g)));
console.log('─'.repeat(97));
for (const st of [...new Set(cases.map((c) => c.style))].sort()) console.log(line(`  ${st}`, cases.filter((c) => c.style === st)));
console.log(`${'─'.repeat(97)}\n${line('all', cases)}`);
const macro = (s: SystemName) => groups.reduce((a, g) => a + score(s, cases.filter((c) => c.group === g)).top3, 0) / groups.length;
const photonNote = PHOTON ? '' : ' (--photon to include it): its place names and kinds of place come mostly from Photon';
console.log([
  '\ntop3: the first right answer is in the 3 rows the list shows before "Show more". Δ: top3 since baseline.json.',
  `The page's search ${PHOTON ? 'with' : 'without'} Photon${photonNote}.`,
  `Mean of the groups' top3: page ${pct(macro('site'))}, Kante ${pct(macro('kante'))}`,
].join('\n'));

const judged: Record<string, { g: number; why?: string }> = {};
for (const ln of fs.existsSync(JUDGED) ? fs.readFileSync(JUDGED, 'utf8').split('\n') : []) {
  try {
    const j = JSON.parse(ln);
    if (typeof j.k === 'string' && [0, 1, 2, 3].includes(j.g)) judged[j.k] = { g: j.g, why: j.why };
  } catch {}
}
const shownRow = (c: EvalCase, r: Row) => {
  const d = distM(c.at, r.ll);
  return `${r.title} — ${r.subtitle} [${r.kind}] · ${d < 1000 ? `${Math.round(d)} m` : `${(d / 1000).toFixed(1)} km`} from the map's middle`;
};
const listOf = (c: EvalCase, s: SystemName) => ({
  q: c.q, want: c.want, map: c.local ? 'near what they want' : 'in another town',
  results: rows[s][c.id].slice(0, 3).map((r) => shownRow(c, r)),
});
const keyOf = (l: ReturnType<typeof listOf>) => crypto.createHash('sha1').update(JSON.stringify(l)).digest('hex').slice(0, 16);
if (Object.keys(judged).length) {
  console.log("\nThe judges' grade of the top three rows (0 nothing useful … 3 what was wanted, first), mean of those judged:");
  for (const g of [...groups, 'all']) {
    const list = g === 'all' ? cases : cases.filter((c) => c.group === g);
    const grades = (s: SystemName) => list.map((c) => judged[keyOf(listOf(c, s))]?.g).filter((x): x is number => x != null);
    const [a, k] = [grades('site'), grades('kante')];
    const fmt = (x: number[]) => (x.length ? (x.reduce((p, q) => p + q, 0) / x.length).toFixed(2) : '  – ');
    console.log(`  ${g.padEnd(12)} page ${fmt(a)} (${a.length}/${list.length})   Kante ${fmt(k)} (${k.length}/${list.length})`);
  }
}
const judgeOut = opt('--judge-out');
if (judgeOut) {
  const todo = new Map<string, ReturnType<typeof listOf>>();
  for (const c of cases) {
    for (const s of ['site', 'kante'] as SystemName[]) {
      const l = listOf(c, s);
      const k = keyOf(l);
      if (!judged[k]) todo.set(k, l);
    }
  }
  fs.writeFileSync(judgeOut, [...todo].map(([k, l]) => JSON.stringify({ k, ...l })).join('\n') + (todo.size ? '\n' : ''));
  console.log(`\n${todo.size} lists to judge → ${judgeOut}`);
}
if (base) {
  const moved = (s: SystemName, better: boolean) => cases.filter((c) => {
    if (!(c.id in (base.systems[s] || {}))) return false;
    const top = (x: number | null) => x != null && x <= 3;
    return better ? !top(base.systems[s][c.id]) && top(ranks[s][c.id]) : top(base.systems[s][c.id]) && !top(ranks[s][c.id]);
  });
  const up = moved('site', true);
  const down = moved('site', false);
  if (up.length || down.length) {
    console.log(`\nSince the baseline: ${up.length} cases into the top 3, ${down.length} out of it.`);
    for (const c of down.slice(0, 15)) {
      console.log(`  worse  ${c.id.padEnd(18)} ${JSON.stringify(c.q)}  ${base.systems.site[c.id]} → ${ranks.site[c.id] ?? '–'}`);
    }
  }
}
if (SHOW) {
  const wrong = cases.filter((c) => {
    const x = ranks[SHOW_SYSTEM][c.id];
    return (!STYLE || c.style === STYLE) && (x == null || x > 3);
  }).slice(0, SHOW);
  console.log(`\n${wrong.length} cases ${SHOW_SYSTEM === 'site' ? 'the page' : 'Kante'} gets wrong:`);
  for (const c of wrong) {
    const rank = ranks[SHOW_SYSTEM][c.id] ?? '–';
    console.log(`\n  ${c.id}  ${JSON.stringify(c.q)}  (right within ${c.m} m of ${c.src}; map at ${c.at.join(', ')})  rank ${rank}`);
    for (const r of rows[SHOW_SYSTEM][c.id].slice(0, 5)) {
      const d = Math.min(...c.ll.map((p) => distM(p, r.ll)));
      const off = d < 1000 ? `${Math.round(d)} m` : `${(d / 1000).toFixed(1)} km`;
      console.log(`      ${isRight(c, r) ? '✓' : ' '} ${r.title}  ·  ${r.subtitle}  [${r.kind}]  ${off} off`);
    }
    if (!rows[SHOW_SYSTEM][c.id].length) console.log('      (no results)');
  }
}
if (args.includes('--update-baseline')) {
  if (SHARD || missing || !IS_LIVE) {
    fail('\n--update-baseline needs the cases all recorded, with the live engine (no --shard, --kante)', 2);
  }
  const keep = GROUP && saved && !!saved.photon === PHOTON ? saved.systems : { site: {}, kante: {} };
  const systems = Object.fromEntries((['site', 'kante'] as SystemName[]).map((s) => [s, { ...keep[s], ...ranks[s] }])) as Baseline['systems'];
  const note = `Ranks of the first right answer per case (null: not in the first 10), written by eval.mts --update-baseline${PHOTON ? ' --photon' : ''}.`;
  fs.writeFileSync(BASELINE, JSON.stringify({ note, photon: PHOTON, kante: KANTE, systems }) + '\n');
  console.log(`\n${baseName} written`);
}
if (CHECK) {
  if (missing) fail(lackingMsg());
  if (!base) fail(`\nNo baseline for these options (${baseName}): --update-baseline first`);
  const unranked = cases.filter((c) => !(c.id in base.systems.site)).length;
  if (unranked) fail(`\n${baseName} has no rank for ${unranked} of these cases`);
  const was = cases.filter((c) => {
    const x = base.systems.site[c.id];
    return x != null && x <= 3;
  }).length / cases.length;
  if (score('site', cases).top3 < was - 1e-9) {
    fail(`\nThe page's top3 fell from ${pct(was)} % to ${pct(score('site', cases).top3)} %`);
  }
}
process.exit(0);
