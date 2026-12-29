// Map view switching (map/satellite), transit global state, overlays, menu controls, and canvas sprites.
import { map } from './map.ts';
import {
  SATELLITE_STYLE_URL,
  STYLES,
  STYLE_URL,
  makeDarkStyle,
  renderSatellite,
  roadNumberPlate,
} from '../map-style.ts';
import { fetchStyleWithTiles } from '../tilejson.ts';
import { currentTheme, onThemeChange, pageBg, root, setTheme, themeChoice, themeMeta, type Theme } from '../theme.ts';
import { defineKey, flagKey } from '../store.ts';
import { showBarView, startMapBar } from './map-bar.ts';
import { showLoadFailed, showToast } from '../toast.ts';
import {
  EMPTY_FC,
  PLATFORM_FC,
  PLATFORM_MIN_ZOOM,
  platformLayers,
  platformsOnMap,
  startPlatforms,
  startPlatformsIfKept,
} from './platforms.ts';
import { ROUTE_FC, WALK, routeLayers, transitView } from './journey-map.ts';
import { journey } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { SLOTS, type MapOverlay } from '../extensions/slots.ts';
import { MAP_LAYERS, type MapColorName, type MapGroupKey } from '../map-layers.ts';
import { fewerTiles, terrainStyle } from './terrain.ts';
import { vehUpdate } from './live-vehicles.ts';
import { renderFoot } from './sheet-content.ts';
import { startJourney } from './pill.ts';
import { planChanged } from './journey-actions.ts';
import { LAYERS } from '../layers.ts';
import { lookIs13 } from '../shell/look.ts';
import { load, orWithout } from '../lazy.ts';
import { contrast } from '../line-colors.ts';
import { mk } from '../dom.ts';
import { followPicture, keepPicture } from './map-picture.ts';

export type MapView = 'map' | 'satellite';
export const OVERLAY_MIN_ZOOM = 12.5,
  INK = '#14161A';
const byId = (id: string) => document.getElementById(id)!;
export const [menu, menuBtn, eventsBtn, viewsBtn] = ['menu', 'menuBtn', 'eventsBtn', 'viewsBtn'].map(byId);
export const viewOptions = document.querySelectorAll<HTMLButtonElement>('#viewPick button');
const [settingsBtn, topics, viewPick] = ['settingsBtn', 'mapTopics', 'viewPick'].map(byId);
const menuItems = () => [...menu.querySelectorAll<HTMLElement>('.menu-item')];
const attr = (el: Element, k: string, v: string | null) => (v == null ? el.removeAttribute(k) : el.setAttribute(k, v));
const menuLayer = LAYERS.kind('menu', { close: () => setMenu(false) });
const viewsLayer = LAYERS.kind('views', { within: ['menu'], close: () => (setViewPick(false), viewsBtn.focus()) });
const togglePart = (open: boolean, layer: { open(): void; closed(): void }, cls: string, btn: Element) => (
  (open ? layer.open : layer.closed)(), menu.classList.toggle(cls, open), attr(btn, 'aria-expanded', String(open))
);
const setViewPick = (open: boolean) => (
  togglePart(open, viewsLayer, 'views-open', viewsBtn),
  viewOptions.forEach((b) => (b.tabIndex = open ? 0 : -1)),
  (viewPick.inert = !open)
);
export const setMenu = (open: boolean) => (
  togglePart(open, menuLayer, 'open', menuBtn),
  (topics.inert = !open || !document.body.classList.contains('map-bar')),
  menuItems().forEach((b) => Object.assign(b, { tabIndex: open && !b.hidden ? 0 : -1, inert: !open })),
  !open && setViewPick(false)
);
export const layoutMenu = () => {
  let slot = 0;
  menuItems().forEach((b) =>
    b.hidden
      ? delete b.dataset.slot
      : ((b.dataset.slot = String(++slot)), b === viewsBtn && (viewPick.style.top = `${slot * 54}px`)),
  );
};
const VIEW_KEY = defineKey<MapView>('mapView', {
  parse: (r) => (r === 'satellite' ? 'satellite' : 'map'),
  serialize: (v) => v,
  default: () => 'map',
});
const ON_KEY = flagKey('eventsOn'),
  GROUP_ORDER = MAP_LAYERS.GROUPS.map((g) => g.key);
const TRANSIT_HIDE =
  /^(building|boundary|contour|hillshade|scree|hachure|public_transport|.*_public_transport|construct|landuse|pattern_landcover)/;
export let mapView: MapView = VIEW_KEY.get();
const S = {
  displayView: mapView,
  viewRequest: 0,
  preview: null as MapView | null,
  previewTimer: 0,
  satStyle: null as maplibregl.StyleSpecification | null,
  satLoad: null as Promise<maplibregl.StyleSpecification> | null,
  normLoad: null as Promise<void> | null,
  satRender: null as { controller: AbortController; ready: Promise<void> } | null,
  shown: null as { base: maplibregl.StyleSpecification; theme: Theme } | null,
  overlaysOn: false,
  late: false,
  syncTopics: () => {},
};
let drawn!: () => void;
export const firstView = new Promise<void>((resolve) => {
  drawn = resolve;
});
const satClass = (on: boolean) => map.getContainer().classList.toggle('satellite-loading', on);
const sameStyle = (a: typeof S.shown, b: typeof S.shown) => !!a && !!b && a.base === b.base && a.theme === b.theme;
const look13 = lookIs13();
/** The new look's part of the map; null with the old one, and `plain` where it could not be had: rather swisstopo's own map than none. */
let own13: typeof import('./map13.ts') | null = null,
  plain = false;
const loadLook = (): Promise<unknown> =>
  !look13 || own13 || plain
    ? Promise.resolve()
    : orWithout(
        load(import.meta.url, () => import('./map13.ts')),
        (e) => showLoadFailed(e, 'to see it', 'The map could not be loaded.'),
      ).then((m) => (m ? ((own13 = m), m.start()) : (plain = true)));
const clearOnFail = (k: 'normLoad' | 'satLoad') => (e: unknown) => ((S[k] = null), Promise.reject(e));
function loadNormal(): Promise<void> {
  if (STYLES.light) return Promise.resolve();
  const early = window.EARLY_STYLE,
    fresh = () => fetchStyleWithTiles(STYLE_URL);
  window.EARLY_STYLE = undefined;
  return (S.normLoad ||= Promise.all([early ? early.catch(fresh) : fresh(), loadLook()])
    .then(
      ([s]) =>
        void ([STYLES.light, STYLES.dark] = own13
          ? [own13.groundStyle(s, false), own13.groundStyle(s, true)]
          : [s, makeDarkStyle(s)]),
    )
    .catch(clearOnFail('normLoad')));
}
const loadSatellite = (): Promise<maplibregl.StyleSpecification> =>
  (S.satLoad ||= Promise.all([fetchStyleWithTiles(SATELLITE_STYLE_URL), loadLook()])
    .then(([st]) => (S.satStyle = own13?.photoStyle(st) ?? st))
    .catch(clearOnFail('satLoad')));
const showView = () => (
  (root.dataset.mapView = mapView),
  showBarView(mapView === 'satellite'),
  viewsBtn.classList.toggle('active', mapView === 'satellite'),
  viewOptions.forEach((b) => attr(b, 'aria-pressed', String(b.dataset.view === mapView)))
);
const wanted = (): typeof S.shown =>
  ((theme: Theme) =>
    ((base) => (base ? { base, theme } : null))(
      S.displayView === 'satellite' && S.satStyle ? S.satStyle : STYLES[theme],
    ))(currentTheme());
function styleNow(): maplibregl.StyleSpecification | null {
  const want = wanted();
  if (!want) return null;
  const { base, theme } = want,
    style = structuredClone(base);
  Object.assign(style.sources, {
    platforms: { type: 'geojson', data: platformsOnMap ? PLATFORM_FC : EMPTY_FC, maxzoom: PLATFORM_MIN_ZOOM },
    route: { type: 'geojson', data: ROUTE_FC, tolerance: 0.8 },
  });
  for (const o of SLOTS.list('map.overlays'))
    try {
      Object.assign(style.sources, o.sources?.() ?? {});
    } catch (e) {
      console.error(e);
    }
  style.state = { ...style.state, transit: { default: transitView } };
  for (const l of style.layers)
    if (l.layout?.visibility !== 'none' && (l.type === 'symbol' || TRANSIT_HIDE.test(l.id)))
      l.layout = { ...l.layout, visibility: ['case', ['global-state', 'transit'], 'none', 'visible'] };
  const route = routeLayers(theme),
    firstSymbol = style.layers.findIndex((l) => l.type === 'symbol');
  style.layers.splice(firstSymbol < 0 ? style.layers.length : firstSymbol, 0, ...route.below);
  style.layers.push(
    ...SLOTS.render('map.overlays', (o) => o.layers?.(theme) ?? null).flat(),
    ...platformLayers(),
    ...route.above,
  );
  own13?.finish(style, theme === 'dark');
  return (terrainStyle(style, theme === 'dark', base === S.satStyle), style);
}
const applyMapTheme = (diff: boolean) =>
  ((want, style) => {
    if (!style) return;
    map.setStyle(style, { diff: diff && !!S.shown });
    S.shown = want;
    if (S.late) (S.late = false), map.once('idle', restoreOverlays);
  })(wanted(), styleNow());
function addMissing(): boolean {
  const style = sameStyle(wanted(), S.shown) ? styleNow() : null;
  if (!style) return false;
  let sources = false,
    above: string | undefined;
  Object.entries(style.sources).forEach(
    ([id, src]) => !map.getSource(id) && (map.addSource(id, src), (sources = true)),
  );
  if (sources) fewerTiles();
  [...style.layers]
    .reverse()
    .forEach((l) => (!map.getLayer(l.id) && map.addLayer(l, above), map.getLayer(l.id) && (above = l.id)));
  return true;
}
export function restyle(added = false): void {
  if (added)
    try {
      if (addMissing()) return;
    } catch (e) {
      console.warn(e);
    }
  applyMapTheme(true);
}
const drawIfChanged = (view: MapView) => (
  (S.displayView = view), ((w) => w && !sameStyle(w, S.shown) && restyle())(wanted())
);
const cancelSatellite = () => (S.satRender?.controller.abort(), (S.satRender = null), satClass(false));
function revealSatellite() {
  if (S.satRender) return S.satRender.ready;
  if (S.displayView === 'satellite' && S.satStyle && S.shown?.base === S.satStyle) return Promise.resolve();
  const controller = new AbortController();
  satClass(true);
  const ready = renderSatellite(map, loadSatellite, () => drawIfChanged('satellite'), controller.signal)
    .catch((e: unknown) => (!controller.signal.aborted && drawIfChanged('map'), Promise.reject(e)))
    .finally(() => S.satRender?.controller === controller && ((S.satRender = null), satClass(false)));
  return (S.satRender = { controller, ready }).ready;
}
export function previewMapView(view: MapView | null) {
  const next = view === mapView ? null : view;
  if (next === S.preview) return;
  clearTimeout(S.previewTimer);
  if (S.preview === 'satellite') cancelSatellite();
  if (!(S.preview = next)) return void (!S.satRender && drawIfChanged(mapView));
  if (next === 'satellite')
    satClass(true), (S.previewTimer = window.setTimeout(() => void revealSatellite().catch(() => {}), 1500));
  else
    S.previewTimer = window.setTimeout(
      () =>
        void loadNormal()
          .then(() => S.preview === 'map' && !S.satRender && drawIfChanged('map'))
          .catch(() => {}),
      65,
    );
}
export function setMapView(view: MapView): Promise<void> {
  const request = ++S.viewRequest,
    before = mapView,
    staged = view === 'satellite' && document.body.classList.contains('map-bar');
  clearTimeout(S.previewTimer);
  [S.preview, mapView] = [null, view];
  showView();
  if (!staged) cancelSatellite();
  return (staged ? revealSatellite() : view === 'satellite' ? loadSatellite() : loadNormal()).then(
    () => void (request === S.viewRequest && (VIEW_KEY.set(view), drawIfChanged(view))),
    (e: unknown) => (
      request === S.viewRequest && ((mapView = before), showView(), drawIfChanged(before)), Promise.reject(e)
    ),
  );
}
export const overlayGroups = (): MapGroupKey[] =>
  !S.overlaysOn || journey.dest
    ? []
    : ((avail) => SETTINGS.mapGroups().filter((g) => avail.has(g)))(
        new Set(SLOTS.list('map.overlays').flatMap((o) => o.groups)),
      );
export const refreshOverlays = (): void => void SLOTS.render('map.overlays', (o) => o.update());
const setOverlaysOn = (on: boolean): void =>
  void ((S.overlaysOn = on),
  ON_KEY.set(on),
  attr(eventsBtn, 'aria-pressed', String(on)),
  eventsBtn.classList.toggle('active', on),
  S.syncTopics(),
  refreshOverlays());
export const restoreOverlays = (): void => (ON_KEY.get() && !S.overlaysOn ? setOverlaysOn(true) : refreshOverlays());
const rank = (o: MapOverlay) =>
  Math.min(...o.groups.map((g) => GROUP_ORDER.indexOf(g)).filter((i) => i >= 0), GROUP_ORDER.length);
function syncButton() {
  const overlays = SLOTS.list('map.overlays').sort((a, b) => rank(a) - rank(b));
  const name = overlays.map((o, i) => (i ? o.label.toLowerCase() : o.label)).join(' and ') || 'Events and places';
  [eventsBtn.hidden, eventsBtn.querySelector('.menu-label')!.textContent] = [!overlays.length, name];
  return (attr(eventsBtn, 'aria-label', `Show ${name.toLowerCase()}`), S.syncTopics(), layoutMenu());
}
function toggleOverlays(on: boolean) {
  if ((setOverlaysOn(on), !on)) return;
  const name = eventsBtn.querySelector('.menu-label')!.textContent!;
  const msg = journey.dest
    ? `${name} come back when you end the journey.`
    : !overlayGroups().length
      ? 'Nothing is switched on under “Events and places” in Settings.'
      : map.getZoom() < OVERLAY_MIN_ZOOM
        ? `Zoom into a town or neighbourhood to see ${name.toLowerCase()}.`
        : '';
  if (msg) showToast(msg);
}
function startTopics() {
  const list = document.querySelector<HTMLElement>('#mapTopics .topic-list')!,
    rows: (() => void)[] = [];
  const add = (icon: Element, label: string, change: (on: boolean) => void) => {
    const row = mk('label', 'topic-row'),
      title = Object.assign(mk('span', null, label), { id: 'topicLabel' + list.childElementCount });
    const input = Object.assign(mk('input', 'switch'), { type: 'checkbox' });
    for (const [k, v] of [
      ['role', 'switch'],
      ['aria-labelledby', title.id],
    ])
      attr(input, k, v);
    input.addEventListener('change', () => change(input.checked));
    return (row.append(icon.cloneNode(true), title, input), list.append(row), { row, title, input });
  };
  const master = add(eventsBtn.querySelector('svg')!, '', toggleOverlays);
  const sel =
    '#settingsPage :is([data-setting="liveVehicles"], [data-setting="stations3dMap"], [data-setting="buildings3d"], [data-layer])';
  for (const source of document.querySelectorAll<HTMLInputElement>(sel)) {
    const setting = source.closest<HTMLElement>('.set-row')!;
    const { row, input } = add(setting.querySelector('.set-ic')!, setting.querySelector('b')!.textContent!, () =>
      source.click(),
    );
    rows.push(
      () =>
        ([row.hidden, input.checked] = [setting.hidden || (!!source.dataset.layer && !S.overlaysOn), source.checked]),
    );
  }
  S.syncTopics = () => (
    ([master.row.hidden, master.title.textContent, master.input.checked] = [
      eventsBtn.hidden,
      eventsBtn.querySelector('.menu-label')!.textContent,
      S.overlaysOn,
    ]),
    rows.forEach((u) => u())
  );
  SETTINGS.onChange(S.syncTopics);
}
type Ctx = CanvasRenderingContext2D;
type Sprite = { img: HTMLCanvasElement; ratio: number };
type Shadow = readonly [number, number, string?];
type GlyphOp = string | [string, number] | [number, number, number, number, number] | [number, number, number];
const FONT = 'system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif',
  SH: Shadow = [3, 1];
let probeCtx: Ctx | null = null;
const textW = (t: string, font: string) =>
  Object.assign((probeCtx ??= document.createElement('canvas').getContext('2d')!), { font }).measureText(t).width;
function makeSprite(
  w: number,
  h: number,
  draw: (c: Ctx) => void,
  ratio = Math.min(3, Math.max(2, Math.ceil(window.devicePixelRatio || 1))),
): Sprite {
  const img = Object.assign(document.createElement('canvas'), {
    width: Math.ceil(w * ratio),
    height: Math.ceil(h * ratio),
  });
  const c = img.getContext('2d', { willReadFrequently: true })!;
  return (c.scale(ratio, ratio), draw(c), { img, ratio });
}
function shape(c: Ctx, col: string, lw: number, fn: () => void, sh?: Shadow) {
  if (sh) Object.assign(c, { shadowColor: sh[2] ?? 'rgba(8,10,14,.35)', shadowBlur: sh[0], shadowOffsetY: sh[1] });
  c.beginPath();
  fn();
  lw ? Object.assign(c, { strokeStyle: col, lineWidth: lw }).stroke() : Object.assign(c, { fillStyle: col }).fill();
  if (sh) c.shadowColor = 'transparent';
}
const disc = (c: Ctx, x: number, y: number, r: number, col: string, lw = 0, sh?: Shadow) =>
  shape(c, col, lw, () => c.arc(x, y, r, 0, Math.PI * 2), sh);
const pill = (c: Ctx, x: number, y: number, w: number, h: number, r: number, col: string, lw = 0, sh?: Shadow) =>
  shape(c, col, lw, () => c.roundRect(x, y, w, h, r), sh);
const stroke = (c: Ctx, p: string, s: string, w: number) =>
  Object.assign(c, { strokeStyle: s, lineWidth: w, lineCap: 'round', lineJoin: 'round' }).stroke(new Path2D(p));
const drawText = (c: Ctx, t: string, x: number, y: number, font: string, fillStyle: string) =>
  Object.assign(c, { fillStyle, font, textBaseline: 'middle' }).fillText(t, x, y);
const VEHICLE_GLYPH: Record<string, GlyphOp[]> = {
  rail: [
    'M8 2.5h8a4 4 0 0 1 4 4V15a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6.5a4 4 0 0 1 4-4zM4 10h16M8 17l-2 3M16 17l2 3',
    ['M3 21h18', 2.4],
    ['M8.6 13.6h.01M15.4 13.6h.01', 2.6],
  ],
  tram: [
    [6, 5.5, 12, 11.5, 3],
    'M6 11.5h12M9.5 20.5l1-3.5M14.5 20.5l-1-3.5M12 5.5V3M9 3h6',
    ['M9.5 14.2h.01M14.5 14.2h.01', 2.6],
  ],
  bus: [
    [5, 3.5, 14, 13.5, 2.5],
    'M5 10.5h14M3 6v3.5M21 6v3.5',
    [8.2, 19, 1.9],
    [15.8, 19, 1.9],
    ['M8.6 13.8h.01M15.4 13.8h.01', 2.6],
  ],
  boat: [
    'M3 18.5c1.5 1.4 3 1.4 4.5 0s3-1.4 4.5 0 3 1.4 4.5 0 3-1.4 4.5 0M5.2 15l-1-4h15.6l-1 4M8 11V6.5h8V11M12 6.5V4',
  ],
  cable: ['M3 5.5l18-2.5M12 4.3V8M7 13h10', [7, 8, 10, 10.5, 2.5]],
  funicular: ['M3 20.5L21 9.5M6.5 16.6V11l9-5.5v5.6M6.5 13.4l9-5.5'],
};
const GLYPH_MAP: Record<string, string> = {
  rail: 'rail',
  rack: 'rail',
  tram: 'tram',
  metro: 'tram',
  boat: 'boat',
  cableway: 'cable',
  lift: 'cable',
  funicular: 'funicular',
};
const CONN_PATH: Record<string, string> = {
  lift: 'M2-5h8a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1H2a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1ZM6-4v8',
  stairs: 'M0 4h3v-3h3v-3h3v-3',
  ramp: 'M0 4h2l7-7h3',
  escalator: 'M0 4h2l7-7h3M0 1h2l7-7h3',
};
export const vehicleGlyph = (mode: string) => GLYPH_MAP[mode] || 'bus';
const DRAW: Record<string, (p: string[], dark: boolean) => Sprite | null> = {
  vh: ([, glyph, bgH, fgH, label = '', ex], dark) => {
    const bg = '#' + bgH,
      fg = '#' + fgH,
      extra = ex === 'x',
      h = 26,
      g = 18,
      m = 4,
      font = `800 14px ${FONT}`,
      plain = dark ? '#0B0D10' : '#FFFFFF';
    const w = label ? Math.max(h, 18 + g + textW(label, font)) : h,
      rim = extra ? WALK : contrast(bg, plain) < 1.25 ? fg : plain,
      e = extra ? 2.2 : 1.5;
    return makeSprite(w + m * 2, h + m * 2, (c) => {
      pill(c, m - e, m - e, w + e * 2, h + e * 2, h / 2 + e, rim, 0, SH);
      pill(c, m, m, w, h, h / 2, bg);
      if (label) drawText(c, label, m + 9 + g, m + h / 2 + 0.5, font, fg);
      c.transform(g / 24, 0, 0, g / 24, m + (label ? 5 : (w - g) / 2), m + (h - g) / 2);
      for (const op of VEHICLE_GLYPH[glyph] || VEHICLE_GLYPH.bus)
        typeof op === 'string'
          ? stroke(c, op, fg, 2.2)
          : typeof op[0] === 'string'
            ? stroke(c, op[0], fg, op[1])
            : op.length === 5
              ? pill(c, ...op, fg, 2.2)
              : op.length === 3 && disc(c, ...op, fg);
    });
  },
  sg: (p, dark) => {
    const label = p[2] || '',
      noun = p.length > 4 ? p[3] : '',
      h = 38,
      m = 6,
      sh: Shadow = [6, 2, 'rgba(8,12,24,.4)'];
    const bg = dark ? '#F2F3F5' : INK,
      ink = dark ? INK : '#FFFFFF',
      out = dark ? '#0B0D10' : '#FFFFFF';
    if (!label)
      return makeSprite(44, 44, (c) =>
        (
          [
            [16, out, sh],
            [14.4, bg],
            [5.76, WALK],
          ] as const
        ).forEach(([r, col, s]) => disc(c, 22, 22, r, col, 0, s)),
      );
    const f1 = `800 21px ${FONT}`,
      f2 = `600 11px ${FONT}`,
      tw = textW(label, f1),
      nw = noun ? textW(noun, f2) + 6 : 0,
      w = Math.max(h, tw + nw + 18);
    const cy = m + (h - 4.5) / 2 + 0.5,
      x = m + (w - tw - nw) / 2;
    return makeSprite(w + m * 2, h + m * 2, (c) => {
      pill(c, m - 1.5, m - 1.5, w + 3, h + 3, 8.5, out, 0, sh);
      pill(c, m, m, w, h, 7, bg);
      c.clip();
      Object.assign(c, { fillStyle: WALK }).fillRect(m, m + h - 4.5, w, 4.5);
      if (noun) drawText(c, noun, x, cy + 0.5, f2, ink);
      drawText(c, label, x + nw, cy, f1, ink);
    });
  },
  lv: (p, dark) => {
    const up = p[1] === 'u',
      label = p[2] || '',
      conn = p.length > 4 ? p[3] : '',
      font = `700 13px ${FONT}`,
      g = conn ? 14 : 0;
    const h = 21,
      m = 3,
      fg = dark ? '#F2F3F5' : INK,
      ax = m + g + 9,
      cy = m + h / 2,
      w = textW(label, font) + g + 25;
    return makeSprite(w + m * 2, h + m * 2, (c) => {
      pill(c, m, m, w, h, h / 2, dark ? '#23272E' : '#FFFFFF', 0, [4, 1]);
      pill(c, m + 0.75, m + 0.75, w - 1.5, h - 1.5, (h - 1.5) / 2, fg, 1.5);
      drawText(c, label, ax + 8, cy + 0.5, font, fg);
      c.translate(m + 5, cy);
      if (CONN_PATH[conn]) stroke(c, CONN_PATH[conn], fg, 2);
      c.translate(ax - m - 5, 0);
      stroke(c, up ? 'M0 5V-5M-4-1L0-5 4-1' : 'M0-5V5M-4 1L0 5 4 1', fg, 2);
    });
  },
  pl: ([, g, colName], dark) => {
    const path = MAP_LAYERS.GLYPHS[g],
      col = MAP_LAYERS.COLORS[colName as MapColorName];
    return !path || !col
      ? null
      : makeSprite(32, 32, (c) => {
          for (const [r, fill, sh] of [
            [13, '#FFFFFF', SH],
            [11.25, dark && colName === 'navy' ? '#4A6AA3' : col.fill],
          ] as const)
            disc(c, 16, 16, r, fill, 0, sh);
          c.transform(15 / 24, 0, 0, 15 / 24, 8.5, 8.5);
          stroke(c, path, col.ink, 2.5);
        });
  },
  arr: () =>
    makeSprite(9, 9, (c) => Object.assign(c, { fillStyle: INK }).fill(new Path2D('M1.2 1L8 4.5 1.2 8 2.8 4.5Z'))),
  pin: () =>
    makeSprite(26, 26, (c) =>
      (
        [
          [9, '#FFFFFF', 0, SH],
          [5.5, INK, 4],
        ] as const
      ).forEach(([r, col, lw, sh]) => disc(c, 13, 13, r, col, lw, sh)),
    ),
  portal: (_, dark) =>
    makeSprite(16, 15, (c) =>
      [dark ? INK : '#fff', dark ? '#F2F3F5' : INK].forEach((col, i) =>
        stroke(c, 'M3 12V8A5 5 0 0 1 13 8V12', col, i ? 2 : 4),
      ),
    ),
};
const drawCanvasSprite = (id: string, p = id.split('|'), dark = p[p.length - 1] === 'dark') =>
  own13?.sign13(p, dark) ?? DRAW[p[0]]?.(p, dark) ?? null;
const canvases = new Map<string, Sprite | null>();
export function spriteImage(id: string): Sprite | null {
  if (canvases.has(id)) return canvases.get(id)!;
  const rn = id.startsWith('rn|') ? roadNumberPlate(id) : null;
  const out = rn
    ? { img: makeSprite(rn.data.width, rn.data.height, (c) => c.putImageData(rn.data, 0, 0), 1).img, ratio: rn.ratio }
    : drawCanvasSprite(id);
  if (canvases.size > 500) canvases.clear();
  return canvases.set(id, out).get(id)!;
}
/** No map yet: asks for its style until one is drawn. A view picked meanwhile is left alone (it draws the map itself if it fails). */
function retryNormal(wait = 2000) {
  const again = () => {
    clearTimeout(timer);
    removeEventListener('online', again);
    if (!S.shown)
      loadNormal().then(
        () => mapView === 'map' && !S.preview && drawIfChanged('map'),
        () => retryNormal(Math.min(wait * 2, 60000)),
      );
  };
  const timer = setTimeout(again, wait);
  addEventListener('online', again);
}
export function startMapView() {
  followPicture(() => !!S.shown);
  onThemeChange(() => applyMapTheme(true));
  showView();
  const normal = loadNormal();
  normal.catch(() => {});
  const done = (ok: boolean) => (
    ok ? restoreOverlays() : showToast('Map could not be loaded'), startPlatforms(), drawn()
  );
  const first =
    mapView !== 'satellite'
      ? normal
      : loadSatellite().then(
          () => {},
          () => (
            mapView === 'satellite' &&
              ((mapView = S.displayView = 'map'), showView(), showToast('The satellite view could not be loaded.')),
            loadNormal()
          ),
        );
  const show = () => (
    S.shown ? map.triggerRepaint() : applyMapTheme(false),
    startPlatformsIfKept(),
    map.once('idle', () => (void keepPicture(currentTheme(), S.displayView).catch(() => {}), done(true)))
  );
  first.then(show, () => (S.shown ? show() : ((S.late = true), done(false), retryNormal())));
  attr(themeMeta, 'content', pageBg());
  (window.matchMedia as typeof matchMedia | undefined)?.('(prefers-color-scheme: dark)').addEventListener(
    'change',
    (e) => !themeChoice() && setTheme(e.matches ? 'dark' : 'light', false),
  );
}
/** The old look's bar in place of its menu; the new look has tabs of its own there. */
const barOn = () => !look13 && SETTINGS.prefs().alternativeSettings;
export function start() {
  const chooseView = (view: MapView) =>
    setMapView(view).catch(() =>
      showToast(view === 'satellite' ? 'The satellite view could not be loaded.' : 'The map could not be loaded.'),
    );
  const openSettings = (tab?: string) => (setMenu(false), SETTINGS.open('', tab));
  const settle = startMapBar({
    preview: previewMapView,
    dismissTopics: () => setMenu(false),
    select: (t) =>
      t === 'settings'
        ? openSettings()
        : (t !== 'topics' && t !== mapView && chooseView(t), SETTINGS.close(), setMenu(t === 'topics')),
  });
  function layout() {
    const bar = barOn();
    settle();
    document.body.classList.toggle('map-bar', bar);
    for (const [k, v] of [
      ['aria-label', bar ? 'Maps' : 'More'],
      ['aria-describedby', bar ? 'setBarD' : null],
      ['aria-controls', bar ? topics.id : null],
    ] as const)
      attr(menuBtn, k, v);
    viewsBtn.hidden = bar;
    settingsBtn.classList.toggle('menu-item', !bar);
    Object.assign(settingsBtn, { tabIndex: bar ? 0 : -1, inert: !bar });
    layoutMenu();
    setMenu(false);
  }
  layout();
  const addons = byId('addonsBtn'),
    manage = byId('topicAddons');
  manage.append(addons.querySelector('svg')!.cloneNode(true));
  for (const [el, fn] of [
    [
      menuBtn,
      () =>
        menu.classList.contains('open')
          ? setMenu(false)
          : document.body.classList.contains('map-bar') && (LAYERS.top() === 'settings' || mapView === 'satellite')
            ? (mapView === 'satellite' && chooseView('map'), SETTINGS.close())
            : setMenu(true),
    ],
    [settingsBtn, () => openSettings()],
    [addons, () => openSettings('addons')],
    [manage, () => openSettings('addons')],
    [
      viewsBtn,
      () => ((open) => (setViewPick(open), open && viewOptions[0].focus()))(!menu.classList.contains('views-open')),
    ],
    [eventsBtn, () => (toggleOverlays(!S.overlaysOn), setMenu(false), menuBtn.focus())],
    ...[...viewOptions].map((b): [Element, () => void] => [
      b,
      () => (setMenu(false), chooseView(b.dataset.view as MapView), menuBtn.focus()),
    ]),
  ] as [Element, () => void][])
    el.addEventListener('click', fn);
  SETTINGS.onChange((patch) => ('alternativeSettings' in patch && layout(), vehUpdate(), refreshOverlays()));
  SETTINGS.onOpen(settle);
  SETTINGS.onClose(
    (ch) => (
      settle(),
      journey.conn && renderFoot(),
      ch && journey.dest
        ? (planChanged(), startJourney(journey.dest, true))
        : (look13
            ? (document.querySelector<HTMLElement>('.look-menu-btn') ?? menuBtn)
            : barOn()
              ? settingsBtn
              : menuBtn
          ).focus()
    ),
  );
  startTopics();
  syncButton();
  let styled: MapOverlay[] = [];
  SLOTS.onChange('map.overlays', () => {
    syncButton();
    const now = SLOTS.list('map.overlays').filter((o) => o.sources || o.layers);
    if (now.length !== styled.length || now.some((o, i) => o !== styled[i]))
      restyle(now.length > styled.length && styled.every((o, i) => o === now[i]));
    styled = now;
    refreshOverlays();
  });
  map.setMissingStyleImageResolver(
    (id) =>
      void (
        !map.hasImage(id) &&
        ((img) => img && map.addImage(id, img.data, { pixelRatio: img.ratio }))(
          id.startsWith('rn|')
            ? roadNumberPlate(id)
            : id.startsWith('dark|')
              ? (own13?.darkSign(id.slice(5)) ?? null)
              : ((s) =>
                  s && { data: s.img.getContext('2d')!.getImageData(0, 0, s.img.width, s.img.height), ratio: s.ratio })(
                  drawCanvasSprite(id),
                ),
        )
      ),
  );
}
