import { map } from './map.ts';
import { gpsOn, userLngLat } from './location.ts';
import {
  KIND,
  inField,
  inputs,
  isPlaceResult,
  list,
  parseResult,
  type LngLatFirst,
  type PlaceMatches,
  type SearchField,
  type SearchIcon,
  type SearchResult,
  type SwisstopoSearchAnswer,
} from './search.ts';
import { filled, render } from './search-pins.ts';
import { GROUP_BY_KEY, PLACES, PLACES_NEAR_KM, ensurePlacesNear, loadPlaces } from './map-places.ts';
import { fmtDist } from '../util.ts';
import { distKm, distM } from '../geo.ts';
import { searchState } from './state.ts';
import {
  PlaceSearch,
  nearKey,
  nudgeNearYou,
  onStreet,
  onceEach,
  picturesInEngine,
  splitOpenNow,
  wikidataImages,
  withPlace,
  type PlaceBbox,
  type PlaceSearchAnswer,
  type PlaceSearchResult,
} from '../places.ts';
import { openState } from '../opening-hours.ts';
import { KANTE } from '../engine.ts';
import { Mode, PlaceKind, coord, ll, placeInfo, type PlaceInfo } from '../kante-api.ts';
import { PLATFORMS, platformKey } from './platforms.ts';
import { MAP_LAYERS } from '../map-layers.ts';

export const fold = (s: string | number) =>
  String(s)
    .toLowerCase()
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/ß/g, 'ss');
const stem = (w: string) =>
  w.length > 4 && w.endsWith('ies')
    ? w.slice(0, -3) + 'y'
    : w.length > 3 && w.endsWith('s') && !w.endsWith('ss')
      ? w.slice(0, -1)
      : w;
const wordsOf = (s: string) =>
  fold(s)
    .split(/[^a-z0-9]+/)
    .filter(Boolean);
const NEAR_WORDS = new Set([
  'closest',
  'nearest',
  'near',
  'nearby',
  'me',
  'next',
  'the',
  'a',
  'an',
  'find',
  'where',
  'is',
  'around',
  'here',
  'my',
  'nachste',
  'nachster',
  'nachstes',
  'nachsten',
  'in',
  'der',
  'die',
  'das',
  'nahe',
  'wo',
  'ist',
  'ein',
  'eine',
  'mir',
  'bei',
  'plus',
  'proche',
  'le',
  'la',
]);
export const NEAR_PHRASE = /^(closest|nearest|next|n[aä]chste[rsn]?)\s+|\s+(near me|nearby|in der n[aä]he)$/gi;
const remoteOf = (text: string) => text.replace(NEAR_PHRASE, '').trim() || text;
const SEARCH_ALIASES = Object.fromEntries(
  Object.entries(MAP_LAYERS.SEARCH_ALIASES).map(([k, v]) => [stem(fold(k)), v]),
);
const NAMED_BY_PLACE = new Set([
  'Info stand / kiosk',
  'Mobile recycling point',
  'Recycling',
  'Bike pump',
  'Bike parking',
  'Disabled parking',
  'Taxi rank',
  'Car sharing',
  'EV parking',
  'Tactile paving',
  'Acoustic crossing signal',
]);
interface PlaceSearchIndex {
  cat: string[][];
  group: string[][];
  names: string[];
  toilets: MapPlaceRow[];
  rows: number;
}
let placeIndex: PlaceSearchIndex | null = null,
  kindWords: Pick<PlaceSearchIndex, 'cat' | 'group'> | null = null;
function ensureKindWords() {
  if (!kindWords && PLACES)
    kindWords = {
      cat: PLACES.cats.map(([, , , label]) => wordsOf(label).map(stem)),
      group: PLACES.cats.map(([g]) => wordsOf(GROUP_BY_KEY[g].label).map(stem)),
    };
  return kindWords;
}
function placeSearchIndex() {
  if (!PLACES) return null;
  placeIndex ||= { ...ensureKindWords()!, names: [], toilets: [], rows: 0 };
  const items = PLACES.items;
  for (let i = placeIndex.rows; i < items.length; i++) {
    const r = items[i];
    placeIndex.names.push(r[3] ? fold(r[3]) : '');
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
    kind: 'place',
    origin: 'place',
    distance: km * 1000,
    lngLat: [row[0], row[1]],
    icon: {
      color: `var(--${group.color})`,
      fg: group.color === 'sun' ? '#344D77' : '',
      svg: `<path d="${MAP_LAYERS.GLYPHS[glyph]}"/>`,
    },
  };
}
export const searchOrigin = (): LngLat => {
  const start = searchState.field === 'to' ? searchState.tripStart : null,
    bounds = map.getBounds();
  return start && bounds.contains(start.lngLat)
    ? start.lngLat
    : gpsOn() && bounds.contains(userLngLat!)
      ? userLngLat!
      : map.getCenter().toArray();
};
const kindTokens = (plain: string[]) =>
  plain.map(stem).flatMap((w) => (SEARCH_ALIASES[w] ? wordsOf(SEARCH_ALIASES[w]).map(stem) : [w]));
const kindFits = (tokens: string[], label: string[]) =>
  tokens.every((t) => label.some((w) => w === t || (t.length >= 3 && w.startsWith(t))));
export function asksKind(text: string) {
  const idx = ensureKindWords(),
    plain = wordsOf(text).filter((w) => !NEAR_WORDS.has(w));
  if (!idx || !plain.length) return false;
  const tokens = kindTokens(plain);
  return idx.cat.some((label, i) => kindFits(tokens, label) || kindFits(tokens, idx.group[i]));
}
export function searchPlaces(text: string, many?: boolean): PlaceMatches {
  const idx = placeSearchIndex(),
    plain = wordsOf(text).filter((w) => !NEAR_WORDS.has(w));
  if (!idx || !plain.length) return { kinds: [], names: [], toilets: false };
  const from = searchOrigin(),
    view = many ? map.getBounds() : null,
    inArea = (r: MapPlaceRow) => !view || view.contains([r[0], r[1]]);
  const near = (rows: MapPlaceRow[], n: number) =>
    rows
      .map((r): [MapPlaceRow, number] => [r, distKm(from, r)])
      .sort((a, b) => a[1] - b[1])
      .slice(0, n);
  const tokens = kindTokens(plain),
    whole = (label: string[]) => tokens.every((t) => label.some((w) => w === t));
  let cats = idx.cat
    .map((label, i) => (kindFits(tokens, label) || kindFits(tokens, idx.group[i]) ? i : -1))
    .filter((i) => i >= 0);
  if (
    cats.length &&
    !cats.some((i) => whole(idx.cat[i]) || whole(idx.group[i])) &&
    idx.names.some(
      (name) =>
        name && plain.every((w) => name.includes(w)) && plain.every((w) => name.split(/[^a-z0-9]+/).includes(w)),
    )
  )
    cats = [];
  const typed = (label: string[]) => label.every((w) => tokens.includes(w));
  if (cats.some((i) => PLACES!.cats[i][2] < 5 && idx.cat[i].length === new Set(tokens).size && typed(idx.cat[i])))
    cats = cats.filter((i) => PLACES!.cats[i][2] < 5 || typed(idx.cat[i]));
  const catSet = new Set(cats),
    toilets = cats.length > 0 && cats.every((i) => PLACES!.cats[i][0] === 'toilets');
  const customerAsked = cats.length > 0 && cats.every((i) => PLACES!.cats[i][3] === 'Customer toilet');
  const forAll = (r: MapPlaceRow) =>
    !(r[4]?.k && r[4].k !== 'permissive' && PLACES!.cats[r[2]][0] === 'toilets') ||
    (customerAsked && r[4]?.k === 'customers');
  const kinds = cats.length
    ? near(
        PLACES!.items.filter((r) => catSet.has(r[2]) && forAll(r) && inArea(r)),
        many ? 40 : 6,
      ).filter(([, km]) => many || km <= 10)
    : [];
  const names: [MapPlaceRow, number][] = [];
  if (plain.join('').length >= 3) {
    const shown = new Set(kinds.map(([r]) => r)),
      rows: [MapPlaceRow, number, number][] = [];
    idx.names.forEach((name, i) => {
      const r = PLACES!.items[i];
      if (!name || shown.has(r) || catSet.has(r[2]) || !plain.every((w) => name.includes(w)) || !inArea(r)) return;
      const [g, , , label] = PLACES!.cats[r[2]];
      if (g === 'transit' || NAMED_BY_PLACE.has(label) || (r[4]?.a && fold(r[4].a).startsWith(name))) return;
      rows.push([r, distKm(from, r), name.startsWith(plain[0]) ? 0 : 1]);
    });
    names.push(
      ...rows
        .sort((a, b) => a[2] - b[2] || a[1] - b[1])
        .slice(0, many ? 40 : 5)
        .map(([r, km]): [MapPlaceRow, number] => [r, km]),
    );
  }
  return {
    kinds: kinds.map(([r, km]) => placeResult(r, km)),
    names: names.map(([r, km]) => placeResult(r, km)),
    toilets,
  };
}
const ANSWER_MS = 10 * 60 * 1000,
  answers = new Map<string, { at: number; answer: Promise<unknown> }>();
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
const swisstopoInEngine = () => KANTE.available() && KANTE.has('search-register') && KANTE.has('search-names');
const swisstopoUrl = (text: string) =>
  'https://api3.geo.admin.ch/rest/services/api/SearchServer?' +
  new URLSearchParams({
    searchText: text,
    type: 'locations',
    origins: 'zipcode,gg25,gazetteer,address',
    sr: '4326',
    limit: '15',
    lang: window.APP_LANG?.pick(['de', 'fr', 'it', 'rm', 'en']) ?? 'en',
  });
export function searchKept(text: string, field = searchState.field) {
  const remote = remoteFor(text, field);
  return (
    (swisstopoInEngine() || isKept(swisstopoUrl(remote))) && (!KANTE.available() || kanteAsks(remote).every(isKept))
  );
}
async function searchSwisstopo(text: string): Promise<SearchResult[]> {
  const url = swisstopoUrl(text);
  const data = await kept(url, async (): Promise<SwisstopoSearchAnswer> => {
    const res = await fetch(url);
    if (!res.ok) answers.delete(url);
    return res.json();
  });
  const seen = new Set<string>();
  return (data.results || [])
    .map((r): SearchResult => ({ ...parseResult(r.attrs), origin: r.attrs.origin, lngLat: [r.attrs.lon, r.attrs.lat] }))
    .filter((r) =>
      ((key) => !!r.title && !seen.has(key) && !!seen.add(key))((r.title + '|' + r.subtitle).toLowerCase()),
    );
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
const ENGINE_ICON: Record<string, [string, 'navy' | 'rose' | 'sun' | 'tang', SearchResult['kind']]> = {
  restaurant: ['fork', 'tang', 'food'],
  fast_food: ['fork', 'tang', 'food'],
  cafe: ['cup', 'tang', 'cafe'],
  bar: ['glass', 'rose', 'bar'],
  ice_cream: ['icecream', 'tang', 'cafe'],
  bakery: ['bread', 'tang', 'cafe'],
  grocery: ['cart', 'rose', 'shop'],
  mall: ['bag', 'rose', 'shop'],
  shop: ['bag', 'rose', 'shop'],
  hairdresser: ['scissors', 'rose', 'shop'],
  pharmacy: ['cross', 'tang', 'health'],
  hospital: ['hospital', 'tang', 'health'],
  doctor: ['cross', 'tang', 'health'],
  dentist: ['tooth', 'tang', 'health'],
  hotel: ['bed', 'rose', 'bed'],
  hut: ['shelter', 'rose', 'bed'],
  camping: ['tent', 'rose', 'bed'],
  museum: ['building', 'rose', 'building'],
  theatre: ['mask', 'rose', 'building'],
  zoo: ['tree', 'sun', 'other'],
  castle: ['castle', 'rose', 'building'],
  sight: ['star', 'rose', 'building'],
  viewpoint: ['eye', 'sun', 'other'],
  worship: ['worship', 'navy', 'building'],
  school: ['school', 'navy', 'building'],
  library: ['book', 'navy', 'building'],
  civic: ['building', 'navy', 'building'],
  police: ['shield', 'navy', 'building'],
  post: ['mail', 'navy', 'building'],
  bank: ['cash', 'sun', 'money'],
  parking: ['parking', 'navy', 'other'],
  car: ['car', 'rose', 'other'],
  bike: ['bike', 'rose', 'other'],
  taxi: ['car', 'rose', 'other'],
  airport: ['plane', 'navy', 'building'],
  info: ['info', 'navy', 'other'],
  sport: ['ball', 'sun', 'sport'],
  swim: ['swim', 'sun', 'sport'],
  park: ['tree', 'sun', 'other'],
  office: ['briefcase', 'navy', 'building'],
};
const NATURAL_ICON: Record<string, SearchResult['kind']> = {
  city: 'city',
  village: 'city',
  mountain: 'mountain',
  water: 'water',
  nature: 'nature',
};
const POI_KIND: [RegExp, SearchResult['kind']][] = [
  [/pharm|hospital|doctor|clinic|dentist/i, 'health'],
  [/restaurant|fast food|food/i, 'food'],
  [/caf[eé]|bakery|ice cream/i, 'cafe'],
  [/bar|pub/i, 'bar'],
  [/shop|supermarket|store|market|kiosk/i, 'shop'],
  [/hotel|hostel|guest/i, 'bed'],
  [/atm|cash|bank/i, 'money'],
  [/toilet/i, 'toilet'],
  [/peak|summit|mountain|viewpoint/i, 'mountain'],
  [/park|forest|lake|nature/i, 'nature'],
];
const STOP_WORDS =
  /\b(bus ?stop|tram ?stop|train ?station|railway station|stop|station|bushaltestelle|tramhaltestelle|haltestelle|arr[eê]t|fermata)\b/giu;
const PLATFORM_WORDS =
  /^(.+?)[\s,]+(?:(?:train|tram|bus)\s+)?(?:gleis|gl\.?|track|platform|plattform|quai|voie|v\.|binario|bin\.|kante|perron|bay|steig)\s*(\d{1,2}[a-z]?|[a-z])$/iu;
const BARE_REF = /^(.{3,}?)[\s,]+(\d{1,2}|[a-z])$/iu;
const PLATFORM_MODE: Record<string, string> = {
  train: 'Train',
  tram: 'Tram',
  bus: 'Bus',
  boat: 'Boat',
  cable: 'Cable car',
};
function engineIcon(icon: string | undefined): { icon?: SearchIcon; kind?: SearchResult['kind'] } {
  if (!icon) return {};
  if (NATURAL_ICON[icon]) return { kind: NATURAL_ICON[icon], icon: KIND[NATURAL_ICON[icon]] };
  const e = ENGINE_ICON[icon],
    color = e && MAP_LAYERS.COLORS[e[1]];
  return e && color
    ? {
        kind: e[2],
        icon: {
          color: color.css,
          fg: e[1] === 'sun' ? color.ink : '',
          svg: `<path d="${ICON_PATH[e[0]] || MAP_LAYERS.GLYPHS[e[0]]}"/>`,
        },
      }
    : {};
}
function kanteParse(text: string) {
  const named = PLATFORM_WORDS.exec(text.trim()),
    bareRef = named ? null : BARE_REF.exec(text.trim());
  const plain = (named ? named[1] : text).replace(STOP_WORDS, ' ').replace(/\s+/g, ' ').trim();
  const stopAsked = !!plain && plain !== text.replace(/\s+/g, ' ').trim(),
    from = searchOrigin();
  const near: LngLat = [+from[0].toFixed(4), +from[1].toFixed(4)];
  return {
    bareRef,
    platform: named || bareRef,
    stopAsked,
    near,
    qs: [stopAsked ? plain : text, ...(bareRef ? [bareRef[1]] : [])],
  };
}
const kanteKey = (q: string, near: LngLat) => `kante|${q}|${near}`;
const kanteAsks = (text: string) => (({ qs, near }) => qs.map((q) => kanteKey(q, near)))(kanteParse(text));
export async function searchKante(text: string, quiet = false): Promise<SearchResult[] | null> {
  if (!KANTE.available()) return null;
  const { bareRef, platform, stopAsked, near, qs } = kanteParse(text),
    from = searchOrigin();
  const ask = (q: string) =>
    kept(kanteKey(q, near), () => KANTE.search({ q, near: coord(near), limit: 10 }, { quiet })).then((r) => r.results);
  const [res, stopRes] = (await Promise.race([
    Promise.all([ask(qs[0]), bareRef ? ask(qs[1]) : Promise.resolve(null)]),
    new Promise<null>((ok) => setTimeout(() => ok(null), 1500)),
  ])) || [null, null];
  if (!res) return null;
  const results = onceEach(
    stopAsked
      ? [...res.filter((p) => p.kind === PlaceKind.STATION), ...res.filter((p) => p.kind !== PlaceKind.STATION)]
      : res,
  );
  const platforms: SearchResult[] = [];
  if (platform) {
    const key = platformKey(platform[2]);
    for (const p of (stopRes || results).filter((x) => x.kind === PlaceKind.STATION).slice(0, 2)) {
      const st = PLATFORMS.get(KANTE.uicOf(p.id) || ''),
        e = st?.edges.find((x) => x.key === key);
      if (!st || !e) continue;
      const km = distKm(from, e.ll);
      platforms.push({
        title: `${st.name}, platform ${e.ref}`,
        subtitle: [PLATFORM_MODE[st.mode] || 'Stop', fmtDist(km * 1000)].join(' · '),
        kind: 'station',
        origin: 'kante',
        lngLat: e.ll,
        distance: km * 1000,
      });
      break;
    }
  }
  return [
    ...platforms,
    ...results.map((p): SearchResult => {
      const dist = p.distM != null ? fmtDist(p.distM) : '';
      const base = {
        title: p.name,
        origin: 'kante' as const,
        lngLat: ll(p.pos),
        distance: p.distM ?? null,
        kanteId: p.id,
      };
      if (p.kind === PlaceKind.STATION) {
        const modes = [...new Set((p.modes || []).map((m) => MODE_WORD[m]).filter(Boolean))];
        return { ...base, kind: 'station', subtitle: [modes.join(', ') || 'Stop', dist].filter(Boolean).join(' · ') };
      }
      if (p.kind === PlaceKind.ADDRESS) return { ...base, kind: 'address', subtitle: p.detail || '' };
      const [what, ...where] = (p.detail || '').split(' · ');
      if (p.category === 'Postcode' || what === 'Postcode')
        return { ...base, kind: 'postcode', subtitle: [`Postcode ${p.name}`, ...where].join(' · ') };
      const known = engineIcon(p.icon),
        kind = known.kind || (POI_KIND.find(([re]) => re.test(what)) || [null, 'other'])[1];
      const info: PlaceInfo = placeInfo(p.info) || {};
      const dish =
        (info.cuisine || '').split(', ')[0] || (info.diet === 'Vegan' || info.diet === 'Vegetarian' ? info.diet : '');
      const serves = fold(dish) === fold(what) ? '' : dish,
        open = openState(info.openingHours);
      return {
        ...base,
        kind,
        icon: known.icon,
        info: placeInfo(p.info),
        prominence: p.prominence,
        photo: info.image || info.logo || undefined,
        photoIsLogo: !info.image && !!info.logo,
        category: [what, serves].filter(Boolean).join(', '),
        address: where.join(' · '),
        openNow: open ? open.open : null,
        openText: open ? open.text : '',
        subtitle: [what, serves, dist, where.join(' · ')].filter(Boolean).join(' · '),
      };
    }),
  ];
}
async function fillPhotos(results: SearchResult[] | null): Promise<boolean> {
  if (picturesInEngine()) return false;
  const want = (results || []).filter((r) => !r.photo && (r.info?.wikidata || r.info?.brandWikidata)).slice(0, 12);
  if (!want.length) return false;
  const pics = await wikidataImages(
    want.flatMap((r): [string, 'P18' | 'P154'][] => [
      ...(r.info!.wikidata ? [[r.info!.wikidata, 'P18'] as [string, 'P18']] : []),
      ...(r.info!.brandWikidata ? [[r.info!.brandWikidata, 'P154'] as [string, 'P154']] : []),
    ]),
  );
  let any = false;
  for (const r of want) {
    const own = r.info!.wikidata && pics.get(`${r.info!.wikidata}:P18`),
      logo = r.info!.brandWikidata && pics.get(`${r.info!.brandWikidata}:P154`);
    if (own) r.photo = own;
    else if (logo) Object.assign(r, { photo: logo, photoIsLogo: true });
    if (own || logo) any = true;
  }
  return any;
}
export function searchPlacesOnline(text: string, bbox?: PlaceBbox): Promise<PlaceSearchAnswer | null> {
  if (!PlaceSearch) return Promise.resolve(null);
  const center = map.getCenter().toArray(),
    corner = map.getBounds().getNorthEast().toArray();
  const radiusKm = Math.min(Math.max(Math.hypot((corner[0] - center[0]) * 76, (corner[1] - center[1]) * 111), 1), 10);
  return Promise.race([
    PlaceSearch.search(text, { center, origin: searchOrigin(), radiusKm, bbox }),
    new Promise<never>((_, fail) => setTimeout(() => fail(new Error('timeout')), 4000)),
  ]);
}
const nearM = (a: LngLatFirst, b: LngLatFirst, m: number) => distM(a, b) < m;
const fameKey = (r: SearchResult, prominence: number | undefined) =>
  nearKey(r) * 2 ** (-Math.max(0, (prominence ?? 0) - 50) / 15);
const GET_THERE = /\b(bike|bicycle|velo|parking|car park|charging|car sharing|car rental|taxi|fuel|petrol)/;
const getThere = (r: SearchResult) => r.kind === 'station' || GET_THERE.test(fold(r.category || ''));
const sameAs = (a: SearchResult, b: SearchResult) =>
  (fold(a.title) === fold(b.title) && nearM(a.lngLat, b.lngLat, 200)) ||
  (a.kind === 'address' && b.kind === 'address' && nearM(a.lngLat, b.lngLat, 30));
export function combineResults(
  text: string,
  swiss: SearchResult[] | null,
  online: PlaceSearchAnswer | null,
  local: PlaceMatches,
  kante: SearchResult[] | null = null,
): SearchResult[] {
  const q = splitOpenNow(remoteOf(text))[0];
  if (online?.category && kante?.length && fold(kante[0].title) === fold(q) && !PlaceSearch.matchCategory(q, true))
    online = { ...online, category: null };
  const rest = combineOthers(text, swiss, online, local);
  if (!kante?.length) return rest;
  if (local.kinds.length > 0 || !!searchState.placeCategory) {
    const same = (k: SearchResult, r: SearchResult) => sameAs(k, r) && getThere(k) === getThere(r);
    const keptRows = rest.filter((r) => !(r.source && kante.some((k) => same(k, r)))),
      freshRows = kante.filter((k) => !keptRows.some((r) => same(k, r)));
    const isPlace = (r: SearchResult) => isPlaceResult(r) && r.distance != null;
    const fame = new Map(keptRows.map((r) => [r, r.prominence ?? kante.find((k) => same(k, r))?.prominence]));
    const key = (r: SearchResult) => fameKey(r, fame.has(r) ? fame.get(r) : r.prominence);
    const near = [...keptRows.filter((r) => r.origin === 'place'), ...freshRows.filter(isPlace)].sort(
      (a, b) => key(a) - key(b),
    );
    return [...near, ...keptRows.filter((r) => r.origin !== 'place'), ...freshRows.filter((k) => !isPlace(k))];
  }
  return [...kante, ...rest.filter((r) => !kante.some((k) => sameAs(k, r)))];
}
function combineOthers(
  text: string,
  swiss: SearchResult[] | null,
  online: PlaceSearchAnswer | null,
  local: PlaceMatches,
): SearchResult[] {
  const { kinds, names } = local,
    bern = [...kinds, ...names];
  const ownToilet = (p: PlaceSearchResult) =>
    local.toilets && placeSearchIndex()!.toilets.some((r) => nearM(r, p.lngLat, 50));
  const found = (online ? online.results : []).filter(
    (p) => !ownToilet(p) && !bern.some((b) => fold(b.title) === fold(p.title) && nearM(b.lngLat, p.lngLat, 150)),
  );
  const byDistance = local.toilets && online?.category === 'Toilets' && found.every((p) => p.distance != null);
  const namesByDistance = !kinds.length && names.length > 0 && found.every((p) => p.distance != null);
  const places: SearchResult[] = byDistance
    ? [...[...kinds, ...found].sort((a, b) => nearKey(a) - nearKey(b)), ...names]
    : namesByDistance
      ? [...found, ...names].sort((a, b) => a.distance! - b.distance!)
      : [...kinds, ...found, ...names];
  const s = (swiss || []).filter(
    (r) => !places.some((p) => fold(p.title) === fold(r.title) && nearM(p.lngLat, r.lngLat, 150)),
  );
  searchState.placeCategory = online?.category || null;
  const qw = wordsOf(text);
  const matched = (r: SearchResult | undefined) =>
    !r
      ? 0
      : ((tw) =>
          qw.filter((w) => tw.some((t) => t.startsWith(w) || (t.length >= 3 && w.startsWith(t)))).length /
          (qw.length || 1))(wordsOf(r.title));
  const pm = matched(places[0]),
    sm = matched(s[0]);
  const placesFirst =
    kinds.length > 0 ||
    !!searchState.placeCategory ||
    (!/\d/.test(text) &&
      places.length > 0 &&
      (pm > sm || (pm === sm && pm > 0 && fold(s[0]?.title || '') !== fold(text))));
  return placesFirst ? [...places, ...s] : [...s, ...places];
}
const ONLINE_WAIT = 250,
  onlineMs = { osm: 0 };
let whenOnline: (() => void) | null = null;
function searchWhenOnline(field: typeof searchState.field, text: string) {
  if (whenOnline) removeEventListener('online', whenOnline);
  whenOnline = () => {
    whenOnline = null;
    if (field === searchState.field && inField(field) && inputs[field].value.trim() === text) void search(text);
  };
  addEventListener('online', whenOnline, { once: true });
}
export async function search(text: string) {
  const id = ++searchState.reqId,
    field = searchState.field,
    stale = () => id !== searchState.reqId;
  ahead.asks = 0;
  if (field === 'via' && !KANTE.has('via_place')) {
    const rows = await searchKante(text).catch(() => null);
    if (stale() || inputs.via.value.trim() !== text) return;
    Object.assign(searchState, {
      results: (rows || []).filter((r) => r.kanteId?.startsWith('st:')),
      placeCategory: null,
      partial: false,
      expanded: false,
      last: { field, text },
    });
    if (inField('via')) render(rows ? 'No results' : 'Search unavailable');
    return;
  }
  if (filled.field === field && !onStreet(text, filled.street)) filled.field = null;
  const remoteText = remoteFor(text, field),
    origin = searchOrigin();
  const st = {
    online: null as PlaceSearchAnswer | null,
    onlineDone: false,
    placesReady: false,
    nearReady: false,
    swiss: null as SearchResult[] | null,
    swissDone: false,
  };
  const t0 = performance.now(),
    rawOnline = searchPlacesOnline(remoteText);
  const noteTime = () => {
    if (!stale()) onlineMs.osm = performance.now() - t0;
  };
  rawOnline.then(noteTime, noteTime);
  const onlineReq = rawOnline.catch(() => null).then((v) => Object.assign(st, { online: v, onlineDone: true }));
  const nearReq = ensurePlacesNear(origin, PLACES_NEAR_KM)
    .catch(() => false)
    .then(() => {
      st.nearReady = true;
    });
  const placesReq = Promise.all([ensurePlacesNear(origin, 10), loadPlaces()])
    .catch(() => false)
    .then(() => {
      st.placesReady = true;
    });
  const askSwisstopo = () =>
    searchSwisstopo(remoteText)
      .catch(() => null)
      .then((v) => Object.assign(st, { swiss: v, swissDone: true }));
  const engineNames = swisstopoInEngine();
  let swissReq: Promise<unknown> | null = engineNames ? null : askSwisstopo();
  const kante = await searchKante(remoteText).catch(() => null);
  if (engineNames) {
    if (kante) Object.assign(st, { swiss: [], swissDone: true });
    swissReq = kante ? Promise.resolve() : askSwisstopo();
  }
  if (!st.placesReady) await Promise.race([placesReq, new Promise((ok) => setTimeout(ok, 300))]);
  if (stale()) return;
  let local = searchPlaces(text);
  const localHasNear = st.nearReady,
    kindWord = !!PlaceSearch?.matchCategory(splitOpenNow(remoteText)[0]);
  if (!st.swissDone && !(kante?.length && !local.kinds.length && !kindWord)) {
    await swissReq;
    if (stale()) return;
  }
  const show = (final: boolean, draw = true) => {
    const input = inputs[field];
    if (field !== searchState.field || input.value.trim() !== text) return;
    if (!st.swissDone) {
      searchState.placeCategory = null;
      searchState.results = nudgeNearYou(text, kante || [], false, gpsOn() ? userLngLat : null);
    } else {
      const combined = combineResults(text, st.swiss, st.online, local, kante);
      searchState.results = nudgeNearYou(
        text,
        combined,
        local.kinds.length > 0 || !!searchState.placeCategory,
        gpsOn() ? userLngLat : null,
      );
    }
    searchState.last = { field, text };
    searchState.partial = final && !st.swiss && !kante && searchState.results.length > 0;
    if (!draw || !inField(field) || !document.hasFocus()) return;
    const answered = !!(st.swiss || st.online || kante),
      offline = navigator.onLine === false && !searchState.results.length;
    render(
      !final || !st.placesReady
        ? 'Searching…'
        : offline
          ? 'No connection. The search works again once you’re online.'
          : answered
            ? 'No results'
            : 'Search unavailable',
    );
    if (final && (offline || (searchState.partial && navigator.onLine === false))) searchWhenOnline(field, text);
    ahead.listFor = { field, text, full: true };
  };
  const allIn = () => st.onlineDone && st.swissDone;
  if (!st.onlineDone && onlineMs.osm <= ONLINE_WAIT) {
    const inTime = await Promise.race([
      onlineReq.then(() => true),
      new Promise<false>((ok) => setTimeout(() => ok(false), ONLINE_WAIT)),
    ]);
    if (stale()) return;
    if (!inTime && !st.onlineDone) onlineMs.osm = Math.max(onlineMs.osm, ONLINE_WAIT + 1);
  }
  if (stale()) return;
  searchState.expanded = false;
  show(allIn());
  fillPhotos(kante)
    .then((found) => {
      if (
        found &&
        !stale() &&
        field === searchState.field &&
        list.classList.contains('open') &&
        inputs[field].value.trim() === text &&
        searchState.results.some((r) => kante!.includes(r))
      )
        render();
    })
    .catch(() => {});
  if (!localHasNear)
    nearReq.then(() => {
      if (stale() || st.placesReady) return;
      local = searchPlaces(text);
      show(false, list.classList.contains('open'));
    });
  const late = st.placesReady
    ? null
    : placesReq.then(() => {
        if (stale()) return;
        local = searchPlaces(text);
        show(allIn(), list.classList.contains('open'));
      });
  await Promise.all(
    [st.swissDone ? null : swissReq, st.onlineDone ? null : onlineReq]
      .filter((p) => p != null)
      .map((p) =>
        p.then(() => {
          if (!stale() && (!late || st.placesReady)) show(allIn());
        }),
      ),
  );
  if (late) await late;
}
const AHEAD_MS = 120,
  AHEAD_MAX_MS = 160,
  AHEAD_ASKS = 2;
const ahead = {
  text: '',
  field: 'to' as SearchField,
  busy: false,
  timer: undefined as ReturnType<typeof setTimeout> | undefined,
  keyAt: 0,
  pause: AHEAD_MS,
  asks: 0,
  listFor: null as { field: SearchField; text: string; full: boolean } | null,
};
const fitsWords = (r: { title: string; subtitle?: string }, words: string[]) =>
  ((own) => words.every((w) => own.some((o) => o.startsWith(w))))(wordsOf(r.title + ' ' + (r.subtitle || '')));
const currentField = (field: SearchField, text: string) =>
  searchState.field === field && inField(field) && document.hasFocus() && inputs[field].value.trim() === text;
const listedFull = (field: SearchField, text: string) =>
  !!ahead.listFor && ahead.listFor.field === field && ahead.listFor.text === text && ahead.listFor.full;
export function typeAhead(text: string, field: SearchField) {
  clearTimeout(ahead.timer);
  Object.assign(ahead, { text, field });
  const gap = performance.now() - ahead.keyAt;
  ahead.keyAt += gap;
  if (gap < 400) ahead.pause = Math.min(AHEAD_MAX_MS, Math.max(AHEAD_MS, gap * 1.3));
  let fitting = 0;
  if (ahead.listFor?.field === field && list.classList.contains('open')) {
    if (ahead.listFor.text === text) fitting = searchState.results.length;
    else if (fold(text).startsWith(fold(ahead.listFor.text))) {
      const words = wordsOf(text),
        was = wordsOf(ahead.listFor.text);
      fitting = searchState.results.filter((r) => fitsWords(r, words)).length;
      if (fitting) {
        searchState.results = searchState.results.filter((r) => fitsWords(r, words) || !fitsWords(r, was));
        ahead.listFor = { field, text, full: false };
        render();
      }
    }
  }
  if (searchKept(text, field) || !KANTE.available() || ahead.busy) return;
  const now = kanteAsks(remoteFor(text, field)).every(isKept) || (!fitting && ahead.asks < AHEAD_ASKS - 1);
  ahead.timer = setTimeout(askAhead, now ? 0 : ahead.pause);
}
export function typeAheadOff() {
  filled.field = null;
  clearTimeout(ahead.timer);
  Object.assign(ahead, { text: '', asks: 0, listFor: null });
}
async function askAhead() {
  const { text, field } = ahead;
  if (!currentField(field, text) || listedFull(field, text) || searchKept(text, field)) return;
  const remote = remoteFor(text, field),
    known = kanteAsks(remote).every(isKept);
  if (!known && ahead.asks >= AHEAD_ASKS) return;
  if (!known) ahead.asks++;
  ahead.busy = true;
  const rows = await searchKante(remote, true).catch(() => null);
  await Promise.allSettled(kanteAsks(remote).map((k) => answers.get(k)?.answer));
  ahead.busy = false;
  if (ahead.text !== text || ahead.field !== field)
    return void (ahead.timer = setTimeout(askAhead, Math.max(0, ahead.pause - (performance.now() - ahead.keyAt))));
  if (!rows?.length || !currentField(field, text) || listedFull(field, text)) return;
  if (PlaceSearch?.matchCategory(splitOpenNow(remoteOf(text))[0]) || asksKind(text)) return;
  Object.assign(searchState, {
    placeCategory: null,
    results: nudgeNearYou(text, rows, false, gpsOn() ? userLngLat : null),
    expanded: false,
    partial: false,
  });
  ahead.listFor = { field, text, full: false };
  render();
}
