// Place search for the search bar: restaurants, cafés, shops, pharmacies, toilets, museums, … anything with a
// name on the map, like Google Maps. The page then plans the trip there with its own journey planner.
//
// Two sources:
// - OpenStreetMap through Photon (photon.komoot.io): free, no key. Category words ("restaurant", "Apotheke",
//   "toilet", …) list the nearest places of that kind; anything else is searched by name ("Migros", "Einstein
//   Kaffee", "Zentrum Paul Klee"), nearest first. Details (website, hours, phone, a photo) come from OpenStreetMap's
//   API and Wikidata (enrich(), details()).
// - Google Places API (New), when config.js sets a key. Built to stay inside Google's free monthly caps (per SKU:
//   Essentials 10,000, Pro 5,000, Enterprise 1,000 requests; docs/places-data.md):
//     typing        Autocomplete (New) with a session token (Essentials; free when the session ends in Details)
//     results list  Text Search with Pro fields only (name, point, kind, address): no rating, hours or photos
//     opening one   Place Details with rating, price, hours, phone, website, photos and reviews (Enterprise +
//                   Atmosphere), once per place and page; its photos load one at a time, when shown
//   A daily budget per SKU on this device (DAILY, about a 31st of each cap) and Google's own "quota exceeded"
//   switch to OpenStreetMap and to the Maps Embed API (free, no limit) for the rest of the day.
//   googlePlacesMode: 'embed' never calls the Places API: OpenStreetMap everywhere, Google's own card (Embed) on a
//   place. Anything that fails at Google falls back to OpenStreetMap.
//
// PlaceSearch.search(text, { center, origin, radiusKm, bbox, google }) → Promise<{ category, openNow, results }>;
//   `center` biases the search (the map view), `origin` is where distances are measured from (you), both [lng, lat].
//   `bbox` [west, south, east, north] keeps only places inside it ("Search this area"). google: false asks
//   OpenStreetMap only (what the search bar does while you type).
// PlaceSearch.suggest(text, { center, origin }) → Google's predictions while you type ([] without Google).
// PlaceSearch.details(place) → what the place card shows. PlaceSearch.resolve(placeId) → a prediction's point.
// PlaceSearch.reverse([lng, lat]) → Promise<{ title } | null>: what stands there ("Kramgasse 12"), for a dropped pin.
//
// This module is what the page needs as it starts and while you type (the category words, "open now", the
// distances in words); the searching itself, Photon's and Google's, is place-search.ts, downloaded when the page
// is idle after the first map view or when it is first used (PlaceSearch below hands each call on to it).
import { load } from './lazy.ts';
import type * as Impl from './place-search.ts';
import type { OpenState } from './opening-hours.ts';

/** Which icon a place gets in the list and on the map. */
export type PlaceKind = 'food' | 'cafe' | 'bar' | 'shop' | 'health' | 'money' | 'toilet' | 'drink' | 'sport' | 'bed'
  | 'building' | 'mountain' | 'nature' | 'station' | 'other';
/** West, south, east, north. */
export type PlaceBbox = [west: number, south: number, east: number, north: number];
export interface PlaceSearchOptions {
  /** Where to search: the middle of the map. Without it nothing is found. */
  center?: LngLat;
  /** Where distances are measured from (you). Left out: results carry no distance. */
  origin?: LngLat | null;
  /** How far around `center` nearby places are looked for at first (1.5 when left out). */
  radiusKm?: number;
  /** Only places inside it ("Search this area"). */
  bbox?: PlaceBbox | null;
  /** false: OpenStreetMap only, even with a Google key (while typing: Google's predictions come from suggest()). */
  google?: boolean;
}
export interface PlaceSearchResult {
  title: string;
  /** Distance, category, rating, open or closed, address: '120 m · Café · Kramgasse 12, Bern'. */
  subtitle: string;
  /** In words ('Café', 'Fast food'), or ''. */
  category: string;
  address: string;
  kind: PlaceKind;
  lngLat: LngLat;
  origin: 'place';
  source: 'osm' | 'google';
  /** 'osm:N123456', 'google:ChIJ…' */
  id: string;
  /** Metres from `origin`, or null when no origin was given. */
  distance: number | null;
  /** OpenStreetMap: it is a building, not the shop or office in it. */
  building?: boolean;
  /** Google, once its details are known: stars, 1 to 5. */
  rating?: number | null;
  /** Open at this moment (Google after details, OpenStreetMap when its hours are understood); null: unknown. */
  openNow?: boolean | null;
  /** 'Open · Closes 22:00', when known. */
  openText?: string;
  /** Google, once its details are known: how many people rated it. */
  ratingCount?: number;
  /** Google, once its details are known: 1 (inexpensive) to 4 (very expensive). */
  priceLevel?: number | null;
  /** Its website, '' when none is known (Google, or OpenStreetMap after enrich()). */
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
  /** Website, photo and score have been looked up (always for Google, after enrich() for OpenStreetMap). */
  details?: boolean;
}
export interface PlaceSearchAnswer {
  /** The kind of place the text asked for ('Restaurants' for "restaurant near me"), or null for a name. */
  category: string | null;
  /** "open now" was asked ("pharmacy open now", "Apotheke jetzt offen"): Google lists only open ones; for
   *  OpenStreetMap's the list keeps those open or of unknown hours, open ones first (openFirst()). */
  openNow: boolean;
  results: PlaceSearchResult[];
}
/** A prediction of Google's while typing: a name and where it is, but no point yet (resolve() or details()). */
export interface PlacePrediction {
  placeId: string;
  title: string;
  /** 'Spitalgasse 4, Bern' */
  subtitle: string;
  kind: PlaceKind;
  /** Metres from `origin`, when given. */
  distance: number | null;
}
/** A photo on the place card: from Google (`googleName`, fetched only when shown: googlePhoto()) or a free one (`url`). */
export interface PlacePhoto {
  url?: string;
  googleName?: string;
  /** Who took it, each with a link to them (Google requires the credit wherever the photo is shown large). */
  credits?: { name: string; uri: string }[];
  /** The photo on Google Maps. */
  mapsUri?: string;
  /** A brand's logo rather than a photo of the place. */
  logo?: boolean;
}
export interface PlaceReview {
  author: string;
  authorUri: string;
  avatar: string;
  /** The review on Google Maps. */
  mapsUri: string;
  rating: number;
  /** '3 weeks ago' */
  when: string;
  text: string;
}
/** What the place card shows. Every list may be empty and every text '': the card leaves those parts out. */
export interface PlaceDetails {
  source: 'google' | 'osm';
  title: string;
  category: string;
  address: string;
  /** Where it is, when the details say (a prediction's place). */
  lngLat: LngLat | null;
  rating: number | null;
  ratingCount: number;
  priceLevel: number | null;
  /** 'CHF 20–40' (Google's price range), '' when not known. */
  priceRange: string;
  open: OpenState | null;
  /** 'Monday: 08:00–18:00', … */
  weekHours: string[];
  /** OpenStreetMap's hours as mapped, when weekHours could not be written from them. */
  hoursText: string;
  phone: string;
  website: string;
  /** One line about it (Google's editorial summary). */
  summary: string;
  wheelchair: string;
  photos: PlacePhoto[];
  reviews: PlaceReview[];
  /** Its page on Google Maps. */
  mapsUri: string;
  /** Google's own card for it in an iframe (Maps Embed API: free), '' without a key. */
  embed: string;
  /** Google's details could not be had now (daily budget used, quota, failure): what is shown is OpenStreetMap's. */
  limited: boolean;
}
/** What details() is given: a place found by search, a row of the search bar, or a prediction. */
export interface PlaceRef {
  title: string;
  category?: string;
  address?: string;
  lngLat?: LngLat | null;
  /** 'osm:N123' (its OpenStreetMap tags are fetched), 'google:ChIJ…' */
  id?: string;
  /** Google's id, when known (a prediction, a Google result, or a row a Google prediction matched). */
  googleId?: string;
  /** What the row already knows (the engine's places, our own places): used as it is, without a request. */
  info?: { openingHours?: string; website?: string; phone?: string; image?: string; wikidata?: string; cuisine?: string; wheelchair?: string };
  photo?: string;
  photoIsLogo?: boolean;
}


/** What config.js says about Google (read when asked: the tests change it between imports). */
export function placesConfig() {
  const config = window.APP_CONFIG || {};
  const key = (config.googlePlacesKey || '').trim();
  /** The Places API (web service) is asked: a key, and not the Embed-only mode. */
  const api = !!key && config.googlePlacesMode !== 'embed';
  return { config, key, api };
}
const { key: GOOGLE_KEY, api: GOOGLE_API } = placesConfig();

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
  { label: 'Police', words: ['police', 'polizei', 'polizia'], tags: ['amenity:police'] },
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

export const fold = (s: string) => s.toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/\s+/g, ' ').trim();
export const NEARBY = /\s*\b(near me|nearby|near by|around me|close by|close to me|in der nahe|in meiner nahe|pres de moi|vicino)\s*$/;

// each category's words folded, once (matchCategory() runs on every key typed)
const FOLDED = CATEGORIES.map((c) => c.words.map((w) => [w, fold(w)] as const));
export function matchCategory(text: string) {
  const q = fold(text).replace(NEARBY, '').replace(/^(the |a |an |some )/, '').replace(/^(closest|nearest|next|nachste[rsn]?|naechste[rsn]?) /, '');
  if (!q) return null;
  let i = FOLDED.findIndex((ws) => ws.some(([, f]) => f === q));
  // while typing: "restau" → Restaurants (a word long enough not to be the start of a name by chance)
  if (i < 0 && q.length >= 4) i = FOLDED.findIndex((ws) => ws.some(([w, f]) => w.length > q.length && f.startsWith(q)));
  return i < 0 ? null : CATEGORIES[i];
}

/** Metres in words: '120 m', '1.4 km', '12 km'. */
export const formatDistance = (m: number) => (m < 950 ? `${Math.max(10, Math.round(m / 10) * 10)} m` : m < 9950 ? `${(m / 1000).toFixed(1)} km` : `${Math.round(m / 1000)} km`);

// "open now" in the words people type: asked of Google (openNow), and the list keeps open places first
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

// The searching (place-search.ts), downloaded once: tried again at the next call after a failure
let impl: typeof Impl | null = null;
let loading: Promise<typeof Impl> | null = null;
function searching(): Promise<typeof Impl> {
  loading ||= load(import.meta.url, () => import('./place-search.ts')).then((m) => (impl = m), (e: unknown) => { loading = null; throw e; });
  return loading;
}
/** Gets the searching ready ahead (the page idle after the first view, the search field focused). */
export function preloadPlaceSearch(): void { searching().catch(() => {}); }

type Search = typeof Impl.PlaceSearch;
export const PlaceSearch = {
  /** Places for what was typed: the nearest of a kind for a category word, else places with that name. */
  search: (...a: Parameters<Search['search']>) => searching().then((m) => m.PlaceSearch.search(...a)),
  /** Google's predictions while typing ([] without Google, under 3 letters, or once today's budget is used). */
  suggest: (...a: Parameters<Search['suggest']>) => searching().then((m) => m.PlaceSearch.suggest(...a)),
  /** Ends a typing session without a pick (field closed or cleared): the next keystroke starts a new one. */
  endSession: (): void => { if (impl) impl.PlaceSearch.endSession(); },
  /** A prediction's point, for the start of a trip (the cheapest Place Details). */
  resolve: (...a: Parameters<Search['resolve']>) => searching().then((m) => m.PlaceSearch.resolve(...a)),
  /** What the place card shows: Google's details for a Google place (asked once), else OpenStreetMap's. */
  details: (...a: Parameters<Search['details']>) => searching().then((m) => m.PlaceSearch.details(...a)),
  /** A Google photo's address to show, `px` wide: fetched (and counted) once per page, '' over budget or on failure. */
  photo: (...a: Parameters<Search['photo']>) => searching().then((m) => m.PlaceSearch.photo(...a)),
  /** A Google photo's address if it has been fetched already (no request), else ''. */
  photoKnown: (name: string, px: number): string => (impl ? impl.PlaceSearch.photoKnown(name, px) : ''),
  /** Google's details of a place opened on this page, if any (what the list then shows of it). */
  seen: (googleId: string): PlaceDetails | null => (impl ? impl.PlaceSearch.seen(googleId) : null),
  /** What stands at a point ('Kramgasse 12', 'Near Bärenpark'), or null when nothing is known there. */
  reverse: (...a: Parameters<Search['reverse']>) => searching().then((m) => m.PlaceSearch.reverse(...a)),
  /** OpenStreetMap places: adds website, opening hours, a photo and a score from OpenStreetMap and Wikidata (in place). */
  enrich: (...a: Parameters<Search['enrich']>) => searching().then((m) => m.PlaceSearch.enrich(...a)),
  /** The kind of place a text asks for ('Pharmacies' for "apotheke"), or null. */
  matchCategory: (t: string): string | null => { const c = matchCategory(t); return c ? c.label : null; },
  /** Where search() looks first: 'google' with a key (not in the Embed-only mode), else 'osm'. */
  source: GOOGLE_API ? 'google' : 'osm',
  /** A Google key is set: place cards can show Google's own card (Embed), even in the Embed-only mode. */
  embedAvailable: !!GOOGLE_KEY,
  /** The credit line to show with results. */
  attribution: GOOGLE_API ? 'Google Maps' : 'Places © OpenStreetMap contributors',
  /** Metres in words: '120 m', '1.4 km', '12 km'. */
  formatDistance,
};
/** Wikidata's pictures (P18) and logos (P154) of these items, by item. */
export const wikidataImages = (...a: Parameters<typeof Impl.wikidataImages>) => searching().then((m) => m.wikidataImages(...a));
