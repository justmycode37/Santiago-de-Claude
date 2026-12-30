import { loadRules, rulesNow } from '../rules.ts';
import { combined, ranked } from '../search-rank.ts';
import { beginSearch, engineQuery, flow, fold, intent, remoteOf, response, withinSearch } from '../search-intent.ts';
import { map } from './map.ts';
import { gpsOn, userLngLat } from './location.ts';
import {
  KIND,
  inField,
  inputs,
  isPlaceResult,
  list,
  type PlaceMatches,
  type SearchField,
  type SearchIcon,
  type SearchResult,
} from './search.ts';
import { filled, render } from './search-pins.ts';
import { GROUP_BY_KEY, PLACES, PLACES_NEAR_KM, ensurePlacesNear, loadPlaces as loadMapPlaces } from './map-places.ts';
import { fmtDist } from '../util.ts';
import { distKm, distM } from '../geo.ts';
import { searchState } from './state.ts';
import { publicMap } from './search-map.ts';
import { publicPoint } from '../public-points.ts';
import {
  PlaceSearch,
  describePlaces,
  onStreet,
  onceEach,
  withPlace,
  type PlaceBbox,
  type PlaceSearchAnswer,
} from '../places.ts';
import { openState } from '../opening-hours.ts';
import { KANTE } from '../engine.ts';
import { Mode, PlaceKind, ll, placeInfo, type PlaceInfo } from '../kante-api.ts';
import { PLATFORMS, platformKey } from './platforms.ts';
import { MAP_LAYERS } from '../map-layers.ts';

export { fold };
interface PlaceSearchIndex {
  normalized: boolean;
  names: string[];
  toilets: MapPlaceRow[];
  rows: number;
}
let placeIndex: PlaceSearchIndex | null = null;

function mapQuery(text: string) {
  const kinds = PLACES?.cats.map(([key, , rank, label]) => [label, GROUP_BY_KEY[key].label, rank]) ?? [];
  return (
    intent<{ plain: string[]; cats: number[]; whole: boolean }>({ map: { text, kinds } }) ?? {
      plain: text.toLowerCase().split(/\s+/).filter(Boolean),
      cats: [],
      whole: false,
    }
  );
}

function placeSearchIndex() {
  if (!PLACES) return null;
  const normalized = !!rulesNow();
  if (!placeIndex || placeIndex.normalized !== normalized) placeIndex = { normalized, names: [], toilets: [], rows: 0 };
  const items = PLACES.items;
  const names = items.slice(placeIndex.rows).map((r) => r[3] || '');
  const folded = names.length && intent<string[]>({ foldMany: names });
  for (let i = placeIndex.rows; i < items.length; i++) {
    const r = items[i];
    placeIndex.names.push(folded ? folded[i - placeIndex.rows] : names[i - placeIndex.rows].toLowerCase());
    if (PLACES.cats[r[2]][0] === 'toilets') placeIndex.toilets.push(r);
  }
  placeIndex.rows = items.length;
  return placeIndex;
}
function placeResult(row: MapPlaceRow, km: number): SearchResult {
  const [g, glyph, , label] = PLACES!.cats[row[2]],
    group = GROUP_BY_KEY[g],
    x = row[4] || {},
    open = openState(x.h),
    addr0 = x.a?.split(',')[0];
  return {
    category: label,
    address: x.a || '',
    info: { openingHours: x.h, phone: x.p, website: x.u },
    openNow: open ? open.open : null,
    openText: open ? open.text : '',
    title: row[3] || label,
    subtitle: [row[3] ? label : '', fmtDist(km * 1000), addr0 && /\d/.test(addr0) ? addr0 : '']
      .filter(Boolean)
      .join(' · '),
    kind: g === 'toilets' ? 'toilet' : 'place',
    origin: 'place',
    destinationPlace: true,
    distance: km * 1000,
    lngLat: publicPoint([row[0], row[1]]),
    icon: {
      color: `var(--${group.color})`,
      fg: group.color === 'sun' ? '#344D77' : '',
      svg: `<path d="${MAP_LAYERS.GLYPHS[glyph]}"/>`,
    },
  };
}
function searchFrame() {
  const bounds = map.getBounds();
  return flow<{ point: LngLat; radiusKm: number }>({
    origin: {
      center: map.getCenter().toArray(),
      view: [bounds.getWest(), bounds.getSouth(), bounds.getEast(), bounds.getNorth()],
      start: searchState.tripStart?.lngLat,
      gps: gpsOn() ? userLngLat : null,
      destination: searchState.field === 'to',
    },
  });
}
export const searchOrigin = (): LngLat => searchFrame()?.point ?? map.getCenter().toArray();
export function asksKind(text: string) {
  return mapQuery(text).cats.length > 0;
}
export function searchPlaces(text: string, many?: boolean): PlaceMatches {
  const idx = placeSearchIndex(),
    { plain, whole, cats: matches } = mapQuery(text);
  if (!idx || !plain.length) return { kinds: [], names: [], toilets: false };
  // The index supplies only candidate records. Rust applies eligibility and distance limits.
  const bounds = many ? map.getBounds() : null;
  const wanted = new Set(matches);
  const rows: MapPlaceRow[] = [];
  const candidates = [];
  for (const [i, r] of PLACES!.items.entries()) {
    const name = idx.names[i];
    if (!wanted.has(r[2]) && !(name && plain.every((w) => name.includes(w)))) continue;
    rows.push(r);
    candidates.push({ ll: [r[0], r[1]], cat: r[2], name, access: r[4]?.k, address: r[4]?.a });
  }
  type Hit = [number, number];
  const out = flow<{ kinds: Hit[]; names: Hit[]; toilets: boolean }>({
    tiles: {
      from: searchOrigin(),
      view: bounds && [bounds.getWest(), bounds.getSouth(), bounds.getEast(), bounds.getNorth()],
      plain,
      whole,
      cats: matches,
      kinds: PLACES!.cats.map(([group, , , label]) => [group, label]),
      rows: candidates,
    },
  });
  const row = ([i, km]: Hit) => placeResult(rows[i], km);
  return { kinds: out?.kinds.map(row) ?? [], names: out?.names.map(row) ?? [], toilets: !!out?.toilets };
}
const ANSWER_MS = 10 * 60 * 1000,
  answers = new Map<string, { at: number; answer: Promise<unknown> }>();
export const clearSearchAnswers = () => answers.clear();
const fresh = (key: string) => ((k) => (k && Date.now() - k.at < ANSWER_MS ? k : null))(answers.get(key));
function kept<T>(key: string, ask: () => Promise<T>): Promise<T> {
  const k = fresh(key);
  if (k) return k.answer as Promise<T>;
  const answer = ask();
  if (answers.size >= 300) answers.delete(answers.keys().next().value!);
  answers.set(key, { at: Date.now(), answer });
  answer.catch(() => {
    if (answers.get(key)?.answer === answer) answers.delete(key);
  });
  return answer;
}
const isKept = (key: string) => !!fresh(key);
const remoteFor = (text: string, field: SearchField) =>
  filled.field === field && onStreet(text, filled.street)
    ? withPlace(remoteOf(text), filled.street, filled.place)
    : remoteOf(text);
export function searchKept(text: string, field = searchState.field) {
  return kanteAsks(remoteFor(text, field)).every(isKept);
}
const MODE_WORD: Partial<Record<Mode, string>> = {
  [Mode.RAIL]: 'Train',
  [Mode.TRAM]: 'Tram',
  [Mode.BUS]: 'Bus',
  [Mode.METRO]: 'Metro',
  [Mode.BOAT]: 'Boat',
  [Mode.FUNICULAR]: 'Funicular',
  [Mode.CABLEWAY]: 'Cable car',
  [Mode.RACK]: 'Rack railway',
  [Mode.LIFT]: 'Lift',
};
const ICON_PATH: Record<string, string> = {
  plane: 'M10.5 4.5a1.5 1.5 0 0 1 3 0V9l7.5 4.5v2L13.5 13v4.5l2 1.5v1.5L12 19.5l-3.5 1V19l2-1.5V13L3 15.5v-2L10.5 9z',
  castle: 'M4 21V8h3v2.5h2V8h2v2.5h2V8h2v2.5h2V8h3v13zM10 21v-3.5a2 2 0 0 1 4 0V21',
  scissors:
    'M3.5 6a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M3.5 18a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M8 7.5L20 18M8 16.5L20 6',
  tent: 'M2.5 20h19M12 4L3.5 20M12 4l8.5 16M12 13l-3 7M12 13l3 7',
  mask: 'M4 5h16v7a8 8 0 0 1-16 0zM8.5 10h.01M15.5 10h.01M9 14.5a4 4 0 0 0 6 0',
  bread: 'M5 11a7 4.5 0 0 1 14 0v8H5zM9 9.5v3M12 9v3M15 9.5v3',
  eye: 'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM9.5 12a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0',
};
const ENGINE_ICON: Record<string, [string, 'navy' | 'rose' | 'sun' | 'tang']> = {
  restaurant: ['fork', 'tang'],
  fast_food: ['fork', 'tang'],
  cafe: ['cup', 'tang'],
  bar: ['glass', 'rose'],
  ice_cream: ['icecream', 'tang'],
  bakery: ['bread', 'tang'],
  grocery: ['cart', 'rose'],
  mall: ['bag', 'rose'],
  shop: ['bag', 'rose'],
  hairdresser: ['scissors', 'rose'],
  pharmacy: ['cross', 'tang'],
  hospital: ['hospital', 'tang'],
  doctor: ['cross', 'tang'],
  dentist: ['tooth', 'tang'],
  hotel: ['bed', 'rose'],
  hut: ['shelter', 'rose'],
  camping: ['tent', 'rose'],
  museum: ['building', 'rose'],
  theatre: ['mask', 'rose'],
  zoo: ['tree', 'sun'],
  castle: ['castle', 'rose'],
  sight: ['star', 'rose'],
  viewpoint: ['eye', 'sun'],
  worship: ['worship', 'navy'],
  school: ['school', 'navy'],
  library: ['book', 'navy'],
  civic: ['building', 'navy'],
  police: ['shield', 'navy'],
  post: ['mail', 'navy'],
  bank: ['cash', 'sun'],
  parking: ['parking', 'navy'],
  car: ['car', 'rose'],
  bike: ['bike', 'rose'],
  taxi: ['car', 'rose'],
  airport: ['plane', 'navy'],
  info: ['info', 'navy'],
  sport: ['ball', 'sun'],
  swim: ['swim', 'sun'],
  park: ['tree', 'sun'],
  office: ['briefcase', 'navy'],
};
const PLATFORM_MODE: Record<string, string> = {
  train: 'Train',
  tram: 'Tram',
  bus: 'Bus',
  boat: 'Boat',
  cable: 'Cable car',
};
function engineIcon(icon: string | undefined, kind: SearchResult['kind']): SearchIcon | undefined {
  if (!icon) return;
  if (['city', 'mountain', 'water', 'nature'].includes(kind)) return KIND[kind];
  const e = ENGINE_ICON[icon],
    color = e && MAP_LAYERS.COLORS[e[1]];
  if (e && color)
    return {
      color: color.css,
      fg: e[1] === 'sun' ? color.ink : '',
      svg: `<path d="${ICON_PATH[e[0]] || MAP_LAYERS.GLYPHS[e[0]]}"/>`,
    };
}
const kanteKey = (q: string) => `kante|${q}`;
const kanteAsks = (text: string) => engineQuery(text).asks.map(kanteKey);
export async function searchKante(text: string): Promise<SearchResult[] | null> {
  if (!KANTE.available()) return null;
  const plan = beginSearch(text);
  if (!plan) return null;
  const { platform, stopAsked, asks: qs } = plan.intent,
    from = searchOrigin();
  const ask = (q: string, ms: number) =>
    kept(kanteKey(q), () => withinSearch(KANTE.search({ q, limit: plan.limit }), ms)).then((r) => r.results);
  const [res, stopRes] = await Promise.all([
    ask(qs[0], plan.placesMs),
    qs.length > 1 ? ask(qs[1], plan.stationMs).catch(() => []) : Promise.resolve(null),
  ]);
  const results = onceEach(res, stopAsked);
  const facts = describePlaces(results);
  const platforms: SearchResult[] = [];
  if (platform) {
    const key = platformKey(platform);
    const candidates = stopRes ?? results;
    const indices = flow<number[]>({ stations: candidates.map((p) => p.kind === PlaceKind.STATION) });
    for (const index of indices ?? []) {
      const p = candidates[index];
      const st = PLATFORMS.get(KANTE.uicOf(p.id) || ''),
        e = st?.edges.find((x) => x.key === key);
      if (!st || !e) continue;
      const km = distKm(from, e.ll);
      platforms.push({
        title: `${st.name}, platform ${e.ref}`,
        subtitle: [PLATFORM_MODE[st.mode] || 'Stop', fmtDist(km * 1000)].join(' · '),
        kind: 'station',
        origin: 'kante',
        destinationPlace: false,
        lngLat: publicPoint(e.ll),
        distance: km * 1000,
      });
      break;
    }
  }
  return [
    ...platforms,
    ...results.map((p, i): SearchResult => {
      const distance = p.distM ?? distM(from, ll(p.pos)),
        dist = fmtDist(distance);
      const base = {
        title: p.name,
        origin: 'kante' as const,
        lngLat: publicPoint(ll(p.pos)),
        distance,
        kanteId: p.id,
        destinationPlace: false,
      };
      if (p.kind === PlaceKind.STATION) {
        const modes = [...new Set((p.modes || []).map((m) => MODE_WORD[m]).filter(Boolean))];
        return { ...base, kind: 'station', subtitle: [modes.join(', ') || 'Stop', dist].filter(Boolean).join(' · ') };
      }
      if (p.kind === PlaceKind.ADDRESS) return { ...base, kind: 'address', subtitle: p.detail || '' };
      const { what, address, serves, kind, place } = facts[i];
      if (kind === 'postcode')
        return { ...base, kind, subtitle: [`Postcode ${p.name}`, address].filter(Boolean).join(' · ') };
      const info: PlaceInfo = placeInfo(p.info) || {},
        open = openState(info.openingHours);
      return {
        ...base,
        kind,
        icon: engineIcon(p.icon, kind),
        destinationPlace: place,
        info: placeInfo(p.info),
        prominence: p.prominence,
        photo: info.image || info.logo || undefined,
        photoIsLogo: !info.image && !!info.logo,
        category: [what, serves].filter(Boolean).join(', '),
        address,
        openNow: open ? open.open : null,
        openText: open ? open.text : '',
        subtitle: [what, serves, dist, address].filter(Boolean).join(' · '),
      };
    }),
  ];
}
// A private map may use the places already indexed, without requesting tiles for its bounds.
export const loadPlaces = (bbox?: PlaceBbox) => (publicMap() ? loadMapPlaces(bbox) : Promise.resolve(false));
export function searchPlacesOnline(text: string, bbox?: PlaceBbox): Promise<PlaceSearchAnswer | null> {
  if (!PlaceSearch) return Promise.resolve(null);
  const center = map.getCenter().toArray(),
    frame = searchFrame();
  return PlaceSearch.search(text, {
    center,
    origin: frame?.point,
    radiusKm: frame?.radiusKm,
    bbox,
    publicMap: publicMap(),
  });
}
export function combineResults(
  text: string,
  online: PlaceSearchAnswer | null,
  local: PlaceMatches,
  kante: SearchResult[] | null = null,
): SearchResult[] {
  const result = combined(
    text,
    {
      engine: kante ?? [],
      kind: local.kinds,
      online: online?.results ?? [],
      name: local.names,
    },
    !!local.kinds.length,
    gpsOn() ? userLngLat : null,
    isPlaceResult,
    online?.category,
    local.toilets ? placeSearchIndex()?.toilets.map((r): LngLat => [r[0], r[1]]) : undefined,
  );
  searchState.placeCategory = result.category;
  return result.results;
}
// Show available map matches while the worker opens. Keep listening for the
// current query until the engine answers or its own deadline expires.
const messages = {
  searching: 'Searching…',
  noConnection: 'No connection. The search works again once you’re online.',
  noResults: 'No results',
  unavailable: 'Search unavailable',
};
const reply = (id: number, field: SearchField, text: string, progress?: object) =>
  response(id, searchState.reqId, field + text, searchState.field + inputs[searchState.field].value.trim(), progress);

let whenOnline: (() => void) | null = null;
function searchWhenOnline(id: number, field: SearchField, text: string) {
  if (whenOnline) removeEventListener('online', whenOnline);
  whenOnline = () => {
    whenOnline = null;
    if (reply(id, field, text)?.accept && inField(field)) void search(text);
  };
  addEventListener('online', whenOnline, { once: true });
}
export async function search(text: string) {
  const id = ++searchState.reqId,
    field = searchState.field,
    stale = () => !reply(id, field, text)?.accept;
  if (!rulesNow()) {
    // Queue the current edit only. No speculative engine or map work without the rules.
    void loadRules().then(
      () => {
        if (!stale()) void search(text);
      },
      () => {
        if (id === searchState.reqId && inField(field)) render(messages.unavailable);
      },
    );
    return false;
  }
  const plan = beginSearch(text);
  if (!plan?.active || stale()) return false;
  ahead.asks = 0;
  if (filled.field === field && !onStreet(text, filled.street)) filled.field = null;
  const remoteText = remoteFor(text, field),
    center = map.getCenter().toArray();
  let online: PlaceSearchAnswer | null = null,
    kante: SearchResult[] | null = null,
    local: PlaceMatches,
    painting = false,
    placesReady = false,
    pending = 3;
  const show = (draw = true) => {
    if (stale()) return;
    const results = combineResults(text, online, local, kante);
    const state = reply(id, field, text, {
      pending,
      engine: !!kante,
      places: !!online,
      offline: navigator.onLine === false,
      rows: results.length,
      text,
    });
    if (!state?.accept) return;
    searchState.results = results;
    searchState.last = state.done ? { field, text } : null;
    searchState.partial = state.partial;
    if (!draw || !inField(field) || !document.hasFocus()) return;
    render(messages[state.message]);
    if (state.retryOnline) searchWhenOnline(id, field, text);
    ahead.listFor = { field, text, full: true };
  };
  const update = () => {
    pending--;
    if (painting && !stale()) show(!pending || list.classList.contains('open'));
  };
  const refreshMap = () => {
    if (painting && !stale()) {
      local = searchPlaces(text);
      show(list.classList.contains('open'));
    }
  };
  if (publicMap())
    void ensurePlacesNear(center, PLACES_NEAR_KM)
      .then(() => {
        if (!placesReady) refreshMap();
      })
      .catch(() => {});
  const complete = Promise.all([
    searchPlacesOnline(remoteText)
      .catch(() => null)
      .then((result) => {
        online = result;
        update();
      }),
    searchKante(remoteText)
      .catch(() => null)
      .then((result) => {
        kante = result;
        update();
      }),
    loadPlaces()
      .catch(() => false)
      .then(() => {
        placesReady = true;
        if (painting && !stale()) local = searchPlaces(text);
        update();
      }),
  ]);
  await Promise.race([complete, new Promise<void>((ok) => setTimeout(ok, plan.paint))]);
  if (stale()) return;
  searchState.expanded = false;
  local = searchPlaces(text);
  painting = true;
  show();
  await complete;
  return !stale();
}
const ahead = {
  text: '',
  field: 'to' as SearchField,
  busy: false,
  timer: undefined as ReturnType<typeof setTimeout> | undefined,
  keyAt: 0,
  pause: undefined as number | undefined,
  asks: 0,
  listFor: null as { field: SearchField; text: string; full: boolean } | null,
};
const currentField = (field: SearchField, text: string) =>
  searchState.field === field && inField(field) && document.hasFocus() && inputs[field].value.trim() === text;
const listedFull = (field: SearchField, text: string) =>
  !!ahead.listFor && ahead.listFor.field === field && ahead.listFor.text === text && ahead.listFor.full;
export function typeAhead(text: string, field: SearchField) {
  clearTimeout(ahead.timer);
  Object.assign(ahead, { text, field });
  const gap = performance.now() - ahead.keyAt;
  ahead.keyAt += gap;

  let fitting = 0;
  if (ahead.listFor?.field === field && list.classList.contains('open')) {
    if (ahead.listFor.text === text) fitting = searchState.results.length;
    else {
      const narrowed = intent<{ fitting: number; keep: number[] } | null>({
        narrow: {
          text,
          previous: ahead.listFor.text,
          names: searchState.results.map((r) => r.title + ' ' + (r.subtitle || '')),
        },
      });
      fitting = narrowed?.fitting ?? 0;
      if (narrowed && fitting) {
        searchState.results = narrowed.keep.map((i) => searchState.results[i]);
        ahead.listFor = { field, text, full: false };
        render();
      }
    }
  }
  const plan = aheadPlan(text, field, { gap, fitting });
  if (!plan) return;
  ahead.pause = plan.pause;
  if (plan.ahead != null) ahead.timer = setTimeout(askAhead, plan.ahead);
}
const aheadPlan = (text: string, field: SearchField, extra: object = {}) =>
  beginSearch(text, {
    kept: searchKept(text, field),
    available: KANTE.available(),
    busy: ahead.busy,
    asks: ahead.asks,
    pause: ahead.pause,
    via: field === 'via',
    ...extra,
  });
export function typeAheadOff() {
  filled.field = null;
  clearTimeout(ahead.timer);
  Object.assign(ahead, { text: '', asks: 0, listFor: null });
}
async function askAhead() {
  const { text, field } = ahead;
  const id = searchState.reqId,
    plan = aheadPlan(text, field);
  if (!currentField(field, text) || listedFull(field, text) || plan?.ahead == null) return;
  const remote = remoteFor(text, field);
  ahead.asks++;
  ahead.busy = true;
  const rows = await searchKante(remote).catch(() => null);
  await Promise.allSettled(kanteAsks(remote).map((k) => answers.get(k)?.answer));
  ahead.busy = false;
  if (!reply(id, field, text)?.accept) {
    if (ahead.text)
      ahead.timer = setTimeout(askAhead, Math.max(0, (ahead.pause ?? 0) - (performance.now() - ahead.keyAt)));
    return;
  }
  if (!rows?.length || !currentField(field, text) || listedFull(field, text)) return;
  if (!plan.preview || asksKind(text)) return;
  Object.assign(searchState, {
    placeCategory: null,
    results: ranked(text, { engine: rows }, false, gpsOn() ? userLngLat : null, isPlaceResult),
    expanded: false,
    partial: false,
  });
  ahead.listFor = { field, text, full: false };
  render();
}
