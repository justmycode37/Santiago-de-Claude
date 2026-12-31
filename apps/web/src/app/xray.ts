// Road portals, and what stands on the map in 3D. Trip geometry belongs to the engine.
import { nearLines, tunnelPortals } from '../bridge-decks.ts';
import type * as maplibregl from 'maplibre-gl';
import { CHECK_STYLES } from './map.ts';
import { overlay as map, transportSource } from './overlay.ts';
import { mercatorLngLat, mercatorMetres, type LngLat } from '../geo.ts';
import { currentTheme } from '../theme.ts';
import { overDraped } from './terrain.ts';
import * as scenery from './scenery.ts';
import { ensureLayer } from './gl-layer.ts';
import { startBridgeLayer } from './bridge-layer.ts';
import { lookIs13 } from '../shell/look.ts';
const PORTAL_ID = 'tunnel-portals',
  ICON_ZOOM = 14,
  MINOR_LENGTH = 150,
  NEAR_TRACK = 8;
const ROADS = new Set(['motorway', 'trunk', 'primary', 'secondary', 'tertiary']);
let portals: GeoJSON.FeatureCollection<GeoJSON.Point> = { type: 'FeatureCollection', features: [] };
let built: { center: maplibregl.LngLat; zoom: number } | null = null;
const PORTAL = lookIs13()
  ? { light: ['#FFFFFF', '#CDCDCD', '#767676'], dark: ['#212121', '#4A4A4A', '#A0A0A0'] }
  : { light: ['#ffffff', '#6b7489', '#3e4760'], dark: ['#262b38', '#8d97b0', '#d6dcec'] };
function icon(dark: boolean): ImageData {
  const g = Object.assign(document.createElement('canvas'), { width: 44, height: 44 }).getContext('2d')!,
    [bg, ring, arch] = PORTAL[dark ? 'dark' : 'light'];
  g.scale(2, 2);
  g.beginPath();
  g.arc(11, 11, 10, 0, Math.PI * 2);
  Object.assign(g, { fillStyle: bg, lineWidth: 1.2, strokeStyle: ring }).fill();
  g.stroke();
  for (const [fillStyle, d] of [
    [arch, 'M5.2 16V10.5A5.8 5.8 0 0 1 16.8 10.5V16Z'],
    [bg, 'M8.4 16H13.6L12 10.8H10Z'],
  ])
    Object.assign(g, { fillStyle }).fill(new Path2D(d));
  return g.getImageData(0, 0, 44, 44);
}
function ensure() {
  try {
    if (!map.style?._loaded) return;
    const id = 'tunnel-' + currentTheme();
    if (!map.hasImage(id)) map.addImage(id, icon(id === 'tunnel-dark'), { pixelRatio: 2 });
    if (!map.getSource(PORTAL_ID)) map.addSource(PORTAL_ID, { type: 'geojson', data: portals });
    ensureLayer(
      PORTAL_ID,
      {
        id: PORTAL_ID,
        type: 'symbol',
        source: PORTAL_ID,
        minzoom: ICON_ZOOM,
        layout: {
          visibility: ['case', ['global-state', 'transit'], 'none', 'visible'],
          'icon-image': id,
          'icon-size': 1,
          'icon-padding': 1,
        },
      },
      overDraped(PORTAL_ID, scenery.LAYER, 'bridges'),
    );
    if (map.getLayoutProperty(PORTAL_ID, 'icon-image') !== id) map.setLayoutProperty(PORTAL_ID, 'icon-image', id);
  } catch {}
}
function updatePortals() {
  const center = map.getCenter(),
    zoom = map.getZoom(),
    source = transportSource();
  if (zoom < ICON_ZOOM - 0.5 || !source) return;
  if (
    built &&
    Math.abs(built.zoom - zoom) < 0.5 &&
    map.project(built.center).dist(map.project(center)) < map.getContainer().clientWidth * 0.2
  )
    return;
  const origin: LngLat = [center.lng, center.lat],
    major: XY[][] = [],
    minor: XY[][] = [],
    tracks: XY[][] = [];
  const filter: maplibregl.FilterSpecification = [
    'any',
    ['all', ['==', ['get', 'brunnel'], 'tunnel'], ['in', ['get', 'class'], ['literal', [...ROADS, 'minor']]]],
    ['all', ['==', ['get', 'class'], 'rail'], ['!=', ['get', 'brunnel'], 'tunnel']],
  ];
  for (const f of map.querySourceFeatures(source, { sourceLayer: 'transportation', filter, validate: CHECK_STYLES })) {
    const cls = String(f.properties.class),
      tunnel = f.properties.brunnel === 'tunnel';
    const into = cls === 'rail' ? (tunnel ? null : tracks) : !tunnel ? null : ROADS.has(cls) ? major : minor,
      g = into ? f.geometry : null;
    for (const l of g?.type === 'LineString' ? [g.coordinates] : g?.type === 'MultiLineString' ? g.coordinates : [])
      into!.push(l.map((p) => mercatorMetres(origin, p as LngLat)));
  }
  const b = map.getBounds(),
    px = (b.getEast() - b.getWest()) * 0.03,
    py = (b.getNorth() - b.getSouth()) * 0.03,
    nearTrack = nearLines(tracks, NEAR_TRACK);
  const inside = (p: XY, [lng, lat] = mercatorLngLat(origin, p[0], p[1])) =>
    lng > b.getWest() + px &&
    lng < b.getEast() - px &&
    lat > b.getSouth() + py &&
    lat < b.getNorth() - py &&
    !nearTrack(p);
  portals = {
    type: 'FeatureCollection',
    features: [...tunnelPortals(major, inside), ...tunnelPortals(minor, inside, MINOR_LENGTH)].map((p) => ({
      type: 'Feature',
      properties: {},
      geometry: { type: 'Point', coordinates: mercatorLngLat(origin, p[0], p[1]) },
    })),
  };
  built = { center, zoom };
  ensure();
  (map.getSource(PORTAL_ID) as maplibregl.GeoJSONSource | undefined)?.setData(portals);
}
export function start() {
  map.on('styledata', ensure);
  map.on('idle', updatePortals);
  [scenery.start, startBridgeLayer, ensure, updatePortals].forEach((f) => f());
}
