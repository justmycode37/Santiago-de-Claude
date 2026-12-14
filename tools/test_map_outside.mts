// Tests for the base map outside Switzerland: the one style made of swisstopo's (src/map-outside.ts withOutside()),
// the dark map's rules on it (src/map-style.ts), and the border tiles' names taken out inside Switzerland
// (src/vector-lines.ts withoutInside()). Offline; exit code 1 on any failure.
//
//   node tools/test_map_outside.mts
import { OUTSIDE, OUTSIDE_SCHEME, OUTSIDE_SOURCE, PHOTO_SCHEME, SWISS_BOUNDS, SWISS_GROUND, SWISS_SCHEME, outsideStopLayers, swissSource, withOutside } from '../src/map-outside.ts';
import { OUTSIDE_PREFIX, hiddenInDark, makeDarkStyle, swissId } from '../src/map-style.ts';
import { tileRings, withoutInside } from '../src/vector-lines.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);
type Style = maplibregl.StyleSpecification;
type Any = Record<string, any>;

// ---- a style in the shape of swisstopo's: a background, relief of a source of its own, ground, names ----
const BASE = 'base_v1.0.0';
const style = {
  version: 8, glyphs: 'https://vectortiles.geo.admin.ch/fonts/{fontstack}/{range}.pbf', sprite: 'https://vectortiles.geo.admin.ch/styles/x/sprite/sprite',
  sources: {
    [BASE]: { type: 'vector', tiles: ['https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf'], minzoom: 0, maxzoom: 14 },
    relief: { type: 'vector', tiles: ['https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.relief.vt/v1.0.0/{z}/{x}/{y}.pbf'], maxzoom: 12 },
  },
  layers: [
    { id: 'background', type: 'background', paint: { 'background-color': '#f8f8f8' } },
    { id: 'hillshade_light', type: 'fill', source: 'relief', 'source-layer': 'hillshade', paint: { 'fill-color': '#fff' } },
    { id: 'landcover', type: 'fill', source: BASE, 'source-layer': 'landcover', filter: ['in', ['get', 'class'], ['literal', ['forest', 'grass']]], paint: { 'fill-color': '#dfe8d5' } },
    { id: 'contour_line', type: 'line', source: BASE, 'source-layer': 'contour_line', paint: { 'line-color': '#ccc' } },
    { id: 'hazard', type: 'fill', source: BASE, 'source-layer': 'landuse', paint: { 'fill-color': '#f00' } },
    { id: 'water', type: 'fill', source: BASE, 'source-layer': 'water', paint: { 'fill-color': '#d1dde9' } },
    { id: 'road_casing', type: 'line', source: BASE, 'source-layer': 'transportation', filter: ['all', ['in', 'class', 'motorway', 'primary'], ['!=', 'brunnel', 'tunnel']], paint: { 'line-color': '#bbb' } },
    { id: 'road_fill', type: 'line', source: BASE, 'source-layer': 'transportation', filter: ['all', ['==', ['get', 'class'], 'motorway'], ['<=', ['get', 'is_route'], 6]], paint: { 'line-color': '#fff' } },
    { id: 'building', type: 'fill', source: BASE, 'source-layer': 'building', minzoom: 13, paint: { 'fill-color': '#e2e2e2' } },
    { id: 'road_number', type: 'symbol', source: BASE, 'source-layer': 'transportation_name', layout: { 'text-field': '{ref}', 'icon-image': 'box_white_grey_casing_{ref_length}' }, paint: { 'text-color': '#333' } },
    { id: 'poi_stop', type: 'symbol', source: BASE, 'source-layer': 'poi', filter: ['in', ['get', 'subclass'], ['literal', ['railway_station', 'subway_stop', 'tram_stop']]], layout: { 'text-field': ['get', 'name'] }, paint: { 'text-color': '#c00', 'text-opacity': ['step', ['zoom'], 0, 14, 1] } },
    { id: 'lake_name', type: 'symbol', source: BASE, 'source-layer': 'water_name', layout: { 'text-field': ['get', 'name'] }, paint: { 'text-color': '#369' } },
    { id: 'place_city', type: 'symbol', source: BASE, 'source-layer': 'place', layout: { 'text-field': ['get', 'name'], 'text-size': ['step', ['get', 'population'], 12, 50000, 16] }, paint: { 'text-color': '#222', 'text-halo-color': '#fff' } },
  ],
} as unknown as Style;
const before = JSON.stringify(style);
const whole = withOutside(style);
const ids = whole.layers.map((l) => l.id);
const layer = (id: string) => whole.layers.find((l) => l.id === id) as Any;

check(JSON.stringify(style) === before, 'the style given is not changed');
check(swissSource(style) === BASE, 'swisstopo\'s base tile set: the source of its roads');
// ---- sources ----
const sw = whole.sources[BASE] as Any, out = whole.sources[OUTSIDE_SOURCE] as Any;
check(sw.tiles[0] === `${SWISS_SCHEME}://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf` && same(sw.bounds, SWISS_BOUNDS),
  'swisstopo\'s tiles by the app\'s scheme, with the box round its data as bounds');
check((whole.sources.relief as Any).tiles[0].startsWith(SWISS_SCHEME + '://') && same((whole.sources.relief as Any).bounds, SWISS_BOUNDS), 'its relief tiles too');
check(out.type === 'vector' && same(out.tiles, [`${OUTSIDE_SCHEME}://{z}/{x}/{y}`]) && out.maxzoom === OUTSIDE.maxzoom, 'the outside source by the app\'s scheme: no dated address in the style');
check(SWISS_BOUNDS[0] > 5.8 && SWISS_BOUNDS[0] < 5.96 && SWISS_BOUNDS[1] > 45.7 && SWISS_BOUNDS[1] < 45.82 && SWISS_BOUNDS[2] > 10.49 && SWISS_BOUNDS[2] < 10.65 && SWISS_BOUNDS[3] > 47.8 && SWISS_BOUNDS[3] < 47.95,
  `the box is round Switzerland and Liechtenstein (${SWISS_BOUNDS.map((v) => v.toFixed(2)).join(', ')})`);
check(whole.glyphs === style.glyphs && whole.sprite === style.sprite, 'one font address and one icon sheet: swisstopo\'s');
// ---- layers: their order ----
check(same(ids, ['background', 'out_landcover', 'out_water', 'out_road_casing', 'out_road_fill', 'out_building', SWISS_GROUND,
  'hillshade_light', 'landcover', 'contour_line', 'hazard', 'water', 'road_casing', 'road_fill', 'building',
  'out_road_number', 'out_lake_name', 'out_poi_stop', 'out_place_city', 'road_number', 'poi_stop', 'lake_name', 'place_city']),
  'background, the outside ground, Switzerland\'s shape, swisstopo\'s ground, the outside names, swisstopo\'s names');
check(ids.indexOf('out_poi_stop') > ids.indexOf('out_lake_name') && ids.indexOf('poi_stop') < ids.indexOf('lake_name'),
  'outside, a station\'s name stays over a water\'s (not over a city\'s); swisstopo\'s own order is kept');
check(same(layer('out_poi_stop').layout['text-field'], ['step', ['zoom'], '', 14, ['get', 'name']]) && same(layer('poi_stop').layout['text-field'], ['get', 'name']),
  '… and has no name before the zoom it is shown from, so an unseen one takes no other name\'s place');
check(!ids.includes('out_contour_line') && !ids.includes('out_hazard') && !ids.includes('out_hillshade_light'), 'nothing outside for what only swisstopo has (contour lines, hazard areas, relief)');
check(same(whole.layers.filter((l) => !l.id.startsWith(OUTSIDE_PREFIX) && l.id !== SWISS_GROUND), style.layers), 'swisstopo\'s own layers are as they were');
check(whole.layers.filter((l) => l.id.startsWith(OUTSIDE_PREFIX)).every((l) => (l as Any).source === OUTSIDE_SOURCE), 'every outside layer draws the outside source');
const mask = layer(SWISS_GROUND);
check(mask.type === 'fill' && mask.source === BASE && mask['source-layer'] === 'administrative_unit' && same(mask.filter, ['in', 'iso_a2', 'CH', 'LI'])
  && mask.paint['fill-color'] === '#f8f8f8' && mask.paint['fill-antialias'] === false, 'Switzerland\'s shape: swisstopo\'s own polygons of CH and LI, in the background\'s colour');
// ---- where the two schemas differ ----
check(JSON.stringify(layer('out_landcover').filter).includes('"forest","grass","wood","garden","village_green"'), 'woods: OpenMapTiles\' names added to swisstopo\'s');
check(!JSON.stringify(layer('out_road_fill')).includes('is_route') && JSON.stringify(layer('out_road_fill').filter).includes('"motorway","trunk"'), 'a road\'s class stands in for swisstopo\'s mark of the main networks');
check(same(layer('out_road_fill').filter.at(-1), ['!', ['in', ['get', 'class'], ['literal', (layer('out_road_fill').filter.at(-1) as Any)[1][2][1]]]])
  && (layer('out_road_fill').filter.at(-1) as Any)[1][2][1].includes('motorway_construction'), 'roads being built are not drawn as roads (a filter written as an expression)');
check(layer('out_road_casing').filter.at(-1)[0] === '!in' && layer('out_road_casing').filter.at(-1)[1] === 'class' && layer('out_road_casing').filter.at(-1).includes('primary_construction')
  && layer('out_road_casing').filter.length === 4, '… and one in the older form stays in the older form');
check(JSON.stringify(layer('out_poi_stop').filter).includes('["station","subway","tram_stop"]'), 'stations and underground stops by OpenMapTiles\' names');
check(same(layer('out_poi_stop').filter.at(-1), ['!=', ['get', 'class'], 'castle']) && same(layer('out_poi_stop').layout['symbol-sort-key'], ['match', ['get', 'class'], ['railway', 'bus'], 0, 1])
  && !('symbol-sort-key' in layer('poi_stop').layout), 'outside: no castles (every palace is one), and a stop\'s name stays over a sight\'s');
check(!JSON.stringify(layer('out_place_city')).includes('population') && JSON.stringify(layer('out_place_city')).includes('"rank"'), 'a place\'s size from its rank');
check(same(outsideStopLayers(whole), ['out_poi_stop']) && outsideStopLayers(style).length === 0, 'the layers of the outside stops (for a tap on one)');
check(withOutside(whole) === whole, 'made once: a style that has the outside source is returned as it is');
const none = { version: 8, sources: {}, layers: [{ id: 'background', type: 'background' }] } as unknown as Style;
check(withOutside(none) === none, 'a style without swisstopo\'s base tile set is returned as it is');

// ---- the satellite view: the photos lie over the outside ground, no fill ----
const sat = structuredClone(style) as Any;
sat.sources.photos = { type: 'raster', tiles: ['https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/{z}/{x}/{y}.jpeg'] };
sat.layers = [{ id: 'background', type: 'background', paint: { 'background-color': '#999' } }, { id: 'photos', type: 'raster', source: 'photos' }, ...sat.layers.slice(6)];
const satIds = withOutside(sat as Style).layers.map((l: { id: string }) => l.id);
check(same(satIds, ['background', 'out_road_casing', 'out_road_fill', 'out_building', 'photos', 'road_casing', 'road_fill', 'building',
  'out_road_number', 'out_lake_name', 'out_poi_stop', 'out_place_city', 'road_number', 'poi_stop', 'lake_name', 'place_city']), 'with photos: the outside ground under them, and no fill over it');

// with the plain map given: its outside layers (all its ground, its names), the photos by the app's scheme
const satWhole = withOutside(sat as Style, whole);
check(same(satWhole.layers.map((l: { id: string }) => l.id), ['background', 'out_landcover', 'out_water', 'out_road_casing', 'out_road_fill', 'out_building', 'photos', 'road_casing', 'road_fill', 'building',
  'out_road_number', 'out_lake_name', 'out_poi_stop', 'out_place_city', 'road_number', 'poi_stop', 'lake_name', 'place_city']), 'with photos and the plain map: the plain map\'s outside layers under and over them');
check(same(satWhole.layers.find((l: { id: string }) => l.id === 'out_water'), layer('out_water')) && same(withOutside(sat as Style, makeDarkStyle(whole)).layers.find((l: { id: string }) => l.id === 'out_water'), makeDarkStyle(whole).layers.find((l) => l.id === 'out_water')),
  '… as the plain map has them, light or dark');
check((satWhole.layers[0] as Any).paint['background-color'] === '#f8f8f8' && (withOutside(sat as Style).layers[0] as Any).paint['background-color'] === '#999', '… on the plain map\'s background');
check((satWhole.sources.photos as Any).tiles[0] === PHOTO_SCHEME + '://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/{z}/{x}/{y}.jpeg' && (sat.sources.photos.tiles[0] as string).startsWith('https:'),
  'the photos by the app\'s scheme: none asked for beyond the border');

// ---- the dark map ----
check(swissId('out_road_fill') === 'road_fill' && swissId('road_fill') === 'road_fill' && swissId('outline') === 'outline', 'an outside layer\'s id without its prefix is swisstopo\'s');
check(hiddenInDark('out_hillshade_light') && hiddenInDark('out_contour_line') && !hiddenInDark('out_water') && !hiddenInDark(SWISS_GROUND), 'the dark map hides the same layers outside');
const dark = makeDarkStyle(whole);
const d = (id: string) => dark.layers.find((l) => l.id === id) as Any;
check(d(SWISS_GROUND).paint['fill-color'] === d('background').paint['background-color'] && d(SWISS_GROUND).paint['fill-color'] !== '#f8f8f8', 'dark: Switzerland\'s shape in the dark background\'s colour');
for (const id of ['water', 'road_casing', 'road_fill', 'building', 'place_city', 'poi_stop']) {
  check(same(d('out_' + id).paint, d(id).paint) && !same(d(id).paint, layer(id).paint), `dark: ${id} has the same colours outside as inside`);
}
check(d('out_road_number').layout['icon-image'] === 'rn|{ref_length}|dark' && d('road_number').layout['icon-image'] === 'rn|{ref_length}|dark', 'dark: the road numbers\' dark plates on both');

// ---- a border tile without its names inside Switzerland ----
const varint = (n: number): number[] => { const o = []; while (n > 127) { o.push((n & 127) | 128); n = Math.floor(n / 128); } o.push(n); return o; };
const field = (f: number, bytes: number[]) => [...varint((f << 3) | 2), ...varint(bytes.length), ...bytes];
const str = (s: string) => [...new TextEncoder().encode(s)];
const zz = (n: number) => (n << 1) ^ (n >> 31);
const path = (pts: [number, number][], close: boolean) => {
  const o = [...varint((1 << 3) | 1), ...varint(zz(pts[0][0])), ...varint(zz(pts[0][1]))];
  if (pts.length > 1) o.push(...varint(((pts.length - 1) << 3) | 2));
  for (let i = 1; i < pts.length; i++) o.push(...varint(zz(pts[i][0] - pts[i - 1][0])), ...varint(zz(pts[i][1] - pts[i - 1][1])));
  return close ? [...o, ...varint((1 << 3) | 7)] : o;
};
const feature = (type: 1 | 2 | 3, pts: [number, number][], id: number) => field(2, [0x08, ...varint(id), ...field(2, [0, 0]), 0x18, type, ...field(4, path(pts, type === 3))]);
const tail = (extent = 4096) => [...field(3, str('k')), ...field(4, field(1, str('v'))), 0x28, ...varint(extent), 0x78, 2];
const made = (name: string, features: number[][], extent?: number) => field(3, [...field(1, str(name)), ...features.flat(), ...tail(extent)]);
// Switzerland: the left half of the tile (x < 2048), in units of 4096
const rings = [[-128, -128, 2048, -128, 2048, 4224, -128, 4224]];
const IN: [number, number] = [500, 500], OUT: [number, number] = [3000, 500];
const sq = (p: [number, number]): [number, number][] => [p, [p[0] + 50, p[1]], [p[0] + 50, p[1] + 50], [p[0], p[1] + 50]];
const road: [number, number][] = [[100, 100], [1000, 100], [3900, 100]]; // (starts inside, its middle vertex inside)
const roadOut: [number, number][] = [[100, 200], [3000, 200], [3900, 200]]; // (starts inside, its middle vertex outside)
const layers = {
  transportation: made('transportation', [feature(2, road, 1), feature(2, roadOut, 2)]),
  water: made('water', [feature(3, sq(IN), 3)]),
  poi: made('poi', [feature(1, [IN], 4), feature(1, [OUT], 5), feature(1, [[1000, 3000]], 6)]),
  place: made('place', [feature(1, [IN], 7)]),
  transportation_name: made('transportation_name', [feature(2, road, 8), feature(2, roadOut, 9)]),
  building: made('building', [feature(3, sq(IN), 10), feature(3, sq(OUT), 11)]),
  housenumber: made('housenumber', [feature(1, [[1000, 1000]], 12), feature(1, [[6000, 1000]], 13)], 8192), // (a layer of another extent)
};
const tile = new Uint8Array(Object.values(layers).flat());
const want = new Uint8Array([
  ...layers.transportation, ...layers.water,
  ...made('poi', [feature(1, [OUT], 5)]),
  ...made('place', []),
  ...made('transportation_name', [feature(2, roadOut, 9)]),
  ...made('building', [feature(3, sq(OUT), 11)]),
  ...made('housenumber', [feature(1, [[6000, 1000]], 13)], 8192),
]);
const cut = withoutInside(tile, rings, 4096);
check(same([...cut], [...want]), `inside Switzerland: no names, icons, house numbers, road names or buildings; roads, water and everything outside kept (${tile.length} → ${cut.length} bytes)`);
check(withoutInside(tile, [], 4096) === tile, 'no polygons: the tile as it is');
check(withoutInside(new Uint8Array([...layers.transportation, ...layers.water]), rings, 4096).length === layers.transportation.length + layers.water.length, 'nothing to take out: the same bytes');
check(same([...withoutInside(want, rings, 4096)], [...want]), 'done twice: nothing more goes');
check(tileRings(cut, 'building', 'k', new Set(['v'])).rings.length === 1, 'what is left is still a tile that reads');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
