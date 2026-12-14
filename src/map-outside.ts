// The base map outside Switzerland (docs/dach/basemap-check.md). swisstopo's tiles end at the border of Switzerland
// and Liechtenstein, at every zoom. Beyond it the map is drawn from a second set of vector tiles in OpenMapTiles'
// schema, which swisstopo's own schema is derived from: the same layer names, mostly the same properties. So the
// layers drawn outside are swisstopo's own layers, pointed at that source and adapted where the two differ
// (outsideLayers()): one look on both sides of the border, the same fonts and icons (no second icon sheet, no second
// font address), and the dark map's rules hold for both (src/map-style.ts).
//
// One style (withOutside()), from the bottom: the background; the outside layers that are drawn into the ground
// (fills and lines); a fill in the shape of Switzerland and Liechtenstein in the background's colour (`swiss_ground`,
// from the polygons swisstopo's own tiles carry: exactly where its data ends, no file of ours); swisstopo's fills
// and lines; the outside names and icons; swisstopo's names and icons. Which tiles are fetched is src/map-tiles.ts.
//
// The satellite view is swisstopo's aerial photos, and those are of Switzerland and Liechtenstein (beyond the border
// its tiles have a strip of photos, then a coarse satellite picture to about zoom 12, then white, and errors from
// about 4°E, 11.6°E, 45.1°N and 48.9°N on). So that view shows the photos in the tiles swisstopo's data is in, and
// the plain map everywhere else: the plain map's outside layers lie under the photos, and a photo tile beyond the
// border is answered see-through (src/map-tiles.ts), without a request.
//
// Which tile set that is, is said in one place: src/map-outside-source.ts.
import { OUTSIDE_PREFIX } from './map-style.ts';
import { BORDER_H, BORDER_W, BORDER_X, BORDER_Y, BORDER_ZOOM } from './map-border-data.ts';
import { tileLat, tileLng } from './geo.ts';
import { OUTSIDE } from './map-outside-source.ts';

export { OUTSIDE };
/** The outside source's id in the style, and the addresses the style names for the two base maps' tiles: schemes of
 *  the app's own (src/map-tiles.ts answers them), so a tile the other base map covers is never fetched. */
export const OUTSIDE_SOURCE = 'outside';
export const SWISS_SCHEME = 'swissbase', OUTSIDE_SCHEME = 'outbase', PHOTO_SCHEME = 'swissphoto';
/** The fill in the shape of Switzerland and Liechtenstein that hides the outside base map under swisstopo's. */
export const SWISS_GROUND = 'swiss_ground';

type Layer = maplibregl.LayerSpecification;
type SourceLayer = Layer & { source: string; 'source-layer'?: string; filter?: unknown };

/** The layers of OpenMapTiles' schema the outside source has (those of swisstopo's style on any other are left out:
 *  contour lines, spot heights, dams and the like, which only swisstopo has). */
const SHARED = new Set(['water', 'waterway', 'landcover', 'landuse', 'mountain_peak', 'park', 'boundary', 'aeroway', 'transportation',
  'building', 'water_name', 'transportation_name', 'place', 'poi', 'aerodrome_label']);
/** swisstopo's layers that find nothing in the outside source (its hazard areas). */
const NOTHING_OUTSIDE = new Set(['hazard']);

// ---- where the two schemas differ ----
/** swisstopo marks the roads and tracks of the main networks (`is_route`: its layers show only those when zoomed
 *  out). OpenMapTiles has no such mark: the road's class stands in for it, and a track that is not a siding. */
const ROUTE = ['match', ['get', 'class'], ['motorway', 'trunk'], 5, 'primary', 6, 'secondary', 7, 'tertiary', 8,
  'rail', ['case', ['has', 'service'], 0, 99], 0];
/** swisstopo sizes a place's name by its population. OpenMapTiles gives a rank instead (1 the largest; towns 7–12,
 *  villages 11 and up). */
const RANK = ['coalesce', ['get', 'rank'], 99];
const POPULATION = ['case', ['<=', RANK, 8], 100000, ['<=', RANK, 11], 40000, ['<=', RANK, 12], 6000, 1500];
/** A stop's and a station's kind: swisstopo's name → OpenMapTiles'. */
const POI_NAMES: Record<string, string> = { railway_station: 'station', subway_stop: 'subway' };
/** Woods and green that swisstopo names otherwise (its lists of land cover are added to). */
const MORE_GREEN = ['wood', 'garden', 'village_green'];
/** Roads being built: OpenMapTiles has them as classes of their own, which swisstopo's road layers would draw as roads. */
const ROAD_WORKS = ['motorway_construction', 'trunk_construction', 'primary_construction', 'secondary_construction', 'tertiary_construction',
  'minor_construction', 'service_construction', 'track_construction', 'busway_construction', 'raceway_construction'];

/** Whether a filter is written as an expression (else in the older form, ["in", "class", …]): as MapLibre tells them
 *  apart, since a filter is one or the other throughout. */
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
/** `f` and `more` (one of them may be missing). */
function both(f: unknown, more: unknown): unknown {
  if (f == null) return more;
  return Array.isArray(f) && f[0] === 'all' ? [...f, more] : ['all', f, more];
}
/** A value of the style with every part `swap` gives another value for replaced by it (undefined: kept, and looked into). */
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
const isGet = (v: unknown, name: string) => Array.isArray(v) && v.length === 2 && v[0] === 'get' && v[1] === name;

/** One of swisstopo's layers as it is drawn from the outside source, or null when that source has nothing for it. */
function outsideLayer(layer: Layer): Layer | null {
  const from = layer as SourceLayer;
  const kind = from['source-layer'];
  if (!kind || !SHARED.has(kind) || NOTHING_OUTSIDE.has(layer.id)) return null;
  const swap = (v: unknown): unknown => {
    if (isGet(v, 'is_route')) return ROUTE;
    if (isGet(v, 'population')) return POPULATION;
    // (numbers swisstopo always has and reckons with: a name's direction, a peak's height compared)
    if (isGet(v, 'direction')) return ['coalesce', v, 0];
    if (Array.isArray(v) && v.length === 3 && /^[<>]=?$/.test(String(v[0])) && isGet(v[2], 'ele')) return [v[0], v[1], ['coalesce', v[2], 0]];
    if (kind === 'poi' && typeof v === 'string' && POI_NAMES[v]) return POI_NAMES[v];
    // (a list of land cover with swisstopo's "forest" in it and not OpenMapTiles' "wood")
    if (kind === 'landcover' && Array.isArray(v) && v.includes('forest') && !v.includes('wood') && v.every((x) => typeof x === 'string')) return [...v, ...MORE_GREEN];
    return undefined;
  };
  const out = rewrite(layer, swap) as SourceLayer;
  out.id = OUTSIDE_PREFIX + layer.id;
  out.source = OUTSIDE_SOURCE;
  if (kind === 'transportation' && layer.type === 'line') {
    out.filter = both(out.filter, isExpression(out.filter ?? true) ? ['!', ['in', ['get', 'class'], ['literal', ROAD_WORKS]]] : ['!in', 'class', ...ROAD_WORKS]);
  }
  if (kind === 'poi' && layer.type === 'symbol') {
    // swisstopo draws its castles as large as its stations. OpenStreetMap's are every palace and manor (293 in the
    // middle of Vienna, each taking the place of a stop's name): not drawn outside
    out.filter = both(out.filter, isExpression(out.filter ?? true) ? ['!=', ['get', 'class'], 'castle'] : ['!=', 'class', 'castle']);
    // … and where two meet, a stop stays over a park's, a church's or a sight's name (the lower number first)
    const layout = (out.layout ??= {}) as Record<string, unknown>;
    layout['symbol-sort-key'] ??= ['match', ['get', 'class'], ['railway', 'bus'], 0, 1];
  }
  return out as Layer;
}

/**
 * The outside names in the order they are drawn in, which is the order they give way in when two meet (the later one
 * stays). swisstopo lets a town's, a lake's or a park's name stay over a station's: it sets its names by hand, clear
 * of its stations. OpenStreetMap names every pond, fountain and harbour basin, and a town's name sits on its middle,
 * where its station often is (Konstanz's name went for the town's and its harbour's). So outside, the stations'
 * layer (the last one of stops) goes up to just under the names the style ends with, the cities' and countries'.
 * swisstopo places a station's name at every zoom and shows it from one zoom on (its opacity): outside there is no
 * name before that zoom, so that an unseen one takes no town's place.
 */
function stationsFirst(names: Layer[]): Layer[] {
  const kind = (l: Layer) => (l as SourceLayer)['source-layer'];
  const at = names.findLastIndex((l) => kind(l) === 'poi');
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

/** The id of swisstopo's base tile set in a style of its (the normal and the satellite style name it differently):
 *  the source of its roads. */
export function swissSource(style: maplibregl.StyleSpecification): string | null {
  const roads = style.layers.find((l) => (l as SourceLayer)['source-layer'] === 'transportation') as SourceLayer | undefined;
  return roads ? roads.source : null;
}
/** The box round swisstopo's data [west, south, east, north], as a source's `bounds`: no tile beyond it is made at all. */
export const SWISS_BOUNDS: [number, number, number, number] = [tileLng(BORDER_X, BORDER_ZOOM), tileLat(BORDER_Y + BORDER_H, BORDER_ZOOM),
  tileLng(BORDER_X + BORDER_W, BORDER_ZOOM), tileLat(BORDER_Y, BORDER_ZOOM)];

/**
 * A style of swisstopo's (with its tile sets written in: src/tilejson.ts) made into the map of the whole area:
 * swisstopo inside Switzerland and Liechtenstein exactly as it is, the outside source beyond. The style given is
 * not changed. A style without swisstopo's base tile set is returned as it is.
 * `plain`: for the satellite style, the plain map made by this (of the theme shown): its outside layers are the
 * ones drawn beyond the photos (without it, the satellite style's own few lines and names).
 */
export function withOutside(style: maplibregl.StyleSpecification, plain?: maplibregl.StyleSpecification | null): maplibregl.StyleSpecification {
  const base = swissSource(style);
  if (!base || style.sources[OUTSIDE_SOURCE]) return style;
  const out = structuredClone(style);
  // swisstopo's tiles through the app's scheme (none fetched beyond the border), and none made beyond its box
  for (const src of Object.values(out.sources)) {
    if (src.type !== 'vector' || !src.tiles?.length || !/^https:\/\/vectortiles\./.test(src.tiles[0])) continue;
    src.tiles = [src.tiles[0].replace(/^https:/, SWISS_SCHEME + ':')];
    src.bounds = SWISS_BOUNDS;
  }
  out.sources[OUTSIDE_SOURCE] = { type: 'vector', tiles: [`${OUTSIDE_SCHEME}://{z}/{x}/{y}`], minzoom: 0, maxzoom: OUTSIDE.maxzoom };
  // The satellite view: swisstopo's photos lie over the outside ground and hide it as the fill does in the plain map;
  // beyond the tiles of the border they are see-through, and the plain map shows.
  const photos = out.layers.some((l) => l.type === 'raster');
  if (photos) {
    for (const src of Object.values(out.sources)) {
      if (src.type === 'raster' && src.tiles?.length && /^https:\/\/wmts\./.test(src.tiles[0])) src.tiles = [src.tiles[0].replace(/^https:/, PHOTO_SCHEME + ':')];
    }
  }
  const borrowed = photos && plain ? plain.layers.filter((l) => l.id.startsWith(OUTSIDE_PREFIX)).map((l) => structuredClone(l)) : null;
  const made = borrowed ?? style.layers.filter((l) => (l as SourceLayer).source === base).map(outsideLayer).filter((l): l is Layer => !!l);
  const ground = made.filter((l) => l.type !== 'symbol'), names = borrowed ? made.filter((l) => l.type === 'symbol') : stationsFirst(made.filter((l) => l.type === 'symbol'));
  const background = out.layers.find((l) => l.type === 'background') as maplibregl.BackgroundLayerSpecification | undefined;
  // (beyond the photos the plain map's land is its background's colour, not the grey the photos lie on)
  const land = borrowed && plain?.layers.find((l) => l.type === 'background');
  if (background && land) background.paint = structuredClone(land.paint) as maplibregl.BackgroundLayerSpecification['paint'];
  const mask: maplibregl.FillLayerSpecification = {
    id: SWISS_GROUND, type: 'fill', source: base, 'source-layer': 'administrative_unit', filter: ['in', 'iso_a2', 'CH', 'LI'],
    paint: { 'fill-color': background?.paint?.['background-color'] ?? '#fcfcfc', 'fill-antialias': false },
  };
  const under = photos ? ground : [...ground, mask];
  const layers: Layer[] = [];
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

/** The layers of a style made by withOutside() that draw the outside source's stops and stations (its `poi` layer:
 *  class "railway" with subclass station, halt, tram_stop or subway; class "bus" with bus_stop; a `name`, no id).
 *  For a tap on one (src/app/platforms.ts): inside Switzerland swisstopo's stops carry the station's number. */
export const outsideStopLayers = (style: maplibregl.StyleSpecification): string[] =>
  style.layers.filter((l) => l.id.startsWith(OUTSIDE_PREFIX) && (l as SourceLayer)['source-layer'] === 'poi').map((l) => l.id);
