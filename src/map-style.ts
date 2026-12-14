// The map's base style: swisstopo's light base map, and the dark variant made of it. For the page's map (it fills
// STYLES once the light one has loaded: src/app/map-view.ts) and for the introduction's map (src/onboarding.ts).
// Where the app covers more than Switzerland, the style is swisstopo's with the map beyond the border put in
// (src/map-outside.ts): those layers are swisstopo's own under another id (OUTSIDE_PREFIX), so every rule here that
// goes by a layer's id holds for them too.
import type { Theme } from './theme.ts';

/** A colour as parseColor() reads it: red, green, blue 0–255 and alpha 0–1. */
type Rgba = [r: number, g: number, b: number, a: number];
/** Hue in degrees, saturation and lightness 0–1. */
type Hsl = [h: number, s: number, l: number];
/** How the dark map style changes one colour of the light style. */
type HslRemap = (h: number, s: number, l: number) => Hsl;

export const STYLE_URL = 'https://vectortiles.geo.admin.ch/styles/ch.swisstopo.lightbasemap.vt/style.json';
/** Satellite view (••• › Views): swisstopo's aerial images (SWISSIMAGE) with roads, names and labels drawn over them. */
export const SATELLITE_STYLE_URL = 'https://vectortiles.geo.admin.ch/styles/ch.swisstopo.imagerybasemap.vt/style.json';

// swisstopo has no dark vector basemap. Same as the Kante app: a dark variant of the light base map,
// made by remapping the lightness of every colour in the style (ground, roads, casings and text separately).
export const STYLES: Record<Theme, maplibregl.StyleSpecification | null> = { light: null, dark: null };

function parseColor(c: unknown): Rgba | null {
  const s = String(c).trim().toLowerCase();
  let m = /^#([0-9a-f]{3,8})$/.exec(s);
  if (m) {
    let h = m[1];
    if (h.length === 3 || h.length === 4) h = [...h].map((x) => x + x).join('');
    const n = parseInt(h.slice(0, 6), 16);
    return [(n >> 16) & 255, (n >> 8) & 255, n & 255, h.length === 8 ? parseInt(h.slice(6), 16) / 255 : 1];
  }
  m = /^rgba?\(([^)]+)\)$/.exec(s);
  if (m) {
    const p = m[1].split(/[\s,/]+/).filter(Boolean).map(Number);
    if (p.length >= 3 && p.every((x) => !Number.isNaN(x))) return [p[0], p[1], p[2], p[3] ?? 1];
  }
  m = /^hsla?\(([^)]+)\)$/.exec(s);
  if (m) {
    const p = m[1].split(/[\s,/]+/).filter(Boolean).map((x) => parseFloat(x));
    if (p.length >= 3) return [...fromHsl(p[0], p[1] / 100, p[2] / 100), p[3] ?? 1];
  }
  return null;
}
function toHsl(r: number, g: number, b: number): Hsl {
  r /= 255; g /= 255; b /= 255;
  const max = Math.max(r, g, b), min = Math.min(r, g, b);
  const l = (max + min) / 2;
  if (max === min) return [0, 0, l];
  const d = max - min;
  const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  const h = max === r ? (g - b) / d + (g < b ? 6 : 0) : max === g ? (b - r) / d + 2 : (r - g) / d + 4;
  return [h * 60, s, l];
}
function fromHsl(h: number, s: number, l: number): [r: number, g: number, b: number] {
  const k = (n: number) => (n + h / 30) % 12;
  const a = s * Math.min(l, 1 - l);
  const f = (n: number) => Math.round((l - a * Math.max(-1, Math.min(k(n) - 3, Math.min(9 - k(n), 1)))) * 255);
  return [f(0), f(8), f(4)];
}
// land, water, buildings: lightness inverted into a narrow dark range with a cool tint
const darkGround: HslRemap = (h, s, l) => (s < 0.1 ? [222, 0.2, 0.075 + (1 - l) * 0.5] : [h, s * 0.55, 0.08 + (1 - l) * 0.62]);
// road surfaces: lighter than the land so the network stays readable
const darkRoad: HslRemap = (h, s, l) => [s < 0.1 ? 222 : h, s < 0.1 ? 0.16 : s * 0.5, 0.2 + l * 0.12];
const darkRoadCasing: HslRemap = (h, s, l) => [s < 0.1 ? 222 : h, s < 0.1 ? 0.18 : s * 0.5, 0.1 + (1 - l) * 0.12];
const darkText: HslRemap = (h, s, l) => [s < 0.1 ? 222 : h, s < 0.1 ? 0.12 : s * 0.7, Math.min(0.86, 0.5 + (1 - l) * 0.4)];
const darkHalo: HslRemap = () => [222, 0.25, 0.08];
function remapColors(v: unknown, f: HslRemap): unknown {
  if (typeof v === 'string') {
    const p = parseColor(v);
    if (!p) return v;
    const [r, g, b] = fromHsl(...f(...toHsl(p[0], p[1], p[2])));
    return `rgba(${r},${g},${b},${p[3]})`;
  }
  if (Array.isArray(v)) return v.map((x) => remapColors(x, f));
  if (v && typeof v === 'object') {
    const o: Record<string, unknown> = {};
    for (const k in v) o[k] = remapColors((v as Record<string, unknown>)[k], f);
    return o;
  }
  return v;
}
/** What the id of a layer drawn outside Switzerland starts with: swisstopo's layer of the id after it, drawn from the
 *  other source (src/map-outside.ts). */
export const OUTSIDE_PREFIX = 'out_';
/** A layer's id as swisstopo names it (the same layer outside Switzerland: without its prefix). */
export const swissId = (layerId: string): string => (layerId.startsWith(OUTSIDE_PREFIX) ? layerId.slice(OUTSIDE_PREFIX.length) : layerId);
const DARK_HIDE = /^(hillshade|scree|hachure|pattern_landcover|contour_line)/;
/** The layers of the base map the dark map does not show (the relief: its source is then not loaded at all). */
export const hiddenInDark = (layerId: string): boolean => DARK_HIDE.test(swissId(layerId));
export function makeDarkStyle(base: maplibregl.StyleSpecification): maplibregl.StyleSpecification {
  const style = structuredClone(base);
  for (const layer of style.layers) {
    if (hiddenInDark(layer.id)) {
      layer.layout = { ...(layer.layout || {}), visibility: 'none' };
      continue;
    }
    const paint = layer.paint as Record<string, unknown> | undefined;
    if (!paint) continue;
    // (by swisstopo's ids: road_fill, l1_fill, l2_fill; road_casing, tunnel_road, … and the same layers outside)
    const id = swissId(layer.id);
    const isRoadFill = /(^|_)fill$/.test(id) && layer.type === 'line';
    const isRoadCasing = /road_casing|tunnel_road|pedestrian|footway|parking/.test(id);
    for (const key of Object.keys(paint)) {
      if (!key.endsWith('-color')) continue;
      const f = key === 'text-halo-color' || key === 'icon-halo-color' ? darkHalo
        : key === 'text-color' || key === 'icon-color' ? darkText
        : isRoadFill ? darkRoad : isRoadCasing ? darkRoadCasing : darkGround;
      paint[key] = remapColors(paint[key], f);
    }
  }
  // swisstopo's road number plates are white rasters: drawn dark instead (roadNumberPlate)
  for (const plates of style.layers.filter((l) => swissId(l.id) === 'road_number') as maplibregl.SymbolLayerSpecification[]) {
    plates.layout = { ...(plates.layout || {}), 'icon-image': 'rn|{ref_length}|dark' };
    plates.paint = { ...(plates.paint || {}), 'text-color': '#D6DCEC' };
  }
  return style;
}
// The widths of swisstopo's plates box_white_grey_casing_1…12 (1…12 characters), all 14 px high
const PLATE_W = [12, 18, 22, 28, 34, 38, 44, 50, 54, 60, 66, 72];
/** The dark map's road number plate for the image id "rn|<characters>|dark", as map.addImage() takes it; null for any other id. */
export function roadNumberPlate(id: string): { data: ImageData; ratio: number } | null {
  const w = PLATE_W[Number(/^rn\|(\d+)\|dark$/.exec(id)?.[1]) - 1], h = 14;
  if (!w) return null;
  const ratio = Math.min(3, Math.max(2, Math.ceil(window.devicePixelRatio || 1)));
  const c = document.createElement('canvas');
  c.width = w * ratio; c.height = h * ratio;
  const ctx = c.getContext('2d')!;
  ctx.scale(ratio, ratio);
  ctx.fillStyle = '#262B38'; ctx.strokeStyle = '#5B6478'; ctx.lineWidth = 1;
  ctx.beginPath(); ctx.roundRect(.5, .5, w - 1, h - 1, 2); ctx.fill(); ctx.stroke();
  return { data: ctx.getImageData(0, 0, c.width, c.height), ratio };
}
