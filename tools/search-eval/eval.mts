// Search evaluation: page search, Kante Search, category search (--suite kinds), and reverse geocoding (--suite reverse).
//   node --experimental-test-module-mocks tools/search-eval/eval.mts [--suite main|li|kinds|reverse] [--kante <url>]
//     [--recorded-map] [--fresh] [--record] [--shard k/n] [--photon] [--pace ms] [--parallel n] [--group g,...] [--style s] [--show n]
//     [--system site|kante] [--judge-out file] [--update-baseline] [--check]
import fs from 'node:fs';
import { mock } from 'node:test';
import { fileURLToPath } from 'node:url';
import { create, fromJson, toJson, type DescMessage, type JsonValue } from '@bufbuild/protobuf';
import { Code, ConnectError } from '@connectrpc/connect';
import {
  BBoxSchema,
  PlaceSchema,
  ReverseRequestSchema,
  SearchRequestSchema,
  SearchResponseSchema,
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
  ENGINE_URL,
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
type PhotonAnswer = { features?: { geometry: { coordinates: LngLat }; properties?: Record<string, string> }[] };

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
  LIVE = ENGINE_URL,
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
  PHOTON = PAGE_SUITE && has('--photon');
if (PHOTON && has('--update-baseline')) throw Error('The historical Photon baselines are read-only.');
if (PHOTON)
  console.warn(
    'Comparing today’s page ranking against the historical Photon baseline. Photon never participates in current search.',
  );
if (!PAGE_SUITE) console.warn('The Photon reference is historical and replayed from disk only.');
if (!RECORD && !FRESH)
  console.warn('Offline replay uses archived Kante candidates. It does not measure the current index.');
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
/** An engine's answer is kept by what was asked, not by where the engine was then. */
const keptAs = (key: string) => key.replace(/^https?:\/\/[^/]+(?=\/api\/(meta|search|reverse)\b)/, '');
const readAnswers = (p: string) =>
  Object.fromEntries(
    Object.entries(fs.existsSync(p) ? readJson<Record<string, Answer>>(p) : {}).map(([k, a]) => [keptAs(k), a]),
  );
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
// Historical page recordings included a synthetic map centre even for name-only
// searches. This option replays those candidates locally to compare the ranker.
// It must never change a live request, create a recording or overwrite a baseline.
const legacyMap = has('--recorded-map');
if (legacyMap) {
  if (!PAGE_SUITE || RECORD || FRESH || !IS_LIVE || has('--update-baseline'))
    throw new Error('--recorded-map only works with offline main and li recordings');
  console.warn(
    'Offline ranking comparison using recorded map-biased candidates. Current name searches omit the map centre.',
  );
}
const saveAnswers = () => [store, engineStore].forEach((s) => s.save());
let missing = 0,
  asked = 0;
const lacking: string[] = [],
  failures = new Map<string, number>(),
  used = new Set<string>();
const lack = (key: string) => {
  missing++;
  if (lacking.length < 10) lacking.push(key);
};
const kanteHost = new URL(KANTE).host,
  nextAt = new Map<string, Promise<void>>(),
  netFetch = globalThis.fetch,
  UA = 'santiago-de-claude-search-eval/1.0';
const GAP: Record<string, number> = { [kanteHost]: Number(o('--pace') || 0) };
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
// Historical comparisons read fixtures only. Neither a new query nor a fixture miss
// may send a search or map position to the former reference services.
async function replayFetch(input: string | URL, init?: RequestInit) {
  const key = init?.body ? String(input) + ' ' + init.body : String(input);
  const recorded = store.data[key];
  if (!recorded) lack(key);
  return respond(recorded ?? { s: 599, b: null });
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
  return `/api/search?${p}`;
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
const engineSearch = (q: SearchRequest, digits: number) => {
  const key = searchKey(q, digits);
  if (legacyMap && !engineStore.data[key] && !q.within && (!q.near || q.tags.length)) {
    const [x, y] = view.at;
    // The old page looked up some current categories by their original text.
    // For these replay its exact name candidates, without radius or tag filters.
    const limit = q.tags.length ? 30 : q.limit;
    const near = limit === 30 ? coord([+x.toFixed(3), +y.toFixed(3)]) : coord([x, y]);
    const recorded = (text: string) =>
      engineStore.data[searchKey(create(SearchRequestSchema, { q: text, near, limit }), digits)];
    const typed = view.typed;
    // Earlier stop parsing removed only the first word of a multiword prefix.
    const firstRemoved = typed.slice(typed.indexOf(' ') + 1);
    const old =
      (q.tags.length ? recorded(typed) : recorded(q.q)) ??
      (q.q && typed.startsWith(q.q + ' ') ? recorded(typed) : undefined) ??
      (q.q && firstRemoved.endsWith(' ' + q.q) ? recorded(firstRemoved) : undefined);
    if (old) return Promise.resolve(old.s === 200 ? searchOf(old.b) : null);
  }
  return engineAnswer(key, SearchResponseSchema, searchOf, () => engine.search(q)) as Promise<SearchResponse | null>;
};
const engineReverse = (pos: LngLat) =>
  engineAnswer(
    `/api/reverse?lat=${pos[1].toFixed(6)}&lon=${pos[0].toFixed(6)}`,
    PlaceSchema,
    (b) => fromJson(PlaceSchema, (b as { pb: JsonValue }).pb),
    () => engine.reverse(create(ReverseRequestSchema, { pos: coord(pos) })),
  ) as Promise<Place | null>;
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const mockMod = (spec: string, exports: Record<string, unknown>) =>
  mock.module(spec, (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const nothing = () => {},
  view = { at: [7.4474, 46.948] as LngLat, km: 1.5, typed: '' },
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
// Platform signs are normalized by Rust as the index is built.
const { withRules } = await import('../../apps/web/tests/test-util.mts');
withRules();
const rules = await (await import('../../apps/web/src/rules.ts')).loadRules();
const skipKeys = new Set(rules<string[]>('search-intent', { flow: { skipKeys: true } }));
const { MAP_LAYERS } = await import(new URL('map-layers.ts', SRC).href),
  PLATFORMS = loadPlatformMap(platformKey, new URL('data/stops/platforms.js', ROOT));
for (const [file, exp] of Object.entries<Record<string, unknown>>({
  'search-map.ts': { publicMap: () => true }, // The case supplies a chosen public map, without a location fix.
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
// Inject the recorded session at the same boundary as the app, without creating an HTTP server.
const api = (await import(new URL('engine.ts', SRC).href)).KANTE;
Object.assign(api, {
  available: () => true,
  search: async (input: SearchRequest) => {
    const result = await engineSearch(create(SearchRequestSchema, input), 4);
    if (!result) throw new Error('Missing recorded search');
    return result;
  },
});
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
const page: { search(text: string): Promise<void>; clearSearchAnswers(): void } = await import(
  new URL('search-places.ts', APP).href
);
places = await import(new URL('places.ts', SRC).href);
type OsmTags = Record<string, string | undefined>;
type WikidataClaims = {
  entities?: Record<
    string,
    { claims?: Record<'P18' | 'P154', { mainsnak?: { datavalue?: { value?: string } } }[] | undefined> }
  >;
};
const OSM_TYPES = { N: 'node', W: 'way', R: 'relation' } as const;

// Replay only the fields the historical reference used for ranking and coverage.
// These URLs are keys in the archive and never leave this process.
const oldPictures = new Map<string, boolean>();
async function recordedDetails(rows: PlaceSearchResult[]) {
  const byId = new Map<string, OsmTags>();
  for (const [initial, kind] of Object.entries(OSM_TYPES)) {
    const ids = rows.filter((r) => r.id.startsWith('osm:' + initial)).map((r) => r.id.slice(5));
    if (!ids.length) continue;
    const res = await replayFetch(`https://api.openstreetmap.org/api/0.6/${kind}s.json?${kind}s=${ids.join(',')}`);
    if (!res.ok) continue;
    const data = (await res.json()) as { elements?: { id: number; tags?: OsmTags }[] };
    for (const item of data.elements ?? []) byId.set('osm:' + initial + item.id, item.tags ?? {});
  }
  const missing = new Map<string, PlaceSearchResult[]>();
  for (const row of rows) {
    const t = byId.get(row.id) ?? {};
    row.hours = t.opening_hours;
    row.website = places.firstValue(t.website || t['contact:website']);
    const image = t.image && /^https?:\/\/.+\.(jpe?g|png|webp)$/i.test(t.image);
    if (image || /^File:/i.test(t.wikimedia_commons ?? '')) row.photo = 'recorded';
    if (!row.photo && t.wikidata) {
      if (!missing.has(t.wikidata)) missing.set(t.wikidata, []);
      missing.get(t.wikidata)!.push(row);
    }
    row.score =
      (t.wikidata ? 3 : 0) +
      (row.photo ? 2 : 0) +
      (row.website ? 1.5 : 0) +
      (row.hours ? 1 : 0) +
      (+String(t.stars) || 0) * 0.4 +
      Math.min(Object.keys(t).length, 25) / 10;
  }
  const ids = [...missing.keys()].filter((q) => /^Q\d+$/.test(q) && !oldPictures.has(q)).slice(0, 40);
  if (ids.length) {
    const res = await replayFetch(
      `https://www.wikidata.org/w/api.php?action=wbgetentities&props=claims&format=json&origin=*&ids=${ids.join('|')}`,
    );
    if (res.ok) {
      const data = (await res.json()) as WikidataClaims;
      for (const q of ids) oldPictures.set(q, !!data.entities?.[q]?.claims?.P18?.[0]?.mainsnak?.datavalue?.value);
    }
  }
  for (const [q, list] of missing)
    if (oldPictures.get(q))
      for (const row of list) {
        row.photo = 'recorded';
        row.score = (row.score ?? 0) + 2;
      }
}

// Decode the retired category reference only in the evaluation harness.
async function recordedCategory(
  center: LngLat,
  cat: PlacesModule['CATEGORIES'][number],
  km = 1.5,
): Promise<{ category: string; results: PlaceSearchResult[] }> {
  const params = new URLSearchParams({
    lat: center[1].toFixed(3),
    lon: center[0].toFixed(3),
    radius: String(Math.min(km, 25)),
    limit: '40',
    lang: 'en',
  });
  cat.tags.forEach((tag) => params.append('osm_tag', tag));
  const reply = await replayFetch('https://photon.komoot.io/reverse?' + params);
  const rows: PlaceSearchResult[] = [];
  for (const { properties: p, geometry } of ((await reply.json()) as PhotonAnswer)?.features ?? []) {
    if (
      !p?.name ||
      !['CH', 'LI'].includes(p.countrycode) ||
      skipKeys.has(p.osm_key) ||
      (p.osm_key === 'railway' && !['station', 'halt'].includes(p.osm_value))
    )
      continue;
    rows.push({
      title: p.name,
      id: 'osm:' + p.osm_type + p.osm_id,
      category: p.osm_value,
      kind: 'other',
      building: p.osm_key === 'building',
      source: 'osm',
      origin: 'place',
      address: '',
      subtitle: '',
      lngLat: geometry.coordinates,
      distance: distM(center, geometry.coordinates),
    });
  }
  const indices = rules<{ hits: number[] }>('ranking', {
    list: 'dedupe',
    hits: rows.map((r) => ({ title: r.title, ll: r.lngLat, building: r.building })),
  }).hits;
  const results = indices
    .map((i) => rows[i])
    .filter((r) => !cat.names || r.category === 'townhall' || cat.names.test(r.title));
  if (results.length < 6 && km === 1.5) return recordedCategory(center, cat, 6);
  return { category: cat.label, results: results.sort((a, b) => a.distance! - b.distance!) };
}

const state: { searchState: { field: string; results: (Omit<Row, 'll'> & { lngLat: LngLat })[] } } = await import(
  new URL('state.ts', APP).href
);
const fields: { inputs: Record<string, { value?: string }> } = await import(new URL('search.ts', APP).href);
process.on('SIGINT', () => {
  saveAnswers();
  process.exit(130);
});
async function finish() {
  engine.close();
  if (RECORD && !GROUP && !SHARD) {
    const prune = (st: typeof store, keep: (k: string) => boolean) => {
      for (const k of Object.keys(st.data))
        if (!keep(k)) {
          delete st.data[k];
          st.dirty = true;
        }
    };
    if (IS_LIVE) prune(store, (k) => !k.startsWith('/api/') || k === '/api/meta' || used.has(k));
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
  const now = avg(ids.map((id) => of(scores[id])));
  if ((CHECK || has('--update-baseline')) && metric && now == null)
    die(`\nNo measurable ${metric} for the selected cases. Check the fixtures and the request permissions.`);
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
  const was = avg(ids.map((id) => of(saved.scores[id])));
  if (now != null && was != null && now < was - 1e-9)
    die(`\n${metric} fell from ${pct(was)} % (${saved.kante}) to ${pct(now)} %`);
  return 0;
}
if (!PAGE_SUITE) {
  const cases = loadCases<KindCase | PinCase>(`cases-${SUITE}.json`, (c) => !!gFilter?.includes((c as KindCase).label));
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
      const answer = await recordedCategory(c.at, cat);
      const found = answer.results
        .slice()
        .sort((a, b) => (a.distance ?? 0) - (b.distance ?? 0))
        .slice(0, 30);
      await recordedDetails(found);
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
      const mine = await places.PlaceSearch.search(c.query, {
        center: c.at,
        origin: c.at,
        radiusKm: 1.5,
        publicMap: true,
      }).catch(() => null);
      if (mine) {
        const nearest = places.nearestPool(mine.results, c.at, 30);
        [cand, candPool, candShown] = [mine.results.map(item), nearest.map(item), rank(nearest, 10).map(item)];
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
    const sumInfo = (xs: Info[]) =>
      xs.reduce<Info>((a, x) => [a[0] + x[0], a[1] + x[1], a[2] + x[2], a[3] + x[3]], [0, 0, 0, 0]);
    const fmtInfo = (x: Info, sep = ' ') => [0, 1, 2].map((j) => pct(x[3] ? x[j] / x[3] : null)).join(sep);
    const info = (xs: KindScore[], k: 'refInfo' | 'candInfo') =>
      fmtInfo(sumInfo(xs.map((x) => x[k]).filter((x): x is Info => !!x)));
    const row = (name: string, list: KindCase[]) => {
      const xs = list.map((c) => scores[c.id]),
        ref = `${sPct(xs, (x) => !x.ref)} ${m1(xs, (x) => x.ref).padStart(5)}  ${info(xs, 'refInfo')}`;
      const cand =
        `${mPct(xs, (x) => x.recall)} ${mPct(xs, (x) => x.recallShown)} ${mPct(xs, (x) => x.pool)} ${mPct(xs, (x) => x.near5)} ` +
        `${sPct(xs, (x) => !x.cand)} ${m1(xs, (x) => x.cand).padStart(5)}  ${info(xs, 'candInfo')}`;
      return `${name.slice(0, 22).padEnd(22)}${String(list.length).padStart(4)} │ ${ref} │ ${cand}`;
    };
    printSections(
      116,
      [
        `\n${''.padEnd(26)} │ archived Photon reference            │ Kante Search by tag`,
        `${'group'.padEnd(22)}   n │ empty  mean  photo hours   web │ rec40 rec10  pool near5 empty  mean  photo hours   web`,
      ],
      [
        [...groupBy(kCases, (c) => c.group)],
        [...groupBy(kCases, (c) => c.label)].sort((a, b) => a[0].localeCompare(b[0])).map(([l, cs]) => [`  ${l}`, cs]),
        [['all', kCases]],
      ],
      row,
    );
    const bothRef = sumInfo(kCases.map((c) => scores[c.id].both?.[0]).filter((x): x is Info => !!x));
    const bothCand = sumInfo(kCases.map((c) => scores[c.id].both?.[1]).filter((x): x is Info => !!x));
    console.log(
      `\nOf the ${bothRef[3]} places both list (the nearest 30 in the reference archive), ` +
        `photo / hours / website: archive ${fmtInfo(bothRef, ' / ')}, Kante ${fmtInfo(bothCand, ' / ')}`,
    );
    const UTILITY = /^(Cash machines|Toilets|Drinking water|Parking|Charging stations|Bike rental|Petrol stations)$/;
    console.log(`\n${''.padEnd(26)}  unnamed unnamed/5 near5 near5named  pool  first archive first Kante`);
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
    process.exit(
      suiteGate(
        'kinds',
        kCases.map((c) => c.id),
        scores,
        'recall',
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
  // The comparison uses recorded cases. A dropped pin in the app never contacts Photon.
  async function reference(at: LngLat) {
    const params = new URLSearchParams({ lat: at[1].toFixed(5), lon: at[0].toFixed(5), lang: 'en' });
    const reply = await replayFetch('https://photon.komoot.io/reverse?' + params);
    const f = ((await reply.json()) as PhotonAnswer)?.features?.[0],
      p = f?.properties;
    if (!p) return null;
    const far = distM(at, f.geometry.coordinates);
    const label =
      (far < 30 && !skipKeys.has(p.osm_key) && p.name) ||
      [p.street, p.housenumber].filter(Boolean).join(' ') ||
      p.name ||
      p.city ||
      p.town ||
      p.village ||
      p.locality ||
      p.district;
    return label ? (far > 80 ? 'Near ' + label : label) : null;
  }
  const scores: Record<string, PinScore> = {},
    pCases = cases as PinCase[];
  await eachParallel(pCases, async (c) => {
    const r = await reference(c.at).catch(() => null);
    const cand = places.pinLabel(await engineReverse(c.at).catch(() => null))?.title ?? null;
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
  console.log(`\n${pCases.length} pins${missNote()}, engine ${KANTE}`);
  const row = (name: string, list: PinCase[], xs = list.map((c) => scores[c.id])) =>
    `${name.padEnd(10)}${String(list.length).padStart(5)} │ ${sPct(xs, (x) => x.exact)} ${sPct(xs, (x) => x.same)} │ ` +
    `${sPct(xs, (x) => !x.ref)} ${sPct(xs, (x) => !x.cand)} │ ` +
    (list.every((c) => c.poi) ? `${sPct(xs, (x) => !!x.refPoi)} ${sPct(xs, (x) => !!x.candPoi)}` : '    –     –');
  printSections(
    64,
    [
      `\n${''.padEnd(15)} │ agreement   │ says nothing │ names the place`,
      `${'group'.padEnd(10)}${'n'.padStart(5)} │ exact  same │   ref engine │   ref engine`,
    ],
    [[...groupBy(pCases, (c) => c.group)], [['all', pCases]]],
    row,
  );
  if (SHOW) {
    const odd = pCases.filter((c) => !scores[c.id].same).slice(0, SHOW);
    console.log(`\n${odd.length} pins the two label differently:`);
    for (const c of odd)
      console.log(
        `  ${c.id.padEnd(14)} ${c.at.join(', ')}  archived ${JSON.stringify(scores[c.id].ref)}  engine ${JSON.stringify(scores[c.id].cand)}` +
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
    if (legacyMap) {
      // Production caches name-only answers by text. A recorded candidate set
      // only belongs to its original view, even for identical store names.
      page.clearSearchAnswers();
      places.clearPlaceAnswers();
    }
    view.typed = c.q;
    await page.search(c.q);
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
    'The app uses only local search. This comparison applies the current page ranker to the selected candidates.',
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
    note: `Ranks of the first right answer per case (null: not in the first 10), written by eval.mts --update-baseline.`,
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
