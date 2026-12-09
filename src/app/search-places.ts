// ---- Places in the search (map-places/: all of Switzerland, the tiles loaded around where the search measures from):
//      a kind of place ("pharmacy", "wc", "apotheke", "closest toilet") lists the nearest ones; a name ("Migros",
//      "Amavita") lists the places called that, nearest first ----
import { map } from './map.ts';
import { gpsOn, userLngLat } from './location.ts';
import { KIND, inputs, isPlaceResult, list, parseResult, type LngLatFirst, type PlaceMatches, type SearchIcon, type SearchResult, type SwisstopoSearchAnswer, type TripField } from './search.ts';
import { render } from './search-pins.ts';
import { GROUP_BY_KEY, PLACES, PLACES_NEAR_KM, ensurePlacesNear, loadPlaces } from './map-places.ts';
import { fmtDist } from '../util.ts';
import { distKm, distM } from '../geo.ts';
import { searchState } from './state.ts';
import { PlaceSearch, splitOpenNow, wikidataImages, type PlaceBbox, type PlacePrediction, type PlaceSearchAnswer, type PlaceSearchResult } from '../places.ts';
import { openState } from '../opening-hours.ts';
import { KANTE } from '../engine.ts';
import { Mode, PlaceKind, coord, ll, placeInfo, type PlaceInfo } from '../kante-api.ts';
import { PLATFORMS, platformKey } from './platforms.ts';
import { MAP_LAYERS } from '../map-layers.ts';
import { nudgeNearYou } from './search-rank.ts';
export const fold = (s: string | number) => String(s).toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/ß/g, 'ss');
const stem = (w: string) => (w.length > 4 && w.endsWith('ies') ? w.slice(0, -3) + 'y'
  : w.length > 3 && w.endsWith('s') && !w.endsWith('ss') ? w.slice(0, -1) : w);
const wordsOf = (s: string) => fold(s).split(/[^a-z0-9]+/).filter(Boolean);
// "closest pharmacy", "nächste Apotheke", "toilet near me" → pharmacy, apotheke, toilet
const NEAR_WORDS = new Set(['closest', 'nearest', 'near', 'nearby', 'me', 'next', 'the', 'a', 'an', 'find', 'where', 'is',
  'around', 'here', 'my', 'nachste', 'nachster', 'nachstes', 'nachsten', 'in', 'der', 'die', 'das', 'nahe', 'wo', 'ist',
  'ein', 'eine', 'mir', 'bei', 'plus', 'proche', 'le', 'la']);
export const NEAR_PHRASE = /^(closest|nearest|next|n[aä]chste[rsn]?)\s+|\s+(near me|nearby|in der n[aä]he)$/gi;
// What the services are asked for a text: without "near me" and the like
const remoteOf = (text: string) => text.replace(NEAR_PHRASE, '').trim() || text;
const SEARCH_ALIASES = Object.fromEntries(Object.entries(MAP_LAYERS.SEARCH_ALIASES).map(([k, v]) => [stem(fold(k)), v]));
const NAMED_BY_PLACE = new Set(['Info stand / kiosk', 'Mobile recycling point', 'Recycling', 'Bike pump', 'Bike parking',
  'Disabled parking', 'Taxi rank', 'Car sharing', 'EV parking', 'Tactile paving', 'Acoustic crossing signal']);
interface PlaceSearchIndex {
  /** Per kind of place (PLACES.cats): the words of its label, and of its group's name. */
  cat: string[][];
  group: string[][];
  /** Per place (PLACES.items): its name, folded; '' when it has none. */
  names: string[];
  toilets: MapPlaceRow[];
  /** How many rows of PLACES.items it has taken in */
  rows: number;
}
let placeIndex: PlaceSearchIndex | null = null;
function placeSearchIndex() {
  if (!PLACES) return null;
  if (!placeIndex) {
    const labelWords = (s: string) => wordsOf(s).map(stem);
    placeIndex = {
      cat: PLACES.cats.map(([, , , label]) => labelWords(label)),
      group: PLACES.cats.map(([g]) => labelWords(GROUP_BY_KEY[g].label)),
      names: [], toilets: [], rows: 0,
    };
  }
  // the rows of the tiles loaded since (they are only ever appended, never renumbered)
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
  const [g, glyph, , label] = PLACES!.cats[row[2]];
  const group = GROUP_BY_KEY[g];
  const x = row[4] || {};
  const open = openState(x.h);
  return {
    // what the place card shows of it, without a request
    category: label,
    address: x.a || '',
    info: { openingHours: x.h, phone: x.p, website: x.u },
    openNow: open ? open.open : null,
    openText: open ? open.text : '',
    title: row[3] || label,
    // "Pharmacy · 120 m · Neuengasse 15": the street tells apart branches with the same name
    subtitle: [row[3] ? label : '', fmtDist(km * 1000), row[4] && row[4].a && /\d/.test(row[4].a.split(',')[0]) ? row[4].a.split(',')[0] : ''].filter(Boolean).join(' · '),
    kind: 'place',
    origin: 'place',
    distance: km * 1000,
    icon: { color: `var(--${group.color})`, fg: group.color === 'sun' ? '#344D77' : '', svg: `<path d="${MAP_LAYERS.GLYPHS[glyph]}"/>` },
    lngLat: [row[0], row[1]],
  };
}
// → { kinds: nearest places of the kind asked for, names: places whose name matches, toilets: a toilet was asked for }
// Where a search measures from: you, while the map shows where you are; the middle of the map once you have moved
// it somewhere else (looking for a Coop in another part of town)
export const searchOrigin = (): LngLat => (gpsOn() && map.getBounds().contains(userLngLat!) ? userLngLat! : map.getCenter().toArray());
// Only the tiles loaded count: search() loads those within 10 km of searchOrigin() (ensurePlacesNear) and in view.
// many: for "Search this area": up to 40 of each, of those in view (the list only needs the nearest few)
// Whether a text may ask for a kind of our own places (as searchPlaces() reads it, without looking at the places
// themselves: a word that is also a name, "coop", counts): quick enough for every key
let kindWords: Pick<PlaceSearchIndex, 'cat' | 'group'> | null = null;
export function asksKind(text: string) {
  // (the kinds' words only: placeSearchIndex() also takes in the names of the places loaded, which takes longer)
  if (!kindWords && PLACES) kindWords = { cat: PLACES.cats.map(([, , , label]) => wordsOf(label).map(stem)), group: PLACES.cats.map(([g]) => wordsOf(GROUP_BY_KEY[g].label).map(stem)) };
  const idx = kindWords;
  const plain = wordsOf(text).filter((w) => !NEAR_WORDS.has(w));
  if (!idx || !plain.length) return false;
  const tokens = plain.map(stem).flatMap((w) => (SEARCH_ALIASES[w] ? wordsOf(SEARCH_ALIASES[w]).map(stem) : [w]));
  const fits = (label: string[]) => tokens.every((t) => label.some((w) => w === t || (t.length >= 3 && w.startsWith(t))));
  return idx.cat.some((label, i) => fits(label) || fits(idx.group[i]));
}
export function searchPlaces(text: string, many?: boolean): PlaceMatches {
  const idx = placeSearchIndex();
  const plain = wordsOf(text).filter((w) => !NEAR_WORDS.has(w));
  if (!idx || !plain.length) return { kinds: [], names: [], toilets: false };
  const from = searchOrigin();
  const view = many ? map.getBounds() : null;
  const inArea = (r: MapPlaceRow) => !view || view.contains([r[0], r[1]]);
  const near = (rows: MapPlaceRow[], n: number) => rows.map((r): [MapPlaceRow, number] => [r, distKm(from, r)]).sort((a, b) => a[1] - b[1]).slice(0, n);

  // a kind of place: every word of the query (after aliases) starts a word of its label or of its group's name
  // ("health" → pharmacies, doctors, hospitals…)
  const tokens = plain.map(stem).flatMap((w) => (SEARCH_ALIASES[w] ? wordsOf(SEARCH_ALIASES[w]).map(stem) : [w]));
  const fits = (label: string[]) => tokens.every((t) => label.some((w) => w === t || (t.length >= 3 && w.startsWith(t))));
  let cats = idx.cat.map((label, i) => (fits(label) || fits(idx.group[i]) ? i : -1)).filter((i) => i >= 0);
  // A word that only starts a kind ("coop" → Cooperative) but is the whole name of places (Coop) asks for
  // those places: the kind needs a word of its own then ("cooperative")
  const whole = (label: string[]) => tokens.every((t) => label.some((w) => w === t));
  if (cats.length && !cats.some((i) => whole(idx.cat[i]) || whole(idx.group[i]))
    // (the names are folded already; a word of the name is in it too, which rules out most of them cheaply)
    && idx.names.some((name) => name && plain.every((w) => name.includes(w)) && plain.every((w) => name.split(/[^a-z0-9]+/).includes(w)))) cats = [];
  const catSet = new Set(cats);
  // "closest toilet" is asked by someone who needs one now: not the ones for customers, with a key or a permit,
  // or that may be locked. "customer toilet" still lists those for customers.
  const toilets = cats.length > 0 && cats.every((i) => PLACES!.cats[i][0] === 'toilets');
  const customerAsked = cats.length > 0 && cats.every((i) => PLACES!.cats[i][3] === 'Customer toilet');
  const forAll = (r: MapPlaceRow) => !(r[4] && r[4].k && r[4].k !== 'permissive' && PLACES!.cats[r[2]][0] === 'toilets')
    || (customerAsked && r[4].k === 'customers');
  // the nearest of a kind within 10 km (the tiles loaded around the search's origin), or those in view for "Search this area"
  const kinds = cats.length ? near(PLACES!.items.filter((r) => catSet.has(r[2]) && forAll(r) && inArea(r)), many ? 40 : 6)
    .filter(([, km]) => many || km <= 10) : [];

  // a name: every word appears in it. Stops and stations come from the swisstopo search instead, and some official
  // items are only named after where they stand ("Bahnhofplatz 1"), so they don't count as names.
  const names: [MapPlaceRow, number][] = [];
  if (plain.join('').length >= 3) {
    const shown = new Set(kinds.map(([r]) => r));
    // [row, km, 0 where its name starts with the first word]
    const rows: [MapPlaceRow, number, number][] = [];
    idx.names.forEach((name, i) => {
      const r = PLACES!.items[i];
      if (!name || shown.has(r) || catSet.has(r[2]) || !plain.every((w) => name.includes(w)) || !inArea(r)) return;
      const [g, , , label] = PLACES!.cats[r[2]];
      if (g === 'transit' || NAMED_BY_PLACE.has(label) || (r[4] && r[4].a && fold(r[4].a).startsWith(name))) return;
      rows.push([r, distKm(from, r), name.startsWith(plain[0]) ? 0 : 1]);
    });
    names.push(...rows.sort((a, b) => a[2] - b[2] || a[1] - b[1]).slice(0, many ? 40 : 5).map(([r, km]): [MapPlaceRow, number] => [r, km]));
  }
  return { kinds: kinds.map(([r, km]) => placeResult(r, km)), names: names.map(([r, km]) => placeResult(r, km)), toilets };
}

// The answers of swisstopo and the engine's search, kept for a while: typing back to a text searched before (a
// letter deleted, the field opened again) asks nothing (the request is the same, so is the answer). A request on
// its way is shared; one that failed is asked again.
const ANSWER_MS = 10 * 60 * 1000;
const answers = new Map<string, { at: number; answer: Promise<unknown> }>();
function kept<T>(key: string, ask: () => Promise<T>): Promise<T> {
  const k = answers.get(key);
  if (k && Date.now() - k.at < ANSWER_MS) return k.answer as Promise<T>;
  const answer = ask();
  if (answers.size >= 300) answers.delete(answers.keys().next().value!);
  answers.set(key, { at: Date.now(), answer });
  answer.catch(() => { if (answers.get(key)?.answer === answer) answers.delete(key); });
  return answer;
}
/** An answer kept for this request (on its way, or in). */
const isKept = (key: string) => { const k = answers.get(key); return !!k && Date.now() - k.at < ANSWER_MS; };
/** The answers for this text are kept (swisstopo's, and the engine's while it is up): searching it again asks
 *  nothing, so it need not wait for a pause in typing (trip-ends.ts). */
export function searchKept(text: string) {
  const remote = remoteOf(text);
  return isKept(swisstopoUrl(remote)) && (!KANTE.available() || kanteAsks(remote).every(isKept));
}
const swisstopoAnswer = (url: string) => kept(url, async (): Promise<SwisstopoSearchAnswer> => {
  const res = await fetch(url);
  if (!res.ok) answers.delete(url); // (read as before, but not kept)
  return res.json();
});

// Addresses, towns, postcodes, mountains, lakes: swisstopo
const swisstopoUrl = (text: string) => 'https://api3.geo.admin.ch/rest/services/api/SearchServer?' + new URLSearchParams({
    searchText: text,
    type: 'locations',
    origins: 'zipcode,gg25,gazetteer,address',
    sr: '4326',
    limit: '15',
    lang: (window.APP_LANG?.pick(['de', 'fr', 'it', 'rm', 'en']) ?? 'en'),
  });
async function searchSwisstopo(text: string): Promise<SearchResult[]> {
  const data = await swisstopoAnswer(swisstopoUrl(text));
  const seen = new Set<string>();
  return (data.results || []).map((r): SearchResult => ({
    ...parseResult(r.attrs),
    origin: r.attrs.origin,
    lngLat: [r.attrs.lon, r.attrs.lat],
  })).filter((r) => {
    const key = (r.title + '|' + r.subtitle).toLowerCase();
    if (!r.title || seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

// Stops and stations, streets and house numbers, places: the Kante engine's own search (kante/engine/crates/search),
// which knows every stop of the timetable and ranks them by how much is served there, reads "HB", "Bhf", "Genf",
// ae/oe/ue and one typo, and puts nearer ones first among equals. null while the engine is off or does not answer.
const MODE_WORD: Partial<Record<Mode, string>> = { [Mode.RAIL]: 'Train', [Mode.TRAM]: 'Tram', [Mode.BUS]: 'Bus', [Mode.METRO]: 'Metro',
  [Mode.BOAT]: 'Boat', [Mode.FUNICULAR]: 'Funicular', [Mode.CABLEWAY]: 'Cable car', [Mode.RACK]: 'Rack railway', [Mode.LIFT]: 'Lift' };
// The engine's icon for a place (cats::icon in kante/engine/crates/search) → the map's glyph and colour for that
// kind of place, and the kind of result it is
const ICON_PATH: Record<string, string> = {
  plane: 'M10.5 4.5a1.5 1.5 0 0 1 3 0V9l7.5 4.5v2L13.5 13v4.5l2 1.5v1.5L12 19.5l-3.5 1V19l2-1.5V13L3 15.5v-2L10.5 9z',
  castle: 'M4 21V8h3v2.5h2V8h2v2.5h2V8h2v2.5h2V8h3v13zM10 21v-3.5a2 2 0 0 1 4 0V21',
  scissors: 'M3.5 6a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M3.5 18a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M8 7.5L20 18M8 16.5L20 6',
  tent: 'M2.5 20h19M12 4L3.5 20M12 4l8.5 16M12 13l-3 7M12 13l3 7',
  mask: 'M4 5h16v7a8 8 0 0 1-16 0zM8.5 10h.01M15.5 10h.01M9 14.5a4 4 0 0 0 6 0',
  bread: 'M5 11a7 4.5 0 0 1 14 0v8H5zM9 9.5v3M12 9v3M15 9.5v3',
  eye: 'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM9.5 12a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0',
};
const ENGINE_ICON: Record<string, [glyph: string, color: 'navy' | 'rose' | 'sun' | 'tang', kind: SearchResult['kind']]> = {
  restaurant: ['fork', 'tang', 'food'], fast_food: ['fork', 'tang', 'food'], cafe: ['cup', 'tang', 'cafe'], bar: ['glass', 'rose', 'bar'],
  ice_cream: ['icecream', 'tang', 'cafe'], bakery: ['bread', 'tang', 'cafe'], grocery: ['cart', 'rose', 'shop'], mall: ['bag', 'rose', 'shop'],
  shop: ['bag', 'rose', 'shop'], hairdresser: ['scissors', 'rose', 'shop'], pharmacy: ['cross', 'tang', 'health'],
  hospital: ['hospital', 'tang', 'health'], doctor: ['cross', 'tang', 'health'], dentist: ['tooth', 'tang', 'health'],
  hotel: ['bed', 'rose', 'bed'], hut: ['shelter', 'rose', 'bed'], camping: ['tent', 'rose', 'bed'], museum: ['building', 'rose', 'building'],
  theatre: ['mask', 'rose', 'building'], zoo: ['tree', 'sun', 'other'], castle: ['castle', 'rose', 'building'], sight: ['star', 'rose', 'building'],
  viewpoint: ['eye', 'sun', 'other'], worship: ['worship', 'navy', 'building'], school: ['school', 'navy', 'building'],
  library: ['book', 'navy', 'building'], civic: ['building', 'navy', 'building'], police: ['shield', 'navy', 'building'],
  post: ['mail', 'navy', 'building'], bank: ['cash', 'sun', 'money'], parking: ['parking', 'navy', 'other'], car: ['car', 'rose', 'other'],
  bike: ['bike', 'rose', 'other'], taxi: ['car', 'rose', 'other'], airport: ['plane', 'navy', 'building'], info: ['info', 'navy', 'other'],
  sport: ['ball', 'sun', 'sport'], swim: ['swim', 'sun', 'sport'], park: ['tree', 'sun', 'other'], office: ['briefcase', 'navy', 'building'],
};
const NATURAL_ICON: Record<string, SearchResult['kind']> = { city: 'city', village: 'city', mountain: 'mountain', water: 'water', nature: 'nature' };
function engineIcon(icon: string | undefined): { icon?: SearchIcon; kind?: SearchResult['kind'] } {
  if (!icon) return {};
  if (NATURAL_ICON[icon]) return { kind: NATURAL_ICON[icon], icon: KIND[NATURAL_ICON[icon]] };
  const e = ENGINE_ICON[icon];
  if (!e) return {};
  const color = MAP_LAYERS.COLORS[e[1]];
  return { kind: e[2], icon: { color: color.css, fg: e[1] === 'sun' ? color.ink : '', svg: `<path d="${ICON_PATH[e[0]] || MAP_LAYERS.GLYPHS[e[0]]}"/>` } };
}
const POI_KIND: [RegExp, SearchResult['kind']][] = [[/pharm|hospital|doctor|clinic|dentist/i, 'health'], [/restaurant|fast food|food/i, 'food'],
  [/caf[eé]|bakery|ice cream/i, 'cafe'], [/bar|pub/i, 'bar'], [/shop|supermarket|store|market|kiosk/i, 'shop'], [/hotel|hostel|guest/i, 'bed'],
  [/atm|cash|bank/i, 'money'], [/toilet/i, 'toilet'], [/peak|summit|mountain|viewpoint/i, 'mountain'], [/park|forest|lake|nature/i, 'nature']];
// Words that say a stop is meant ("bus stop Zytglogge", "Haltestelle Rössliplatz", "arrêt Rieu"): the engine
// wants every word to be in the name, so they are left out, and its stops go first. ("Bahnhof", "gare", "Bhf",
// "HB" stay: the engine knows them as a town's station.)
const STOP_WORDS = /\b(bus ?stop|tram ?stop|train ?station|railway station|stop|station|bushaltestelle|tramhaltestelle|haltestelle|arr[eê]t|fermata)\b/giu;
// A platform or stop edge asked for at the end: "Bern Gleis 7", "lausanne voie 70", "Zytglogge Kante B", "bern 7"
// (bare: a number or a letter alone, which may also be a house number: then the text is searched as it is too)
const PLATFORM_WORDS = /^(.+?)[\s,]+(?:(?:train|tram|bus)\s+)?(?:gleis|gl\.?|track|platform|plattform|quai|voie|v\.|binario|bin\.|kante|perron|bay|steig)\s*(\d{1,2}[a-z]?|[a-z])$/iu;
const BARE_REF = /^(.{3,}?)[\s,]+(\d{1,2}|[a-z])$/iu;
const PLATFORM_MODE: Record<string, string> = { train: 'Train', tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
// What the engine is asked for a text: the text (without the words that say a stop is meant), and for a bare
// platform ("bern 7") the place alone too; each from where the search measures (to about 10 m)
function kanteParse(text: string) {
  const named = PLATFORM_WORDS.exec(text.trim()), bareRef = named ? null : BARE_REF.exec(text.trim());
  const plain = (named ? named[1] : text).replace(STOP_WORDS, ' ').replace(/\s+/g, ' ').trim();
  const stopAsked = !!plain && plain !== text.replace(/\s+/g, ' ').trim();
  const from = searchOrigin(), near: LngLat = [+from[0].toFixed(4), +from[1].toFixed(4)];
  return { named, bareRef, platform: named || bareRef, stopAsked, near, qs: [stopAsked ? plain : text, ...(bareRef ? [bareRef[1]] : [])] };
}
const kanteKey = (q: string, near: LngLat) => `kante|${q}|${near}`;
const kanteAsks = (text: string) => { const { qs, near } = kanteParse(text); return qs.map((q) => kanteKey(q, near)); };
/** quiet: asked ahead, while you type (typeAhead()): its failure does not mark the engine down. */
export async function searchKante(text: string, quiet = false): Promise<SearchResult[] | null> {
  if (!KANTE.available()) return null;
  const { bareRef, platform, stopAsked, near, qs } = kanteParse(text);
  const from = searchOrigin();
  const ask = (q: string) => kept(kanteKey(q, near), () => KANTE.search({ q, near: coord(near), limit: 10 }, { quiet })).then((r) => r.results);
  const slow = new Promise<null>((ok) => setTimeout(() => ok(null), 1500)); // a slow engine does not hold up the list
  const [res, stopRes] = await Promise.race([Promise.all([
    ask(qs[0]),
    bareRef ? ask(qs[1]) : Promise.resolve(null), // "bern 7": Bern's platform 7, or a house number 7
  ]), slow]) || [null, null];
  if (!res) return null;
  const results = stopAsked ? [...res.filter((p) => p.kind === PlaceKind.STATION), ...res.filter((p) => p.kind !== PlaceKind.STATION)] : res;
  // the platform of the first stop found that has one of that name
  const platforms: SearchResult[] = [];
  if (platform) {
    const key = platformKey(platform[2]);
    for (const p of (stopRes || results).filter((x) => x.kind === PlaceKind.STATION).slice(0, 2)) {
      const st = PLATFORMS.get(KANTE.uicOf(p.id) || '');
      const e = st && st.edges.find((x) => x.key === key);
      if (!st || !e) continue;
      const km = distKm(from, e.ll);
      platforms.push({ title: `${st.name}, platform ${e.ref}`, subtitle: [PLATFORM_MODE[st.mode] || 'Stop', fmtDist(km * 1000)].join(' · '),
        kind: 'station', origin: 'kante', lngLat: e.ll, distance: km * 1000 });
      break;
    }
  }
  return [...platforms, ...results.map((p): SearchResult => {
    const dist = p.distM != null ? fmtDist(p.distM) : '';
    const base = { title: p.name, origin: 'kante' as const, lngLat: ll(p.pos), distance: p.distM ?? null, kanteId: p.id };
    if (p.kind === PlaceKind.STATION) {
      const modes = [...new Set((p.modes || []).map((m) => MODE_WORD[m]).filter(Boolean))];
      return { ...base, kind: 'station', subtitle: [modes.join(', ') || 'Stop', dist].filter(Boolean).join(' · ') };
    }
    if (p.kind === PlaceKind.ADDRESS) return { ...base, kind: 'address', subtitle: p.detail || '' };
    // a place: "Restaurant · Spitalgasse 4, Bern" → "Restaurant · Italian · 120 m · Spitalgasse 4, Bern", with the
    // icon of its kind and the photo OpenStreetMap links (or, later, Wikidata's: fillPhotos)
    const [what, ...where] = (p.detail || '').split(' · ');
    const known = engineIcon(p.icon);
    const kind = known.kind || (POI_KIND.find(([re]) => re.test(what)) || [null, 'other'])[1];
    const info: PlaceInfo = placeInfo(p.info) || {};
    // what it serves: its first cuisine, else "Vegan" / "Vegetarian" for a place that serves nothing else; not when
    // that is what it is anyway (an ice cream parlour serving ice cream)
    const dish = (info.cuisine || '').split(', ')[0] || (info.diet === 'Vegan' || info.diet === 'Vegetarian' ? info.diet : '');
    const serves = fold(dish) === fold(what) ? '' : dish;
    const open = openState(info.openingHours);
    return { ...base, kind, icon: known.icon, info: placeInfo(p.info), photo: info.image || undefined,
      category: [what, serves].filter(Boolean).join(', '), address: where.join(' · '), openNow: open ? open.open : null, openText: open ? open.text : '',
      subtitle: [what, serves, dist, where.join(' · ')].filter(Boolean).join(' · ') };
  })];
}

// Photos for the engine's places that OpenStreetMap only links to Wikidata: the place's own photo, else its brand's
// logo (a Migros, a Coop). Fills `photo` in place; true when it found any.
async function fillPhotos(results: SearchResult[] | null): Promise<boolean> {
  const want = (results || []).filter((r) => !r.photo && r.info && (r.info.wikidata || r.info.brandWikidata)).slice(0, 12);
  if (!want.length) return false;
  const pics = await wikidataImages(want.flatMap((r): [string, 'P18' | 'P154'][] =>
    [...(r.info!.wikidata ? [[r.info!.wikidata, 'P18'] as [string, 'P18']] : []), ...(r.info!.brandWikidata ? [[r.info!.brandWikidata, 'P154'] as [string, 'P154']] : [])]));
  let any = false;
  for (const r of want) {
    const own = r.info!.wikidata && pics.get(`${r.info!.wikidata}:P18`);
    const logo = r.info!.brandWikidata && pics.get(`${r.info!.brandWikidata}:P154`);
    if (own) { r.photo = own; any = true; } else if (logo) { r.photo = logo; r.photoIsLogo = true; any = true; }
  }
  return any;
}

// Restaurants, shops, cafés, … anything with a name, all over Switzerland (places.ts: OpenStreetMap, or Google
// with a key): around the part of the map in view, with distances from you (or from the middle of the map once it
// shows somewhere else). bbox [west, south, east, north]: only places inside it ("Search this area").
// google: false asks OpenStreetMap only, even with a Google key (typing: Google's predictions are cheaper, suggest()).
export function searchPlacesOnline(text: string, bbox?: PlaceBbox, google = true): Promise<PlaceSearchAnswer | null> {
  if (!PlaceSearch) return Promise.resolve(null);
  const center = map.getCenter().toArray();
  const corner = map.getBounds().getNorthEast().toArray();
  const viewKm = Math.hypot((corner[0] - center[0]) * 76, (corner[1] - center[1]) * 111); // km at Swiss latitudes
  const radiusKm = Math.min(Math.max(viewKm, 1), 10);
  const timeout = new Promise<never>((_, fail) => setTimeout(() => fail(new Error('timeout')), 4000));
  return Promise.race([PlaceSearch.search(text, { center, origin: searchOrigin(), radiusKm, bbox, google }), timeout]);
}

// Google's predictions while typing: one that is a row of the list already (the same name, about as far away) gives
// that row its Google id (its card then shows Google's details); the others are listed after the rows.
function attachPredictions(results: SearchResult[], predictions: PlacePrediction[]): PlacePrediction[] {
  const rest: PlacePrediction[] = [];
  for (const p of predictions) {
    const t = fold(p.title);
    const twins = results.filter((r) => {
      if (!isPlaceResult(r) || (r.googleId && r.googleId !== p.placeId)) return false;
      const n = fold(r.title);
      return (n === t || (Math.min(n.length, t.length) >= 4 && (n.startsWith(t) || t.startsWith(n))))
        && p.distance != null && r.distance != null && Math.abs(p.distance - r.distance) < 100;
    });
    // only when it can be no other row: two branches of the same name about as far away are not told apart
    // (the card then checks that Google's point is the row's: place-sheet.ts)
    const sameName = results.filter((r) => isPlaceResult(r) && fold(r.title) === fold(twins[0] ? twins[0].title : '')).length;
    if (twins.length === 1 && sameName <= 1) twins[0].googleId = p.placeId;
    else rest.push(p);
  }
  return rest.slice(0, 5);
}

const nearM = (a: LngLatFirst, b: LngLatFirst, m: number) => distM(a, b) < m;

// The same thing from two sources: the same name at the same spot, or the same address
const sameAs = (a: SearchResult, b: SearchResult) => (fold(a.title) === fold(b.title) && nearM(a.lngLat, b.lngLat, 200))
  || (a.kind === 'address' && b.kind === 'address' && nearM(a.lngLat, b.lngLat, 30));

// One list from the sources: the engine's search (Kante), our own places (map-places.js), places online
// (places.ts), swisstopo. The engine's list leads, ranked as it ranks it, except for a kind of place ("pharmacy",
// "toilet"), where the nearest of that kind lead; what another source has as well is left out of the others.
export function combineResults(text: string, swiss: SearchResult[] | null, online: PlaceSearchAnswer | null, local: PlaceMatches,
  kante: SearchResult[] | null = null): SearchResult[] {
  const rest = combineOthers(text, swiss, online, local);
  if (!kante || !kante.length) return rest;
  // a Google place the engine has too: the engine's row is kept, with Google's id (its card shows Google's details)
  for (const r of rest) {
    if (r.source !== 'google' || !r.id) continue;
    const twin = kante.find((k) => sameAs(k, r));
    if (twin && !twin.googleId) twin.googleId = r.id.slice(7);
  }
  const kindAsked = local.kinds.length > 0 || !!searchState.placeCategory;
  if (kindAsked) {
    // the places of that kind from all sources, nearest first; then the rest. A place found online (Photon,
    // Google) that the engine has too keeps the engine's row, which has its cuisine, icon and photo.
    const kept = rest.filter((r) => !(r.source && kante.some((k) => sameAs(k, r))));
    const fresh = kante.filter((k) => !kept.some((r) => sameAs(k, r)));
    const isPlace = (r: SearchResult) => isPlaceResult(r) && r.distance != null;
    const near = [...kept.filter((r) => r.origin === 'place'), ...fresh.filter(isPlace)]
      .sort((a, b) => (a.distance ?? Infinity) - (b.distance ?? Infinity));
    return [...near, ...kept.filter((r) => r.origin !== 'place'), ...fresh.filter((k) => !isPlace(k))];
  }
  return [...kante, ...rest.filter((r) => !kante.some((k) => sameAs(k, r)))];
}

// The others, as the page had them before the engine's search: our own places, places online, swisstopo
function combineOthers(text: string, swiss: SearchResult[] | null, online: PlaceSearchAnswer | null, local: PlaceMatches): SearchResult[] {
  const { kinds, names } = local;
  const bern = [...kinds, ...names];
  // a place in both our own data (map-places/) and online keeps our entry
  // Toilets: ours cover Switzerland and know which are for customers only or locked, so an online toilet that
  // is one of ours (within 50 m) is left out, whatever it is called there. The others (Liechtenstein, a new one)
  // stay, and are listed with ours by distance.
  const ownToilet = (p: PlaceSearchResult) => local.toilets && placeSearchIndex()!.toilets.some((r) => nearM(r, p.lngLat, 50));
  const found = (online ? online.results : [])
    .filter((p) => !ownToilet(p) && !bern.some((b) => fold(b.title) === fold(p.title) && nearM(b.lngLat, p.lngLat, 150)));
  const byDistance = local.toilets && !!online && online.category === 'Toilets' && found.every((p) => p.distance != null);
  // A name ("Coop", "Migros"): ours and those found online are the same kind of match, so all of them nearest first
  const namesByDistance = !kinds.length && names.length > 0 && found.every((p) => p.distance != null);
  const places: SearchResult[] = byDistance ? [...[...kinds, ...found].sort((a, b) => a.distance! - b.distance!), ...names]
    : namesByDistance ? [...found, ...names].sort((a, b) => a.distance! - b.distance!)
    : [...kinds, ...found, ...names];
  // a place swisstopo also knows keeps the place (it has the category and the distance)
  const s = (swiss || []).filter((r) => !places.some((p) => fold(p.title) === fold(r.title) && nearM(p.lngLat, r.lngLat, 150)));
  searchState.placeCategory = (online && online.category) || null;
  // Places first for "restaurant", "Migros", "Einstein Kaffee"; swisstopo first for "Bern", "3011", "Kramgasse 1":
  // whichever top result has more of the typed words in its name, swisstopo on a tie if its name is the query
  const qw = wordsOf(text);
  const matched = (r: SearchResult | undefined) => {
    if (!r) return 0;
    const tw = wordsOf(r.title);
    return qw.filter((w) => tw.some((t) => t.startsWith(w) || (t.length >= 3 && w.startsWith(t)))).length / (qw.length || 1);
  };
  const pm = matched(places[0]), sm = matched(s[0]);
  const placesFirst = kinds.length > 0 || !!searchState.placeCategory || (!/\d/.test(text) && places.length > 0
    && (pm > sm || (pm === sm && pm > 0 && fold(s[0] ? s[0].title : '') !== fold(text))));
  return placesFirst ? [...places, ...s] : [...s, ...places];
}

// How long each source of places online took to answer for the last search, ms: OpenStreetMap (Photon) and
// Google's predictions, each on its own (a failure: as long as it took to fail; an answer to a search a newer one has
// replaced does not count). The list waits up to ONLINE_WAIT for them before it opens, so that they are in it from
// the start, but only for a source whose last answer came within that: a slower one would most likely not come in
// time either, and its places join the list when they come, as they do after the wait. One quick answer, and it is
// waited for again.
const ONLINE_WAIT = 250;
const onlineMs = { osm: 0, google: 0 };
function timeOnline<T>(source: keyof typeof onlineMs, req: Promise<T>, id: number): Promise<T> {
  const t0 = performance.now();
  const note = () => { if (id === searchState.reqId) onlineMs[source] = performance.now() - t0; };
  req.then(note, note);
  return req;
}

export async function search(text: string) {
  const id = ++searchState.reqId, field = searchState.field;
  aheadDone();
  searchState.last = { field, text };
  const remoteText = remoteOf(text);
  let online: PlaceSearchAnswer | null = null;
  let onlineDone = false;
  // while typing, places online come from OpenStreetMap (free); with a Google key, Google's predictions join them
  const onlineReq = timeOnline('osm', searchPlacesOnline(remoteText, undefined, false), id).catch(() => null).then((v) => { online = v; onlineDone = true; });
  const google = !!PlaceSearch && PlaceSearch.source === 'google';
  let predictions: PlacePrediction[] = [];
  let predictionsDone = !google;
  const predictionsReq = google ? timeOnline('google', PlaceSearch.suggest(remoteText, { center: map.getCenter().toArray(), origin: searchOrigin() }), id)
    .catch(() => []).then((v) => { predictions = v; predictionsDone = true; }) : Promise.resolve();
  // the places around where it measures from (usually loaded already): they join the list when they are there, so a
  // slow tile never holds up the stops and addresses. All asked for at once, the nearest first (they join the list
  // first): those within 10 km and those in view (up to 15 km from its middle: a name is found however far away it is).
  let placesReady = false, nearReady = false;
  const origin = searchOrigin();
  const nearReq = ensurePlacesNear(origin, PLACES_NEAR_KM).catch(() => false).then(() => { nearReady = true; });
  const placesReq = Promise.all([ensurePlacesNear(origin, 10), loadPlaces()]).catch(() => false).then(() => { placesReady = true; });
  let swiss: SearchResult[] | null = null;
  let swissDone = false;
  const swissReq = searchSwisstopo(remoteText).catch(() => null).then((v) => { swiss = v; swissDone = true; });
  const kante = await searchKante(remoteText).catch(() => null);
  if (!placesReady) await Promise.race([placesReq, new Promise((ok) => setTimeout(ok, 300))]);
  if (id !== searchState.reqId) return; // a newer query is in flight
  let local = searchPlaces(text);
  const localHasNear = nearReady; // the list's first places include the nearest: no update for them alone
  // The engine's rows lead the list (combineResults()), so with them it opens without waiting for swisstopo, and
  // shows the engine's rows alone until swisstopo has answered (show()); the others then join below them. Without
  // the engine's rows, or when a kind of place is asked for (by our own places, or by the word: its places lead,
  // from whichever source), swisstopo is waited for as before.
  const kindWord = !!PlaceSearch && !!PlaceSearch.matchCategory(splitOpenNow(remoteText)[0]);
  if (!swissDone && !(kante && kante.length && !local.kinds.length && !kindWord)) {
    await swissReq;
    if (id !== searchState.reqId) return;
  }
  // draw: false updates the results without opening the list again
  const show = (final: boolean, draw = true) => {
    if (field !== searchState.field) return; // the other field has been picked meanwhile
    // typed on meanwhile (the list follows the keys: typeAhead()), or the field shows a pick: not this text's list
    const input = inputs[field];
    if (input.value.trim() !== text) return;
    if (!swissDone) {
      // (opened on the engine's rows: those alone until swisstopo is in, so that the others only join below them)
      searchState.placeCategory = null;
      searchState.results = nudgeNearYou(text, kante || [], false, gpsOn() ? userLngLat : null);
    } else {
      const combined = combineResults(text, swiss, online, local, kante);
      // a small pull towards what is near you (search-rank.ts); a kind of place is listed nearest first already
      searchState.results = nudgeNearYou(text, combined, local.kinds.length > 0 || !!searchState.placeCategory, gpsOn() ? userLngLat : null);
    }
    searchState.predictions = attachPredictions(searchState.results, predictions);
    // a list closed meanwhile (Back, Escape, a tap on the map: the field lost the focus; another app came to the front;
    // the field went back to the place it stands for) is not opened again. The results still update, so Enter and
    // the field focused again have them.
    if (!draw || document.activeElement !== input || !document.hasFocus()) return;
    // (our own places still on their way: not "No results" yet)
    render(!final || !placesReady ? 'Searching…' : swiss || online || kante || predictions.length ? 'No results' : 'Search unavailable');
    listFor = { field, text, full: true };
  };
  const allIn = () => onlineDone && predictionsDone && swissDone;
  // Addresses and our own places at once; places from the web join the list when they arrive, so a slow
  // answer from one source never holds up the others
  const web = Promise.all([onlineReq, predictionsReq]);
  const waitFor = [!onlineDone && onlineMs.osm <= ONLINE_WAIT ? onlineReq : null, !predictionsDone && onlineMs.google <= ONLINE_WAIT ? predictionsReq : null]
    .filter((p) => p != null);
  if (waitFor.length) {
    const inTime = await Promise.race([Promise.all(waitFor).then(() => true), new Promise<false>((ok) => setTimeout(() => ok(false), ONLINE_WAIT))]);
    if (id !== searchState.reqId) return;
    // (still on its way: slower than the wait, whenever it comes)
    if (!inTime) {
      if (!onlineDone) onlineMs.osm = Math.max(onlineMs.osm, ONLINE_WAIT + 1);
      if (!predictionsDone) onlineMs.google = Math.max(onlineMs.google, ONLINE_WAIT + 1);
    }
  }
  if (id !== searchState.reqId) return;
  searchState.expanded = false;
  show(allIn());
  // Photos from Wikidata join the engine's rows when they arrive (the rows are the same objects), while this
  // search's list is still open: not over the map once a result is picked or the places are on the map
  fillPhotos(kante).then((found) => {
    if (found && id === searchState.reqId && field === searchState.field && list.classList.contains('open')
      && inputs[field].value.trim() === text && searchState.results.some((r) => kante!.includes(r))) render();
  }).catch(() => {});
  // our own places, once their tiles are there: into the list while it is still open for this search (a list closed
  // meanwhile, by a pick or a drag of the map, is not opened again). search() ends only then, so Enter has them.
  // The nearest ones first, when they are there before the rest.
  if (!localHasNear) {
    nearReq.then(() => {
      if (id !== searchState.reqId || placesReady) return;
      local = searchPlaces(text);
      show(false, list.classList.contains('open'));
    });
  }
  const late = placesReady ? null : placesReq.then(() => {
    if (id !== searchState.reqId) return;
    local = searchPlaces(text);
    show(allIn(), list.classList.contains('open'));
  });
  // swisstopo and the places online, each into the list when it comes
  const more = [swissDone ? null : swissReq, onlineDone && predictionsDone ? null : web].filter((p) => p != null).map((p) => p.then(() => {
    if (id === searchState.reqId && (!late || placesReady)) show(allIn());
  }));
  await Promise.all(more);
  if (late) await late;
}

// ---- Type-ahead: the engine while you type ----
// The engine is our own server and answers in well under 100 ms, so it is asked as you type, not only after the
// pause in typing that search() waits for (swisstopo and the places online keep that pause). Each key first narrows
// the rows listed to those that still fit the longer text. The engine is asked at once when nothing is listed yet,
// and after a short pause for the text typed last: a little longer than you take between two keys (AHEAD_MS for a
// quick typist, at most AHEAD_MAX_MS, shorter than search()'s pause). One request at a time, the latest text when it
// is back, and at most AHEAD_ASKS of them while you type on (until search() runs after its pause; the first at once,
// the last after the pause): typing at any pace asks the engine a few times more than search() alone would, not once
// a key. A text whose answer is kept asks nothing and is listed at once. The engine's rows are listed as soon as they
// are in, as search() lists them until swisstopo has answered; search() then adds the others below them.
const AHEAD_MS = 120, AHEAD_MAX_MS = 160, AHEAD_ASKS = 2;
let aheadText = '', aheadField: TripField = 'to', aheadBusy = false, aheadTimer: ReturnType<typeof setTimeout> | undefined, keyAt = 0;
let aheadPause = AHEAD_MS;
let aheadAsks = 0;
/** The text the rows listed were found for, in which field; `full`: by search() (all the sources). */
let listFor: { field: TripField; text: string; full: boolean } | null = null;

// A row still fits a longer text when every word of the text begins a word of its name or of its grey line
function fits(r: { title: string; subtitle?: string }, words: string[]) {
  const own = wordsOf(r.title + ' ' + (r.subtitle || ''));
  return words.every((w) => own.some((o) => o.startsWith(w)));
}
// The field still shows this text, and has the focus
const current = (field: TripField, text: string) => searchState.field === field && document.activeElement === inputs[field]
  && document.hasFocus() && inputs[field].value.trim() === text;
const listedFull = (field: TripField, text: string) => !!listFor && listFor.field === field && listFor.text === text && listFor.full;

/** A key in a search field (a text of 2 letters or more): the rows listed narrowed to it, and the engine asked. */
export function typeAhead(text: string, field: TripField) {
  clearTimeout(aheadTimer);
  aheadText = text;
  aheadField = field;
  const gap = performance.now() - keyAt;
  keyAt += gap;
  if (gap < 400) aheadPause = Math.min(AHEAD_MAX_MS, Math.max(AHEAD_MS, gap * 1.3)); // (the pace of this word)
  // the rows listed for a shorter text, those that still fit (none fit: the list stays as it is). A row that did
  // not fit the shorter text either was found by a typo or another name ("Genf" for Genève): it stays.
  let fitting = 0;
  if (listFor && listFor.field === field && list.classList.contains('open')) {
    if (listFor.text === text) fitting = searchState.results.length;
    else if (fold(text).startsWith(fold(listFor.text))) {
      const words = wordsOf(text), was = wordsOf(listFor.text);
      const stays = (r: { title: string; subtitle?: string }) => fits(r, words) || !fits(r, was);
      fitting = searchState.results.filter((r) => fits(r, words)).length;
      if (fitting) {
        searchState.results = searchState.results.filter(stays);
        searchState.predictions = searchState.predictions.filter(stays);
        listFor = { field, text, full: false };
        render();
      }
    }
  }
  // a text whose answers are all kept (back to it by Backspace): search() lists the whole list after a short pause
  // (trip-ends.ts), not the engine's rows before it
  if (searchKept(text)) return;
  if (!KANTE.available() || aheadBusy) return; // (asked when the answer on its way is back)
  // (at once: a kept answer, which asks nothing; or nothing listed, while that leaves an ask for the pause)
  const now = kanteAsks(remoteOf(text)).every(isKept) || (!fitting && aheadAsks < AHEAD_ASKS - 1);
  aheadTimer = setTimeout(askAhead, now ? 0 : aheadPause);
}
/** search() has run: the next keys may ask the engine again. */
const aheadDone = () => { aheadAsks = 0; };
/** The field cleared, a text too short to search, or a row picked: the next text typed starts afresh (no request
 *  of this one to come, none counted, no list it narrows). */
export function typeAheadOff() {
  clearTimeout(aheadTimer);
  aheadText = '';
  aheadAsks = 0;
  listFor = null;
}
async function askAhead() {
  const text = aheadText, field = aheadField;
  if (!current(field, text) || listedFull(field, text) || searchKept(text)) return;
  const known = kanteAsks(remoteOf(text)).every(isKept);
  if (!known && aheadAsks >= AHEAD_ASKS) return; // search() asks it after its pause
  if (!known) aheadAsks++;
  aheadBusy = true;
  const rows = await searchKante(remoteOf(text), true).catch(() => null);
  // (a slow engine: searchKante() gives up after 1.5 s, the request runs on until its own timeout; one at a time
  // means until it has settled)
  await Promise.allSettled(kanteAsks(remoteOf(text)).map((k) => answers.get(k)?.answer));
  aheadBusy = false;
  // typed on meanwhile: the newer text, after what is left of its pause
  if (aheadText !== text || aheadField !== field) {
    aheadTimer = setTimeout(askAhead, Math.max(0, aheadPause - (performance.now() - keyAt)));
    return;
  }
  if (!rows || !rows.length || !current(field, text) || listedFull(field, text)) return;
  // a kind of place ("pharmacy"): its places lead the list, from every source, so it waits for search()
  if ((PlaceSearch && PlaceSearch.matchCategory(splitOpenNow(remoteOf(text))[0])) || asksKind(text)) return;
  searchState.placeCategory = null;
  searchState.results = nudgeNearYou(text, rows, false, gpsOn() ? userLngLat : null);
  searchState.predictions = searchState.predictions.filter((p) => fits(p, wordsOf(text)));
  searchState.expanded = false;
  listFor = { field, text, full: false };
  render();
}
