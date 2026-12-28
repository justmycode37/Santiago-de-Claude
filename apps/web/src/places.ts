import { distKm } from './geo.ts';
import { openState, weekLines, type OpenState } from './opening-hours.ts';
import { KANTE } from './engine.ts';
import { PlaceKind as EngineKind, coord, ll, placeInfo, type Place, type PlaceInfo } from './kante-api.ts';
export type PlaceKind =
  | 'food'
  | 'cafe'
  | 'bar'
  | 'shop'
  | 'health'
  | 'money'
  | 'toilet'
  | 'drink'
  | 'sport'
  | 'bed'
  | 'building'
  | 'mountain'
  | 'nature'
  | 'station'
  | 'other';
export type PlaceBbox = [west: number, south: number, east: number, north: number];
interface PlaceSearchOptions {
  center?: LngLat;
  origin?: LngLat | null;
  radiusKm?: number;
  bbox?: PlaceBbox | null;
  via?: 'engine' | 'photon';
}
export interface PlaceSearchResult {
  title: string;
  subtitle: string;
  category: string;
  address: string;
  kind: PlaceKind;
  lngLat: LngLat;
  origin: 'place';
  source: 'osm';
  id: string;
  distance: number | null;
  building?: boolean;
  openNow?: boolean | null;
  openText?: string;
  website?: string;
  photo?: string;
  hours?: string;
  phone?: string;
  wheelchair?: string;
  score?: number;
  prominence?: number;
  details?: boolean;
  info?: PlaceInfo;
  unnamed?: boolean;
}
export interface PlaceSearchAnswer {
  category: string | null;
  openNow: boolean;
  results: PlaceSearchResult[];
}
export interface PlacePhoto {
  url: string;
  logo?: boolean;
}
export interface PlaceDetails {
  title: string;
  category: string;
  address: string;
  lngLat: LngLat | null;
  open: OpenState | null;
  weekHours: string[];
  hoursText: string;
  phone: string;
  website: string;
  summary: string;
  wheelchair: string;
  photos: PlacePhoto[];
}
export interface PlaceRef {
  title: string;
  category?: string;
  address?: string;
  lngLat?: LngLat | null;
  id?: string;
  kanteId?: string;
  info?: PlaceInfo;
  photo?: string;
  photoIsLogo?: boolean;
}
type Found = Omit<PlaceSearchResult, 'subtitle'> & { subtitle?: string };
type Origin = LngLat | null | undefined;
type Bbox = PlaceBbox | null | undefined;
type OsmTags = Record<string, string | undefined>;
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
type PhotonAnswer = { features?: { geometry: { coordinates: LngLat }; properties?: PhotonProperties }[] };
type WikidataClaims = {
  entities?: Record<
    string,
    { claims?: Record<'P18' | 'P154', { mainsnak?: { datavalue?: { value?: string } } }[] | undefined> }
  >;
};
const PHOTON = 'https://photon.komoot.io/',
  UNNAMED_M = 250,
  ENGINE_WAIT_MS = 2500,
  SAME_PLACE_M = 150;
const COUNTRIES = new Set(['CH', 'LI']),
  OSM_TYPES = { N: 'node', W: 'way', R: 'relation' } as const;
const SKIP_KEYS = new Set('highway information boundary place landuse natural waterway power barrier route'.split(' '));
const WHEEL: Record<string, string> = {
  yes: 'Wheelchair accessible',
  limited: 'Partly wheelchair accessible',
  no: 'Not wheelchair accessible',
};
const TOWN_RE =
  /migra|einwohner|bev[oö]lkerung|population|integration|gemeinde|stadtverwaltung|commune|ausl[aä]nder|zivilstand|etat civil|state secretariat|sem\b/i;
export const CATEGORIES: { label: string; words: string[]; tags: string[]; names?: RegExp }[] = (
  'Restaurants|restaurant,restaurants,ristorante,gaststatte,beiz,dinner,lunch|amenity:restaurant\n' +
  'Food|food,eat,essen,manger,mangiare,hungry|amenity:restaurant amenity:fast_food amenity:cafe amenity:food_court\n' +
  'Fast food|fast food,fastfood,takeaway,take away,imbiss,snack|amenity:fast_food\n' +
  'Cafés|cafe,cafes,coffee,kaffee,cafeteria,tea room,tearoom,breakfast,fruhstuck|amenity:cafe\n' +
  'Bars|bar,bars,pub,pubs,beer,bier,drinks,biergarten|amenity:bar amenity:pub amenity:biergarten\n' +
  'Bakeries|bakery,bakeries,backerei,beck,boulangerie,panetteria,bread,brot|shop:bakery\n' +
  'Ice cream|ice cream,gelato,glace,glacé,eis,gelateria|amenity:ice_cream shop:ice_cream\n' +
  'Supermarkets|supermarket,supermarkets,supermarkt,grocery,groceries,lebensmittel,einkaufen,epicerie,supermarche,supermercato|shop:supermarket shop:convenience\n' +
  'Kiosks|kiosk,kiosks,convenience,tabak|shop:kiosk shop:convenience shop:newsagent\n' +
  'Shopping|shopping,mall,shopping centre,shopping center,einkaufszentrum,department store,warenhaus|shop:mall shop:department_store\n' +
  'Clothes|clothes,clothing,kleider,fashion,vetements|shop:clothes shop:shoes\n' +
  'Pharmacies|pharmacy,pharmacies,apotheke,pharmacie,farmacia,drugstore,drogerie,chemist|amenity:pharmacy shop:chemist\n' +
  'Hospitals|hospital,hospitals,spital,krankenhaus,hopital,ospedale,emergency,notfall,urgences|amenity:hospital\n' +
  'Doctors|doctor,doctors,arzt,medecin,medico,clinic,klinik,praxis,gp|amenity:doctors amenity:clinic\n' +
  'Dentists|dentist,dentists,zahnarzt,dentiste,dentista|amenity:dentist\n' +
  'Toilets|toilet,toilets,wc,restroom,restrooms,bathroom,toilette,toiletten,gabinetto|amenity:toilets\n' +
  'Drinking water|drinking water,water fountain,fountain,brunnen,trinkwasser,fontaine|amenity:drinking_water amenity:fountain\n' +
  'Cash machines|atm,atms,cash,bancomat,geldautomat,cash machine,postomat|amenity:atm\n' +
  'Banks|bank,banks,banque,banca|amenity:bank\n' +
  'Post offices|post office,post,poste,posta,postfiliale|amenity:post_office\n' +
  'Town halls & migration offices|town hall,townhall,town halls,immigration office,migration office,immigration,migrationsamt,migrationsdienst,' +
  'einwohnerdienste,einwohnerkontrolle,gemeindeverwaltung,residence permit,permit,mairie,municipio,integration office|amenity:townhall office:government|1\n' +
  'Police|police,polizei,polizia,police station,polizeiposten,polizeiwache,polizeistation,poste de police,gendarmerie,commissariat|amenity:police\n' +
  'Hotels|hotel,hotels,hostel,hostels,accommodation,unterkunft,albergo,b&b,guest house|tourism:hotel tourism:hostel tourism:guest_house tourism:motel\n' +
  'Museums|museum,museums,musee,museo,gallery,galerie|tourism:museum tourism:gallery\n' +
  'Sights|sights,attraction,attractions,sightseeing,sehenswurdigkeit,viewpoint,aussicht|tourism:attraction tourism:viewpoint\n' +
  'Parks|park,parks,parc,parco,garden,garten|leisure:park leisure:garden\n' +
  'Playgrounds|playground,playgrounds,spielplatz,place de jeux|leisure:playground\n' +
  'Libraries|library,libraries,bibliothek,bibliotheque,biblioteca|amenity:library\n' +
  'Gyms|gym,gyms,fitness,fitnesscenter,sport centre,sports centre|leisure:fitness_centre leisure:sports_centre\n' +
  'Swimming|swimming,swimming pool,pool,schwimmbad,hallenbad,freibad,badi,piscine,piscina|leisure:swimming_pool leisure:water_park amenity:public_bath\n' +
  'Cinemas|cinema,cinemas,kino,movies,cinema|amenity:cinema\n' +
  'Theatres|theatre,theater,theatres,concert,konzert|amenity:theatre amenity:arts_centre\n' +
  'Schools|school,schools,schule,ecole,scuola|amenity:school\n' +
  'Universities|university,universities,uni,universitat,universite,college,hochschule|amenity:university amenity:college\n' +
  'Churches|church,churches,kirche,eglise,chiesa,mosque,moschee,synagogue,temple,place of worship|amenity:place_of_worship\n' +
  'Hairdressers|hairdresser,hairdressers,barber,coiffeur,friseur,haircut|shop:hairdresser\n' +
  'Laundry|laundry,laundrette,waschsalon,laverie|shop:laundry shop:dry_cleaning\n' +
  'Parking|parking,car park,parkhaus,parkplatz|amenity:parking\n' +
  'Charging stations|charging,ev charging,charging station,ladestation,e-tankstelle|amenity:charging_station\n' +
  'Petrol stations|petrol,gas station,fuel,tankstelle,station service|amenity:fuel\n' +
  'Bike rental|bike rental,bike sharing,publibike,velo,veloverleih,bicycle rental|amenity:bicycle_rental'
)
  .split('\n')
  .map((line) => {
    const [label, words, tags, hasNames] = line.split('|');
    return { label, words: words.split(','), tags: tags.split(' '), ...(hasNames ? { names: TOWN_RE } : {}) };
  });
const KIND_BY_TYPE: Record<string, PlaceKind> = Object.fromEntries(
  (
    Object.entries({
      food: 'restaurant fast_food food_court meal_takeaway meal_delivery',
      cafe: 'cafe coffee_shop ice_cream bakery ice_cream_shop confectionery pastry tea_house',
      bar: 'bar pub biergarten nightclub night_club wine_bar',
      shop: 'supermarket convenience kiosk mall department_store clothes shoes grocery_store shopping_mall clothing_store store newsagent',
      health: 'chemist pharmacy hospital doctors doctor clinic dentist drugstore',
      money: 'atm bank bureau_de_change',
      toilet: 'toilets',
      drink: 'drinking_water fountain',
      bed: 'hotel hostel guest_house motel lodging apartment camp_site',
      building:
        'museum gallery art_gallery theatre cinema movie_theater arts_centre library place_of_worship church ' +
        'university school college attraction tourist_attraction townhall city_hall post_office police',
      mountain: 'viewpoint',
      nature: 'park garden playground nature_reserve',
      sport: 'public_bath fitness_centre sports_centre swimming_pool water_park gym stadium pitch',
      station: 'station halt train_station transit_station bus_station subway_station',
    }) as [PlaceKind, string][]
  ).flatMap(([k, ws]) => ws.split(' ').map((w) => [w, k])),
);
const LABELS: Record<string, string> = {
  fast_food: 'Fast food',
  cafe: 'Café',
  toilets: 'Toilets',
  doctors: 'Doctor',
  atm: 'Cash machine',
  chemist: 'Drugstore',
  place_of_worship: 'Place of worship',
  fitness_centre: 'Gym',
  sports_centre: 'Sports centre',
  drinking_water: 'Drinking water',
  convenience: 'Convenience store',
  kiosk: 'Kiosk',
  department_store: 'Department store',
  mall: 'Shopping centre',
  clothes: 'Clothes shop',
  hairdresser: 'Hairdresser',
  townhall: 'Town hall',
  government: 'Public office',
  yes: '',
};
const fold = (s: string) => s.toLowerCase().normalize('NFD').replace(/\p{M}/gu, '').replace(/\s+/g, ' ').trim();
const NEARBY =
  /\s*\b(near me|nearby|near by|around me|close by|close to me|in der nahe|in meiner nahe|pres de moi|vicino)\s*$/;
const OPEN_NOW =
  /(^|\s)(open now|opened now|open right now|jetzt offen|jetzt geoffnet|offen jetzt|geoffnet jetzt|ouvert maintenant|ouvert en ce moment|aperto ora|aperto adesso)(\s|$)|\s(geoffnet|offen|ouvert|aperto)$/;
const FOLDED = CATEGORIES.map((c) => c.words.map((w) => [w, fold(w)] as const));
const distance = (a: LngLat, b: LngLat) => distKm(a, b) * 1000,
  round = (x: number) => x.toFixed(3);
const formatDistance = (m: number) =>
  m < 950
    ? `${Math.max(10, Math.round(m / 10) * 10)} m`
    : m < 9950
      ? `${(Math.round(m / 100) / 10).toFixed(1)} km`
      : `${Math.round(m / 1000)} km`;
const kindFor = (...types: (string | undefined)[]): PlaceKind =>
  types.map((t) => t && KIND_BY_TYPE[t]).find(Boolean) || 'other';
const humanize = (v: string) =>
  v in LABELS ? LABELS[v] : (v || '').replace(/_/g, ' ').replace(/^./, (c) => c.toUpperCase());
const bboxOf = (b: PlaceBbox) => ({ southWest: coord([b[0], b[1]]), northEast: coord([b[2], b[3]]) });
const nearCoord = (c: LngLat) => coord([+round(c[0]), +round(c[1])]);
const withScheme = (u: string | undefined) => (!u ? '' : /^https?:\/\//.test(u) ? u : 'https://' + u);
// OpenStreetMap separates several values of a tag with ";": a phone or website is the first of them.
export const firstValue = (s: string | null | undefined): string => (s ? s.split(';')[0].trim() : '');
export const telHref = (phone: string | null | undefined, n = firstValue(phone).replace(/[^\d+]/g, '')): string =>
  /\d/.test(n) ? 'tel:' + n : '';
const commonsFile = (file: string) =>
  `https://commons.wikimedia.org/wiki/Special:FilePath/${encodeURIComponent(file.replace(/^File:/i, ''))}?width=400`;
const photonLang = () =>
  (globalThis as { APP_LANG?: { pick(codes: string[]): string | undefined } }).APP_LANG?.pick(['de', 'fr', 'en']) ??
  'en';
const addExtra = (kind: string, extra: string) =>
  extra && !kind.toLowerCase().includes(extra.toLowerCase()) ? (kind ? `${kind}, ${extra}` : extra) : kind;
const isOsmId = (id: string | undefined) => !!id && /^osm:[NWR]\d+$/.test(id);
const streetOf = (p: PhotonProperties) => [p.street, p.housenumber].filter(Boolean).join(' ');
const townOf = (p: PhotonProperties) => p.city || p.town || p.village || p.locality || p.district || '';
function matchCategory(text: string, whole = false) {
  const q = fold(text)
    .replace(NEARBY, '')
    .replace(/^(the |a |an |some )/, '')
    .replace(/^(closest|nearest|next|nachste[rsn]?|naechste[rsn]?) /, '');
  if (!q) return null;
  let i = FOLDED.findIndex((ws) => ws.some(([, f]) => f === q));
  if (i < 0 && q.length >= 4 && !whole)
    i = FOLDED.findIndex((ws) => ws.some(([w, f]) => w.length > q.length && f.startsWith(q)));
  return i < 0 ? null : CATEGORIES[i];
}
function fromPhoton(f: NonNullable<PhotonAnswer['features']>[number], origin: Origin): Found | null {
  const p = f.properties || ({} as PhotonProperties),
    lngLat = f.geometry.coordinates;
  if (
    !p.name ||
    !COUNTRIES.has(p.countrycode!) ||
    SKIP_KEYS.has(p.osm_key) ||
    (p.osm_key === 'railway' && p.osm_value !== 'station' && p.osm_value !== 'halt')
  )
    return null;
  return {
    title: p.name,
    category: p.osm_key === 'building' ? '' : humanize(p.osm_value),
    address: [streetOf(p), townOf(p)].filter(Boolean).join(', '),
    kind: kindFor(p.osm_value),
    lngLat,
    origin: 'place',
    source: 'osm',
    id: `osm:${p.osm_type}${p.osm_id}`,
    building: p.osm_key === 'building',
    distance: origin ? distance(origin, lngLat) : null,
  };
}
const subtitle = (r: Found) =>
  [
    r.category,
    r.distance != null ? formatDistance(r.distance) : '',
    r.openText ? r.openText.split(' · ')[0] : r.openNow === true ? 'Open' : r.openNow === false ? 'Closed' : '',
    r.address,
  ]
    .filter(Boolean)
    .join(' · ');
function dedupe(list: Found[]) {
  const out: Found[] = [],
    titles: string[] = [];
  for (const r of list) {
    const title = fold(r.title),
      i = out.findIndex((o, k) => titles[k] === title && distance(o.lngLat, r.lngLat) < 80);
    if (i < 0) [out.push(r), titles.push(title)];
    else if (out[i].building && !r.building) out[i] = r;
  }
  return out;
}
const cache = new Map<string, unknown>();
const cachePut = <T>(key: string, data: T): T => (
  cache.size > 200 && cache.delete(cache.keys().next().value!), cache.set(key, data).get(key) as T
);
async function getJSON<T>(url: string, init?: RequestInit): Promise<T> {
  const key = init ? url + init.body : url;
  if (cache.has(key)) return cache.get(key) as T;
  const res = await fetch(url, init);
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return cachePut(key, (await res.json()) as T);
}
async function nearbySearch(
  radiusKm: number,
  bbox: Bbox,
  run: (r: number) => Promise<Found[]>,
  enough: (f: Found[]) => number,
) {
  let found: Found[] = [];
  for (const r of bbox ? [radiusKm] : [radiusKm, Math.max(radiusKm * 4, 5)]) {
    found = await run(r);
    if (enough(found) >= 6 || r >= 25) break;
  }
  return found;
}
const photonFound = (data: PhotonAnswer, origin: Origin) =>
  dedupe((data.features || []).map((f) => fromPhoton(f, origin)).filter(Boolean) as Found[]);
async function photonNearby(
  c: (typeof CATEGORIES)[number],
  center: LngLat,
  origin: Origin,
  radiusKm: number,
  bbox: Bbox,
) {
  const found = await nearbySearch(
    radiusKm,
    bbox,
    async (r) => {
      const params = new URLSearchParams({
        lat: round(center[1]),
        lon: round(center[0]),
        radius: String(Math.min(r, 25)),
        limit: '40',
        lang: photonLang(),
      });
      c.tags.forEach((t) => params.append('osm_tag', t));
      return photonFound(await getJSON<PhotonAnswer>(`${PHOTON}reverse?${params}`), origin).filter(
        (x) => !c.names || x.category === 'Town hall' || c.names.test(x.title),
      );
    },
    (f) => f.length,
  );
  const from = origin || center;
  return found.sort((a, b) => distance(from, a.lngLat) - distance(from, b.lngLat));
}
async function photonByName(text: string, center: LngLat, origin: Origin, bbox: Bbox) {
  const params = new URLSearchParams({
    q: text,
    lat: round(center[1]),
    lon: round(center[0]),
    zoom: '16',
    location_bias_scale: '0.1',
    limit: '40',
    lang: photonLang(),
  });
  if (bbox) params.set('bbox', bbox.map(round).join(','));
  const list = photonFound(await getJSON<PhotonAnswer>(`${PHOTON}api/?${params}`), origin),
    from = origin || center;
  return list
    .map((r, i) => ({ r, score: i * 0.3 + distance(from, r.lngLat) / 1000 }))
    .sort((a, b) => a.score - b.score)
    .map((x) => x.r);
}
async function engineHas(feature: string): Promise<boolean> {
  if (!KANTE.available()) return false;
  if (!KANTE.ok()) await Promise.race([KANTE.ready().catch(() => null), new Promise((ok) => setTimeout(ok, 1500))]);
  return KANTE.has(feature);
}
export const picturesInEngine = (): boolean => KANTE.has('search-pictures');
async function engineSearch(req: Parameters<typeof KANTE.search>[0]) {
  const key = `kante ${JSON.stringify(req)}`;
  return cache.has(key)
    ? (cache.get(key) as Awaited<ReturnType<typeof KANTE.search>>)
    : cachePut(key, await KANTE.search(req));
}
function fromEngine(p: Place, origin: Origin): Found | null {
  if (p.kind !== EngineKind.POI || !p.name) return null;
  const lngLat = ll(p.pos),
    [key = '', value = ''] = (p.tag || '').split(':'),
    [what, ...where] = (p.detail || '').split(' · ');
  const info = placeInfo(p.info) || {},
    hours = info.openingHours || '',
    open = openState(hours);
  const extra = info.cuisine ? info.cuisine.split(', ')[0] : info.stars ? `${info.stars}★ hotel` : '';
  return {
    title: p.name,
    category: key === 'building' ? '' : addExtra(p.category || what || humanize(value), extra),
    address: where.join(' · '),
    kind: kindFor(value, p.icon),
    lngLat,
    origin: 'place',
    source: 'osm',
    id: p.id,
    building: key === 'building',
    distance: origin ? distance(origin, lngLat) : null,
    website: withScheme(firstValue(info.website)),
    hours,
    phone: firstValue(info.phone),
    wheelchair: info.wheelchair || '',
    photo: info.image || '',
    openNow: open ? open.open : null,
    openText: open ? open.text : '',
    score: (p.prominence ?? 0) / 10,
    prominence: p.prominence,
    details: true,
    info,
    unnamed: !!p.category && (p.name === p.category || p.name.startsWith(`${p.category} (`)),
  };
}
export const nearKey = (r: { distance?: number | null; unnamed?: boolean }): number =>
  (r.distance ?? Infinity) + (r.unnamed ? UNNAMED_M : 0);
export const nearestFirst = <T extends { lngLat: LngLat; unnamed?: boolean }>(list: T[], from: LngLat): T[] =>
  list
    .slice()
    .sort(
      (a, b) =>
        nearKey({ distance: distance(from, a.lngLat), unnamed: a.unnamed }) -
        nearKey({ distance: distance(from, b.lngLat), unnamed: b.unnamed }),
    );
export const nearestPool = <T extends { lngLat: LngLat; unnamed?: boolean }>(list: T[], from: LngLat, n = 30): T[] =>
  ((all) =>
    ((near) => [
      ...near,
      ...all
        .filter((r) => !r.unnamed)
        .slice(0, n)
        .filter((r) => !near.includes(r)),
    ])(all.slice(0, n)))(nearestFirst(list, from));
const engineFound = (ps: Place[], origin: Origin) =>
  dedupe(ps.map((p) => fromEngine(p, origin)).filter((f): f is Found => !!f));
const timeout5 = () => ({ signal: AbortSignal.timeout(5000) });
async function engineNearby(
  c: (typeof CATEGORIES)[number],
  center: LngLat,
  origin: Origin,
  radiusKm: number,
  bbox: Bbox,
) {
  const found = await nearbySearch(
    radiusKm,
    bbox,
    async (r) => {
      const area = bbox ? { within: bboxOf(bbox) } : { radiusM: Math.round(Math.min(r, 25) * 1000) };
      const data = await engineSearch({ q: '', near: nearCoord(center), tags: c.tags, limit: 40, named: 40, ...area });
      return engineFound(
        data.results.filter((p) => !c.names || p.tag === 'amenity:townhall' || c.names.test(p.name)),
        origin,
      );
    },
    (f) => f.filter((x) => !x.unnamed).length,
  );
  return nearestFirst(found, origin || center);
}
async function engineByName(text: string, center: LngLat, origin: Origin, bbox: Bbox) {
  const data = await engineSearch({
    q: text,
    near: nearCoord(center),
    limit: 30,
    ...(bbox ? { within: bboxOf(bbox) } : {}),
  });
  return engineFound(
    data.results.filter((p) => !SKIP_KEYS.has((p.tag || '').split(':')[0]) && p.category !== 'Postcode'),
    origin,
  );
}
/** The engine's record of a place kept by its name and point only (the history, the saved places): by its id, else the nearest of its name. */
async function lookUp({ title, lngLat, kanteId }: PlaceRef): Promise<Found | null> {
  if (!lngLat || !KANTE.available()) return null;
  const [x, y] = lngLat,
    near = await engineByName(title, lngLat, lngLat, [x - 0.003, y - 0.002, x + 0.003, y + 0.002]).catch(() => []);
  return (
    near.find((f) => !!kanteId && f.id === kanteId) ||
    nearestFirst(
      near.filter((f) => fold(f.title) === fold(title) && distance(lngLat, f.lngLat) < SAME_PLACE_M),
      lngLat,
    )[0] ||
    null
  );
}
async function details(ref: PlaceRef): Promise<PlaceDetails> {
  const kept = ref.info || ref.id ? null : await lookUp(ref);
  const r = kept
    ? {
        ...ref,
        id: kept.id,
        info: kept.info,
        photo: ref.photo || kept.photo,
        category: kept.category || ref.category,
        address: ref.address || kept.address,
      }
    : ref;
  const info = { ...(r.info || {}) };
  let photo = r.photo || info.image || '',
    logo = !!(r.photoIsLogo && photo);
  if (isOsmId(r.id)) {
    const [found] = await enrich([
      {
        title: r.title,
        subtitle: '',
        category: r.category || '',
        address: r.address || '',
        kind: 'other',
        lngLat: r.lngLat || [0, 0],
        origin: 'place',
        source: 'osm',
        id: r.id!,
        distance: null,
      },
    ]).catch(() => [null]);
    if (found) {
      for (const [k, fk] of [
        ['openingHours', 'hours'],
        ['website', 'website'],
        ['phone', 'phone'],
        ['wheelchair', 'wheelchair'],
      ] as const)
        info[k] ||= found[fk];
      photo ||= found.photo || '';
    }
  } else if (!photo && info.wikidata && !picturesInEngine())
    [photo, logo] = [(await wikidataImages([[info.wikidata, 'P18']])).get(`${info.wikidata}:P18`) || '', false];
  if (!photo && info.logo) [photo, logo] = [info.logo, true];
  if (!photo && kept && info.brandWikidata && !picturesInEngine())
    // (as a search's results get theirs: `fillPhotos()`)
    [photo, logo] = [
      (await wikidataImages([[info.brandWikidata, 'P154']])).get(`${info.brandWikidata}:P154`) || '',
      true,
    ];
  const week = weekLines(info.openingHours);
  return {
    title: r.title,
    category: r.category || '',
    address: r.address || '',
    lngLat: r.lngLat || null,
    open: openState(info.openingHours),
    weekHours: week,
    hoursText: week.length ? '' : info.openingHours || '',
    phone: firstValue(info.phone),
    website: withScheme(firstValue(info.website)),
    summary: info.cuisine ? info.cuisine[0].toUpperCase() + info.cuisine.slice(1) : '',
    wheelchair: (info.wheelchair && WHEEL[info.wheelchair]) || '',
    photos: photo ? [{ url: photo, logo }] : [],
  };
}
/** `details()` for `show`, and again once the engine is ready, for a place to look up that it could not answer for yet. */
async function showDetails(r: PlaceRef, show: (d: PlaceDetails) => void): Promise<void> {
  const early = !r.info && !r.id && !KANTE.ok(),
    d = await details(r).catch(() => null);
  if (d) show(d);
  if (!early || (d && (d.phone || d.website || d.hoursText || d.weekHours.length || d.photos.length))) return;
  const again = () => void details(r).then(show, () => {});
  if (KANTE.ok()) return again();
  const off = KANTE.onMeta(() => (off(), again()));
}
export function splitOpenNow(text: string): [string, boolean] {
  const f = fold(text),
    m = OPEN_NOW.exec(f),
    rest = m ? (f.slice(0, m.index) + ' ' + f.slice(m.index + m[0].length)).replace(/\s+/g, ' ').trim() : '';
  return rest ? [rest, true] : [text, false];
}
export const openFirst = <T extends { openNow?: boolean | null }>(list: T[]): T[] => [
  ...list.filter((r) => r.openNow === true),
  ...list.filter((r) => r.openNow == null),
];
async function search(
  text: string,
  { center, origin, radiusKm = 1.5, bbox, via }: PlaceSearchOptions = {},
): Promise<PlaceSearchAnswer> {
  const [q, openNow] = splitOpenNow(text.trim());
  if (q.length < 2 || !center) return { category: null, openNow, results: [] };
  const c = matchCategory(q);
  const engineAsk = () =>
    (c ? engineNearby(c, center, origin, radiusKm, bbox) : engineByName(q, center, origin, bbox)).catch(() => null);
  let list =
    via !== 'photon' && (await engineHas('search-tags'))
      ? await Promise.race([engineAsk(), new Promise<null>((ok) => setTimeout(() => ok(null), ENGINE_WAIT_MS))])
      : null;
  list ||= c ? await photonNearby(c, center, origin, radiusKm, bbox) : await photonByName(q, center, origin, bbox);
  for (const r of list) r.subtitle = subtitle(r);
  return { category: c ? c.label : null, openNow, results: list as PlaceSearchResult[] };
}
const wikidataSeen = new Map<string, string>();
export async function wikidataImages(wanted: [qid: string, prop: 'P18' | 'P154'][]): Promise<Map<string, string>> {
  const ask = [
    ...new Set(wanted.map(([q]) => q).filter((q) => /^Q\d+$/.test(q) && !wikidataSeen.has(`${q}:P18`))),
  ].slice(0, 40);
  if (ask.length)
    try {
      const url = `https://www.wikidata.org/w/api.php?action=wbgetentities&props=claims&format=json&origin=*&ids=${ask.join('|')}`;
      const data = await getJSON<WikidataClaims>(url, timeout5());
      for (const q of ask)
        for (const prop of ['P18', 'P154'] as const) {
          const file = data.entities?.[q]?.claims?.[prop]?.[0]?.mainsnak?.datavalue?.value;
          wikidataSeen.set(`${q}:${prop}`, file ? commonsFile(file) : '');
        }
    } catch {}
  return new Map(
    wanted.flatMap(([q, prop]) => ((u) => (u ? [[`${q}:${prop}`, u] as const] : []))(wikidataSeen.get(`${q}:${prop}`))),
  );
}
const photoWanted = (r: PlaceSearchResult) => !!r.details && !r.photo && !!r.info?.wikidata && !picturesInEngine();
const wantsDetails = (list: PlaceSearchResult[]) => list.some((r) => (!r.details && isOsmId(r.id)) || photoWanted(r));
async function enrich(list: PlaceSearchResult[]): Promise<PlaceSearchResult[]> {
  const osm = list.filter((r) => r.source === 'osm' && isOsmId(r.id) && !r.details),
    engine = list.filter(photoWanted);
  if (!osm.length && !engine.length) return list;
  const ids: Record<keyof typeof OSM_TYPES, string[]> = { N: [], W: [], R: [] },
    wikidata: Record<string, PlaceSearchResult[]> = {};
  for (const r of osm) ids[r.id[4] as keyof typeof OSM_TYPES].push(r.id.slice(5));
  for (const r of engine) (wikidata[r.info!.wikidata!] ||= []).push(r);
  const tagsById = new Map<string, OsmTags>();
  await Promise.all(
    (Object.keys(OSM_TYPES) as (keyof typeof OSM_TYPES)[])
      .filter((t) => ids[t].length)
      .map((t) =>
        getJSON<{ elements?: { type: string; id: number; tags?: OsmTags }[] }>(
          `https://api.openstreetmap.org/api/0.6/${OSM_TYPES[t]}s.json?${OSM_TYPES[t]}s=${ids[t].join(',')}`,
          timeout5(),
        ).then(
          (d) => {
            for (const e of d.elements || []) tagsById.set(`osm:${e.type[0].toUpperCase()}${e.id}`, e.tags || {});
          },
          (e) => console.warn('No details for the places found', e),
        ),
      ),
  );
  for (const r of osm) {
    const t = tagsById.get(r.id) || {},
      open = openState(t.opening_hours || '');
    const image = t.image && /^https?:\/\/.+\.(jpe?g|png|webp)$/i.test(t.image) ? t.image : '';
    const extra = t.cuisine ? t.cuisine.split(';')[0].replace(/_/g, ' ') : t.stars ? `${t.stars}★ hotel` : '';
    Object.assign(r, {
      website: withScheme(firstValue(t.website || t['contact:website'])),
      hours: t.opening_hours || '',
      phone: firstValue(t.phone || t['contact:phone']),
      wheelchair: t.wheelchair || '',
      openNow: open ? open.open : null,
      openText: open ? open.text : '',
      details: true,
      photo:
        image || (t.wikimedia_commons && /^File:/i.test(t.wikimedia_commons) ? commonsFile(t.wikimedia_commons) : ''),
      category: addExtra(r.category, extra),
    });
    if (!r.photo && t.wikidata) (wikidata[t.wikidata] ||= []).push(r);
    r.score =
      (t.wikidata ? 3 : 0) +
      (r.photo ? 2 : 0) +
      (r.website ? 1.5 : 0) +
      (r.hours ? 1 : 0) +
      (t.stars ? (+t.stars || 0) * 0.4 : 0) +
      Math.min(Object.keys(t).length, 25) / 10;
  }
  for (const [key, url] of await wikidataImages(Object.keys(wikidata).map((q) => [q, 'P18'])))
    for (const r of wikidata[key.split(':')[0]]) Object.assign(r, { photo: url, score: (r.score || 0) + 2 });
  return list;
}
async function reverse(lngLat: LngLat, { via }: { via?: 'engine' | 'photon' } = {}) {
  if (via !== 'photon' && (await engineHas('reverse-poi'))) {
    const p = await KANTE.reverse(coord(lngLat)).catch(() => null);
    if (p && p.distM != null) {
      if (!p.name) return null;
      const name = p.kind === EngineKind.POI || p.tag ? p.name : p.name.replace(/(\s\d+\s?[a-z]?)\.\d+$/i, '$1');
      const far = p.distM ?? (p.kind === EngineKind.COORD ? 0 : distance(lngLat, ll(p.pos)));
      return { title: far > 80 ? `Near ${name}` : name };
    }
  }
  const params = new URLSearchParams({ lat: lngLat[1].toFixed(5), lon: lngLat[0].toFixed(5), lang: photonLang() });
  const f = ((await getJSON<PhotonAnswer>(`${PHOTON}reverse?${params}`)).features || [])[0],
    p = f?.properties;
  if (!p) return null;
  const far = distance(lngLat, f.geometry.coordinates);
  const label = (p.name && !SKIP_KEYS.has(p.osm_key) && far < 30 ? p.name : '') || streetOf(p) || p.name || townOf(p);
  return label ? { title: far > 80 ? `Near ${label}` : label } : null;
}
export const PlaceSearch = {
  search,
  details,
  showDetails,
  reverse,
  enrich,
  wantsDetails,
  matchCategory: (t: string, whole = false): string | null => matchCategory(t, whole)?.label ?? null,
  attribution: 'Places © OpenStreetMap contributors',
  formatDistance,
};
// Compact columnar map-places tile file codec (Node-safe).
export const tileFileName = (key: string) => `${key}.c.json`;
export function tileFile(v: string, rows: MapPlaceRow[]): MapPlaceTileFile {
  const x: number[] = [],
    y: number[] = [],
    c: number[] = [],
    n: (string | 0)[] = [],
    d: MapPlaceTileFile['d'] = {},
    lastRow = new Map<string, number>();
  let lastX = 0,
    lastY = 0;
  rows.forEach(([lon, lat, catId, name, det], i) => {
    const mx = Math.round(lon * 1e6),
      my = Math.round(lat * 1e6);
    if (mx / 1e6 !== lon || my / 1e6 !== lat) throw new Error(`map-places: ${lon},${lat} has more than six decimals`);
    if (typeof name !== 'string' && name !== 0) throw new Error(`map-places: the name of ${lon},${lat} is ${name}`);
    if (det && (!Object.keys(det).length || Object.values(det).some((val) => val === undefined)))
      throw new Error(`map-places: the details of ${lon},${lat} are empty or have a value undefined`);
    x.push(mx - lastX);
    y.push(my - lastY);
    [lastX, lastY] = [mx, my];
    c.length && c[c.length - 2] === catId ? c[c.length - 1]++ : c.push(catId, 1);
    n.push(name);
    for (const [k, value] of Object.entries(det || {})) {
      const field = (d[k as keyof MapPlaceDetails] ||= [[], []]);
      field[0].push(i - (lastRow.get(k) ?? 0));
      field[1].push(value);
      lastRow.set(k, i);
    }
  });
  return { v, x, y, c, n, d };
}
export function rowsOfTile(file: MapPlaceTileFile): MapPlaceRow[] | null {
  if (
    !file ||
    !Array.isArray(file.x) ||
    !Array.isArray(file.y) ||
    !Array.isArray(file.n) ||
    !Array.isArray(file.c) ||
    !file.d ||
    typeof file.d !== 'object' ||
    file.y.length !== file.x.length ||
    file.n.length !== file.x.length ||
    file.c.length % 2
  )
    return null;
  const count = file.x.length,
    rows: MapPlaceRow[] = new Array(count);
  let x = 0,
    y = 0,
    at = 0;
  for (let r = 0; r < file.c.length; r += 2) {
    const end = at + file.c[r + 1];
    if (!(end > at && end <= count)) return null;
    for (; at < end; at++) rows[at] = [(x += file.x[at]) / 1e6, (y += file.y[at]) / 1e6, file.c[r], file.n[at]];
  }
  if (at !== count) return null;
  for (const [k, field] of Object.entries(file.d)) {
    const [steps, values] = field || [];
    if (!Array.isArray(steps) || !Array.isArray(values) || steps.length !== values.length) return null;
    for (let j = 0, i = 0; j < steps.length; j++) {
      if (!((i += steps[j]) >= 0 && i < count) || (j && !steps[j])) return null;
      ((rows[i][4] ||= {}) as Record<string, unknown>)[k] = values[j];
    }
  }
  return rows;
}
// Suggestion fill helpers and proximity ranking/deduplication.
const HOUSE_NUMBER = /^(.*\S)\s+(\d+(?:\s?(?:bis|ter|quater)|[a-z])?(?:\s*[./,-]\s*\d*[a-z]?)*)$/iu;
const norm = (s: string) => s.replace(/\s+/g, ' ').trim(),
  numbers = (s: string) => s.match(/\d+/g) ?? [];
export function fillText(title: string, kind: string, typed: string): string {
  const name = norm(title),
    m = kind === 'address' ? HOUSE_NUMBER.exec(name) : null;
  if (!name) return typed;
  if (m && m[1].length >= 2 && /\p{L}/u.test(m[1])) {
    const inStreet = numbers(m[1]),
      mine = numbers(typed);
    if (!(mine.length > inStreet.length || mine.some((n, i) => !inStreet[i].startsWith(n)))) return `${m[1]} `;
  }
  return `${name} `;
}
export const placeOf = (kind: string, sub: string | undefined): string | null =>
  ((t) => (kind === 'address' && /^\d{4} \S/.test(t) ? t : null))(norm(sub || ''));
export const onStreet = (text: string, street: string): boolean =>
  ((t, st) => !!st && t.slice(0, st.length).toLocaleLowerCase() === st.toLocaleLowerCase())(norm(text), norm(street));
export const withPlace = (text: string, street: string, place: string): string =>
  ((t, st) =>
    st && t.length > st.length && onStreet(t, st) && /^ ?\d+ ?[a-z]?$/iu.test(t.slice(st.length))
      ? `${t} ${place}`
      : text)(norm(text), norm(street));
export const NEAR_PULL = 1.5;
const FAR_KM = 200,
  SAME_NAME_KM = 30,
  SETTLEMENT = /^(City|Town|Village|Hamlet|Suburb|Quarter|Neighbourhood|Locality|Isolated dwelling)$/;
const namesOf = (title: string) =>
  ((t, k) => (k < 0 ? [t] : [t, t.slice(k + 2)]))(fold(title), fold(title).lastIndexOf(', '));
export const nearPull = (km: number): number =>
  km > 0 ? NEAR_PULL * Math.min(1, Math.log10(1 + km) / Math.log10(1 + FAR_KM)) : 0;
export function nudgeNearYou<T extends { title: string; lngLat?: LngLat | [number, number] | null }>(
  text: string,
  list: T[],
  nearest: boolean,
  here: LngLat | null,
): T[] {
  if (nearest || !here || list.length < 2) return list;
  const typed = fold(text),
    kmOf = (r: T) =>
      r.lngLat && Number.isFinite(r.lngLat[0]) && Number.isFinite(r.lngLat[1]) ? distKm(here, r.lngLat) : NaN;
  const nearestNamed = Math.min(
    ...list
      .filter((r) => !!typed && namesOf(r.title || '').includes(typed))
      .map(kmOf)
      .filter((d) => !Number.isNaN(d)),
  );
  return list
    .map((r, i) => {
      const d = kmOf(r),
        exact = !!typed && fold(r.title || '') === typed && !(d > SAME_NAME_KM && nearestNamed < d / 10);
      return { r, i, s: i + (exact || Number.isNaN(d) ? 0 : nearPull(d)) };
    })
    .sort((a, b) => a.s - b.s || a.i - b.i)
    .map((x) => x.r);
}
export function onceEach<T extends { name: string; detail?: string }>(places: T[]): T[] {
  const seen = new Set<string>();
  return places.filter((p) => {
    if (!SETTLEMENT.test((p.detail || '').split(' · ')[0])) return true;
    const k =
      p.name
        .toLowerCase()
        .normalize('NFD')
        .replace(/[\u0300-\u036f]/g, '') +
      '|' +
      p.detail;
    return !seen.has(k) && !!seen.add(k);
  });
}
