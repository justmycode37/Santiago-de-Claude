// Place search for the search bar: restaurants, cafés, shops, pharmacies, toilets, museums, … anything with a
// name on the map. The page then plans the trip there with its own journey planner.
//
// The source is OpenStreetMap, through the Kante engine's search (src/engine.ts) when its GetMeta features list
// "search-tags" (places by kind, with their details and the Wikidata pictures it had when it was built: all of them
// with "search-pictures", else Wikidata is asked for the rest) and "reverse-poi" (a pin's label), else through Photon
// (photon.komoot.io), with the details from OpenStreetMap's API and Wikidata (enrich(), details()). Category words ("restaurant", "Apotheke", "toilet", …) list the nearest places of
// that kind; anything else is searched by name ("Migros", "Einstein Kaffee", "Zentrum Paul Klee"), nearest first.
//
// PlaceSearch.search(text, { center, origin, radiusKm, bbox }) → Promise<{ category, openNow, results }>;
//   `center` biases the search (the map view), `origin` is where distances are measured from (you), both [lng, lat].
//   `bbox` [west, south, east, north] keeps only places inside it ("Search this area").
// PlaceSearch.details(place) → what the place card shows.
// PlaceSearch.reverse([lng, lat]) → Promise<{ title } | null>: what stands there ("Kramgasse 12"), for a dropped pin.
import { distKm } from './geo.ts';
import { openState, weekLines, type OpenState } from './opening-hours.ts';
import { KANTE } from './engine.ts';
import { PlaceKind as EngineKind, coord, ll, placeInfo, type Place, type PlaceInfo } from './kante-api.ts';
import { named } from './names.ts';

/** Which icon a place gets in the list and on the map. */
export type PlaceKind = 'food' | 'cafe' | 'bar' | 'shop' | 'health' | 'money' | 'toilet' | 'drink' | 'sport' | 'bed'
  | 'building' | 'mountain' | 'nature' | 'station' | 'other';
/** West, south, east, north. */
export type PlaceBbox = [west: number, south: number, east: number, north: number];
interface PlaceSearchOptions {
  /** Where to search: the middle of the map. Without it nothing is found. */
  center?: LngLat;
  /** Where distances are measured from (you). Left out: results carry no distance. */
  origin?: LngLat | null;
  /** How far around `center` nearby places are looked for at first (1.5 when left out). */
  radiusKm?: number;
  /** Only places inside it ("Search this area"). */
  bbox?: PlaceBbox | null;
  /** Where from: the engine when it can (the default), or Photon as before it could (tools/search-eval's reference). */
  via?: 'engine' | 'photon';
}
export interface PlaceSearchResult {
  title: string;
  /** Distance, category, open or closed, address: '120 m · Café · Kramgasse 12, Bern'. */
  subtitle: string;
  /** In words ('Café', 'Fast food'), or ''. */
  category: string;
  address: string;
  kind: PlaceKind;
  lngLat: LngLat;
  origin: 'place';
  source: 'osm';
  /** 'osm:N123456' (Photon's), or the engine's 'poi:…' */
  id: string;
  /** Metres from `origin`, or null when no origin was given. */
  distance: number | null;
  /** OpenStreetMap: it is a building, not the shop or office in it. */
  building?: boolean;
  /** Open at this moment (when its hours are understood); null: unknown. */
  openNow?: boolean | null;
  /** 'Open · Closes 22:00', when known. */
  openText?: string;
  /** Its website, '' when none is known (after enrich()). */
  website?: string;
  /** A photo of it to show on its card, '' when there is none. */
  photo?: string;
  /** OpenStreetMap after enrich(): its opening hours as mapped ('Mo-Fr 08:00-18:00'). */
  hours?: string;
  /** OpenStreetMap after enrich(): its phone number and wheelchair access as mapped. */
  phone?: string;
  wheelchair?: string;
  /** OpenStreetMap after enrich(): how well known it is, the stand-in for a rating. */
  score?: number;
  /** The engine's: how well known it is (0–100), as its search ranks it (a kind of place's list: fameKey()). */
  prominence?: number;
  /** Website, photo and score have been looked up (enrich()), or came with it (the engine's). */
  details?: boolean;
  /** The engine's: what it knows of it (the place card shows it as it is: details()). */
  info?: PlaceInfo;
  /** The engine's: a place without a name, called by its kind ("Cash machine", "Toilets (SBB)"). */
  unnamed?: boolean;
}
export interface PlaceSearchAnswer {
  /** The kind of place the text asked for ('Restaurants' for "restaurant near me"), or null for a name. */
  category: string | null;
  /** "open now" was asked ("pharmacy open now", "Apotheke jetzt offen"): the list keeps those open or of unknown
   *  hours, open ones first (openFirst()). */
  openNow: boolean;
  results: PlaceSearchResult[];
}
/** A photo on the place card. */
export interface PlacePhoto {
  url: string;
  /** A brand's logo rather than a photo of the place. */
  logo?: boolean;
}
/** What the place card shows. Every list may be empty and every text '': the card leaves those parts out. */
export interface PlaceDetails {
  title: string;
  category: string;
  address: string;
  lngLat: LngLat | null;
  open: OpenState | null;
  /** 'Monday: 08:00–18:00', … */
  weekHours: string[];
  /** OpenStreetMap's hours as mapped, when weekHours could not be written from them. */
  hoursText: string;
  phone: string;
  website: string;
  /** One line about it (its cuisine). */
  summary: string;
  wheelchair: string;
  photos: PlacePhoto[];
}
/** What details() is given: a place found by search, or a row of the search bar. */
export interface PlaceRef {
  title: string;
  category?: string;
  address?: string;
  lngLat?: LngLat | null;
  /** 'osm:N123' (its OpenStreetMap tags are fetched) */
  id?: string;
  /** What the row already knows (the engine's places, our own places): used as it is, without a request. */
  info?: PlaceInfo;
  photo?: string;
  photoIsLogo?: boolean;
}

/** A place found, before search() writes its subtitle. */
type Found = Omit<PlaceSearchResult, 'subtitle'> & { subtitle?: string };
type Origin = LngLat | null | undefined;
type Bbox = PlaceBbox | null | undefined;
/** Photon (photon.komoot.io): GeoJSON features with OpenStreetMap's tag as osm_key and osm_value. */
interface PhotonProperties {
  osm_type: string;
  osm_id: number;
  osm_key: string;
  osm_value: string;
  name?: string;
  countrycode?: string;
  street?: string;
  housenumber?: string;
  city?: string;
  town?: string;
  village?: string;
  locality?: string;
  district?: string;
}
interface PhotonFeature { geometry: { coordinates: LngLat }; properties?: PhotonProperties }
interface PhotonAnswer { features?: PhotonFeature[] }
const PHOTON = 'https://photon.komoot.io/';
const COUNTRIES = new Set(['CH', 'LI']); // the timetable covers Switzerland and Liechtenstein

// Category words (English, German, French, Italian) → OpenStreetMap tags. Photon's reverse search with these
// tags returns the nearest places of that kind.
export const CATEGORIES = [
  { label: 'Restaurants', words: ['restaurant', 'restaurants', 'ristorante', 'gaststatte', 'beiz', 'dinner', 'lunch'], tags: ['amenity:restaurant'] },
  { label: 'Food', words: ['food', 'eat', 'essen', 'manger', 'mangiare', 'hungry'], tags: ['amenity:restaurant', 'amenity:fast_food', 'amenity:cafe', 'amenity:food_court'] },
  { label: 'Fast food', words: ['fast food', 'fastfood', 'takeaway', 'take away', 'imbiss', 'snack'], tags: ['amenity:fast_food'] },
  { label: 'Cafés', words: ['cafe', 'cafes', 'coffee', 'kaffee', 'cafeteria', 'tea room', 'tearoom', 'breakfast', 'fruhstuck'], tags: ['amenity:cafe'] },
  { label: 'Bars', words: ['bar', 'bars', 'pub', 'pubs', 'beer', 'bier', 'drinks', 'biergarten'], tags: ['amenity:bar', 'amenity:pub', 'amenity:biergarten'] },
  { label: 'Bakeries', words: ['bakery', 'bakeries', 'backerei', 'beck', 'boulangerie', 'panetteria', 'bread', 'brot'], tags: ['shop:bakery'] },
  { label: 'Ice cream', words: ['ice cream', 'gelato', 'glace', 'glacé', 'eis', 'gelateria'], tags: ['amenity:ice_cream', 'shop:ice_cream'] },
  { label: 'Supermarkets', words: ['supermarket', 'supermarkets', 'supermarkt', 'grocery', 'groceries', 'lebensmittel', 'einkaufen', 'epicerie', 'supermarche', 'supermercato'], tags: ['shop:supermarket', 'shop:convenience'] },
  { label: 'Kiosks', words: ['kiosk', 'kiosks', 'convenience', 'tabak'], tags: ['shop:kiosk', 'shop:convenience', 'shop:newsagent'] },
  { label: 'Shopping', words: ['shopping', 'mall', 'shopping centre', 'shopping center', 'einkaufszentrum', 'department store', 'warenhaus'], tags: ['shop:mall', 'shop:department_store'] },
  { label: 'Clothes', words: ['clothes', 'clothing', 'kleider', 'fashion', 'vetements'], tags: ['shop:clothes', 'shop:shoes'] },
  { label: 'Pharmacies', words: ['pharmacy', 'pharmacies', 'apotheke', 'pharmacie', 'farmacia', 'drugstore', 'drogerie', 'chemist'], tags: ['amenity:pharmacy', 'shop:chemist'] },
  { label: 'Hospitals', words: ['hospital', 'hospitals', 'spital', 'krankenhaus', 'hopital', 'ospedale', 'emergency', 'notfall', 'urgences'], tags: ['amenity:hospital'] },
  { label: 'Doctors', words: ['doctor', 'doctors', 'arzt', 'medecin', 'medico', 'clinic', 'klinik', 'praxis', 'gp'], tags: ['amenity:doctors', 'amenity:clinic'] },
  { label: 'Dentists', words: ['dentist', 'dentists', 'zahnarzt', 'dentiste', 'dentista'], tags: ['amenity:dentist'] },
  { label: 'Toilets', words: ['toilet', 'toilets', 'wc', 'restroom', 'restrooms', 'bathroom', 'toilette', 'toiletten', 'gabinetto'], tags: ['amenity:toilets'] },
  { label: 'Drinking water', words: ['drinking water', 'water fountain', 'fountain', 'brunnen', 'trinkwasser', 'fontaine'], tags: ['amenity:drinking_water', 'amenity:fountain'] },
  { label: 'Cash machines', words: ['atm', 'atms', 'cash', 'bancomat', 'geldautomat', 'cash machine', 'postomat'], tags: ['amenity:atm'] },
  { label: 'Banks', words: ['bank', 'banks', 'banque', 'banca'], tags: ['amenity:bank'] },
  { label: 'Post offices', words: ['post office', 'post', 'poste', 'posta', 'postfiliale'], tags: ['amenity:post_office'] },
  { label: 'Town halls & migration offices', words: ['town hall', 'townhall', 'town halls', 'immigration office', 'migration office', 'immigration',
    'migrationsamt', 'migrationsdienst', 'einwohnerdienste', 'einwohnerkontrolle', 'gemeindeverwaltung', 'residence permit', 'permit', 'mairie',
    'municipio', 'integration office'], tags: ['amenity:townhall', 'office:government'],
    // office:government is any office: keep the ones newcomers deal with
    names: /migra|einwohner|bev[oö]lkerung|population|integration|gemeinde|stadtverwaltung|commune|ausl[aä]nder|zivilstand|etat civil|state secretariat|sem\b/i },
  { label: 'Police', words: ['police', 'polizei', 'polizia', 'police station', 'polizeiposten', 'polizeiwache', 'polizeistation',
    'poste de police', 'gendarmerie', 'commissariat'], tags: ['amenity:police'] },
  { label: 'Hotels', words: ['hotel', 'hotels', 'hostel', 'hostels', 'accommodation', 'unterkunft', 'albergo', 'b&b', 'guest house'], tags: ['tourism:hotel', 'tourism:hostel', 'tourism:guest_house', 'tourism:motel'] },
  { label: 'Museums', words: ['museum', 'museums', 'musee', 'museo', 'gallery', 'galerie'], tags: ['tourism:museum', 'tourism:gallery'] },
  { label: 'Sights', words: ['sights', 'attraction', 'attractions', 'sightseeing', 'sehenswurdigkeit', 'viewpoint', 'aussicht'], tags: ['tourism:attraction', 'tourism:viewpoint'] },
  { label: 'Parks', words: ['park', 'parks', 'parc', 'parco', 'garden', 'garten'], tags: ['leisure:park', 'leisure:garden'] },
  { label: 'Playgrounds', words: ['playground', 'playgrounds', 'spielplatz', 'place de jeux'], tags: ['leisure:playground'] },
  { label: 'Libraries', words: ['library', 'libraries', 'bibliothek', 'bibliotheque', 'biblioteca'], tags: ['amenity:library'] },
  { label: 'Gyms', words: ['gym', 'gyms', 'fitness', 'fitnesscenter', 'sport centre', 'sports centre'], tags: ['leisure:fitness_centre', 'leisure:sports_centre'] },
  { label: 'Swimming', words: ['swimming', 'swimming pool', 'pool', 'schwimmbad', 'hallenbad', 'freibad', 'badi', 'piscine', 'piscina'], tags: ['leisure:swimming_pool', 'leisure:water_park', 'amenity:public_bath'] },
  { label: 'Cinemas', words: ['cinema', 'cinemas', 'kino', 'movies', 'cinema'], tags: ['amenity:cinema'] },
  { label: 'Theatres', words: ['theatre', 'theater', 'theatres', 'concert', 'konzert'], tags: ['amenity:theatre', 'amenity:arts_centre'] },
  { label: 'Schools', words: ['school', 'schools', 'schule', 'ecole', 'scuola'], tags: ['amenity:school'] },
  { label: 'Universities', words: ['university', 'universities', 'uni', 'universitat', 'universite', 'college', 'hochschule'], tags: ['amenity:university', 'amenity:college'] },
  { label: 'Churches', words: ['church', 'churches', 'kirche', 'eglise', 'chiesa', 'mosque', 'moschee', 'synagogue', 'temple', 'place of worship'], tags: ['amenity:place_of_worship'] },
  { label: 'Hairdressers', words: ['hairdresser', 'hairdressers', 'barber', 'coiffeur', 'friseur', 'haircut'], tags: ['shop:hairdresser'] },
  { label: 'Laundry', words: ['laundry', 'laundrette', 'waschsalon', 'laverie'], tags: ['shop:laundry', 'shop:dry_cleaning'] },
  { label: 'Parking', words: ['parking', 'car park', 'parkhaus', 'parkplatz'], tags: ['amenity:parking'] },
  { label: 'Charging stations', words: ['charging', 'ev charging', 'charging station', 'ladestation', 'e-tankstelle'], tags: ['amenity:charging_station'] },
  { label: 'Petrol stations', words: ['petrol', 'gas station', 'fuel', 'tankstelle', 'station service'], tags: ['amenity:fuel'] },
  { label: 'Bike rental', words: ['bike rental', 'bike sharing', 'publibike', 'velo', 'veloverleih', 'bicycle rental'], tags: ['amenity:bicycle_rental'] },
];

const fold = (s: string) => s.toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/\s+/g, ' ').trim();
const NEARBY = /\s*\b(near me|nearby|near by|around me|close by|close to me|in der nahe|in meiner nahe|pres de moi|vicino)\s*$/;

// each category's words folded, once (matchCategory() runs on every key typed)
const FOLDED = CATEGORIES.map((c) => c.words.map((w) => [w, fold(w)] as const));
function matchCategory(text: string, whole = false) {
  const q = fold(text).replace(NEARBY, '').replace(/^(the |a |an |some )/, '').replace(/^(closest|nearest|next|nachste[rsn]?|naechste[rsn]?) /, '');
  if (!q) return null;
  let i = FOLDED.findIndex((ws) => ws.some(([, f]) => f === q));
  // while typing: "restau" → Restaurants (a word long enough not to be the start of a name by chance)
  if (i < 0 && q.length >= 4 && !whole) i = FOLDED.findIndex((ws) => ws.some(([w, f]) => w.length > q.length && f.startsWith(q)));
  return i < 0 ? null : CATEGORIES[i];
}

const distance = (a: LngLat, b: LngLat) => distKm(a, b) * 1000;
const formatDistance = (m: number) => (m < 950 ? `${Math.max(10, Math.round(m / 10) * 10)} m` : m < 9950 ? `${(Math.round(m / 100) / 10).toFixed(1)} km` : `${Math.round(m / 1000)} km`);

// Place types → icon kind (index.html draws one icon per kind)
const KIND_BY_TYPE: Record<string, PlaceKind> = {
  restaurant: 'food', fast_food: 'food', food_court: 'food', meal_takeaway: 'food', meal_delivery: 'food',
  cafe: 'cafe', coffee_shop: 'cafe', ice_cream: 'cafe', bakery: 'cafe', ice_cream_shop: 'cafe', confectionery: 'cafe', pastry: 'cafe', tea_house: 'cafe',
  bar: 'bar', pub: 'bar', biergarten: 'bar', nightclub: 'bar', night_club: 'bar', wine_bar: 'bar',
  supermarket: 'shop', convenience: 'shop', kiosk: 'shop', mall: 'shop', department_store: 'shop', clothes: 'shop', shoes: 'shop',
  grocery_store: 'shop', shopping_mall: 'shop', clothing_store: 'shop', store: 'shop', newsagent: 'shop', chemist: 'health',
  pharmacy: 'health', hospital: 'health', doctors: 'health', doctor: 'health', clinic: 'health', dentist: 'health', drugstore: 'health',
  atm: 'money', bank: 'money', bureau_de_change: 'money',
  toilets: 'toilet', drinking_water: 'drink', fountain: 'drink', public_bath: 'sport',
  hotel: 'bed', hostel: 'bed', guest_house: 'bed', motel: 'bed', lodging: 'bed', apartment: 'bed', camp_site: 'bed',
  museum: 'building', gallery: 'building', art_gallery: 'building', theatre: 'building', cinema: 'building', movie_theater: 'building',
  arts_centre: 'building', library: 'building', place_of_worship: 'building', church: 'building', university: 'building',
  school: 'building', college: 'building', attraction: 'building', tourist_attraction: 'building', townhall: 'building',
  city_hall: 'building', post_office: 'building', police: 'building', viewpoint: 'mountain',
  park: 'nature', garden: 'nature', playground: 'nature', nature_reserve: 'nature',
  fitness_centre: 'sport', sports_centre: 'sport', swimming_pool: 'sport', water_park: 'sport', gym: 'sport', stadium: 'sport', pitch: 'sport',
  station: 'station', halt: 'station', train_station: 'station', transit_station: 'station', bus_station: 'station', subway_station: 'station',
};
const kindFor = (...types: (string | undefined)[]): PlaceKind => { for (const t of types) if (t && KIND_BY_TYPE[t]) return KIND_BY_TYPE[t]; return 'other'; };
const LABELS: Record<string, string> = { fast_food: 'Fast food', cafe: 'Café', toilets: 'Toilets', doctors: 'Doctor', atm: 'Cash machine', chemist: 'Drugstore',
  place_of_worship: 'Place of worship', fitness_centre: 'Gym', sports_centre: 'Sports centre', drinking_water: 'Drinking water',
  convenience: 'Convenience store', kiosk: 'Kiosk', department_store: 'Department store', mall: 'Shopping centre', clothes: 'Clothes shop',
  hairdresser: 'Hairdresser', townhall: 'Town hall', government: 'Public office', yes: '' };
const humanize = (v: string) => (v in LABELS ? LABELS[v] : (v || '').replace(/_/g, ' ').replace(/^./, (c) => c.toUpperCase()));

// Photon features that are not destinations (paths, signposts, platforms: the stop search covers those)
const SKIP_KEYS = new Set(['highway', 'information', 'boundary', 'place', 'landuse', 'natural', 'waterway', 'power', 'barrier', 'route']);

function fromPhoton(f: PhotonFeature, origin: Origin): Found | null {
  const p = f.properties || {} as PhotonProperties;
  if (!p.name || !COUNTRIES.has(p.countrycode!) || SKIP_KEYS.has(p.osm_key)) return null;
  if (p.osm_key === 'railway' && p.osm_value !== 'station' && p.osm_value !== 'halt') return null;
  const lngLat = f.geometry.coordinates;
  const street = [p.street, p.housenumber].filter(Boolean).join(' ');
  const town = p.city || p.town || p.village || p.locality || p.district || '';
  const where = [street, town].filter(Boolean).join(', ');
  const category = p.osm_key === 'building' ? '' : humanize(p.osm_value);
  return {
    title: p.name,
    category,
    address: where,
    kind: kindFor(p.osm_value),
    lngLat,
    origin: 'place',
    source: 'osm',
    id: `osm:${p.osm_type}${p.osm_id}`,
    building: p.osm_key === 'building',
    distance: origin ? distance(origin, lngLat) : null,
  };
}

function subtitle(r: Found) {
  const parts = [];
  if (r.category) parts.push(r.category);
  if (r.distance != null) parts.push(formatDistance(r.distance));
  if (r.openText) parts.push(r.openText.split(' · ')[0]);
  else if (r.openNow === true) parts.push('Open');
  else if (r.openNow === false) parts.push('Closed');
  // (marked a name, src/names.ts: kept in the history without its distance, the address is where the kind would be)
  if (r.address) parts.push(named(r.address));
  return parts.join(' · ');
}

// The same place often comes twice (the shop and its building, a node and an area): keep one per name and spot
function dedupe(list: Found[]) {
  const out: Found[] = [], titles: string[] = [];
  for (const r of list) {
    const title = fold(r.title), i = out.findIndex((o, k) => titles[k] === title && distance(o.lngLat, r.lngLat) < 80);
    if (i < 0) { out.push(r); titles.push(title); }
    else if (out[i].building && !r.building) out[i] = r;
  }
  return out;
}

const cache = new Map<string, unknown>();
async function getJSON<T>(url: string, init?: RequestInit): Promise<T> {
  const key = init ? url + init.body : url;
  if (cache.has(key)) return cache.get(key) as T;
  const res = await fetch(url, init);
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  const data = await res.json();
  if (cache.size > 200) cache.delete(cache.keys().next().value!);
  cache.set(key, data);
  return data;
}

const round = (x: number) => x.toFixed(3); // ~100 m: nearby searches from almost the same spot share a cached answer

// Nearest places of one kind, widening the circle when there are few
async function photonNearby(cat: (typeof CATEGORIES)[number], center: LngLat, origin: Origin, radiusKm: number, bbox: Bbox) {
  let found: Found[] = [];
  for (const r of bbox ? [radiusKm] : [radiusKm, Math.max(radiusKm * 4, 5)]) { // an area asked for is not widened
    const params = new URLSearchParams({ lat: round(center[1]), lon: round(center[0]), radius: String(Math.min(r, 25)), limit: '40', lang: (window.APP_LANG?.pick(['de', 'fr', 'en']) ?? 'en') });
    cat.tags.forEach((t) => params.append('osm_tag', t));
    const data = await getJSON<PhotonAnswer>(`${PHOTON}reverse?${params}`);
    found = dedupe((data.features || []).map((f) => fromPhoton(f, origin)).filter(Boolean) as Found[])
      .filter((r) => !cat.names || r.category === 'Town hall' || cat.names.test(r.title));
    if (found.length >= 6 || r >= 25) break;
  }
  const from = origin || center;
  return found.sort((a, b) => distance(from, a.lngLat) - distance(from, b.lngLat));
}

// Places by name, the ones near the map first
async function photonByName(text: string, center: LngLat, origin: Origin, bbox: Bbox) {
  const params = new URLSearchParams({ q: text, lat: round(center[1]), lon: round(center[0]), zoom: '16',
    location_bias_scale: '0.1', limit: '40', lang: (window.APP_LANG?.pick(['de', 'fr', 'en']) ?? 'en') });
  if (bbox) params.set('bbox', bbox.map(round).join(','));
  const data = await getJSON<PhotonAnswer>(`${PHOTON}api/?${params}`);
  const list = dedupe((data.features || []).map((f) => fromPhoton(f, origin)).filter(Boolean) as Found[]);
  // Photon's order is by how well the name matches; nearer places move up (300 m ≈ one place in the list), nearer
  // to you when you are on the map
  const from = origin || center;
  return list.map((r, i) => ({ r, score: i * 0.3 + distance(from, r.lngLat) / 1000 }))
    .sort((a, b) => a.score - b.score).map((x) => x.r);
}

// ---- The engine's places (GetMeta "search-tags"): the same lists from the engine's index, details included ----
/** The engine has this optional part, by its meta (waited for up to 1.5 s when it is not known yet). An engine that
 *  is down does not count: Photon is asked then. */
async function engineHas(feature: string): Promise<boolean> {
  if (!KANTE.available()) return false;
  if (!KANTE.ok()) await Promise.race([KANTE.ready().catch(() => null), new Promise((ok) => setTimeout(ok, 1500))]);
  return KANTE.has(feature);
}
/** The engine's places carry every photo and brand logo Wikidata has for them, looked up when its data was built:
 *  Wikidata is not asked for them ("search-pictures", kante/docs/SEARCH.md). An engine without it may lack some (its
 *  build could not fetch them all): a place of its without a photo is looked up on Wikidata, as before the engine. */
export const picturesInEngine = (): boolean => KANTE.has('search-pictures');

type EngineAsk = Parameters<typeof KANTE.search>[0];
async function engineSearch(req: EngineAsk) {
  const key = `kante ${JSON.stringify(req)}`;
  if (cache.has(key)) return cache.get(key) as Awaited<ReturnType<typeof KANTE.search>>;
  const data = await KANTE.search(req);
  if (cache.size > 200) cache.delete(cache.keys().next().value!);
  cache.set(key, data);
  return data;
}
const bboxOf = (b: PlaceBbox) => ({ southWest: coord([b[0], b[1]]), northEast: coord([b[2], b[3]]) });
const withScheme = (u: string | undefined) => (!u ? '' : /^https?:\/\//.test(u) ? u : 'https://' + u);

/** One of the engine's places as Photon's are after enrich(): its details, and prominence / 10 as enrich()'s score. */
function fromEngine(p: Place, origin: Origin): Found | null {
  if (p.kind !== EngineKind.POI || !p.name) return null;
  const lngLat = ll(p.pos);
  const [key = '', value = ''] = (p.tag || '').split(':');
  // detail: 'Cash machine · Bundesplatz 4, Bern'
  const [what, ...where] = (p.detail || '').split(' · ');
  const kind = p.category || what || humanize(value);
  const info = placeInfo(p.info) || {};
  const hours = info.openingHours || '';
  const open = openState(hours);
  // what it serves, or its stars, after its kind (as enrich() adds them)
  const extra = info.cuisine ? info.cuisine.split(', ')[0] : info.stars ? `${info.stars}★ hotel` : '';
  const category = key === 'building' ? '' : extra && !kind.toLowerCase().includes(extra.toLowerCase()) ? (kind ? `${kind}, ${extra}` : extra) : kind;
  return {
    title: p.name,
    category,
    address: where.join(' · '),
    kind: kindFor(value, p.icon),
    lngLat,
    origin: 'place',
    source: 'osm',
    id: p.id,
    building: key === 'building',
    distance: origin ? distance(origin, lngLat) : null,
    website: withScheme(info.website),
    hours,
    phone: info.phone || '',
    wheelchair: info.wheelchair || '',
    photo: info.image || '',
    openNow: open ? open.open : null,
    openText: open ? open.text : '',
    score: (p.prominence ?? 0) / 10,
    prominence: p.prominence,
    details: true,
    info,
    // (the engine calls a place without a name by its kind, with its operator when mapped: 'Cash machine (UBS)')
    unnamed: !!p.category && (p.name === p.category || p.name.startsWith(`${p.category} (`)),
  };
}

// A list of the nearest places of a kind: a place without a name (only the engine has them: a cash machine, a toilet
// is what a traveller looks for, named or not) as if it were UNNAMED_M farther, so that a named one little farther
// comes first, and one much farther does not. tools/search-eval --suite kinds: with 250 m the first place of a list of
// cash machines, toilets, car parks and the like is a median 229 m away (211 m by distance alone, 1 357 m named ones
// first, 1 970 m before the engine), and the first five hold 2.9 places without a name (3.2 by distance alone).
const UNNAMED_M = 250;
/** How far a place counts for a list of the nearest (metres; a place without a name a little farther). */
export const nearKey = (r: { distance?: number | null; unnamed?: boolean }): number => (r.distance ?? Infinity) + (r.unnamed ? UNNAMED_M : 0);
/** Nearest to `from` first, as nearKey() counts. */
export function nearestFirst<T extends { lngLat: LngLat; unnamed?: boolean }>(list: T[], from: LngLat): T[] {
  const d = (r: T) => nearKey({ distance: distance(from, r.lngLat), unnamed: r.unnamed });
  return list.slice().sort((a, b) => d(a) - d(b));
}

/** The places of a list to rank (categories.ts): the `n` nearest as nearKey() counts, and the `n` nearest with a name
 *  (those Photon's list had) wherever they are among the places without one, nearest first. */
export function nearestPool<T extends { lngLat: LngLat; unnamed?: boolean }>(list: T[], from: LngLat, n = 30): T[] {
  const all = nearestFirst(list, from), near = all.slice(0, n);
  const named = all.filter((r) => !r.unnamed).slice(0, n).filter((r) => !near.includes(r));
  return [...near, ...named];
}

// Nearest places of one kind (their OpenStreetMap tags), widening the circle when there are few, as photonNearby().
// The 40 nearest, and the nearest with a name until 40 have one (`named`): the places without a name (only the engine
// has them) do not crowd out those Photon's list had. (An engine before `named` answers the 40 nearest.)
async function engineNearby(cat: (typeof CATEGORIES)[number], center: LngLat, origin: Origin, radiusKm: number, bbox: Bbox) {
  const near = coord([+round(center[0]), +round(center[1])]);
  let found: Found[] = [];
  for (const r of bbox ? [radiusKm] : [radiusKm, Math.max(radiusKm * 4, 5)]) { // an area asked for is not widened
    const area = bbox ? { within: bboxOf(bbox) } : { radiusM: Math.round(Math.min(r, 25) * 1000) };
    const data = await engineSearch({ q: '', near, tags: cat.tags, limit: 40, named: 40, ...area });
    found = dedupe(data.results.filter((p) => !cat.names || p.tag === 'amenity:townhall' || cat.names.test(p.name))
      .map((p) => fromEngine(p, origin)).filter((f): f is Found => !!f));
    if (found.filter((f) => !f.unnamed).length >= 6 || r >= 25) break; // (fewer than six named: farther, as Photon was asked)
  }
  return nearestFirst(found, origin || center);
}

// Places by name: the engine's own ranking (how well the name matches, how well known, how near)
async function engineByName(text: string, center: LngLat, origin: Origin, bbox: Bbox) {
  const near = coord([+round(center[0]), +round(center[1])]);
  const data = await engineSearch({ q: text, near, limit: 30, ...(bbox ? { within: bboxOf(bbox) } : {}) });
  // places to go to, as Photon's are kept (SKIP_KEYS): not a town, a peak, a lake or a postcode, which are where
  // places are (the search lists those as such: src/app/search-places.ts)
  const destination = (p: Place) => !SKIP_KEYS.has((p.tag || '').split(':')[0]) && p.category !== 'Postcode';
  return dedupe(data.results.filter(destination).map((p) => fromEngine(p, origin)).filter((f): f is Found => !!f));
}

// ---- What a place card shows ----
// OpenStreetMap: what the row knows (the engine's places, ours), else its tags fetched by id (Photon's places)
async function details(r: PlaceRef): Promise<PlaceDetails> {
  const info = { ...(r.info || {}) };
  let photo = r.photo || info.image || '';
  let logo = !!(r.photoIsLogo && photo);
  if (r.id && /^osm:[NWR]\d+$/.test(r.id)) {
    const [found] = await enrich([{ title: r.title, subtitle: '', category: r.category || '', address: r.address || '', kind: 'other',
      lngLat: r.lngLat || [0, 0], origin: 'place', source: 'osm', id: r.id, distance: null }]).catch(() => [null]);
    if (found) {
      info.openingHours ||= found.hours;
      info.website ||= found.website;
      info.phone ||= found.phone;
      info.wheelchair ||= found.wheelchair;
      if (!photo && found.photo) photo = found.photo;
    }
  } else if (!photo && info.wikidata && !picturesInEngine()) {
    const pics = await wikidataImages([[info.wikidata, 'P18']]);
    photo = pics.get(`${info.wikidata}:P18`) || '';
    logo = false;
  }
  if (!photo && info.logo) { photo = info.logo; logo = true; } // (the engine's: its brand's logo)
  const week = weekLines(info.openingHours);
  const WHEEL: Record<string, string> = { yes: 'Wheelchair accessible', limited: 'Partly wheelchair accessible', no: 'Not wheelchair accessible' };
  return {
    title: r.title,
    category: r.category || '',
    address: r.address || '',
    lngLat: r.lngLat || null,
    open: openState(info.openingHours),
    weekHours: week,
    hoursText: week.length ? '' : (info.openingHours || ''),
    phone: info.phone || '',
    website: info.website ? (/^https?:\/\//.test(info.website) ? info.website : 'https://' + info.website) : '',
    summary: info.cuisine ? info.cuisine[0].toUpperCase() + info.cuisine.slice(1) : '',
    wheelchair: (info.wheelchair && WHEEL[info.wheelchair]) || '',
    photos: photo ? [{ url: photo, logo }] : [],
  };
}

// "open now" in the words people type: the list keeps open places first
const OPEN_NOW = /(^|\s)(open now|opened now|open right now|jetzt offen|jetzt geoffnet|offen jetzt|geoffnet jetzt|ouvert maintenant|ouvert en ce moment|aperto ora|aperto adesso)(\s|$)|\s(geoffnet|offen|ouvert|aperto)$/;
/** The text without "open now", and whether it was there ("pharmacy open now" → ['pharmacy', true]). */
export function splitOpenNow(text: string): [string, boolean] {
  const f = fold(text);
  const m = OPEN_NOW.exec(f);
  if (!m) return [text, false];
  const rest = (f.slice(0, m.index) + ' ' + f.slice(m.index + m[0].length)).replace(/\s+/g, ' ').trim();
  return rest ? [rest, true] : [text, false]; // "Offen" alone may be a name
}
/** Open ones first, then the ones whose hours are unknown; the closed ones are left out. */
export function openFirst<T extends { openNow?: boolean | null }>(list: T[]): T[] {
  return [...list.filter((r) => r.openNow === true), ...list.filter((r) => r.openNow == null)];
}

const ENGINE_WAIT_MS = 2500;
async function search(text: string, { center, origin, radiusKm = 1.5, bbox, via }: PlaceSearchOptions = {}): Promise<PlaceSearchAnswer> {
  const [q, openNow] = splitOpenNow(text.trim());
  if (q.length < 2 || !center) return { category: null, openNow, results: [] };
  const cat = matchCategory(q);
  // the engine when it has places by kind; Photon when it has not, or does not answer within 2.5 s (the search bar
  // waits 4 s in all: Photon is left the time to answer)
  let list = via !== 'photon' && await engineHas('search-tags')
    ? await Promise.race([(cat ? engineNearby(cat, center, origin, radiusKm, bbox) : engineByName(q, center, origin, bbox)).catch(() => null),
      new Promise<null>((ok) => setTimeout(() => ok(null), ENGINE_WAIT_MS))]) : null;
  list ||= cat ? await photonNearby(cat, center, origin, radiusKm, bbox) : await photonByName(q, center, origin, bbox);
  for (const r of list) r.subtitle = subtitle(r);
  return { category: cat ? cat.label : null, openNow, results: list as PlaceSearchResult[] };
}

// ---- Details for the best places of a category (OpenStreetMap has no ratings or photos of its own) ----
// OpenStreetMap's API gives the tags of the places found (website, opening hours, a photo on Wikimedia Commons,
// a Wikidata entry); a second one asks Wikidata for the photo of those that only have an entry there. The engine's
// places come with their details: only their photo may be missing (photoWanted()).
// How well known a place is stands in for its rating: it ranks the places of a category.
interface OsmTags { [k: string]: string | undefined }
type WikidataClaim = { mainsnak?: { datavalue?: { value?: string } } }[];
interface WikidataClaims { entities?: Record<string, { claims?: { P18?: WikidataClaim; P154?: WikidataClaim } }> }
const commonsFile = (file: string) => `https://commons.wikimedia.org/wiki/Special:FilePath/${encodeURIComponent(file.replace(/^File:/i, ''))}?width=400`;

// ---- Pictures from Wikidata: a place's photo (P18), a brand's logo (P154) ----
/** 'Q72:P18' → the picture's URL, '' when the item has none. Kept for the page's life: typing asks for the same ones. */
const wikidataSeen = new Map<string, string>();
/** Pictures of Wikidata items: 'Q72:P18' → URL for those that have one. At most 40 items are asked for at a time. */
export async function wikidataImages(wanted: [qid: string, prop: 'P18' | 'P154'][]): Promise<Map<string, string>> {
  const ask = [...new Set(wanted.map(([q]) => q).filter((q) => /^Q\d+$/.test(q) && !wikidataSeen.has(`${q}:P18`)))].slice(0, 40);
  if (ask.length) {
    try {
      const data = await getJSON<WikidataClaims>(
        `https://www.wikidata.org/w/api.php?action=wbgetentities&props=claims&format=json&origin=*&ids=${ask.join('|')}`, { signal: AbortSignal.timeout(5000) });
      for (const q of ask) {
        const claims = data.entities?.[q]?.claims;
        for (const prop of ['P18', 'P154'] as const) {
          const file = claims?.[prop]?.[0]?.mainsnak?.datavalue?.value;
          wikidataSeen.set(`${q}:${prop}`, file ? commonsFile(file) : '');
        }
      }
    } catch (e) { /* no pictures from Wikidata this time */ }
  }
  const found = new Map<string, string>();
  for (const [q, prop] of wanted) {
    const url = wikidataSeen.get(`${q}:${prop}`);
    if (url) found.set(`${q}:${prop}`, url);
  }
  return found;
}
const OSM_TYPES = { N: 'node', W: 'way', R: 'relation' } as const;
/** One of the engine's places whose photo Wikidata may have and the engine has not: from an engine without
 *  "search-pictures" (picturesInEngine()), a place with a Wikidata item and no photo. */
const photoWanted = (r: PlaceSearchResult) => !!r.details && !r.photo && !!r.info?.wikidata && !picturesInEngine();
/** enrich() has something to look up for this list. */
const wantsDetails = (list: PlaceSearchResult[]) => list.some((r) => (!r.details && /^osm:[NWR]\d+$/.test(r.id)) || photoWanted(r));
async function enrich(list: PlaceSearchResult[]): Promise<PlaceSearchResult[]> {
  const osm = list.filter((r) => r.source === 'osm' && /^osm:[NWR]\d+$/.test(r.id) && !r.details);
  const engine = list.filter(photoWanted);
  if (!osm.length && !engine.length) return list;
  const ids: Record<keyof typeof OSM_TYPES, string[]> = { N: [], W: [], R: [] };
  for (const r of osm) ids[r.id[4] as keyof typeof OSM_TYPES].push(r.id.slice(5));
  const wikidata: Record<string, PlaceSearchResult[]> = {};
  for (const r of engine) (wikidata[r.info!.wikidata!] ||= []).push(r);
  type Elements = { elements?: { type: string; id: number; tags?: OsmTags }[] };
  const types = (Object.keys(OSM_TYPES) as (keyof typeof OSM_TYPES)[]).filter((t) => ids[t].length);
  const tagsById = new Map<string, OsmTags>();
  const keep = (data: Elements) => { for (const e of data.elements || []) tagsById.set(`osm:${e.type[0].toUpperCase()}${e.id}`, e.tags || {}); };
  // OpenStreetMap's own API: fast, one request per type (nodes, ways, relations). A type whose request fails (one of
  // them deleted since Photon's copy: the API then answers nothing for all of them) has no details this time.
  await Promise.all(types.map((t) => getJSON<Elements>(
    `https://api.openstreetmap.org/api/0.6/${OSM_TYPES[t]}s.json?${OSM_TYPES[t]}s=${ids[t].join(',')}`, { signal: AbortSignal.timeout(5000) })
    .then(keep, (e) => console.warn('No details for the places found', e))));
  for (const r of osm) {
    const t = tagsById.get(r.id) || {};
    const site = t.website || t['contact:website'] || '';
    r.website = /^https?:\/\//.test(site) ? site : site ? 'https://' + site : '';
    r.hours = t.opening_hours || '';
    r.phone = t.phone || t['contact:phone'] || '';
    r.wheelchair = t.wheelchair || '';
    const open = openState(r.hours);
    r.openNow = open ? open.open : null;
    r.openText = open ? open.text : '';
    const image = t.image && /^https?:\/\/.+\.(jpe?g|png|webp)$/i.test(t.image) ? t.image : '';
    r.photo = image || (t.wikimedia_commons && /^File:/i.test(t.wikimedia_commons) ? commonsFile(t.wikimedia_commons) : '');
    if (!r.photo && t.wikidata) (wikidata[t.wikidata] ||= []).push(r);
    const extra = t.cuisine ? t.cuisine.split(';')[0].replace(/_/g, ' ') : t.stars ? `${t.stars}★ hotel` : '';
    if (extra && !r.category.toLowerCase().includes(extra.toLowerCase())) r.category = r.category ? `${r.category}, ${extra}` : extra;
    // well known: on Wikidata, with a photo, a website, its opening hours, more of its details mapped
    r.score = (t.wikidata ? 3 : 0) + (r.photo ? 2 : 0) + (r.website ? 1.5 : 0) + (r.hours ? 1 : 0)
      + (t.stars ? (+t.stars || 0) * 0.4 : 0) + Math.min(Object.keys(t).length, 25) / 10;
    r.details = true;
  }
  const photos = await wikidataImages(Object.keys(wikidata).map((q) => [q, 'P18']));
  for (const [key, url] of photos) for (const r of wikidata[key.split(':')[0]]) { r.photo = url; r.score = (r.score || 0) + 2; }
  return list;
}

// What stands at a point, for a pin dropped on the map: the place it is on, else the nearest address
// ("Kramgasse 12"), "Near …" when that is some way off. The engine's Reverse when it has "reverse-poi", else Photon's.
async function reverse(lngLat: LngLat, { via }: { via?: 'engine' | 'photon' } = {}) {
  if (via !== 'photon' && await engineHas('reverse-poi')) {
    const p = await KANTE.reverse(coord(lngLat)).catch(() => null);
    // (no distance: the engine knows nothing there, "Pinned location", as beyond the border: Photon is asked)
    if (p && p.distM != null) return engineLabel(p, lngLat);
  }
  const params = new URLSearchParams({ lat: lngLat[1].toFixed(5), lon: lngLat[0].toFixed(5), lang: (window.APP_LANG?.pick(['de', 'fr', 'en']) ?? 'en') });
  const data = await getJSON<PhotonAnswer>(`${PHOTON}reverse?${params}`);
  const f = (data.features || [])[0];
  const p = f && f.properties;
  if (!p) return null;
  const far = distance(lngLat, f.geometry.coordinates);
  const street = [p.street, p.housenumber].filter(Boolean).join(' ');
  const town = p.city || p.town || p.village || p.locality || p.district || '';
  const named = p.name && !SKIP_KEYS.has(p.osm_key) && far < 30 ? p.name : '';
  const label = named || street || p.name || town;
  return label ? { title: far > 80 ? `Near ${label}` : label } : null;
}

/** The label of the engine's Reverse: its name, "Near …" beyond 80 m. The building address register numbers a house's
 *  outbuildings after it ("Erlenring 11.1", a garage of number 11): such a pin is labelled as the house. (Engines
 *  since December 2026 name it so themselves; this is for one built before.) */
function engineLabel(p: Place, at: LngLat): { title: string } | null {
  if (!p.name) return null;
  // (a place under the pin has its kind, `tag`: its name stays as it is, "Studio 2.1")
  const name = p.kind === EngineKind.POI || p.tag ? p.name : p.name.replace(/(\s\d+\s?[a-z]?)\.\d+$/i, '$1');
  const far = p.distM ?? (p.kind === EngineKind.COORD ? 0 : distance(at, ll(p.pos)));
  return { title: far > 80 ? `Near ${name}` : name };
}

export const PlaceSearch = {
  /** Places for what was typed: the nearest of a kind for a category word, else places with that name. */
  search,
  /** What the place card shows: what the row knows, else OpenStreetMap's tags and Wikidata's photo. */
  details,
  /** What stands at a point ('Kramgasse 12', 'Near Bärenpark'), or null when nothing is known there. */
  reverse,
  /** OpenStreetMap places: adds website, opening hours, a photo and a score from OpenStreetMap and Wikidata (in place);
   *  the engine's: Wikidata's photo, when its engine may lack it. */
  enrich,
  /** enrich() would add something to this list. */
  wantsDetails,
  /** The kind of place a text asks for ('Pharmacies' for "apotheke"), or null. whole: only by a whole word of it, not
   *  by its start ("restau", "Chur" → Churches). */
  matchCategory: (t: string, whole = false): string | null => { const c = matchCategory(t, whole); return c ? c.label : null; },
  /** The credit line to show with results. */
  attribution: 'Places © OpenStreetMap contributors',
  /** Metres in words: '120 m', '1.4 km', '12 km'. */
  formatDistance,
};
