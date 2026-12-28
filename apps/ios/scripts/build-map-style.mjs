// The map's ground: swisstopo's light base map (the web app's, apps/web/src/map-style.ts) in the app's own colours, light and dark,
// and its satellite map.
//
//   node apps/ios/scripts/build-map-style.mjs
//       fetches swisstopo's style and writes Santiago/Resources/Data/Map/ground-light.json, ground-dark.json and
//       ground-satellite.json
//
// What is drawn at which zoom, and how wide, stays swisstopo's. The colours are ours: their values stand in
// ground-colours.json beside the styles, which layer has which below. A layer that is not there stops the script, so that a
// new version of the style cannot bring a colour of its own. Stops, stations, offices and
// firms go out: the app draws its own places. Names lie over everything else, and between the two is where the app puts its own:
// under "slot-shapes" the lines and areas of its layers.
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HOST = 'https://vectortiles.geo.admin.ch',
  out = join(dirname(fileURLToPath(import.meta.url)), '../Santiago/Resources/Data/Map');
const json = async (url) => {
  const r = await fetch(url);
  if (!r.ok) throw new Error(`${r.status} ${url}`);
  return r.json();
};

// name: [light, dark]. The world in 3D colours its land from the same file.
const C = JSON.parse(readFileSync(join(out, 'ground-colours.json'), 'utf8'));
// (a colour of the table is "@name" inside an expression: "water" is also a class of swisstopo's)
const at = (v) => (typeof v === 'string' && Object.hasOwn(C, v) ? `@${v}` : v);
const by = (key, cases, other) => ['match', ['get', key], ...cases.flatMap(([k, v]) => [k, at(v)]), at(other)];
const fast = ['motorway', 'trunk', 'primary'];
const casing = { 'line-color': by('class', [[fast, 'mainEdge']], 'roadEdge') };
const bridge = {
  'line-color': by(
    'class',
    [
      [['rail', 'path', 'track', 'footway'], by('subclass', [['funicular', 'clear']], 'ground')],
      [fast, 'main'],
    ],
    'road',
  ),
};
const rail = { 'line-color': by('class', [['transit', 'tram']], 'rail') },
  label = { 'text-color': 'ink', 'text-halo-color': 'halo' },
  soft = { 'text-color': 'soft', 'text-halo-color': 'halo' };
const waterName = { 'text-color': 'waterInk', 'text-halo-color': 'halo' },
  peak = { ...label, 'icon-color': 'ink', 'icon-halo-color': 'halo' };

const PAINT = {
  background: { 'background-color': 'ground' },
  hillshade_grey: {},
  hillshade_yellow: {},
  scree_z17: {},
  scree_z15: {},
  scree_z13: {},
  scree_z11: {},
  pattern_landcover: {},
  contour_line: { 'line-color': by('class', [[['ice', 'water'], 'waterEdge']], 'contour') },
  contour_line_blue: { 'line-color': 'waterEdge' },
  hachure: { 'fill-color': 'rock' },
  landcover: {
    'fill-color': by(
      'class',
      [
        [['ice', 'glacier', 'wetland'], 'ice'],
        ['sand', 'bare'],
      ],
      'green',
    ),
  },
  landcover_casing: { 'line-color': 'greenEdge' },
  landuse: {
    'fill-color': by(
      'class',
      [
        ['pitch', 'pitch'],
        [['landfill', 'quarry'], 'bare'],
        ['parking', 'road'],
      ],
      'green',
    ),
  },
  landuse_outline: { 'line-color': 'greenEdge' },
  landuse_parking: { 'fill-color': 'road' },
  landuse_parking_outline: { 'line-color': 'roadEdge' },
  water: { 'fill-color': 'water' },
  water_line: { 'line-color': 'waterEdge' },
  water_line_intermittent: { 'line-color': 'waterEdge' },
  water_outline: { 'line-color': 'waterEdge' },
  park: { 'line-color': 'greenEdge' },
  boundary: { 'line-color': 'border' },
  boundary_disputed: { 'line-color': 'border' },
  hazard: { 'fill-color': 'bare' },
  tunnel_public_transport: rail,
  tunnel_road: { 'line-color': 'tunnel' },
  tunnel_pedestrian: { 'line-color': 'tunnel' },
  construct_line: { 'line-color': 'houseEdge' },
  construct: { 'fill-color': 'house' },
  building_ln: { 'line-color': 'houseEdge' },
  building: { 'fill-color': ['interpolate', ['linear'], ['zoom'], 13, '@house', 17, '@houseNear'] },
  building_casing: {
    'line-color': 'houseEdge',
    'line-width': ['interpolate', ['linear'], ['zoom'], 14, 0.4, 18, 1.2],
    'line-opacity': ['interpolate', ['linear'], ['zoom'], 14, 0, 15, 0.8],
  },
  aeroway_polygon_casing: { 'line-color': 'roadEdge' },
  aeroway_polygon_fill: { 'fill-color': by('class', [['runway_grass', 'green']], 'road') },
  road_via_ferrata_trail: { 'line-color': 'path' },
  road_path_footway_ferry: { 'line-color': by('class', [[['ferry', 'car_ferry'], 'waterEdge']], 'path') },
  road_casing: casing,
  l1_road_casing: casing,
  l2_road_casing: casing,
  road_fill: { 'line-color': by('class', [[fast, 'main']], 'road') },
  l1_fill: bridge,
  l2_fill: bridge,
  l1_2_pedestrian: { 'line-color': 'path' },
  public_transport: rail,
  l1_public_transport: rail,
  l2_public_transport_aerialway: rail,
  contour_line_pt: soft,
  spot_elevation: soft,
  transportation_label: { ...soft, 'text-color': by('class', [[['ferry', 'car_ferry'], 'waterInk']], 'soft') },
  road_number: { 'text-color': 'ink', 'text-halo-color': 'clear' },
  area_name_glacier_point_label: waterName,
  area_name_glacier_line_label: waterName,
  waterway_line_label: waterName,
  water_name_point_label: waterName,
  poi_rank1: soft,
  poi_rank2: soft,
  peaks_rank1: peak,
  peaks_rank2: peak,
  place_other: soft,
  aerodrome_label: label,
  place_town_village: label,
  place_city: label,
  park_label: soft,
  area_name_massif_label: soft,
  place_country: soft,
};
// (the web hides these in the dark: apps/web/src/map-style.ts, hiddenInDark)
const DAY_ONLY = /^(hillshade|scree|hachure|pattern_landcover|contour_line)/;
// Swisstopo's rings of the towns and signs of the roads are made for light ground: for the dark the app draws them (Map/MapPictures.swift).
const DRAWN = /"((?:(?:dot|circle)_)*circle_dark_grey_\d+|dot_dark_grey_\d+|box_white_grey_casing_\{ref_length\})"/g;
const drawn = (l) =>
  l.type === 'symbol' ? { ...l, layout: JSON.parse(JSON.stringify(l.layout).replace(DRAWN, '"dark|$1"')) } : l;

// Where there are photos, at every zoom (tried tile by tile: the WMTS's capabilities name a smaller part): west, south, east, north. Beyond,
// its pictures are white, and those at the edge partly so: there lies the ground, as green as the photos are on the whole.
const PHOTOS = [4.75, 45.22, 11.6, 48.74],
  BEYOND = 'rgb(90, 106, 84)';
const beyond = (([w, s, e, n]) => ({
  type: 'Feature',
  properties: {},
  geometry: {
    type: 'Polygon',
    coordinates: [
      [
        [-180, -85],
        [180, -85],
        [180, 85],
        [-180, 85],
        [-180, -85],
      ],
      [
        [w, s],
        [w, n],
        [e, n],
        [e, s],
        [w, s],
      ],
    ],
  },
}))(PHOTOS);

// On swisstopo's photos their own colours stay, but red: that is trouble here.
const ON_PHOTOS = {
  background: BEYOND,
  public_transport: 'rgba(255,255,255,0.9)',
  tunnel_public_transport: 'rgba(255,255,255,0.6)',
  aerialway: 'rgba(255,255,255,0.9)',
  boundary: 'rgba(255,255,255,0.6)',
  boundary_disputed: 'rgba(255,255,255,0.6)',
  transportation_label: 'rgba(255,255,250,1)',
  boundary_l_label: 'rgba(255,255,250,1)',
  boundary_r_label: 'rgba(255,255,250,1)',
  place_country: 'rgba(255,255,250,1)',
};

// Without a credit in the sources: MapLibre has WebKit read each on the main thread, which stands still meanwhile, and nobody sees it. The app shows its own (Settings).
async function sourcesOf(style) {
  const sources = {};
  for (const [id, s] of Object.entries(style.sources)) {
    if (!s.url) {
      sources[id] = { ...s, ...(s.type === 'raster' && { bounds: PHOTOS }) };
      delete sources[id].attribution;
      continue;
    }
    const t = await json(s.url); // (in the style itself: one answer less to wait for at every start)
    const template = t.tiles[0].replace(/^https:\/\/vectortiles\d+\./, 'https://vectortiles.');
    sources[id] = { type: s.type, tiles: [template], minzoom: t.minzoom, maxzoom: t.maxzoom, bounds: t.bounds };
  }
  return sources;
}

// Where the app writes names of its own, swisstopo's give way: pictures of nothing, as large as they are (Map/NameRoom.swift).
// (what lies on top is given its place first)
const ROOM = {
  id: 'name-room',
  type: 'symbol',
  source: 'name-room',
  layout: {
    'icon-image': ['get', 'picture'],
    'icon-offset': ['array', 'number', 2, ['get', 'offset']],
    'icon-allow-overlap': true,
    'icon-ignore-placement': false,
    'icon-padding': 0,
  },
};
const slot = (id) => ({ id, type: 'background', layout: { visibility: 'none' } });
// Of swisstopo's many places those a traveller looks for or finds the way by, from the zoom at which they help: no offices, no
// firms, no masts. (Whole filters of our own: one of the old form beside an expression lets everything through.)
const PLACES = {
  14: [
    'attraction',
    'castle',
    'ruins',
    'monastery',
    'zoo',
    'stadium',
    'park',
    'garden',
    'cemetery',
    'hospital',
    'camp_site',
    'waterfall',
    'cave',
    'observation_tower',
  ],
  15.5: [
    'university',
    'monument',
    'observatory',
    'arts_centre',
    'bridge',
    'golf_course',
    'swimming_pool',
    'sports_centre',
    'dam',
  ],
  16.5: ['school', 'college', 'historic_government', 'historic_fortification', 'historic_library', 'historic_casino'],
};
const CHURCH = 15.5;
/** What the app wants of a layer: the places above, else as it is. */
function places(l) {
  if (l.id === 'poi_rank1') return [];
  if (l.id !== 'poi_rank2') return [l];
  return Object.entries(PLACES)
    .sort((a, b) => b[0] - a[0])
    .map(([z, kinds]) => ({
      ...l,
      id: `places_${z}`,
      minzoom: Number(z),
      paint: { ...l.paint, 'text-opacity': 1, 'icon-opacity': 1 },
      filter: [
        'all',
        ['has', 'name:latin'],
        Number(z) === CHURCH
          ? ['any', ['==', ['get', 'class'], 'place_of_worship'], ['match', ['get', 'subclass'], kinds, true, false]]
          : ['match', ['get', 'subclass'], kinds, true, false],
      ],
    }));
}

function write(theme, style, sources, layers) {
  const names = layers.filter((l) => l.type === 'symbol'),
    ground = layers.filter((l) => l.type !== 'symbol');
  const text = JSON.stringify({
    version: 8,
    name: `Santiago ${theme}`,
    transition: { duration: 150, delay: 0 },
    sources: { ...sources, 'name-room': { type: 'geojson', data: { type: 'FeatureCollection', features: [] } } },
    sprite: style.sprite,
    glyphs: style.glyphs,
    layers: [...ground, slot('slot-shapes'), ...names, ROOM],
  });
  writeFileSync(join(out, `ground-${theme}.json`), text + '\n');
  console.log(`ground-${theme}.json: ${layers.length} layers, ${Math.round(text.length / 1024)} KB`);
}

const style = await json(`${HOST}/styles/ch.swisstopo.lightbasemap.vt/style.json`),
  sources = await sourcesOf(style);
for (const [n, theme] of ['light', 'dark'].entries()) {
  const color = (v) => (Array.isArray(v) ? v.map(color) : typeof v === 'string' && v[0] === '@' ? C[v.slice(1)][n] : v);
  const layers = [];
  for (const l of style.layers) {
    if (!Object.hasOwn(PAINT, l.id))
      throw new Error(`A new layer in swisstopo's style: ${l.id}. Give it its colours in PAINT.`);
    if (theme === 'dark' && DAY_ONLY.test(l.id)) continue;
    if (/^hillshade_/.test(l.id)) continue; // (the flat map has no shade, as on the web)
    const own = PAINT[l.id] ?? {},
      paint = { ...l.paint };
    for (const k of Object.keys(paint))
      if (k.endsWith('-color') && !Object.hasOwn(own, k)) throw new Error(`${l.id} has a ${k} that is not in PAINT.`);
    for (const [k, v] of Object.entries(own)) paint[k] = color(at(v));
    const layer = { ...l, paint };
    if (l.id === 'building_casing') layer.minzoom = 14;
    delete layer.metadata;
    layers.push(...places(theme === 'dark' ? drawn(layer) : layer));
  }
  write(theme, style, sources, layers);
}

// What MapKeep fetches ahead: the tiles alone.
const [kept, tiles] = Object.entries(sources).find(([id]) => /^base/.test(id));
writeFileSync(
  join(out, 'ground-kept.json'),
  JSON.stringify({
    version: 8,
    name: 'Santiago kept',
    sources: { [kept]: tiles },
    layers: [{ id: 'water', type: 'fill', source: kept, 'source-layer': 'water' }],
  }) + '\n',
);

const photos = await json(`${HOST}/styles/ch.swisstopo.imagerybasemap.vt/style.json`);
for (const id of Object.keys(ON_PHOTOS))
  if (!photos.layers.some((l) => l.id === id)) throw new Error(`swisstopo's satellite style has no ${id} any more.`);
const COLOUR = { symbol: 'text-color', line: 'line-color', background: 'background-color' };
write(
  'satellite',
  photos,
  { ...(await sourcesOf(photos)), beyond: { type: 'geojson', data: beyond } },
  photos.layers.flatMap(({ metadata, ...l }) => {
    const own = ON_PHOTOS[l.id],
      mine = places(own ? { ...l, paint: { ...l.paint, [COLOUR[l.type]]: own } } : l);
    return l.type === 'raster'
      ? [
          ...mine,
          { id: 'beyond', type: 'fill', source: 'beyond', paint: { 'fill-color': BEYOND, 'fill-antialias': false } },
        ]
      : mine;
  }),
);
