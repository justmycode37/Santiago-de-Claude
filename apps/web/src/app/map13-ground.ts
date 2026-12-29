// The new look's ground (?look=13): swisstopo's light base map in the iPhone app's colours, as apps/ios/scripts/build-map-style.mjs makes it,
// but made here from the style that was fetched anyway. Its table is apps/ios/…/ground-colours.json; tests/test_look_map.mts compares the two.
import { markable } from './map13-twins.ts';
import type { FilterSpecification, LayerSpecification, StyleSpecification } from 'maplibre-gl';
import { remapColors } from '../map-style.ts';

/** name: [light, dark] */
export const GROUND = {
  ground: ['#F8F8F8', '#151515'],
  clear: ['rgba(248,248,248,0)', 'rgba(21,21,21,0)'],
  green: ['#E9EFE6', '#1A201B'],
  pitch: ['#E3EBE0', '#1E251F'],
  greenEdge: ['#DCE5D8', '#222A23'],
  ice: ['#EAF2F5', '#1C2428'],
  bare: ['#EFEDE8', '#1D1C1A'],
  water: ['#D9E7ED', '#18262D'],
  waterEdge: ['#C4D7DF', '#22353E'],
  waterInk: ['#5C8596', '#6F97A8'],
  house: ['#EAEAEA', '#212121'],
  houseNear: ['#E2E2E2', '#262626'],
  houseEdge: ['#CDCDCD', '#3A3A3A'],
  road: ['#FFFFFF', '#383838'],
  main: ['#FFFFFF', '#444444'],
  roadEdge: ['#C6C6C6', '#101010'],
  mainEdge: ['#B0B0B0', '#0C0C0C'],
  path: ['#ABABAB', '#4C4C4C'],
  tunnel: ['#C4C4C4', '#3A3A3A'],
  rail: ['#7A7A7A', '#8E8E8E'],
  tram: ['#A8A8A8', '#606060'],
  border: ['#C2C2C2', '#4A4A4A'],
  contour: ['#DCDCDC', '#242424'],
  rock: ['#8A8A8A', '#3A3A3A'],
  ink: ['#444444', '#D0D0D0'],
  soft: ['#767676', '#9A9A9A'],
  halo: ['rgba(255,255,255,0.9)', 'rgba(21,21,21,0.9)'],
} as const satisfies Record<string, readonly [string, string]>;
type Tone = keyof typeof GROUND;
type Paint = Record<string, unknown>;
const FAST = ['motorway', 'trunk', 'primary'],
  FERRY = ['ferry', 'car_ferry'];
/** What each of swisstopo's layers is painted with. A layer that is not here (a new version of the style) loses its colour and keeps its light. */
function paints(c: (t: Tone) => string): Record<string, Paint> {
  const by = (key: string, cases: [string | string[], unknown][], other: unknown) => [
    'match',
    ['get', key],
    ...cases.flat(1),
    other,
  ];
  const line = (t: Tone) => ({ 'line-color': c(t) }),
    fill = (t: Tone) => ({ 'fill-color': c(t) });
  const casing = { 'line-color': by('class', [[FAST, c('mainEdge')]], c('roadEdge')) },
    rail = { 'line-color': by('class', [['transit', c('tram')]], c('rail')) };
  const bridge = {
    'line-color': by(
      'class',
      [
        [['rail', 'path', 'track', 'footway'], by('subclass', [['funicular', c('clear')]], c('ground'))],
        [FAST, c('main')],
      ],
      c('road'),
    ),
  };
  const name = (t: Tone) => ({ 'text-color': c(t), 'text-halo-color': c('halo') }),
    peak = { ...name('ink'), 'icon-color': c('ink'), 'icon-halo-color': c('halo') };
  return {
    background: { 'background-color': c('ground') },
    scree_z17: {},
    scree_z15: {},
    scree_z13: {},
    scree_z11: {},
    pattern_landcover: {},
    contour_line: { 'line-color': by('class', [[['ice', 'water'], c('waterEdge')]], c('contour')) },
    contour_line_blue: line('waterEdge'),
    hachure: fill('rock'),
    landcover: {
      'fill-color': by(
        'class',
        [
          [['ice', 'glacier', 'wetland'], c('ice')],
          ['sand', c('bare')],
        ],
        c('green'),
      ),
    },
    landcover_casing: line('greenEdge'),
    landuse: {
      'fill-color': by(
        'class',
        [
          ['pitch', c('pitch')],
          [['landfill', 'quarry'], c('bare')],
          ['parking', c('road')],
        ],
        c('green'),
      ),
    },
    landuse_outline: line('greenEdge'),
    landuse_parking: fill('road'),
    landuse_parking_outline: line('roadEdge'),
    water: fill('water'),
    water_line: line('waterEdge'),
    water_line_intermittent: line('waterEdge'),
    water_outline: line('waterEdge'),
    park: line('greenEdge'),
    boundary: line('border'),
    boundary_disputed: line('border'),
    hazard: fill('bare'),
    tunnel_public_transport: rail,
    tunnel_road: line('tunnel'),
    tunnel_pedestrian: line('tunnel'),
    construct_line: line('houseEdge'),
    construct: fill('house'),
    building_ln: line('houseEdge'),
    building: { 'fill-color': ['interpolate', ['linear'], ['zoom'], 13, c('house'), 17, c('houseNear')] },
    building_casing: {
      ...line('houseEdge'),
      'line-width': ['interpolate', ['linear'], ['zoom'], 14, 0.4, 18, 1.2],
      'line-opacity': ['interpolate', ['linear'], ['zoom'], 14, 0, 15, 0.8],
    },
    aeroway_polygon_casing: line('roadEdge'),
    aeroway_polygon_fill: { 'fill-color': by('class', [['runway_grass', c('green')]], c('road')) },
    road_via_ferrata_trail: line('path'),
    road_path_footway_ferry: { 'line-color': by('class', [[FERRY, c('waterEdge')]], c('path')) },
    road_casing: casing,
    l1_road_casing: casing,
    l2_road_casing: casing,
    road_fill: { 'line-color': by('class', [[FAST, c('main')]], c('road')) },
    l1_fill: bridge,
    l2_fill: bridge,
    l1_2_pedestrian: line('path'),
    public_transport: rail,
    l1_public_transport: rail,
    l2_public_transport_aerialway: rail,
    contour_line_pt: name('soft'),
    spot_elevation: name('soft'),
    transportation_label: { ...name('soft'), 'text-color': by('class', [[FERRY, c('waterInk')]], c('soft')) },
    road_number: { 'text-color': c('ink'), 'text-halo-color': c('clear') },
    area_name_glacier_point_label: name('waterInk'),
    area_name_glacier_line_label: name('waterInk'),
    waterway_line_label: name('waterInk'),
    water_name_point_label: name('waterInk'),
    poi_rank1: name('soft'),
    poi_rank2: name('soft'),
    peaks_rank1: peak,
    peaks_rank2: peak,
    place_other: name('soft'),
    aerodrome_label: name('ink'),
    place_town_village: name('ink'),
    place_city: name('ink'),
    park_label: name('soft'),
    area_name_massif_label: name('soft'),
    place_country: name('soft'),
  };
}
const DAY_ONLY = /^(scree|pattern_landcover|contour_line)/;
// What the iPhone's world does with the flat map's style (`world` in GroundStyle.swift, `landShaded` in LandShader.swift)
const curve = (...stops: [number, number][]) => ['interpolate', ['linear'], ['zoom'], ...stops.flat()];
/** Light falls on the ground there: what is flat keeps 97 to 98 % of its colour, so that houses stand out from it. */
const SUNLIT = 0.97;
const sunlit = (v: unknown): unknown =>
  Array.isArray(v)
    ? v.map(sunlit)
    : typeof v !== 'string' || !/^#[0-9A-F]{6}$/i.test(v)
      ? v
      : '#' +
        [1, 3, 5]
          .map((i) =>
            Math.round(parseInt(v.slice(i, i + 2), 16) * SUNLIT)
              .toString(16)
              .padStart(2, '0'),
          )
          .join('');
/** Rock is quiet, and quieter still near by, where it would lie as stripes over meadows and paths; where a tunnel goes is a hint, not a line across houses. */
const WORLD = (dark: boolean): [RegExp, Paint][] => [
  [
    /^hachure$/,
    {
      ...(dark && { 'fill-color': '#545454' }),
      'fill-opacity': dark
        ? curve([10, 0], [12, 0.1], [15, 0.2], [16.5, 0.08])
        : curve([10, 0.05], [12, 0.15], [14, 0.25], [15.2, 0.16], [16.5, 0.07]),
    },
  ],
  [/^tunnel_(?!ped)/, { 'line-opacity': curve([11, 0.7], [13, 0.5], [15, 0.3], [16.5, 0.2]) }],
  [/^tunnel_ped/, { 'line-opacity': curve([14, 0], [15, 0.35], [16.5, 0.2]) }],
  [/^boundary/, { 'line-width': 1.4 }],
];
// swisstopo's rings of the towns and signs of the roads are made for light ground: for the dark they are drawn here (`darkSign`)
const DRAWN = /"((?:(?:dot|circle)_)*circle_dark_grey_\d+|dot_dark_grey_\d+|box_white_grey_casing_\{ref_length\})"/g;
// Of swisstopo's many places those a traveller looks for or finds the way by: no offices, no firms, no masts
const PLACES: [number, string[]][] = [
  [16.5, ['school', 'college', 'historic_government', 'historic_fortification', 'historic_library', 'historic_casino']],
  [
    15.5,
    [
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
  ],
  [
    14,
    [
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
  ],
];
const CHURCH = 15.5;
const STOPS = [
  'aerialway_station',
  'bus_stop',
  'cable_car_station',
  'chair_lift_station',
  'funicular_stop',
  'gondola_station',
  'halt',
  'subway_stop',
  'tram_stop',
  'ferry_terminal',
  'ferry',
];
type Symbols = Extract<LayerSpecification, { type: 'symbol' }>;
function places(l: Symbols): Symbols[] {
  if (l.id === 'poi_rank1') return [];
  if (l.id !== 'poi_rank2') return [l];
  return PLACES.map(([z, kinds]) => ({
    ...l,
    id: `places_${z}`,
    minzoom: z,
    paint: { ...l.paint, 'text-opacity': 1, 'icon-opacity': 1 },
    filter: [
      'all',
      ['has', 'name:latin'],
      z === CHURCH
        ? ['any', ['==', ['get', 'class'], 'place_of_worship'], ['match', ['get', 'subclass'], kinds, true, false]]
        : ['match', ['get', 'subclass'], kinds, true, false],
    ] as FilterSpecification,
  }));
}
/** The app's own names are in the system's typeface, drawn on the device (`ownNames` in map13.ts); the weight is read from the first name, which no device has. */
export const NAMES = {
  semibold: ['Santiago Semibold,-apple-system,BlinkMacSystemFont,system-ui'],
  medium: ['Santiago Medium,-apple-system,BlinkMacSystemFont,system-ui'],
};
/** The stops, as the app draws them (StopsMapLayer.swift): a square for a station, a dot for the others, their names in petrol. They are swisstopo's own (with the stop's number, for its departures). */
function stops(l: Symbols, dark: boolean): Symbols[] {
  const theme = dark ? 'dark' : 'light',
    ink = {
      'text-color': dark ? '#65B5CE' : '#176B87',
      'text-halo-color': dark ? 'rgba(21,21,21,0.85)' : 'rgba(255,255,255,0.9)',
      'text-halo-width': 2,
    };
  const base = { type: 'symbol' as const, source: l.source, 'source-layer': l['source-layer'] };
  const named = (
    id: string,
    minzoom: number,
    filter: unknown[],
    icon: unknown,
    size: number,
    weight: keyof typeof NAMES,
    out: number,
  ): Symbols => ({
    ...base,
    id,
    minzoom,
    filter: filter as FilterSpecification,
    paint: ink,
    layout: {
      'icon-image': icon as string,
      'icon-allow-overlap': true,
      'text-field': ['get', 'name:latin'],
      'text-font': NAMES[weight],
      'text-size': size,
      'text-max-width': 130 / size,
      'text-line-height': 1.2,
      'text-optional': true,
      'text-padding': 2,
      'text-justify': 'auto',
      'text-radial-offset': out / size,
      'text-variable-anchor': ['left', 'top', 'right', 'bottom'],
    },
  });
  const rail = ['==', ['get', 'subclass'], 'railway_station'],
    other = ['match', ['get', 'subclass'], STOPS, true, false];
  return [
    {
      ...base,
      id: 'stops_far',
      minzoom: 14,
      maxzoom: 15.5,
      filter: other as FilterSpecification,
      layout: { 'icon-image': `s13|small|${theme}`, 'icon-allow-overlap': true },
      paint: {},
    },
    named('stops_near', 15.5, other, `s13|dot|${theme}`, 11, 'medium', 8.5),
    named(
      'stations',
      11,
      rail,
      ['step', ['zoom'], `s13|station_far|${theme}`, 14, `s13|station|${theme}`],
      13,
      'semibold',
      10,
    ),
  ];
}
// Tracks, as GroundStyle.swift has them: from `BEDS` on a pale bed, from 15 on two rails on it. Widths are metres, but never thinner than what is seen.
const BEDS = 13.4,
  PER_METRE = 19.607,
  NARROW = ['narrow_gauge', 'rack_rail', 'funicular'],
  RAILS = /^(l1_public_transport|l2_public_transport_aerialway|public_transport)$/;
/** The width of what is `wide` metres (`narrow` on a narrow gauge), `more` px wider, at least `least` px: exact at every zoom, as it only bends where a stop is. */
export function metres(wide: number, narrow: number, more: number, least: number) {
  const px = (m: number, z: number) => Math.round(Math.max(least, m * PER_METRE * 2 ** (z - 20) + more) * 1000) / 1000,
    bend = (m: number) => 20 + Math.log2((least - more) / (m * PER_METRE));
  const stops = [
    BEDS,
    ...[bend(wide), bend(narrow)].filter((z) => z > BEDS).map((z) => Math.round(z * 1000) / 1000),
    22,
  ]
    .sort((a, b) => a - b)
    .filter((z, i, all) => z !== all[i - 1]);
  return [
    'interpolate',
    ['exponential', 2],
    ['zoom'],
    ...stops.flatMap((z) => [z, ['match', ['get', 'subclass'], NARROW, px(narrow, z), px(wide, z)]]),
  ];
}
type Line = Extract<LayerSpecification, { type: 'line' }>;
function tracks(l: Line, dark: boolean): LayerSpecification[] {
  const grey = (light: number, night: number) => ((v) => `rgb(${v},${v},${v})`)(dark ? night : light),
    clauses = (l.filter as unknown[][]).slice(1);
  // (a filter of the old form may not have an expression beside it)
  const old = clauses.some((c) => /^(!?in|[!=]=)$/.test(String(c[0])) && typeof c[1] === 'string');
  const only = (rail: boolean) =>
    [
      'all',
      ...clauses,
      [rail ? '==' : '!=', old ? 'class' : ['get', 'class'], 'rail'],
    ] as unknown as FilterSpecification;
  const colour = ['match', ['get', 'class'], 'transit', grey(180, 84), grey(156, 112)],
    part = (name: string, minzoom: number, paint: Paint, cap: 'round' | 'butt' = 'butt'): LayerSpecification =>
      ({
        id: `${l.id}-${name}`,
        type: 'line',
        source: l.source,
        'source-layer': l['source-layer'],
        minzoom,
        filter: only(true),
        layout: { 'line-cap': cap, 'line-join': 'round' },
        paint,
      }) as Line;
  return [
    { ...l, maxzoom: BEDS, paint: { ...l.paint, 'line-color': colour } as never },
    {
      ...l,
      id: `${l.id}-other`,
      minzoom: BEDS,
      filter: only(false),
      paint: { ...l.paint, 'line-color': colour } as never,
    },
    part(
      'bed',
      BEDS,
      {
        'line-color': ['step', ['zoom'], grey(178, 82), 14.4, grey(190, 62), 15.4, grey(199, 37)],
        'line-width': metres(3.5, 2.5, 0, 2.6),
      },
      'round',
    ),
    part('rails', 15, {
      'line-color': grey(163, 140),
      'line-width': metres(1.435, 1, 1.1, 0),
      'line-opacity': ['interpolate', ['linear'], ['zoom'], 15, 0, 15.9, 0.5, 17, 0.8, 18, 1],
    }),
    part('gap', 15, {
      'line-color': grey(199, 37),
      'line-width': metres(1.435, 1, -1.1, 0),
      'line-opacity': ['interpolate', ['linear'], ['zoom'], 15, 0, 15.9, 1],
    }),
  ];
}
export function groundStyle(base: StyleSpecification, dark: boolean): StyleSpecification {
  const style = structuredClone(base),
    table = paints((t) => GROUND[t][dark ? 1 : 0]),
    names: LayerSpecification[] = [],
    ground: LayerSpecification[] = [],
    world = WORLD(dark);
  let poi: Symbols | null = null;
  for (const l of style.layers) {
    if (/^hillshade_/.test(l.id) || (dark && DAY_ONLY.test(l.id))) continue;
    const own = table[l.id],
      paint = l.paint as Paint | undefined;
    if (own) l.paint = { ...paint, ...own } as never;
    else if (paint)
      for (const k of Object.keys(paint))
        if (k.endsWith('-color'))
          paint[k] = remapColors(paint[k], (_h, _s, v) => [
            0,
            0,
            !dark ? v : /^text|^icon/.test(k) ? 1 - v * 0.8 : 0.08 + (1 - v) * 0.5,
          ]);
    for (const [of, more] of world) if (of.test(l.id)) l.paint = { ...l.paint, ...more } as never;
    if (!dark && l.type !== 'symbol')
      for (const [k, v] of Object.entries((l.paint ?? {}) as Paint))
        if (k.endsWith('-color')) (l.paint as Paint)[k] = sunlit(v);
    if (l.id === 'building_casing') l.minzoom = 14;
    if (l.type === 'line' && RAILS.test(l.id)) {
      ground.push(...tracks(l, dark));
      continue;
    }
    if (l.type !== 'symbol') {
      ground.push(l);
      continue;
    }
    if (l.id === 'spot_elevation')
      l.filter = [
        '!in',
        'class',
        'doline',
        'sinkhole',
        'sinkhole_rock',
        'sinkhole_scree',
        'sinkhole_ice',
        'sinkhole_water',
      ];
    if (l.id === 'poi_rank1') poi = l;
    if (dark && l.layout)
      l.layout = JSON.parse(JSON.stringify(l.layout).replace(DRAWN, '"dark|$1"')) as Symbols['layout'];
    names.push(...places(l));
  }
  // The soft shadow at the houses' feet: a wide blurred line under their plans, so it costs one more line in a picture that is kept. Its opacity is the layer's, not each line's: see `evenShade` in map13.ts
  const plans = ground.findIndex((l) => l.id === 'building'),
    of = ground[plans] as Extract<LayerSpecification, { type: 'fill' }> | undefined;
  if (of)
    ground.splice(plans, 0, {
      id: 'building_shadow',
      type: 'line',
      source: of.source,
      'source-layer': of['source-layer'],
      minzoom: 14.5,
      layout: { 'line-join': 'round' },
      paint: {
        'line-color': '#000000',
        'line-layer-opacity': ['interpolate', ['linear'], ['zoom'], 14.5, 0, 16, dark ? 0.5 : 0.12],
        'line-width': ['interpolate', ['exponential', 2], ['zoom'], 14, 1.8, 20, 84],
        'line-blur': ['interpolate', ['exponential', 2], ['zoom'], 14, 1.6, 20, 76],
      },
    });
  style.layers = [...ground, ...names, ...(poi ? stops(poi, dark) : [])];
  markable(style);
  return style;
}
/** The photos: swisstopo's own colours for what lies on them, but red (that is trouble here), and the app's places and stops. */
const ON_PHOTOS: Record<string, [string, string]> = {
  public_transport: ['line-color', 'rgba(255,255,255,0.9)'],
  tunnel_public_transport: ['line-color', 'rgba(255,255,255,0.6)'],
  aerialway: ['line-color', 'rgba(255,255,255,0.9)'],
  boundary: ['line-color', 'rgba(255,255,255,0.6)'],
  boundary_disputed: ['line-color', 'rgba(255,255,255,0.6)'],
};
export function photoStyle(base: StyleSpecification): StyleSpecification {
  const style = structuredClone(base),
    poi = style.layers.find((l) => l.id === 'poi_rank1') as Symbols | undefined;
  for (const l of style.layers)
    if (ON_PHOTOS[l.id]) l.paint = { ...l.paint, [ON_PHOTOS[l.id][0]]: ON_PHOTOS[l.id][1] } as never;
  style.layers = [
    ...style.layers.flatMap((l): LayerSpecification[] => (l.type === 'symbol' ? places(l) : [l])),
    ...(poi ? stops(poi, false) : []),
  ];
  markable(style);
  return style;
}
/** swisstopo's rings of the towns and signs of the roads, which are made for light ground, for the dark map. */
export function darkSign(name: string): { data: ImageData; ratio: number } | null {
  const ratio = Math.min(3, Math.max(2, Math.ceil(window.devicePixelRatio || 1))),
    n = Number(name.split('_').pop()),
    box = name.startsWith('box'),
    w = box ? 6 + 6 * n : n + 2,
    h = box ? 15 : w;
  if (!(w > 0 && w < 200)) return null;
  const c = Object.assign(document.createElement('canvas'), {
      width: Math.ceil(w * ratio),
      height: Math.ceil(h * ratio),
    }),
    ctx = c.getContext('2d')!;
  ctx.scale(ratio, ratio);
  const disc = (d: number, fill: string) => {
    ctx.beginPath();
    ctx.arc(w / 2, h / 2, d / 2, 0, Math.PI * 2);
    ctx.fillStyle = fill;
    ctx.fill();
  };
  const plate = (inset: number, r: number, fill: string) => {
    ctx.beginPath();
    ctx.roundRect(inset, inset, w - 2 * inset, h - 2 * inset, r);
    ctx.fillStyle = fill;
    ctx.fill();
  };
  if (box) {
    plate(0.25, 2.5, '#767676');
    plate(1.25, 1.75, '#151515');
  } else {
    const rings = !name.includes('circle')
      ? [n]
      : name.startsWith('circle_circle')
        ? [n, n - 2.5, n - 5, n - 7.5]
        : name.startsWith('dot_circle')
          ? [n, n - 2.5, n - 5.5]
          : [n, n - 2.5];
    rings.forEach((d, i) => d > 0 && disc(d, i % 2 ? '#151515' : '#BDBDBD'));
  }
  return { data: ctx.getImageData(0, 0, c.width, c.height), ratio };
}
