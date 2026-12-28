import type { Map as MapLibreMap, StyleSpecification } from 'maplibre-gl';
import type { Theme } from './theme.ts';
type Rgba = [r: number, g: number, b: number, a: number];
type Hsl = [h: number, s: number, l: number];
type HslRemap = (h: number, s: number, l: number) => Hsl;
export const CH_BOUNDS: [LngLat, LngLat] = [
    [5.7, 45.6],
    [10.7, 48.0],
  ],
  FALLBACK: LngLat = [7.4474, 46.948],
  FALLBACK_ZOOM = 13,
  SAVED_ZOOM = 15;
export const STYLE_URL = 'https://vectortiles.geo.admin.ch/styles/ch.swisstopo.lightbasemap.vt/style.json';
export const SATELLITE_STYLE_URL = 'https://vectortiles.geo.admin.ch/styles/ch.swisstopo.imagerybasemap.vt/style.json';
export const STYLES: Record<Theme, maplibregl.StyleSpecification | null> = { light: null, dark: null };
export const cleanLocation = (v: unknown): LngLat | null =>
  Array.isArray(v) &&
  v.length === 2 &&
  v.every(Number.isFinite) &&
  v[0] >= CH_BOUNDS[0][0] &&
  v[0] <= CH_BOUNDS[1][0] &&
  v[1] >= CH_BOUNDS[0][1] &&
  v[1] <= CH_BOUNDS[1][1]
    ? (v as LngLat)
    : null;
function parseColor(c: unknown): Rgba | null {
  const s = String(c).trim().toLowerCase(),
    hex = /^#([0-9a-f]{3,8})$/.exec(s);
  if (hex) {
    const h = hex[1].length <= 4 ? [...hex[1]].map((x) => x + x).join('') : hex[1],
      n = parseInt(h.slice(0, 6), 16);
    return [(n >> 16) & 255, (n >> 8) & 255, n & 255, h.length === 8 ? parseInt(h.slice(6), 16) / 255 : 1];
  }
  const fn = /^(rgb|hsl)a?\(([^)]+)\)$/.exec(s);
  if (!fn) return null;
  const p = fn[2]
    .split(/[\s,/]+/)
    .filter(Boolean)
    .map(fn[1] === 'rgb' ? Number : parseFloat);
  return p.length < 3 || (fn[1] === 'rgb' && p.some(Number.isNaN))
    ? null
    : fn[1] === 'rgb'
      ? [p[0], p[1], p[2], p[3] ?? 1]
      : [...fromHsl(p[0], p[1] / 100, p[2] / 100), p[3] ?? 1];
}
function toHsl(r0: number, g0: number, b0: number): Hsl {
  const r = r0 / 255,
    g = g0 / 255,
    b = b0 / 255,
    max = Math.max(r, g, b),
    min = Math.min(r, g, b),
    l = (max + min) / 2;
  if (max === min) return [0, 0, l];
  const d = max - min,
    s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  return [(max === r ? (g - b) / d + (g < b ? 6 : 0) : max === g ? (b - r) / d + 2 : (r - g) / d + 4) * 60, s, l];
}
function fromHsl(h: number, s: number, l: number): [number, number, number] {
  const a = s * Math.min(l, 1 - l),
    f = (n: number) =>
      Math.round((l - a * Math.max(-1, Math.min(((n + h / 30) % 12) - 3, 9 - ((n + h / 30) % 12), 1))) * 255);
  return [f(0), f(8), f(4)];
}
const darkGround: HslRemap = (h, s, l) =>
  s < 0.1 ? [222, 0.2, 0.075 + (1 - l) * 0.5] : [h, s * 0.55, 0.08 + (1 - l) * 0.62];
const darkRoad: HslRemap = (h, s, l) => [s < 0.1 ? 222 : h, s < 0.1 ? 0.16 : s * 0.5, 0.2 + l * 0.12];
const darkRoadCasing: HslRemap = (h, s, l) => [s < 0.1 ? 222 : h, s < 0.1 ? 0.18 : s * 0.5, 0.1 + (1 - l) * 0.12];
const darkText: HslRemap = (h, s, l) => [
  s < 0.1 ? 222 : h,
  s < 0.1 ? 0.12 : s * 0.7,
  Math.min(0.86, 0.5 + (1 - l) * 0.4),
];
const darkHalo: HslRemap = () => [222, 0.25, 0.08];
export function remapColors(v: unknown, f: HslRemap): unknown {
  const p = typeof v === 'string' ? parseColor(v) : null;
  if (p) return `rgba(${fromHsl(...f(...toHsl(p[0], p[1], p[2]))).join(',')},${p[3]})`;
  return Array.isArray(v)
    ? v.map((x) => remapColors(x, f))
    : v && typeof v === 'object'
      ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, remapColors(x, f)]))
      : v;
}
export const hiddenInDark = (layerId: string): boolean =>
  /^(hillshade|scree|hachure|pattern_landcover|contour_line)/.test(layerId);
export function makeDarkStyle(base: maplibregl.StyleSpecification): maplibregl.StyleSpecification {
  const style = structuredClone(base);
  for (const layer of style.layers) {
    if (hiddenInDark(layer.id)) layer.layout = { ...layer.layout, visibility: 'none' };
    else if (layer.paint) {
      const paint = layer.paint as Record<string, unknown>,
        road =
          /(^|_)fill$/.test(layer.id) && layer.type === 'line'
            ? darkRoad
            : /road_casing|tunnel_road|pedestrian|footway|parking/.test(layer.id)
              ? darkRoadCasing
              : darkGround;
      for (const k of Object.keys(paint))
        if (k.endsWith('-color'))
          paint[k] = remapColors(
            paint[k],
            /^(text|icon)-halo-color$/.test(k) ? darkHalo : /^(text|icon)-color$/.test(k) ? darkText : road,
          );
    }
  }
  const plates = style.layers.find((l) => l.id === 'road_number') as maplibregl.SymbolLayerSpecification | undefined;
  if (plates)
    Object.assign(plates, {
      layout: { ...plates.layout, 'icon-image': 'rn|{ref_length}|dark' },
      paint: { ...plates.paint, 'text-color': '#D6DCEC' },
    });
  return style;
}
const PLATE_W = [12, 18, 22, 28, 34, 38, 44, 50, 54, 60, 66, 72];
export function roadNumberPlate(id: string): { data: ImageData; ratio: number } | null {
  const w = PLATE_W[Number(/^rn\|(\d+)\|dark$/.exec(id)?.[1]) - 1],
    h = 14;
  if (!w) return null;
  const ratio = Math.min(3, Math.max(2, Math.ceil(window.devicePixelRatio || 1)));
  const c = Object.assign(document.createElement('canvas'), { width: w * ratio, height: h * ratio });
  const ctx = Object.assign(c.getContext('2d')!, { fillStyle: '#262B38', strokeStyle: '#5B6478', lineWidth: 1 });
  ctx.scale(ratio, ratio);
  ctx.beginPath();
  ctx.roundRect(0.5, 0.5, w - 1, h - 1, 2);
  ctx.fill();
  ctx.stroke();
  return { data: ctx.getImageData(0, 0, c.width, c.height), ratio };
}
export const renderSatellite = (
  map: MapLibreMap,
  load: () => Promise<StyleSpecification>,
  draw: () => void,
  signal: AbortSignal,
) =>
  new Promise<void>((resolve, reject) => {
    const cls = map.getContainer().classList,
      cover = Object.assign(document.createElement('canvas'), { className: 'satellite-cover' });
    cover.setAttribute('aria-hidden', 'true');
    let sources: string[] = [],
      done = false,
      resizing = false,
      fade: Animation | undefined;
    const timeout = setTimeout(() => finish(new Error('Satellite tiles timed out')), 20000),
      cancel = () => finish();
    const evs = [
      [
        'error',
        (e: { error: unknown; sourceId?: string }) =>
          e.sourceId && sources.includes(e.sourceId) && queueMicrotask(() => finish(e.error)),
      ],
      ['idle', ready],
      ['render', () => map.isMoving() && ready()],
      ['movestart', (e: { originalEvent?: unknown }) => e.originalEvent && fade?.finish()],
    ] as const;
    const bind = (on: boolean, list = evs.slice(0, 3)) =>
      list.forEach(([ev, fn]) => map[on ? 'on' : 'off'](ev, fn as never));
    const resize = (on: boolean) => (
      cls.toggle('satellite-margin', on), map.resize(undefined, false), (resizing = false)
    );
    function finish(error?: unknown) {
      if (done) return;
      done = true;
      clearTimeout(timeout);
      signal.removeEventListener('abort', cancel);
      bind(false, [...evs]);
      fade?.cancel();
      if (cls.contains('satellite-margin')) resize(false);
      cover.remove();
      (error ? reject : resolve)(error as never);
    }
    function ready() {
      if (
        done ||
        resizing ||
        !map.loaded() ||
        !map.areTilesLoaded() ||
        !sources.every((id) => map.getSource(id) && map.isSourceLoaded(id))
      )
        return;
      if (cls.contains('satellite-margin'))
        return void ((resizing = true), queueMicrotask(() => !done && resize(false)));
      clearTimeout(timeout);
      bind(false);
      cls.remove('satellite-loading');
      cover.style.pointerEvents = 'none';
      const opts = {
        duration: matchMedia('(prefers-reduced-motion: reduce)').matches ? 150 : 1300,
        easing: 'cubic-bezier(.35,0,.35,1)',
        fill: 'forwards' as const,
      };
      fade = Object.assign(cover.animate({ opacity: [1, 0] }, opts), { onfinish: cancel, oncancel: cancel });
    }
    signal.addEventListener('abort', cancel, { once: true });
    load()
      .then((style) => {
        if (done) return;
        sources = Object.keys(style.sources).filter((id) => style.sources[id].type === 'raster');
        const canvas = map.getCanvas();
        Object.assign(cover, { width: canvas.width, height: canvas.height });
        map.redraw();
        cover.getContext('2d')!.drawImage(canvas, 0, 0);
        canvas.after(cover);
        resize(true);
        bind(true, [...evs]);
        draw();
      })
      .catch(finish);
  });
