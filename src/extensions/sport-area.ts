import { map } from '../app/map.ts';
import { addMapTap, platformPopup } from '../app/platforms.ts';
import { journey, popup, sameOrigin, searchState, type JourneyDest, type JourneyOrigin } from '../app/state.ts';
import { startJourney } from '../app/pill.ts';
import { connEnd, connStart, placeRow, queueSheet, refreshList } from '../app/sheet-content.ts';
import { h, kBtn, kIcon } from '../app/sheet.ts';
import { fmtTime, stopName } from '../app/journey-steps.ts';
import { sameEnds, showDestinationJourney } from '../app/trip-ends.ts';
import { KanteJourney, type Journey, type JourneyOptions } from '../engine-journey.ts';
import { ll, type StopCall } from '../kante-api.ts';
import { nowMs } from '../now.ts';
import { userLngLat } from '../app/location.ts';
import { overDraped } from '../app/terrain.ts';
import { currentTheme } from '../theme.ts';
import { mk } from '../dom.ts';
import { hideToast, showToast } from '../toast.ts';
import { attrs, section, switchRow, type ExtensionContext } from './host.ts';
import { fromSwiss, swissDate, swissDayLabel, swissHm } from '../swiss-time.ts';
import type { JourneyEnd, JourneyTrip } from './slots.ts';
import { badges, firstIn, lastStop, quayKey, rideEnd, upMin } from './journey-rows.ts';
import { LAYERS, type Layer } from '../layers.ts';
import { planLayer } from '../app/journey-nav.ts';
import type { Fix } from '../gps-filter.ts';
import { distM, downAt, inBox, REACH_M, valleyStop, type Box, type LngLat as LL } from './ski/route.ts';
import { loadedThere, pickArea, startOn } from './mtb/plan.ts';

export type AreaInfo = { id: string; n: string; b: Box };
export type End = { title: string; ll: LL; area?: string; down?: boolean; trip?: () => boolean };
export interface BaseArea { n: string; b: Box; lifts: { n?: string; k: string; c: LL[] }[]; places: { n: string; k: string; c: LL }[] }
export interface BaseLeg { kind: string; name: string; what?: string; m: number; s: number; c: LL[] }
export interface BaseRoute { s: number; m: number; legs: BaseLeg[]; hardest: string | number }
type PaintProp = 'line-opacity' | 'circle-opacity' | 'circle-stroke-opacity' | 'text-opacity';

export const MARGIN = REACH_M / 111_195;
export const CLOSE_ICON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" aria-hidden="true"><path d="M6.5 6.5l11 11M17.5 6.5l-11 11"/></svg>';
export const atUrl = (file: string) => new URL(file, document.baseURI).href;
export const shortName = (n: string) => n.split('/')[0].trim();
export function fmtMin(s: number) {
  const m = Math.max(1, Math.round(s / 60));
  return m < 60 ? `${m} min` : `${Math.floor(m / 60)} h ${m % 60} min`;
}

/** Shared route, place, and label MapLibre layers for ski and mtb areas. */
export function buildSportLayers(
  id: string, dark: boolean, lineColor: maplibregl.ExpressionSpecification,
  placeColor: string | maplibregl.ExpressionSpecification, underLayers: maplibregl.LayerSpecification[],
): maplibregl.LayerSpecification[] {
  const ink = dark ? '#d1d1d6' : '#2c2c2e', halo = dark ? '#1c1c1e' : '#ffffff', rsrc = `${id}-route`;
  const names = { 'text-font': ['Frutiger Neue Regular'], 'text-size': 11 };
  const cap = { 'line-cap': 'round', 'line-join': 'round' } as const;
  return [
    ...underLayers,
    {
      id: `${id}-route-other`, type: 'line', source: rsrc, filter: ['!', ['get', 'sel']], layout: cap,
      paint: { 'line-color': dark ? '#8e8e93' : '#9a9aa0', 'line-opacity': .8, 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 4, 15, 8] },
    },
    {
      id: `${id}-route-halo`, type: 'line', source: rsrc, filter: ['get', 'sel'], layout: cap,
      paint: { 'line-color': dark ? '#0B0D10' : '#FFFFFF', 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 5.5, 15, 10] },
    },
    {
      id: `${id}-route`, type: 'line', source: rsrc, filter: ['all', ['get', 'sel'], ['!=', ['get', 'kind'], 'lift']], layout: cap,
      paint: { 'line-color': ['match', ['get', 'kind'], 'walk', '#8e8e93', lineColor], 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 2.5, 15, 5] },
    },
    {
      id: `${id}-route-lift`, type: 'line', source: rsrc, filter: ['all', ['get', 'sel'], ['==', ['get', 'kind'], 'lift']],
      paint: { 'line-color': ink, 'line-dasharray': [1.5, 1], 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 2.5, 15, 5] },
    },
    {
      id: `${id}-places`, type: 'circle', source: id, minzoom: 12, filter: ['==', ['get', 't'], 'h'],
      paint: { 'circle-radius': ['interpolate', ['linear'], ['zoom'], 12, 4, 16, 7], 'circle-color': placeColor, 'circle-stroke-color': halo, 'circle-stroke-width': 2 },
    },
    {
      id: `${id}-route-end`, type: 'circle', source: rsrc, filter: ['==', ['get', 'kind'], 'end'],
      paint: { 'circle-radius': ['interpolate', ['linear'], ['zoom'], 10, 5, 16, 8], 'circle-color': dark ? '#F2F3F5' : '#14161A', 'circle-stroke-color': halo, 'circle-stroke-width': 2.5 },
    },
    {
      id: `${id}-line-names`, type: 'symbol', source: id, minzoom: 14, filter: ['!=', ['get', 't'], 'h'],
      layout: { ...names, 'symbol-placement': 'line', 'text-field': ['get', 'n'] },
      paint: { 'text-color': ink, 'text-halo-color': halo, 'text-halo-width': 1.4 },
    },
    {
      id: `${id}-place-names`, type: 'symbol', source: id, minzoom: 14, filter: ['==', ['get', 't'], 'h'],
      layout: { ...names, 'text-field': ['get', 'n'], 'text-anchor': 'top', 'text-offset': [0, .9], 'text-optional': true },
      paint: { 'text-color': ink, 'text-halo-color': halo, 'text-halo-width': 1.4 },
    },
  ] as maplibregl.LayerSpecification[];
}

export function sportStatsTable(
  cls: string, caption: string, days: string[],
  build: (last: string, addRow: (dot: string, name: string, a: HTMLElement, b: HTMLElement) => void) => void,
): HTMLElement | null {
  if (!days.length) return null;
  const last = days.at(-1)!;
  const head = h('tr', null, mk('td'), Object.assign(mk('th', null, swissDayLabel(fromSwiss(last, '12:00'), Date.now())), { scope: 'col' }), Object.assign(mk('th', null, 'All days'), { scope: 'col' }));
  const table = h('table', cls, mk('caption', null, caption), head);
  build(last, (dot, name, a, b) => table.append(h('tr', null, Object.assign(h('th', null, mk('span', dot), name), { scope: 'row' }), a, b)));
  return table;
}

export interface SportApi<A extends BaseArea> {
  areas: () => AreaInfo[]; loaded: Map<string, A>; areasAt: (p: LL, m?: number) => AreaInfo[];
  ask: (list: AreaInfo[]) => boolean; redrawAreas: () => void; replan: (fit: boolean) => void;
  panelOpen: () => boolean; syncSpeed: () => void; here: () => LL | null;
}

export interface SportConfig<A extends BaseArea, R extends BaseRoute> {
  id: 'ski' | 'mtb'; otherId: 'ski' | 'mtb'; icon: string; mainKind: 'piste' | 'trail';
  verb: string; byMode: string; panelLabel: string; placeAction: string; goPlace: string; goLift: string;
  pressFrom: string; pressTo: string; startHint: string; welcomeText: string;
  noStartText: (located: boolean, areaName: string) => string;
  noWayText: (from: End, isStart: boolean) => string;
  noStartTimeline: string; noRouteTimeline: (from: End) => string;
  noAreaError: string; loadError: string;
  downBufferS: number; thereBufferS: number; snapM: number; liftNames: Record<string, string>;
  underRoute: string[]; dimLayers: readonly (readonly [string, readonly PaintProp[], number])[];
  dimOverride?: (id: string, prop: PaintProp, k: number) => maplibregl.DataDrivenPropertyValueSpecification<number> | undefined;
  layers: (dark: boolean) => maplibregl.LayerSpecification[];
  featuresOf: (id: string, area: A) => GeoJSON.Feature[];
  routeLegD: (l: BaseLeg) => string | number;
  areasAt: (list: AreaInfo[], loaded: Map<string, A>, p: LL, m: number) => AreaInfo[];
  placeSub: (p: A['places'][number], area: A) => string;
  liftExtra?: (id: string, area: A, i: number) => HTMLElement[];
  pressTarget: (list: AreaInfo[], loaded: Map<string, A>, p: LL) => string | null;
  beforePlan?: (near: AreaInfo[], begin: LL | null) => Promise<void>;
  routeOptions: (area: A, from: LL, to: LL, down: boolean, id: string) => R[];
  optionDot: (r: R) => string;
  hardestLabel: (r: R) => string;
  summary?: (r: R) => string;
  describeLeg: (l: BaseLeg) => { what: string; dot: string; meta: string };
  stepsExtra?: () => HTMLElement | null;
  emptyExtra?: () => HTMLElement | null;
  presets: () => { v: string; name: string; title?: string; select: () => void }[];
  mineLabel: () => string | null; selectMine: () => void; pickedSpeed: () => string;
  offSeason: (q: JourneyTrip['query']) => boolean;
  journeyOk?: (c: Journey) => boolean; rowExtra?: (c: Journey) => string; endsExtra?: (c: Journey) => string;
  thereStations: (c: AreaInfo[], loaded: Map<string, A>, destLL: LL, gone: () => boolean, pause: () => Promise<unknown>) => Promise<{ ll: LL; area: string; s: number }[]>;
  timeFromStop: (area: A, id: string, from: LL, to: LL) => number | null;
  track: {
    id: string; title: string; note: string; delLabel: string; delConfirm: string; delDone: string; sectionTitle: string;
    where: 'ski-track' | 'mtb-track';
    onFix: (area: A, fix: Fix) => boolean; resetTracker: () => void; renderTable: () => HTMLElement | null;
    paceNote: () => string | null; hasHistory: () => boolean; onDelete: () => void; onRefresh: () => void;
  };
  onViewAreas?: (ids: string[]) => void; onPosition?: (p: LL) => void; onAreaLoaded?: () => void;
  onInit?: (ctx: ExtensionContext, api: SportApi<A>) => Promise<void> | void; onDispose?: () => void;
}

const MIN_ZOOM = 10, THERE_WALK_S = 5 * 60;
const EMPTY_FC: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };

export async function activateSportArea<A extends BaseArea, R extends BaseRoute>(ctx: ExtensionContext, cfg: SportConfig<A, R>): Promise<void> {
  const { id, otherId } = cfg;
  const SOURCE = id, ROUTE_SOURCE = `${id}-route`, OVER = `${id}-over-sheet`, PANEL_VAR = `--${id}-panel-h`;
  const layerIds = [...cfg.underRoute, `${id}-route-other`, `${id}-route-halo`, `${id}-route`, `${id}-route-lift`, `${id}-places`, `${id}-route-end`, `${id}-line-names`, `${id}-place-names`];
  let areas: AreaInfo[] = [];
  const loaded = new Map<string, A>(), loading = new Map<string, Promise<A | null>>();
  let shownIds = '', viewReq = 0, planReq = 0, fitPending = false, noWay = '', gone = false, ownTrip = false, tripReq = 0, startToast = 0;
  let areaFC: GeoJSON.FeatureCollection = EMPTY_FC, routeFC: GeoJSON.FeatureCollection = EMPTY_FC;
  let options: R[] = [], chosen = 0, from: End | null = null, dest: End | null = null, start: End | null = null;
  let panel: HTMLElement | null = null, panelBody: HTMLElement | null = null, layer: Layer | null = null, card: HTMLElement | null = null;
  let mineBtn: HTMLButtonElement | null = null, deletedNote: HTMLElement | null = null, resizeObs: ResizeObserver | null = null;
  let here: LL | null = null, cands: AreaInfo[] = [], trigger: Element | null = null, padBefore: maplibregl.PaddingOptions | null = null;
  const askedAreas = new Set<string>(), tried = new Set<string>(), welcomed = new Set<string>();
  const sig = ctx.signal;

  type Down = { valley: End; s: number; ride: number; on?: JourneyOptions | null };
  type There = { tops: { ll: LL; area: string; on?: JourneyOptions | null; from?: Map<string, { s: number; ride: number }> }[]; done?: boolean };
  let downs = new WeakMap<JourneyOptions, Down | null>(), downShown = new WeakSet<JourneyOptions>(), theres = new WeakMap<JourneyOptions, There | null>();
  let downTrip: { valley: End; from: number; s: number; origin: JourneyOrigin; to: JourneyDest; query: string } | null = null;
  let thereTrip: { pos: LL; to: JourneyDest; origin: JourneyOrigin | null; query: string } | null = null;

  const areasAtHere = (p: LL, m = 0) => cfg.areasAt(areas, loaded, p, m);
  const areaAt = (p: LL, m = 0) => areasAtHere(p, m)[0] || null;
  const areasFor = (end: End) => {
    const list = areasAtHere(end.ll, MARGIN), tapped = end.area ? areas.find((a) => a.id === end.area) : undefined;
    return tapped && !list.includes(tapped) ? [tapped, ...list] : list;
  };
  const onTop = () => !!layer && LAYERS.top() === layer.kind;
  const downOn = () => !!downTrip && journey.dest === downTrip.to && journey.origin?.ll === downTrip.valley.ll && JSON.stringify(journey.query) === downTrip.query;
  const thereOn = () => !!thereTrip && journey.dest?.lngLat === thereTrip.pos && JSON.stringify(journey.query) === thereTrip.query && sameOrigin(journey.origin, thereTrip.origin);
  const downS = (s: number) => Math.ceil((s + cfg.downBufferS) / 60) * 60;
  const thereS = (s: number) => Math.ceil((s + cfg.thereBufferS) / 60) * 60;
  const kindOf = (r: R) => {
    const lifts = r.legs.filter((l) => l.kind === 'lift').length, main = r.legs.some((l) => l.kind === cfg.mainKind);
    return `${main ? cfg.hardestLabel(r) : lifts ? 'By lift' : 'On foot'}${lifts && main ? ` · ${lifts} lift${lifts > 1 ? 's' : ''}` : ''}`;
  };
  const legList = (r: R) => {
    const ol = mk('ol', `${id}-legs`);
    for (const l of r.legs.filter((x) => x.kind !== 'walk' || x.m >= 100)) {
      const { what, dot, meta } = cfg.describeLeg(l);
      const label = Object.assign(mk('span', `${id}-step`, l.name || what), { translate: !l.name });
      ol.append(Object.assign(h('li', null, mk('span', `${id}-dot ${dot}`), label, mk('small', null, meta)), { title: what }));
    }
    return ol;
  };

  function loadArea(areaId: string): Promise<A | null> {
    if (loaded.has(areaId)) return Promise.resolve(loaded.get(areaId)!);
    let p = loading.get(areaId);
    if (!p) {
      p = fetch(atUrl(`${id}/${areaId}.json`), { cache: 'no-cache', signal: sig }).then((r) => (r.ok ? r.json() : null))
        .then((a: A | null) => { if (sig.aborted) return null; if (a) loaded.set(areaId, a); return a; }, () => null)
        .finally(() => { if (loading.get(areaId) === p) loading.delete(areaId); });
      loading.set(areaId, p);
    }
    return p;
  }

  async function showAreasInView() {
    const req = ++viewReq;
    if (map.getZoom() < MIN_ZOOM - .5) return;
    const v = map.getBounds(), box: Box = [v.getWest(), v.getSouth(), v.getEast(), v.getNorth()];
    const ids = areas.filter((a) => a.b[0] < box[2] && a.b[2] > box[0] && a.b[1] < box[3] && a.b[3] > box[1]).map((a) => a.id);
    await Promise.all(ids.map(loadArea));
    if (req !== viewReq) return;
    const have = ids.filter((x) => loaded.has(x));
    cfg.onViewAreas?.(have);
    if (have.join() === shownIds) return;
    shownIds = have.join();
    areaFC = { type: 'FeatureCollection', features: have.flatMap((x) => cfg.featuresOf(x, loaded.get(x)!)) };
    (map.getSource(SOURCE) as maplibregl.GeoJSONSource | undefined)?.setData(areaFC);
  }

  function dim() {
    const k = routeFC.features.length ? .25 : 1;
    for (const [lid, props, o] of cfg.dimLayers) {
      if (map.getLayer(lid)) for (const p of props) map.setPaintProperty(lid, p, cfg.dimOverride?.(lid, p, k) ?? k * o);
    }
  }

  function ensure() {
    try {
      if (!map.getSource('route')) return;
      if (!map.getSource(SOURCE)) map.addSource(SOURCE, { type: 'geojson', data: areaFC });
      if (!map.getSource(ROUTE_SOURCE)) map.addSource(ROUTE_SOURCE, { type: 'geojson', data: routeFC });
      if (map.getLayer(layerIds[0])) return;
      const route = map.getLayersOrder().find((x) => x.startsWith('route-')), before = overDraped(...layerIds);
      for (const l of cfg.layers(currentTheme() === 'dark')) map.addLayer(l, cfg.underRoute.includes(l.id) && route ? route : before);
      dim();
    } catch { /* style loading */ }
  }

  function setRouteLine() {
    routeFC = {
      type: 'FeatureCollection',
      features: options.flatMap((r, o) => r.legs.map((l): GeoJSON.Feature => ({
        type: 'Feature', properties: { sel: o === chosen, kind: l.kind, d: cfg.routeLegD(l) }, geometry: { type: 'LineString', coordinates: l.c },
      }))),
    };
    if (options.length && dest) routeFC.features.push({ type: 'Feature', properties: { kind: 'end', sel: false }, geometry: { type: 'Point', coordinates: dest.ll } });
    (map.getSource(ROUTE_SOURCE) as maplibregl.GeoJSONSource | undefined)?.setData(routeFC);
    dim();
    queueSheet();
  }

  function pxToLine(p: maplibregl.Point, c: LL[]): number {
    let best = Infinity;
    for (let i = 1; i < c.length; i++) {
      const a = map.project(c[i - 1]), b = map.project(c[i]), dx = b.x - a.x, dy = b.y - a.y, len = dx * dx + dy * dy;
      const t = len ? Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len)) : 0;
      best = Math.min(best, Math.hypot(p.x - a.x - t * dx, p.y - a.y - t * dy));
    }
    return best;
  }

  function tap(p: maplibregl.Point) {
    let best: { d: number; open: () => void } | null = null;
    const toLegs = (r: R) => Math.min(...r.legs.map((l) => pxToLine(p, l.c)));
    const picked = options[chosen] ? toLegs(options[chosen]) : Infinity;
    options.forEach((r, o) => {
      if (o === chosen) return;
      const d = toLegs(r) + 2;
      if (d <= 12 && d < picked && (!best || d < best.d)) best = { d, open: () => choose(o) };
    });
    const layersShown = [`${id}-places`, `${id}-lifts`].filter((x) => map.getLayer(x));
    if (!layersShown.length) return best;
    for (const f of map.queryRenderedFeatures([[p.x - 16, p.y - 16], [p.x + 16, p.y + 16]], { layers: layersShown })) {
      const areaId = f.properties.a as string, a = loaded.get(areaId), i = f.properties.i as number;
      if (!a) continue;
      const d = f.properties.t === 'h' ? map.project(a.places[i].c).dist(p) : pxToLine(p, a.lifts[i].c) + (panel?.classList.contains('open') ? 3.5 : 4);
      if (d > 16 || (best && best.d <= d)) continue;
      best = { d, open: f.properties.t === 'h' ? () => placeCard(areaId, a, i) : () => liftCard(areaId, a, i, map.unproject(p).toArray() as LL) };
    }
    return best;
  }

  const closeCard = () => { if (card && platformPopup.getElement()?.contains(card)) platformPopup.remove(); card = null; };
  const showCard = (pos: LL, title: string, sub: string, items: HTMLElement[]) => {
    const body = h('div', 'pl-body', h('div', 'pf-head', h('div', 'pf-name', Object.assign(mk('b', null, title), { translate: false }), mk('small', null, sub))), ...items);
    card = body; popup.req++; popup.place = null;
    platformPopup.setLngLat(pos).setDOMContent(body).addTo(map);
  };
  const cardBtn = (text: string, primary: boolean, fn: () => void) => {
    const b = Object.assign(mk('button', primary ? 'pl-go' : `pl-go ${id}-alt`, text), { type: 'button' });
    b.addEventListener('click', () => { closeCard(); fn(); });
    return b;
  };
  const startHere = (list: AreaInfo[]) => startOn(list, dest?.trip ? null : start?.ll ?? null, searchState.tripStart?.lngLat ?? null, userLngLat, MARGIN);
  const goButton = (text: string, end: End) => startHere(areasFor(end)).on
    ? cardBtn(text, true, () => routeTo(end)) : cardBtn('Go there', true, () => showDestinationJourney({ title: end.title, lngLat: end.ll }));
  const placeCard = (areaId: string, a: A, i: number) => {
    const p = a.places[i], end: End = { title: p.n, ll: p.c, area: areaId };
    showCard(p.c, p.n, cfg.placeSub(p, a), [goButton(cfg.goPlace, end), cardBtn('Start here', false, () => startAt(end))]);
  };
  const liftCard = (areaId: string, a: A, i: number, tapped: LL) => {
    const l = a.lifts[i], kind = cfg.liftNames[l.k] || 'Lift', name = l.n || kind;
    showCard(tapped, name, `${l.n ? kind + ' · ' : ''}${shortName(a.n)}`, [
      ...(cfg.liftExtra?.(areaId, a, i) || []),
      goButton(cfg.goLift, { title: name, ll: l.c[0], area: areaId }),
      cardBtn('Start at its top', false, () => startAt({ title: `${name}, top`, ll: l.c.at(-1)!, area: areaId })),
    ]);
  };

  function startAt(end: End) {
    if (!layer) return;
    if (dest?.trip) dropTrip();
    start = end;
    if (dest) plan(true); else startToast = showToast(`Start: ${end.title}. ${cfg.startHint}`, 8000);
  }
  function routeTo(end: End) {
    if (!layer) return;
    if (dest?.trip) dropTrip();
    if (!panel?.classList.contains('open')) trigger = document.activeElement;
    dest = end;
    if (gone) { gone = false; layer.out(); }
    layer.open();
    plan(true);
  }
  function fail(text: string) {
    if (dest?.trip) { noWay = text; options = []; setRouteLine(); return; }
    showToast(text); cands = [];
    if (!layer?.isOpen()) hidePanel(); else if (onTop()) layer.close(); else { options = []; setRouteLine(); render('', false, text); }
  }

  async function plan(fit: boolean) {
    if (!dest) return;
    const req = ++planReq;
    fitPending ||= fit;
    const named = areasFor(dest), tapped = dest.area ? areas.find((a) => a.id === dest!.area) : undefined;
    await Promise.all(named.map((a) => loadArea(a.id)));
    const stale = () => tripGone() || req !== planReq || !dest || !layer;
    if (stale()) return;
    if (!named.length) return fail(cfg.noAreaError);
    const { near, lost } = loadedThere(named, (a) => loaded.has(a.id), areasAtHere(dest.ll, MARGIN), tapped);
    if (cfg.beforePlan) { await cfg.beforePlan(near, start?.ll ?? userLngLat); if (stale()) return; }
    const before = fitPending ? undefined : options[chosen]?.hardest, to = dest.ll, down = !!dest.down;
    const p = pickArea(near, lost, start, userLngLat, MARGIN, (a, f) => cfg.routeOptions(loaded.get(a.id)!, f, to, down, a.id));
    if (!p) return fail(cfg.loadError);
    ({ from, options } = p); cands = named;
    noWay = options.length ? '' : !from ? cfg.noStartTimeline : cfg.noRouteTimeline(from);
    chosen = Math.max(0, options.findIndex((r) => r.hardest === before));
    if (before === undefined || options[chosen]?.hardest !== before) chosen = Math.max(0, options.length - 1);
    setRouteLine();
    if (!dest.trip || panel?.classList.contains('open')) render(shortName(p.area.n), !!userLngLat);
    downInStep();
    if (fitPending && fitRoute()) fitPending = false;
  }

  const tripGone = () => (dest?.trip && !dest.trip() ? (dropTrip(), true) : false);
  function dropTrip() {
    const t = thereTrip, d = downTrip;
    thereTrip = downTrip = null;
    if (panel?.classList.contains('open') && onTop()) layer?.close(); else { hidePanel(); layer?.out(); }
    queueMicrotask(() => {
      ownTrip = true;
      try {
        if (t && journey.dest?.lngLat === t.pos) showDestinationJourney(t.to, true);
        else if (d && journey.dest && journey.origin?.ll === d.valley.ll) { journey.origin = d.origin; startJourney(journey.dest, true); }
      } finally { ownTrip = false; }
    });
  }

  function fitRoute(): boolean {
    if (!options.length) return false;
    const c = options.flatMap((r) => r.legs.flatMap((l) => l.c));
    const b: Box = [Math.min(...c.map((x) => x[0])), Math.min(...c.map((x) => x[1])), Math.max(...c.map((x) => x[0])), Math.max(...c.map((x) => x[1]))];
    const top = (parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--top-ui')) || 70) + 16;
    padBefore ??= { ...map.getPadding() };
    map.setPadding({ top: 0, bottom: 0, left: 0, right: 0 });
    const bottom = (panel ? panel.offsetHeight + (parseFloat(getComputedStyle(panel).bottom) || 0) : 0) + 64;
    const k = Math.min(1, Math.max(0, innerHeight - 80) / (top + bottom));
    map.fitBounds(b, { padding: { top: top * k, left: 40, right: 72, bottom: bottom * k }, maxZoom: 16, duration: 700 });
    return true;
  }

  function choose(o: number) {
    const refocus = !!document.activeElement?.closest(`.${id}-options`);
    chosen = o; setRouteLine(); render('', false); downInStep();
    if (refocus) panelBody?.querySelector<HTMLElement>(`.${id}-option[aria-checked="true"]`)?.focus();
  }
  function radioKeys(group: HTMLElement, pickAt: (i: number) => void) {
    group.addEventListener('keydown', (e) => {
      const step = ({ ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 } as Record<string, number>)[e.key];
      if (!step) return;
      e.preventDefault();
      const n = group.children.length, i = [...group.children].findIndex((x) => x.getAttribute('aria-checked') === 'true');
      pickAt((i + step + n) % n);
    });
  }

  function speedRow() {
    const row = attrs(mk('div', `t-seg ${id}-speed`), { role: 'radiogroup', 'aria-label': 'Your speed' });
    const addBtn = (v: string, text: string, title: string | undefined, onClick: () => void) => {
      const b = attrs(Object.assign(mk('button', null, text), { type: 'button', ...(title ? { title } : {}) }), { role: 'radio', ...(title ? { 'aria-label': title } : {}) });
      b.dataset.v = v;
      b.addEventListener('click', () => { onClick(); syncSpeed(); plan(false); });
      row.append(b);
      return b;
    };
    for (const p of cfg.presets()) addBtn(p.v, p.name, p.title, p.select);
    mineBtn = addBtn('mine', 'Mine', undefined, cfg.selectMine);
    radioKeys(row, (i) => { const b = row.children[i] as HTMLElement; b.click(); b.focus(); });
    return row;
  }

  function syncSpeed() {
    const row = mineBtn?.parentElement || panel?.querySelector(`.${id}-speed`);
    if (!row || !mineBtn) return;
    const label = cfg.mineLabel();
    if (!label) mineBtn.remove();
    else {
      mineBtn.textContent = 'Mine';
      attrs(Object.assign(mineBtn, { title: label }), { 'aria-label': label });
      if (mineBtn.parentElement !== row) row.append(mineBtn);
    }
    const picked = cfg.pickedSpeed();
    for (const x of row.children as HTMLCollectionOf<HTMLElement>) {
      const on = x.dataset.v === picked;
      x.setAttribute('aria-checked', String(on));
      x.classList.toggle('active', on);
      x.tabIndex = on ? 0 : -1;
    }
  }

  function render(areaName: string, located: boolean, note?: string) {
    if (!panel) {
      panelBody = mk('div', `${id}-body`);
      const p = panel = attrs(h('section', `${id}-panel`, panelBody, speedRow()), { role: 'dialog', 'aria-label': cfg.panelLabel });
      document.body.append(p);
      (resizeObs = new ResizeObserver(() => document.body.style.setProperty(PANEL_VAR, p.offsetHeight + 'px'))).observe(p);
    }
    syncSpeed();
    const body = panelBody!, wasOpen = !!body.querySelector('details[open]'), hadFocus = body.contains(document.activeElement);
    const close = attrs(Object.assign(mk('button', `${id}-close`), { type: 'button', innerHTML: CLOSE_ICON }), { 'aria-label': 'Close' });
    close.addEventListener('click', () => layer?.close());
    body.replaceChildren(h('div', `${id}-head`, h('div', `${id}-title`, Object.assign(mk('h2', null, dest!.title), { translate: false }), ...(from ? [mk('small', null, `from ${from.title}`)] : [])), close));

    if (note || !from || !options.length) {
      body.append(mk('p', `${id}-note`, note ?? (!from ? cfg.noStartText(located, areaName) : cfg.noWayText(from, from === start))));
      const ex = !note && from ? cfg.emptyExtra?.() : null;
      if (ex) body.append(ex);
    } else {
      const list = attrs(mk('div', `${id}-options`), { role: 'radiogroup', 'aria-label': 'Routes' });
      options.forEach((r, o) => {
        const b = attrs(Object.assign(h('button', `${id}-option`, mk('span', `${id}-dot ${cfg.optionDot(r)}`), mk('b', null, fmtMin(r.s)), mk('small', null, kindOf(r))), { type: 'button', tabIndex: o === chosen ? 0 : -1 }), { role: 'radio', 'aria-checked': String(o === chosen) });
        b.addEventListener('click', () => choose(o));
        list.append(b);
      });
      radioKeys(list, choose);
      const r = options[chosen], sum = cfg.summary?.(r), ol = legList(r), n = ol.children.length;
      const summary = mk('summary', null, `${n} step${n === 1 ? '' : 's'}`);
      summary.addEventListener('click', () => requestAnimationFrame(() => fitRoute()));
      const ex = cfg.stepsExtra?.();
      const steps = Object.assign(h('details', `${id}-steps`, summary, ol, ...(ex ? [ex] : [])), { open: wasOpen });
      body.append(list, ...(sum ? [mk('p', `${id}-sum`, sum)] : []), steps);
    }
    const opening = !panel.classList.contains('open');
    panel.classList.add('open');
    if (gone) { gone = false; layer?.out(); }
    hideToast(startToast);
    layer?.open();
    if ((opening && onTop()) || (hadFocus && !body.contains(document.activeElement))) close.focus({ preventScroll: true });
  }

  // ---- Journey integration: Down & There ----
  const fromValley = (t: number, valley: End, own: JourneyOrigin) => showDestinationJourney(journey.dest!, true, undefined,
    { query: journey.query, origin: { ll: valley.ll, label: valley.title, query: { mode: 'dep', date: swissDate(t), time: swissHm(t) }, own } });
  function downInStep() {
    const r = options[chosen];
    if (!r || !downTrip || dest !== downTrip.valley || !downOn() || downS(r.s) === downTrip.s) return;
    downTrip.s = downS(r.s);
    const t = from && from === start ? upMin(downTrip.from + downTrip.s * 1000) : downAt(journey.query, nowMs(), downTrip.s);
    if (fromValley(t, downTrip.valley, downTrip.origin)) tripReq = journey.req;
  }
  const optionCard = (cls: string, title: string, run: () => void, ...how: (string | Node)[]) =>
    h('div', `obcard ${cls}`, kBtn('ob-ask', null, run, Object.assign(h('span', 'ob-ic'), { innerHTML: cfg.icon }),
      h('span', 'ob-text', Object.assign(h('b', null, title), { translate: false }), h('small', null, ...how)), kIcon('right', 16, 'ob-go')));

  function planDown({ origin, dest: to, query, options: o }: JourneyTrip) {
    const c = areasAtHere(origin.ll, MARGIN), stop = valleyStop(o);
    if (!c.length || c.some((a) => inBox(to.lngLat, a.b, MARGIN))) { downs.set(o, null); return; }
    const pos = stop?.quay ? ll(stop.quay.pos) : null;
    if (!stop || !pos) return;
    const missing = c.filter((a) => !loaded.has(a.id)), m = downs;
    if (missing.length) { Promise.all(missing.map((a) => loadArea(a.id))).then((got) => { if (got.includes(null)) m.set(o, null); }); return; }
    let r: R | undefined, areaId = '';
    for (const a of c) {
      const x = cfg.routeOptions(loaded.get(a.id)!, origin.ll, pos, true, a.id).at(-1);
      if (x && x.legs.filter((l) => l.kind !== 'walk').at(-1)?.kind === cfg.mainKind) { r = x; areaId = a.id; break; }
    }
    if (!r || sameEnds({ title: '', lngLat: pos, kanteId: stop.quay!.stationId }, to)) { downs.set(o, null); return; }
    const d: Down = { valley: { title: stopName(stop), ll: pos, area: areaId, down: true, trip: downOn }, s: downS(r.s), ride: r.s };
    downs.set(o, d);
    const t = downAt(query, nowMs(), d.s);
    KanteJourney.plans(pos, to, { mode: 'dep', date: swissDate(t), time: swissHm(t) }).catch(() => null).then((on) => {
      d.on = on;
      if (layer && journey.options === o) refreshList();
    });
  }

  const onJourney = (end: End) => { options = []; noWay = ''; fitPending = false; dest = end; plan(false); };
  const ok = cfg.journeyOk ?? (() => true), extraText = (c: Journey) => cfg.rowExtra?.(c) || '';

  function downRow(trip: JourneyTrip): HTMLElement | null {
    const { origin, query, options: o } = trip;
    if (cfg.offSeason(query) || query.mode === 'arr') return null;
    if (!downs.has(o)) planDown(trip);
    const d = downs.get(o);
    if (!d?.on) return null;
    const first = firstIn(d.on, downAt(query, nowMs(), d.s), ok);
    if (!first) { downShown.delete(o); return null; }
    downShown.add(o);
    return optionCard(`${id}-down`, `${cfg.verb} down to ${d.valley.title}`, () => {
      if (!layer || journey.options !== o || !journey.dest) return;
      const picked = searchState.tripStart, t = downAt(journey.query, nowMs(), d.s);
      if (!fromValley(t, d.valley, origin)) return;
      downTrip = { valley: d.valley, from: t - d.s * 1000, s: d.s, origin, to: journey.dest, query: JSON.stringify(journey.query) };
      start = picked ? { title: picked.title, ll: picked.lngLat } : userLngLat ? null : { title: origin.label, ll: origin.ll };
      onJourney(d.valley);
    }, `About ${fmtMin(d.ride)} ${cfg.byMode}, then `, ...badges(first.c), ` · arrive ${fmtTime(upMin(first.arr))}`, extraText(first.c));
  }

  function planThere({ origin, dest: to, query, options: o }: JourneyTrip, at: number) {
    const c = areasAtHere(to.lngLat, MARGIN), missing = c.filter((a) => !loaded.has(a.id)), m = theres;
    if (missing.length) { Promise.all(missing.map((a) => loadArea(a.id))).then((got) => { if (got.includes(null)) m.set(o, null); }); return; }
    if (!c.length || c.some((a) => inBox(origin.ll, a.b, MARGIN)) || to.kanteId?.startsWith('st:') || to.own) { theres.set(o, null); return; }
    const direct = firstIn(o, at, ok), last = direct?.c.parts.at(-1);
    if (direct && (last?.type === 'walk' ? last.durationS : 0) <= THERE_WALK_S) { theres.set(o, null); return; }
    const t: There = { tops: [] };
    theres.set(o, t);
    const isGone = () => { if (m === theres && journey.options === o) return false; if (m.get(o) === t) m.delete(o); return true; };
    const pause = () => new Promise((r) => setTimeout(r));
    (async () => {
      await pause();
      const tops = await cfg.thereStations(c, loaded, to.lngLat, isGone, pause);
      if (isGone()) return;
      if (!tops.length) { m.set(o, null); return; }
      t.tops = tops.sort((a, b) => a.s - b.s).slice(0, 3).map((x) => ({ ll: x.ll, area: x.area }));
      const fromStops = async (x: There['tops'][number], on: JourneyOptions | null) => {
        const quays = new Map((on ? [...on.list, ...(on.walk ? [on.walk] : [])] : []).flatMap((j) => {
          const q = lastStop(j)?.quay;
          return q && distM(ll(q.pos), x.ll) <= REACH_M ? [[quayKey(q), ll(q.pos)] as const] : [];
        }));
        x.from = new Map();
        for (const [k, pos] of quays) {
          if (isGone()) return;
          const s = cfg.timeFromStop(loaded.get(x.area)!, x.area, pos, to.lngLat);
          if (s != null) x.from.set(k, { s: thereS(s), ride: s });
          await pause();
        }
        x.on = x.from.size ? on : null;
      };
      await Promise.all(t.tops.map((x) => KanteJourney.plans(origin.ll, { lngLat: x.ll }, query).catch(() => null).then((on) => fromStops(x, on))));
      if (isGone()) return;
      t.done = true;
      if (layer && journey.options === o) refreshList();
    })().catch(() => { if (!isGone()) m.set(o, null); });
  }

  function thereRow(trip: JourneyTrip): HTMLElement | null {
    const { dest: to, query, options: o } = trip, d = downs.get(o);
    if (cfg.offSeason(query) || query.mode === 'arr' || (d && (d.on === undefined || downShown.has(o)))) return null;
    const at = downAt(query, nowMs() - 59_999, 0);
    if (!theres.has(o)) planThere(trip, at);
    const t = theres.get(o);
    if (!t?.done) return null;
    let best: { c: Journey; area: string; ride: number; arr: number } | null = null;
    for (const x of t.tops) {
      for (const [k, f] of x.on && x.from ? x.from : []) {
        const got = firstIn(x.on!, at, (c) => { const q = lastStop(c)?.quay; return !!q && quayKey(q) === k && ok(c); });
        const arr = got && rideEnd(got.c) + f.s * 1000;
        if (got && arr && (!best || arr < best.arr)) best = { c: got.c, area: x.area, ride: f.ride, arr };
      }
    }
    const direct = firstIn(o, at, ok);
    if (!best || (direct && direct.arr - best.arr < 60_000)) return null;
    const stop = lastStop(best.c)!, areaId = best.area;
    return optionCard(`${id}-there`, `${cfg.verb} there from ${stopName(stop)}`, () => {
      if (!layer || journey.options !== o) return;
      const pos = ll(stop.quay!.pos);
      if (!showDestinationJourney({ title: stopName(stop), lngLat: pos, own: to })) return;
      thereTrip = { pos, to, origin: journey.origin, query: JSON.stringify(journey.query) };
      start = { title: stopName(stop), ll: pos, area: areaId };
      onJourney({ title: to.title, ll: to.lngLat, area: areaId, trip: thereOn });
    }, ...badges(best.c), `, then about ${fmtMin(best.ride)} ${cfg.byMode} · arrive ${fmtTime(upMin(best.arr))}`, extraText(best.c));
  }

  const tripStart = (t: number, r: R) => Math.floor((t - downS(r.s) * 1000) / 60_000) * 60_000;
  const tripEnd = (t: number, r: R) => upMin(t + thereS(r.s) * 1000);
  const tripSpan = (c: Journey) => {
    const r = options[chosen];
    return !r || !dest?.trip?.() ? null : dest.down ? { start: tripStart(connStart(c), r) } : { end: tripEnd(connEnd(c), r) };
  };
  const tlRow = (t: string, ...main: Node[]) => h('li', `tl-row tl-${id}`, h('span', 'tl-time', h('small', null, t)),
    h('span', `tl-rail ${id}`, Object.assign(h('span', `${id}-ic`), { innerHTML: cfg.icon })), h('div', 'tl-main', ...main));
  function openCard() {
    if (!layer || !dest?.trip?.() || !options.length) return;
    if (!panel?.classList.contains('open')) trigger = document.activeElement;
    document.body.classList.add(OVER);
    render('', !!userLngLat);
    fitRoute();
  }
  function tripEnds({ conn, at, time }: JourneyEnd): HTMLElement[] | null {
    if (!dest?.trip?.() || at !== (dest.down ? 'start' : 'end')) return null;
    const r = options[chosen];
    if (!r) return noWay ? [tlRow('', h('strong', null, `No way ${cfg.byMode} right now`), h('span', 'walk-meta', noWay))] : null;
    const title = `${dest.down ? `${cfg.verb} down` : cfg.verb} to ${dest.title}`, kind = kindOf(r), notes = cfg.endsExtra?.(conn);
    const block = tlRow(fmtMin(r.s), kBtn('walk-sum', `${title}, ${fmtMin(r.s)}, ${kind}. Show the way ${cfg.byMode}`, openCard,
      Object.assign(h('strong', null, title), { translate: false }), h('span', 'walk-meta', kind)), ...(notes ? [h('span', 'walk-meta', notes)] : []), legList(r));
    return dest.down ? [placeRow(tripStart(time, r), downTrip!.origin.label, 'from'), block] : [block, placeRow(tripEnd(time, r), dest.title, 'to')];
  }

  function giveWay(now: boolean) {
    if (gone || ownTrip || !layer?.isOpen() || dest?.trip) return;
    hidePanel();
    if (now) layer.closed(); else gone = true;
  }
  function hidePanel() {
    const was = !!panel?.classList.contains('open'), focus = document.activeElement;
    panel?.classList.remove('open');
    if (was && (!focus || focus === document.body || panel!.contains(focus))) (trigger instanceof HTMLElement && trigger.isConnected ? trigger : map.getCanvas()).focus({ preventScroll: true });
    trigger = null;
    if (padBefore) map.easeTo({ padding: padBefore, duration: 300 });
    padBefore = null;
    document.body.classList.remove(OVER);
    if (dest?.trip?.()) return;
    cands = []; planReq++; dest = start = from = null; options = [];
    setRouteLine();
  }

  function ask(list: AreaInfo[]): boolean {
    for (const a of list) {
      if (loaded.has(a.id) || askedAreas.has(a.id)) continue;
      askedAreas.add(a.id);
      loadArea(a.id).then(() => { if (sig.aborted) return; tried.add(a.id); if (here) { welcome(here); cfg.onAreaLoaded?.(); } });
    }
    return list.every((a) => loaded.has(a.id) || tried.has(a.id));
  }
  function welcome(p: LL) {
    const c = areasAtHere(p), a = c[0];
    if (!a || !ask(c) || welcomed.has(a.id)) return;
    welcomed.add(a.id);
    showToast(`${shortName(a.n)}: ${cfg.welcomeText}`, 5000);
  }
  const tracking = () => ctx.storage.get('track') === '1';
  function record(fix: Fix) {
    if (!tracking()) return;
    const c = areasAtHere(fix.ll, cfg.snapM / 111_195), area = ask(c) && c[0] && loaded.get(c[0].id);
    if (!area) { cfg.track.resetTracker(); return; }
    if (!cfg.track.onFix(area, fix)) return;
    if (deletedNote) deletedNote.hidden = true;
    if (panel?.classList.contains('open')) syncSpeed();
  }

  const api: SportApi<A> = {
    areas: () => areas, loaded, areasAt: areasAtHere, ask,
    redrawAreas: () => { shownIds = ''; showAreasInView(); },
    replan: (fit) => { if (dest) plan(fit); },
    panelOpen: () => !!panel?.classList.contains('open'), syncSpeed, here: () => here,
  };

  layer = ctx.layer(id, { close: hidePanel });
  const onStyle = () => ensure(), onMove = () => { showAreasInView(); };
  map.on('styledata', onStyle); map.on('moveend', onMove);
  const removeTap = addMapTap(tap);
  const onFocus = (e: FocusEvent) => { if (e.target instanceof HTMLInputElement && !panel?.contains(e.target)) document.body.classList.remove(OVER); };
  document.addEventListener('focusin', onFocus);

  ctx.onDispose(() => {
    if (dest?.trip) dropTrip();
    cfg.onDispose?.();
    document.removeEventListener('focusin', onFocus);
    document.body.classList.remove(OVER);
    resizeObs?.disconnect();
    document.body.style.removeProperty(PANEL_VAR);
    viewReq++; planReq++; tripReq = 0;
    map.off('styledata', onStyle); map.off('moveend', onMove); removeTap(); hideToast(startToast);
    loaded.clear(); loading.clear(); askedAreas.clear(); tried.clear();
    if (padBefore) map.setPadding(padBefore);
    trigger = padBefore = null; cands = []; gone = fitPending = false; noWay = '';
    closeCard(); panel?.remove();
    panel = panelBody = mineBtn = deletedNote = layer = dest = start = from = here = null; options = [];
    cfg.track.resetTracker();
    for (const lid of [...layerIds].reverse()) if (map.getLayer(lid)) map.removeLayer(lid);
    for (const sid of [SOURCE, ROUTE_SOURCE]) if (map.getSource(sid)) map.removeSource(sid);
    routeFC = areaFC = EMPTY_FC; shownIds = '';
    downs = new WeakMap(); downShown = new WeakSet(); theres = new WeakMap(); downTrip = thereTrip = null;
  });
  ensure();

  const res = await fetch(atUrl(`${id}/areas.json`), { cache: 'no-cache', signal: sig });
  if (!res.ok) throw new Error(`${id}/areas.json: HTTP ${res.status}`);
  areas = await res.json();
  await cfg.onInit?.(ctx, api);
  if (sig.aborted) return;
  showAreasInView();

  ctx.contribute('place.actions', ({ title, lngLat, where }) => {
    if (!areaAt(lngLat, MARGIN)) return null;
    const b = Object.assign(mk('button', where === 'popup' ? `pl-go ${id}-alt` : 'ps-action'), { type: 'button' });
    if (where === 'card') { b.innerHTML = cfg.icon; b.append(mk('span', null, cfg.placeAction)); } else b.textContent = cfg.placeAction;
    b.addEventListener('click', () => {
      if (where === 'popup') { popup.place = null; platformPopup.remove(); }
      routeTo({ title, ll: lngLat });
      document.body.classList.toggle(OVER, where === 'card' && !!layer);
    });
    return b;
  });
  ctx.contribute('map.press', (p) => {
    const list = areasAtHere(p, MARGIN), targetId = cfg.pressTarget(list, loaded, p);
    if (!targetId) return null;
    if (startHere(list).outside) return [];
    const end: End = { title: 'Dropped pin', ll: p, area: targetId };
    return [{ label: cfg.pressFrom, pin: 'from', run: () => startAt(end) }, { label: cfg.pressTo, pin: 'to', run: () => routeTo(end) }];
  });
  ctx.contribute('journey.optionRows', downRow);
  ctx.contribute('journey.optionRows', thereRow);
  ctx.contribute('journey.ends', tripEnds);
  ctx.contribute('journey.span', tripSpan);
  ctx.contribute('journey.changed', () => { tripGone(); });
  ctx.contribute('journey.started', () => giveWay(!planLayer.isOpen()));
  ctx.onDispose(LAYERS.onChange(() => {
    const top = LAYERS.top();
    if (gone && top === id) { gone = false; layer?.closed(); } else if (top === 'hikes' || top === 'places' || top === otherId) giveWay(false);
  }));
  ctx.contribute('journey.planned', ({ req }) => {
    if (req !== tripReq) return;
    tripReq = 0;
    requestAnimationFrame(() => { if (panel?.classList.contains('open')) fitRoute(); });
  });
  ctx.contribute('position', (fix) => {
    here = fix.ll; ask(areasAtHere(fix.ll, MARGIN)); welcome(fix.ll); record(fix); cfg.onPosition?.(fix.ll);
    if (panel?.classList.contains('open') && !from && cands.length) queueMicrotask(() => {
      const you = userLngLat;
      if (!from && you && cands.some((a) => inBox(you, a.b, MARGIN))) plan(false);
    });
  });

  const tr = cfg.track;
  const trackRow = switchRow({ id: tr.id, title: tr.title, note: tr.note, icon: { path: 'M4 17a8 8 0 1 1 16 0M12 17l4-5', color: 'var(--navy)' } });
  const trackInput = trackRow.querySelector('input')!;
  const status = deletedNote = attrs(Object.assign(mk('p', 'set-foot'), { hidden: true }), { role: 'status' });
  trackInput.addEventListener('change', () => {
    tr.resetTracker();
    if (!trackInput.checked) { ctx.storage.remove('track'); return; }
    const saved = ctx.storage.set('track', '1');
    trackInput.checked = saved; status.hidden = saved;
    if (!saved) status.textContent = 'Could not save the setting: this browser keeps nothing for the page.';
  });
  const del = Object.assign(mk('button', 'set-reset set-line', tr.delLabel), { type: 'button' }), stats = mk('div');
  const renderStats = () => {
    tr.onRefresh();
    const has = tr.hasHistory();
    if (has && status.textContent === tr.delDone) status.hidden = true;
    trackInput.checked = tracking(); del.hidden = !has;
    const table = tr.renderTable(), pace = tr.paceNote();
    stats.replaceChildren(...(table ? [table] : []), ...(pace ? [mk('p', 'set-foot', pace)] : []));
  };
  del.addEventListener('click', () => {
    if (!window.confirm(tr.delConfirm)) return;
    tr.onDelete();
    if (document.activeElement === del) trackInput.focus();
    status.hidden = false; status.textContent = tr.delDone;
    renderStats();
    if (panel?.classList.contains('open')) plan(false);
  });
  const part = section({ title: tr.sectionTitle, rows: [trackRow, del], notes: ['Turning it off keeps what was measured. Removed and added back, the add-on tracks again: turn it off first.'] });
  part.querySelector('.set-group')!.after(stats);
  part.append(status);
  ctx.contribute('settings.parts', { where: tr.where, element: part, render: renderStats });
}
