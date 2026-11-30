// ---------- Where road tunnels begin and end: a tunnel icon (docs/map-terrain.md) ----------
// From zoom 14, each portal of a road tunnel of the base map (swisstopo's `transportation` with `brunnel: tunnel`:
// main roads, and minor roads in tunnels of 150 m or more, not the underpasses of a station; not railways nor paths)
// gets a small tunnel icon, flat or tilted. The portals are the tunnels' free ends
// (ghost-geometry.ts tunnelPortals), found again from the tiles the map has whenever it settles somewhere new.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { nearLines, tunnelPortals } from '../ghost-geometry.ts';
import { currentTheme } from '../theme.ts';
import { overDraped } from './terrain.ts';
import { LAYER as GHOST_LAYER } from './ghost-layer.ts';

const SOURCE = 'tunnel-portals', LAYER = 'tunnel-portals';
const ICON_ZOOM = 14;
/** Road classes whose tunnels get icons; `minor` ones only from MINOR_LENGTH (m): under a station, the underpasses
 *  to the platforms are minor roads too. */
const ROADS = new Set(['motorway', 'trunk', 'primary', 'secondary', 'tertiary']);
const MINOR_LENGTH = 150;
/** No icon this close (m) to a railway track: there it is an underpass to the platforms (whose stairs come up beside
 *  the tracks), not a road tunnel's portal. */
const NEAR_TRACK = 8;
const EMPTY: GeoJSON.FeatureCollection<GeoJSON.Point> = { type: 'FeatureCollection', features: [] };

let portals = EMPTY;
let built: { center: maplibregl.LngLat; zoom: number } | null = null;

/** The icon: a tunnel's mouth over a road, on a round badge (22 CSS px), light or dark. */
function icon(dark: boolean): ImageData {
  const px = 2, size = 22 * px;
  const c = document.createElement('canvas');
  c.width = c.height = size;
  const g = c.getContext('2d')!;
  g.scale(px, px);
  g.beginPath();
  g.arc(11, 11, 10, 0, Math.PI * 2);
  g.fillStyle = dark ? '#262b38' : '#ffffff';
  g.fill();
  g.lineWidth = 1.2;
  g.strokeStyle = dark ? '#8d97b0' : '#6b7489';
  g.stroke();
  // the mouth: an arch
  g.beginPath();
  g.moveTo(5.2, 16);
  g.lineTo(5.2, 10.5);
  g.arc(11, 10.5, 5.8, Math.PI, 0);
  g.lineTo(16.8, 16);
  g.closePath();
  g.fillStyle = dark ? '#d6dcec' : '#3e4760';
  g.fill();
  // the road going into it
  g.beginPath();
  g.moveTo(8.4, 16);
  g.lineTo(13.6, 16);
  g.lineTo(12, 10.8);
  g.lineTo(10, 10.8);
  g.closePath();
  g.fillStyle = dark ? '#262b38' : '#ffffff';
  g.fill();
  return g.getImageData(0, 0, size, size);
}
const iconId = () => 'tunnel-' + currentTheme();

/** The source, the layer and the icon, on every style the map gets (a new theme or view comes without them). */
function ensure() {
  try {
    if (!map.getSource('route')) return; // the app's style is not there yet
    const id = iconId();
    if (!map.hasImage(id)) map.addImage(id, icon(id === 'tunnel-dark'), { pixelRatio: 2 });
    if (!map.getSource(SOURCE)) map.addSource(SOURCE, { type: 'geojson', data: portals });
    // over the map's draped layers and the glass stations (terrain.ts overDraped), under the names
    const order = map.getLayersOrder();
    const before = overDraped(LAYER, GHOST_LAYER);
    if (!map.getLayer(LAYER)) {
      map.addLayer({
        id: LAYER, type: 'symbol', source: SOURCE, minzoom: ICON_ZOOM,
        layout: { 'icon-image': id, 'icon-size': 1, 'icon-padding': 1 },
      }, before);
    } else if (before && order[order.indexOf(before) - 1] !== LAYER) map.moveLayer(LAYER, before); // (a rebuilt style)
    if (map.getLayoutProperty(LAYER, 'icon-image') !== id) map.setLayoutProperty(LAYER, 'icon-image', id);
  } catch (e) { /* the style is still on its way: its 'styledata' comes */ }
}

/** The base map's source of roads (its name differs between the normal and the satellite style). */
function transportSource(): string | null {
  // (by the layers, not getStyle(), which copies the whole style)
  for (const id of map.getLayersOrder()) {
    const l = map.getLayer(id);
    if (l?.sourceLayer === 'transportation') return l.source;
  }
  return null;
}

function update() {
  if (map.getZoom() < ICON_ZOOM - 0.5) return;
  const center = map.getCenter(), zoom = map.getZoom();
  if (built && Math.abs(built.zoom - zoom) < 0.5 && map.project(built.center).dist(map.project(center)) < map.getContainer().clientWidth * 0.2) return;
  const source = transportSource();
  if (!source) return;
  const anchor = maplibregl.MercatorCoordinate.fromLngLat(center), s = anchor.meterInMercatorCoordinateUnits();
  const toXY = (ll: number[]): XY => {
    const m = maplibregl.MercatorCoordinate.fromLngLat(ll as LngLat);
    return [(m.x - anchor.x) / s, -(m.y - anchor.y) / s];
  };
  const toLngLat = (p: XY) => new maplibregl.MercatorCoordinate(anchor.x + p[0] * s, anchor.y - p[1] * s).toLngLat();
  const major: XY[][] = [], minor: XY[][] = [], tracks: XY[][] = [];
  // only road tunnels and the railway tracks out in the open (asking for all roads of the classes, as before, read
  // every street in the tiles: 0.1 s with the CPU slowed 4×, at every settle somewhere new)
  const filter: maplibregl.FilterSpecification = ['any',
    ['all', ['==', ['get', 'brunnel'], 'tunnel'], ['in', ['get', 'class'], ['literal', [...ROADS, 'minor']]]],
    ['all', ['==', ['get', 'class'], 'rail'], ['!=', ['get', 'brunnel'], 'tunnel']]];
  for (const f of map.querySourceFeatures(source, { sourceLayer: 'transportation', filter })) {
    const cls = String(f.properties.class), tunnel = f.properties.brunnel === 'tunnel';
    const into = cls === 'rail' ? (tunnel ? null : tracks) : !tunnel ? null : ROADS.has(cls) ? major : minor;
    if (!into) continue;
    const g = f.geometry;
    for (const l of g.type === 'LineString' ? [g.coordinates] : g.type === 'MultiLineString' ? g.coordinates : []) into.push(l.map(toXY));
  }
  // (where the map's data stops, at the edge of the view, a tunnel is cut, not at its portal)
  const b = map.getBounds(), padX = (b.getEast() - b.getWest()) * 0.03, padY = (b.getNorth() - b.getSouth()) * 0.03;
  const nearTrack = nearLines(tracks, NEAR_TRACK);
  const inside = (p: XY) => {
    const ll = toLngLat(p);
    return ll.lng > b.getWest() + padX && ll.lng < b.getEast() - padX && ll.lat > b.getSouth() + padY && ll.lat < b.getNorth() - padY
      && !nearTrack(p);
  };
  portals = {
    type: 'FeatureCollection',
    features: [...tunnelPortals(major, inside), ...tunnelPortals(minor, inside, MINOR_LENGTH)].map((p) => {
      const ll = toLngLat(p);
      return { type: 'Feature', properties: {}, geometry: { type: 'Point', coordinates: [ll.lng, ll.lat] } };
    }),
  };
  built = { center, zoom };
  ensure();
  (map.getSource(SOURCE) as maplibregl.GeoJSONSource | undefined)?.setData(portals);
}

/** What this part does when it starts (xray.ts). */
export function start() {
  map.on('styledata', ensure);
  map.on('idle', update);
  ensure();
  update();
}
