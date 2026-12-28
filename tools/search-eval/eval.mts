// Search evaluation: page search, Kante Search, category search (--suite kinds), and reverse geocoding (--suite reverse).
//   node --experimental-test-module-mocks tools/search-eval/eval.mts [--suite main|li|kinds|reverse] [--kante <url>]
//     [--fresh] [--record] [--shard k/n] [--photon] [--pace ms] [--parallel n] [--group g,...] [--style s] [--show n]
//     [--system site|kante] [--judge-out file] [--update-baseline] [--check]
import fs from 'node:fs';
import { mock } from 'node:test';
import { fileURLToPath } from 'node:url';
import { create, fromBinary, fromJson, toBinary, toJson, type DescMessage, type JsonValue } from '@bufbuild/protobuf';
import { Code, ConnectError } from '@connectrpc/connect';
import {
  BBoxSchema,
  MetaSchema,
  PlaceSchema,
  ReverseRequestSchema,
  SearchRequestSchema,
  SearchResponseSchema,
  type Meta,
} from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import { distKm } from '../../apps/web/src/geo.ts';
import {
  PlaceKind,
  coord,
  ll,
  modeOf,
  modeWord,
  type Place,
  type SearchRequest,
  type SearchResponse,
} from '../../apps/web/src/kante-api.ts';
import type { PlaceSearchResult } from '../../apps/web/src/places.ts';
import { fmtDist, platformKey } from '../../apps/web/src/util.ts';
import {
  die,
  fold,
  groupBy,
  kanteClient,
  loadPlatformMap,
  opt,
  pool,
  quantile,
  readJson,
  sha1,
  sleep,
  sortObj,
  sum,
  writeJson,
} from '../lib.mts';

export type { PlaceSearchResult };
export type PlacesModule = typeof import('../../apps/web/src/places.ts');
export interface EvalCase {
  id: string;
  group: string;
  style: string;
  q: string;
  at: LngLat;
  viewKm: number;
  ll: LngLat[];
  m: number;
  local: boolean;
  want: string;
  target: string;
  src: string;
}
export interface KindCase {
  id: string;
  group: string;
  place: string;
  src: string;
  at: LngLat;
  label: string;
  query: string;
}
export interface PinCase {
  id: string;
  group: string;
  at: LngLat;
  poi?: { name: string; tag: string; src: string };
}
type SystemName = 'site' | 'kante';
type Answer = { s: number; b: unknown };
type Row = { title: string; subtitle: string; kind: string; ll: LngLat };
const HERE = new URL('./', import.meta.url),
  ROOT = new URL('../../', import.meta.url),
  SRC = new URL('apps/web/src/', ROOT),
  APP = new URL('app/', SRC);
const JUDGED = new URL('judged.jsonl', HERE),
  LIVE = 'https://kante.omniroute.app',
  args = process.argv.slice(2);
const has = (f: string) => args.includes(f),
  o = (k: string, d = '') => opt(k, d, args),
  baseOf = (u: URL) => decodeURIComponent(u.pathname.split('/').pop()!);
const SUITE = o('--suite', 'main');
if (!['main', 'li', 'kinds', 'reverse'].includes(SUITE)) die(`no suite ${SUITE}: main, li, kinds or reverse`, 2);
const KANTE = o('--kante', LIVE).replace(/\/+$/, ''),
  IS_LIVE = KANTE === LIVE,
  FRESH = has('--fresh'),
  RECORD = has('--record'),
  CHECK = has('--check');
const PAGE_SUITE = SUITE === 'main' || SUITE === 'li',
  PHOTON = has('--photon') || !PAGE_SUITE;
const GROUP = o('--group'),
  STYLE = o('--style'),
  SHOW = Number(o('--show', '0')),
  SHOW_SYSTEM = o('--system', 'site') as SystemName;
const gFilter = GROUP ? GROUP.split(',') : null,
  SHARD = o('--shard') ? o('--shard').split('/').map(Number) : null;
const PARALLEL = Math.max(1, Number(o('--parallel') || (RECORD || FRESH ? 6 : 1)));
const BASELINE = new URL(
    `baseline${SUITE === 'main' ? '' : `-${SUITE}`}${PAGE_SUITE && PHOTON ? '-photon' : ''}.json`,
    HERE,
  ),
  baseName = baseOf(BASELINE);
const readAnswers = (p: string) => (fs.existsSync(p) ? readJson<Record<string, Answer>>(p) : {});
function makeStore(file: URL) {
  const fp = fileURLToPath(file),
    re = new RegExp(
      `^${baseOf(file)
        .replace(/\.json\.gz$/, '')
        .replace(/[.]/g, '\\.')}\\.\\d+\\.json\\.gz$`,
    );
  const shards = fs
      .readdirSync(HERE)
      .filter((f) => re.test(f))
      .map((f) => fileURLToPath(new URL(f, HERE))),
    data = readAnswers(fp);
  for (const f of SHARD ? shards.filter((x) => x.endsWith(`.${SHARD[0]}.json.gz`)) : shards)
    Object.assign(data, readAnswers(f));
  const st = {
    data,
    dirty: !SHARD && shards.length > 0,
    save() {
      if (!st.dirty) return;
      writeJson(SHARD ? fp.replace(/\.json\.gz$/, `.${SHARD[0]}.json.gz`) : fp, sortObj(Object.entries(data)));
      if (!SHARD) for (const f of shards) fs.rmSync(f, { force: true });
      st.dirty = false;
    },
  };
  return st;
}
const STEM = SUITE === 'main' ? 'answers' : `answers-${SUITE}`,
  store = makeStore(new URL(`${STEM}.json.gz`, HERE));
const engineStore = IS_LIVE
  ? store
  : makeStore(new URL(`${STEM}.${new URL(KANTE).host.replace(/[^\w.-]/g, '_')}.json.gz`, HERE));
const saveAnswers = () => [store, engineStore].forEach((s) => s.save());
let missing = 0,
  asked = 0;
const lacking: string[] = [],
  failures = new Map<string, number>(),
  used = new Set<string>(),
  inFlight = new Set<Promise<Answer>>();
const lack = (key: string) => {
  missing++;
  if (lacking.length < 10) lacking.push(key);
};
const pickKeys = <T extends object>(obj: T, keys: string[]) =>
  Object.fromEntries(keys.filter((k) => k in obj).map((k) => [k, (obj as Record<string, unknown>)[k]]));
const PHOTON_KEYS =
  'osm_type osm_id osm_key osm_value name countrycode street housenumber city town village locality district'.split(
    ' ',
  );
const OSM_TAGS =
  'website contact:website opening_hours phone contact:phone wheelchair image wikimedia_commons wikidata cuisine stars'.split(
    ' ',
  );
function trim(url: string, body: unknown): unknown {
  const b = body as Record<string, any>;
  if (url.includes('api3.geo.admin.ch'))
    return {
      results: (b.results || []).map((r: any) => ({
        attrs: pickKeys(r.attrs, ['label', 'origin', 'lon', 'lat', 'objectclass']),
      })),
    };
  if (url.includes('photon.komoot.io'))
    return {
      features: (b.features || []).map((f: any) => ({
        geometry: { coordinates: f.geometry.coordinates },
        properties: pickKeys(f.properties || {}, PHOTON_KEYS),
      })),
    };
  if (url.includes('api.openstreetmap.org') || url.includes('overpass-api.de'))
    return {
      elements: (b.elements || []).map((x: any) => {
        const tags = x.tags || {},
          kept = pickKeys(tags, OSM_TAGS) as Record<string, string>;
        Object.keys(tags)
          .filter((k) => !(k in kept))
          .slice(0, 25)
          .forEach((_, i) => (kept[`_${i}`] = ''));
        return { type: x.type, id: x.id, tags: kept };
      }),
    };
  return url.includes('www.wikidata.org')
    ? {
        entities: Object.fromEntries(
          Object.entries(b.entities || {}).map(([q, e]: [string, any]) => [
            q,
            { claims: pickKeys(e.claims || {}, ['P18', 'P154']) },
          ]),
        ),
      }
    : body;
}
const kanteHost = new URL(KANTE).host,
  nextAt = new Map<string, Promise<void>>(),
  netFetch = globalThis.fetch,
  UA = 'santiago-de-claude-search-eval/1.0';
const GAP: Record<string, number> = {
  'photon.komoot.io': Math.max(1500, Number(o('--pace') || 3000)),
  'api3.geo.admin.ch': 120,
  [kanteHost]: /^(localhost|127\.|\[::1\])/.test(kanteHost) ? 5 : 120,
  'api.openstreetmap.org': 1000,
  'overpass-api.de': 3000,
  'www.wikidata.org': 6500,
};
const paced = (host: string, prev = nextAt.get(host) || Promise.resolve()) => {
  nextAt.set(
    host,
    prev.then(() => sleep(GAP[host] ?? 200)),
  );
  return prev;
};
const respond = (a: Answer) => ({ ok: a.s >= 200 && a.s < 300, status: a.s, json: async () => structuredClone(a.b) });
const failHost = (host: string, key: string, suffix = '') => {
  const n = (failures.get(host) || 0) + 1;
  failures.set(host, n);
  if (n === 5) console.error(`  ${host} has not answered 5 times in a row: not asked again in this run${suffix}`);
  lack(key);
};
async function ask(url: string, init?: RequestInit): Promise<Answer> {
  const host = new URL(url).host;
  for (let attempt = 0; ; attempt++) {
    await paced(host);
    asked++;
    try {
      const headers = { ...(init?.headers as Record<string, string> | undefined), 'User-Agent': UA };
      const res = await netFetch(url, {
        ...init,
        headers,
        signal: AbortSignal.timeout(host === 'photon.komoot.io' ? 60000 : 20000),
      });
      if ((res.status === 429 || res.status >= 500) && attempt < 2) throw new Error(`HTTP ${res.status}`);
      return { s: res.status, b: res.ok ? trim(url, await res.json()) : null };
    } catch (e) {
      if (attempt >= 2) return { s: 599, b: null };
      console.warn(`  ${host}: ${(e as Error).message}, again in ${2 ** attempt * 3} s`);
      await sleep(2 ** attempt * 3000);
    }
  }
}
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
      failHost(host, key, ' (run --record again later)');
      return respond(a);
    }
    failures.set(host, 0);
    store.data[key] = a;
    store.dirty = true;
  }
  return respond(store.data[key]);
}
const KINDS_MAP: Record<string, PlaceKind> = {
  station: PlaceKind.STATION,
  address: PlaceKind.ADDRESS,
  poi: PlaceKind.POI,
  coord: PlaceKind.COORD,
};
const searchOf = (b: unknown, x = b as { pb?: JsonValue; results?: Record<string, any>[] } | null): SearchResponse =>
  x?.pb
    ? fromJson(SearchResponseSchema, x.pb)
    : create(SearchResponseSchema, {
        results: (x?.results || []).map((p) => ({
          id: p.id || '',
          kind: KINDS_MAP[p.kind || ''] ?? PlaceKind.UNSPECIFIED,
          name: p.name || '',
          detail: p.detail,
          pos: coord([p.lon || 0, p.lat || 0]),
          modes: (p.modes || []).map(modeOf),
          distM: p.distM != null ? Math.round(p.distM) : undefined,
          icon: p.icon,
          category: p.category,
          info: p.info,
        })),
      });
const searchKey = (q: SearchRequest, digits: number) => {
  const p = new URLSearchParams({
    q: q.q,
    lat: (q.near ? ll(q.near)[1] : 0).toFixed(digits),
    lon: (q.near ? ll(q.near)[0] : 0).toFixed(digits),
    limit: String(q.limit ?? 10),
  });
  if (q.tags.length) p.set('tags', q.tags.join(','));
  if (q.within) p.set('within', JSON.stringify(toJson(BBoxSchema, q.within)));
  if (q.radiusM != null) p.set('radius_m', String(q.radiusM));
  return `${KANTE}/api/search?${p}`;
};
const engine = kanteClient(KANTE, UA, netFetch),
  freshened = new Set<string>();
const PASSING = new Set([
  Code.Unavailable,
  Code.DeadlineExceeded,
  Code.ResourceExhausted,
  Code.Aborted,
  Code.Unknown,
  Code.Canceled,
]);
async function engineAnswer<S extends DescMessage>(
  key: string,
  schema: S,
  of: (b: unknown) => unknown,
  askLive: () => Promise<unknown>,
) {
  used.add(key);
  const st = engineStore.data;
  if (!st[key] || (FRESH && !freshened.has(key))) {
    if (!(RECORD || FRESH) || (failures.get(kanteHost) || 0) >= 5) {
      if (!st[key]) lack(key);
      return st[key]?.s === 200 ? of(st[key].b) : null;
    }
    await paced(kanteHost);
    asked++;
    try {
      st[key] = { s: 200, b: { pb: toJson(schema, (await askLive()) as never) } };
      failures.set(kanteHost, 0);
    } catch (e) {
      const err = ConnectError.from(e);
      if (PASSING.has(err.code)) {
        failHost(kanteHost, key);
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
  engineAnswer(searchKey(q, digits), SearchResponseSchema, searchOf, () =>
    engine.search(q),
  ) as Promise<SearchResponse | null>;
const engineReverse = (pos: LngLat) =>
  engineAnswer(
    `${KANTE}/api/reverse?lat=${pos[1].toFixed(6)}&lon=${pos[0].toFixed(6)}`,
    PlaceSchema,
    (b) => fromJson(PlaceSchema, (b as { pb: JsonValue }).pb),
    () => engine.reverse(create(ReverseRequestSchema, { pos: coord(pos) })),
  ) as Promise<Place | null>;
const engineMeta = () =>
  engineAnswer(
    `${KANTE}/api/meta`,
    MetaSchema,
    (b: any) => (b.pb ? fromJson(MetaSchema, b.pb) : create(MetaSchema, { features: b.features || [] })),
    () => engine.getMeta({}),
  ) as Promise<Meta | null>;
const frame = (flag: number, b: Uint8Array) =>
  Buffer.concat([Buffer.from([flag, b.length >>> 24, b.length >>> 16, b.length >>> 8, b.length]), b]);
async function engineFetch(url: string, init?: RequestInit) {
  const method = url.slice(`${LIVE}/kante.v1.Engine/`.length),
    body = new Uint8Array(init?.body as ArrayBuffer | Uint8Array).subarray(5);
  const h: [DescMessage, () => Promise<unknown>] | undefined =
    method === 'GetMeta'
      ? [MetaSchema, engineMeta]
      : method === 'Search'
        ? [SearchResponseSchema, () => engineSearch(fromBinary(SearchRequestSchema, body), 4)]
        : method === 'Reverse'
          ? [
              PlaceSchema,
              async () => {
                const q = fromBinary(ReverseRequestSchema, body);
                return q.pos ? engineReverse(ll(q.pos)) : null;
              },
            ]
          : undefined;
  const m = h ? await h[1]() : null,
    headers = { 'content-type': 'application/grpc-web+proto' };
  if (!h || !m)
    return new Response(null, {
      status: 200,
      headers: { ...headers, 'grpc-status': '14', 'grpc-message': 'not recorded' },
    });
  return new Response(
    Buffer.concat([frame(0, toBinary(h[0], m as never)), frame(0x80, Buffer.from('grpc-status: 0\r\n'))]),
    { status: 200, headers },
  );
}
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const mockMod = (spec: string, exports: Record<string, unknown>) =>
  mock.module(spec, (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const nothing = () => {},
  view = { at: [7.4474, 46.948] as LngLat, km: 1.5 },
  distM = (a: LngLat, b: LngLat) => distKm(a, b) * 1000;
const bounds = (dLat = view.km / Math.SQRT2 / 111.195, dLng = dLat / Math.cos((view.at[1] * Math.PI) / 180)) => {
  const [w, s, e, n] = [view.at[0] - dLng, view.at[1] - dLat, view.at[0] + dLng, view.at[1] + dLat];
  return {
    getWest: () => w,
    getSouth: () => s,
    getEast: () => e,
    getNorth: () => n,
    getNorthEast: () => ({ toArray: () => [e, n] }),
    contains: (pt: LngLat) => pt[0] >= w && pt[0] <= e && pt[1] >= s && pt[1] <= n,
  };
};
const element = (): Record<string, unknown> => ({
  querySelector: element,
  addEventListener: nothing,
  appendChild: nothing,
  setAttribute: nothing,
  classList: { add: nothing, remove: nothing, contains: () => false },
  style: {},
});
const PLACES_DIR = new URL('data/map-places/', ROOT),
  placesIndex = readJson<MapPlacesIndex>(fileURLToPath(new URL('index.json', PLACES_DIR)));
const PLACES: MapPlaces = {
    generated: placesIndex.generated,
    sources: placesIndex.sources,
    cats: placesIndex.cats,
    items: [],
  },
  tilesLoaded = new Set<string>();
let places!: PlacesModule;
const loadBox = (w: number, s: number, e: number, n: number) => {
  for (const [key, tw, ts, te, tn] of placesIndex.tiles) {
    if (tilesLoaded.has(key) || !(tw < e && te > w && ts < n && tn > s)) continue;
    tilesLoaded.add(key);
    PLACES.items.push(
      ...places.rowsOfTile(readJson<MapPlaceTileFile>(fileURLToPath(new URL(places.tileFileName(key), PLACES_DIR))))!,
    );
  }
  return true;
};
const loadAround = (
  pt: readonly number[],
  km: number,
  dLat = km / 111,
  dLng = km / (111 * Math.cos((pt[1] * Math.PI) / 180)),
) => loadBox(pt[0] - dLng, pt[1] - dLat, pt[0] + dLng, pt[1] + dLat);
const { MAP_LAYERS } = await import(new URL('map-layers.ts', SRC).href),
  PLATFORMS = loadPlatformMap(platformKey, new URL('data/stops/platforms.js', ROOT));
for (const [file, exp] of Object.entries<Record<string, unknown>>({
  'map.ts': { map: { getCenter: () => ({ toArray: () => [...view.at] }), getBounds: bounds } },
  'location.ts': { gpsOn: () => false, userLngLat: null },
  'search-pins.ts': { render: nothing, filled: { field: null, street: '', place: '' } },
  'map-places.ts': {
    PLACES,
    PLACES_NEAR_KM: 2,
    ensurePlacesNear: async (pt: LngLat, km: number) => loadAround(pt, km),
    loadPlaces: async () => {
      const b = bounds();
      loadBox(b.getWest(), b.getSouth(), b.getEast(), b.getNorth());
      return loadAround(view.at, 10);
    },
    GROUP_BY_KEY: Object.fromEntries(MAP_LAYERS.GROUPS.map((g: { key: string }) => [g.key, g])),
  },
  'live-vehicles.ts': { fmtDist },
  'routing.ts': { distKm },
  'platforms.ts': { PLATFORMS, platformKey },
}))
  mockMod(new URL(file, APP).href, exp);
Object.assign(globalThis, {
  window: globalThis,
  APP_CONFIG: {},
  fetch: replayFetch,
  location: { search: '' },
  document: {
    getElementById: (id: string) => (id === 'bundle-files' ? null : element()),
    createElement: element,
    head: element(),
    querySelectorAll: () => [],
    baseURI: 'http://localhost/',
  },
});
function StubMarker(this: unknown) {}
Object.assign(StubMarker.prototype, {
  setLngLat() {
    return this;
  },
  addTo() {
    return this;
  },
  remove() {
    return this;
  },
});
mockMod('maplibre-gl', { Marker: StubMarker });
const page: { search(text: string): Promise<void> } = await import(new URL('search-places.ts', APP).href);
places = await import(new URL('places.ts', SRC).href);
const state: { searchState: { field: string; results: (Omit<Row, 'll'> & { lngLat: LngLat })[] } } = await import(
  new URL('state.ts', APP).href
);
const fields: { inputs: Record<string, { value?: string }> } = await import(new URL('search.ts', APP).href);
await ((await import(new URL('engine.ts', SRC).href)) as { KANTE: { ready(): Promise<unknown> } }).KANTE.ready();
process.on('SIGINT', () => {
  saveAnswers();
  process.exit(130);
});
async function finish() {
  if (RECORD) {
    await sleep(5000);
    while (inFlight.size) await Promise.allSettled([...inFlight]);
  }
  if (RECORD && !GROUP && !SHARD) {
    const prune = (st: typeof store, keep: (k: string) => boolean) => {
      for (const k of Object.keys(st.data))
        if (!keep(k)) {
          delete st.data[k];
          st.dirty = true;
        }
    };
    if (IS_LIVE)
      prune(
        store,
        (k) =>
          used.has(k) ||
          (!PHOTON && k.startsWith('https://photon.komoot.io/')) ||
          (!IS_LIVE && k.startsWith(`${LIVE}/`)),
      );
    if (engineStore !== store) prune(engineStore, (k) => used.has(k));
  }
  saveAnswers();
}
const t0 = Date.now(),
  pct = (x: number | null) => (x == null || Number.isNaN(x) ? '    –' : (x * 100).toFixed(1).padStart(5));
const avg = (xs: (number | null)[], v = xs.filter((x): x is number => x != null && !Number.isNaN(x))) =>
  v.length ? sum(v) / v.length : null;
const mPct = <T,>(xs: T[], f: (x: T) => number | null) => pct(avg(xs.map(f)));
const sPct = <T,>(xs: T[], f: (x: T) => boolean) => pct(xs.length ? xs.filter(f).length / xs.length : null);
const m1 = <T,>(xs: T[], f: (x: T) => number | null) => (avg(xs.map(f)) ?? 0).toFixed(1);
const lackingMsg = () =>
  `\n${missing} answers needed are not recorded (--record), such as\n${lacking.map((k) => `  ${k.slice(0, 160)}`).join('\n')}`;
const missNote = () => (missing ? `, ${missing} answers not recorded (run with --record)` : '');
const writeBase = (payload: unknown) => {
  fs.writeFileSync(BASELINE, JSON.stringify(payload) + '\n');
  console.log(`\n${baseName} written`);
};
const printSections = <T,>(
  width: number,
  head: string[],
  sections: [string, T[]][][],
  render: (name: string, list: T[]) => string,
) =>
  console.log(
    [...head, ...sections.flatMap((sec) => ['─'.repeat(width), ...sec.map(([name, list]) => render(name, list))])].join(
      '\n',
    ),
  );
async function eachParallel<T>(list: T[], f: (x: T) => Promise<void>) {
  let done = 0;
  await pool(list, PARALLEL, async (x) => {
    await f(x);
    if ((RECORD || FRESH) && ++done % 25 === 0) {
      saveAnswers();
      console.log(`  ${done}/${list.length} cases, ${asked} requests, ${((Date.now() - t0) / 60000).toFixed(1)} min`);
    }
  });
}
const loadCases = <T extends { group: string }>(file: string, extra?: (c: T) => boolean) => {
  const cs = readJson<T[]>(fileURLToPath(new URL(file, HERE))).filter(
    (c, i) => (!gFilter || gFilter.includes(c.group) || !!extra?.(c)) && (!SHARD || i % SHARD[1] === SHARD[0]),
  );
  return cs.length ? cs : die(`no cases${GROUP ? ` in group ${GROUP}` : ''}`, 2);
};
const checkIds = (ids: string[], map: Record<string, unknown>, what: string) => {
  const miss = ids.filter((id) => !(id in map)).length;
  if (miss) die(`\n${baseName} has no ${what} for ${miss} of these cases`);
};
type SuiteBase = { note: string; kante: string; metric: string | null; scores: Record<string, unknown> };
function suiteGate(
  suite: string,
  ids: string[],
  scores: Record<string, unknown>,
  metric: string | null,
  of: (s: unknown) => number | null,
) {
  const saved = fs.existsSync(BASELINE) ? readJson<SuiteBase>(fileURLToPath(BASELINE)) : null;
  if (has('--update-baseline')) {
    if (missing || SHARD) die('\n--update-baseline needs the cases all recorded (no --shard)', 2);
    writeBase({
      note: `Scores per case of eval.mts --suite ${suite}, written by --update-baseline.`,
      kante: KANTE,
      metric,
      scores: { ...(GROUP && saved ? saved.scores : {}), ...scores },
    });
  }
  if (!CHECK) return 0;
  if (!saved) die(`\nNo baseline for this suite (${baseName}): --update-baseline first`);
  if (missing) die(lackingMsg());
  if (!metric) die(`\nThe engine ${KANTE} cannot answer this suite`);
  checkIds(ids, saved.scores, 'score');
  if (saved.metric !== metric) {
    console.log(
      `\n${baseName} has no ${metric} of an engine that could answer (made with ${saved.kante}): nothing to compare`,
    );
    return 0;
  }
  const now = avg(ids.map((id) => of(scores[id]))),
    was = avg(ids.map((id) => of(saved.scores[id])));
  if (now != null && was != null && now < was - 1e-9)
    die(`\n${metric} fell from ${pct(was)} % (${saved.kante}) to ${pct(now)} %`);
  return 0;
}
if (!PAGE_SUITE) {
  const cases = loadCases<KindCase | PinCase>(`cases-${SUITE}.json`, (c) => !!gFilter?.includes((c as KindCase).label));
  const features = (await engineMeta())?.features ?? null;
  if (SUITE === 'kinds') {
    type Info = [number, number, number, number];
    type Item = {
      id: string;
      name: string;
      ll: LngLat;
      photo: boolean;
      hours: boolean;
      website: boolean;
      unnamed: boolean;
    };
    const osmId = (id: string, m = /^osm:([NWR])(\d+)$/i.exec(id), p = /^poi:(\d+)$/.exec(id)) =>
      m ? m[1].toUpperCase() + m[2] : p ? 'NWR'[Number(BigInt(p[1]) & 3n)] + String(BigInt(p[1]) >> 2n) : null;
    const same = (a: Item, b: Item) => {
      const ia = osmId(a.id),
        ib = osmId(b.id);
      if (ia && ib) return ia === ib;
      const na = fold(a.name),
        nb = fold(b.name);
      return !!na && !!nb && (na === nb || na.includes(nb) || nb.includes(na)) && distM(a.ll, b.ll) <= 50;
    };
    const infoOf = (xs: Item[]): Info => [
      xs.filter((x) => x.photo).length,
      xs.filter((x) => x.hours).length,
      xs.filter((x) => x.website).length,
      xs.length,
    ];
    const cats = new Map(places.CATEGORIES.map((c) => [c.label, c])),
      canTags = !!features?.includes('search-tags'),
      kCases = cases as KindCase[];
    const item = (p: PlaceSearchResult): Item => ({
      id: p.id,
      name: p.title,
      ll: p.lngLat,
      photo: !!p.photo,
      hours: !!p.hours,
      website: !!p.website,
      unnamed: !!p.unnamed,
    });
    const evalKind = async (c: KindCase) => {
      const cat = cats.get(c.label);
      if (!cat) throw new Error(`${c.id}: no category ${c.label} in apps/web/src/places.ts`);
      const qSearch = (via: 'photon' | 'engine') =>
        places.PlaceSearch.search(c.query, { center: c.at, origin: c.at, radiusKm: 1.5, via });
      const answer = await qSearch('photon').catch(() => ({ category: c.label, results: [] }));
      if (answer.category !== c.label) throw new Error(`${c.id}: "${c.query}" is ${answer.category}, not ${c.label}`);
      const found = answer.results
        .slice()
        .sort((a, b) => (a.distance ?? 0) - (b.distance ?? 0))
        .slice(0, 30);
      await places.PlaceSearch.enrich(found).catch(() => found);
      [view.at, view.km] = [c.at, 1.5];
      const vBounds = bounds();
      const rank = (list: PlaceSearchResult[], lim: number) =>
        list
          .map((p) => ({
            p,
            s:
              (p.score || 0) -
              (distM(c.at, p.lngLat) / 1000) * 0.6 -
              (vBounds.contains(p.lngLat) ? 0 : 3) +
              (cat.label.startsWith('Town halls') && /migra|einwohner|integration|population/i.test(p.title) ? 4 : 0),
          }))
          .sort((a, b) => b.s - a.s)
          .slice(0, lim)
          .map((x) => x.p);
      const ref = answer.results.map(item),
        refShown = rank(found, 15).slice(0, 10).map(item),
        refNear = found.slice(0, 5).map(item);
      let cand: Item[] | null = null,
        candShown: Item[] = [],
        candPool: Item[] = [];
      if (canTags) {
        const mine = await qSearch('engine').catch(() => null);
        if (mine) {
          const nearest = places.nearestPool(mine.results, c.at, 30);
          if (places.PlaceSearch.wantsDetails(nearest)) await places.PlaceSearch.enrich(nearest).catch(() => nearest);
          [cand, candPool, candShown] = [mine.results.map(item), nearest.map(item), rank(nearest, 10).map(item)];
        }
      }
      const rec = (xs: Item[], p: Item[]) =>
        xs.length ? xs.filter((x) => p.some((y) => same(x, y))).length / xs.length : null;
      const ps = cand
        ? found
            .map(item)
            .map((x) => [x, cand!.find((y) => same(x, y))] as const)
            .filter((p): p is readonly [Item, Item] => !!p[1])
        : null;
      const ifC = <T,>(fn: (cs: Item[]) => T) => (cand ? fn(cand) : null);
      return {
        ref: ref.length,
        refInfo: infoOf(refShown),
        cand: ifC((cs) => cs.length),
        candInfo: ifC(() => infoOf(candShown)),
        recall: ifC((cs) => rec(ref, cs.slice(0, 40))),
        recallShown: ifC((cs) => rec(refShown, cs.slice(0, 40))),
        pool: ifC((cs) => rec(ref, candPool)),
        near5: ifC((cs) => rec(refNear, cs.slice(0, 5))),
        near5named: ifC((cs) => rec(refNear, cs.filter((x) => !x.unnamed).slice(0, 5))),
        unnamed: ifC((cs) => cs.filter((x) => x.unnamed).length),
        unnamed5: ifC((cs) => cs.slice(0, 5).filter((x) => x.unnamed).length),
        both: ps ? ([infoOf(ps.map((p) => p[0])), infoOf(ps.map((p) => p[1]))] as [Info, Info]) : null,
        firstRef: ref.length ? distM(c.at, ref[0].ll) : null,
        firstCand: cand?.length ? distM(c.at, cand[0].ll) : null,
      };
    };
    type KindScore = Awaited<ReturnType<typeof evalKind>>;
    const scores: Record<string, KindScore> = {};
    await eachParallel(kCases, async (c) => {
      scores[c.id] = await evalKind(c);
    });
    await finish();
    console.log(`\n${kCases.length} pairs (kind × place)${missNote()}, engine ${KANTE}`);
    if (!canTags)
      console.log(
        `The engine cannot search by kind of place (GetMeta features lack "search-tags"${features ? '' : ': no meta recorded'}): the candidate is not available there.`,
      );
    const sumInfo = (xs: Info[]) =>
      xs.reduce<Info>((a, x) => [a[0] + x[0], a[1] + x[1], a[2] + x[2], a[3] + x[3]], [0, 0, 0, 0]);
    const fmtInfo = (x: Info, sep = ' ') => [0, 1, 2].map((j) => pct(x[3] ? x[j] / x[3] : null)).join(sep);
    const info = (xs: KindScore[], k: 'refInfo' | 'candInfo') =>
      fmtInfo(sumInfo(xs.map((x) => x[k]).filter((x): x is Info => !!x)));
    const row = (name: string, list: KindCase[]) => {
      const xs = list.map((c) => scores[c.id]),
        ref = `${sPct(xs, (x) => !x.ref)} ${m1(xs, (x) => x.ref).padStart(5)}  ${info(xs, 'refInfo')}`;
      const cand = canTags
        ? `${mPct(xs, (x) => x.recall)} ${mPct(xs, (x) => x.recallShown)} ${mPct(xs, (x) => x.pool)} ${mPct(xs, (x) => x.near5)} ` +
          `${sPct(xs, (x) => !x.cand)} ${m1(xs, (x) => x.cand).padStart(5)}  ${info(xs, 'candInfo')}`
        : '   not available here';
      return `${name.slice(0, 22).padEnd(22)}${String(list.length).padStart(4)} │ ${ref} │ ${cand}`;
    };
    printSections(
      116,
      [
        `\n${''.padEnd(26)} │ the app before (Photon)              │ the app on the engine's Search by tag`,
        `${'group'.padEnd(22)}   n │ empty  mean  photo hours   web │ rec40 rec10  pool near5 empty  mean  photo hours   web`,
      ],
      [
        [...groupBy(kCases, (c) => c.group)],
        [...groupBy(kCases, (c) => c.label)].sort((a, b) => a[0].localeCompare(b[0])).map(([l, cs]) => [`  ${l}`, cs]),
        [['all', kCases]],
      ],
      row,
    );
    if (canTags) {
      const bothRef = sumInfo(kCases.map((c) => scores[c.id].both?.[0]).filter((x): x is Info => !!x));
      const bothCand = sumInfo(kCases.map((c) => scores[c.id].both?.[1]).filter((x): x is Info => !!x));
      console.log(
        `\nOf the ${bothRef[3]} places both list (the app's 30 nearest that enrich() looked up), ` +
          `photo / hours / website: before ${fmtInfo(bothRef, ' / ')}, now ${fmtInfo(bothCand, ' / ')}`,
      );
      const UTILITY = /^(Cash machines|Toilets|Drinking water|Parking|Charging stations|Bike rental|Petrol stations)$/;
      console.log(`\n${''.padEnd(26)}  unnamed unnamed/5 near5 near5named  pool  first before  first now`);
      for (const [name, list] of [
        ['utility kinds', kCases.filter((c) => UTILITY.test(c.label))],
        ['other kinds', kCases.filter((c) => !UTILITY.test(c.label))],
        ['all', kCases],
      ] as [string, KindCase[]][]) {
        const xs = list.map((c) => scores[c.id]),
          both = xs.filter((x) => x.firstRef != null && x.firstCand != null);
        const q = (f: (x: KindScore) => number, w: number) =>
          String(Math.round(quantile(both.map(f), 0.5) || 0)).padStart(w);
        console.log(
          `${name.padEnd(22)}${String(list.length).padStart(4)}  ${m1(xs, (x) => x.unnamed).padStart(7)} ${m1(xs, (x) => x.unnamed5).padStart(9)} ` +
            `${mPct(xs, (x) => x.near5)} ${mPct(xs, (x) => x.near5named).padStart(10)} ${mPct(xs, (x) => x.pool)} ${q((x) => x.firstRef!, 12)} ${q((x) => x.firstCand!, 10)}`,
        );
      }
    }
    process.exit(
      suiteGate(
        'kinds',
        kCases.map((c) => c.id),
        scores,
        canTags ? 'recall' : null,
        (s) => (s as KindScore).recall,
      ),
    );
  }
  type PinScore = {
    ref: string | null;
    cand: string | null;
    exact: boolean;
    same: boolean;
    refPoi: boolean | null;
    candPoi: boolean | null;
  };
  const core = (label: string) => fold(label.replace(/^Near /, '')),
    streetOf = (label: string) => core(label).replace(/\s+\d+\s*\p{L}?$/u, '');
  const engineLabel = (p: Place | null, at: LngLat) =>
    !p?.name
      ? null
      : (p.distM ?? (p.kind === PlaceKind.COORD ? 0 : distM(at, ll(p.pos)))) > 80
        ? `Near ${p.name}`
        : p.name;
  const scores: Record<string, PinScore> = {},
    pCases = cases as PinCase[];
  await eachParallel(pCases, async (c) => {
    const r = (await places.PlaceSearch.reverse(c.at, { via: 'photon' }).catch(() => null))?.title ?? null;
    const cand = features?.includes('reverse-poi')
      ? ((await places.PlaceSearch.reverse(c.at, { via: 'engine' }).catch(() => null))?.title ?? null)
      : engineLabel(await engineReverse(c.at), c.at);
    const names = (l: string | null) => (c.poi && l ? core(l) === fold(c.poi.name) : null);
    scores[c.id] = {
      ref: r,
      cand,
      exact: !!r && r === cand,
      same: !!r && !!cand && (core(r) === core(cand) || streetOf(r) === streetOf(cand)),
      refPoi: names(r),
      candPoi: names(cand),
    };
  });
  await finish();
  console.log(
    `\n${pCases.length} pins${missNote()}, engine ${KANTE}\nThe engine ${features?.includes('reverse-poi') ? 'has' : 'lacks'} "reverse-poi"` +
      ` (a named place under the pin first, dist_m)${features ? '' : ' (no meta recorded)'}.`,
  );
  const row = (name: string, list: PinCase[], xs = list.map((c) => scores[c.id])) =>
    `${name.padEnd(10)}${String(list.length).padStart(5)} │ ${sPct(xs, (x) => x.exact)} ${sPct(xs, (x) => x.same)} │ ` +
    `${sPct(xs, (x) => !x.ref)} ${sPct(xs, (x) => !x.cand)} │ ` +
    (list.every((c) => c.poi) ? `${sPct(xs, (x) => !!x.refPoi)} ${sPct(xs, (x) => !!x.candPoi)}` : '    –     –');
  printSections(
    64,
    [
      `\n${''.padEnd(15)} │ agreement   │ says nothing │ names the place`,
      `${'group'.padEnd(10)}${'n'.padStart(5)} │ exact  same │   app engine │   app engine`,
    ],
    [[...groupBy(pCases, (c) => c.group)], [['all', pCases]]],
    row,
  );
  if (SHOW) {
    const odd = pCases.filter((c) => !scores[c.id].same).slice(0, SHOW);
    console.log(`\n${odd.length} pins the two label differently:`);
    for (const c of odd)
      console.log(
        `  ${c.id.padEnd(14)} ${c.at.join(', ')}  app ${JSON.stringify(scores[c.id].ref)}  engine ${JSON.stringify(scores[c.id].cand)}` +
          `${c.poi ? `  (on ${JSON.stringify(c.poi.name)})` : ''}`,
      );
  }
  process.exit(
    suiteGate(
      'reverse',
      pCases.map((c) => c.id),
      scores,
      'same',
      (s) => ((s as PinScore).same ? 1 : 0),
    ),
  );
}
const SYSTEMS: Record<SystemName, (c: EvalCase) => Promise<Row[]>> = {
  async site(c) {
    [view.at, view.km, state.searchState.field, fields.inputs.to.value] = [c.at, c.viewKm, 'to', c.q];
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
    const body = await engineSearch(
      create(SearchRequestSchema, { q: c.q, near: coord([c.at[0], c.at[1]]), limit: 10 }),
      5,
    );
    return (body?.results || []).map((p) => ({
      title: p.name,
      subtitle: p.detail || p.modes.map(modeWord).join(', '),
      kind: (PlaceKind[p.kind] || '').toLowerCase(),
      ll: ll(p.pos),
    }));
  },
};
const isRight = (c: EvalCase, r: Row) => c.ll.some((p) => distM(p, r.ll) <= c.m);
const rankOf = (c: EvalCase, rs: Row[]) => rs.slice(0, 10).findIndex((r) => isRight(c, r)) + 1 || null;
const cases = loadCases<EvalCase>(SUITE === 'li' ? 'cases-li.json' : 'cases.json');
const res: Record<SystemName, Record<string, { rank: number | null; rows: Row[] }>> = { site: {}, kante: {} };
for (const [i, c] of cases.entries()) {
  await Promise.all(
    (['site', 'kante'] as SystemName[]).map(async (s) => {
      const rows = await SYSTEMS[s](c);
      res[s][c.id] = { rank: rankOf(c, rows), rows };
    }),
  );
  if (RECORD && (i + 1) % 25 === 0) {
    saveAnswers();
    const min = (Date.now() - t0) / 60000;
    console.log(
      `  ${i + 1}/${cases.length} cases, ${asked} requests, ${min.toFixed(1)} min (about ${((min / (i + 1)) * (cases.length - i - 1)).toFixed(0)} min to go)`,
    );
  }
}
await finish();
const isTop3 = (x: number | null) => x != null && x <= 3,
  byGroup = [...groupBy(cases, (c) => c.group)];
const score = (s: SystemName, list: EvalCase[]) => {
  const r = list.map((c) => res[s][c.id].rank),
    n = list.length || 1,
    sh = (f: (x: number | null) => boolean) => r.filter(f).length / n;
  return {
    n: list.length,
    top1: sh((x) => x === 1),
    top3: sh(isTop3),
    top10: sh((x) => x != null),
    mrr: sum(r.map((x) => (x ? 1 / x : 0))) / n,
    empty: list.filter((c) => !res[s][c.id].rows.length).length / n,
  };
};
type Baseline = { photon?: boolean; kante?: string; systems: Record<SystemName, Record<string, number | null>> };
const saved = fs.existsSync(BASELINE) ? readJson<Baseline>(fileURLToPath(BASELINE)) : null,
  base = saved && !!saved.photon === PHOTON ? saved : null;
const baseTop3 = (s: SystemName, list: EvalCase[]) =>
  list.filter((c) => isTop3(base!.systems[s][c.id])).length / list.length;
const delta = (s: SystemName, list: EvalCase[]) => {
  if (!base?.systems[s] || list.some((c) => !(c.id in base.systems[s]))) return '';
  const d = (score(s, list).top3 - baseTop3(s, list)) * 100;
  return Math.abs(d) < 0.05 ? '     ' : `${d > 0 ? '+' : ''}${d.toFixed(1)}`.padStart(5);
};
const line = (name: string, list: EvalCase[], a = score('site', list), k = score('kante', list)) =>
  `${name.padEnd(14)}${String(a.n).padStart(5)} │ ${pct(a.top1)} ${pct(a.top3)} ${delta('site', list).padStart(5)} ${pct(a.top10)} ${a.mrr.toFixed(3)} ${pct(a.empty)}` +
  ` │ ${pct(k.top1)} ${pct(k.top3)} ${pct(k.top10)} ${k.mrr.toFixed(3)}`;
printSections(
  97,
  [
    `\n${cases.length} cases${missNote()}${IS_LIVE ? '' : `, engine ${KANTE}`}`,
    '',
    `${''.padEnd(14)}      │ the page's search (%)                    │ Kante Search alone (%)`,
    `${'group'.padEnd(14)}${'n'.padStart(5)} │  top1  top3     Δ top10   MRR  empty │  top1  top3 top10   MRR`,
  ],
  [
    byGroup,
    [...groupBy(cases, (c) => c.style)].sort((a, b) => a[0].localeCompare(b[0])).map(([st, cs]) => [`  ${st}`, cs]),
    [['all', cases]],
  ],
  line,
);
const macro = (s: SystemName) => sum(byGroup.map(([, cs]) => score(s, cs).top3)) / byGroup.length;
console.log(
  [
    '\ntop3: the first right answer is in the 3 rows the list shows before "Show more". Δ: top3 since baseline.json.',
    `The page's search ${PHOTON ? 'with' : 'without'} Photon${PHOTON ? '' : ' (--photon to include it): its place names and kinds of place come mostly from Photon'}.`,
    `Mean of the groups' top3: page ${pct(macro('site'))}, Kante ${pct(macro('kante'))}`,
  ].join('\n'),
);
const judged: Record<string, { g: number; why?: string }> = {};
for (const ln of fs.existsSync(JUDGED) ? fs.readFileSync(JUDGED, 'utf8').split('\n') : []) {
  try {
    const j = JSON.parse(ln);
    if (typeof j.k === 'string' && [0, 1, 2, 3].includes(j.g)) judged[j.k] = { g: j.g, why: j.why };
  } catch {}
}
const fmtOff = (d: number) => (d < 1000 ? `${Math.round(d)} m` : `${(d / 1000).toFixed(1)} km`);
const listOf = (c: EvalCase, s: SystemName) => ({
  q: c.q,
  want: c.want,
  map: c.local ? 'near what they want' : 'in another town',
  results: res[s][c.id].rows
    .slice(0, 3)
    .map((r) => `${r.title} — ${r.subtitle} [${r.kind}] · ${fmtOff(distM(c.at, r.ll))} from the map's middle`),
});
const keyOf = (l: ReturnType<typeof listOf>) => sha1(JSON.stringify(l)).slice(0, 16);
if (Object.keys(judged).length) {
  console.log(
    "\nThe judges' grade of the top three rows (0 nothing useful … 3 what was wanted, first), mean of those judged:",
  );
  for (const [g, list] of [...byGroup, ['all', cases] as [string, EvalCase[]]]) {
    const grades = (s: SystemName) =>
      list.map((c) => judged[keyOf(listOf(c, s))]?.g).filter((x): x is number => x != null);
    const [a, k] = [grades('site'), grades('kante')],
      fmt = (x: number[]) => (x.length ? (sum(x) / x.length).toFixed(2) : '  – ');
    console.log(
      `  ${g.padEnd(12)} page ${fmt(a)} (${a.length}/${list.length})   Kante ${fmt(k)} (${k.length}/${list.length})`,
    );
  }
}
const judgeOut = o('--judge-out');
if (judgeOut) {
  const todo = new Map<string, ReturnType<typeof listOf>>();
  for (const c of cases)
    for (const s of ['site', 'kante'] as SystemName[]) {
      const l = listOf(c, s),
        k = keyOf(l);
      if (!judged[k]) todo.set(k, l);
    }
  fs.writeFileSync(
    judgeOut,
    [...todo].map(([k, l]) => JSON.stringify({ k, ...l })).join('\n') + (todo.size ? '\n' : ''),
  );
  console.log(`\n${todo.size} lists to judge → ${judgeOut}`);
}
if (base) {
  const moved = (s: SystemName, better: boolean) =>
    cases.filter(
      (c) =>
        c.id in (base.systems[s] || {}) &&
        (better
          ? !isTop3(base.systems[s][c.id]) && isTop3(res[s][c.id].rank)
          : isTop3(base.systems[s][c.id]) && !isTop3(res[s][c.id].rank)),
    );
  const up = moved('site', true),
    down = moved('site', false);
  if (up.length || down.length) {
    console.log(`\nSince the baseline: ${up.length} cases into the top 3, ${down.length} out of it.`);
    for (const c of down.slice(0, 15))
      console.log(
        `  worse  ${c.id.padEnd(18)} ${JSON.stringify(c.q)}  ${base.systems.site[c.id]} → ${res.site[c.id].rank ?? '–'}`,
      );
  }
}
if (SHOW) {
  const wrong = cases
    .filter((c) => (!STYLE || c.style === STYLE) && !isTop3(res[SHOW_SYSTEM][c.id].rank))
    .slice(0, SHOW);
  console.log(`\n${wrong.length} cases ${SHOW_SYSTEM === 'site' ? 'the page' : 'Kante'} gets wrong:`);
  for (const c of wrong) {
    const { rank, rows: rs } = res[SHOW_SYSTEM][c.id];
    console.log(
      `\n  ${c.id}  ${JSON.stringify(c.q)}  (right within ${c.m} m of ${c.src}; map at ${c.at.join(', ')})  rank ${rank ?? '–'}`,
    );
    for (const r of rs.slice(0, 5))
      console.log(
        `      ${isRight(c, r) ? '✓' : ' '} ${r.title}  ·  ${r.subtitle}  [${r.kind}]  ${fmtOff(Math.min(...c.ll.map((p) => distM(p, r.ll))))} off`,
      );
    if (!rs.length) console.log('      (no results)');
  }
}
if (has('--update-baseline')) {
  if (SHARD || missing || !IS_LIVE)
    die('\n--update-baseline needs the cases all recorded, with the live engine (no --shard, --kante)', 2);
  const keep = GROUP && saved && !!saved.photon === PHOTON ? saved.systems : { site: {}, kante: {} };
  const systems = Object.fromEntries(
    (['site', 'kante'] as SystemName[]).map((s) => [
      s,
      { ...keep[s], ...Object.fromEntries(cases.map((c) => [c.id, res[s][c.id].rank])) },
    ]),
  ) as Baseline['systems'];
  writeBase({
    note: `Ranks of the first right answer per case (null: not in the first 10), written by eval.mts --update-baseline${PHOTON ? ' --photon' : ''}.`,
    photon: PHOTON,
    kante: KANTE,
    systems,
  });
}
if (CHECK) {
  if (missing) die(lackingMsg());
  if (!base) die(`\nNo baseline for these options (${baseName}): --update-baseline first`);
  checkIds(
    cases.map((c) => c.id),
    base.systems.site,
    'rank',
  );
  const was = baseTop3('site', cases);
  if (score('site', cases).top3 < was - 1e-9)
    die(`\nThe page's top3 fell from ${pct(was)} % to ${pct(score('site', cases).top3)} %`);
}
process.exit(0);
