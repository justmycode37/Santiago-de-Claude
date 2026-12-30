import { loadRules, rulesNow } from '../rules.ts';
import { map } from '../app/map.ts';
import { publicMap } from '../app/search-map.ts';
import { addMapTap, platformPopup } from '../app/platforms.ts';
import {
  journey,
  popup,
  sameOrigin,
  searchState,
  type JourneyDest,
  type JourneyOrigin,
  type JourneyVia,
} from '../app/state.ts';
import { startJourney } from '../app/pill.ts';
import {
  connBroken,
  connEnd,
  connStart,
  placeRow,
  queueSheet,
  refreshList,
  rideCancelled,
} from '../app/sheet-content.ts';
import { chainIcon, h, kBadge, kBtn, kIcon, kSaid, nameSpan } from '../app/sheet.ts';
import { fmtTime, liveMs, stopName } from '../app/journey-steps.ts';
import { sameEnds, showDestinationJourney } from '../app/trip-ends.ts';
import { KanteJourney, type Journey, type JourneyOptions } from '../engine-journey.ts';
import { AlertKind, WalkKind, ll, type StopCall } from '../kante-api.ts';
import { nowMs } from '../now.ts';
import { publicPoint, publicRoute } from '../public-points.ts';
import { hereLately, onceHere } from '../app/location.ts';
import { overDraped } from '../app/terrain.ts';
import {
  AREAS13,
  areaSigns13,
  placeProps13,
  sportLayers13,
  sportStrength,
  type SportOver,
} from '../app/map13-sport.ts';
import { lookIs13 } from '../shell/look.ts';
import { currentTheme } from '../theme.ts';
import { mk } from '../dom.ts';
import { hideToast, showToast } from '../toast.ts';
import { attrs, dropMap, mapOn, section, switchRow, type ExtensionContext } from './host.ts';
import { fromSwiss, swissDate, swissDayLabel, swissHm } from '../swiss-time.ts';
import type { JourneyEnd, JourneyTrip } from './slots.ts';
import { LAYERS, type Layer } from '../layers.ts';
import { LoadError } from '../lazy.ts';
import { planLayer } from '../app/journey-nav.ts';
import { viasKept, viasOf } from '../shared-journey.ts';
import type { Fix } from '../gps-filter.ts';
import {
  askedAt,
  distM,
  downAt,
  inBox,
  lastStop,
  loadedThere,
  pickArea,
  quayKey,
  REACH_M,
  startOn,
  upMin,
  valleyStop,
  viaOnLifts,
  viaPastStop,
  viaToTop,
  type Box,
  type LngLat as LL,
} from './sport-core.ts';

export type AreaInfo = { id: string; n: string; b: Box };
export type Said = (string | { asIs: string })[];
export type End = { title: string; ll: LL; area?: string; down?: boolean; trip?: () => boolean; said?: Said };
export type SportSpeed = { kmh: number; climb: number };
export interface BaseArea {
  n: string;
  b: Box;
  lifts: { n?: string; k: string; c: LL[] }[];
  places: { n: string; k: string; c: LL }[];
}
export interface BaseLeg {
  kind: string;
  name: string;
  what?: string;
  m: number;
  s: number;
  c: LL[];
}
export interface BaseRoute {
  s: number;
  m: number;
  legs: BaseLeg[];
  hardest: string | number;
}
type PaintProp = 'line-opacity' | 'circle-opacity' | 'circle-stroke-opacity' | 'text-opacity';
export interface SportApi<A extends BaseArea> {
  areas: () => AreaInfo[];
  loaded: Map<string, A>;
  load: (id: string) => Promise<A | null>;
  areasAt: (p: LL, m?: number) => AreaInfo[];
  ask: (list: AreaInfo[]) => boolean;
  redrawAreas: () => void;
  replan: (fit: boolean) => void;
  panelOpen: () => boolean;
  syncSpeed: () => void;
  clearMine: () => void;
  here: () => LL | null;
}
export interface SportConfig<A extends BaseArea, R extends BaseRoute> {
  id: 'ski' | 'mtb';
  icon: string;
  snapM: number;
  liftNames: Record<string, string>;
  mainLayersIds: string[];
  dimLines: readonly (readonly [string, number])[];
  dimOverride?: (
    id: string,
    prop: PaintProp,
    k: number,
  ) => maplibregl.DataDrivenPropertyValueSpecification<number> | undefined;
  layers: (dark: boolean) => maplibregl.LayerSpecification[];
  mainFeatures: (area: A) => GeoJSON.Feature[];
  liftClosed?: (id: string, i: number) => boolean;
  placeProps?: (p: A['places'][number]) => Record<string, unknown>;
  routeLegD: (l: BaseLeg) => string | number;
  areasAt: (list: AreaInfo[], loaded: Map<string, A>, p: LL, m: number) => AreaInfo[];
  placeKind: (p: A['places'][number]) => string;
  liftExtra?: (id: string, area: A, i: number) => HTMLElement[];
  pressTarget: (list: AreaInfo[], loaded: Map<string, A>, p: LL) => string | null;
  beforePlan?: (near: AreaInfo[], begin: LL | null) => Promise<void>;
  noRoutePrefix: () => string;
  routeOptions: (area: A, from: LL, to: LL, down: boolean, id: string, sp: SportSpeed) => R[];
  hardestDot: (r: R) => string;
  hardestLabel: (r: R) => string;
  summary?: (r: R) => string;
  describeMain: (l: BaseLeg) => { what: string; dot: string; meta: string };
  stepsExtra?: () => HTMLElement | null;
  emptyExtra?: () => HTMLElement | null;
  presets: { kmh: number; climb?: number; name: string; title?: string }[];
  defaultSpeed: { kmh: number; climb?: number };
  maxKmh: number;
  measured: () => { kmh: number; climb?: number; label: string } | null;
  offSeason: (q: JourneyTrip['query']) => boolean;
  openAt?: (ms: number) => boolean;
  closedNote?: () => HTMLElement | null;
  journeyOk?: (c: Journey) => boolean;
  rowExtra?: (c: Journey) => string;
  endsExtra?: (c: Journey) => string;
  thereStations: (
    c: AreaInfo[],
    loaded: Map<string, A>,
    destLL: LL,
    gone: () => boolean,
    pause: () => Promise<unknown>,
    sp: SportSpeed,
  ) => Promise<{ ll: LL; area: string; s: number }[]>;
  timeFromStop: (area: A, id: string, from: LL, to: LL, sp: SportSpeed) => number | null;
  track: {
    title: string;
    note: string;
    delConfirm: string;
    sectionTitle: string;
    onFix: (area: A, fix: Fix) => boolean;
    resetTracker: () => void;
    renderTable: () => HTMLElement | null;
    paceNote: () => string | null;
    hasHistory: () => boolean;
    onDelete: () => void;
    onRefresh: () => void;
  };
  onViewAreas?: (ids: string[]) => void;
  onPosition?: (p: LL) => void;
  onAreaLoaded?: () => void;
  onInit?: (ctx: ExtensionContext, api: SportApi<A>) => Promise<void> | void;
  onDispose?: () => void;
}
export const MARGIN = REACH_M / 111_195;
export const CLOSE_ICON =
  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" ' +
  'stroke-linecap="round" aria-hidden="true"><path d="M6.5 6.5l11 11M17.5 6.5l-11 11"/></svg>';
export const atUrl = (file: string) => new URL(file, document.baseURI).href;
export const shortName = (n: string) => n.split('/')[0].trim();
export const zoomW = (z0: number, v0: number, z1: number, v1: number): maplibregl.ExpressionSpecification => [
  'interpolate',
  ['linear'],
  ['zoom'],
  z0,
  v0,
  z1,
  v1,
];
export const fmtMin = (s: number) =>
  ((m) => (m < 60 ? `${m} min` : `${Math.floor(m / 60)} h ${m % 60} min`))(Math.max(1, Math.round(s / 60)));
export const statsCell = (pair: [string, string] | null) =>
  h('td', null, pair ? pair[0] : '–', pair && mk('small', null, pair[1]));
const sound = (c: Journey) =>
  !rideCancelled(c) &&
  !connBroken(c) &&
  !(c.alerts || []).some((a) => a.kind === AlertKind.MISSED_CONNECTION || a.kind === AlertKind.CANCELLED);
export function firstIn(on: JourneyOptions, at: number, ok: (c: Journey) => boolean = () => true) {
  const rows = on.walk ? [...on.list, on.walk] : on.list;
  const journeys = rows.map((c) => ({
    departure: c.t0,
    arrival: connEnd(c),
    walk: c === on.walk ? c.t1 - c.t0 : undefined,
    eligible: sound(c) && ok(c),
  }));
  const best = rulesNow()!<{ index: number; arrival: number } | null>('trails', { first: { at, journeys } });
  return best && { c: rows[best.index], arr: best.arrival };
}
export function badges(c: Journey): (string | Node)[] {
  const b = c.parts.flatMap((p) => (p.type === 'ride' ? [kBadge(p.line, null, chainIcon(p.line))] : []));
  return b.length ? b : ['on foot'];
}
export function rideEnd(c: Journey) {
  const tail = c.parts.slice(c.parts.findLastIndex((p) => p.type === 'ride') + 1),
    t = liveMs(lastStop(c), 'arr');
  return t == null || tail.some((p) => p.type === 'walk' && p.kind === WalkKind.TO_VIA)
    ? connEnd(c)
    : t + tail.reduce((s, p) => s + (p.type === 'walk' ? p.waitS || 0 : 0), 0) * 1000;
}
const said = (e: End): Said => e.said ?? [{ asIs: e.title }];
const saidNodes = (e: End) =>
  said(e).flatMap((p, k) => [...(k ? [' '] : []), typeof p === 'string' ? p : nameSpan(p.asIs)]);
export function liftTopEnd(id: string, liftNames: Record<string, string>, l: { n?: string; k: string }, top: LL): End {
  const kind = liftNames[l.k] || 'Lift';
  return {
    title: `${l.n || kind}, top`,
    ll: top,
    area: id,
    said: l.n ? [{ asIs: `${l.n},` }, 'top'] : [`${kind}, top`],
  };
}
export const startWords = (end: End, sport: 'ski' | 'mtb'): Said => [
  'Start:',
  ...said(end).map((p, k, all) => (k < all.length - 1 ? p : typeof p === 'string' ? `${p}.` : { asIs: `${p.asIs}.` })),
  sport === 'ski'
    ? 'Now tap a restaurant or a lift, or hold a spot on the slopes.'
    : 'Now tap a place or a lift, or hold a spot near a trail.',
];
export function buildSportLayers(
  id: string,
  dark: boolean,
  lineColor: maplibregl.ExpressionSpecification,
  placeColor: string | maplibregl.ExpressionSpecification,
  underLayers: maplibregl.LayerSpecification[],
  liftOpacity?: maplibregl.DataDrivenPropertyValueSpecification<number>,
): maplibregl.LayerSpecification[] {
  const ink = dark ? '#d1d1d6' : '#2c2c2e',
    halo = dark ? '#1c1c1e' : '#ffffff',
    rs = `${id}-route`,
    cap = { 'line-cap': 'round', 'line-join': 'round' };
  const txt = { 'text-font': ['Frutiger Neue Regular'], 'text-size': 11, 'text-field': ['get', 'n'] };
  const tPaint = { 'text-color': ink, 'text-halo-color': halo, 'text-halo-width': 1.4 },
    sel = (op: string) => ['all', ['get', 'sel'], [op, ['get', 'kind'], 'lift']];
  const eq = (k: string, v: string) => ['==', ['get', k], v];
  const specs: [string, string, string, unknown, unknown, Record<string, unknown>?][] = [
    [
      'lifts',
      'line',
      id,
      eq('t', 'l'),
      {
        'line-color': ink,
        'line-width': zoomW(10, 0.8, 15, 2),
        ...(liftOpacity ? { 'line-opacity': liftOpacity } : {}),
      },
      { minzoom: 10 },
    ],
    [
      'route-other',
      'line',
      rs,
      ['!', ['get', 'sel']],
      { 'line-color': dark ? '#8e8e93' : '#9a9aa0', 'line-opacity': 0.8, 'line-width': zoomW(10, 4, 15, 8) },
      { layout: cap },
    ],
    [
      'route-halo',
      'line',
      rs,
      ['get', 'sel'],
      { 'line-color': dark ? '#0B0D10' : '#FFFFFF', 'line-width': zoomW(10, 5.5, 15, 10) },
      { layout: cap },
    ],
    [
      'route',
      'line',
      rs,
      sel('!='),
      { 'line-color': ['match', ['get', 'kind'], 'walk', '#8e8e93', lineColor], 'line-width': zoomW(10, 2.5, 15, 5) },
      { layout: cap },
    ],
    [
      'route-lift',
      'line',
      rs,
      sel('=='),
      { 'line-color': ink, 'line-dasharray': [1.5, 1], 'line-width': zoomW(10, 2.5, 15, 5) },
    ],
    [
      'places',
      'circle',
      id,
      eq('t', 'h'),
      {
        'circle-radius': zoomW(12, 4, 16, 7),
        'circle-color': placeColor,
        'circle-stroke-color': halo,
        'circle-stroke-width': 2,
      },
      { minzoom: 12 },
    ],
    [
      'route-end',
      'circle',
      rs,
      eq('kind', 'end'),
      {
        'circle-radius': zoomW(10, 5, 16, 8),
        'circle-color': dark ? '#F2F3F5' : '#14161A',
        'circle-stroke-color': halo,
        'circle-stroke-width': 2.5,
      },
    ],
    [
      'line-names',
      'symbol',
      id,
      ['!=', ['get', 't'], 'h'],
      tPaint,
      { minzoom: 14, layout: { ...txt, 'symbol-placement': 'line' } },
    ],
    [
      'place-names',
      'symbol',
      id,
      eq('t', 'h'),
      tPaint,
      { minzoom: 14, layout: { ...txt, 'text-anchor': 'top', 'text-offset': [0, 0.9], 'text-optional': true } },
    ],
  ];
  return [
    ...underLayers,
    ...specs.map(
      ([k, type, source, filter, paint, extra]) =>
        ({ id: `${id}-${k}`, type, source, filter, paint, ...extra }) as maplibregl.LayerSpecification,
    ),
  ];
}
export function sportStatsTable(
  cls: string,
  caption: string,
  days: string[],
  build: (last: string, addRow: (dot: string, name: string, a: HTMLElement, b: HTMLElement) => void) => void,
): HTMLElement | null {
  if (!days.length) return null;
  const last = days.at(-1)!,
    th = (t: string) => Object.assign(mk('th', null, t), { scope: 'col' });
  const table = h(
    'table',
    cls,
    mk('caption', null, caption),
    h('tr', null, mk('td'), th(swissDayLabel(fromSwiss(last, '12:00'), Date.now())), th('All days')),
  );
  build(last, (dot, name, a, b) =>
    table.append(h('tr', null, Object.assign(h('th', null, mk('span', dot), name), { scope: 'row' }), a, b)),
  );
  return table;
}
const fc = (features: GeoJSON.Feature[]): GeoJSON.FeatureCollection => ({ type: 'FeatureCollection', features }),
  EMPTY_FC = fc([]);
const feat = (geometry: GeoJSON.Geometry, properties: GeoJSON.GeoJsonProperties): GeoJSON.Feature => ({
  type: 'Feature',
  geometry,
  properties,
});
const radioGroup = (cls: string, label: string, btns: HTMLElement[], pickAt: (i: number, el: HTMLElement) => void) => {
  const g = attrs(h('div', cls, ...btns), { role: 'radiogroup', 'aria-label': label });
  g.addEventListener('keydown', (e) => {
    const step = ({ ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 } as Record<string, number>)[e.key];
    if (!step) return;
    e.preventDefault();
    const n = g.children.length,
      i = ([...g.children].findIndex((x) => x.getAttribute('aria-checked') === 'true') + step + n) % n;
    pickAt(i, g.children[i] as HTMLElement);
  });
  return g;
};
export async function activateSportArea<A extends BaseArea, R extends BaseRoute>(
  ctx: ExtensionContext,
  cfg: SportConfig<A, R>,
): Promise<void> {
  await loadRules();
  if (ctx.signal.aborted) return;
  const { id } = cfg,
    ski = id === 'ski',
    sig = ctx.signal,
    sto = ctx.storage,
    otherId = ski ? 'mtb' : 'ski',
    noun = ski ? 'ski' : 'bike',
    capNoun = ski ? 'Ski' : 'Bike';
  const verb = ski ? 'Ski' : 'Ride',
    byMode = ski ? 'on skis' : 'by bike',
    mainKind = ski ? 'piste' : 'trail',
    goHere = `${verb} here`,
    bodyCls = document.body.classList;
  const spot = ski ? 'a restaurant' : 'a place',
    onSpot = ski ? 'on the slopes' : 'near a trail',
    onItsSpot = ski ? 'on its slopes' : 'near its trails';
  const routeLabel = `${capNoun} route`,
    ROUTE_SRC = `${id}-route`,
    OVER = `${id}-over-sheet`,
    PANEL_VAR = `--${id}-panel-h`,
    underRoute = [...cfg.mainLayersIds, `${id}-lifts`];
  const layerIds = [
      ...underRoute,
      ...[
        'route-other',
        'route-halo',
        'route',
        'route-lift',
        'places',
        'route-end',
        'line-names',
        'place-names',
        'area-signs',
      ].map((k) => `${id}-${k}`),
    ],
    AREAS = `${id}-areas`;
  const dimLayers: (readonly [string, readonly PaintProp[], number])[] = [
    ...cfg.dimLines.map(([lid, o]) => [lid, ['line-opacity'] as const, o] as const),
    [`${id}-lifts`, ['line-opacity'], 1],
    [`${id}-places`, ['circle-opacity', 'circle-stroke-opacity'], 1],
    [`${id}-line-names`, ['text-opacity'], 1],
    [`${id}-place-names`, ['text-opacity'], 1],
  ];
  type Down = { valley: End; s: number; ride: number; on?: JourneyOptions | null };
  type ThereFrom = { s: number; ride: number; stop: StopCall; on?: JourneyOptions };
  type ThereTop = {
    ll: LL;
    area: string;
    on?: JourneyOptions | null;
    from?: Map<string, ThereFrom>;
    stayS?: number;
    dropped?: boolean;
  };
  type There = { tops: ThereTop[]; done?: boolean };
  let areas: AreaInfo[] = [];
  const loaded = new Map<string, A>(),
    loading = new Map<string, Promise<A | null>>(),
    welcomed = new Set<string>();
  const freshState = () => ({
    shownIds: '',
    viewReq: 0,
    planReq: 0,
    fitPending: false,
    noWay: null as [string, End?] | null,
    gone: false,
    ownTrip: false,
    tripReq: 0,
    startToast: 0,
    areaFC: EMPTY_FC,
    routeFC: EMPTY_FC,
    options: [] as R[],
    chosen: 0,
    speedPick: null as { kmh: string; climb: string } | null,
    from: null as End | null,
    dest: null as End | null,
    start: null as End | null,
    here: null as LL | null,
    cands: [] as AreaInfo[],
    panel: null as HTMLElement | null,
    panelBody: null as HTMLElement | null,
    layer: null as Layer | null,
    card: null as HTMLElement | null,
    mineBtn: null as HTMLButtonElement | null,
    deletedNote: null as HTMLElement | null,
    resizeObs: null as ResizeObserver | null,
    trigger: null as Element | null,
    padBefore: null as maplibregl.PaddingOptions | null,
    downs: new WeakMap<JourneyOptions, Down | null>(),
    downShown: new WeakSet<JourneyOptions>(),
    theres: new WeakMap<JourneyOptions, There | null>(),
    downTrip: null as {
      valley: End;
      from: number;
      s: number;
      origin: JourneyOrigin;
      to: JourneyDest;
      query: string;
      on: JourneyVia | null;
    } | null,
    thereTrip: null as {
      pos: LL;
      to: JourneyDest;
      origin: JourneyOrigin | null;
      query: string;
      on: JourneyVia | null;
    } | null,
  });
  let s = freshState();
  const setSrc = (name: string, data: GeoJSON.FeatureCollection) =>
    (map.getSource(name) as maplibregl.GeoJSONSource | undefined)?.setData(data);
  const savedSpeed = () => s.speedPick ?? { kmh: sto.get('kmh') ?? '', climb: sto.get('climb') ?? '' };
  const curSpeed = (): SportSpeed => {
    const raw = savedSpeed(),
      m = raw.kmh === 'mine' ? cfg.measured() : null,
      kmh = Number(raw.kmh),
      climb = Number(raw.climb);
    return m
      ? { kmh: m.kmh, climb: m.climb ?? cfg.defaultSpeed.climb ?? 0 }
      : {
          kmh: kmh >= 5 && kmh <= cfg.maxKmh ? kmh : cfg.defaultSpeed.kmh,
          climb: climb >= 100 && climb <= 2000 ? climb : (cfg.defaultSpeed.climb ?? 0),
        };
  };
  const selectPreset = (kmh: string, climb?: string) => {
    const ok = sto.set('kmh', kmh) && (climb !== undefined ? sto.set('climb', climb) : true);
    if (ok && climb === undefined && cfg.defaultSpeed.climb !== undefined) sto.remove('climb');
    s.speedPick = ok ? null : { kmh, climb: climb ?? '' };
  };
  const clearMine = () => {
    if (s.speedPick?.kmh === 'mine') s.speedPick = null;
  };
  const isOpen = () => !!s.panel?.classList.contains('open'),
    onTop = () => !!s.layer && LAYERS.top() === s.layer.kind;
  const areasAtHere = (p: LL, m = 0) => cfg.areasAt(areas, loaded, p, m),
    nearAreas = (p: LL) => areasAtHere(p, MARGIN);
  // An area file depends on one point. A station ID on a shared link cannot vouch for its coordinates.
  const catalogPoint = (p: LL) => publicRoute(p, p);
  const areasFor = (end: End) => {
    const list = nearAreas(end.ll),
      tapped = end.area ? areas.find((a) => a.id === end.area) : undefined;
    return tapped && !list.includes(tapped) ? [tapped, ...list] : list;
  };
  const sameQ = (q: string) => JSON.stringify(journey.query) === q;
  const viaKept = (was: JourneyVia | null) => viasKept(journey.via, was);
  const downOn = () =>
    !!s.downTrip &&
    journey.dest === s.downTrip.to &&
    journey.origin?.ll === s.downTrip.valley.ll &&
    sameQ(s.downTrip.query) &&
    viaKept(s.downTrip.on);
  const thereOn = () =>
    !!s.thereTrip &&
    journey.dest?.lngLat === s.thereTrip.pos &&
    sameQ(s.thereTrip.query) &&
    sameOrigin(journey.origin, s.thereTrip.origin) &&
    viaKept(s.thereTrip.on);
  const buffered = (seconds: number, down: boolean) =>
    rulesNow()!<number>('trails', { buffer: { seconds, ski, down } });
  const downS = (sec: number) => buffered(sec, true),
    thereS = (sec: number) => buffered(sec, false);
  const optDot = (r: R) =>
    r.legs.some((l) => l.kind === mainKind)
      ? cfg.hardestDot(r)
      : r.legs.some((l) => l.kind === 'lift')
        ? 'lift'
        : 'walk';
  const kindOf = (r: R) => {
    const lifts = r.legs.filter((l) => l.kind === 'lift').length,
      main = r.legs.some((l) => l.kind === mainKind);
    return `${main ? cfg.hardestLabel(r) : lifts ? 'By lift' : 'On foot'}${lifts && main ? ` · ${lifts} lift${lifts > 1 ? 's' : ''}` : ''}`;
  };
  const legList = (r: R) =>
    h(
      'ol',
      `${id}-legs`,
      ...r.legs
        .filter((x) => x.kind !== 'walk' || x.m >= 100)
        .map((l) => {
          const { what, dot, meta } =
            l.kind === 'lift'
              ? { what: cfg.liftNames[l.what || ''] || 'Lift', dot: 'lift', meta: fmtMin(l.s) }
              : l.kind === 'walk'
                ? { what: 'On foot', dot: 'walk', meta: fmtMin(l.s) }
                : cfg.describeMain(l);
          const step = Object.assign(mk('span', `${id}-step`, l.name || what), { translate: !l.name });
          return Object.assign(h('li', null, mk('span', `${id}-dot ${dot}`), step, mk('small', null, meta)), {
            title: what,
          });
        }),
    );
  const featuresOf = (aid: string, a: A): GeoJSON.Feature[] => [
    ...cfg.mainFeatures(a),
    ...a.lifts.map((l, i) =>
      feat(
        { type: 'LineString', coordinates: l.c },
        { t: 'l', a: aid, i, n: l.n || '', ...(cfg.liftClosed ? { x: cfg.liftClosed(aid, i) } : {}) },
      ),
    ),
    ...a.places.map((p, i) =>
      feat(
        { type: 'Point', coordinates: p.c },
        { t: 'h', a: aid, i, n: p.n, ...(look13 ? placeProps13(p.k) : cfg.placeProps?.(p) || {}) },
      ),
    ),
  ];
  const loadArea = (areaId: string): Promise<A | null> =>
    loaded.has(areaId)
      ? Promise.resolve(loaded.get(areaId)!)
      : (loading.get(areaId) ??
        (() => {
          const p = fetch(atUrl(`${id}/${areaId}.json`), { cache: 'no-cache', signal: sig })
            .then((r) => (r.ok ? r.json() : null))
            .then(
              (a: A | null) => (!sig.aborted && a ? (loaded.set(areaId, a), a) : null),
              () => null,
            )
            .finally(() => {
              if (loading.get(areaId) === p) loading.delete(areaId);
              if (s.here && !sig.aborted && loaded.has(areaId)) {
                welcome(s.here);
                cfg.onAreaLoaded?.();
              }
            });
          return loading.set(areaId, p).get(areaId)!;
        })());
  async function showAreasInView(selected?: string) {
    const req = ++s.viewReq;
    if (map.getZoom() < 9.5) return;
    const v = map.getBounds(),
      box: Box = [v.getWest(), v.getSouth(), v.getEast(), v.getNorth()];
    const ids = areas
      .filter((a) => a.b[0] < box[2] && a.b[2] > box[0] && a.b[1] < box[3] && a.b[3] > box[1])
      .map((a) => a.id);
    // A sign or Explore selects one public area. A GPS or trip fit may only redisplay loaded areas.
    const requested = publicMap() ? ids : ids.filter((x) => x === selected);
    await Promise.all(requested.map(loadArea));
    if (req !== s.viewReq || sig.aborted) return;
    const have = ids.filter((x) => loaded.has(x));
    cfg.onViewAreas?.(requested.filter((x) => loaded.has(x)));
    if (have.join() === s.shownIds) return;
    Object.assign(s, { shownIds: have.join(), areaFC: fc(have.flatMap((x) => featuresOf(x, loaded.get(x)!))) });
    setSrc(id, s.areaFC);
  }
  const look13 = lookIs13();
  let strong = '';
  /** What lies over the add-on's map in the new look, and whether its own sheet is open. */
  const over13 = (): SportOver =>
      s.routeFC.features.length ? 'way' : bodyCls.contains('journey-mode') ? 'journey' : 'nothing',
    now13 = () => `${over13()} ${isOpen()}`;
  const step13 = () => {
    if (look13 && strong !== now13()) dim();
  };
  let signsAt = NaN,
    signsFC = fc([]);
  /** The new look's signs of whole areas, from afar. */
  const signs13 = () => {
    const z = map.getZoom(),
      step = Math.floor(z * 2);
    if (!look13 || step === signsAt || z < AREAS13.from - 0.5 || z >= AREAS13.to) return;
    signsFC = fc(
      areaSigns13(areas, z).map(({ area, at }, o) =>
        feat({ type: 'Point', coordinates: at }, { a: area.id, n: shortName(area.n), o }),
      ),
    );
    signsAt = areas.length ? step : NaN;
    setSrc(AREAS, signsFC);
  };
  const dim = () => {
    if (look13) {
      strong = now13();
      for (const [lid, p, v] of sportStrength(id, over13(), isOpen()))
        if (map.getLayer(lid)) map.setPaintProperty(lid, p as PaintProp, v as number);
      return;
    }
    const k = s.routeFC.features.length ? 0.25 : 1;
    for (const [lid, props, o] of dimLayers)
      if (map.getLayer(lid)) for (const p of props) map.setPaintProperty(lid, p, cfg.dimOverride?.(lid, p, k) ?? k * o);
  };
  function ensure() {
    try {
      if (!map.getSource('route')) return;
      for (const [src, data] of [
        [id, s.areaFC],
        [ROUTE_SRC, s.routeFC],
      ] as const)
        if (!map.getSource(src)) map.addSource(src, { type: 'geojson', data });
      if (look13 && !map.getSource(AREAS)) map.addSource(AREAS, { type: 'geojson', data: signsFC });
      if (map.getLayer(layerIds[0])) return;
      const route = map.getLayersOrder().find((x) => x.startsWith('route-')),
        before = overDraped(...layerIds);
      for (const l of look13
        ? sportLayers13(id, cfg.layers(currentTheme() === 'dark'), currentTheme() === 'dark')
        : cfg.layers(currentTheme() === 'dark'))
        map.addLayer(l, l.id === layerIds.at(-1) ? undefined : underRoute.includes(l.id) && route ? route : before); // (the areas' signs are on top: names make room for them)
      dim();
    } catch {
      /* style loading */
    }
  }
  function setRouteLine() {
    s.routeFC = fc([
      ...s.options.flatMap((r, o) =>
        r.legs.map((l) =>
          feat({ type: 'LineString', coordinates: l.c }, { sel: o === s.chosen, kind: l.kind, d: cfg.routeLegD(l) }),
        ),
      ),
      ...(s.options.length && s.dest
        ? [feat({ type: 'Point', coordinates: s.dest.ll }, { kind: 'end', sel: false })]
        : []),
    ]);
    setSrc(ROUTE_SRC, s.routeFC);
    dim();
    queueSheet();
  }
  const pxToLine = (p: maplibregl.Point, c: LL[]) =>
    c.slice(1).reduce((best, q, idx) => {
      const a = map.project(c[idx]),
        b = map.project(q),
        dx = b.x - a.x,
        dy = b.y - a.y,
        len = dx * dx + dy * dy;
      const t = len ? Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len)) : 0;
      return Math.min(best, Math.hypot(p.x - a.x - t * dx, p.y - a.y - t * dy));
    }, Infinity);
  const closeCard = () => {
    if (s.card && platformPopup.getElement()?.contains(s.card)) platformPopup.remove();
    s.card = null;
  };
  const showCard = (pos: LL, title: string, sub: (string | Node)[], items: HTMLElement[], named = true) => {
    const b = named ? Object.assign(mk('b', null, title), { translate: false }) : h('b', null, mk('span', null, title));
    s.card = h('div', 'pl-body', h('div', 'pf-head', h('div', 'pf-name', b, h('small', null, ...sub))), ...items);
    [popup.req, popup.place] = [popup.req + 1, null];
    platformPopup.setLngLat(pos).setDOMContent(s.card).addTo(map);
  };
  const cardBtn = (text: string, primary: boolean, fn: () => void) =>
    kBtn(
      primary ? 'pl-go' : `pl-go ${id}-alt`,
      null,
      () => {
        closeCard();
        fn();
      },
      text,
    );
  const startHere = (list: AreaInfo[]) =>
    startOn(
      list,
      s.dest?.trip ? null : (s.start?.ll ?? null),
      searchState.tripStart?.lngLat ?? null,
      hereLately(),
      MARGIN,
    );
  const goButton = (text: string, end: End) =>
    startHere(areasFor(end)).on
      ? cardBtn(text, true, () => routeTo(end))
      : cardBtn('Go there', true, () => showDestinationJourney({ title: end.title, lngLat: end.ll }));
  function tap(p: maplibregl.Point) {
    let best: { d: number; open: () => void } | null = null;
    const take = (d: number, lim: number, open: () => void) => {
      if (d <= lim && (!best || d < best.d)) best = { d, open };
    };
    const toLegs = (r: R) => Math.min(...r.legs.map((l) => pxToLine(p, l.c))),
      picked = s.options[s.chosen] ? toLegs(s.options[s.chosen]) : Infinity;
    s.options.forEach((r, o) => {
      if (o !== s.chosen && toLegs(r) + 2 < picked) take(toLegs(r) + 2, 12, () => choose(o));
    });
    const layersShown = [`${id}-places`, `${id}-lifts`].filter((x) => map.getLayer(x));
    for (const f of layersShown.length
      ? map.queryRenderedFeatures(
          [
            [p.x - 16, p.y - 16],
            [p.x + 16, p.y + 16],
          ],
          { layers: layersShown },
        )
      : []) {
      const areaId = f.properties.a as string,
        a = loaded.get(areaId),
        i = f.properties.i as number;
      if (!a) continue;
      const isPlace = f.properties.t === 'h',
        d = isPlace ? map.project(a.places[i].c).dist(p) : pxToLine(p, a.lifts[i].c) + (isOpen() ? 3.5 : 4);
      take(d, 16, () => {
        if (isPlace) {
          const pl = a.places[i],
            end: End = { title: pl.n, ll: publicPoint(pl.c), area: areaId };
          return showCard(
            pl.c,
            pl.n,
            [`${cfg.placeKind(pl)} · `, nameSpan(shortName(a.n))],
            [goButton(goHere, end), cardBtn('Start here', false, () => startAt(end))],
          );
        }
        const l = a.lifts[i],
          kind = cfg.liftNames[l.k] || 'Lift',
          name = l.n || kind;
        showCard(
          map.unproject(p).toArray() as LL,
          name,
          [l.n ? `${kind} · ` : '', nameSpan(shortName(a.n))],
          [
            ...(cfg.liftExtra?.(areaId, a, i) || []),
            goButton(`${verb} to this lift`, { title: name, ll: publicPoint(l.c[0]), area: areaId }),
            cardBtn('Start at its top', false, () =>
              startAt(liftTopEnd(areaId, cfg.liftNames, l, publicPoint(l.c.at(-1)!))),
            ),
          ],
          !!l.n,
        );
      });
    }
    const [sign] =
      look13 && over13() !== 'way' && map.getLayer(`${id}-area-signs`)
        ? map.queryRenderedFeatures(
            [
              [p.x - 8, p.y - 8],
              [p.x + 8, p.y + 8],
            ],
            { layers: [`${id}-area-signs`] },
          )
        : [];
    const area = sign && areas.find((a) => a.id === sign.properties.a);
    if (area)
      take(Math.min(16, map.project((sign.geometry as GeoJSON.Point).coordinates as LL).dist(p)), 16, () => {
        const [w, so, e, n] = area.b;
        map.fitBounds(
          [
            [w, so],
            [e, n],
          ],
          { padding: { top: 90, bottom: 170, left: map.getPadding().left ? 0 : 24, right: 24 }, maxZoom: 14 },
          { sport: id, sportArea: area.id },
        );
      });
    return best;
  }
  const clearGone = () => {
    if (!s.gone) return;
    s.gone = false;
    s.layer?.out();
  };
  function startAt(end: End) {
    if (!s.layer) return;
    if (s.dest?.trip) dropTrip();
    s.start = end;
    if (s.dest) plan(true);
    else s.startToast = showToast(startWords(end, id), 8000);
  }
  function routeTo(end: End) {
    if (!s.layer) return;
    if (s.dest?.trip) dropTrip();
    Object.assign(s, { dest: end, ...(!isOpen() ? { trigger: document.activeElement } : {}) });
    clearGone();
    s.layer.open();
    plan(true);
  }
  function fail(text: string) {
    if (s.dest?.trip) {
      Object.assign(s, { noWay: [text], options: [] });
      return setRouteLine();
    }
    showToast(text);
    s.cands = [];
    if (!s.layer?.isOpen()) return hidePanel();
    if (onTop()) return s.layer.close();
    s.options = [];
    setRouteLine();
    render('', false, text);
  }
  async function plan(fit: boolean) {
    if (!s.dest) return;
    const req = ++s.planReq,
      named = areasFor(s.dest),
      tapped = s.dest.area ? areas.find((a) => a.id === s.dest!.area) : undefined;
    s.fitPending ||= fit;
    // Only the destination selects these files. A saved place or dropped pin stays local.
    const files = catalogPoint(s.dest.ll) ? named.map((a) => loadArea(a.id)) : [];
    await Promise.all([!s.start && new Promise<void>(onceHere), ...files]);
    const stale = () => tripGone() || req !== s.planReq || !s.dest || !s.layer;
    if (stale()) return;
    if (!named.length) return fail(`That place is not in a ${noun} area.`);
    const you = hereLately(),
      { near, lost } = loadedThere(named, (a) => loaded.has(a.id), nearAreas(s.dest.ll), tapped);
    if (cfg.beforePlan) {
      // The lift-status request selects resorts by the start as well.
      await cfg.beforePlan(near, s.start && publicRoute(s.start.ll, s.dest.ll) ? s.start.ll : null);
      if (stale()) return;
    }
    const before = s.fitPending ? undefined : s.options[s.chosen]?.hardest,
      to = s.dest.ll,
      down = !!s.dest.down,
      sp = curSpeed();
    const p = pickArea(near, lost, s.start, you, MARGIN, (a, f) =>
      cfg.routeOptions(loaded.get(a.id)!, f, to, down, a.id, sp),
    );
    if (!p) return fail(`The ${noun} area could not be loaded. Check your connection.`);
    const idx = p.options.findIndex((r) => r.hardest === before);
    Object.assign(s, {
      from: p.from,
      options: p.options,
      cands: named,
      chosen: before !== undefined && idx >= 0 ? idx : Math.max(0, p.options.length - 1),
      noWay: p.options.length ? null : !p.from ? [`No start for it ${onSpot}.`] : [cfg.noRoutePrefix(), p.from],
    });
    setRouteLine();
    if (!s.dest.trip || isOpen()) render(shortName(p.area.n), !!you);
    downInStep();
    if (s.fitPending && fitRoute()) s.fitPending = false;
  }
  const tripGone = () => {
    if (!s.dest?.trip || s.dest.trip()) return false;
    dropTrip();
    return true;
  };
  function dropTrip() {
    const { thereTrip: t, downTrip: d } = s;
    s.thereTrip = s.downTrip = null;
    if (isOpen() && onTop()) s.layer?.close();
    else {
      hidePanel();
      s.layer?.out();
    }
    queueMicrotask(() => {
      s.ownTrip = true;
      try {
        if (t && journey.dest?.lngLat === t.pos) showDestinationJourney(t.to, true);
        else if (d && journey.dest && journey.origin?.ll === d.valley.ll) {
          journey.origin = d.origin;
          startJourney(journey.dest, true);
        }
      } finally {
        s.ownTrip = false;
      }
    });
  }
  function fitRoute(): boolean {
    if (!s.options.length) return false;
    const c = s.options.flatMap((r) => r.legs.flatMap((l) => l.c)),
      xs = c.map((x) => x[0]),
      ys = c.map((x) => x[1]);
    const top = (parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--top-ui')) || 70) + 16;
    const bottom = (s.panel ? s.panel.offsetHeight + (parseFloat(getComputedStyle(s.panel).bottom) || 0) : 0) + 64;
    const k = Math.min(1, Math.max(0, innerHeight - 80) / (top + bottom));
    s.padBefore ??= { ...map.getPadding() };
    map.setPadding({ top: 0, bottom: 0, left: 0, right: 0 });
    map.fitBounds([Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)], {
      padding: { top: top * k, left: 40, right: 72, bottom: bottom * k },
      maxZoom: 16,
      duration: 700,
    });
    return true;
  }
  function choose(o: number) {
    const refocus = !!document.activeElement?.closest(`.${id}-options`);
    s.chosen = o;
    setRouteLine();
    render('', false);
    downInStep();
    if (refocus) s.panelBody?.querySelector<HTMLElement>(`.${id}-option[aria-checked="true"]`)?.focus();
  }
  const speedRow = () => {
    const mkBtn = (v: string, text: string, title: string | undefined, onClick: () => void) =>
      attrs(
        Object.assign(
          kBtn(
            '',
            title ?? null,
            () => {
              onClick();
              syncSpeed();
              plan(false);
            },
            text,
          ),
          title ? { title } : {},
        ),
        { role: 'radio', 'data-v': v },
      );
    const btns = cfg.presets.map((p) =>
      mkBtn(String(p.kmh), p.name, p.title, () =>
        selectPreset(String(p.kmh), p.climb !== undefined ? String(p.climb) : undefined),
      ),
    );
    btns.push((s.mineBtn = mkBtn('mine', 'Mine', undefined, () => selectPreset('mine'))));
    return radioGroup(`t-seg ${id}-speed`, 'Your speed', btns, (_, b) => {
      b.click();
      b.focus();
    });
  };
  function syncSpeed() {
    const row = s.mineBtn?.parentElement || s.panel?.querySelector(`.${id}-speed`);
    if (!row || !s.mineBtn) return;
    const m = cfg.measured(),
      now = curSpeed().kmh;
    if (!m) s.mineBtn.remove();
    else {
      attrs(Object.assign(s.mineBtn, { textContent: 'Mine', title: m.label }), { 'aria-label': m.label });
      if (s.mineBtn.parentElement !== row) row.append(s.mineBtn);
    }
    const picked =
      savedSpeed().kmh === 'mine' && m
        ? 'mine'
        : String(cfg.presets.reduce((a, b) => (Math.abs(b.kmh - now) < Math.abs(a.kmh - now) ? b : a)).kmh);
    for (const x of row.children as HTMLCollectionOf<HTMLElement>) {
      const on = x.dataset.v === picked;
      attrs(Object.assign(x, { tabIndex: on ? 0 : -1 }), { 'aria-checked': String(on) });
      x.classList.toggle('active', on);
    }
  }
  function render(areaName: string, located: boolean, note?: string) {
    if (!s.panel) {
      const p = (s.panel = attrs(h('section', `${id}-panel`, (s.panelBody = mk('div', `${id}-body`)), speedRow()), {
        role: 'dialog',
        'aria-label': routeLabel,
      }));
      document.body.append(p);
      (s.resizeObs = new ResizeObserver(() =>
        document.body.style.setProperty(PANEL_VAR, p.offsetHeight + 'px'),
      )).observe(p);
    }
    syncSpeed();
    const body = s.panelBody!,
      wasOpen = !!body.querySelector('details[open]'),
      hadFocus = body.contains(document.activeElement);
    const close = Object.assign(
      kBtn(`${id}-close`, 'Close', () => s.layer?.close()),
      { innerHTML: CLOSE_ICON },
    );
    body.replaceChildren(
      h(
        'div',
        `${id}-head`,
        h(
          'div',
          `${id}-title`,
          Object.assign(mk('h2', null, s.dest!.title), { translate: false }),
          s.from && h('small', null, 'from ', ...saidNodes(s.from)),
        ),
        close,
      ),
    );
    if (note || !s.from || !s.options.length) {
      const msg =
        note ??
        (!s.from
          ? located
            ? [
                'You are not in ',
                nameSpan(areaName),
                '.',
                ` Tap a lift or ${spot} there and choose Start, or hold a spot ${onItsSpot}.`,
              ]
            : `Turn on your location, or tap a lift or ${spot} and choose Start, or hold a spot ${onSpot}.`
          : [
              `No way there ${byMode} from `,
              ...saidNodes(s.from),
              '.',
              !ski && s.from === s.start && ' Close this to ride from where you are.',
            ]);
      body.append(
        h('p', `${id}-note`, msg),
        ...(!note && s.from ? [cfg.emptyExtra?.()].filter((x): x is HTMLElement => !!x) : []),
      );
    } else {
      const list = radioGroup(
        `${id}-options`,
        'Routes',
        s.options.map((r, o) =>
          attrs(
            Object.assign(
              kBtn(
                `${id}-option`,
                null,
                () => choose(o),
                mk('span', `${id}-dot ${optDot(r)}`),
                mk('b', null, fmtMin(r.s)),
                mk('small', null, kindOf(r)),
              ),
              { tabIndex: o === s.chosen ? 0 : -1 },
            ),
            { role: 'radio', 'aria-checked': String(o === s.chosen) },
          ),
        ),
        choose,
      );
      const r = s.options[s.chosen],
        sum = cfg.summary?.(r),
        ol = legList(r),
        summary = mk('summary', null, `${ol.children.length} step${ol.children.length === 1 ? '' : 's'}`);
      summary.addEventListener('click', () => requestAnimationFrame(() => fitRoute()));
      const closed = s.dest!.trip ? null : cfg.closedNote?.();
      body.append(
        list,
        ...(closed ? [closed] : []),
        ...(sum ? [mk('p', `${id}-sum`, sum)] : []),
        Object.assign(h('details', `${id}-steps`, summary, ol, cfg.stepsExtra?.() ?? null), { open: wasOpen }),
      );
    }
    const opening = !isOpen();
    s.panel.classList.add('open');
    step13();
    clearGone();
    hideToast(s.startToast);
    s.layer?.open();
    if ((opening && onTop()) || (hadFocus && !body.contains(document.activeElement)))
      close.focus({ preventScroll: true });
  }
  const fromValley = (t: number, valley: End, own: JourneyOrigin) =>
    showDestinationJourney(journey.dest!, true, undefined, {
      query: journey.query,
      origin: { ll: valley.ll, label: valley.title, query: { mode: 'dep', date: swissDate(t), time: swissHm(t) }, own },
    });
  function downInStep() {
    const r = s.options[s.chosen];
    if (!r || !s.downTrip || s.dest !== s.downTrip.valley || !downOn() || downS(r.s) === s.downTrip.s) return;
    s.downTrip.s = downS(r.s);
    const t =
      s.from && s.from === s.start
        ? upMin(s.downTrip.from + s.downTrip.s * 1000)
        : downAt(journey.query, nowMs(), s.downTrip.s);
    if (fromValley(t, s.downTrip.valley, s.downTrip.origin)) s.tripReq = journey.req;
  }
  const optionCard = (cls: string, title: string, run: () => void, ...how: (string | Node)[]) =>
    h(
      'div',
      `obcard ${cls}`,
      kBtn(
        'ob-ask',
        null,
        run,
        Object.assign(h('span', 'ob-ic'), { innerHTML: cfg.icon }),
        h('span', 'ob-text', Object.assign(h('b', null, title), { translate: false }), h('small', null, ...how)),
        kIcon('right', 16, 'ob-go'),
      ),
    );
  const loadMissing = <V>(c: AreaInfo[], at: LL, o: JourneyOptions, cache: WeakMap<JourneyOptions, V | null>) => {
    const missing = c.filter((a) => !loaded.has(a.id));
    if (!missing.length) return false;
    if (!catalogPoint(at)) return true;
    Promise.all(missing.map((a) => loadArea(a.id))).then((got) => {
      if (got.includes(null)) cache.set(o, null);
    });
    return true;
  };
  const onJourney = (end: End) => {
    Object.assign(s, { options: [], noWay: null, fitPending: false, dest: end });
    plan(false);
  };
  const ok = cfg.journeyOk ?? (() => true),
    openAt = cfg.openAt ?? (() => true),
    extraText = (c: Journey) => cfg.rowExtra?.(c) || '';
  const canOffer = (q: JourneyTrip['query']) => !cfg.offSeason(q) && q.mode !== 'arr';
  function planDown({ origin, dest: to, query, options: o }: JourneyTrip) {
    const c = nearAreas(origin.ll),
      stop = valleyStop(o),
      pos = stop?.quay ? ll(stop.quay.pos) : null;
    if (!c.length || c.some((a) => inBox(to.lngLat, a.b, MARGIN)) || viasOf(journey.via).some((v) => viaOnLifts(o, v)))
      return void s.downs.set(o, null);
    if (!stop || !pos || loadMissing(c, origin.ll, o, s.downs)) return;
    const sp = curSpeed();
    const hit = c
      .map((a) => [a.id, cfg.routeOptions(loaded.get(a.id)!, origin.ll, pos, true, a.id, sp).at(-1)] as const)
      .find(([, x]) => x && x.legs.filter((l) => l.kind !== 'walk').at(-1)?.kind === mainKind);
    if (!hit?.[1] || sameEnds({ title: '', lngLat: pos, kanteId: stop.quay!.stationId }, to))
      return void s.downs.set(o, null);
    const d: Down = {
        valley: { title: stopName(stop), ll: pos, area: hit[0], down: true, trip: downOn },
        s: downS(hit[1].s),
        ride: hit[1].s,
      },
      t = downAt(query, nowMs(), d.s);
    s.downs.set(o, d);
    KanteJourney.plans(pos, to, { mode: 'dep', date: swissDate(t), time: swissHm(t) }, undefined, journey.via)
      .catch(() => null)
      .then((on) => {
        d.on = on;
        if (s.layer && journey.options === o) refreshList();
      });
  }
  function downRow(trip: JourneyTrip): HTMLElement | null {
    const { origin, query, options: o } = trip;
    if (!canOffer(query) || !openAt(askedAt(query, nowMs()))) return null;
    if (!s.downs.has(o)) planDown(trip);
    const d = s.downs.get(o),
      first = d?.on ? firstIn(d.on, downAt(query, nowMs(), d.s), ok) : null;
    if (!d?.on) return null;
    if (!first) {
      s.downShown.delete(o);
      return null;
    }
    s.downShown.add(o);
    return optionCard(
      `${id}-down`,
      `${verb} down to ${d.valley.title}`,
      () => {
        if (!s.layer || journey.options !== o || !journey.dest) return;
        const picked = searchState.tripStart,
          t = downAt(journey.query, nowMs(), d.s);
        if (!fromValley(t, d.valley, origin)) return;
        Object.assign(s, {
          downTrip: {
            valley: d.valley,
            from: t - d.s * 1000,
            s: d.s,
            origin,
            to: journey.dest,
            query: JSON.stringify(journey.query),
            on: journey.via,
          },
          start: picked
            ? { title: picked.title, ll: picked.lngLat }
            : hereLately()
              ? null
              : { title: origin.label, ll: origin.ll },
        });
        onJourney(d.valley);
      },
      `About ${fmtMin(d.ride)} ${byMode}, then `,
      ...badges(first.c),
      ` · arrive ${fmtTime(upMin(first.arr))}`,
      extraText(first.c),
    );
  }
  function planThere({ origin, dest: to, query, options: o }: JourneyTrip, at: number) {
    const c = nearAreas(to.lngLat),
      m = s.theres;
    if (loadMissing(c, to.lngLat, o, m)) return;
    const direct = firstIn(o, at, ok),
      last = direct?.c.parts.at(-1);
    if (
      !c.length ||
      c.some((a) => inBox(origin.ll, a.b, MARGIN)) ||
      to.kanteId?.startsWith('st:') ||
      to.own ||
      (direct && (last?.type === 'walk' ? last.durationS : 0) <= 300)
    )
      return void m.set(o, null);
    const t: There = { tops: [] },
      pause = () => new Promise((r) => setTimeout(r)),
      sp = curSpeed();
    m.set(o, t);
    const isGone = () => {
      if (m === s.theres && journey.options === o) return false;
      if (m.get(o) === t) m.delete(o);
      return true;
    };
    (async () => {
      await pause();
      const tops = await cfg.thereStations(c, loaded, to.lngLat, isGone, pause, sp);
      if (isGone() || !tops.length) return void (!isGone() && m.set(o, null));
      const indices = rulesNow()!<number[]>('trails', { tops: tops.map((x) => x.s) });
      t.tops = indices.map((i) => ({ ll: tops[i].ll, area: tops[i].area }));
      await Promise.all(
        t.tops.map(async (x) => {
          const vias = viasOf(journey.via),
            last = vias.at(-1) ?? null,
            v = viaToTop(last, x.ll); // (the last via is the top itself: stayed at there)
          [x.stayS, x.dropped] = [v.stayS, !!last && !v.via];
          if (x.dropped && vias.length > 1) return; // (the engine leaves out only a single one there)
          const on = await KanteJourney.plans(
              origin.ll,
              { lngLat: x.ll },
              query,
              undefined,
              v.via && journey.via,
            ).catch(() => null),
            seen = new Set<string>();
          x.from = new Map();
          for (const j of on ? [...on.list, ...(on.walk ? [on.walk] : [])] : []) {
            const stop = lastStop(j),
              q = stop?.quay;
            if (!q || distM(ll(q.pos), x.ll) > REACH_M) continue;
            const k = quayKey(q),
              pos = ll(q.pos);
            if (seen.has(k)) continue;
            seen.add(k);
            if (isGone()) return;
            const thru = viaPastStop(last, !!x.dropped, pos)
              ? await KanteJourney.plans(origin.ll, { lngLat: pos }, query, undefined, journey.via).catch(() => null)
              : undefined;
            if (isGone() || thru === null) continue;
            const sec = cfg.timeFromStop(loaded.get(x.area)!, x.area, pos, to.lngLat, sp);
            if (sec != null) x.from.set(k, { s: thereS(sec), ride: sec, stop: stop!, ...(thru ? { on: thru } : {}) });
            await pause();
          }
          x.on = x.from.size ? on : null;
        }),
      );
      if (isGone()) return;
      t.done = true;
      if (s.layer && journey.options === o) refreshList();
    })().catch(() => {
      if (!isGone()) m.set(o, null);
    });
  }
  function thereRow(trip: JourneyTrip): HTMLElement | null {
    const { dest: to, query, options: o } = trip,
      d = s.downs.get(o);
    if (!canOffer(query) || (d && (d.on === undefined || s.downShown.has(o)))) return null;
    const at = downAt(query, nowMs() - 59_999, 0);
    if (!s.theres.has(o)) planThere(trip, at);
    const t = s.theres.get(o);
    if (!t?.done) return null;
    let best: { c: Journey; area: string; ride: number; arr: number; stop: StopCall } | null = null;
    for (const x of t.tops)
      for (const [k, f] of x.on && x.from ? x.from : []) {
        const got = f.on
          ? firstIn(f.on, at, ok)
          : firstIn(x.on!, at, (c) => {
              const q = lastStop(c)?.quay;
              return !!q && quayKey(q) === k && ok(c);
            });
        const arr = got && (f.on ? got.arr : rideEnd(got.c) + (x.stayS || 0) * 1000) + f.s * 1000;
        if (got && arr && openAt(arr - f.s * 1000) && (!best || arr < best.arr))
          best = { c: got.c, area: x.area, ride: f.ride, arr, stop: f.stop };
      }
    const direct = firstIn(o, at, ok);
    if (!best || (direct && direct.arr - best.arr < 60_000)) return null;
    const { stop, area: areaId } = best;
    return optionCard(
      `${id}-there`,
      `${verb} there from ${stopName(stop)}`,
      () => {
        if (!s.layer || journey.options !== o) return;
        const pos = ll(stop.quay!.pos);
        if (!showDestinationJourney({ title: stopName(stop), lngLat: pos, own: to })) return;
        Object.assign(s, {
          thereTrip: { pos, to, origin: journey.origin, query: JSON.stringify(journey.query), on: journey.via },
          start: { title: stopName(stop), ll: pos, area: areaId },
        });
        onJourney({ title: to.title, ll: to.lngLat, area: areaId, trip: thereOn });
      },
      ...badges(best.c),
      `, then about ${fmtMin(best.ride)} ${byMode} · arrive ${fmtTime(upMin(best.arr))}`,
      extraText(best.c),
    );
  }
  const tripStart = (t: number, r: R) => Math.floor((t - downS(r.s) * 1000) / 60_000) * 60_000,
    tripEnd = (t: number, r: R) => upMin(t + thereS(r.s) * 1000);
  const tripSpan = (c: Journey) =>
    !s.options[s.chosen] || !s.dest?.trip?.()
      ? null
      : s.dest.down
        ? { start: tripStart(connStart(c), s.options[s.chosen]) }
        : { end: tripEnd(connEnd(c), s.options[s.chosen]) };
  const tlRow = (t: string, ...main: Node[]) =>
    h(
      'li',
      `tl-row tl-${id}`,
      h('span', 'tl-time', h('small', null, t)),
      h('span', `tl-rail ${id}`, Object.assign(h('span', `${id}-ic`), { innerHTML: cfg.icon })),
      h('div', 'tl-main', ...main),
    );
  function openCard() {
    if (!s.layer || !s.dest?.trip?.() || !s.options.length) return;
    if (!isOpen()) s.trigger = document.activeElement;
    bodyCls.add(OVER);
    render('', !!hereLately());
    fitRoute();
  }
  function tripEnds({ conn, at, time }: JourneyEnd): HTMLElement[] | null {
    if (!s.dest?.trip?.() || at !== (s.dest.down ? 'start' : 'end')) return null;
    const r = s.options[s.chosen];
    if (!r)
      return s.noWay
        ? [
            tlRow(
              '',
              h('strong', null, `No way ${byMode} right now`),
              h('span', 'walk-meta', s.noWay[0], !!s.noWay[1] && [...saidNodes(s.noWay[1]), '.']),
            ),
          ]
        : null;
    const title = `${s.dest.down ? `${verb} down` : verb} to ${s.dest.title}`,
      kind = kindOf(r),
      notes = cfg.endsExtra?.(conn);
    const block = tlRow(
      fmtMin(r.s),
      kBtn(
        'walk-sum',
        null,
        openCard,
        Object.assign(h('strong', null, title), { translate: false }),
        kSaid(`, ${fmtMin(r.s)}, ${kind}. Show the way ${byMode}`),
        attrs(h('span', 'walk-meta', kind), { 'aria-hidden': 'true' }),
      ),
      ...(notes ? [h('span', 'walk-meta', notes)] : []),
      legList(r),
    );
    return s.dest.down
      ? [placeRow(tripStart(time, r), s.downTrip!.origin.label, 'from'), block]
      : [block, placeRow(tripEnd(time, r), s.dest.title, 'to')];
  }
  function giveWay(now: boolean) {
    if (s.gone || s.ownTrip || !s.layer?.isOpen() || s.dest?.trip) return;
    hidePanel();
    if (now) s.layer.closed();
    else s.gone = true;
  }
  function hidePanel() {
    const was = isOpen(),
      focus = document.activeElement;
    s.panel?.classList.remove('open');
    step13();
    if (was && (!focus || focus === document.body || s.panel!.contains(focus)))
      (s.trigger instanceof HTMLElement && s.trigger.isConnected ? s.trigger : map.getCanvas()).focus({
        preventScroll: true,
      });
    if (s.padBefore) map.easeTo({ padding: s.padBefore, duration: 300 });
    Object.assign(s, { trigger: null, padBefore: null });
    bodyCls.remove(OVER);
    if (s.dest?.trip?.()) return;
    Object.assign(s, { cands: [], planReq: s.planReq + 1, dest: null, start: null, from: null, options: [] });
    setRouteLine();
  }
  // GPS can use an area already on the device, never choose a download by its ID.
  const ask = (list: AreaInfo[]) => list.every((a) => !loading.has(a.id));
  function welcome(p: LL) {
    const c = areasAtHere(p),
      a = c[0];
    if (!a || !loaded.has(a.id) || !ask(c) || welcomed.has(a.id)) return;
    welcomed.add(a.id);
    showToast([{ asIs: `${shortName(a.n)}:` }, `${ski ? 'runs' : 'bike trails'} and lifts are on the map.`], 5000);
  }
  const tracking = () => sto.get('track') === '1';
  function record(fix: Fix) {
    if (!tracking()) return;
    const c = areasAtHere(fix.ll, cfg.snapM / 111_195),
      area = ask(c) && c[0] && loaded.get(c[0].id);
    if (!area) return cfg.track.resetTracker();
    if (!cfg.track.onFix(area, fix)) return;
    if (s.deletedNote) s.deletedNote.hidden = true;
    if (isOpen()) syncSpeed();
  }
  const api: SportApi<A> = {
    areas: () => areas,
    loaded,
    load: loadArea,
    areasAt: areasAtHere,
    ask,
    panelOpen: isOpen,
    syncSpeed,
    clearMine,
    here: () => s.here,
    redrawAreas() {
      s.shownIds = '';
      showAreasInView();
    },
    replan: (fit) => {
      if (s.dest) plan(fit);
    },
  };
  s.layer = ctx.layer(id, { close: hidePanel });
  const removeTap = addMapTap(tap);
  mapOn(ctx, map, [
    ['styledata', ensure],
    [
      'moveend',
      (e?: { sport?: string; sportArea?: string }) => {
        signs13();
        void showAreasInView(e?.sport === id ? e.sportArea : undefined);
      },
    ],
  ]);
  ctx.listen(document, 'focusin', (e) => {
    if (e.target instanceof HTMLInputElement && !s.panel?.contains(e.target)) bodyCls.remove(OVER);
  });
  if (look13) {
    const seen = new MutationObserver(step13);
    seen.observe(document.body, { attributes: true, attributeFilter: ['class'] });
    ctx.onDispose(() => seen.disconnect());
  }
  ctx.onDispose(() => {
    if (s.dest?.trip) dropTrip();
    cfg.onDispose?.();
    bodyCls.remove(OVER);
    document.body.style.removeProperty(PANEL_VAR);
    s.resizeObs?.disconnect();
    removeTap();
    hideToast(s.startToast);
    if (s.padBefore) map.setPadding(s.padBefore);
    closeCard();
    s.panel?.remove();
    cfg.track.resetTracker();
    dropMap(map, layerIds, [id, ROUTE_SRC, AREAS]);
    s = freshState();
    loaded.clear();
    loading.clear();
  });
  ensure();
  const list = `${id}/areas.json`;
  areas = await fetch(atUrl(list), { cache: 'no-cache', signal: sig })
    .then((r) => {
      if (!r.ok) throw new Error(`${list}: HTTP ${r.status}`);
      return r.json();
    })
    .catch((e) => {
      throw e instanceof TypeError ? new LoadError(`Could not load ${list}`, 'offline') : e;
    }); // (fetch's word for no connection)
  await cfg.onInit?.(ctx, api);
  if (sig.aborted) return;
  signs13();
  showAreasInView();
  ctx.contribute('place.actions', ({ title, lngLat, where }) => {
    if (!nearAreas(lngLat)[0]) return null;
    const b = kBtn(where === 'popup' ? `pl-go ${id}-alt` : 'ps-action', null, () => {
      if (where === 'popup') {
        popup.place = null;
        platformPopup.remove();
      }
      routeTo({ title, ll: lngLat });
      bodyCls.toggle(OVER, where === 'card' && !!s.layer);
    });
    if (where === 'card') {
      b.innerHTML = cfg.icon;
      b.append(mk('span', null, routeLabel));
    } else b.textContent = routeLabel;
    return b;
  });
  ctx.contribute('map.press', (p) => {
    const list = nearAreas(p),
      targetId = cfg.pressTarget(list, loaded, p);
    if (!targetId) return null;
    if (startHere(list).outside) return [];
    const end: End = { title: 'Dropped pin', ll: p, area: targetId, said: ['Dropped pin'] };
    return [
      { label: ski ? 'Start here' : 'Ride from here', pin: 'from', run: () => startAt(end) },
      { label: goHere, pin: 'to', run: () => routeTo(end) },
    ];
  });
  ctx.contribute('journey.optionRows', downRow);
  ctx.contribute('journey.optionRows', thereRow);
  ctx.contribute('journey.ends', tripEnds);
  ctx.contribute('journey.span', tripSpan);
  ctx.contribute('journey.changed', () => void tripGone());
  ctx.contribute('journey.started', () => giveWay(!planLayer.isOpen()));
  ctx.onDispose(
    LAYERS.onChange(() => {
      const top = LAYERS.top();
      if (s.gone && top === id) {
        s.gone = false;
        s.layer?.closed();
      } else if (top === 'hikes' || top === 'skiday' || top === 'places' || top === otherId) giveWay(false);
    }),
  );
  ctx.contribute('journey.planned', ({ req }) => {
    if (req !== s.tripReq) return;
    s.tripReq = 0;
    requestAnimationFrame(() => {
      if (isOpen()) fitRoute();
    });
  });
  ctx.contribute('position', (fix) => {
    s.here = fix.ll;
    welcome(fix.ll);
    record(fix);
    cfg.onPosition?.(fix.ll);
    if (isOpen() && !s.from && s.cands.length)
      queueMicrotask(() => {
        const you = hereLately();
        if (!s.from && you && s.cands.some((a) => inBox(you, a.b, MARGIN))) plan(false);
      });
  });
  const tr = cfg.track,
    delDone = `${capNoun} history deleted.`;
  const trackRow = switchRow({
    id: `${id}Track`,
    title: tr.title,
    note: tr.note,
    icon: { path: 'M4 17a8 8 0 1 1 16 0M12 17l4-5', color: 'var(--navy)' },
  });
  const trackInput = trackRow.querySelector('input')!,
    stats = mk('div');
  const status = (s.deletedNote = attrs(Object.assign(mk('p', 'set-foot'), { hidden: true }), { role: 'status' }));
  trackInput.addEventListener('change', () => {
    tr.resetTracker();
    if (!trackInput.checked) return sto.remove('track');
    const saved = sto.set('track', '1');
    trackInput.checked = status.hidden = saved;
    if (!saved) status.textContent = 'Could not save the setting: this browser keeps nothing for the page.';
  });
  const renderStats = () => {
    tr.onRefresh();
    const has = tr.hasHistory(),
      table = tr.renderTable(),
      pace = tr.paceNote();
    if (has && status.textContent === delDone) status.hidden = true;
    [trackInput.checked, del.hidden] = [tracking(), !has];
    stats.replaceChildren(...(table ? [table] : []), ...(pace ? [mk('p', 'set-foot', pace)] : []));
  };
  const del = kBtn(
    'set-reset set-line',
    null,
    () => {
      if (!window.confirm(tr.delConfirm)) return;
      tr.onDelete();
      if (sto.get('kmh') === 'mine') sto.remove('kmh');
      clearMine();
      if (document.activeElement === del) trackInput.focus();
      [status.hidden, status.textContent] = [false, delDone];
      renderStats();
      if (isOpen()) plan(false);
    },
    `Delete my ${noun} history`,
  );
  const part = section({
    title: tr.sectionTitle,
    rows: [trackRow, del],
    notes: [
      'Turning it off keeps what was measured. Removed and added back, the add-on tracks again: turn it off first.',
    ],
  });
  part.querySelector('.set-group')!.after(stats);
  part.append(status);
  ctx.contribute('settings.parts', { where: `${id}-track`, element: part, render: renderStats });
}
