// ---- The mountain biking add-on (docs/mtb.md): a bike area's trails, the lifts that carry bikes and its places on
//      the map once the map shows it, and the ways by bike to a place, a lift or any spot in it (route.ts): the
//      quickest on S1 trails only, up to S2, S3…, each on the map, one picked in a small panel, with the rider's
//      speed and climbing rate. The data is mtb/ (tools/build_mtb.py): a list of the areas, then each area's own file
//      as the map comes to it. Switched on in its settings, it also measures how fast the rider rides and climbs
//      (track.ts), offered as their speed ("Mine"). On a mountain, the journeys to a place outside the bike areas offer
//      riding down to where they leave the lifts, and on from there (Ride down); to a place near a bike area's trails,
//      the journeys to a lift's top and riding on from there, when that arrives first (Ride there). Either way by bike
//      is then a part of the journey's timeline (journey.ends). Made from the ski add-on, without its lift busyness and piste maps. ----
import { map } from '../../app/map.ts';
import { addMapTap, platformPopup } from '../../app/platforms.ts';
import { journey, popup, sameOrigin, searchState, type JourneyDest, type JourneyOrigin, type JourneyVia } from '../../app/state.ts';
import { startJourney } from '../../app/pill.ts';
import { connEnd, connStart, placeRow, queueSheet, refreshList } from '../../app/sheet-content.ts';
import { h, kBtn, kIcon, kSaid, nameSpan } from '../../app/sheet.ts';
import { fmtTime, kDur, lineLabel, stopName } from '../../app/journey-steps.ts';
import { userLngLat } from '../../app/location.ts';
import { sameEnds, setVia, showDestinationJourney } from '../../app/trip-ends.ts';
import { KanteJourney, lineOf, type Journey, type JourneyOptions } from '../../engine-journey.ts';
import { Bikes, ll, type StopCall } from '../../kante-api.ts';
import { nowMs } from '../../now.ts';
import { overDraped } from '../../app/terrain.ts';
import { currentTheme } from '../../theme.ts';
import { mk } from '../../dom.ts';
import { hideToast, showToast } from '../../toast.ts';
import { section, switchRow } from '../settings-ui.ts';
import { fromSwiss, swissDate, swissDayLabel, swissHm } from '../../swiss-time.ts';
import type { ExtensionContext } from '../api.ts';
import type { JourneyEnd, JourneyTrip } from '../slots.ts';
import { badges, firstIn, lastStop, quayKey, rideEnd, skiSeason, upMin } from '../journey-rows.ts';
import { askedAt, downAt, valleyStop, viaOnLifts } from '../ski/route.ts';
import { LAYERS, type Layer } from '../../layers.ts';
import { planLayer } from '../../app/journey-nav.ts';
import type { Fix } from '../../gps-filter.ts';
import { areasAt, bikeStations, DEFAULT_PREFS, DIFFICULTIES, distM, inBox, mtbRouteOptions, nearestOn, PRESETS, REACH_M, type Difficulty, type Leg, type LngLat as LL, type MtbArea, type Route } from './route.ts';
import { bikeReservation, bikesOk, loadedThere, pickArea, viaPastStop, viaToTop } from './plan.ts';
import { addStretch, deleteHistory, hold, measuredClimb, measuredKmh, readHistory, SNAP_M, tally, trackFix, writeHistory, type History, type Kept, type Tally, type Tracker } from './track.ts';

type AreaInfo = { id: string; n: string; b: [number, number, number, number] };
/** A route's end; `area`, the bike area it was tapped in (area boxes overlap). down: the way down to a journey's valley
 *  stop (Ride down): by bike, no lift ridden down. trip: the way by bike of a journey's (Ride down, Ride there): whether that journey is still
 *  the one planned. While it is, the way is a part of its timeline (journey.ends) and stays on the map, its card shut
 *  or not; the card opens only when that is tapped. */
/** How an end is said, `said`: its names as written ({ asIs }), our words ("Dropped pin", "Gondola, top", "top") in the
 *  app's language; not given, its title is a name (a stop's, a place's): as written, all of it. */
type Said = (string | { asIs: string })[];
type End = { title: string; ll: LL; area?: string; down?: boolean; trip?: () => boolean; said?: Said };
const said = (e: End): Said => e.said ?? [{ asIs: e.title }];
/** …as nodes, the names as written (nameSpan()). */
const saidNodes = (e: End) => said(e).flatMap((p, k) => [...(k ? [' '] : []), typeof p === 'string' ? p : nameSpan(p.asIs)]);
type Speed = { kmh: number; climb: number };

const SOURCE = 'mtb', ROUTE_SOURCE = 'mtb-route';
const MIN_ZOOM = 10;
/** A point this close outside an area's box still belongs to it (a hut just off the last trail). */
const MARGIN = REACH_M / 111_195;
const LIFT_NAMES: Record<string, string> = {
  chair_lift: 'Chair lift', gondola: 'Gondola', cable_car: 'Cable car', mixed_lift: 'Gondola', funicular: 'Funicular',
};
const PLACE_NAMES: Record<string, string> = {
  restaurant: 'Restaurant', cafe: 'Café', fast_food: 'Snack bar', bar: 'Bar', pub: 'Bar', alpine_hut: 'Mountain hut',
  bicycle: 'Bike shop', bicycle_rental: 'Bike rental', bicycle_repair_station: 'Repair station',
};
/** Places for the bike, not for the rider: drawn in a colour of their own. */
const BIKE_PLACES = ['bicycle', 'bicycle_rental', 'bicycle_repair_station'];
const BIKE = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M2 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M15 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M5.5 16l4-7.5h6l3 7.5M9.5 8.5L12 16H5.5M12 16l3.5-7.5"/></svg>';
const CLOSE_ICON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" aria-hidden="true"><path d="M6.5 6.5l11 11M17.5 6.5l-11 11"/></svg>';

/** A trail's colour by its S-grade (`d`, -1: not rated: muted). S3 and S5 are both black (white in dark mode): S4 and
 *  S5 are dashed besides (the hard-layer), so the colour is never the only difference. */
const trailColor = (dark: boolean): maplibregl.ExpressionSpecification => ['match', ['get', 'd'],
  0, '#1f8a3a', 1, '#2a6fdb', 2, '#d8312b', [3, 5], dark ? '#eeeeee' : '#111111', 4, dark ? '#c99bf5' : '#6b21a8',
  dark ? '#7a7a80' : '#9a9aa0'];

let areas: AreaInfo[] = [];
const loaded = new Map<string, MtbArea>();
const loading = new Map<string, Promise<MtbArea | null>>();
let shownIds = '', viewReq = 0, planReq = 0;
let mtbFC: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };
let options: Route[] = [], chosen = 0, from: End | null = null;
let routeFC: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };
let dest: End | null = null, start: End | null = null;
let panel: HTMLElement | null = null, panelBody: HTMLElement | null = null, layer: Layer | null = null, card: HTMLElement | null = null;
let ctxStorage: ExtensionContext['storage'] | null = null, ctxIsOn: ExtensionContext['isOn'] | null = null;
let pick: { kmh: string; climb: string } | null = null; // the speed picked when storage would not keep it (blocked or full)
let resizeObs: ResizeObserver | null = null;
let history: History = {}, mineBtn: HTMLButtonElement | null = null, deletedNote: HTMLElement | null = null;
const tracker: Tracker = { last: null };
/** Areas asked for at a GPS fix (ask): each once a page (a failed one is not asked again at every fix); `tried`, those answered. */
const askedAreas = new Set<string>(), tried = new Set<string>();
const welcomed = new Set<string>();
let startToast = 0; // "Now tap a restaurant or a lift": gone once the route is there
let here: LL | null = null;
let signal: AbortSignal | null = null; // the activation's (ctx.signal)
/** The areas the destination is in (planned again at the first fix in any of them), what opened the panel (focus
 *  goes back to it), and the map's padding before a route was fitted (a place sheet's, put back when it closes). */
let cands: AreaInfo[] = [], trigger: Element | null = null, padBefore: maplibregl.PaddingOptions | null = null;

/** The bike area a point is in: where boxes overlap, the one whose trails and lifts are nearest, of those loaded (areasAt). */
const areaAt = (ll: LL, m = 0) => areasAt(areas, loaded, ll, m)[0] || null;
const at = (file: string) => new URL(file, document.baseURI).href;
/** The areas a route to `end` is planned in (plan()): those holding it, the one tapped first. */
function areasFor(end: End): AreaInfo[] {
  const list = areasAt(areas, loaded, end.ll, MARGIN), tapped = end.area ? areas.find((a) => a.id === end.area) : undefined;
  return tapped && !list.includes(tapped) ? [tapped, ...list] : list;
}
/** Near a graded or signposted trail (along it, not only at its vertices) or a lift's end: where the route walks to
 *  within REACH_M, not near roads alone (a town's station). */
const nearTrails = (d: MtbArea, ll: LL) => nearestOn({ ...d, trails: d.trails.filter((t) => t.d !== undefined || t.r) }, ll);
/** An area's name up to its first "/" (for toasts and cards). */
const shortName = (n: string) => n.split('/')[0].trim();
/** A trail leg's S-grade (route.ts writes it as `what`), else null. */
const gradeOf = (l: Leg): Difficulty | null => (l.kind === 'trail' && /^[0-5]$/.test(l.what ?? '') ? Number(l.what) as Difficulty : null);

function loadArea(id: string): Promise<MtbArea | null> {
  if (loaded.has(id)) return Promise.resolve(loaded.get(id)!);
  let p = loading.get(id);
  if (!p) {
    const sig = signal; // this activation's: an answer after switching off is dropped, not kept for the next
    p = fetch(at(`mtb/${id}.json`), { cache: 'no-cache', signal: sig ?? undefined }).then((r) => (r.ok ? r.json() : null))
      .then((a: MtbArea | null) => { if (sig?.aborted) return null; if (a) loaded.set(id, a); return a; }, () => null)
      .finally(() => { if (loading.get(id) === p) loading.delete(id); });
    loading.set(id, p);
  }
  return p;
}

const saved = () => pick ?? { kmh: ctxStorage?.get('kmh') ?? '', climb: ctxStorage?.get('climb') ?? '' };

/** The speed measured (track.ts): the climbing rate from the speed on the flat while too little climbing is measured. */
function mine(): Speed | null {
  const kmh = measuredKmh(history);
  return kmh ? { kmh, climb: measuredClimb(history, kmh) ?? Math.round(kmh * 37.5 / 50) * 50 } : null;
}

/** The speed picked: a preset's, or 'mine', the one measured (while there is one). */
function speed(): Speed {
  const s = saved(), m = s.kmh === 'mine' && mine();
  if (m) return m;
  const kmh = Number(s.kmh), climb = Number(s.climb);
  return { kmh: kmh >= 5 && kmh <= 50 ? kmh : DEFAULT_PREFS.kmh, climb: climb >= 100 && climb <= 2000 ? climb : DEFAULT_PREFS.climb };
}

// ---- the map: the trails, lifts and places of the areas in view, and the route ----

function featuresOf(id: string, a: MtbArea): GeoJSON.Feature[] {
  return [
    ...a.trails.map((t): GeoJSON.Feature => ({ type: 'Feature', properties: { t: 'p', d: t.d ?? -1, n: t.n || t.r || '' }, geometry: { type: 'LineString', coordinates: t.c } })),
    ...a.lifts.map((l, i): GeoJSON.Feature => ({ type: 'Feature', properties: { t: 'l', a: id, i, n: l.n || '' }, geometry: { type: 'LineString', coordinates: l.c } })),
    ...a.places.map((p, i): GeoJSON.Feature => ({ type: 'Feature', properties: { t: 'h', a: id, i, n: p.n, b: BIKE_PLACES.includes(p.k) }, geometry: { type: 'Point', coordinates: p.c } })),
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
  if (have.join() === shownIds) return;
  shownIds = have.join();
  mtbFC = { type: 'FeatureCollection', features: have.flatMap((id) => featuresOf(id, loaded.get(id)!)) };
  (map.getSource(SOURCE) as maplibregl.GeoJSONSource | undefined)?.setData(mtbFC);
}

const UNDER_ROUTE = ['mtb-roads', 'mtb-trails', 'mtb-trails-hard', 'mtb-lifts'];
const LAYER_IDS = ['mtb-roads', 'mtb-trails', 'mtb-trails-hard', 'mtb-lifts', 'mtb-route-other', 'mtb-route-halo', 'mtb-route', 'mtb-route-lift', 'mtb-places', 'mtb-route-end', 'mtb-line-names', 'mtb-place-names'];

function layers(dark: boolean): maplibregl.LayerSpecification[] {
  const ink = dark ? '#d1d1d6' : '#2c2c2e', halo = dark ? '#1c1c1e' : '#ffffff';
  const names = { 'text-font': ['Frutiger Neue Regular'], 'text-size': 11 };
  const trail = (from: number, to: number) => ['all', ['==', ['get', 't'], 'p'], ['>=', ['get', 'd'], from], ['<=', ['get', 'd'], to]];
  const width = ['interpolate', ['linear'], ['zoom'], 10, 1.2, 15, 4];
  return [
    // roads and tracks not rated, for getting about: thinner and muted, under the trails
    { id: 'mtb-roads', type: 'line', source: SOURCE, minzoom: MIN_ZOOM, filter: trail(-1, -1),
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': trailColor(dark), 'line-opacity': .8, 'line-width': ['interpolate', ['linear'], ['zoom'], 10, .6, 15, 2] } },
    { id: 'mtb-trails', type: 'line', source: SOURCE, minzoom: MIN_ZOOM, filter: trail(0, 3),
      layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': trailColor(dark), 'line-width': width } },
    // S4 and S5 dashed: told from S2 and S3 without their colour
    { id: 'mtb-trails-hard', type: 'line', source: SOURCE, minzoom: MIN_ZOOM, filter: trail(4, 5),
      layout: { 'line-join': 'round' }, paint: { 'line-color': trailColor(dark), 'line-dasharray': [2, 1.2], 'line-width': width } },
    { id: 'mtb-lifts', type: 'line', source: SOURCE, minzoom: MIN_ZOOM, filter: ['==', ['get', 't'], 'l'],
      paint: { 'line-color': ink, 'line-width': ['interpolate', ['linear'], ['zoom'], 10, .8, 15, 2] } },
    // the options not picked: grey, under the one picked (a tap on one picks it); the area fades under them (dim)
    { id: 'mtb-route-other', type: 'line', source: ROUTE_SOURCE, filter: ['!', ['get', 'sel']], layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': dark ? '#8e8e93' : '#9a9aa0', 'line-opacity': .8, 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 4, 15, 8] } },
    // the one picked: a casing as the app's journeys have (journey-map.ts), its lifts dashed
    { id: 'mtb-route-halo', type: 'line', source: ROUTE_SOURCE, filter: ['get', 'sel'], layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': dark ? '#0B0D10' : '#FFFFFF', 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 5.5, 15, 10] } },
    { id: 'mtb-route', type: 'line', source: ROUTE_SOURCE, filter: ['all', ['get', 'sel'], ['!=', ['get', 'kind'], 'lift']], layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': ['match', ['get', 'kind'], 'walk', '#8e8e93', trailColor(dark)],
        'line-width': ['interpolate', ['linear'], ['zoom'], 10, 2.5, 15, 5] } },
    { id: 'mtb-route-lift', type: 'line', source: ROUTE_SOURCE, filter: ['all', ['get', 'sel'], ['==', ['get', 'kind'], 'lift']],
      paint: { 'line-color': ink, 'line-dasharray': [1.5, 1], 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 2.5, 15, 5] } },
    // places to eat orange, places for the bike teal
    { id: 'mtb-places', type: 'circle', source: SOURCE, minzoom: 12, filter: ['==', ['get', 't'], 'h'],
      paint: { 'circle-radius': ['interpolate', ['linear'], ['zoom'], 12, 4, 16, 7], 'circle-color': ['case', ['get', 'b'], '#0f8b8d', '#FF7241'],
        'circle-stroke-color': halo, 'circle-stroke-width': 2 } },
    // where the route ends, in the colour of the app's destination pin (.pin-art.to), not faded with the area
    { id: 'mtb-route-end', type: 'circle', source: ROUTE_SOURCE, filter: ['==', ['get', 'kind'], 'end'],
      paint: { 'circle-radius': ['interpolate', ['linear'], ['zoom'], 10, 5, 16, 8], 'circle-color': dark ? '#F2F3F5' : '#14161A',
        'circle-stroke-color': halo, 'circle-stroke-width': 2.5 } },
    { id: 'mtb-line-names', type: 'symbol', source: SOURCE, minzoom: 14, filter: ['!=', ['get', 't'], 'h'],
      layout: { ...names, 'symbol-placement': 'line', 'text-field': ['get', 'n'] },
      paint: { 'text-color': ink, 'text-halo-color': halo, 'text-halo-width': 1.4 } },
    { id: 'mtb-place-names', type: 'symbol', source: SOURCE, minzoom: 14, filter: ['==', ['get', 't'], 'h'],
      layout: { ...names, 'text-field': ['get', 'n'], 'text-anchor': 'top', 'text-offset': [0, .9], 'text-optional': true },
      paint: { 'text-color': ink, 'text-halo-color': halo, 'text-halo-width': 1.4 } },
  ] as maplibregl.LayerSpecification[];
}

/** The sources and layers, on every style the map gets (a new theme or view comes without them). */
function ensure() {
  try {
    if (!map.getSource('route')) return; // the app's style is not there yet
    if (!map.getSource(SOURCE)) map.addSource(SOURCE, { type: 'geojson', data: mtbFC });
    if (!map.getSource(ROUTE_SOURCE)) map.addSource(ROUTE_SOURCE, { type: 'geojson', data: routeFC });
    if (map.getLayer(LAYER_IDS[0])) return;
    // the trails, roads and lifts under the journey's route (as the hikes' trail); the rest over the map's draped
    // layers (terrain.ts overDraped), under its names
    const route = map.getLayersOrder().find((id) => id.startsWith('route-'));
    const before = overDraped(...LAYER_IDS);
    for (const l of layers(currentTheme() === 'dark')) map.addLayer(l, UNDER_ROUTE.includes(l.id) && route ? route : before);
    dim();
  } catch { /* the style is still on its way: its 'styledata' comes */ }
}

/** While routes are on the map, the area's trails, lifts, places and names fade (MapLibre's own transition). */
const DIM = [['mtb-roads', ['line-opacity'], .8], ['mtb-trails', ['line-opacity'], 1], ['mtb-trails-hard', ['line-opacity'], 1],
  ['mtb-lifts', ['line-opacity'], 1], ['mtb-places', ['circle-opacity', 'circle-stroke-opacity'], 1],
  ['mtb-line-names', ['text-opacity'], 1], ['mtb-place-names', ['text-opacity'], 1]] as const;
function dim() {
  const k = routeFC.features.length ? .25 : 1;
  for (const [id, props, o] of DIM) if (map.getLayer(id)) for (const p of props) map.setPaintProperty(id, p, k * o);
}

function removeFromMap() {
  for (const id of [...LAYER_IDS].reverse()) if (map.getLayer(id)) map.removeLayer(id);
  for (const id of [SOURCE, ROUTE_SOURCE]) if (map.getSource(id)) map.removeSource(id);
}

function setRouteLine() {
  routeFC = { type: 'FeatureCollection', features: options.flatMap((r, o) => r.legs.map((l): GeoJSON.Feature => ({
    type: 'Feature', properties: { sel: o === chosen, kind: l.kind, d: gradeOf(l) ?? -1 },
    geometry: { type: 'LineString', coordinates: l.c },
  }))) };
  if (options.length && dest) routeFC.features.push({ type: 'Feature', properties: { kind: 'end', sel: false }, geometry: { type: 'Point', coordinates: dest.ll } });
  (map.getSource(ROUTE_SOURCE) as maplibregl.GeoJSONSource | undefined)?.setData(routeFC);
  dim();
  queueSheet(); // (the journey's timeline says the way by bike: another one, or none)
}

// ---- taps: a place or a lift opens its card ----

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
  const layersShown = ['mtb-places', 'mtb-lifts'].filter((id) => map.getLayer(id));
  if (!layersShown.length) return best;
  const r = 16;
  const found = map.queryRenderedFeatures([[p.x - r, p.y - r], [p.x + r, p.y + r]], { layers: layersShown });
  for (const f of found) {
    const a = loaded.get(f.properties.a as string);
    if (!a) continue;
    const i = f.properties.i as number, id = f.properties.a as string;
    // a lift's line is drawn over everything near it: a place on it wins when as near; its route open, its lift card
    // first: the other add-on may draw the same lift
    const d = f.properties.t === 'h' ? map.project(a.places[i].c).dist(p) : pxToLine(p, a.lifts[i].c) + (panel?.classList.contains('open') ? 3.5 : 4);
    if (d > r || (best && best.d <= d)) continue;
    best = { d, open: f.properties.t === 'h' ? () => placeCard(id, a, i) : () => liftCard(id, a, i, map.unproject(p).toArray() as LL) };
  }
  return best;
}

function showCard(ll: LL, title: string, sub: (string | Node)[], items: HTMLElement[], named = true) {
  const body = mk('div', 'pl-body');
  const head = mk('div', 'pf-head');
  const name = mk('div', 'pf-name');
  // a name, as written; else (an unnamed lift's kind) our word, in a span of its own (translate.ts NAMES keeps the
  // text right in .pf-name > b as written)
  const b = mk('b', null, named ? title : null);
  if (named) b.translate = false; else b.append(mk('span', null, title));
  name.append(b, h('small', null, ...sub));
  head.append(name);
  body.append(head, ...items);
  card = body;
  popup.req++;
  popup.place = null;
  platformPopup.setLngLat(ll).setDOMContent(body).addTo(map);
}
const closeCard = () => { if (card && platformPopup.getElement()?.contains(card)) platformPopup.remove(); card = null; };
function button(text: string, primary: boolean, fn: () => void) {
  const b = mk('button', primary ? 'pl-go' : 'pl-go mtb-alt', text);
  b.type = 'button';
  b.addEventListener('click', () => { closeCard(); fn(); });
  return b;
}
// a trip from outside the areas there (a start picked in the valley, or you at home): the journey there. Of the areas
// a place is in (boxes overlap), any holding the start counts, as pickArea tries them
const fromOutside = (list: AreaInfo[]) => {
  const from = searchState.tripStart?.lngLat || start?.ll || userLngLat;
  return !!from && !list.some((a) => inBox(from, a.b, MARGIN));
};
// the card's primary button: by bike only when plan() has a start in an area there (pickArea: one picked here, not a
// journey's: routeTo drops that; else you, with no trip from outside), else the journey there
const canRide = (list: AreaInfo[]) => (!dest?.trip && !!start && list.some((a) => inBox(start!.ll, a.b, MARGIN)))
  || (!fromOutside(list) && !!userLngLat && list.some((a) => inBox(userLngLat!, a.b, MARGIN)));
const goButton = (text: string, end: End) => canRide(areasFor(end))
  ? button(text, true, () => routeTo(end))
  : button('Go there', true, () => showDestinationJourney({ title: end.title, lngLat: end.ll }));
function placeCard(id: string, a: MtbArea, i: number) {
  const p = a.places[i];
  const end: End = { title: p.n, ll: p.c, area: id };
  // (the area's name as written, out of the page's translation: nameSpan(); the kind with its dot, as a train's
  // "Restaurant" is another word in the app's own German)
  showCard(p.c, p.n, [`${PLACE_NAMES[p.k] || 'Place'} · `, nameSpan(shortName(a.n))],
    [goButton('Ride here', end), button('Start here', false, () => startAt(end))]);
}
/** A lift's top as a start: by its name as written and our "top" ("Kreuzboden, top"), or its kind ("Gondola, top"). */
export function liftTopEnd(id: string, l: { n?: string; k: string }, top: LL): End {
  const kind = LIFT_NAMES[l.k] || 'Lift';
  return { title: `${l.n || kind}, top`, ll: top, area: id, said: l.n ? [{ asIs: `${l.n},` }, 'top'] : [`${kind}, top`] };
}
function liftCard(id: string, a: MtbArea, i: number, tapped: LL) {
  const l = a.lifts[i];
  const kind = LIFT_NAMES[l.k] || 'Lift';
  const name = l.n || kind;
  const bottom = l.c[0], top = l.c[l.c.length - 1];
  showCard(tapped, name, [l.n ? `${kind} · ` : '', nameSpan(shortName(a.n))], [
    // (no bike tag in OpenStreetMap: a gondola or cable car taken to carry bikes, tools/build_mtb.py)
    ...(l.u ? [mk('p', 'mtb-unsure', 'Bikes: check with the operator')] : []),
    goButton('Ride to this lift', { title: name, ll: bottom, area: id }),
    button('Start at its top', false, () => startAt(liftTopEnd(id, l, top))),
  ], !!l.n);
}

// ---- the route and its panel ----

/** What the toast says once a start is picked: its names as written, the rest in the app's language. */
export function startWords(end: End): Said {
  return ['Start:', ...said(end).map((p, k, all) => (k < all.length - 1 ? p : typeof p === 'string' ? `${p}.` : { asIs: `${p.asIs}.` })), 'Now tap a place or a lift, or hold a spot near a trail.'];
}
function startAt(end: End) {
  if (!layer) return; // switched off: a card's button left behind
  if (dest?.trip) dropTrip(); // (a journey's way by bike is not planned from elsewhere: the trip gets its ends back)
  start = end;
  if (dest) plan(true);
  else startToast = showToast(startWords(end), 8000);
}

function routeTo(end: End) {
  if (!layer) return;
  if (dest?.trip) dropTrip(); // (as startAt())
  // what opened it gets the focus back when it closes (a button of a card gone by then: the map)
  if (!panel?.classList.contains('open')) trigger = document.activeElement;
  dest = end;
  if (gone) { gone = false; layer.out(); } // (under the sheet it gave way to: on top again, and that one gives way)
  layer.open(); // at once: Back while the area is still loading closes it (hidePanel), and the route does not come later
  plan(true);
}

function fmtMin(s: number) {
  const m = Math.max(1, Math.round(s / 60)); // whole minutes first: 7170 s is 2 h 0 min, not 1 h 60 min
  return m < 60 ? `${m} min` : `${Math.floor(m / 60)} h ${m % 60} min`;
}
const fmtKm = (m: number) => (m < 950 ? `${Math.round(m / 50) * 50} m` : `${(m / 1000).toFixed(1)} km`);

let fitPending = false;
/** Why a journey's way by bike has none (null while it is planned, or has one), and the start it names: said in its
 *  timeline, the name as written (nameSpan()). */
let noWay: [text: string, from?: End] | null = null;
/** No route there: the panel and the line of the last one go (a journey's way by bike: its timeline says why). */
function fail(text: string) {
  if (dest?.trip) { noWay = [text]; options = []; setRouteLine(); return; }
  showToast(text);
  cands = []; // (not tried again at every fix after it)
  if (!layer?.isOpen()) hidePanel();
  else if (onTop()) layer.close();
  else { options = []; setRouteLine(); render('', false, text); } // (a screen opened over it meanwhile stays: the error waits on the card)
}
/** The route's layer is the top one (a late answer does not close or take the focus from a screen opened over it). */
const onTop = () => !!layer && LAYERS.top() === layer.kind;

async function plan(fit: boolean) {
  if (!dest) return;
  const req = ++planReq;
  fitPending ||= fit; // (a plan asked again meanwhile still fits the map)
  const named = areasFor(dest);
  const tapped = dest.area ? areas.find((a) => a.id === dest!.area) : undefined;
  await Promise.all(named.map((a) => loadArea(a.id)));
  // closed (Back), switched off or asked again meanwhile; a journey's way by bike whose journey closed meanwhile goes,
  // with its start (the next way by bike is not from its stop)
  if (tripGone() || req !== planReq || !dest || !layer) return;
  if (!named.length) return fail('That place is not in a bike area.');
  // where boxes overlap (a hut in two areas, the start at the valley station of only one of them): those loaded, the
  // copy tapped first, then the nearest (areasAt, all loaded now); pickArea takes the first with a way there
  const { near, lost } = loadedThere(named, (a) => loaded.has(a.id), areasAt(areas, loaded, dest.ll, MARGIN), tapped);
  const before = fitPending ? undefined : options[chosen]?.hardest; // (a new route, else a new speed: the same kind)
  const sp = speed(), to = dest.ll, down = dest.down;
  const p = pickArea(near, lost, start, userLngLat, MARGIN,
    (a, f) => mtbRouteOptions(loaded.get(a.id)!, f, to, sp.kmh, sp.climb, down));
  if (!p) return fail('The bike area could not be loaded. Check your connection.');
  ({ from, options } = p);
  cands = named; // (a first fix in one that failed to load plans again: fetched again there)
  noWay = options.length ? null : !from ? ['No start for it near the trails.'] : ['No trails lead there from ', from];
  // the same kind of route as before (a new speed), else the quickest (S0 is a kind too: not `!before`)
  chosen = Math.max(0, options.findIndex((r) => r.hardest === before));
  if (before === undefined || options[chosen]?.hardest !== before) chosen = Math.max(0, options.length - 1);
  setRouteLine();
  // (a journey's way by bike: in its timeline, the card when that is tapped)
  if (!dest.trip || panel?.classList.contains('open')) render(shortName(p.area.n), !!userLngLat);
  downInStep();
  if (fitPending && fitRoute()) fitPending = false; // (no route yet, the first fix's: it fits then)
}

/** A journey's way by bike whose journey is no longer the one planned goes (dropTrip()): whether it went. */
function tripGone() {
  if (!dest?.trip || dest.trip()) return false;
  dropTrip();
  return true;
}

/** A journey's way by bike goes: its card, its line, its part of the timeline, its start (the next way by bike is not
 *  from its stop). A trip that still has the end it took (the stop at the top, the valley stop) gets its own back:
 *  planned again to the place (Ride there), or from where you ride down from (Ride down), at your own time. */
function dropTrip() {
  const t = thereTrip, d = downTrip;
  thereTrip = downTrip = null; // (the way is no journey's now: closing its card does not keep it)
  // (closed from the top only: under another layer, e.g. Settings as the add-on is switched off, it alone goes)
  if (panel?.classList.contains('open') && onTop()) layer?.close(); else { hidePanel(); layer?.out(); }
  // (after what planned the trip again: this may be in the middle of its startJourney())
  queueMicrotask(() => {
    ownTrip = true; // (its journey.started is not another sheet: a bike route picked meanwhile, still loading, stays)
    try {
      // (with the via the stop took the place of, unless another was picked meanwhile)
      if (t && journey.dest?.lngLat === t.pos) { if (t.via && !journey.via) setVia(t.via, false, t.to); showDestinationJourney(t.to, true); }
      else if (d && journey.dest && journey.origin?.ll === d.valley.ll) { journey.origin = d.origin; startJourney(journey.dest, true); }
    } finally { ownTrip = false; }
  });
}
let ownTrip = false;

/** The map on the routes: below the search card (--top-ui, trip-ends.ts), left of the buttons, above the panel. */
function fitRoute(): boolean {
  if (!options.length) return false;
  const c = options.flatMap((r) => r.legs.flatMap((l) => l.c));
  const b: [number, number, number, number] = [Math.min(...c.map((x) => x[0])), Math.min(...c.map((x) => x[1])), Math.max(...c.map((x) => x[0])), Math.max(...c.map((x) => x[1]))];
  const top = (parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--top-ui')) || 70) + 16;
  // MapLibre adds the map's own padding, the place sheet's (easeTo in place-sheet.ts): that sheet waits under the panel
  padBefore ??= { ...map.getPadding() }; // (put back in hidePanel)
  map.setPadding({ top: 0, bottom: 0, left: 0, right: 0 });
  // below: the panel, the map's credit above it (mtb.css) and the end's label; at least 80 px of map are left between
  const bottom = (panel ? panel.offsetHeight + (parseFloat(getComputedStyle(panel).bottom) || 0) : 0) + 64; // (it may still be sliding in; the end's name under it)
  const k = Math.min(1, Math.max(0, innerHeight - 80) / (top + bottom));
  map.fitBounds(b, { padding: { top: top * k, left: 40, right: 72, bottom: bottom * k }, maxZoom: 16, duration: 700 });
  return true;
}

function choose(o: number) {
  const refocus = !!document.activeElement?.closest('.mtb-options'); // (the list is made again)
  chosen = o;
  setRouteLine();
  render('', false);
  downInStep();
  if (refocus) panelBody?.querySelector<HTMLElement>('.mtb-option[aria-checked="true"]')?.focus();
}

/** A radio group's arrow keys, and only its checked one in the tab order. */
function radioKeys(group: HTMLElement, pickAt: (i: number) => void) {
  group.addEventListener('keydown', (e) => {
    const step = ({ ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 } as Record<string, number>)[e.key];
    if (!step) return;
    e.preventDefault();
    const n = group.children.length;
    const i = [...group.children].findIndex((x) => x.getAttribute('aria-checked') === 'true');
    pickAt((i + step + n) % n);
  });
}

/** The panel: where to, the options (one picked), the one picked in numbers, the speed, and the steps folded away
 *  (mtb.css orders them). */
function render(areaName: string, located: boolean, note?: string) {
  if (!panel) {
    panel = mk('section', 'mtb-panel');
    panel.setAttribute('role', 'dialog');
    panel.setAttribute('aria-label', 'Bike route');
    panelBody = mk('div', 'mtb-body');
    panel.append(panelBody, speedRow());
    document.body.append(panel);
    // the map's credit (body > .map-foot) stands above the panel (mtb.css)
    const p = panel;
    (resizeObs = new ResizeObserver(() => document.body.style.setProperty('--mtb-panel-h', p.offsetHeight + 'px'))).observe(p);
  }
  syncSpeed();
  const body = panelBody!;
  const wasOpen = !!body.querySelector('details[open]');
  const hadFocus = body.contains(document.activeElement); // (made again below: the focus goes to its new Close)
  body.replaceChildren();
  const head = mk('div', 'mtb-head');
  const title = mk('div', 'mtb-title');
  const name = mk('h2', null, dest!.title);
  name.translate = false;
  title.append(name);
  // (names as written, out of the page's translation: the words around them translated on their own)
  if (from) title.append(h('small', null, 'from ', ...saidNodes(from)));
  const close = mk('button', 'mtb-close');
  close.type = 'button';
  close.innerHTML = CLOSE_ICON;
  close.setAttribute('aria-label', 'Close');
  close.addEventListener('click', () => layer?.close());
  head.append(title, close);
  body.append(head);

  if (note || !from || !options.length) {
    body.append(h('p', 'mtb-note', note ?? (!from
      ? (located ? ['You are not in ', nameSpan(areaName), '.', ' Tap a lift or a place there and choose Start, or hold a spot near its trails.'] : `Turn on your location, or tap a lift or a place and choose Start, or hold a spot near a trail.`)
      : ['No way there by bike from ', ...saidNodes(from), '.', from === start && ' Close this to ride from where you are.'])));
  } else {
    const list = mk('div', 'mtb-options');
    list.setAttribute('role', 'radiogroup');
    list.setAttribute('aria-label', 'Routes');
    options.forEach((r, o) => {
      const b = mk('button', 'mtb-option');
      b.type = 'button';
      b.setAttribute('role', 'radio');
      b.setAttribute('aria-checked', String(o === chosen));
      b.tabIndex = o === chosen ? 0 : -1;
      const lifts = r.legs.some((l) => l.kind === 'lift'), trails = r.legs.some((l) => l.kind === 'trail');
      b.append(mk('span', `mtb-dot ${trails ? `s${r.hardest}` : lifts ? 'lift' : 'walk'}`), mk('b', null, fmtMin(r.s)), mk('small', null, kindOf(r)));
      b.addEventListener('click', () => choose(o));
      list.append(b);
    });
    radioKeys(list, choose);
    body.append(list);

    // the one picked in numbers: how far, how much up and down, the hardest trail and the lifts
    const r = options[chosen];
    const lifts = r.legs.filter((l) => l.kind === 'lift').length;
    body.append(mk('p', 'mtb-sum', [fmtKm(r.m), `${Math.round(r.up)} m up`, `${Math.round(r.down)} m down`,
      ...(r.legs.some((l) => l.kind === 'trail') ? [`hardest S${r.hardest}`] : []),
      ...(lifts ? [`${lifts} lift${lifts > 1 ? 's' : ''}`] : [])].join(' · ')));

    // its steps, folded away: lifts and trails (short walks between them left out)
    const steps = mk('details', 'mtb-steps');
    steps.open = wasOpen;
    const ol = legList(r), n = ol.children.length;
    const summary = mk('summary', null, `${n} step${n === 1 ? '' : 's'}`);
    // the panel is taller or shorter once it has toggled (not 'toggle': setting `open` again below fires that too)
    summary.addEventListener('click', () => requestAnimationFrame(() => fitRoute()));
    steps.append(summary, ol);
    body.append(steps);
  }
  const opening = !panel.classList.contains('open');
  panel.classList.add('open');
  gone = false;
  hideToast(startToast);
  layer?.open();
  if ((opening && onTop()) || (hadFocus && !body.contains(document.activeElement))) close.focus({ preventScroll: true });
}

/** What a route takes: its hardest trails, and its lifts ("Up to S2 · 2 lifts"). */
function kindOf(r: Route) {
  const lifts = r.legs.filter((l) => l.kind === 'lift').length, trails = r.legs.some((l) => l.kind === 'trail');
  return `${trails ? `Up to S${r.hardest}` : lifts ? 'By lift' : 'On foot'}${lifts && trails ? ` · ${lifts} lift${lifts > 1 ? 's' : ''}` : ''}`;
}

/** A route's lifts and trails, a row each (short walks between them left out): its card's steps, and the journey's. */
function legList(r: Route) {
  const ol = mk('ol', 'mtb-legs');
  for (const l of r.legs.filter((l) => l.kind !== 'walk' || l.m >= 100)) {
    const li = mk('li');
    const d = gradeOf(l);
    const what = l.kind === 'lift' ? LIFT_NAMES[l.what || ''] || 'Lift' : l.kind === 'walk' ? 'On foot' : d !== null ? `S${d} trail` : 'Trail';
    const label = mk('span', 'mtb-step', l.name || what);
    label.translate = !l.name;
    li.append(mk('span', `mtb-dot ${l.kind === 'trail' ? (d !== null ? `s${d}` : 'unknown') : l.kind}`), label,
      mk('small', null, l.kind === 'trail' && l.up >= 10 ? `↑${Math.round(l.up)} m · ${fmtMin(l.s)}` : fmtMin(l.s)));
    li.title = what;
    ol.append(li);
  }
  return ol;
}

/** The rider's speed, kept for next time (made once: changing it keeps its focus), and "Mine" once enough of their
 *  riding is measured. */
function speedRow() {
  const row = mk('div', 't-seg mtb-speed'); // the app's segmented control (index.html)
  row.setAttribute('role', 'radiogroup');
  row.setAttribute('aria-label', 'Your speed');
  for (const p of [...PRESETS, null]) {
    const b = mk('button', null, p ? p.name : 'Mine');
    b.type = 'button';
    b.dataset.v = p ? String(p.kmh) : 'mine';
    b.setAttribute('role', 'radio');
    if (p) b.setAttribute('aria-label', b.title = `${p.name}, ${p.kmh} km/h on the flat, ${p.climb} m an hour up`);
    b.addEventListener('click', () => {
      const v = { kmh: p ? String(p.kmh) : 'mine', climb: p ? String(p.climb) : '' };
      const kept = ctxStorage?.set('kmh', v.kmh) && (p ? ctxStorage.set('climb', v.climb) : (ctxStorage.remove('climb'), true));
      pick = kept ? null : v;
      syncSpeed();
      plan(false);
    });
    row.append(b);
    if (!p) mineBtn = b;
  }
  radioKeys(row, (i) => { const b = row.children[i] as HTMLElement; b.click(); b.focus(); });
  return row;
}

/** The speed row as saved: "Mine" in it only while there is a measured speed (out of the row, not hidden, so the
 *  arrow keys skip it), and the one picked. */
function syncSpeed() {
  const row = mineBtn?.parentElement || panel?.querySelector('.mtb-speed');
  if (!row || !mineBtn) return;
  const m = mine();
  if (!m) mineBtn.remove();
  else {
    mineBtn.textContent = 'Mine'; // (the numbers would not fit at 320 px)
    mineBtn.setAttribute('aria-label', mineBtn.title = `Mine, ${m.kmh} km/h on the flat, ${m.climb} m an hour up, measured`);
    if (mineBtn.parentElement !== row) row.append(mineBtn); // (moving it again would take its focus)
  }
  const now = speed().kmh;
  const picked = saved().kmh === 'mine' && m ? 'mine'
    : String(PRESETS.reduce((a, b) => (Math.abs(b.kmh - now) < Math.abs(a.kmh - now) ? b : a)).kmh);
  for (const x of row.children as HTMLCollectionOf<HTMLElement>) {
    x.setAttribute('aria-checked', String(x.dataset.v === picked));
    x.classList.toggle('active', x.dataset.v === picked); // (.t-seg's look)
    x.tabIndex = x.dataset.v === picked ? 0 : -1;
  }
}

// ---- Ride down: on a mountain, the journeys to a place outside its bike areas begin with the lifts down; a row above
//      them offers riding down to where they leave the lifts, and the journeys on from there ('journey.optionRows') ----

/** The bike loaded at the stop (Ride down), or off the lift and on the trail (Ride there), s. */
const BUFFER_S = 2 * 60;
/** For a list of journeys: the valley stop, the time by bike to it (`s`: buffer and whole minutes in; `ride`: as the
 *  bike panel says it), and the journeys on from it once planned (undefined while on their way; null: none). null: no
 *  Ride down for that list. */
type Down = { valley: End; s: number; ride: number; on?: JourneyOptions | null };
let downs = new WeakMap<JourneyOptions, Down | null>();
/** The lists whose Ride down row is drawn (a trip has one row: Ride there gives way to it). */
let downShown = new WeakSet<JourneyOptions>();
/** The plan a new way down started from its card (journey.req), until it is shown: the map then goes back to the way by bike. */
let rideReq = 0;
/** The trip Ride down set: planned from the valley stop, leaving `s` after `from` (ms: when riding starts); `origin`,
 *  where you ride down from (the trip's own start, which stays yours), and the trip's own time (`query`, JSON: planned
 *  again for another time, or to another place `to`, it is another trip). */
let downTrip: { valley: End; from: number; s: number; origin: JourneyOrigin; to: JourneyDest; query: string; on: JourneyVia | null } | null = null;
/** No other via than the trip's then (`was`): its stay may change, or it may go (passed, or taken away), but a via
 *  picked elsewhere is another trip (planned again from its own ends, where it may be on the way down: viaOnLifts()). */
const viaKept = (was: JourneyVia | null) => !journey.via || journey.via === was || sameEnds(journey.via, was);
/** The time by bike, with the buffer, to the whole minute. */
const rideS = (s: number) => Math.ceil((s + BUFFER_S) / 60) * 60;
/** The trip Ride down set is still the one planned (from the valley stop, at the trip's own time). */
const downOn = () => !!downTrip && journey.dest === downTrip.to && journey.origin?.ll === downTrip.valley.ll && JSON.stringify(journey.query) === downTrip.query
  && viaKept(downTrip.on);
/** The trip's journeys from the valley stop, leaving at `t` (ms): the start in the search and the time chip stay
 *  yours (you, or the place picked; your time); only the plan is from the stop, at its time. `own`: where you ride
 *  down from (what the trip's history entry keeps). */
const fromValley = (t: number, valley: End, own: JourneyOrigin) => showDestinationJourney(journey.dest!, true, undefined,
  { query: journey.query, origin: { ll: valley.ll, label: valley.title, query: { mode: 'dep', date: swissDate(t), time: swissHm(t) }, own } });
/** The way down picked, or its time, changed (another speed, another trail): the trip from the valley leaves when you
 *  are down by it, planned again. */
function downInStep() {
  const r = options[chosen];
  if (!r || !downTrip || dest !== downTrip.valley || !downOn() || rideS(r.s) === downTrip.s) return;
  downTrip.s = rideS(r.s);
  // from where you are: the time left from now (or from the later time asked); from a start picked: from when riding started
  const t = from && from === start ? upMin(downTrip.from + downTrip.s * 1000) : downAt(journey.query, nowMs(), downTrip.s);
  if (fromValley(t, downTrip.valley, downTrip.origin)) rideReq = journey.req;
}

/** A row above the journeys (the list's "Already on board?" card's look, mtb.css): the bike, what it offers, how. */
function bikeRow(cls: string, title: string, run: () => void, ...how: (string | Node)[]) {
  const name = h('b', null, title);
  name.translate = false;
  const ic = h('span', 'ob-ic');
  ic.innerHTML = BIKE;
  return h('div', `obcard ${cls}`, kBtn('ob-ask', null, run, ic, h('span', 'ob-text', name, h('small', null, ...how)), kIcon('right', 16, 'ob-go')));
}
/** A row's word on a journey with a ride that takes bikes only with a reservation. */
const reserve = (c: Journey) => (bikeReservation(c) ? ' · bike reservation needed' : '');

/** The way down and the journeys on from the valley, worked out once a list (the row asks again at every drawing). */
function planDown({ origin, dest, query, options: o }: JourneyTrip) {
  // from a bike area (boxes overlap: any there, nearest first) to a place outside them
  const c = areasAt(areas, loaded, origin.ll, MARGIN), stop = valleyStop(o);
  // (nor when the trip's via is on the lifts down: riding down passes it by)
  if (!c.length || c.some((a) => inBox(dest.lngLat, a.b, MARGIN)) || viaOnLifts(o, journey.via)) { downs.set(o, null); return; }
  // (none starts with a lift yet: Earlier and Later add journeys to the same list, asked again at the next drawing)
  const pos = stop?.quay ? ll(stop.quay.pos) : null;
  if (!stop || !pos) return;
  // (worked out at a drawing once they are there, the clock's every few seconds; failed: not asked again for this list,
  // in this switching on's lists: one switched off meanwhile answers null)
  const missing = c.filter((a) => !loaded.has(a.id)), m = downs;
  if (missing.length) { Promise.all(missing.map((a) => loadArea(a.id))).then((got) => { if (got.includes(null)) m.set(o, null); }); return; }
  // down: the way there ends on a trail (one that ends riding a lift up goes over a pass, not down to the valley)
  const sp = speed();
  let r: Route | undefined, id = '';
  for (const a of c) {
    const x = mtbRouteOptions(loaded.get(a.id)!, origin.ll, pos, sp.kmh, sp.climb, true).at(-1);
    if (x && x.legs.filter((l) => l.kind !== 'walk').at(-1)?.kind === 'trail') { r = x; id = a.id; break; }
  }
  if (!r || sameEnds({ title: '', lngLat: pos, kanteId: stop.quay!.stationId }, dest)) { downs.set(o, null); return; }
  const d: Down = { valley: { title: stopName(stop), ll: pos, area: id, down: true, trip: () => downOn() }, s: rideS(r.s), ride: r.s };
  downs.set(o, d);
  const t = downAt(query, nowMs(), d.s);
  // (through the trip's via station, as the journey from the valley a tap plans goes)
  KanteJourney.plans(pos, dest, { mode: 'dep', date: swissDate(t), time: swissHm(t) }, undefined, journey.via).catch(() => null).then((on) => {
    d.on = on;
    if (layer && journey.options === o) refreshList(); // (switched off, or another trip meanwhile: nothing to draw)
  });
}

/** With the ski add-on on too, no bike row in ski season (the journey's Swiss date: the ski rows' then). */
const offSeason = (q: JourneyTrip['query']) => !!ctxIsOn?.('ski') && skiSeason(askedAt(q, nowMs()));

/** The row: down to the valley by bike, then the journey from there that arrives first of those you are down for. */
function downRow(trip: JourneyTrip): HTMLElement | null {
  const { origin, query, options: o } = trip;
  if (offSeason(query)) return null;
  // shortcut: not for "Arrive by" (that would plan back from the valley's arrival), until it is asked for
  if (query.mode === 'arr') return null;
  if (!downs.has(o)) planDown(trip);
  const d = downs.get(o);
  if (!d?.on) return null;
  // shortcut: once the last of them has left, no row until the trip is planned again; planned again here if that bites
  const first = firstIn(d.on, downAt(query, nowMs(), d.s), bikesOk);
  if (!first) { downShown.delete(o); return null; }
  downShown.add(o);
  return bikeRow('mtb-down', `Ride down to ${d.valley.title}`, () => rideDown(o, origin, d),
    `About ${fmtMin(d.ride)} by bike, then `, ...badges(first.c), ` · arrive ${fmtTime(upMin(first.arr))}`, reserve(first.c));
}

/** Ride down tapped: the trip's journeys from the valley stop when you are down there, the way down at the start of
 *  the journey's timeline and on the map. */
function rideDown(o: JourneyOptions, origin: JourneyTrip['origin'], d: Down) {
  if (!layer || journey.options !== o || !journey.dest) return;
  const picked = searchState.tripStart, t = downAt(journey.query, nowMs(), d.s);
  if (!fromValley(t, d.valley, origin)) return;
  downTrip = { valley: d.valley, from: t - d.s * 1000, s: d.s, origin, to: journey.dest, query: JSON.stringify(journey.query), on: journey.via };
  // the way down from where the trip started: the start picked, else you (where you are now), else where it was planned
  start = picked ? { title: picked.title, ll: picked.lngLat } : userLngLat ? null : { title: origin.label, ll: origin.ll };
  onJourney(d.valley);
}

/** A journey's way by bike planned (its card stays shut: the journey is on show), the last one's gone first (not the
 *  same kind of route as that, nor fitted to). */
function onJourney(end: End) {
  options = [];
  noWay = null;
  fitPending = false;
  dest = end;
  plan(false);
}

/** When the trip really starts (Ride down: leaving where you ride down from, the journey's departure `t` less the time
 *  by bike and its buffer, to the minute before) or ends (Ride there: at the place, its arrival `t` plus those, to the
 *  next minute, as the row counts it), ms, with the way by bike picked. */
const bikeStart = (t: number, r: Route) => Math.floor((t - rideS(r.s) * 1000) / 60_000) * 60_000;
const bikeEnd = (t: number, r: Route) => upMin(t + ((thereTrip?.via?.stayS || 0) + rideS(r.s)) * 1000);
/** A journey of the trip with its way by bike: when it really starts or ends (journey.span), for the sheet's and the
 *  list's times and "Leave in" to say what the timeline does. */
function bikeSpan(c: Journey) {
  const r = options[chosen];
  if (!r || !dest?.trip?.()) return null;
  return dest.down ? { start: bikeStart(connStart(c), r) } : { end: bikeEnd(connEnd(c), r) };
}

/** The way by bike of the journey on show, in its timeline (journey.ends): before it, from where you leave (Ride
 *  down), or after it, to the place (Ride there), at the times bikeStart() and bikeEnd() say; tapped, its card. None
 *  found: why, in its place. */
function bikeEnds({ conn, at, time }: JourneyEnd): HTMLElement[] | null {
  if (!dest?.trip?.() || at !== (dest.down ? 'start' : 'end')) return null;
  const r = options[chosen];
  if (!r) return noWay ? [tlBike('', h('strong', null, 'No way by bike right now'), h('span', 'walk-meta', noWay[0], !!noWay[1] && [...saidNodes(noWay[1]), '.']), ...viaNote())] : null;
  const title = `${dest.down ? 'Ride down' : 'Ride'} to ${dest.title}`, kind = kindOf(r), name = h('strong', null, title);
  name.translate = false;
  const notes = bikeNotes(conn).join(' · ');
  // (the name in no aria-label, which goes to the page's translation: the rest said in words the eye does not see)
  const meta = h('span', 'walk-meta', kind);
  meta.setAttribute('aria-hidden', 'true');
  const block = tlBike(fmtMin(r.s), kBtn('walk-sum', null, openCard, name, kSaid(`, ${fmtMin(r.s)}, ${kind}. Show the way by bike`), meta),
    ...viaNote(), ...(notes ? [h('span', 'walk-meta', notes)] : []), legList(r));
  return dest.down ? [placeRow(bikeStart(time, r), downTrip!.origin.label, 'from'), block]
    : [block, placeRow(bikeEnd(time, r), dest.title, 'to')];
}
/** The journey's rides the timetable marks as taking bikes only with a reservation, or none (each trip as a whole;
 *  most say nothing, and nothing is said of those). */
const bikeNotes = (c: Journey) => [...new Set(c.parts.flatMap((p) => (p.type !== 'ride' ? [] : p.legs.flatMap((l) => {
  // each leg under its own line: a ride you stay seated on can go on as another line, which may take bikes otherwise
  const line = lineLabel(lineOf(l.line, l.headsign));
  return l.bikes === Bikes.NONE ? [`${line}: takes no bikes`] : l.bikes === Bikes.RESERVATION ? [`${line}: bike reservation needed`] : [];
}))))];
/** A row of the journey's timeline by bike: the time it takes, the bike on its rail (mtb.css), what it says. */
function tlBike(t: string, ...main: Node[]) {
  const ic = h('span', 'mtb-ic');
  ic.innerHTML = BIKE;
  return h('li', 'tl-row tl-mtb', h('span', 'tl-time', h('small', null, t)), h('span', 'tl-rail mtb', ic), h('div', 'tl-main', ...main));
}

/** The card of the journey's way by bike, over the journey sheet (mtb.css): another trail or speed picked there, the
 *  journey's timeline follows (and Ride down's journeys are planned again); Back closes it, the way stays. */
function openCard() {
  if (!layer || !dest?.trip?.() || !options.length) return;
  if (!panel?.classList.contains('open')) trigger = document.activeElement;
  document.body.classList.add('mtb-over-sheet');
  render('', !!userLngLat);
  fitRoute();
}

// ---- Ride there: to a place near a bike area's trails from outside its areas, the journeys may end with a long walk
//      from the lift nearest; a row above them offers the journeys to the top of a lift and riding on from there, when
//      that arrives first ('journey.optionRows') ----

/** A walk at the end of the journeys there this short: they get there already (no Ride there worked out), s. */
const THERE_WALK_S = 5 * 60;
/** For a list of journeys: the top stations to leave the journeys at (bikeStations()), each with its area, the
 *  journeys to it (null: none) and the time by bike from each stop they get off at (keyed by its position; `s`: buffer
 *  and whole minutes in; `ride`: as the bike panel says it), once all of them are planned (`done`). null: no Ride there
 *  for that list. */
type There = { tops: { ll: LL; area: string; on?: JourneyOptions | null; from?: Map<string, { s: number; ride: number; stop: StopCall; on?: JourneyOptions }>; stayS?: number; dropped?: boolean }[]; done?: boolean };
let theres = new WeakMap<JourneyOptions, There | null>();
/** The trip Ride there set: to the stop at `pos` in place of the place `to`, from `origin` at the trip's time (`query`,
 *  JSON), as then. Planned again from elsewhere (from you again: wherever you are now) or for another time, it is
 *  another trip. */
let thereTrip: { pos: LL; to: JourneyDest; origin: JourneyOrigin | null; query: string; via: JourneyVia | null; on: JourneyVia | null } | null = null;
/** The trip's via at the stop Ride there goes to, which the stop took the place of (trip-ends.ts): said in the way by
 *  bike, with the least stay there before it (bikeEnd()), the stop's row above being the via's. */
const viaNote = () => { const v = thereTrip?.via; return v ? [h('span', 'walk-meta', v.stayS ? `Via · stay at least ${kDur(v.stayS)}` : 'Via')] : []; };
const thereOn = () => !!thereTrip && journey.dest?.lngLat === thereTrip.pos && JSON.stringify(journey.query) === thereTrip.query
  && sameOrigin(journey.origin, thereTrip.origin) && viaKept(thereTrip.on);

/** The time by bike the bike card offers from `from` (mtbRouteOptions(): the quickest), with a trail in it, s; null: none. */
function rideFrom(area: MtbArea, from: LL, to: LL, sp: Speed) {
  const r = mtbRouteOptions(area, from, to, sp.kmh, sp.climb).at(-1);
  return r && r.legs.some((l) => l.kind === 'trail') ? r.s : null;
}
/** The top stations and the journeys to them, worked out once a list (the row asks again at every drawing): off the
 *  drawing, a station at a time (a route in a large area takes tens of ms; the row answers null till done). */
function planThere({ origin, dest, query, options: o }: JourneyTrip, at: number) {
  // where boxes overlap, each area there (nearest first): each loaded first (failed: not asked again for this list, as
  // Ride down's)
  const c = areasAt(areas, loaded, dest.lngLat, MARGIN), missing = c.filter((a) => !loaded.has(a.id)), m = theres;
  if (missing.length) { Promise.all(missing.map((a) => loadArea(a.id))).then((got) => { if (got.includes(null)) m.set(o, null); }); return; }
  // from in an area there: the bike router's; to a stop (or a lift's top in place of a place: the trip Ride there set),
  // the journeys go there
  if (!c.length || c.some((a) => inBox(origin.ll, a.b, MARGIN)) || dest.kanteId?.startsWith('st:') || dest.own) { theres.set(o, null); return; }
  // the journeys there end at most a short walk away (a village by the lifts, a top station's restaurant): there already
  const direct = firstIn(o, at, bikesOk), last = direct?.c.parts.at(-1);
  if (direct && (last?.type === 'walk' ? last.durationS : 0) <= THERE_WALK_S) { theres.set(o, null); return; }
  const sp = speed();
  const t: There = { tops: [] };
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
    // each area's stations routed in turn (an area has a few), the 3 quickest with a trail in the way kept
    const tops: { ll: LL; area: string; s: number }[] = [];
    for (const a of c) {
      const area = loaded.get(a.id)!;
      if (!nearTrails(area, dest.lngLat)) continue;
      for (const x of bikeStations(area)) {
        if (gone()) return;
        const s = rideFrom(area, x, dest.lngLat, sp);
        if (s != null) tops.push({ ll: x, area: a.id, s });
        await pause();
      }
    }
    if (gone()) return;
    if (!tops.length) { m.set(o, null); return; }
    t.tops = tops.sort((a, b) => a.s - b.s).slice(0, 3).map((x) => ({ ll: x.ll, area: x.area }));
    // the way by bike timed again from each stop the journeys get off at, where the bike card starts it (a platform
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
        const s = rideFrom(loaded.get(x.area)!, pos, dest.lngLat, sp);
        if (s != null) x.from.set(k, { s: rideS(s), ride: s, stop, ...(thru ? { on: thru } : {}) });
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

/** The row: to a lift's top station, then by bike, when that arrives a minute or more before the journeys there do
 *  (a lift that goes there already wins). */
function thereRow(trip: JourneyTrip): HTMLElement | null {
  const { dest, query, options: o } = trip;
  if (offSeason(query)) return null;
  // one row a trip: from a mountain to another area's trails, starting with the lifts down, it is Ride down's (asked
  // first) while it is worked out or drawn. Shortcut: not for "Arrive by", as Ride down
  const d = downs.get(o);
  if (query.mode === 'arr' || (d && (d.on === undefined || downShown.has(o)))) return null;
  // from the start of the minute asked (a journey leaving in this minute is one to compare with)
  const at = downAt(query, nowMs() - 59_999, 0);
  if (!theres.has(o)) planThere(trip, at);
  const t = theres.get(o);
  if (!t?.done) return null;
  let best: { c: Journey; area: string; ride: number; arr: number; stop: StopCall } | null = null;
  for (const x of t.tops) {
    // a journey that rides to the station: its last ride gets off at a stop timed from (within REACH_M of it),
    // the first there by each stop, with the time by bike from that stop
    for (const [k, f] of x.on && x.from ? x.from : []) {
      const got = f.on ? firstIn(f.on, at, bikesOk) : firstIn(x.on!, at, (c) => { const q = lastStop(c)?.quay; return !!q && quayKey(q) === k && bikesOk(c); });
      // (through the via to the platform: the journey's own arrival there, its walks after the ride in; the engine
      // may have no walk to the via when the ride gets there already)
      const arr = got && (f.on ? got.arr : rideEnd(got.c) + (x.stayS || 0) * 1000) + f.s * 1000;
      if (got && arr && (!best || arr < best.arr)) best = { c: got.c, area: x.area, ride: f.ride, arr, stop: f.stop };
    }
  }
  const direct = firstIn(o, at, bikesOk);
  if (!best || (direct && direct.arr - best.arr < 60_000)) return null;
  // (the platform the way by bike starts from: a journey through the via may get off elsewhere and walk to it)
  const stop = best.stop, area = best.area;
  return bikeRow('mtb-there', `Ride there from ${stopName(stop)}`, () => rideThere(o, area, dest, stop),
    ...badges(best.c), `, then about ${fmtMin(best.ride)} by bike · arrive ${fmtTime(upMin(best.arr))}`, reserve(best.c));
}

/** Ride there tapped: the trip to the stop's platform instead (not to its station: a journey to another platform walks
 *  to this one, where the way by bike starts), at the time asked, and the way by bike from there at the end of the
 *  journey's timeline and on the map. */
function rideThere(o: JourneyOptions, area: string, to: JourneyDest, stop: StopCall) {
  if (!layer || journey.options !== o) return;
  const pos = ll(stop.quay!.pos), was = journey.via;
  // a via at the stop goes, as the destination's does (trip-ends.ts, the same test): set aside, its stay spent before
  // riding on, given back with the place (dropTrip(), and a reload's or Back's plan: ownVia). Its station farther from
  // the platform stays a via: the journeys stop there for the stay, then walk to the platform (kept by a bookmark or link)
  const via = was && sameEnds(was, { title: '', lngLat: pos }) ? was : null;
  if (via) setVia(null, false);
  if (!showDestinationJourney({ title: stopName(stop), lngLat: pos, own: to, ownVia: via ?? undefined })) { if (via) setVia(via, false); return; }
  thereTrip = { pos, to, origin: journey.origin, query: JSON.stringify(journey.query), via, on: journey.via };
  start = { title: stopName(stop), ll: pos, area };
  onJourney({ title: to.title, ll: to.lngLat, area, trip: thereOn });
}

// ---- measuring the rider's speed (track.ts): only while switched on, kept on the device ----

const tracking = () => ctxStorage?.get('track') === '1';

/** This tab's side of the history (track.ts): also written as the page goes or the add-on is switched off. */
const kept: Kept = { seen2: null, unsaved: [] };
let saveTimer = 0;
function saveHistory() {
  clearTimeout(saveTimer);
  saveTimer = 0;
  if (ctxStorage) history = writeHistory(ctxStorage, kept);
}

/** Forgets the history in this tab, what it has not written yet, and "Mine" picked when storage would not keep it. */
function dropHistory() {
  history = {};
  kept.unsaved = [];
  if (pick?.kmh === 'mine') pick = null;
  tracker.last = null;
}

function record(fix: Fix) {
  if (!tracking()) return;
  // (an area's box is its lines' extent: a rider at the edge of a trail is up to SNAP_M outside it)
  // (while one of the areas there is still loading, the nearest is not known yet)
  const c = areasAt(areas, loaded, fix.ll, SNAP_M / 111_195), area = ask(c) && c[0] && loaded.get(c[0].id);
  if (!area) { tracker.last = null; return; }
  const x = trackFix(tracker, area, fix);
  if (!x) return;
  const day = swissDate(fix.t);
  addStretch(history, day, x); // (at once here, for Mine)
  if (ctxStorage) hold(ctxStorage, kept, day, x);
  saveTimer ||= window.setTimeout(saveHistory, 30_000);
  if (deletedNote) deletedNote.hidden = true;
  if (panel?.classList.contains('open')) syncSpeed(); // ("Mine" comes once there is enough)
}

/** The climbing tallies (`up0`…`up3`) as one. */
function climbing(t: Record<string, Tally>): Tally | undefined {
  const up = Object.entries(t).filter(([k]) => k.startsWith('up')).map(([, x]) => x);
  return up.length ? up.reduce((a, x) => ({ s: a.s + x.s, m: a.m + x.m, dz: a.dz + x.dz, top: Math.max(a.top, x.top) })) : undefined;
}

/** What was measured: descending average and top speed by S-grade, and the climbing rate, on the last day ridden and
 *  on all. */
function statsTable(): HTMLElement | null {
  const days = Object.keys(history).sort();
  if (!days.length) return null;
  const last = days[days.length - 1];
  const all = tally(history), day = tally(history, [last]);
  const table = mk('table', 'mtb-stats');
  table.append(mk('caption', null, 'Average and top speed downhill, and climbing'));
  const head = mk('tr');
  head.append(mk('td'), mk('th', null, swissDayLabel(fromSwiss(last, '12:00'), Date.now())), mk('th', null, 'All days'));
  for (const th of head.querySelectorAll('th')) th.scope = 'col';
  table.append(head);
  const row = (dot: string, name: string, cell: (t?: Tally) => HTMLElement, a: Tally | undefined, b: Tally | undefined) => {
    const tr = mk('tr');
    const th = mk('th');
    th.scope = 'row';
    th.append(mk('span', `mtb-dot ${dot}`), name);
    tr.append(th, cell(b), cell(a));
    table.append(tr);
  };
  const down = (t?: Tally) => {
    const td = mk('td', null, t ? `${Math.round(t.m / t.s * 3.6)} km/h` : '–');
    if (t) td.append(mk('small', null, `top ${Math.round(t.top)}`));
    return td;
  };
  const up = (t?: Tally) => {
    const td = mk('td', null, t ? `${Math.round(t.dz / t.s * 3600)} m/h` : '–');
    if (t) td.append(mk('small', null, `${Math.round(t.dz)} m up`));
    return td;
  };
  for (const d of DIFFICULTIES) if (all[`down${d}`]) row(`s${d}`, `S${d}`, down, all[`down${d}`], day[`down${d}`]);
  const c = climbing(all);
  if (c) row('climb', 'Climbing', up, c, climbing(day));
  return table;
}

/** Another sheet has taken over (a journey, the hikes, the places, a ski route): the bike route goes, and its requests
 *  with it (still loading too: its layer is open from routeTo()). `now`: its layer closes at once (those above it go:
 *  the search the journey replaces); else it is under the new sheet, and its entry goes once it is on top again
 *  (layers.ts popupLayer). */
let gone = false;
function giveWay(now: boolean) {
  if (gone || ownTrip || !layer?.isOpen() || dest?.trip) return;
  hidePanel();
  if (now) layer.closed(); else gone = true;
}

function hidePanel() {
  const was = !!panel?.classList.contains('open'), focus = document.activeElement;
  panel?.classList.remove('open');
  // (focus taken elsewhere meanwhile, the search: left there)
  if (was && (!focus || focus === document.body || panel!.contains(focus))) (trigger instanceof HTMLElement && trigger.isConnected ? trigger : map.getCanvas()).focus({ preventScroll: true });
  trigger = null;
  if (padBefore) map.easeTo({ padding: padBefore, duration: 300 });
  padBefore = null;
  document.body.classList.remove('mtb-over-sheet');
  if (dest?.trip?.()) return; // (a journey's way by bike stays: a part of the journey)
  cands = [];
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
    const sig = signal;
    loadArea(a.id).then(() => { if (sig?.aborted) return; tried.add(a.id); if (here) welcome(here); });
  }
  return list.every((a) => loaded.has(a.id) || tried.has(a.id));
}

// ---- entering a bike area ----

function welcome(ll: LL) {
  const c = areasAt(areas, loaded, ll), a = c[0];
  if (!a || !ask(c) || welcomed.has(a.id)) return; // (once the areas there are loaded: the nearest one)
  welcomed.add(a.id);
  showToast([{ asIs: `${shortName(a.n)}:` }, 'bike trails and lifts are on the map.'], 5000); // (the name as written)
}

export async function activate(ctx: ExtensionContext): Promise<void> {
  ctxStorage = ctx.storage;
  ctxIsOn = ctx.isOn;
  signal = ctx.signal;
  history = readHistory(ctx.storage, kept);
  layer = ctx.layer('mtb', { close: hidePanel });
  const onStyle = () => ensure();
  const onMove = () => { showAreasInView(); };
  map.on('styledata', onStyle);
  map.on('moveend', onMove);
  const removeTap = addMapTap(tap);
  // a new search shows its sheet again, over the one the route came from
  const onFocus = (e: FocusEvent) => { if (e.target instanceof HTMLInputElement && !panel?.contains(e.target)) document.body.classList.remove('mtb-over-sheet'); };
  document.addEventListener('focusin', onFocus);
  addEventListener('pagehide', saveHistory);
  // deleted in another tab: what this one has not written yet goes too (else written back at its next save)
  ctx.listen(window, 'storage', (e) => {
    const { key, newValue } = e as StorageEvent;
    // (the first version's key alone, or all storage cleared: key null)
    if (newValue !== null || (key !== null && !key.startsWith('ext:mtb:history'))) return;
    // deleted by a tab on the first version: its copy here too, unless written since (a late event: a newer ride)
    if (key === 'ext:mtb:history' && ctxStorage?.get('history2') === kept.seen2) ctxStorage?.remove('history2');
    dropHistory();
    if (panel?.classList.contains('open')) { syncSpeed(); plan(false); } // ("Mine" goes, and a route at its speed)
  });
  ctx.onDispose(() => {
    if (dest?.trip) dropTrip(); // (the trip gets its own ends back)
    document.removeEventListener('focusin', onFocus);
    removeEventListener('pagehide', saveHistory);
    saveHistory();
    kept.unsaved = []; // not written (storage full): not kept while switched off, where a deletion elsewhere goes unseen
    document.body.classList.remove('mtb-over-sheet');
    resizeObs?.disconnect();
    document.body.style.removeProperty('--mtb-panel-h');
    viewReq++;
    planReq++;
    map.off('styledata', onStyle);
    map.off('moveend', onMove);
    removeTap();
    hideToast(startToast);
    loaded.clear(); // (and loads still on their way are dropped: loadArea)
    loading.clear();
    askedAreas.clear();
    tried.clear();
    signal = null;
    if (padBefore) map.setPadding(padBefore);
    trigger = padBefore = null;
    cands = [];
    gone = false;
    closeCard();
    panel?.remove();
    panel = panelBody = mineBtn = null;
    tracker.last = null;
    layer = null;
    dest = start = from = null;
    options = [];
    noWay = null;
    fitPending = false;
    here = null;
    removeFromMap();
    routeFC = mtbFC = { type: 'FeatureCollection', features: [] };
    shownIds = '';
    downs = new WeakMap(); // (journeys on their way when switched off: worked out again when switched on)
    downShown = new WeakSet();
    downTrip = thereTrip = null;
    theres = new WeakMap();
    rideReq = 0;
  });
  ensure();

  const res = await fetch(at('mtb/areas.json'), { cache: 'no-cache', signal: ctx.signal });
  if (!res.ok) throw new Error(`mtb/areas.json: HTTP ${res.status}`);
  areas = await res.json();
  if (ctx.signal.aborted) return;
  showAreasInView();

  // a place's card in a bike area: the way there by bike
  ctx.contribute('place.actions', ({ title, lngLat, where }) => {
    if (!areaAt(lngLat, MARGIN)) return null;
    const b = mk('button', where === 'popup' ? 'pl-go mtb-alt' : 'ps-action');
    b.type = 'button';
    if (where === 'card') { b.innerHTML = BIKE; b.append(mk('span', null, 'Bike route')); } else b.textContent = 'Bike route';
    b.addEventListener('click', () => {
      if (where === 'popup') { popup.place = null; platformPopup.remove(); }
      routeTo({ title, ll: lngLat }); // (first: a journey's way by bike it replaces takes its card's look with it)
      document.body.classList.toggle('mtb-over-sheet', where === 'card' && !!layer); // (mtb.css; switched off: no route)
    });
    return b;
  });
  // a long press near trails or lifts: the way there by bike, in place of the trip's From here / To here (one menu,
  // not two). Near: a point the route walks to within REACH_M (a trail's, a lift's end); farther (a town), core's.
  ctx.contribute('map.press', (ll) => {
    // along a graded or signposted trail (not only at its vertices), or a lift's end, in any area there (boxes
    // overlap: the nearest such); near roads alone (a town's station) none
    let best: { id: string; m: number } | null = null;
    const list = areasAt(areas, loaded, ll, MARGIN);
    for (const a of list) {
      const d = loaded.get(a.id), n = d && nearTrails(d, ll);
      if (n && (!best || n.m < best.m)) best = { id: a.id, m: n.m };
    }
    if (!best) return null;
    if (fromOutside(list)) return []; // (from outside: core's buttons, its To here plans the journey there)
    const end: End = { title: 'Dropped pin', ll, area: best.id, said: ['Dropped pin'] };
    return [{ label: 'Ride from here', pin: 'from', run: () => startAt(end) }, { label: 'Ride here', pin: 'to', run: () => routeTo(end) }];
  });
  ctx.contribute('journey.optionRows', downRow);
  ctx.contribute('journey.optionRows', thereRow); // (after Ride down's: it asks whether the trip is that one's)
  ctx.contribute('journey.ends', bikeEnds);
  ctx.contribute('journey.span', bikeSpan);
  // another trip, or none: a journey's way by bike goes (there may be no journey again to say it: endJourney)
  ctx.contribute('journey.changed', () => { tripGone(); });
  // the journey from the valley planned again from the way down's card, once there, has moved the map onto it
  // (fitJourney, a frame later): back to the way down
  ctx.contribute('journey.planned', ({ req }) => {
    if (req !== rideReq) return;
    rideReq = 0;
    requestAnimationFrame(() => { if (panel?.classList.contains('open')) fitRoute(); });
  });
  // a journey started (a place searched for): the bike route goes, as the hikes' sheet does (not from under a journey
  // already on the stack: closing it would close that one above it)
  ctx.contribute('journey.started', () => giveWay(!planLayer.isOpen()));
  ctx.onDispose(LAYERS.onChange(() => {
    const top = LAYERS.top();
    if (gone && top === 'mtb') { gone = false; layer?.closed(); } else if (top === 'hikes' || top === 'places' || top === 'ski') giveWay(false);
  }));
  ctx.contribute('position', (fix) => { // (called at once with the last fix)
    here = fix.ll;
    ask(areasAt(areas, loaded, fix.ll, MARGIN));
    welcome(fix.ll);
    record(fix);
    // the panel opened before any fix ("Turn on your location"): planned again at the first one in its area. After
    // the listeners location.ts sets where you are (userLngLat), and only from a fix it takes
    if (panel?.classList.contains('open') && !from && cands.length) queueMicrotask(() => {
      const you = userLngLat;
      if (!from && you && cands.some((a) => inBox(you, a.b, MARGIN))) plan(false);
    });
  });

  // Settings › Add-ons › Mountain biking: measuring your speed (off until switched on), what it measured, deleting it
  const trackRow = switchRow({ id: 'mtbTrack', title: 'Track my riding speed',
    note: 'In a bike area, your location measures how fast you ride down each grade of trail and how fast you climb. Kept only on this device.',
    icon: { path: 'M4 17a8 8 0 1 1 16 0M12 17l4-5', color: 'var(--navy)' } });
  const trackInput = trackRow.querySelector('input')!;
  const status = (deletedNote = mk('p', 'set-foot'));
  status.setAttribute('role', 'status');
  status.hidden = true;
  trackInput.addEventListener('change', () => {
    tracker.last = null;
    if (!trackInput.checked) { ctx.storage.remove('track'); return; }
    const ok = ctx.storage.set('track', '1');
    trackInput.checked = ok;
    status.hidden = ok;
    if (!ok) status.textContent = 'Could not save the setting: this browser keeps nothing for the page.';
  });
  const del = mk('button', 'set-reset set-line', 'Delete my bike history');
  del.type = 'button';
  const stats = mk('div');
  del.addEventListener('click', () => {
    if (!window.confirm('Delete the riding speeds measured on this device?')) return;
    dropHistory();
    deleteHistory(ctx.storage);
    if (ctx.storage.get('kmh') === 'mine') ctx.storage.remove('kmh');
    if (document.activeElement === del) trackInput.focus(); // (the button goes)
    status.hidden = false;
    status.textContent = 'Bike history deleted.';
    renderStats();
    if (panel?.classList.contains('open')) plan(false); // not at the speed deleted
  });
  const part = section({ title: 'Your riding', rows: [trackRow, del], notes: ['Turning it off keeps what was measured. Removed and added back, the add-on tracks again: turn it off first.'] });
  part.querySelector('.set-group')!.after(stats); // what was measured, then the note
  part.append(status);
  ctx.onDispose(() => { deletedNote = null; });
  function renderStats() {
    saveHistory(); // (and read again: changed in another tab)
    if (Object.keys(history).length && status.textContent === 'Bike history deleted.') status.hidden = true; // kept again since
    trackInput.checked = tracking();
    del.hidden = !Object.keys(history).length;
    const table = statsTable(), m = mine();
    stats.replaceChildren(...(table ? [table] : []),
      ...(m ? [mk('p', 'set-foot', `Your pace: ${m.kmh} km/h on the flat, ${m.climb} m an hour up. Pick “Mine” under a bike route to use it.`)] : []));
  }
  ctx.contribute('settings.parts', { where: 'mtb-track', element: part, render: renderStats });
}
