// Tilted-map extras: 3D buildings, 3D bridges, road tunnel icons, 3D walk & ride tunnels (docs/map-terrain.md)
import * as maplibregl from 'maplibre-gl';
import { CHECK_STYLES, map, transportSource } from './map.ts';
import { nearLines, tunnelPortals, KIND, MeshBuilder, sloped, stairTreads } from '../xray-geometry.ts';
import { currentTheme } from '../theme.ts';
import { overDraped } from './terrain.ts';
import * as xrayLayer from './xray-layer.ts';
import { LAYER as XRAY_LAYER, setDrawable, type Rgba } from './xray-layer.ts';
import { journey } from './state.ts';
import { s3Plan } from './station-walk.ts';
import { SETTINGS } from '../settings.ts';
import { journeyRailParts, lineColor } from './journey-steps.ts';
import { tunnelLine } from '../tunnel-depth.ts';
import { TILTED } from './vehicle-3d.ts';
import * as buildings from './buildings.ts';
import { startBridgeLayer } from './bridge-layer.ts';
import { metresPerPixel } from '../geo.ts';

function localFrame(origin: LngLat | maplibregl.LngLat) {
  const anchor = maplibregl.MercatorCoordinate.fromLngLat(origin), s = anchor.meterInMercatorCoordinateUnits();
  return {
    toXY: (ll: readonly number[]): XY => {
      const m = maplibregl.MercatorCoordinate.fromLngLat(ll as LngLat);
      return [(m.x - anchor.x) / s, -(m.y - anchor.y) / s];
    },
    toLngLat: (p: XY) => new maplibregl.MercatorCoordinate(anchor.x + p[0] * s, anchor.y - p[1] * s).toLngLat(),
  };
}

// ---- Road tunnel portal icons ----
const SOURCE = 'tunnel-portals', LAYER = 'tunnel-portals', ICON_ZOOM = 14, MINOR_LENGTH = 150, NEAR_TRACK = 8;
const ROADS = new Set(['motorway', 'trunk', 'primary', 'secondary', 'tertiary']);
let portals: GeoJSON.FeatureCollection<GeoJSON.Point> = { type: 'FeatureCollection', features: [] };
let built: { center: maplibregl.LngLat; zoom: number } | null = null;

function icon(dark: boolean): ImageData {
  const size = 44, c = document.createElement('canvas');
  c.width = c.height = size;
  const g = c.getContext('2d')!, bg = dark ? '#262b38' : '#ffffff';
  g.scale(2, 2);
  g.beginPath(); g.arc(11, 11, 10, 0, Math.PI * 2);
  g.fillStyle = bg; g.fill();
  g.lineWidth = 1.2; g.strokeStyle = dark ? '#8d97b0' : '#6b7489'; g.stroke();
  g.beginPath(); g.moveTo(5.2, 16); g.lineTo(5.2, 10.5); g.arc(11, 10.5, 5.8, Math.PI, 0); g.lineTo(16.8, 16); g.closePath();
  g.fillStyle = dark ? '#d6dcec' : '#3e4760'; g.fill();
  g.beginPath(); g.moveTo(8.4, 16); g.lineTo(13.6, 16); g.lineTo(12, 10.8); g.lineTo(10, 10.8); g.closePath();
  g.fillStyle = bg; g.fill();
  return g.getImageData(0, 0, size, size);
}

function ensure() {
  try {
    if (!map.getSource('route')) return;
    const id = 'tunnel-' + currentTheme();
    if (!map.hasImage(id)) map.addImage(id, icon(id === 'tunnel-dark'), { pixelRatio: 2 });
    if (!map.getSource(SOURCE)) map.addSource(SOURCE, { type: 'geojson', data: portals });
    const order = map.getLayersOrder(), before = overDraped(LAYER, XRAY_LAYER, buildings.LAYER, 'bridges');
    if (!map.getLayer(LAYER)) map.addLayer({ id: LAYER, type: 'symbol', source: SOURCE, minzoom: ICON_ZOOM, layout: { 'icon-image': id, 'icon-size': 1, 'icon-padding': 1 } }, before);
    else if (before && order[order.indexOf(before) - 1] !== LAYER) map.moveLayer(LAYER, before);
    if (map.getLayoutProperty(LAYER, 'icon-image') !== id) map.setLayoutProperty(LAYER, 'icon-image', id);
  } catch { /* style loading */ }
}

function updatePortals() {
  if (map.getZoom() < ICON_ZOOM - 0.5) return;
  const center = map.getCenter(), zoom = map.getZoom();
  if (built && Math.abs(built.zoom - zoom) < 0.5 && map.project(built.center).dist(map.project(center)) < map.getContainer().clientWidth * 0.2) return;
  const source = transportSource();
  if (!source) return;
  const { toXY, toLngLat } = localFrame(center);
  const major: XY[][] = [], minor: XY[][] = [], tracks: XY[][] = [];
  const filter: maplibregl.FilterSpecification = ['any',
    ['all', ['==', ['get', 'brunnel'], 'tunnel'], ['in', ['get', 'class'], ['literal', [...ROADS, 'minor']]]],
    ['all', ['==', ['get', 'class'], 'rail'], ['!=', ['get', 'brunnel'], 'tunnel']]];
  for (const f of map.querySourceFeatures(source, { sourceLayer: 'transportation', filter, validate: CHECK_STYLES })) {
    const cls = String(f.properties.class), tunnel = f.properties.brunnel === 'tunnel';
    const into = cls === 'rail' ? (tunnel ? null : tracks) : !tunnel ? null : ROADS.has(cls) ? major : minor;
    if (!into) continue;
    const g = f.geometry;
    for (const l of g.type === 'LineString' ? [g.coordinates] : g.type === 'MultiLineString' ? g.coordinates : []) into.push(l.map(toXY));
  }
  const b = map.getBounds(), padX = (b.getEast() - b.getWest()) * 0.03, padY = (b.getNorth() - b.getSouth()) * 0.03;
  const nearTrack = nearLines(tracks, NEAR_TRACK);
  const inside = (p: XY) => {
    const ll = toLngLat(p);
    return ll.lng > b.getWest() + padX && ll.lng < b.getEast() - padX && ll.lat > b.getSouth() + padY && ll.lat < b.getNorth() - padY && !nearTrack(p);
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

// ---- 3D walk depth & stairs ----
const lerp = (zoom: number, z0: number, v0: number, z1: number, v1: number) => v0 + (v1 - v0) * Math.min(1, Math.max(0, (zoom - z0) / (z1 - z0)));
const STOREY = 4.5, LIFT = 0.4;
const sameKey = (a: unknown[], b: unknown[]) => a.length === b.length && a.every((v, i) => v === b[i]);

function levelZ(level: number, model: StationModel | undefined): number {
  const table = model?.levels;
  if (!table || table.length < 2) return level * STOREY;
  const lo = Math.floor(level), hi = Math.ceil(level);
  const z = (id: number) => {
    const exact = table.find((l) => l.id === id);
    if (exact) return exact.z;
    const first = table[0], last = table[table.length - 1];
    return id < first.id ? first.z - (first.id - id) * STOREY : last.z + (id - last.id) * STOREY;
  };
  return lo === hi ? z(lo) : z(lo) + (z(hi) - z(lo)) * (level - lo);
}

let walkKey: unknown[] = [], walkDrawn = 0;
function buildWalk() {
  const steps = journey.steps, on = SETTINGS.prefs().stations3dMap, zoom = Math.round(map.getZoom() * 2) / 2;
  const key = [on, zoom, ...steps.flatMap((st) => (st.type === 'walk' || st.type === 'change' ? [st.lines, st.walks] : []))];
  if (sameKey(key, walkKey)) return;
  walkKey = key;
  const stretches: { origin: LngLat; pts: number[][]; under: boolean[] }[] = [];
  for (const st of on ? steps : []) {
    if ((st.type !== 'walk' && st.type !== 'change') || !st.lines) continue;
    const plan = s3Plan(st), model = plan ? window.STATION3D?.[plan.key] : undefined;
    const lifts = (st.floors ?? []).filter((f) => f.connector === 'lift').map((f) => f.at);
    const isLift = (q: LngLat) => lifts.some((p) => Math.abs(p[0] - q[0]) < 1e-6 && Math.abs(p[1] - q[1]) < 1e-6);
    st.lines.forEach((l, k) => {
      const raw = st.walks?.[k]?.levels;
      if (!raw?.some((v) => v)) return;
      const levels = l.map((_, i) => raw[i] ?? 0);
      for (let i = 0; i < l.length; i++) {
        if (!levels[i]) continue;
        const from = Math.max(0, i - 1);
        let to = i;
        while (to + 1 < l.length && levels[to + 1]) to++;
        to = Math.min(l.length - 1, to + 1);
        const origin = levels[from] ? l[to] : l[from], { toXY } = localFrame(origin);
        const xy: number[][] = [], zs: number[] = [];
        for (let j = from; j <= to; j++) { xy.push(toXY(l[j])); zs.push(levelZ(levels[j], model) + LIFT); }
        const pts = sloped(xy, zs, (j) => isLift(l[from + j]) || isLift(l[from + j - 1]));
        stretches.push({ origin, pts, under: pts.slice(1).map((q, m) => Math.min(q[2], pts[m][2]) < LIFT - 0.5) });
        i = to;
      }
    });
  }
  for (let i = stretches.length; i < walkDrawn; i++) setDrawable('walk-depth:' + i, null);
  walkDrawn = stretches.length;
  stretches.forEach(({ origin, pts, under }, i) => {
    const b = new MeshBuilder(), mpp = metresPerPixel(origin[1], zoom), half = lerp(zoom, 10, 3.5, 17, 8) * mpp * 0.5;
    b.path(pts, false, KIND.walkCasing);
    for (let a = 0; a < under.length;) {
      let e = a;
      while (e + 1 < under.length && under[e + 1] === under[a]) e++;
      b.path(pts.slice(a, e + 2), false, under[a] ? KIND.walkUnder : KIND.walk);
      a = e + 1;
    }
    for (const [x, y, z, ux, uy] of stairTreads(pts)) {
      b.path([[x - uy * half, y + ux * half, z + 0.02], [x + uy * half, y - ux * half, z + 0.02]], false, KIND.walkTread);
    }
    arrows(b, pts, mpp, zoom);
    setDrawable('walk-depth:' + i, { origin, base: () => map.queryTerrainElevation(origin) ?? 0, mesh: b.build() });
  });
}

function arrows(b: MeshBuilder, pts: number[][], mpp: number, zoom: number) {
  const spacing = lerp(zoom, 14.5, 18, 18, 30) * mpp, arm = 6 * lerp(zoom, 14.5, 0.6, 17, 1) * mpp;
  let next = spacing / 2, d = 0;
  for (let i = 1; i < pts.length; i++) {
    const [ax, ay, az] = pts[i - 1], [bx, by, bz] = pts[i], len = Math.hypot(bx - ax, by - ay);
    if (!len || az !== bz) { d += len; if (next < d) next = d + spacing / 2; continue; }
    const ux = (bx - ax) / len, uy = (by - ay) / len;
    while (next <= d + len) {
      const t = next - d, tip = [ax + ux * (t + arm * 0.5), ay + uy * (t + arm * 0.5), az + 0.03];
      const arms = [1, -1].map((side) => {
        const c = Math.cos(Math.PI - 0.62 * side), s = Math.sin(Math.PI - 0.62 * side);
        return [tip[0] + (ux * c - uy * s) * arm, tip[1] + (ux * s + uy * c) * arm, tip[2]];
      });
      b.path([arms[0], tip, arms[1]], false, KIND.walkArrow);
      next += spacing;
    }
    d += len;
  }
}

// ---- 3D ride tunnels ----
const rgb = (hex: string): [number, number, number] => {
  const m = /^#?([0-9a-f]{6})$/i.exec(hex), n = m ? parseInt(m[1], 16) : 0x808080;
  return [n >> 16, (n >> 8) & 255, n & 255];
};
const ground = (p: LngLat): number | null => { const z = map.queryTerrainElevation(p); return z != null && z > 0 ? z : null; };

let rideKey: unknown[] = [], terrainCame = 0, rideDrawn = 0;
function buildRide() {
  const on = SETTINGS.prefs().stations3dMap && map.getPitch() > TILTED && !!map.terrain, dark = currentTheme() === 'dark';
  const stretches: { coords: LngLat[]; openStart: boolean; openEnd: boolean; step: number; color: string }[] = [];
  for (const [i, st] of on ? journey.steps.entries() : []) {
    if (st.type !== 'ride') continue;
    const parts = journeyRailParts.get(st.path);
    if (!parts) continue;
    const c = lineColor(st.s.line);
    parts.forEach((part, k) => {
      if (part.under && part.coords.length > 1) {
        stretches.push({ coords: part.coords, openStart: !(k > 0 && part.portal), openEnd: !(k < parts.length - 1 && parts[k + 1].portal), step: i, color: dark ? c.dline : c.line });
      }
    });
  }
  const key: unknown[] = [on, dark, journey.overview, journey.step, terrainCame];
  for (const s of stretches) key.push(s.coords, s.color, Math.round(ground(s.coords[0]) ?? 0), Math.round(ground(s.coords[s.coords.length - 1]) ?? 0));
  if (sameKey(key, rideKey)) return;
  rideKey = key;
  for (let i = stretches.length; i < rideDrawn; i++) setDrawable('ride-depth:' + i, null);
  rideDrawn = stretches.length;
  const edge: Rgba = dark ? [11, 13, 16, 0.8] : [255, 255, 255, 0.8];
  stretches.forEach((s, i) => {
    const { pts, z } = tunnelLine(s.coords, s.openStart, s.openEnd, ground, 40);
    const origin = s.coords[0], base = ground(origin) ?? z.find((v) => v != null) ?? 0, { toXY } = localFrame(origin);
    const xyz = pts.map((p, j) => [...toXY(p), (z[j] ?? base) - base]);
    const b = new MeshBuilder();
    b.path(xyz, false, KIND.walkCasing);
    b.path(xyz, false, KIND.walkUnder);
    const dim = journey.overview || journey.step === s.step ? 1 : 0.45;
    setDrawable('ride-depth:' + i, {
      origin, base: () => base, mesh: b.build(),
      tint: [[KIND.walkCasing, [edge[0], edge[1], edge[2], edge[3] * dim]], [KIND.walkUnder, [...rgb(s.color), 0.85 * dim]]],
    });
  });
}

export function start() {
  xrayLayer.start();
  try { indexedDB.deleteDatabase('santiago-glass'); } catch { /* ignore */ }
  buildings.start();
  startBridgeLayer();
  map.on('styledata', ensure);
  map.on('idle', () => { updatePortals(); buildWalk(); buildRide(); });
  map.on('zoomend', buildWalk);
  map.on('sourcedata', (e) => {
    if (e.sourceId === 'route' && e.sourceDataType === 'content') { buildWalk(); buildRide(); }
    if (e.sourceId === 'terrain-dem' && e.tile && rideKey.length > 5) terrainCame++;
  });
  let tilted = map.getPitch() > TILTED;
  map.on('pitch', () => { const now = map.getPitch() > TILTED; if (now !== tilted) { tilted = now; buildRide(); } });
  SETTINGS.onChange((patch) => { if ('stations3dMap' in patch) { buildWalk(); buildRide(); } });
  ensure();
  updatePortals();
  buildWalk();
  buildRide();
}
