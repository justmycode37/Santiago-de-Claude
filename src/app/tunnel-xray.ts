// ---------- Tunnels in x-ray on the tilted map (docs/map-terrain.md) ----------
// Close enough (from zoom 13), a tunnel of the base map (a railway, a road, a path: swisstopo's `transportation`
// with `brunnel: tunnel`) is drawn inside the hill at its depth, an arch marks each of its portals, and a strip of
// frosted ground over it lets it show through (ghost-geometry.ts tunnelGhost, drawn by ghost-layer.ts). Made again
// when the map has settled somewhere new: from the tiles it has, with the ground's height as the map draws it.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { ramp, tilted } from './terrain.ts';
import { setDrawable } from './ghost-layer.ts';
import { KIND, tunnelGhost, type Kind, type Tunnel } from '../ghost-geometry.ts';

/** From this zoom tunnels show (fading in over one zoom level). */
const TUNNEL_ZOOM = 13;
/** From this zoom the arches over the portals show too (fading in over one zoom level). */
const PORTAL_ZOOM = 15;
/** At most this many pieces of tunnel are drawn. */
const MAX_PIECES = 800;

const RAIL = new Set(['rail', 'transit', 'cable_car', 'gondola', 'funicular']);
const PATH = new Set(['path', 'footway', 'trail', 'track', 'cycleway', 'steps']);
const kindOf = (cls: unknown): Kind => (RAIL.has(String(cls)) ? KIND.rail : PATH.has(String(cls)) ? KIND.path : KIND.road);
const zoomFade = (zoom: number) => ramp(zoom, TUNNEL_ZOOM, TUNNEL_ZOOM + 1);
const portalFade = (zoom: number) => ramp(zoom, PORTAL_ZOOM, PORTAL_ZOOM + 1);

let built: { center: maplibregl.LngLat; zoom: number; bearing: number; pitch: number } | null = null;

/** The base map's source of roads and railways (its name differs between the normal and the satellite style). */
function transportSource(): string | null {
  const l = map.getStyle().layers.find((x) => 'source-layer' in x && x['source-layer'] === 'transportation');
  return l && 'source' in l ? String(l.source) : null;
}

function build() {
  if (!tilted() || map.getZoom() < TUNNEL_ZOOM - 0.5) return;
  const center = map.getCenter(), zoom = map.getZoom();
  // settled where it was made: nothing new to see
  const moved = !built || Math.abs(built.zoom - zoom) > 0.3 || Math.abs(built.bearing - map.getBearing()) > 10
    || Math.abs(built.pitch - map.getPitch()) > 10
    || map.project(built.center).dist(map.project(center)) > map.getContainer().clientWidth * 0.15;
  if (!moved) return;
  const source = transportSource();
  if (!source) return;
  const features = map.querySourceFeatures(source, { sourceLayer: 'transportation', filter: ['==', ['get', 'brunnel'], 'tunnel'] });
  const anchor = maplibregl.MercatorCoordinate.fromLngLat(center), s = anchor.meterInMercatorCoordinateUnits();
  const toXY = (ll: number[]): XY => {
    const m = maplibregl.MercatorCoordinate.fromLngLat(ll as LngLat);
    return [(m.x - anchor.x) / s, -(m.y - anchor.y) / s];
  };
  const toLngLat = (p: XY) => new maplibregl.MercatorCoordinate(anchor.x + p[0] * s, anchor.y - p[1] * s).toLngLat();
  const tunnels: Tunnel[] = [];
  for (const f of features) {
    const g = f.geometry;
    const lines = g.type === 'LineString' ? [g.coordinates] : g.type === 'MultiLineString' ? g.coordinates : [];
    for (const l of lines) if (tunnels.length < MAX_PIECES) tunnels.push({ line: l.map(toXY), kind: kindOf(f.properties.class) });
  }
  const b = map.getBounds(), padX = (b.getEast() - b.getWest()) * 0.03, padY = (b.getNorth() - b.getSouth()) * 0.03;
  const { tunnels: mesh, portals } = tunnelGhost(tunnels, {
    ground: (p) => map.queryTerrainElevation(toLngLat(p)),
    // (where the map's data stops, a tunnel is cut, not at its portal)
    portalAt: (p) => {
      const ll = toLngLat(p);
      return ll.lng > b.getWest() + padX && ll.lng < b.getEast() - padX && ll.lat > b.getSouth() + padY && ll.lat < b.getNorth() - padY;
    },
  });
  built = { center, zoom, bearing: map.getBearing(), pitch: map.getPitch() };
  const origin: LngLat = [center.lng, center.lat];
  setDrawable('tunnels', { origin, base: () => 0, zoomFade, mesh });
  setDrawable('tunnel-portals', { origin, base: () => 0, zoomFade: portalFade, mesh: portals });
}

/** What this part does when it starts (xray.ts). */
export function start() {
  map.on('idle', build);
  // a new style (theme, view) has new tiles: made again from those
  map.on('styledata', () => { built = null; });
  build();
}
