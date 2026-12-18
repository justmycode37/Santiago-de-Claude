// ---- The ski add-on (docs/ski.md): a ski area's runs, lifts and restaurants on the map once the map shows it, and
//      the ways on skis to a restaurant, a lift or any place in it (route.ts): the quickest on blue runs only, with
//      red, with black…, each on the map, one picked in a small panel, with the skier's speed. The data is ski/ (tools/build_ski.py): a list
//      of the areas, then each area's own file as the map comes to it. With its Lift busyness switch on, lifts also say
//      whether they are open and about how long the wait is (busy.ts). Switched on in its settings, it also measures
//      how fast the skier skis on each kind of run (track.ts), offered as their speed ("Mine"). In an area that has one, its
//      own piste map with you on it (pistemap.ts; ski/maps.json, by hand). On a mountain, the journeys to a place
//      outside the area offer skiing down to where they leave the lifts, and on from there (Ski down); to a place on
//      the slopes, the journeys to a lift's top and skiing on from there, when that arrives first (Ski there). Either
//      way on skis is then a part of the journey's timeline (journey.ends). ----
import { map } from '../../app/map.ts';
import { addMapTap, platformPopup } from '../../app/platforms.ts';
import { journey, popup, sameOrigin, searchState, type JourneyDest, type JourneyOrigin, type JourneyVia } from '../../app/state.ts';
import { startJourney } from '../../app/pill.ts';
import { connEnd, connStart, placeRow, queueSheet, refreshList } from '../../app/sheet-content.ts';
import { h, kBtn, kIcon, kSaid, nameSpan } from '../../app/sheet.ts';
import { fmtTime, kDur, stopName } from '../../app/journey-steps.ts';
import { sameEnds, setVia, showDestinationJourney } from '../../app/trip-ends.ts';
import { KanteJourney, type Journey, type JourneyOptions } from '../../engine-journey.ts';
import { ll, type StopCall } from '../../kante-api.ts';
import { nowMs } from '../../now.ts';
import { userLngLat } from '../../app/location.ts';
import { overDraped } from '../../app/terrain.ts';
import { currentTheme } from '../../theme.ts';
import { mk } from '../../dom.ts';
import { hideToast, showToast } from '../../toast.ts';
import { section, switchRow } from '../settings-ui.ts';
import { fromSwiss, swissDate, swissDayLabel, swissHm } from '../../swiss-time.ts';
import type { ExtensionContext } from '../api.ts';
import type { JourneyEnd, JourneyTrip } from '../slots.ts';
import { badges, firstIn, lastStop, quayKey, rideEnd, skiSeason, upMin } from '../journey-rows.ts';
import { LAYERS, type Layer } from '../../layers.ts';
import { planLayer } from '../../app/journey-nav.ts';
import type { Fix } from '../../gps-filter.ts';
import { areasAt, askedAt, DEFAULT_PREFS, DIFFICULTIES, distM, downAt, inBox, REACH_M, skiRouteOptions, skiStations, valleyStop, viaOnLifts, type Difficulty, type LngLat as LL, type Route, type SkiArea } from './route.ts';
import { loadedThere, pickArea, startOn, viaPastStop, viaToTop } from '../mtb/plan.ts';
import { estimateWait, isFresh, keepUntil, matchLifts, RADAR_TTL, STALE_MS, resortsFor, type RadarLift, type RadarResort } from './busy.ts';
import { addStretch, measuredKmh, sanitize, SNAP_M, tally, trackFix, type History, type Tally, type Tracker } from './track.ts';
import { onMap, pickMap, type AreaMaps, type MapLink, type PisteMap } from './pistemap.ts';

type AreaInfo = { id: string; n: string; b: [number, number, number, number] };
/** A route's end; `area`, the ski area it was tapped in (area boxes overlap). */
/** skisDown: the way down to a journey's valley stop (Ski down): on skis, no lift ridden down. trip: the way on skis
 *  of a journey's (Ski down, Ski there): whether that journey is still the one planned. While it is, the way is a part
 *  of its timeline (journey.ends) and stays on the map, its card shut or not; the card opens only when that is tapped. */
/** How an end is said, `said`: its names as written ({ asIs }), our words ("Dropped pin", "Gondola, top", "top") in the
 *  app's language; not given, its title is a name (a stop's, a place's): as written, all of it. */
type Said = (string | { asIs: string })[];
type End = { title: string; ll: LL; area?: string; skisDown?: boolean; trip?: () => boolean; said?: Said };
const said = (e: End): Said => e.said ?? [{ asIs: e.title }];
/** …as nodes, the names as written (nameSpan()). */
const saidNodes = (e: End) => said(e).flatMap((p, k) => [...(k ? [' '] : []), typeof p === 'string' ? p : nameSpan(p.asIs)]);

const SOURCE = 'ski', ROUTE_SOURCE = 'ski-route';
const MIN_ZOOM = 10;
/** A point this close outside an area's box still belongs to it (a hut just off the last run). */
const MARGIN = REACH_M / 111_195;
const LIFT_NAMES: Record<string, string> = {
  chair_lift: 'Chair lift', gondola: 'Gondola', cable_car: 'Cable car', mixed_lift: 'Gondola', funicular: 'Funicular',
  drag_lift: 'Drag lift', 't-bar': 'T-bar', 'j-bar': 'Drag lift', platter: 'Button lift', rope_tow: 'Rope tow',
  magic_carpet: 'Magic carpet',
};
const RUN_NAMES: Record<Difficulty, string> = {
  novice: 'Beginners’ run', easy: 'Blue run', intermediate: 'Red run', advanced: 'Black run', expert: 'Black run',
  freeride: 'Ski route',
};
/** A route option by the hardest run it takes. */
const OPTION_NAMES: Record<Difficulty, string> = {
  novice: 'Blue runs', easy: 'Blue runs', intermediate: 'With red', advanced: 'With black', expert: 'With expert runs', freeride: 'With ski routes',
};
/** The skier's speeds on an easy run, km/h. */
const SPEEDS: [number, string][] = [[15, 'Relaxed'], [25, 'Steady'], [40, 'Fast']];
const SKIER = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 20l6.5-10 3.5 5 2.5-3.5L21 20zM3 7l18-4"/></svg>';

const runColor = (dark: boolean): maplibregl.ExpressionSpecification => ['match', ['coalesce', ['get', 'd'], ''],
  ['novice', 'easy'], '#2a6fdb', 'intermediate', '#d8312b', ['advanced', 'expert'], dark ? '#eeeeee' : '#111111',
  'freeride', '#e8a200', dark ? '#9a9a9f' : '#7a7a80'];

let areas: AreaInfo[] = [];
const loaded = new Map<string, SkiArea>();
const loading = new Map<string, Promise<SkiArea | null>>();
let shownIds = '', viewReq = 0, planReq = 0;
let skiFC: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };
let options: Route[] = [], chosen = 0, from: End | null = null;
let routeFC: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };
let dest: End | null = null, start: End | null = null;
let panel: HTMLElement | null = null, panelBody: HTMLElement | null = null, layer: Layer | null = null, card: HTMLElement | null = null;
let ctxStorage: ExtensionContext['storage'] | null = null, ctxIsOn: ExtensionContext['isOn'] | null = null;
let kmhPick: string | null = null; // the speed picked when storage would not keep it (blocked or full)
let resizeObs: ResizeObserver | null = null;
let history: History = {}, mineBtn: HTMLButtonElement | null = null, deletedNote: HTMLElement | null = null;
const tracker: Tracker = { last: null };
/** Areas asked for at a GPS fix (ask): each once a page (a failed one is not asked again at every fix); `tried`, those answered. */
const askedAreas = new Set<string>(), tried = new Set<string>();
const welcomed = new Set<string>();
let startToast = 0; // "Now tap a restaurant or a lift": gone once the route is there
let maps: Record<string, AreaMaps> = {};
let here: LL | null = null, mapAt: { id: string; m: PisteMap | MapLink } | null = null;
let mapBtn: HTMLButtonElement | null = null, mapDialog: HTMLDialogElement | null = null, mapLayer: Layer | null = null;
let mapDot: (() => void) | null = null; // the open map's dot, placed again at each fix
const MAP_ICON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 6.5l6-2.5 6 2.5 6-2.5v13.5l-6 2.5-6-2.5-6 2.5zM9 4v13.5M15 6.5V20"/></svg>';
const CLOSE_ICON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" aria-hidden="true"><path d="M6.5 6.5l11 11M17.5 6.5l-11 11"/></svg>';

/** The ski area a point is in: where boxes overlap, the one whose runs and lifts are nearest, of those loaded (areasAt). */
const areaAt = (ll: LL, m = 0) => areasAt(areas, loaded, ll, m)[0] || null;
/** The areas a route to `end` is planned in (plan()): those holding it, the one tapped first. */
function areasFor(end: End): AreaInfo[] {
  const list = areasAt(areas, loaded, end.ll, MARGIN), tapped = end.area ? areas.find((a) => a.id === end.area) : undefined;
  return tapped && !list.includes(tapped) ? [tapped, ...list] : list;
}
const at = (file: string) => new URL(file, document.baseURI).href;
/** An area's name up to its first "/": "4 Vallées – Verbier" of "4 Vallées – Verbier/La Tzoumaz/…" (for toasts and cards). */
const shortName = (n: string) => n.split('/')[0].trim();

function loadArea(id: string): Promise<SkiArea | null> {
  if (loaded.has(id)) return Promise.resolve(loaded.get(id)!);
  if (!loading.has(id)) {
    loading.set(id, fetch(at(`ski/${id}.json`), { cache: 'no-cache' }).then((r) => (r.ok ? r.json() : null))
      .then((a: SkiArea | null) => { if (a) loaded.set(id, a); return a; }, () => null)
      .finally(() => loading.delete(id)));
  }
  return loading.get(id)!;
}

const savedKmh = () => kmhPick ?? ctxStorage?.get('kmh');

/** The speed picked: a number, or 'mine', the one measured (while there is one). */
function kmh(): number {
  const saved = savedKmh(), mine = saved === 'mine' && measuredKmh(history);
  if (mine) return mine;
  const v = Number(saved);
  return v >= 5 && v <= 80 ? v : DEFAULT_PREFS.kmh;
}

// ---- Lift busyness (its switch on the Add-ons page, off by default): whether each lift is open, from infosnow by way
//      of LiftRadar (CC BY 4.0, read about three times a day), and an estimate of the wait (busy.ts: no Swiss resort
//      publishes its queues). Routes then leave closed lifts out and count the estimated waits. ----

const RADAR = 'https://liftradar.eu/';
/** Whether each of an area's lifts is open, by its index (null: LiftRadar does not have it), and as of when. */
type Status = { open: (boolean | null)[]; updated: string };
/** A read, kept until `until` (keepUntil; Infinity while on its way). */
type Kept<T> = { until: number; p: Promise<T> };
let busyOn = false;
let radarIndex: Kept<RadarResort[]> | null = null;
const statusOf = new Map<string, Kept<Status | null>>();
const known = new Map<string, Status>();

/** Lift busyness switched off, or the add-on gone: all read is dropped (reads on their way are no longer kept), so
 *  switched on again it is read afresh. */
function forgetStatus() { radarIndex = null; statusOf.clear(); known.clear(); }
/** The area drawn again, if it is on the map: its closed lifts fade, or no longer. */
function redraw(id: string) { if (busyOn && shownIds.split(',').includes(id)) { shownIds = ''; showAreasInView(); } }

function getJSON(url: string) {
  if (!busyOn) return Promise.reject(new Error('Lift busyness is off')); // (switched off between two reads: no more)
  if (!url.startsWith(RADAR)) return Promise.reject(new Error(`not LiftRadar: ${url}`)); // (paths come from its answers)
  return fetch(url, { signal: AbortSignal.timeout(8000) }).then((r) => (r.ok ? r.json() : Promise.reject(new Error(`${url}: HTTP ${r.status}`))));
}

/** The area's lifts' status, read again after an hour, or once the oldest of it is 12 h old (keepUntil); null when
 *  LiftRadar has none of its resorts, none fresh, or cannot be read (tried again 5 min later; a resort that cannot be
 *  read leaves the others, and has it all read again 5 min later). */
function liftStatus(id: string, a: SkiArea): Promise<Status | null> {
  const now = Date.now(), have = statusOf.get(id);
  if (have && now < have.until) return have.p;
  if (!radarIndex || now >= radarIndex.until) {
    const ix: Kept<RadarResort[]> = radarIndex = { until: Infinity, p: getJSON(RADAR + 'json/index.json').then((j) => {
      if (!Array.isArray(j?.resorts)) throw new Error('LiftRadar: no resorts');
      ix.until = Date.now() + RADAR_TTL; // (a resort LiftRadar adds: known an hour later)
      return j.resorts.filter((r: RadarResort) => r?.location && typeof r.id === 'string' && typeof r.country === 'string');
    }).catch((e) => { ix.until = keepUntil(Date.now(), null); throw e; }) };
  }
  const kept: Kept<Status | null> = { until: Infinity, p: radarIndex.p.then(async (resorts): Promise<Status | null> => {
    const reads = await Promise.allSettled(resortsFor(id, a.b, resorts).map((r) =>
      getJSON(`${RADAR}json/${encodeURIComponent(r.country)}/${encodeURIComponent(r.id)}.json`)
        .then((j) => (typeof j?.details === 'string' ? getJSON(new URL(j.details, RADAR).href) : null))));
    const failed = reads.some((r) => r.status === 'rejected');
    if (failed && reads.every((r) => r.status === 'rejected')) throw new Error('LiftRadar: no resort read');
    const details: { updated_at: string; lifts: RadarLift[] }[] = reads.flatMap((r) => (r.status === 'fulfilled'
      && Array.isArray(r.value?.lifts) && isFresh(r.value.updated_at) ? [r.value] : [])); // (older: only the waits, estimated)
    kept.until = Math.min(keepUntil(Date.now(), details.map((d) => d.updated_at)), failed ? keepUntil(Date.now(), null) : Infinity);
    if (!details.length) return null;
    const theirs = details.flatMap((d) => d.lifts.filter((l) => typeof l?.name === 'string'));
    // 'unknown', 'preparation'…: not known to be either
    const open = matchLifts(a.lifts, theirs).map((k) => (k < 0 ? null : theirs[k].status === 'open' ? true : theirs[k].status === 'closed' ? false : null));
    return { open, updated: details.map((d) => d.updated_at).sort((x, y) => Date.parse(x) - Date.parse(y))[0] };
  }).catch(() => { kept.until = keepUntil(Date.now(), null); return null; }).then((s) => {
    if (statusOf.get(id) !== kept) return s; // (switched off meanwhile: forgotten)
    const had = known.delete(id);
    if (s) {
      known.set(id, s);
      // its oldest status turns 12 h old: no longer faded, and read again (kept no longer than that) if on the map
      setTimeout(() => { if (known.get(id) === s) redraw(id); }, Date.parse(s.updated) + STALE_MS - Date.now());
    }
    if (s || had) redraw(id); // (kept.until is set: the redraw's liftStatus reads no more)
    return s;
  }) };
  statusOf.set(id, kept);
  return kept.p;
}

/** Each lift's wait for the router, s: closed ones left out (Infinity). */
const waits = (a: SkiArea, s: Status | null, now = new Date()) =>
  a.lifts.map((l, i) => (s?.open[i] === false ? Infinity : estimateWait(l.k, now) * 60));

/** "13:40", or "11 Dec, 13:40" when not today, Swiss time ('' for no time). */
function asOf(iso: string) {
  const d = new Date(iso), tz = 'Europe/Zurich';
  if (isNaN(d.getTime())) return '';
  const day = (x: Date) => x.toLocaleDateString('en-CA', { timeZone: tz });
  return d.toLocaleString(undefined, { timeZone: tz, hour: '2-digit', minute: '2-digit', ...(day(d) === day(new Date()) ? {} : { day: 'numeric', month: 'short' }) });
}

/** A lift card's line: open or closed, the wait, and where that comes from. */
function busyLine(id: string, a: SkiArea, i: number) {
  const line = mk('p', 'ski-busy', 'Checking whether it is open…');
  line.setAttribute('aria-live', 'polite');
  liftStatus(id, a).then((s) => {
    const open = s?.open[i] ?? null, wait = estimateWait(a.lifts[i].k, new Date());
    const text = open === false ? 'Closed'
      // a piece that goes on from the one below (j): its wait was at the bottom, as the router counts it
      : a.lifts[i].j ? [open ? 'Open' : '', 'no second wait: it goes on from the piece below'].filter(Boolean).join(' · ')
      // (open, outside the usual hours: infosnow knows better than the estimate)
      : [open ? 'Open' : '', wait ? `about ${wait} min wait (estimate)` : open ? '' : 'outside the usual opening hours'].filter(Boolean).join(' · ');
    line.textContent = text[0].toUpperCase() + text.slice(1);
    const t = s && asOf(s.updated);
    if (s && open !== null) line.append(' ', mk('small', null, `infosnow via LiftRadar${t ? ` · ${t}` : ''}`));
  });
  return line;
}

// ---- the map: the runs, lifts and restaurants of the areas in view, and the route ----

function featuresOf(id: string, a: SkiArea): GeoJSON.Feature[] {
  return [
    ...a.pistes.map((p): GeoJSON.Feature => ({ type: 'Feature', properties: { t: 'p', d: p.d || '', n: p.n || p.r || '' }, geometry: { type: 'LineString', coordinates: p.c } })),
    ...a.lifts.map((l, i): GeoJSON.Feature => ({ type: 'Feature', properties: { t: 'l', a: id, i, n: l.n || '', x: busyOn && isFresh(known.get(id)?.updated) && known.get(id)?.open[i] === false },
      geometry: { type: 'LineString', coordinates: l.c } })),
    ...a.places.map((p, i): GeoJSON.Feature => ({ type: 'Feature', properties: { t: 'h', a: id, i, n: p.n }, geometry: { type: 'Point', coordinates: p.c } })),
  ];
}

async function showAreasInView() {
  const req = ++viewReq; // a load still on its way for an earlier view is dropped
  if (map.getZoom() < MIN_ZOOM - .5) return;
  const v = map.getBounds();
  const box: AreaInfo['b'] = [v.getWest(), v.getSouth(), v.getEast(), v.getNorth()];
  const ids = areas.filter((a) => a.b[0] < box[2] && a.b[2] > box[0] && a.b[1] < box[3] && a.b[3] > box[1]).map((a) => a.id);
  await Promise.all(ids.map(loadArea));
  if (req !== viewReq) return;
  const have = ids.filter((id) => loaded.has(id));
  if (busyOn) for (const id of have) liftStatus(id, loaded.get(id)!); // (a new one draws the map again)
  if (have.join() === shownIds) return;
  shownIds = have.join();
  skiFC = { type: 'FeatureCollection', features: have.flatMap((id) => featuresOf(id, loaded.get(id)!)) };
  (map.getSource(SOURCE) as maplibregl.GeoJSONSource | undefined)?.setData(skiFC);
}

const UNDER_ROUTE = ['ski-pistes', 'ski-lifts'];
const LAYER_IDS = ['ski-pistes', 'ski-lifts', 'ski-route-other', 'ski-route-halo', 'ski-route', 'ski-route-lift', 'ski-places', 'ski-route-end', 'ski-line-names', 'ski-place-names'];

function layers(dark: boolean): maplibregl.LayerSpecification[] {
  const ink = dark ? '#d1d1d6' : '#2c2c2e', halo = dark ? '#1c1c1e' : '#ffffff';
  const names = { 'text-font': ['Frutiger Neue Regular'], 'text-size': 11 };
  return [
    { id: 'ski-pistes', type: 'line', source: SOURCE, minzoom: MIN_ZOOM, filter: ['==', ['get', 't'], 'p'],
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': runColor(dark), 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 1.2, 15, 4] } },
    { id: 'ski-lifts', type: 'line', source: SOURCE, minzoom: MIN_ZOOM, filter: ['==', ['get', 't'], 'l'],
      // a lift infosnow says is closed (Lift busyness): faded
      paint: { 'line-color': ink, 'line-opacity': ['case', ['get', 'x'], .3, 1], 'line-width': ['interpolate', ['linear'], ['zoom'], 10, .8, 15, 2] } },
    // the options not picked: grey, under the one picked (a tap on one picks it); the area fades under them (dimSki)
    { id: 'ski-route-other', type: 'line', source: ROUTE_SOURCE, filter: ['!', ['get', 'sel']], layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': dark ? '#8e8e93' : '#9a9aa0', 'line-opacity': .8, 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 4, 15, 8] } },
    // the one picked: a casing as the app's journeys have (journey-map.ts), its lifts dashed (not a black run)
    { id: 'ski-route-halo', type: 'line', source: ROUTE_SOURCE, filter: ['get', 'sel'], layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': dark ? '#0B0D10' : '#FFFFFF', 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 5.5, 15, 10] } },
    { id: 'ski-route', type: 'line', source: ROUTE_SOURCE, filter: ['all', ['get', 'sel'], ['!=', ['get', 'kind'], 'lift']], layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': ['match', ['get', 'kind'], 'walk', '#8e8e93', runColor(dark)],
        'line-width': ['interpolate', ['linear'], ['zoom'], 10, 2.5, 15, 5] } },
    { id: 'ski-route-lift', type: 'line', source: ROUTE_SOURCE, filter: ['all', ['get', 'sel'], ['==', ['get', 'kind'], 'lift']],
      paint: { 'line-color': ink, 'line-dasharray': [1.5, 1], 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 2.5, 15, 5] } },
    { id: 'ski-places', type: 'circle', source: SOURCE, minzoom: 12, filter: ['==', ['get', 't'], 'h'],
      paint: { 'circle-radius': ['interpolate', ['linear'], ['zoom'], 12, 4, 16, 7], 'circle-color': '#FF7241',
        'circle-stroke-color': halo, 'circle-stroke-width': 2 } },
    // where the route ends, in the colour of the app's destination pin (.pin-art.to), not faded with the area
    { id: 'ski-route-end', type: 'circle', source: ROUTE_SOURCE, filter: ['==', ['get', 'kind'], 'end'],
      paint: { 'circle-radius': ['interpolate', ['linear'], ['zoom'], 10, 5, 16, 8], 'circle-color': dark ? '#F2F3F5' : '#14161A',
        'circle-stroke-color': halo, 'circle-stroke-width': 2.5 } },
    { id: 'ski-line-names', type: 'symbol', source: SOURCE, minzoom: 14, filter: ['!=', ['get', 't'], 'h'],
      layout: { ...names, 'symbol-placement': 'line', 'text-field': ['get', 'n'] },
      paint: { 'text-color': ink, 'text-halo-color': halo, 'text-halo-width': 1.4 } },
    { id: 'ski-place-names', type: 'symbol', source: SOURCE, minzoom: 14, filter: ['==', ['get', 't'], 'h'],
      layout: { ...names, 'text-field': ['get', 'n'], 'text-anchor': 'top', 'text-offset': [0, .9], 'text-optional': true },
      paint: { 'text-color': ink, 'text-halo-color': halo, 'text-halo-width': 1.4 } },
  ] as maplibregl.LayerSpecification[];
}

/** The sources and layers, on every style the map gets (a new theme or view comes without them). */
function ensure() {
  try {
    if (!map.getSource('route')) return; // the app's style is not there yet
    if (!map.getSource(SOURCE)) map.addSource(SOURCE, { type: 'geojson', data: skiFC });
    if (!map.getSource(ROUTE_SOURCE)) map.addSource(ROUTE_SOURCE, { type: 'geojson', data: routeFC });
    if (map.getLayer(LAYER_IDS[0])) return;
    // the runs and lifts under the journey's route (as the hikes' trail); the rest over the map's draped layers
    // (terrain.ts overDraped), under its names
    const route = map.getLayersOrder().find((id) => id.startsWith('route-'));
    const before = overDraped(...LAYER_IDS);
    for (const l of layers(currentTheme() === 'dark')) map.addLayer(l, UNDER_ROUTE.includes(l.id) && route ? route : before);
    dimSki();
  } catch { /* the style is still on its way: its 'styledata' comes */ }
}

/** While routes are on the map, the area's runs, lifts, restaurants and names fade (MapLibre's own transition). */
const DIM = [['ski-pistes', ['line-opacity']], ['ski-lifts', ['line-opacity']],
  ['ski-places', ['circle-opacity', 'circle-stroke-opacity']], ['ski-line-names', ['text-opacity']], ['ski-place-names', ['text-opacity']]] as const;
function dimSki() {
  const k = routeFC.features.length ? .25 : 1;
  for (const [id, props] of DIM) if (map.getLayer(id)) for (const p of props)
    // a closed lift stays faded on top of the dimming
    map.setPaintProperty(id, p, id === 'ski-lifts' ? ['*', k, ['case', ['get', 'x'], .3, 1]] : k);
}

function removeFromMap() {
  for (const id of [...LAYER_IDS].reverse()) if (map.getLayer(id)) map.removeLayer(id);
  for (const id of [SOURCE, ROUTE_SOURCE]) if (map.getSource(id)) map.removeSource(id);
}

function setRouteLine() {
  routeFC = { type: 'FeatureCollection', features: options.flatMap((r, o) => r.legs.map((l): GeoJSON.Feature => ({
    type: 'Feature', properties: { sel: o === chosen, kind: l.kind, d: l.kind === 'piste' ? l.what || '' : '' },
    geometry: { type: 'LineString', coordinates: l.c },
  }))) };
  if (options.length && dest) routeFC.features.push({ type: 'Feature', properties: { kind: 'end', sel: false }, geometry: { type: 'Point', coordinates: dest.ll } });
  (map.getSource(ROUTE_SOURCE) as maplibregl.GeoJSONSource | undefined)?.setData(routeFC);
  dimSki();
  queueSheet(); // (the journey's timeline says the way on skis: another one, or none)
}

// ---- taps: a restaurant or a lift opens its card ----

/** Distance in px from `p` to the line `c` on the screen. */
function pxToLine(p: maplibregl.Point, c: LL[]): number {
  let best = Infinity;
  for (let i = 1; i < c.length; i++) {
    const a = map.project(c[i - 1]), b = map.project(c[i]);
    const dx = b.x - a.x, dy = b.y - a.y, len = dx * dx + dy * dy;
    const t = len ? Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len)) : 0;
    best = Math.min(best, Math.hypot(p.x - a.x - t * dx, p.y - a.y - t * dy));
  }
  return best;
}

function tap(p: maplibregl.Point) {
  let best: { d: number; open: () => void } | null = null;
  // a route option not picked, on the map: picks it, where it is nearer than the one picked (they share stretches)
  const toLegs = (r: Route) => Math.min(...r.legs.map((l) => pxToLine(p, l.c)));
  const picked = options[chosen] ? toLegs(options[chosen]) : Infinity;
  options.forEach((r, o) => {
    if (o === chosen) return;
    const d = toLegs(r) + 2;
    if (d <= 12 && d < picked && (!best || d < best.d)) best = { d, open: () => choose(o) };
  });
  const layersShown = ['ski-places', 'ski-lifts'].filter((id) => map.getLayer(id));
  if (!layersShown.length) return best;
  const r = 16;
  const found = map.queryRenderedFeatures([[p.x - r, p.y - r], [p.x + r, p.y + r]], { layers: layersShown });
  for (const f of found) {
    const a = loaded.get(f.properties.a as string);
    if (!a) continue;
    const i = f.properties.i as number, id = f.properties.a as string;
    // a lift's line is drawn over everything near it: a restaurant on it wins when as near; its route open, its lift card
    // first: the other add-on may draw the same lift
    const d = f.properties.t === 'h' ? map.project(a.places[i].c).dist(p) : pxToLine(p, a.lifts[i].c) + (panel?.classList.contains('open') ? 3.5 : 4);
    if (d > r || (best && best.d <= d)) continue;
    best = { d, open: f.properties.t === 'h' ? () => placeCard(id, a, i) : () => liftCard(id, a, i, map.unproject(p).toArray() as LL) };
  }
  return best;
}

function showCard(ll: LL, title: string, sub: (string | Node)[], buttons: HTMLElement[], named = true) {
  const body = mk('div', 'pl-body');
  const head = mk('div', 'pf-head');
  const name = mk('div', 'pf-name');
  // a name, as written; else (an unnamed lift's kind) our word, in a span of its own (translate.ts NAMES keeps the
  // text right in .pf-name > b as written)
  const b = mk('b', null, named ? title : null);
  if (named) b.translate = false; else b.append(mk('span', null, title));
  name.append(b, h('small', null, ...sub));
  head.append(name);
  body.append(head, ...buttons);
  card = body;
  popup.req++;
  popup.place = null;
  platformPopup.setLngLat(ll).setDOMContent(body).addTo(map);
}
const closeCard = () => { if (card && platformPopup.getElement()?.contains(card)) platformPopup.remove(); card = null; };
function button(text: string, primary: boolean, fn: () => void) {
  const b = mk('button', primary ? 'pl-go' : 'pl-go ski-alt', text);
  b.type = 'button';
  b.addEventListener('click', () => { closeCard(); fn(); });
  return b;
}
// a route asked now from the areas there (boxes overlap), as plan() has it (the start picked, not a journey's: routeTo
// drops that): from outside them (a start picked in the valley, or you at home), the journey there, then Ski there
// after it; the card's primary button on skis only from a start in them
const startHere = (list: AreaInfo[]) => startOn(list, dest?.trip ? null : start?.ll ?? null, searchState.tripStart?.lngLat ?? null, userLngLat, MARGIN);
const goButton = (text: string, end: End) => startHere(areasFor(end)).on
  ? button(text, true, () => routeTo(end))
  : button('Go there', true, () => showDestinationJourney({ title: end.title, lngLat: end.ll }));
function placeCard(id: string, a: SkiArea, i: number) {
  const p = a.places[i];
  const end: End = { title: p.n, ll: p.c, area: id };
  // (the area's name as written, out of the page's translation: nameSpan(); the kind with its dot, as a train's
  // "Restaurant" is another word in the app's own German)
  showCard(p.c, p.n, [`${p.k === 'restaurant' ? 'Restaurant' : p.k === 'cafe' ? 'Café' : p.k === 'bar' || p.k === 'pub' ? 'Bar' : 'Snack bar'} · `, nameSpan(shortName(a.n))],
    [goButton('Ski here', end), button('Start here', false, () => startAt(end))]);
}
/** A lift's top as a start: by its name as written and our "top" ("Kreuzboden, top"), or its kind ("Gondola, top"). */
export function liftTopEnd(id: string, l: { n?: string; k: string }, top: LL): End {
  const kind = LIFT_NAMES[l.k] || 'Lift';
  return { title: `${l.n || kind}, top`, ll: top, area: id, said: l.n ? [{ asIs: `${l.n},` }, 'top'] : [`${kind}, top`] };
}
function liftCard(id: string, a: SkiArea, i: number, tapped: LL) {
  const l = a.lifts[i];
  const kind = LIFT_NAMES[l.k] || 'Lift';
  const name = l.n || kind;
  const bottom = l.c[0], top = l.c[l.c.length - 1];
  showCard(tapped, name, [l.n ? `${kind} · ` : '', nameSpan(shortName(a.n))], [
    ...(busyOn ? [busyLine(id, a, i)] : []),
    goButton('Ski to this lift', { title: name, ll: bottom, area: id }),
    button('Start at its top', false, () => startAt(liftTopEnd(id, l, top))),
  ], !!l.n);
}

// ---- the route and its panel ----

/** What the toast says once a start is picked: its names as written, the rest in the app's language. */
export function startWords(end: End): Said {
  return ['Start:', ...said(end).map((p, k, all) => (k < all.length - 1 ? p : typeof p === 'string' ? `${p}.` : { asIs: `${p.asIs}.` })), 'Now tap a restaurant or a lift, or hold a spot on the slopes.'];
}
function startAt(end: End) {
  if (!layer) return; // switched off: a card's button left behind
  if (dest?.trip) dropTrip(); // (a journey's way on skis is not planned from elsewhere: the trip gets its ends back)
  start = end;
  if (dest) plan(true);
  else startToast = showToast(startWords(end), 8000);
}

function routeTo(end: End) {
  if (!layer) return;
  if (dest?.trip) dropTrip(); // (as startAt())
  dest = end;
  if (gone) { gone = false; layer.out(); } // (under the sheet it gave way to: on top again, and that one gives way)
  layer.open(); // at once: Back while the area is still loading closes it (hidePanel), and the route does not come later
  plan(true);
}

function fmtMin(s: number) {
  const m = Math.max(1, Math.round(s / 60)); // whole minutes first: 7170 s is 2 h 0 min, not 1 h 60 min
  return m < 60 ? `${m} min` : `${Math.floor(m / 60)} h ${m % 60} min`;
}

let fitPending = false;
/** Why a journey's way on skis has none (null while it is planned, or has one), and the start it names: said in its
 *  timeline, the name as written (nameSpan()). */
let noWay: [text: string, from?: End] | null = null;
/** No route there: the panel and the line of the last one go (a journey's way on skis: its timeline says why). */
function fail(text: string) {
  if (dest?.trip) { noWay = [text]; options = []; setRouteLine(); return; }
  showToast(text);
  if (LAYERS.top() === 'ski') layer?.close();
  else if (layer?.isOpen()) { hidePanel(); gone = true; } // (a screen opened over it meanwhile stays: its entry goes after)
  else { dest = null; options = []; setRouteLine(); document.body.classList.remove('ski-over-sheet'); }
}

async function plan(fit: boolean) {
  if (!dest) return;
  const req = ++planReq;
  fitPending ||= fit; // (a plan asked again meanwhile still fits the map)
  const named = areasFor(dest);
  const tapped = dest.area ? areas.find((a) => a.id === dest!.area) : undefined;
  await Promise.all(named.map((a) => loadArea(a.id)));
  // closed, switched off or asked again meanwhile; a journey's way on skis whose journey closed meanwhile goes, with
  // its start (the next way on skis is not from its station)
  const stale = () => tripGone() || req !== planReq || !dest || !layer;
  if (stale()) return;
  if (!named.length) return fail('That place is not in a ski area.');
  // where boxes overlap (a hut in two areas, the start at a lift top of only one of them): those loaded, the copy
  // tapped first, then the nearest (areasAt, all loaded now); pickArea takes the first with a way there
  const { near, lost } = loadedThere(named, (a) => loaded.has(a.id), areasAt(areas, loaded, dest.ll, MARGIN), tapped);
  // (a slow LiftRadar does not hold the route up long: without its answer, only the waits are estimated; of the areas
  // pickArea can start in, those holding the start, else you, at once)
  const status = new Map<string, Status | null>(), begin = start?.ll ?? userLngLat;
  if (busyOn) await Promise.race([Promise.all(near.filter((a) => !!begin && inBox(begin, a.b, MARGIN)).map((a) => liftStatus(a.id, loaded.get(a.id)!).then((s) => status.set(a.id, s)))),
    new Promise((r) => setTimeout(r, 3000))]);
  if (stale()) return;
  const before = fitPending ? undefined : options[chosen]?.hardest; // (a new route, else a new speed: the same kind)
  const k = kmh(), to = dest.ll, down = dest.skisDown;
  const p = pickArea(near, lost, start, userLngLat, MARGIN, (a, f) => {
    const area = loaded.get(a.id)!;
    return skiRouteOptions(area, f, to, k, busyOn ? waits(area, status.get(a.id) ?? null) : undefined, down);
  });
  if (!p) return fail('The ski area could not be loaded. Check your connection.');
  ({ from, options } = p);
  // the same kind of route as before (a new speed), else the quickest
  noWay = options.length ? null : !from ? ['No start for it on the slopes.'] : [`No runs${busyOn ? ' or open lifts' : ''} lead there from `, from];
  chosen = Math.max(0, options.findIndex((r) => r.hardest === before));
  if (!before || options[chosen]?.hardest !== before) chosen = Math.max(0, options.length - 1);
  setRouteLine();
  // (a journey's way on skis: in its timeline, the card when that is tapped)
  if (!dest.trip || panel?.classList.contains('open')) render(shortName(p.area.n), !!userLngLat);
  downInStep();
  fit = fitPending;
  fitPending = false;
  if (fit) fitRoute();
}

/** A journey's way on skis whose journey is no longer the one planned goes (dropTrip()): whether it went. */
function tripGone() {
  if (!dest?.trip || dest.trip()) return false;
  dropTrip();
  return true;
}

/** A journey's way on skis goes: its card, its line, its part of the timeline, its start (the next way on skis is not
 *  from its stop). A trip that still has the end it took (the stop at the top, the valley stop) gets its own back:
 *  planned again to the place (Ski there), or from where you ski down from (Ski down), at your own time. */
function dropTrip() {
  const t = thereTrip, d = downTrip;
  thereTrip = downTrip = null; // (the way is no journey's now: closing its card does not keep it)
  // (closed from the top only: under another layer, e.g. Settings as the add-on is switched off, it alone goes)
  if (panel?.classList.contains('open') && LAYERS.top() === 'ski') layer?.close(); else { hidePanel(); layer?.out(); }
  // (after what planned the trip again: this may be in the middle of its startJourney())
  queueMicrotask(() => {
    ownTrip = true; // (its journey.started is not another sheet: a ski route picked meanwhile, still loading, stays)
    try {
      // (with the via the stop took the place of, unless another was picked meanwhile)
      if (t && journey.dest?.lngLat === t.pos) { if (t.via && !journey.via) setVia(t.via, false, t.to); showDestinationJourney(t.to, true); }
      else if (d && journey.dest && journey.origin?.ll === d.valley.ll) { journey.origin = d.origin; startJourney(journey.dest, true); }
    } finally { ownTrip = false; }
  });
}
let ownTrip = false;

/** The map on the routes: below the search card (--top-ui, trip-ends.ts), left of the buttons, above the panel. */
function fitRoute() {
  if (!options.length) return;
  const c = options.flatMap((r) => r.legs.flatMap((l) => l.c));
  const b: [number, number, number, number] = [Math.min(...c.map((x) => x[0])), Math.min(...c.map((x) => x[1])), Math.max(...c.map((x) => x[0])), Math.max(...c.map((x) => x[1]))];
  const top = (parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--top-ui')) || 70) + 16;
  // MapLibre adds the map's own padding, the place sheet's (easeTo in place-sheet.ts): that sheet waits under the panel
  map.setPadding({ top: 0, bottom: 0, left: 0, right: 0 });
  // below: the panel, the map's credit above it (ski.css) and the end's label; at least 80 px of map are left between
  const bottom = (panel ? panel.offsetHeight + (parseFloat(getComputedStyle(panel).bottom) || 0) : 0) + 64; // (it may still be sliding in; the end's name under it)
  const k = Math.min(1, Math.max(0, innerHeight - 80) / (top + bottom));
  map.fitBounds(b, { padding: { top: top * k, left: 40, right: 72, bottom: bottom * k }, maxZoom: 16, duration: 700 });
}

function choose(o: number) {
  const refocus = !!document.activeElement?.closest('.ski-options'); // (the list is made again)
  chosen = o;
  setRouteLine();
  render('', false);
  downInStep();
  if (refocus) panelBody?.querySelector<HTMLElement>('.ski-option[aria-checked="true"]')?.focus();
}

/** A radio group's arrow keys, and only its checked one in the tab order. */
function radioKeys(group: HTMLElement, pick: (i: number) => void) {
  group.addEventListener('keydown', (e) => {
    const step = ({ ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 } as Record<string, number>)[e.key];
    if (!step) return;
    e.preventDefault();
    const n = group.children.length;
    const i = [...group.children].findIndex((x) => x.getAttribute('aria-checked') === 'true');
    pick((i + step + n) % n);
  });
}

const BUSY_NOTE = 'Lift waits are estimates. Lifts infosnow says are closed are left out.';
/** The panel: where to, the options (one picked), the speed, and the steps folded away (ski.css orders them). */
function render(areaName: string, located: boolean) {
  if (!panel) {
    panel = mk('section', 'ski-panel');
    panel.setAttribute('role', 'dialog');
    panel.setAttribute('aria-label', 'Ski route');
    panelBody = mk('div', 'ski-body');
    panel.append(panelBody, speedRow());
    document.body.append(panel);
    // the map's credit (body > .map-foot) stands above the panel (ski.css)
    const p = panel;
    (resizeObs = new ResizeObserver(() => document.body.style.setProperty('--ski-panel-h', p.offsetHeight + 'px'))).observe(p);
  }
  syncSpeed();
  const body = panelBody!;
  const wasOpen = !!body.querySelector('details[open]');
  body.replaceChildren();
  const head = mk('div', 'ski-head');
  const title = mk('div', 'ski-title');
  const name = mk('h2', null, dest!.title);
  name.translate = false;
  title.append(name);
  // (names as written, out of the page's translation: the words around them translated on their own)
  if (from) title.append(h('small', null, 'from ', ...saidNodes(from)));
  const close = mk('button', 'ski-close');
  close.type = 'button';
  close.innerHTML = CLOSE_ICON;
  close.setAttribute('aria-label', 'Close');
  close.addEventListener('click', () => layer?.close());
  head.append(title, close);
  body.append(head);

  if (!from || !options.length) {
    body.append(h('p', 'ski-note', !from
      ? (located ? ['You are not in ', nameSpan(areaName), '.', ' Tap a lift or a restaurant there and choose Start, or hold a spot on its slopes.'] : `Turn on your location, or tap a lift or a restaurant and choose Start, or hold a spot on the slopes.`)
      : ['No way there on skis from ', ...saidNodes(from), '.']));
  } else {
    const list = mk('div', 'ski-options');
    list.setAttribute('role', 'radiogroup');
    list.setAttribute('aria-label', 'Routes');
    options.forEach((r, o) => {
      const b = mk('button', 'ski-option');
      b.type = 'button';
      b.setAttribute('role', 'radio');
      b.setAttribute('aria-checked', String(o === chosen));
      b.tabIndex = o === chosen ? 0 : -1;
      const lifts = r.legs.some((l) => l.kind === 'lift'), runs = r.legs.some((l) => l.kind === 'piste');
      b.append(mk('span', `ski-dot ${runs ? r.hardest : lifts ? 'lift' : 'walk'}`), mk('b', null, fmtMin(r.s)), mk('small', null, kindOf(r)));
      b.addEventListener('click', () => choose(o));
      list.append(b);
    });
    radioKeys(list, choose);
    body.append(list);

    // the steps of the one picked, folded away
    const steps = mk('details', 'ski-steps');
    steps.open = wasOpen;
    const ol = legList(options[chosen]), n = ol.children.length;
    const summary = mk('summary', null, `${n} step${n === 1 ? '' : 's'}`);
    // the panel is taller or shorter once it has toggled (not 'toggle': setting `open` again below fires that too)
    summary.addEventListener('click', () => requestAnimationFrame(fitRoute));
    steps.append(summary, ol);
    if (busyOn) steps.append(mk('p', 'ski-note', BUSY_NOTE));
    body.append(steps);
  }
  if (from && busyOn && !options.length) body.append(mk('p', 'ski-note', BUSY_NOTE));
  panel.classList.add('open');
  if (gone) { gone = false; layer?.out(); } // (under the sheet it gave way to: on top again, and that one gives way)
  hideToast(startToast);
  layer?.open();
}

/** What a route takes: its hardest runs, and its lifts ("With red · 2 lifts"). */
function kindOf(r: Route) {
  const lifts = r.legs.filter((l) => l.kind === 'lift').length, runs = r.legs.some((l) => l.kind === 'piste');
  return `${runs ? OPTION_NAMES[r.hardest] : lifts ? 'By lift' : 'On foot'}${lifts && runs ? ` · ${lifts} lift${lifts > 1 ? 's' : ''}` : ''}`;
}

/** A route's lifts and runs, a row each (short walks between them left out): its card's steps, and the journey's. */
function legList(r: Route) {
  const ol = mk('ol', 'ski-legs');
  for (const l of r.legs.filter((l) => l.kind !== 'walk' || l.m >= 100)) {
    const li = mk('li');
    const what = l.kind === 'lift' ? LIFT_NAMES[l.what || ''] || 'Lift' : l.kind === 'walk' ? 'On foot' : l.what ? RUN_NAMES[l.what as Difficulty] : 'Run';
    const label = mk('span', 'ski-step', l.name || what);
    label.translate = !l.name;
    li.append(mk('span', `ski-dot ${l.kind === 'piste' ? l.what || 'unknown' : l.kind}`), label, mk('small', null, fmtMin(l.s)));
    li.title = what;
    ol.append(li);
  }
  return ol;
}

/** The skier's speed, kept for next time (made once: changing it keeps its focus), and "Mine" once enough of their
 *  skiing is measured. */
function speedRow() {
  const row = mk('div', 't-seg ski-speed'); // the app's segmented control (index.html)
  row.setAttribute('role', 'radiogroup');
  row.setAttribute('aria-label', 'Your speed');
  for (const [v, text] of [...SPEEDS, ['mine', 'Mine']]) {
    const b = mk('button', null, String(text));
    b.type = 'button';
    b.dataset.v = String(v);
    b.setAttribute('role', 'radio');
    b.addEventListener('click', () => {
      kmhPick = ctxStorage?.set('kmh', String(v)) ? null : String(v);
      syncSpeed();
      plan(false);
    });
    row.append(b);
    if (v === 'mine') mineBtn = b;
  }
  radioKeys(row, (i) => { const b = row.children[i] as HTMLElement; b.click(); b.focus(); });
  return row;
}

/** The speed row as saved: "Mine" in it only while there is a measured speed (out of the row, not hidden, so the
 *  arrow keys skip it), and the one picked. */
function syncSpeed() {
  const row = mineBtn?.parentElement || panel?.querySelector('.ski-speed');
  if (!row || !mineBtn) return;
  const mine = measuredKmh(history);
  if (!mine) mineBtn.remove();
  else {
    mineBtn.textContent = 'Mine'; // (the km/h would not fit at 320 px)
    mineBtn.setAttribute('aria-label', mineBtn.title = `Mine, ${mine} km/h measured`);
    if (mineBtn.parentElement !== row) row.append(mineBtn); // (moving it again would take its focus)
  }
  const now = kmh();
  const picked = savedKmh() === 'mine' && mine ? 'mine'
    : String(SPEEDS.reduce((a, b) => (Math.abs(b[0] - now) < Math.abs(a[0] - now) ? b : a))[0]);
  for (const x of row.children as HTMLCollectionOf<HTMLElement>) {
    x.setAttribute('aria-checked', String(x.dataset.v === picked));
    x.classList.toggle('active', x.dataset.v === picked); // (.t-seg's look)
    x.tabIndex = x.dataset.v === picked ? 0 : -1;
  }
}

// ---- Ski down: on a mountain, the journeys to a place outside its area begin with the lifts down; a row above them
//      offers skiing down to where they leave the lifts, and the journeys on from there ('journey.optionRows') ----

/** Skis off and on to the stop, s. */
const DOWN_BUFFER_S = 5 * 60;
/** For a list of journeys: the valley stop, the time on skis to it (`s`: buffer and whole minutes in; `ski`: as the ski
 *  panel says it), and the journeys on from it once planned (undefined while on their way; null: none). null: no Ski
 *  down for that list. */
type Down = { valley: End; s: number; ski: number; on?: JourneyOptions | null };
let downs = new WeakMap<JourneyOptions, Down | null>();
/** The lists whose Ski down row is drawn (a trip has one row: Ski there gives way to it). */
let downShown = new WeakSet<JourneyOptions>();
/** The plan a new way down started from its card (journey.req), until it is shown: the map then goes back to the way on skis. */
let skiReq = 0;
/** The trip Ski down set: planned from the valley stop, leaving `s` after `from` (ms: when skiing starts); `origin`,
 *  where you ski down from (the trip's own start, which stays yours), and the trip's own time (`query`, JSON: planned
 *  again for another time, or to another place `to`, it is another trip). */
let downTrip: { valley: End; from: number; s: number; origin: JourneyOrigin; to: JourneyDest; query: string; on: JourneyVia | null } | null = null;
/** No other via than the trip's then (`was`): its stay may change, or it may go (passed, or taken away), but a via
 *  picked elsewhere is another trip (planned again from its own ends, where it may be on the way down: viaOnLifts()). */
const viaKept = (was: JourneyVia | null) => !journey.via || journey.via === was || sameEnds(journey.via, was);
/** The time on skis, with a buffer, to the whole minute. */
const skiS = (s: number, buffer: number) => Math.ceil((s + buffer) / 60) * 60;
const downS = (s: number) => skiS(s, DOWN_BUFFER_S);
/** The trip Ski down set is still the one planned (from the valley stop, at the trip's own time). */
const downOn = () => !!downTrip && journey.dest === downTrip.to && journey.origin?.ll === downTrip.valley.ll && JSON.stringify(journey.query) === downTrip.query
  && viaKept(downTrip.on);
/** The trip's journeys from the valley stop, leaving at `t` (ms): the start in the search and the time chip stay
 *  yours (you, or the place picked; your time); only the plan is from the stop, at its time. `own`: where you ski
 *  down from (what the trip's history entry keeps). */
const fromValley = (t: number, valley: End, own: JourneyOrigin) => showDestinationJourney(journey.dest!, true, undefined,
  { query: journey.query, origin: { ll: valley.ll, label: valley.title, query: { mode: 'dep', date: swissDate(t), time: swissHm(t) }, own } });
/** The way down picked, or its time, changed (another speed, another run, the lifts' status): the trip from the valley
 *  leaves when you are down by it, planned again. */
function downInStep() {
  const r = options[chosen];
  if (!r || !downTrip || dest !== downTrip.valley || !downOn() || downS(r.s) === downTrip.s) return;
  downTrip.s = downS(r.s);
  // from where you are: the time left from now (or from the later time asked); from a start picked: from when skiing started
  const t = from && from === start ? upMin(downTrip.from + downTrip.s * 1000) : downAt(journey.query, nowMs(), downTrip.s);
  if (fromValley(t, downTrip.valley, downTrip.origin)) skiReq = journey.req;
}

/** A row above the journeys (the list's "Already on board?" card's look, ski.css): the skier, what it offers, how. */
function skiRow(cls: string, title: string, run: () => void, ...how: (string | Node)[]) {
  const name = h('b', null, title);
  name.translate = false;
  const ic = h('span', 'ob-ic');
  ic.innerHTML = SKIER;
  return h('div', `obcard ${cls}`, kBtn('ob-ask', null, run, ic, h('span', 'ob-text', name, h('small', null, ...how)), kIcon('right', 16, 'ob-go')));
}

/** The way down and the journeys on from the valley, worked out once a list (the row asks again at every drawing). */
function planDown({ origin, dest, query, options: o }: JourneyTrip) {
  const info = areaAt(origin.ll, MARGIN), stop = valleyStop(o), area = info && loaded.get(info.id);
  // (nor when the trip's via is on the lifts down: skiing down passes it by)
  if (!info || inBox(dest.lngLat, info.b, MARGIN) || viaOnLifts(o, journey.via)) { downs.set(o, null); return; }
  // (none starts with a lift yet: Earlier and Later add journeys to the same list, asked again at the next drawing)
  const pos = stop?.quay ? ll(stop.quay.pos) : null;
  if (!stop || !pos) return;
  // (worked out at a drawing once it is there, the clock's every few seconds; failed: not asked again for this list)
  if (!area) { loadArea(info.id).then((a) => { if (!a) downs.set(o, null); }); return; }
  const kanteId = stop.quay!.stationId, valley: End = { title: stopName(stop), ll: pos, area: info.id, skisDown: true, trip: () => downOn() };
  const r = skiRouteOptions(area, origin.ll, pos, kmh(), busyOn ? waits(area, known.get(info.id) ?? null) : undefined, true).at(-1);
  // down: the way there ends on a run (one that ends riding a lift up goes over a pass, not down to the valley)
  const down = r && r.legs.filter((l) => l.kind !== 'walk').at(-1)?.kind === 'piste';
  if (!r || !down || sameEnds({ title: '', lngLat: pos, kanteId }, dest)) { downs.set(o, null); return; }
  const d: Down = { valley, s: downS(r.s), ski: r.s };
  downs.set(o, d);
  const t = downAt(query, nowMs(), d.s);
  // (through the trip's via station, as the journey from the valley a tap plans goes)
  KanteJourney.plans(pos, dest, { mode: 'dep', date: swissDate(t), time: swissHm(t) }, undefined, journey.via).catch(() => null).then((on) => {
    d.on = on;
    if (layer && journey.options === o) refreshList(); // (switched off, or another trip meanwhile: nothing to draw)
  });
}

/** With the bike add-on on too, no ski row outside ski season (the journey's Swiss date: the bike rows' then). */
const offSeason = (q: JourneyTrip['query']) => !!ctxIsOn?.('mtb') && !skiSeason(askedAt(q, nowMs()));

/** The row: down to the valley on skis, then the journey from there that arrives first of those you are down for. */
function downRow(trip: JourneyTrip): HTMLElement | null {
  const { origin, query, options: o } = trip;
  if (offSeason(query)) return null;
  // shortcut: not for "Arrive by" (that would plan back from the valley's arrival), until it is asked for
  if (query.mode === 'arr') return null;
  if (!downs.has(o)) planDown(trip);
  const d = downs.get(o);
  if (!d?.on) return null;
  // the one that arrives first of those you are down for
  // shortcut: once the last of them has left, no row until the trip is planned again; planned again here if that bites
  const first = firstIn(d.on, downAt(query, nowMs(), d.s));
  if (!first) { downShown.delete(o); return null; }
  downShown.add(o);
  return skiRow('ski-down', `Ski down to ${d.valley.title}`, () => skiDown(o, origin, d),
    `About ${fmtMin(d.ski)} on skis, then `, ...badges(first.c), ` · arrive ${fmtTime(upMin(first.arr))}`);
}

/** Ski down tapped: the trip's journeys from the valley stop when you are down there, the way down at the start of
 *  the journey's timeline and on the map. */
function skiDown(o: JourneyOptions, origin: JourneyTrip['origin'], d: Down) {
  if (!layer || journey.options !== o || !journey.dest) return;
  const picked = searchState.tripStart, t = downAt(journey.query, nowMs(), d.s);
  if (!fromValley(t, d.valley, origin)) return;
  downTrip = { valley: d.valley, from: t - d.s * 1000, s: d.s, origin, to: journey.dest, query: JSON.stringify(journey.query), on: journey.via };
  // the way down from where the trip started: the start picked, else you (where you are now), else where it was planned
  start = picked ? { title: picked.title, ll: picked.lngLat } : userLngLat ? null : { title: origin.label, ll: origin.ll };
  onJourney(d.valley);
}

/** A journey's way on skis planned (its card stays shut: the journey is on show), the last one's gone first (not
 *  the same kind of route as that). */
function onJourney(end: End) {
  options = [];
  noWay = null;
  dest = end;
  plan(false);
}

/** When the trip really starts (Ski down: leaving where you ski down from, the journey's departure `t` less the time
 *  on skis and its buffer, to the minute before) or ends (Ski there: at the place, its arrival `t` plus those, to the
 *  next minute, as the row counts it), ms, with the way on skis picked. */
const skiStart = (t: number, r: Route) => Math.floor((t - downS(r.s) * 1000) / 60_000) * 60_000;
const skiEnd = (t: number, r: Route) => upMin(t + ((thereTrip?.via?.stayS || 0) + skiS(r.s, THERE_BUFFER_S)) * 1000);
/** A journey of the trip with its way on skis: when it really starts or ends (journey.span), for the sheet's and
 *  the list's times and "Leave in" to say what the timeline does. */
function skiSpan(c: Journey) {
  const r = options[chosen];
  if (!r || !dest?.trip?.()) return null;
  return dest.skisDown ? { start: skiStart(connStart(c), r) } : { end: skiEnd(connEnd(c), r) };
}

/** The way on skis of the journey on show, in its timeline (journey.ends): before it, from where you leave (Ski
 *  down), or after it, to the place (Ski there), at the times skiStart() and skiEnd() say; tapped, its card. None
 *  found: why, in its place. */
function skiEnds({ at, time }: JourneyEnd): HTMLElement[] | null {
  if (!dest?.trip?.() || at !== (dest.skisDown ? 'start' : 'end')) return null;
  const r = options[chosen];
  if (!r) return noWay ? [tlSki('', h('strong', null, 'No way on skis right now'), h('span', 'walk-meta', noWay[0], !!noWay[1] && [...saidNodes(noWay[1]), '.']), ...viaNote())] : null;
  const title = `${dest.skisDown ? 'Ski down' : 'Ski'} to ${dest.title}`, kind = kindOf(r), name = h('strong', null, title);
  name.translate = false;
  // (the name in no aria-label, which goes to the page's translation: the rest said in words the eye does not see)
  const meta = h('span', 'walk-meta', kind);
  meta.setAttribute('aria-hidden', 'true');
  const block = tlSki(fmtMin(r.s), kBtn('walk-sum', null, openCard, name, kSaid(`, ${fmtMin(r.s)}, ${kind}. Show the way on skis`), meta),
    ...viaNote(), legList(r));
  return dest.skisDown ? [placeRow(skiStart(time, r), downTrip!.origin.label, 'from'), block]
    : [block, placeRow(skiEnd(time, r), dest.title, 'to')];
}
/** A row of the journey's timeline on skis: the time it takes, the skier on its rail (ski.css), what it says. */
function tlSki(t: string, ...main: Node[]) {
  const ic = h('span', 'ski-ic');
  ic.innerHTML = SKIER;
  return h('li', 'tl-row tl-ski', h('span', 'tl-time', h('small', null, t)), h('span', 'tl-rail ski', ic), h('div', 'tl-main', ...main));
}

/** The card of the journey's way on skis, over the journey sheet (ski.css): another run or speed picked there, the
 *  journey's timeline follows (and Ski down's journeys are planned again); Back closes it, the way stays. */
function openCard() {
  if (!layer || !dest?.trip?.() || !options.length) return;
  document.body.classList.add('ski-over-sheet');
  render('', !!userLngLat);
  fitRoute();
}

// ---- Ski there: to a place on the slopes from outside its area, the journeys may end with a long walk from the lift
//      nearest; a row above them offers the journeys to the top of a lift and skiing on from there, when that arrives
//      first ('journey.optionRows') ----

/** Skis on at the top, s. */
const THERE_BUFFER_S = 2 * 60;
/** A walk at the end of the journeys there this short: they get there already (no Ski there worked out), s. */
const THERE_WALK_S = 5 * 60;
/** For a list of journeys: the place's ski area, and the top stations to leave the journeys at (skiStations()), each
 *  with the journeys to it (null: none) and the time on skis from each stop they get off at (keyed by its position;
 *  `s`: buffer and whole minutes in; `ski`: as the ski panel says it), once all of them are planned (`done`). null: no
 *  Ski there for that list. */
type There = { area: string; tops: { ll: LL; on?: JourneyOptions | null; from?: Map<string, { s: number; ski: number; stop: StopCall; on?: JourneyOptions }>; stayS?: number; dropped?: boolean }[]; done?: boolean };
let theres = new WeakMap<JourneyOptions, There | null>();
/** Where the ski router walks to within REACH_M: a run's point or a lift's end. */
const onSlopes = (a: SkiArea, ll: LL) =>
  [...a.lifts.flatMap((l) => [l.c[0], l.c[l.c.length - 1]]), ...a.pistes.flatMap((p) => p.c)].some((c) => distM(c, ll) <= REACH_M);
/** The trip Ski there set: to the stop at `pos` in place of the place `to`, from `origin` at the trip's time (`query`,
 *  JSON), as then. Planned again from elsewhere (from you again: wherever you are now) or for another time, it is
 *  another trip. */
let thereTrip: { pos: LL; to: JourneyDest; origin: JourneyOrigin | null; query: string; via: JourneyVia | null; on: JourneyVia | null } | null = null;
/** The trip's via at the stop Ski there goes to, which the stop took the place of (trip-ends.ts): said in the way on
 *  skis, with the least stay there before it (skiEnd()), the stop's row above being the via's. */
const viaNote = () => { const v = thereTrip?.via; return v ? [h('span', 'walk-meta', v.stayS ? `Via · stay at least ${kDur(v.stayS)}` : 'Via')] : []; };
const thereOn = () => !!thereTrip && journey.dest?.lngLat === thereTrip.pos && JSON.stringify(journey.query) === thereTrip.query
  && sameOrigin(journey.origin, thereTrip.origin) && viaKept(thereTrip.on);

/** The time on skis the ski card offers from `from` (skiRouteOptions(): the quickest, not a harder run it leaves
 *  out), with a run in it, s; null: none. */
function skiFrom(area: SkiArea, from: LL, to: LL, kmh: number, w?: number[]) {
  const r = skiRouteOptions(area, from, to, kmh, w).at(-1);
  return r && r.legs.some((l) => l.kind === 'piste') ? r.s : null;
}
/** The top stations and the journeys to them, worked out once a list (the row asks again at every drawing): off the
 *  drawing, a station at a time (a route in a large area takes tens of ms; the row answers null till done). */
function planThere({ origin, dest, query, options: o }: JourneyTrip, at: number) {
  // where areas overlap, the one whose runs and lifts are nearest: each loaded first (failed: not asked again for this list)
  const c = areasAt(areas, loaded, dest.lngLat, MARGIN), missing = c.filter((a) => !loaded.has(a.id)), m = theres;
  if (missing.length) { Promise.all(missing.map((a) => loadArea(a.id))).then((got) => { if (got.includes(null)) m.set(o, null); }); return; }
  const info = c[0], area = info && loaded.get(info.id);
  // from in the area: the ski router's; to a stop (or a lift's top in place of a place: the trip Ski there set), the
  // journeys go there
  if (!info || !area || inBox(origin.ll, info.b, MARGIN) || dest.kanteId?.startsWith('st:') || dest.own) { theres.set(o, null); return; }
  // the journeys there end at most a short walk away (a village by the lifts, a top station's restaurant): there already
  const direct = firstIn(o, at), last = direct?.c.parts.at(-1);
  if (direct && (last?.type === 'walk' ? last.durationS : 0) <= THERE_WALK_S) { theres.set(o, null); return; }
  const w = busyOn ? waits(area, known.get(info.id) ?? null) : undefined;
  const prefs = { kmh: kmh(), max: 'freeride' as const, waits: w };
  const t: There = { area: info.id, tops: [] };
  theres.set(o, t);
  // another list on show meanwhile (the next one's worked out at once), or switched off: dropped, and worked out again
  // if that list comes back
  const gone = () => {
    if (m === theres && journey.options === o) return false;
    if (m.get(o) === t) m.delete(o);
    return true;
  };
  const pause = () => new Promise((r) => setTimeout(r));
  (async () => {
    await pause();
    // the stations ranked once (one search for all), then routed in that order till 3 have a run in it
    const ranked = gone() || !onSlopes(area, dest.lngLat) ? [] : skiStations(area, dest.lngLat, prefs, 6), tops: { ll: LL; s: number }[] = [];
    for (const x of ranked) {
      if (gone() || tops.length === 3) break;
      const s = skiFrom(area, x.ll, dest.lngLat, prefs.kmh, w);
      if (s != null) tops.push({ ll: x.ll, s });
      await pause();
    }
    if (gone()) return;
    if (!tops.length) { m.set(o, null); return; }
    t.tops = tops.sort((a, b) => a.s - b.s).map((x) => ({ ll: x.ll }));
    // the way on skis timed again from each stop the journeys get off at, where the ski card starts it (a platform
    // can be 100 m from the lift's top: another way, or only a walk; two platforms: two ways)
    const fromStops = async (x: There['tops'][number], on: JourneyOptions | null) => {
      const quays = new Map((on ? [...on.list, ...(on.walk ? [on.walk] : [])] : []).flatMap((c) => {
        const stop = lastStop(c), q = stop?.quay;
        return q && distM(ll(q.pos), x.ll) <= REACH_M ? [[quayKey(q), { pos: ll(q.pos), stop: stop! }] as const] : [];
      }));
      x.from = new Map();
      for (const [k, { pos, stop }] of quays) {
        if (gone()) return;
        // (a stop away from the via the top station's journeys went without: tapped, its journeys go through it; so
        // timed, viaPastStop(): the walks to the via and back and its stay in their arrival, rideEnd())
        const thru = viaPastStop(journey.via, !!x.dropped, pos) ? await KanteJourney.plans(origin.ll, { lngLat: pos }, query, undefined, journey.via).catch(() => null) : undefined;
        if (gone()) return;
        if (thru === null) continue;
        const s = skiFrom(area, pos, dest.lngLat, prefs.kmh, w);
        if (s != null) x.from.set(k, { s: skiS(s, THERE_BUFFER_S), ski: s, stop, ...(thru ? { on: thru } : {}) });
        await pause();
      }
      x.on = x.from.size ? on : null;
    };
    // (through the trip's via station, as the journeys of the list go; not one at the top station itself: viaToTop())
    await Promise.all(t.tops.map((x) => {
      const v = viaToTop(journey.via, x.ll);
      x.stayS = v.stayS;
      x.dropped = !!journey.via && !v.via;
      return KanteJourney.plans(origin.ll, { lngLat: x.ll }, query, undefined, v.via).catch(() => null).then((on) => fromStops(x, on));
    }));
    if (gone()) return;
    t.done = true;
    if (layer && journey.options === o) refreshList(); // (another trip meanwhile: nothing to draw)
  })().catch(() => { if (!gone()) m.set(o, null); });
}

/** The row: to a lift's top station, then on skis, when that arrives a minute or more before the journeys there do
 *  (a lift that goes there already wins). */
function thereRow(trip: JourneyTrip): HTMLElement | null {
  const { dest, query, options: o } = trip;
  if (offSeason(query)) return null;
  // one row a trip: from a mountain to another area's slopes, starting with the lifts down, it is Ski down's (asked
  // first) while it is worked out or drawn. Shortcut: not for "Arrive by", as Ski down
  const d = downs.get(o);
  if (query.mode === 'arr' || (d && (d.on === undefined || downShown.has(o)))) return null;
  // from the start of the minute asked (a journey leaving in this minute is one to compare with)
  const at = downAt(query, nowMs() - 59_999, 0);
  if (!theres.has(o)) planThere(trip, at);
  const t = theres.get(o);
  if (!t?.done) return null;
  let best: { c: Journey; ski: number; arr: number; stop: StopCall } | null = null;
  for (const x of t.tops) {
    // a journey that rides to the station: its last ride gets off at a stop timed from (within REACH_M of it),
    // the first there by each stop, with the time on skis from that stop
    for (const [k, f] of x.on && x.from ? x.from : []) {
      const got = f.on ? firstIn(f.on, at) : firstIn(x.on!, at, (c) => { const q = lastStop(c)?.quay; return !!q && quayKey(q) === k; });
      // (through the via to the platform: the journey's own arrival there, its walks after the ride in; the engine
      // may have no walk to the via when the ride gets there already)
      const arr = got && (f.on ? got.arr : rideEnd(got.c) + (x.stayS || 0) * 1000) + f.s * 1000;
      if (got && arr && (!best || arr < best.arr)) best = { c: got.c, ski: f.ski, arr, stop: f.stop };
    }
  }
  const direct = firstIn(o, at);
  if (!best || (direct && direct.arr - best.arr < 60_000)) return null;
  // (the platform the way on skis starts from: a journey through the via may get off elsewhere and walk to it)
  const stop = best.stop;
  return skiRow('ski-there', `Ski there from ${stopName(stop)}`, () => skiThere(o, t.area, dest, stop),
    ...badges(best.c), `, then about ${fmtMin(best.ski)} on skis · arrive ${fmtTime(upMin(best.arr))}`);
}

/** Ski there tapped: the trip to the stop's platform instead (not to its station: a journey to another platform walks
 *  to this one, where the way on skis starts), at the time asked, and the way on skis from there at the end of the
 *  journey's timeline and on the map. */
function skiThere(o: JourneyOptions, area: string, to: JourneyDest, stop: StopCall) {
  if (!layer || journey.options !== o) return;
  const pos = ll(stop.quay!.pos), was = journey.via;
  // a via at the stop goes, as the destination's does (trip-ends.ts, the same test): set aside, its stay spent before
  // skiing on, given back with the place (dropTrip(), and a reload's or Back's plan: ownVia). Its station farther from
  // the platform stays a via: the journeys stop there for the stay, then walk to the platform (kept by a bookmark or link)
  const via = was && sameEnds(was, { title: '', lngLat: pos }) ? was : null;
  if (via) setVia(null, false);
  if (!showDestinationJourney({ title: stopName(stop), lngLat: pos, own: to, ownVia: via ?? undefined })) { if (via) setVia(via, false); return; }
  thereTrip = { pos, to, origin: journey.origin, query: JSON.stringify(journey.query), via, on: journey.via };
  start = { title: stopName(stop), ll: pos, area };
  onJourney({ title: to.title, ll: to.lngLat, area, trip: thereOn });
}

// ---- measuring the skier's speed (track.ts): only while switched on, kept on the device ----

const tracking = () => ctxStorage?.get('track') === '1';

function readHistory(): History {
  try { return sanitize(JSON.parse(ctxStorage?.get('history') || '{}')); } catch { return {}; }
}

function record(fix: Fix) {
  if (!tracking()) return;
  // (an area's box is its lines' extent: a skier at the edge of a run is up to SNAP_M outside it)
  // (while one of the areas there is still loading, the nearest is not known yet)
  const c = areasAt(areas, loaded, fix.ll, SNAP_M / 111_195), area = ask(c) && c[0] && loaded.get(c[0].id);
  if (!area) { tracker.last = null; return; }
  const x = trackFix(tracker, area, fix);
  if (!x) return;
  // read again first: history deleted in another tab is not written back from this one's copy
  history = readHistory();
  addStretch(history, swissDate(fix.t), x);
  ctxStorage?.set('history', JSON.stringify(history));
  if (deletedNote) deletedNote.hidden = true;
  if (panel?.classList.contains('open')) syncSpeed(); // ("Mine" comes once there is enough)
}

/** The tallies by the colour shown (expert runs are black too), easiest first. */
function byColour(t: Partial<Record<Difficulty, Tally>>): Map<string, Tally & { d: Difficulty }> {
  const out = new Map<string, Tally & { d: Difficulty }>();
  for (const d of DIFFICULTIES) {
    const x = t[d], o = x && out.get(RUN_NAMES[d]);
    if (!x) continue;
    if (o) { o.s += x.s; o.m += x.m; o.top = Math.max(o.top, x.top); } else out.set(RUN_NAMES[d], { ...x, d });
  }
  return out;
}

/** What was measured: average and top speed by kind of run, on the last day skied and on all. */
function statsTable(): HTMLElement | null {
  const days = Object.keys(history).sort();
  if (!days.length) return null;
  const last = days[days.length - 1];
  const all = byColour(tally(history)), day = byColour(tally(history, [last]));
  const table = mk('table', 'ski-stats');
  table.append(mk('caption', null, 'Average and top speed'));
  const head = mk('tr');
  head.append(mk('td'), mk('th', null, swissDayLabel(fromSwiss(last, '12:00'), Date.now())), mk('th', null, 'All days'));
  for (const th of head.querySelectorAll('th')) th.scope = 'col';
  table.append(head);
  const cell = (t?: Tally) => {
    const td = mk('td', null, t ? `${Math.round(t.m / t.s * 3.6)} km/h` : '–');
    if (t) td.append(mk('small', null, `top ${Math.round(t.top)}`));
    return td;
  };
  for (const [name, t] of all) {
    const tr = mk('tr');
    const th = mk('th');
    th.scope = 'row';
    th.append(mk('span', `ski-dot ${t.d}`), name);
    tr.append(th, cell(day.get(name)), cell(t));
    table.append(tr);
  }
  return table;
}


/** Another sheet has taken over (a journey, the hikes, the places, a bike route): a ski route of its own (not a journey's) goes, and
 *  its requests with it. `now`: its layer closes at once (those above it go: the search the journey replaces); else it
 *  is under the new sheet, and its entry goes once it is on top again (layers.ts popupLayer). */
let gone = false;
function giveWay(now: boolean) {
  if (gone || ownTrip || !layer?.isOpen() || dest?.trip) return;
  hidePanel();
  if (now) layer.closed(); else gone = true;
}

function hidePanel() {
  panel?.classList.remove('open');
  document.body.classList.remove('ski-over-sheet');
  if (dest?.trip?.()) return; // (a journey's way on skis stays: a part of the journey)
  planReq++;
  dest = start = from = null; // the next route starts where you are again
  options = [];
  setRouteLine();
}

/** Asks for each of these areas not loaded yet, once a page (a failed one is not asked again at every fix); whether
 *  each has answered (loaded or failed: one fetched again as the map moves does not hold the toast or tracking up). */
function ask(list: AreaInfo[]): boolean {
  for (const a of list) {
    if (loaded.has(a.id) || askedAreas.has(a.id)) continue;
    askedAreas.add(a.id);
    // (again at once: the GPS can stay quiet while you stand still)
    loadArea(a.id).then(() => { tried.add(a.id); if (here) { welcome(here); position(here); } });
  }
  return list.every((a) => loaded.has(a.id) || tried.has(a.id));
}

// ---- entering a ski area ----

function welcome(ll: LL) {
  const c = areasAt(areas, loaded, ll), a = c[0];
  if (!a || !ask(c) || welcomed.has(a.id)) return; // (once the areas there are loaded: the nearest one)
  welcomed.add(a.id);
  showToast([{ asIs: `${shortName(a.n)}:` }, 'runs and lifts are on the map.'], 5000); // (the name as written)
}

// ---- the area's own piste map (ski/maps.json): a button while you are in an area that has one ----

function position(ll: LL) {
  here = ll;
  // best first (areasAt; else a neighbour's map is offered)
  const c = areasAt(areas, loaded, ll, MARGIN);
  ask(c);
  mapAt = pickMap(maps, c.map((a) => a.id), ll);
  if (mapAt && !mapBtn) {
    const b = mapBtn = mk('button', 'fab ski-map-btn');
    b.type = 'button';
    b.innerHTML = MAP_ICON;
    b.addEventListener('click', () => {
      if (!mapAt || mapDialog) return;
      const { id, m } = mapAt;
      if ('p' in m) openMap(areas.find((a) => a.id === id)!, m); else window.open(m.url, '_blank', 'noopener,noreferrer');
    });
    document.body.append(b); // (after the north button: ski.css puts it below that one while it shows)
  }
  if (mapBtn) {
    const link = !!mapAt && !('p' in mapAt.m);
    mapBtn.hidden = !mapAt;
    mapBtn.setAttribute('aria-label', link ? 'Piste map (opens in a new tab)' : 'Piste map');
    if (link) mapBtn.removeAttribute('aria-haspopup'); else mapBtn.setAttribute('aria-haspopup', 'dialog');
  }
  mapDot?.();
}

/** The map over the whole screen: dragged and pinched (or arrow keys, + and −, the wheel), you a dot on it. */
function openMap(a: AreaInfo, m: PisteMap) {
  const dialog = mapDialog = mk('dialog', 'ski-map');
  // named by its heading, the area's name as written (an aria-label goes to the page's translation)
  const name = h('h2', 'sr-only', 'Piste map', ', ', nameSpan(a.n));
  name.id = 'skiMapName';
  dialog.setAttribute('aria-labelledby', name.id);
  const view = mk('div', 'ski-map-view');
  view.tabIndex = 0;
  view.setAttribute('role', 'group');
  view.setAttribute('aria-label', 'The map: arrow keys move it, + and − zoom');
  const pic = mk('div', 'ski-map-pic');
  pic.style.width = m.w + 'px';
  pic.style.height = m.h + 'px';
  const img = mk('img');
  // named in words of its own, hidden (not an alt, which goes to the page's translation): the area's name as written
  const said = h('span', null, 'The piste map of ', nameSpan(a.n), ', from its lift company');
  said.id = 'skiMapPicName';
  said.hidden = true;
  img.setAttribute('aria-labelledby', said.id); // (no alt: an empty one would make it a decoration)
  img.width = m.w;
  img.height = m.h;
  img.draggable = false;
  img.referrerPolicy = 'no-referrer'; // (the lift company's site need not know the page)
  const dot = mk('div', 'ski-map-dot');
  dot.setAttribute('role', 'img');
  dot.setAttribute('aria-label', 'You are here');
  const note = mk('p', 'ski-map-note');
  note.setAttribute('role', 'status');
  const close = mk('button', 'fab ski-map-close');
  close.type = 'button';
  close.innerHTML = CLOSE_ICON;
  close.setAttribute('aria-label', 'Close');
  close.addEventListener('click', () => dialog.close());
  pic.append(img, dot);
  view.append(pic);
  dialog.append(name, view, close, note, said);

  let state: 'loading' | 'ok' | 'failed' = 'loading';
  const place = () => {
    const xy = state === 'ok' && here ? onMap(m, here) : null;
    dot.hidden = !xy;
    if (xy) { dot.style.left = xy[0] + 'px'; dot.style.top = xy[1] + 'px'; }
    if (state !== 'failed') note.textContent = state === 'loading' ? 'Loading the piste map…' : xy ? '' : 'You are not on this map.';
  };
  // a picture of another size is a new edition, which the control points do not fit
  img.addEventListener('load', () => {
    if (img.naturalWidth !== m.w || img.naturalHeight !== m.h) return broken();
    state = 'ok';
    place();
  });
  const broken = () => {
    state = 'failed';
    pic.hidden = true; // (not its alt text in the corner)
    place();
    const link = mk('a', null, 'Open it');
    link.href = m.url;
    link.target = '_blank';
    link.rel = 'noopener noreferrer';
    note.replaceChildren('The piste map did not load. ', link);
  };
  img.addEventListener('error', broken);
  img.src = m.url;

  // zoom s and offset (tx, ty) of the picture in the view: from the whole of it to twice its size (or filling the view)
  let s = 1, tx = 0, ty = 0;
  const limits = () => {
    const fx = view.clientWidth / m.w, fy = view.clientHeight / m.h;
    return [Math.min(fx, fy), Math.max(2, fx, fy)];
  };
  const apply = () => {
    const [lo, hi] = limits(), vw = view.clientWidth, vh = view.clientHeight;
    s = Math.min(hi, Math.max(lo, s));
    const w = m.w * s, h = m.h * s;
    tx = w <= vw ? (vw - w) / 2 : Math.min(0, Math.max(vw - w, tx));
    ty = h <= vh ? (vh - h) / 2 : Math.min(0, Math.max(vh - h, ty));
    pic.style.transform = `translate(${tx}px, ${ty}px) scale(${s})`;
    dot.style.setProperty('--s', String(1 / s)); // (the dot keeps its size)
  };
  /** Zooms by f about the point (x, y) of the view. */
  const zoom = (f: number, x: number, y: number) => {
    const [lo, hi] = limits(), s0 = s;
    s = Math.min(hi, Math.max(lo, s * f));
    tx = x - (x - tx) * s / s0;
    ty = y - (y - ty) * s / s0;
    apply();
  };
  const fingers = new Map<number, { x: number; y: number }>();
  view.addEventListener('pointerdown', (e) => {
    view.setPointerCapture(e.pointerId);
    fingers.set(e.pointerId, { x: e.clientX, y: e.clientY });
  });
  view.addEventListener('pointermove', (e) => {
    const p = fingers.get(e.pointerId);
    if (!p) return;
    const other = [...fingers.values()].find((q) => q !== p);
    if (!other) { tx += e.clientX - p.x; ty += e.clientY - p.y; apply(); } else {
      // two fingers: the middle moves half as far as this one, and the spread zooms about it
      tx += (e.clientX - p.x) / 2;
      ty += (e.clientY - p.y) / 2;
      const d0 = Math.hypot(p.x - other.x, p.y - other.y), d1 = Math.hypot(e.clientX - other.x, e.clientY - other.y);
      const r = view.getBoundingClientRect();
      zoom(d0 ? d1 / d0 : 1, (e.clientX + other.x) / 2 - r.left, (e.clientY + other.y) / 2 - r.top);
    }
    p.x = e.clientX;
    p.y = e.clientY;
  });
  const lift = (e: PointerEvent) => { fingers.delete(e.pointerId); };
  view.addEventListener('pointerup', lift);
  view.addEventListener('pointercancel', lift);
  view.addEventListener('wheel', (e) => {
    e.preventDefault();
    const r = view.getBoundingClientRect();
    zoom(Math.exp(-e.deltaY / 300), e.clientX - r.left, e.clientY - r.top);
  }, { passive: false });
  view.addEventListener('keydown', (e) => {
    const move = ({ ArrowLeft: [80, 0], ArrowRight: [-80, 0], ArrowUp: [0, 80], ArrowDown: [0, -80] } as Record<string, number[]>)[e.key];
    if (move) { tx += move[0]; ty += move[1]; apply(); } else if (e.key === '+' || e.key === '=' || e.key === '-') {
      zoom(e.key === '-' ? .8 : 1.25, view.clientWidth / 2, view.clientHeight / 2);
    } else return;
    e.preventDefault();
  });
  const onResize = () => apply();
  addEventListener('resize', onResize);
  dialog.addEventListener('close', () => {
    removeEventListener('resize', onResize);
    dialog.remove();
    mapDialog = null;
    mapDot = null;
    mapLayer?.closed();
    if (mapBtn && !mapBtn.hidden) mapBtn.focus({ preventScroll: true });
  });

  document.body.append(dialog);
  dialog.showModal(); // (Escape closes it)
  mapLayer?.open();
  mapDot = place;
  place();
  // first: the picture as high as the view, on you when you are on it
  const [, hi] = limits();
  s = Math.min(hi, Math.max(view.clientWidth / m.w, view.clientHeight / m.h));
  const xy = here && onMap(m, here);
  tx = view.clientWidth / 2 - (xy ? xy[0] : m.w / 2) * s;
  ty = view.clientHeight / 2 - (xy ? xy[1] : m.h / 2) * s;
  apply();
}

export async function activate(ctx: ExtensionContext): Promise<void> {
  ctxStorage = ctx.storage;
  ctxIsOn = ctx.isOn;
  history = readHistory();
  layer = ctx.layer('ski', { close: hidePanel });
  // the piste map is a layer of the Back stack (src/layers.ts): Back closes it, as its button does
  mapLayer = ctx.layer('ski-map', { close: () => mapDialog?.close() });
  const onStyle = () => ensure();
  const onMove = () => { showAreasInView(); };
  map.on('styledata', onStyle);
  map.on('moveend', onMove);
  const removeTap = addMapTap(tap);
  // a new search shows its sheet again, over the one the route came from
  const onFocus = (e: FocusEvent) => { if (e.target instanceof HTMLInputElement && !panel?.contains(e.target)) document.body.classList.remove('ski-over-sheet'); };
  document.addEventListener('focusin', onFocus);
  ctx.onDispose(() => {
    if (dest?.trip) dropTrip(); // (the trip gets its own ends back)
    document.removeEventListener('focusin', onFocus);
    document.body.classList.remove('ski-over-sheet');
    resizeObs?.disconnect();
    document.body.style.removeProperty('--ski-panel-h');
    viewReq++;
    planReq++;
    gone = false;
    busyOn = false;
    forgetStatus();
    map.off('styledata', onStyle);
    map.off('moveend', onMove);
    removeTap();
    closeCard();
    panel?.remove();
    panel = panelBody = mineBtn = null;
    tracker.last = null;
    layer = null;
    dest = start = from = null;
    options = [];
    mapLayer = null;
    mapDialog?.close();
    mapBtn?.remove();
    mapBtn = null;
    here = mapAt = null;
    removeFromMap();
    routeFC = skiFC = { type: 'FeatureCollection', features: [] };
    shownIds = '';
    downs = new WeakMap(); // (journeys on their way when switched off: worked out again when switched on)
    downShown = new WeakSet();
    downTrip = thereTrip = null;
    theres = new WeakMap();
  });
  ensure();

  const res = await fetch(at('ski/areas.json'), { cache: 'no-cache', signal: ctx.signal });
  if (!res.ok) throw new Error(`ski/areas.json: HTTP ${res.status}`);
  areas = await res.json();
  // the piste maps: without them, no Piste map button
  maps = await fetch(at('ski/maps.json'), { cache: 'no-cache', signal: ctx.signal })
    .then((r) => (r.ok ? r.json() : {})).catch(() => ({}));
  if (ctx.signal.aborted) return;
  showAreasInView();

  // a place's card in a ski area: the way there on skis
  ctx.contribute('place.actions', ({ title, lngLat, where }) => {
    if (!areaAt(lngLat, MARGIN)) return null;
    const b = mk('button', where === 'popup' ? 'pl-go ski-alt' : 'ps-action');
    b.type = 'button';
    if (where === 'card') { b.innerHTML = SKIER; b.append(mk('span', null, 'Ski route')); } else b.textContent = 'Ski route';
    b.addEventListener('click', () => {
      if (where === 'popup') { popup.place = null; platformPopup.remove(); }
      routeTo({ title, ll: lngLat }); // (first: a journey's way on skis it replaces takes its card's look with it)
      document.body.classList.toggle('ski-over-sheet', where === 'card' && !!layer); // (ski.css; switched off: no route)
    });
    return b;
  });
  // a long press near runs or lifts: the way there on skis, in place of the trip's From here / To here (one menu, not
  // two). Near: a point the route walks to within REACH_M (a run's, a lift's end); farther (a village), core's menu.
  ctx.contribute('map.press', (ll) => {
    const a = areaAt(ll, MARGIN), d = a && loaded.get(a.id);
    if (!a || !d || !onSlopes(d, ll)) return null;
    if (startHere(areasAt(areas, loaded, ll, MARGIN)).outside) return []; // core's buttons: its To here plans the journey there
    const end: End = { title: 'Dropped pin', ll, area: a.id, said: ['Dropped pin'] };
    return [{ label: 'Start here', pin: 'from', run: () => startAt(end) }, { label: 'Ski here', pin: 'to', run: () => routeTo(end) }];
  });
  ctx.contribute('journey.optionRows', downRow);
  ctx.contribute('journey.optionRows', thereRow); // (after Ski down's: it asks whether the trip is that one's)
  ctx.contribute('journey.ends', skiEnds);
  ctx.contribute('journey.span', skiSpan);
  // another trip, or none: a journey's way on skis goes (there may be no journey again to say it: endJourney)
  ctx.contribute('journey.changed', () => { tripGone(); });
  // a journey started (a place searched for): the ski route goes, as the hikes' sheet does (not from under a journey
  // already on the stack: closing it would close that one above it)
  ctx.contribute('journey.started', () => giveWay(!planLayer.isOpen()));
  ctx.onDispose(LAYERS.onChange(() => {
    const top = LAYERS.top();
    if (gone && top === 'ski') { gone = false; layer?.closed(); } else if (top === 'hikes' || top === 'places' || top === 'mtb') giveWay(false);
  }));
  // the journey from the valley planned again from the way down's card, once there, has moved the map onto it
  // (fitJourney, a frame later): back to the way down
  ctx.contribute('journey.planned', ({ req }) => {
    if (req !== skiReq) return;
    skiReq = 0;
    requestAnimationFrame(() => { if (panel?.classList.contains('open')) fitRoute(); });
  });
  ctx.contribute('position', (fix) => { welcome(fix.ll); record(fix); position(fix.ll); }); // (called at once with the last fix)

  // Add-ons › Ski areas: the Lift busyness switch
  busyOn = ctx.storage.get('busy') === '1';
  const busyRow = switchRow({
    id: 'skiBusy', title: 'Lift busyness',
    note: 'Which lifts are open, and about how long the wait is (an estimate).',
    icon: { path: 'M12 3a9 9 0 1 0 0 18 9 9 0 1 0 0-18zM12 7v5l3 2', color: 'var(--navy)' },
  });
  const busyInput = busyRow.querySelector('input')!;
  busyInput.addEventListener('change', () => {
    busyOn = busyInput.checked;
    if (!busyOn) forgetStatus();
    ctx.storage.set('busy', busyOn ? '1' : '0');
    shownIds = '';
    showAreasInView();
    if (dest) plan(false);
  });
  ctx.contribute('settings.parts', { where: 'ski', element: busyRow, render: () => { busyInput.checked = busyOn; } });

  // Settings › Add-ons › Ski areas: measuring your speed (off until switched on), what it measured, deleting it
  const trackRow = switchRow({ id: 'skiTrack', title: 'Track my skiing speed',
    note: 'In a ski area, your location measures how fast you ski on each kind of run. Kept only on this device.',
    icon: { path: 'M4 17a8 8 0 1 1 16 0M12 17l4-5', color: 'var(--navy)' } });
  const trackInput = trackRow.querySelector('input')!;
  const status = (deletedNote = mk('p', 'set-foot'));
  status.setAttribute('role', 'status');
  status.hidden = true;
  trackInput.addEventListener('change', () => {
    tracker.last = null;
    if (!trackInput.checked) { ctx.storage.remove('track'); return; }
    const saved = ctx.storage.set('track', '1');
    trackInput.checked = saved;
    status.hidden = saved;
    if (!saved) status.textContent = 'Could not save the setting: this browser keeps nothing for the page.';
  });
  const del = mk('button', 'set-reset set-line', 'Delete my ski history');
  del.type = 'button';
  const stats = mk('div');
  del.addEventListener('click', () => {
    if (!window.confirm('Delete the skiing speeds measured on this device?')) return;
    history = {};
    tracker.last = null;
    ctx.storage.remove('history');
    if (ctx.storage.get('kmh') === 'mine') ctx.storage.remove('kmh');
    if (kmhPick === 'mine') kmhPick = null;
    if (document.activeElement === del) trackInput.focus(); // (the button goes)
    status.hidden = false;
    status.textContent = 'Ski history deleted.';
    renderStats();
    if (panel?.classList.contains('open')) plan(false); // not at the speed deleted
  });
  const part = section({ title: 'Your skiing', rows: [trackRow, del], notes: ['Turning it off keeps what was measured. Removed and added back, the add-on tracks again: turn it off first.'] });
  part.querySelector('.set-group')!.after(stats); // what was measured, then the note
  part.append(status);
  ctx.onDispose(() => { deletedNote = null; });
  function renderStats() {
    history = readHistory(); // (changed in another tab)
    if (Object.keys(history).length && status.textContent === 'Ski history deleted.') status.hidden = true; // kept again since
    trackInput.checked = tracking();
    del.hidden = !Object.keys(history).length;
    const table = statsTable(), mine = measuredKmh(history);
    stats.replaceChildren(...(table ? [table] : []),
      ...(mine ? [mk('p', 'set-foot', `Your pace: ${mine} km/h on a blue run. Pick “Mine” under a ski route to use it.`)] : []));
  }
  ctx.contribute('settings.parts', { where: 'ski-track', element: part, render: renderStats });
}
