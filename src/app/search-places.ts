// ---- Places in the search (map-places/: all of Switzerland, the tiles loaded around where the search measures from):
//      a kind of place ("pharmacy", "wc", "apotheke", "closest toilet") lists the nearest ones; a name ("Migros",
//      "Amavita") lists the places called that, nearest first ----
import { map } from './map.ts';
import { gpsOn, userLngLat } from './location.ts';
import { KIND, inputs, isPlaceResult, list, parseResult, type LngLatFirst, type PlaceMatches, type SearchField, type SearchIcon, type SearchResult, type SwisstopoSearchAnswer, type TripField } from './search.ts';
import { filled, render } from './search-pins.ts';
import { onStreet, withPlace } from './search-fill.ts';
import { GROUP_BY_KEY, PLACES, PLACES_NEAR_KM, ensurePlacesNear, loadPlaces } from './map-places.ts';
import { fmtDist } from '../util.ts';
import { distKm, distM } from '../geo.ts';
import { searchState } from './state.ts';
import { PlaceSearch, nearKey, picturesInEngine, splitOpenNow, wikidataImages, type PlaceBbox, type PlaceSearchAnswer, type PlaceSearchResult } from '../places.ts';
import { openState } from '../opening-hours.ts';
import { KANTE } from '../engine.ts';
import { Mode, PlaceKind, coord, ll, placeInfo, type PlaceInfo } from '../kante-api.ts';
import { PLATFORMS, platformKey } from './platforms.ts';
import { MAP_LAYERS } from '../map-layers.ts';
import { nudgeNearYou, onceEach } from './search-rank.ts';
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
// Where a search measures from: looking for where to go from a start that is set and on the map, that start (a
// pharmacy is "620 m" from where the trip starts, not from the middle of the map); else you,
// while the map shows where you are; the middle of the map once you have moved it somewhere else (looking for a Coop
// in another part of town)
export const searchOrigin = (): LngLat => {
  const start = searchState.field === 'to' ? searchState.tripStart : null, bounds = map.getBounds();
  if (start && bounds.contains(start.lngLat)) return start.lngLat;
  return gpsOn() && bounds.contains(userLngLat!) ? userLngLat! : map.getCenter().toArray();
};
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
  // A kind named by exactly the words typed ("parking": Parking) leaves out the kinds of it the map shows only close
  // up (rank 5: bike parking, EV parking, disabled parking, so many and so near that no car park was listed), unless
  // their own words are typed ("bike parking"). "charging" (EV charging), "recycling", "toilet": no larger kind, all kept.
  const typed = (label: string[]) => label.every((w) => tokens.includes(w));
  if (cats.some((i) => PLACES!.cats[i][2] < 5 && idx.cat[i].length === new Set(tokens).size && typed(idx.cat[i]))) {
    cats = cats.filter((i) => PLACES!.cats[i][2] < 5 || typed(idx.cat[i]));
  }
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
/** What is asked for `text` typed in `field`: a house number after a street ↖ filled from an address, with that
 *  address's town (search-fill.ts withPlace()); the engine ahead of the pause and the kept answers ask the same. */
const remoteFor = (text: string, field: SearchField) => (filled.field === field && onStreet(text, filled.street)
  ? withPlace(remoteOf(text), filled.street, filled.place) : remoteOf(text));
/** An answer kept for this request (on its way, or in). */
const isKept = (key: string) => { const k = answers.get(key); return !!k && Date.now() - k.at < ANSWER_MS; };
/** The answers for this text are kept (swisstopo's, and the engine's while it is up): searching it again asks
 *  nothing, so it need not wait for a pause in typing (trip-ends.ts). */
export function searchKept(text: string, field = searchState.field) {
  const remote = remoteFor(text, field);
  return (swisstopoInEngine() || isKept(swisstopoUrl(remote))) && (!KANTE.available() || kanteAsks(remote).every(isKept));
}
/** The engine's search has what swisstopo's has (its index read the building address register, the directory of
 *  localities and postcodes, and swissNAMES3D: GetMeta's "search-register" and "search-names"), so swisstopo is only
 *  asked when the engine does not answer. */
const swisstopoInEngine = () => KANTE.available() && KANTE.has('search-register') && KANTE.has('search-names');
const swisstopoAnswer = (url: string) => kept(url, async (): Promise<SwisstopoSearchAnswer> => {
  const res = await fetch(url);
  if (!res.ok) answers.delete(url); // (read as before, but not kept)
  return res.json();
});

// Addresses, towns, postcodes, mountains, lakes: swisstopo, for an engine without them (swisstopoInEngine())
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
  const results = onceEach(stopAsked ? [...res.filter((p) => p.kind === PlaceKind.STATION), ...res.filter((p) => p.kind !== PlaceKind.STATION)] : res);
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
    // a postcode (the directory of localities, "3011 · Bern"): a postcode, as swisstopo's are, not a place to go to
    if (p.category === 'Postcode' || what === 'Postcode') return { ...base, kind: 'postcode', subtitle: [`Postcode ${p.name}`, ...where].join(' · ') };
    const known = engineIcon(p.icon);
    const kind = known.kind || (POI_KIND.find(([re]) => re.test(what)) || [null, 'other'])[1];
    const info: PlaceInfo = placeInfo(p.info) || {};
    // what it serves: its first cuisine, else "Vegan" / "Vegetarian" for a place that serves nothing else; not when
    // that is what it is anyway (an ice cream parlour serving ice cream)
    const dish = (info.cuisine || '').split(', ')[0] || (info.diet === 'Vegan' || info.diet === 'Vegetarian' ? info.diet : '');
    const serves = fold(dish) === fold(what) ? '' : dish;
    const open = openState(info.openingHours);
    // its photo, else its brand's logo (the engine's pictures from Wikidata; for an engine without them: fillPhotos())
    return { ...base, kind, icon: known.icon, info: placeInfo(p.info), prominence: p.prominence, photo: info.image || info.logo || undefined, photoIsLogo: !info.image && !!info.logo,
      category: [what, serves].filter(Boolean).join(', '), address: where.join(' · '), openNow: open ? open.open : null, openText: open ? open.text : '',
      subtitle: [what, serves, dist, where.join(' · ')].filter(Boolean).join(' · ') };
  })];
}

// Photos for the engine's places that OpenStreetMap only links to Wikidata: the place's own photo, else its brand's
// logo (a Migros, a Coop). Fills `photo` in place; true when it found any. Not for an engine that looked them all up
// when its data was built ("search-pictures": picturesInEngine()): what it has not is not on Wikidata either.
async function fillPhotos(results: SearchResult[] | null): Promise<boolean> {
  if (picturesInEngine()) return false;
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

// Restaurants, shops, cafés, … anything with a name, all over Switzerland (places.ts: OpenStreetMap): around the
// part of the map in view, with distances from you (or from the middle of the map once it shows somewhere else).
// bbox [west, south, east, north]: only places inside it ("Search this area").
export function searchPlacesOnline(text: string, bbox?: PlaceBbox): Promise<PlaceSearchAnswer | null> {
  if (!PlaceSearch) return Promise.resolve(null);
  const center = map.getCenter().toArray();
  const corner = map.getBounds().getNorthEast().toArray();
  const viewKm = Math.hypot((corner[0] - center[0]) * 76, (corner[1] - center[1]) * 111); // km at Swiss latitudes
  const radiusKm = Math.min(Math.max(viewKm, 1), 10);
  const timeout = new Promise<never>((_, fail) => setTimeout(() => fail(new Error('timeout')), 4000));
  return Promise.race([PlaceSearch.search(text, { center, origin: searchOrigin(), radiusKm, bbox }), timeout]);
}

const nearM = (a: LngLatFirst, b: LngLatFirst, m: number) => distM(a, b) < m;

// A kind of place is listed nearest first; a well-known one (the engine's prominence over FAME_FROM) counts as nearer,
// each FAME_HALF points halving its distance: "zoo" lists Zoo Zürich (86, 2.8 km) before an aviary (72, 1.7 km), and
// "museum" the Landesmuseum first. The pharmacies, supermarkets' branches and toilets the engine knows are under it
// or near it, so their nearest still lead (measured in Zürich: pharmacies 38–47, zoos 33–88, museums 64–95).
const FAME_FROM = 50, FAME_HALF = 15;
const fameKey = (r: SearchResult, prominence: number | undefined) => nearKey(r) * 2 ** (-Math.max(0, (prominence ?? 0) - FAME_FROM) / FAME_HALF);

// A stop, or a place to take or leave a bike or a car (the engine's, our own and Photon's words for them): not the
// place it is named after ("Kunsthaus", "Landesmuseum")
const GET_THERE = /\b(bike|bicycle|velo|parking|car park|charging|car sharing|car rental|taxi|fuel|petrol)/;
const getThere = (r: SearchResult) => r.kind === 'station' || GET_THERE.test(fold(r.category || ''));

// The same thing from two sources: the same name at the same spot, or the same address
const sameAs = (a: SearchResult, b: SearchResult) => (fold(a.title) === fold(b.title) && nearM(a.lngLat, b.lngLat, 200))
  || (a.kind === 'address' && b.kind === 'address' && nearM(a.lngLat, b.lngLat, 30));

// One list from the sources: the engine's search (Kante), our own places (map-places.js), places online
// (places.ts), swisstopo. The engine's list leads, ranked as it ranks it, except for a kind of place ("pharmacy",
// "toilet"), where the nearest of that kind lead, a well-known one counting as nearer (fameKey()); what another
// source has as well is left out of the others.
export function combineResults(text: string, swiss: SearchResult[] | null, online: PlaceSearchAnswer | null, local: PlaceMatches,
  kante: SearchResult[] | null = null): SearchResult[] {
  // A kind of place guessed from the start of its word ("Chur" → Churches; meant for "restau" while typing) was not
  // asked for when the engine's first row has exactly that name (the town of Chur): its places are listed as names
  const q = splitOpenNow(remoteOf(text))[0];
  if (online && online.category && kante && kante.length && fold(kante[0].title) === fold(q) && !PlaceSearch.matchCategory(q, true)) {
    online = { ...online, category: null };
  }
  const rest = combineOthers(text, swiss, online, local);
  if (!kante || !kante.length) return rest;
  const kindAsked = local.kinds.length > 0 || !!searchState.placeCategory;
  if (kindAsked) {
    // the places of that kind from all sources, nearest first; then the rest. A place found online (Photon) that
    // the engine has too keeps the engine's row, which has its cuisine, icon and photo.
    // (not when one of the two is a way to get somewhere and the other is not: a bike rental station named
    // "Landesmuseum" beside the museum is not the museum, and took its row. The kinds' words are not compared as
    // such: the sources word them differently, "Place of worship" and "Church", "Parking" and "Car park")
    const same = (k: SearchResult, r: SearchResult) => sameAs(k, r) && getThere(k) === getThere(r);
    const kept = rest.filter((r) => !(r.source && kante.some((k) => same(k, r))));
    const fresh = kante.filter((k) => !kept.some((r) => same(k, r)));
    const isPlace = (r: SearchResult) => isPlaceResult(r) && r.distance != null;
    // (a row of another source that the engine has too counts as well known as the engine's)
    const fame = new Map(kept.map((r) => [r, r.prominence ?? kante.find((k) => same(k, r))?.prominence]));
    const key = (r: SearchResult) => fameKey(r, fame.has(r) ? fame.get(r) : r.prominence);
    const near = [...kept.filter((r) => r.origin === 'place'), ...fresh.filter(isPlace)].sort((a, b) => key(a) - key(b));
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
  const places: SearchResult[] = byDistance ? [...[...kinds, ...found].sort((a, b) => nearKey(a) - nearKey(b)), ...names]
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

// How long the places online (OpenStreetMap through Photon) took to answer for the last search, ms (a failure: as
// long as it took to fail; an answer to a search a newer one has replaced does not count). The list waits up to
// ONLINE_WAIT for them before it opens, so that they are in it from the start, but only when the last answer came
// within that: a slower one would most likely not come in time either, and its places join the list when they come,
// as they do after the wait. One quick answer, and it is waited for again.
const ONLINE_WAIT = 250;
const onlineMs = { osm: 0 };
function timeOnline<T>(source: keyof typeof onlineMs, req: Promise<T>, id: number): Promise<T> {
  const t0 = performance.now();
  const note = () => { if (id === searchState.reqId) onlineMs[source] = performance.now() - t0; };
  req.then(note, note);
  return req;
}

// No connection: the same text is searched again as soon as there is one, while it is still in the field being typed in
let whenOnline: (() => void) | null = null;
function searchWhenOnline(field: typeof searchState.field, text: string) {
  if (whenOnline) removeEventListener('online', whenOnline);
  whenOnline = () => {
    whenOnline = null;
    const input = inputs[field];
    if (field === searchState.field && document.activeElement === input && input.value.trim() === text) void search(text);
  };
  addEventListener('online', whenOnline, { once: true });
}

export async function search(text: string) {
  const id = ++searchState.reqId, field = searchState.field;
  aheadDone();
  // the via (trip-ends.ts setVia()) with an engine that plans through stations alone: its stations alone, and its list
  // the text's once they are in (Enter meanwhile searches it again and waits, rather than take the list of the text
  // before: no type-ahead fills it). Through any place ("via_place"): searched as the destination is.
  if (field === 'via' && !KANTE.has('via_place')) {
    const rows = await searchKante(text).catch(() => null);
    if (id !== searchState.reqId || inputs.via.value.trim() !== text) return;
    Object.assign(searchState, { results: (rows || []).filter((r) => r.kanteId?.startsWith('st:')), placeCategory: null, partial: false, expanded: false, last: { field, text } });
    if (document.activeElement === inputs.via) render(rows ? 'No results' : 'Search unavailable');
    return;
  }
  // (a house number after a street ↖ filled from an address: looked for in that address's town; forgotten once the
  // box no longer starts with that street)
  if (filled.field === field && !onStreet(text, filled.street)) filled.field = null;
  const remoteText = remoteFor(text, field);
  let online: PlaceSearchAnswer | null = null;
  let onlineDone = false;
  // places online: OpenStreetMap (free)
  const onlineReq = timeOnline('osm', searchPlacesOnline(remoteText), id).catch(() => null).then((v) => { online = v; onlineDone = true; });
  // the places around where it measures from (usually loaded already): they join the list when they are there, so a
  // slow tile never holds up the stops and addresses. All asked for at once, the nearest first (they join the list
  // first): those within 10 km and those in view (up to 15 km from its middle: a name is found however far away it is).
  let placesReady = false, nearReady = false;
  const origin = searchOrigin();
  const nearReq = ensurePlacesNear(origin, PLACES_NEAR_KM).catch(() => false).then(() => { nearReady = true; });
  const placesReq = Promise.all([ensurePlacesNear(origin, 10), loadPlaces()]).catch(() => false).then(() => { placesReady = true; });
  let swiss: SearchResult[] | null = null;
  let swissDone = false;
  const askSwisstopo = () => searchSwisstopo(remoteText).catch(() => null).then((v) => { swiss = v; swissDone = true; });
  // (swisstopo: at once, unless the engine has its addresses and names; then only if the engine does not answer)
  const engineNames = swisstopoInEngine();
  let swissReq = engineNames ? null : askSwisstopo();
  const kante = await searchKante(remoteText).catch(() => null);
  if (engineNames) {
    if (kante) { swiss = []; swissDone = true; }
    swissReq = kante ? Promise.resolve() : askSwisstopo();
  }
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
    // (the text whose list it is, once it is: Enter before then searches it and waits, not take the text before's)
    searchState.last = { field, text };
    // (our own places found, but neither stops nor addresses: the list says why they are missing; set with the results,
    // also when the list is not drawn now: they are drawn as they are when the field is focused again)
    searchState.partial = final && !swiss && !kante && searchState.results.length > 0;
    // a list closed meanwhile (Back, Escape, a tap on the map: the field lost the focus; another app came to the front;
    // the field went back to the place it stands for) is not opened again. The results still update, so Enter and
    // the field focused again have them.
    if (!draw || document.activeElement !== input || !document.hasFocus()) return;
    // (our own places still on their way: not "No results" yet)
    // (offline, an empty answer is no answer: a source may give none rather than fail)
    const answered = !!(swiss || online || kante), offline = navigator.onLine === false && !searchState.results.length;
    render(!final || !placesReady ? 'Searching…' : offline ? 'No connection. The search works again once you’re online.' : answered ? 'No results' : 'Search unavailable');
    if (final && (offline || (searchState.partial && navigator.onLine === false))) searchWhenOnline(field, text);
    listFor = { field, text, full: true };
  };
  const allIn = () => onlineDone && swissDone;
  // Addresses and our own places at once; places from the web join the list when they arrive, so a slow
  // answer from one source never holds up the others
  if (!onlineDone && onlineMs.osm <= ONLINE_WAIT) {
    const inTime = await Promise.race([onlineReq.then(() => true), new Promise<false>((ok) => setTimeout(() => ok(false), ONLINE_WAIT))]);
    if (id !== searchState.reqId) return;
    // (still on its way: slower than the wait, whenever it comes)
    if (!inTime && !onlineDone) onlineMs.osm = Math.max(onlineMs.osm, ONLINE_WAIT + 1);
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
  const more = [swissDone ? null : swissReq, onlineDone ? null : onlineReq].filter((p) => p != null).map((p) => p.then(() => {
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
let listFor: { field: SearchField; text: string; full: boolean } | null = null;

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
        listFor = { field, text, full: false };
        render();
      }
    }
  }
  // a text whose answers are all kept (back to it by Backspace): search() lists the whole list after a short pause
  // (trip-ends.ts), not the engine's rows before it
  if (searchKept(text, field)) return;
  if (!KANTE.available() || aheadBusy) return; // (asked when the answer on its way is back)
  // (at once: a kept answer, which asks nothing; or nothing listed, while that leaves an ask for the pause)
  const now = kanteAsks(remoteFor(text, field)).every(isKept) || (!fitting && aheadAsks < AHEAD_ASKS - 1);
  aheadTimer = setTimeout(askAhead, now ? 0 : aheadPause);
}
/** search() has run: the next keys may ask the engine again. */
const aheadDone = () => { aheadAsks = 0; };
/** The field cleared, a text too short to search, or a row picked: the next text typed starts afresh (no request
 *  of this one to come, none counted, no list it narrows). */
export function typeAheadOff() {
  filled.field = null; // (and a street ↖ filled is no longer one being typed on: its town goes too)
  clearTimeout(aheadTimer);
  aheadText = '';
  aheadAsks = 0;
  listFor = null;
}
async function askAhead() {
  const text = aheadText, field = aheadField;
  if (!current(field, text) || listedFull(field, text) || searchKept(text, field)) return;
  const remote = remoteFor(text, field);
  const known = kanteAsks(remote).every(isKept);
  if (!known && aheadAsks >= AHEAD_ASKS) return; // search() asks it after its pause
  if (!known) aheadAsks++;
  aheadBusy = true;
  const rows = await searchKante(remote, true).catch(() => null);
  // (a slow engine: searchKante() gives up after 1.5 s, the request runs on until its own timeout; one at a time
  // means until it has settled)
  await Promise.allSettled(kanteAsks(remote).map((k) => answers.get(k)?.answer));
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
  searchState.expanded = false;
  searchState.partial = false;
  listFor = { field, text, full: false };
  render();
}
