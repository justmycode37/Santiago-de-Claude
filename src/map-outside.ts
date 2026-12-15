// Clones swisstopo's shared style layers onto the OpenMapTiles outside source (docs/map-terrain.md, "Beyond the border").
import { OUTSIDE_PREFIX } from './map-style.ts';
import { OUTSIDE, OUTSIDE_SCHEME, OUTSIDE_SOURCE, PHOTO_SCHEME, SWISS_SCHEME } from './map-outside-source.ts';

export { OUTSIDE, OUTSIDE_SCHEME, OUTSIDE_SOURCE, PHOTO_SCHEME, SWISS_SCHEME };
export const SWISS_GROUND = 'swiss_ground';

type Layer = maplibregl.LayerSpecification;
type SourceLayer = Layer & { source: string; 'source-layer'?: string; filter?: unknown };

const SHARED = new Set(['water', 'waterway', 'landcover', 'landuse', 'mountain_peak', 'park', 'boundary', 'aeroway', 'transportation',
  'building', 'water_name', 'transportation_name', 'place', 'poi', 'aerodrome_label']);
const NOTHING_OUTSIDE = new Set(['hazard']);
const ROUTE = ['match', ['get', 'class'], ['motorway', 'trunk'], 5, 'primary', 6, 'secondary', 7, 'tertiary', 8,
  'rail', ['case', ['has', 'service'], 0, 99], 0];
const RANK = ['coalesce', ['get', 'rank'], 99];
const POPULATION = ['case', ['<=', RANK, 8], 100000, ['<=', RANK, 11], 40000, ['<=', RANK, 12], 6000, 1500];
const POI_NAMES: Record<string, string> = { railway_station: 'station', subway_stop: 'subway' };
const MORE_GREEN = ['wood', 'garden', 'village_green'];
const ROAD_WORKS = ['motorway_construction', 'trunk_construction', 'primary_construction', 'secondary_construction', 'tertiary_construction',
  'minor_construction', 'service_construction', 'track_construction', 'busway_construction', 'raceway_construction'];

function isExpression(f: unknown): boolean {
  if (typeof f === 'boolean') return true;
  if (!Array.isArray(f) || !f.length) return false;
  switch (f[0]) {
    case 'has': return f.length >= 2 && f[1] !== '$id' && f[1] !== '$type';
    case 'in': return f.length >= 3 && (typeof f[1] !== 'string' || Array.isArray(f[2]));
    case '!in': case '!has': case 'none': return false;
    case '==': case '!=': case '>': case '>=': case '<': case '<=': return f.length !== 3 || Array.isArray(f[1]) || Array.isArray(f[2]);
    case 'any': case 'all': return f.slice(1).every((c) => typeof c === 'boolean' || isExpression(c));
    default: return true;
  }
}
const both = (f: unknown, more: unknown) => (f == null ? more : Array.isArray(f) && f[0] === 'all' ? [...f, more] : ['all', f, more]);
const isGet = (v: unknown, name: string) => Array.isArray(v) && v.length === 2 && v[0] === 'get' && v[1] === name;
function rewrite(v: unknown, swap: (v: unknown) => unknown): unknown {
  const other = swap(v);
  if (other !== undefined) return other;
  if (Array.isArray(v)) return v.map((x) => rewrite(x, swap));
  if (v && typeof v === 'object') {
    const o: Record<string, unknown> = {};
    for (const k in v) o[k] = rewrite((v as Record<string, unknown>)[k], swap);
    return o;
  }
  return v;
}

function outsideLayer(layer: Layer): Layer | null {
  const kind = (layer as SourceLayer)['source-layer'];
  if (!kind || !SHARED.has(kind) || NOTHING_OUTSIDE.has(layer.id)) return null;
  const out = rewrite(layer, (v) => {
    if (isGet(v, 'is_route')) return ROUTE;
    if (isGet(v, 'population')) return POPULATION;
    if (isGet(v, 'direction')) return ['coalesce', v, 0];
    if (Array.isArray(v) && v.length === 3 && /^[<>]=?$/.test(String(v[0])) && isGet(v[2], 'ele')) return [v[0], v[1], ['coalesce', v[2], 0]];
    if (kind === 'poi' && typeof v === 'string' && POI_NAMES[v]) return POI_NAMES[v];
    if (kind === 'landcover' && Array.isArray(v) && v.includes('forest') && !v.includes('wood') && v.every((x) => typeof x === 'string')) return [...v, ...MORE_GREEN];
    return undefined;
  }) as SourceLayer;
  out.id = OUTSIDE_PREFIX + layer.id;
  out.source = OUTSIDE_SOURCE;
  if (kind === 'transportation' && layer.type === 'line') {
    out.filter = both(out.filter, isExpression(out.filter ?? true) ? ['!', ['in', ['get', 'class'], ['literal', ROAD_WORKS]]] : ['!in', 'class', ...ROAD_WORKS]);
  }
  if (kind === 'poi' && layer.type === 'symbol') {
    out.filter = both(out.filter, isExpression(out.filter ?? true) ? ['!=', ['get', 'class'], 'castle'] : ['!=', 'class', 'castle']);
    ((out.layout ??= {}) as Record<string, unknown>)['symbol-sort-key'] ??= ['match', ['get', 'class'], ['railway', 'bus'], 0, 1];
  }
  return out as Layer;
}

// Raise outside station labels above local POIs/towns (under city/country place labels) and hide text before zoom threshold.
function stationsFirst(names: Layer[]): Layer[] {
  const kind = (l: Layer) => (l as SourceLayer)['source-layer'], at = names.findLastIndex((l) => kind(l) === 'poi');
  if (at < 0) return names;
  let top = names.length;
  while (top > at + 1 && kind(names[top - 1]) === 'place') top--;
  const stations = structuredClone(names[at]) as maplibregl.SymbolLayerSpecification;
  const seen = stations.paint?.['text-opacity'] as unknown, field = stations.layout?.['text-field'];
  if (field != null && Array.isArray(seen) && seen[0] === 'step' && Array.isArray(seen[1]) && seen[1][0] === 'zoom' && typeof seen[3] === 'number') {
    stations.layout = { ...stations.layout, 'text-field': ['step', ['zoom'], '', seen[3], field] as maplibregl.ExpressionSpecification };
  }
  return [...names.slice(0, at), ...names.slice(at + 1, top), stations, ...names.slice(top)];
}

export function swissSource(style: maplibregl.StyleSpecification): string | null {
  return (style.layers.find((l) => (l as SourceLayer)['source-layer'] === 'transportation') as SourceLayer | undefined)?.source ?? null;
}

export function withOutside(style: maplibregl.StyleSpecification, plain?: maplibregl.StyleSpecification | null): maplibregl.StyleSpecification {
  const base = swissSource(style);
  if (!base || style.sources[OUTSIDE_SOURCE]) return style;
  const out = structuredClone(style);
  out.sources[OUTSIDE_SOURCE] = { type: 'vector', tiles: [`${OUTSIDE_SCHEME}://{z}/{x}/{y}`], minzoom: 0, maxzoom: OUTSIDE.maxzoom };
  const photos = out.layers.some((l) => l.type === 'raster');
  const borrowed = photos && plain ? plain.layers.filter((l) => l.id.startsWith(OUTSIDE_PREFIX)).map((l) => structuredClone(l)) : null;
  const made = borrowed ?? style.layers.filter((l) => (l as SourceLayer).source === base).map(outsideLayer).filter((l): l is Layer => !!l);
  const ground = made.filter((l) => l.type !== 'symbol');
  const names = borrowed ? made.filter((l) => l.type === 'symbol') : stationsFirst(made.filter((l) => l.type === 'symbol'));
  const background = out.layers.find((l) => l.type === 'background') as maplibregl.BackgroundLayerSpecification | undefined;
  const land = borrowed && plain?.layers.find((l) => l.type === 'background');
  if (background && land) background.paint = structuredClone(land.paint) as maplibregl.BackgroundLayerSpecification['paint'];
  const mask: maplibregl.FillLayerSpecification = {
    id: SWISS_GROUND, type: 'fill', source: base, 'source-layer': 'administrative_unit', filter: ['in', 'iso_a2', 'CH', 'LI'],
    paint: { 'fill-color': background?.paint?.['background-color'] ?? '#fcfcfc', 'fill-antialias': false },
  };
  const under = photos ? ground : [...ground, mask], layers: Layer[] = [];
  let laid = false, named = false;
  for (const l of out.layers) {
    if (!laid && l.type !== 'background') { layers.push(...under); laid = true; }
    if (!named && l.type === 'symbol') { layers.push(...names); named = true; }
    layers.push(l);
  }
  if (!laid) layers.push(...under);
  if (!named) layers.push(...names);
  out.layers = layers;
  return out;
}

export const outsideStopLayers = (style: maplibregl.StyleSpecification): string[] =>
  style.layers.filter((l) => l.id.startsWith(OUTSIDE_PREFIX) && (l as SourceLayer)['source-layer'] === 'poi').map((l) => l.id);
