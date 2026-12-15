// The extras of the tilted map (terrain.ts loads them, before the first tilt): the layer that draws the glass
// stations, the buildings and bridges in 3D (buildings.ts, bridge-layer.ts), the stations, the road tunnels' icons, the journey's walk at its floors' heights, and its rides through
// tunnels at their depth (docs/map-terrain.md).

import * as maplibregl from 'maplibre-gl';
import { CHECK_STYLES, baseSources, map } from './map.ts';
import { inSwissData } from '../map-tiles.ts';
import { nearLines, tunnelPortals, KIND, MeshBuilder, sloped, stairTreads } from '../ghost-geometry.ts';
import { currentTheme } from '../theme.ts';
import { overDraped } from './terrain.ts';
import * as ghostLayer from './ghost-layer.ts';
import { LAYER as GHOST_LAYER, setDrawable, type Rgba } from './ghost-layer.ts';
import { journey } from './state.ts';
import { s3Plan } from './station-walk.ts';
import { SETTINGS } from '../settings.ts';
import { journeyRailParts, lineColor } from './journey-steps.ts';
import { tunnelLine } from '../tunnel-depth.ts';
import { TILTED } from './vehicle-3d.ts';
import * as stationGhost from './station-ghost.ts';
import * as buildings from './buildings.ts';
import * as buildingsOutside from './buildings-outside.ts';
import { startBridgeLayer } from './bridge-layer.ts';
import { metresPerPixel } from '../geo.ts';

// ---------- Where road tunnels begin and end: a tunnel icon (docs/map-terrain.md) ----------
// From zoom 14, each portal of a road tunnel of the base map (swisstopo's `transportation` with `brunnel: tunnel`:
// main roads, and minor roads in tunnels of 150 m or more, not the underpasses of a station; not railways nor paths)
// gets a small tunnel icon, flat or tilted. The portals are the tunnels' free ends
// (ghost-geometry.ts tunnelPortals), found again from the tiles the map has whenever it settles somewhere new.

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
    // over the map's draped layers, the buildings in 3D and the glass stations (terrain.ts overDraped), under the
    // names. All three are left out of where it goes: the other two put themselves just over the draped layers, and
    // one left in would be the place for the others, each moving another on every 'styledata' (a frame each, never
    // idle)
    const order = map.getLayersOrder();
    const before = overDraped(LAYER, GHOST_LAYER, buildings.LAYER, 'bridges'); // (and bridge-layer.ts's)
    if (!map.getLayer(LAYER)) {
      map.addLayer({
        id: LAYER, type: 'symbol', source: SOURCE, minzoom: ICON_ZOOM,
        layout: { 'icon-image': id, 'icon-size': 1, 'icon-padding': 1 },
      }, before);
    } else if (before && order[order.indexOf(before) - 1] !== LAYER) map.moveLayer(LAYER, before); // (a rebuilt style)
    if (map.getLayoutProperty(LAYER, 'icon-image') !== id) map.setLayoutProperty(LAYER, 'icon-image', id);
  } catch (e) { /* the style is still on its way: its 'styledata' comes */ }
}

function update() {
  if (map.getZoom() < ICON_ZOOM - 0.5) return;
  const center = map.getCenter(), zoom = map.getZoom();
  if (built && Math.abs(built.zoom - zoom) < 0.5 && map.project(built.center).dist(map.project(center)) < map.getContainer().clientWidth * 0.2) return;
  // the base map's roads and rails: swisstopo's, and the outside source's beyond its data
  const sources = baseSources('transportation');
  if (!sources.length) return;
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
  // (its filter checked only where the styles are, map.ts CHECK_STYLES: MapLibre copies the whole style for the check)
  for (const source of sources) for (const f of map.querySourceFeatures(source.id, { sourceLayer: 'transportation', filter, validate: CHECK_STYLES })) {
    const cls = String(f.properties.class), tunnel = f.properties.brunnel === 'tunnel';
    const into = cls === 'rail' ? (tunnel ? null : tracks) : !tunnel ? null : ROADS.has(cls) ? major : minor;
    if (!into) continue;
    const g = f.geometry;
    for (const l of g.type === 'LineString' ? [g.coordinates] : g.type === 'MultiLineString' ? g.coordinates : []) {
      // (a tile on the border: the outside source has Switzerland's side of it too, which swisstopo's has already)
      if (source.outside && l.length && inSwissData(l[l.length >> 1] as LngLat)) continue;
      into.push(l.map(toXY));
    }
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

function startTunnelIcons() {
  map.on('styledata', ensure);
  map.on('idle', update);
  ensure();
  update();
}

// ---------- The journey's walk at its floors' heights, on the tilted map (docs/map-terrain.md) ----------
// Flat, the map draws a walk through a station as it always has: dashed where it goes under ground, shaded by depth
// (journey-map.ts). Tilted, the stretches that leave the street (an underpass, the platforms of an underground
// station, a footbridge, a deck) are drawn in 3D at the height of their floors, as the station's model has them. They
// look as the flat map's walk does: the yellow band in its dark edge with its arrows, as wide and as far apart as
// there (lighter yellow under ground, as its tunnels). Where the walk changes level it goes up or down one clean slope
// with the steps drawn across it, a stair (sloped(), stairTreads()); a lift goes straight up or down. It is drawn over
// everything: it is the way to go. journey-map.ts puts its flat way of showing these stretches away meanwhile.

/** The arrows on the walk, as the flat map's (journey-map.ts 'route-walk-arrows', its 9 px arrowhead): spaced 18 px
 *  apart at zoom 14.5 to 30 at 18, 0.6 of their size at 14.5 to full size at 17 (made for the zoom they are seen at,
 *  and made again when it changes by half a level). */
const lerp = (zoom: number, z0: number, v0: number, z1: number, v1: number) => v0 + (v1 - v0) * Math.min(1, Math.max(0, (zoom - z0) / (z1 - z0)));
const arrowSpacing = (zoom: number) => lerp(zoom, 14.5, 18, 18, 30);
const arrowSize = (zoom: number) => 6 * lerp(zoom, 14.5, 0.6, 17, 1);
/** The walk band's width (CSS px) at a zoom, as the flat map's: across it the stair's steps are drawn. */
const bandWidth = (zoom: number) => lerp(zoom, 10, 3.5, 17, 8);
/** A floor's height (m over the street) where no station model gives it: a storey. */
const STOREY = 4.5;
/** The walk is drawn this far (m) over the floor it is on, so that it is not lost in it. */
const LIFT = 0.4;
/** The height (m over the station's street level) of a level (fractional on stairs), by the model's table of floors. */
function levelZ(level: number, model: StationModel | undefined): number {
  const table = model?.levels;
  if (!table || table.length < 2) return level * STOREY;
  const lo = Math.floor(level), hi = Math.ceil(level);
  const z = (id: number) => {
    const exact = table.find((l) => l.id === id);
    if (exact) return exact.z;
    // past the table's ends: a storey further for each level
    const first = table[0], last = table[table.length - 1];
    return id < first.id ? first.z - (first.id - id) * STOREY : last.z + (id - last.id) * STOREY;
  };
  return lo === hi ? z(lo) : z(lo) + (z(hi) - z(lo)) * (level - lo);
}

let walkKey: unknown[] = [];
let walkDrawn = 0; // how many stretches are drawn (one drawable each)

function buildWalk() {
  const steps = journey.steps;
  const on = SETTINGS.prefs().stations3dMap; // (Settings: off: the walk as the flat map draws it)
  const zoom = Math.round(map.getZoom() * 2) / 2;
  // the same journey, its walks routed as before, at the same zoom: nothing to do (the steps' lines and walks are new
  // arrays whenever they change, so they are compared as they are, not by what is in them)
  const key = [on, zoom, ...steps.flatMap((st) => (st.type === 'walk' || st.type === 'change' ? [st.lines, st.walks] : []))];
  if (key.length === walkKey.length && key.every((v, i) => v === walkKey[i])) return;
  walkKey = key;
  // each stretch off the street, with the street point either side of it (where it goes down or comes up), in metres
  // from where it leaves the street, at its floors' heights over the street there (the ground as the map draws it)
  const stretches: { origin: LngLat; pts: number[][]; under: boolean[] }[] = [];
  for (const st of on ? steps : []) {
    if ((st.type !== 'walk' && st.type !== 'change') || !st.lines) continue;
    const plan = s3Plan(st), model = plan ? window.STATION3D?.[plan.key] : undefined;
    st.lines.forEach((l, k) => {
      const raw = st.walks?.[k]?.levels;
      if (!raw || !raw.some((v) => v)) return;
      const levels = l.map((_, i) => raw[i] ?? 0);
      for (let i = 0; i < l.length; i++) {
        if (!levels[i]) continue;
        const from = Math.max(0, i - 1);
        let to = i;
        while (to + 1 < l.length && levels[to + 1]) to++;
        to = Math.min(l.length - 1, to + 1);
        const origin = levels[from] ? l[to] : l[from];
        const anchor = maplibregl.MercatorCoordinate.fromLngLat(origin), s = anchor.meterInMercatorCoordinateUnits();
        const xy: number[][] = [], zs: number[] = [];
        for (let j = from; j <= to; j++) {
          const m = maplibregl.MercatorCoordinate.fromLngLat(l[j]);
          xy.push([(m.x - anchor.x) / s, -(m.y - anchor.y) / s]);
          zs.push(levelZ(levels[j], model) + LIFT);
        }
        // a change of level as a slope; a piece is under ground where it is below the street (by more than the lift)
        const lifts = (st.floors ?? []).filter((f) => f.connector === 'lift').map((f) => f.at);
        const at = (q: LngLat) => lifts.some((p) => Math.abs(p[0] - q[0]) < 1e-6 && Math.abs(p[1] - q[1]) < 1e-6);
        const pts = sloped(xy, zs, (j) => at(l[from + j]) || at(l[from + j - 1]));
        const under = pts.slice(1).map((q, k) => Math.min(q[2], pts[k][2]) < LIFT - 0.5);
        stretches.push({ origin, pts, under });
        i = to;
      }
    });
  }
  for (let i = stretches.length; i < walkDrawn; i++) setDrawable('walk-depth:' + i, null);
  walkDrawn = stretches.length;
  stretches.forEach(({ origin, pts, under }, i) => {
    // drawn over everything, also under ground (it is the way to go), there in a deeper colour: one line for each run
    // of pieces above or under ground
    const b = new MeshBuilder(), mpp = metresPerPixel(origin[1], zoom);
    // its dark edge, all along it, then the band over it
    b.path(pts, false, KIND.walkCasing, () => false);
    for (let a = 0; a < under.length;) {
      let e = a;
      while (e + 1 < under.length && under[e + 1] === under[a]) e++;
      b.path(pts.slice(a, e + 2), false, under[a] ? KIND.walkUnder : KIND.walk, () => false);
      a = e + 1;
    }
    // the stair's steps across the band, level, as wide as the band
    const half = bandWidth(zoom) * mpp * 0.5;
    for (const [x, y, z, ux, uy] of stairTreads(pts)) {
      b.path([[x - uy * half, y + ux * half, z + 0.02], [x + uy * half, y - ux * half, z + 0.02]], false, KIND.walkTread, () => false);
    }
    arrows(b, pts, mpp, zoom);
    setDrawable('walk-depth:' + i, { origin, base: () => map.queryTerrainElevation(origin) ?? 0, zoomFade: () => 1, mesh: b.build() });
  });
}

/** Chevrons along the walk's level stretches (its treads and floors; not up a riser), pointing the way it goes. */
function arrows(b: MeshBuilder, pts: number[][], mpp: number, zoom: number) {
  const spacing = arrowSpacing(zoom) * mpp, arm = arrowSize(zoom) * mpp;
  let next = spacing / 2;
  let d = 0;
  for (let i = 1; i < pts.length; i++) {
    const [ax, ay, az] = pts[i - 1], [bx, by, bz] = pts[i];
    const len = Math.hypot(bx - ax, by - ay);
    // only on the level parts (on a stair, its steps show the way)
    if (!len || az !== bz) { d += len; if (next < d) next = d + spacing / 2; continue; }
    const ux = (bx - ax) / len, uy = (by - ay) / len;
    while (next <= d + len) {
      const t = next - d, tip = [ax + ux * t + ux * arm * 0.5, ay + uy * t + uy * arm * 0.5, az + 0.03];
      // an arrowhead: two arms back from its tip, 35° either side of the way
      const arms = [1, -1].map((side) => {
        const c = Math.cos(Math.PI - 0.62 * side), s = Math.sin(Math.PI - 0.62 * side);
        return [tip[0] + (ux * c - uy * s) * arm, tip[1] + (ux * s + uy * c) * arm, tip[2]];
      });
      b.path([arms[0], tip, arms[1]], false, KIND.walkArrow, () => false);
      next += spacing;
    }
    d += len;
  }
}

function startWalkDepth() {
  // a new or changed journey (its walks are routed bit by bit)
  map.on('sourcedata', (e) => { if (e.sourceId === 'route' && e.sourceDataType === 'content') buildWalk(); });
  map.on('idle', buildWalk);
  map.on('zoomend', buildWalk); // (the arrows' size and spacing)
  SETTINGS.onChange((patch) => { if ('stations3dMap' in patch) buildWalk(); });
  buildWalk();
}

// ---------- The journey's rides through tunnels, under the land on the tilted map (docs/map-terrain.md) ----------
// Flat, a ride's stretch in a tunnel is drawn dashed on the map (journey-map.ts 'route-ride-tunnel'). Draped over the
// tilted land, that line would run over the hills the tunnel goes through. So tilted, each such stretch is drawn in
// 3D at the tunnel's depth (tunnel-depth.ts: never steeper than a railway climbs, under a city DEPTH down), in its line's
// colour in its edge, as the flat line is, seen through the ground; the draped line is put away meanwhile
// (journey-map.ts tiltRoute). A stretch that begins or ends under ground (an underground station) has no mouth there.
// Its heights come from the terrain the map has: drawn again (at the next settle) when more of it comes.

/** A point every this many metres along a tunnel (so it keeps its cover under a valley between them). */
const STEP = 40;
/** The ride's line over its edge (as the flat map's ride line in its casing), a little see-through under ground. */
const LINE_ALPHA = 0.85, EDGE_ALPHA = 0.8;

const rgb = (hex: string): [number, number, number] => {
  const m = /^#?([0-9a-f]{6})$/i.exec(hex);
  const n = m ? parseInt(m[1], 16) : 0x808080;
  return [n >> 16, (n >> 8) & 255, n & 255];
};

/** The ground's height at a point, as the map draws it; null where it has no terrain there yet. */
function ground(p: LngLat): number | null {
  const z = map.queryTerrainElevation(p);
  return z != null && z > 0 ? z : null;
}

let rideKey: unknown[] = [];
/** How many of the terrain's tiles have come (the next settle draws the tunnels again with them). */
let terrainCame = 0;
let rideDrawn = 0;

function buildRide() {
  const on = SETTINGS.prefs().stations3dMap && map.getPitch() > TILTED && !!map.terrain;
  const dark = currentTheme() === 'dark';
  const stretches: { coords: LngLat[]; openStart: boolean; openEnd: boolean; step: number; color: string }[] = [];
  for (const [i, st] of on ? journey.steps.entries() : []) {
    if (st.type !== 'ride') continue;
    const parts = journeyRailParts.get(st.path);
    if (!parts) continue;
    const c = lineColor(st.s.line);
    parts.forEach((part, k) => {
      if (part.under && part.coords.length > 1) {
        // a mouth only where a drawn tunnel meets a drawn track out of it (part.portal): not at the ride's ends (an
        // underground station), nor where the tiles the map has end
        const openStart = !(k > 0 && part.portal), openEnd = !(k < parts.length - 1 && parts[k + 1].portal);
        stretches.push({ coords: part.coords, openStart, openEnd, step: i, color: dark ? c.dline : c.line });
      }
    });
  }
  // the same stretches, the same heights at their mouths, the same look: nothing to do
  const key: unknown[] = [on, dark, journey.overview, journey.step, terrainCame];
  for (const s of stretches) key.push(s.coords, s.color, Math.round(ground(s.coords[0]) ?? 0), Math.round(ground(s.coords[s.coords.length - 1]) ?? 0));
  if (key.length === rideKey.length && key.every((v, i) => v === rideKey[i])) return;
  rideKey = key;
  for (let i = stretches.length; i < rideDrawn; i++) setDrawable('ride-depth:' + i, null);
  rideDrawn = stretches.length;
  const edge: Rgba = dark ? [11, 13, 16, EDGE_ALPHA] : [255, 255, 255, EDGE_ALPHA];
  stretches.forEach((s, i) => {
    const { pts, z } = tunnelLine(s.coords, s.openStart, s.openEnd, ground, STEP);
    const origin = s.coords[0], base = ground(origin) ?? z.find((v) => v != null) ?? 0;
    const anchor = maplibregl.MercatorCoordinate.fromLngLat(origin), m = anchor.meterInMercatorCoordinateUnits();
    const xyz = pts.map((p, j) => {
      const q = maplibregl.MercatorCoordinate.fromLngLat(p);
      return [(q.x - anchor.x) / m, -(q.y - anchor.y) / m, (z[j] ?? base) - base];
    });
    // as the walk's band in its edge (above), in the ride's colours; the other rides of the journey paler
    const b = new MeshBuilder();
    b.path(xyz, false, KIND.walkCasing, () => false);
    b.path(xyz, false, KIND.walkUnder, () => false);
    const dim = journey.overview || journey.step === s.step ? 1 : 0.45;
    // (its heights are as the terrain was when made; made again when more comes)
    setDrawable('ride-depth:' + i, {
      origin, base: () => base, zoomFade: () => 1, mesh: b.build(),
      tint: [[KIND.walkCasing, [edge[0], edge[1], edge[2], edge[3] * dim]], [KIND.walkUnder, [...rgb(s.color), LINE_ALPHA * dim]]],
    });
  });
}

function startRideDepth() {
  // a new or changed journey (its tunnels are found bit by bit, as the map's tracks come)
  map.on('sourcedata', (e) => { if (e.sourceId === 'route' && e.sourceDataType === 'content') buildRide(); });
  map.on('idle', buildRide); // (more terrain may have come)
  map.on('sourcedata', (e) => { if (e.sourceId === 'terrain-dem' && e.tile && rideKey.length > 5) terrainCame++; });
  let tilted = map.getPitch() > TILTED;
  map.on('pitch', () => { const now = map.getPitch() > TILTED; if (now !== tilted) { tilted = now; buildRide(); } });
  SETTINGS.onChange((patch) => { if ('stations3dMap' in patch) buildRide(); });
  buildRide();
}

export function start() {
  ghostLayer.start();
  buildings.start();
  buildingsOutside.start();
  startBridgeLayer();
  stationGhost.start();
  startTunnelIcons();
  startWalkDepth();
  startRideDepth();
}
