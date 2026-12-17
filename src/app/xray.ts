// Tilted-map extras: 3D buildings, 3D bridges, road tunnel icons, 3D walk & ride tunnels (docs/map-terrain.md)
import type * as maplibregl from 'maplibre-gl';
import { CHECK_STYLES, map, transportSource } from './map.ts';
import { nearLines, tunnelPortals, KIND, MeshBuilder, sloped, stairTreads } from '../xray-geometry.ts';
import { mercatorLngLat, mercatorMetres } from '../building-tiles.ts';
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
import { clamp, metresPerPixel } from '../geo.ts';

const SOURCE = 'tunnel-portals', LAYER = 'tunnel-portals', ICON_ZOOM = 14, MINOR_LENGTH = 150, NEAR_TRACK = 8;
const ROADS = new Set(['motorway', 'trunk', 'primary', 'secondary', 'tertiary']);
const STOREY = 4.5, LIFT = 0.4, ARROW_COS = Math.cos(Math.PI - 0.62), ARROW_SIN = Math.sin(Math.PI - 0.62);
let portals: GeoJSON.FeatureCollection<GeoJSON.Point> = { type: 'FeatureCollection', features: [] };
let built: { center: maplibregl.LngLat; zoom: number } | null = null;
function icon(dark: boolean): ImageData {
  const size = 44, c = Object.assign(document.createElement('canvas'), { width: 44, height: 44 }), g = c.getContext('2d')!, bg = dark ? '#262b38' : '#ffffff';
  g.scale(2, 2);
  const paint = (fill: string, path: () => void, stroke?: string) => {
    g.beginPath();
    path();
    g.fillStyle = fill;
    g.fill();
    if (!stroke) return;
    g.lineWidth = 1.2;
    g.strokeStyle = stroke;
    g.stroke();
  };
  paint(bg, () => g.arc(11, 11, 10, 0, Math.PI * 2), dark ? '#8d97b0' : '#6b7489');
  paint(dark ? '#d6dcec' : '#3e4760', () => g.fill(new Path2D('M5.2 16V10.5A5.8 5.8 0 0 1 16.8 10.5V16Z')));
  paint(bg, () => g.fill(new Path2D('M8.4 16H13.6L12 10.8H10Z')));
  return g.getImageData(0, 0, size, size);
}
function ensure() {
  try {
    if (!map.getSource('route')) return;
    const id = 'tunnel-' + currentTheme();
    if (!map.hasImage(id)) map.addImage(id, icon(id === 'tunnel-dark'), { pixelRatio: 2 });
    if (!map.getSource(SOURCE)) map.addSource(SOURCE, { type: 'geojson', data: portals });
    const spec: maplibregl.LayerSpecification = { id: LAYER, type: 'symbol', source: SOURCE, minzoom: ICON_ZOOM, layout: { 'icon-image': id, 'icon-size': 1, 'icon-padding': 1 } };
    buildings.ensureLayer(LAYER, spec, overDraped(LAYER, XRAY_LAYER, buildings.LAYER, 'bridges'));
    if (map.getLayoutProperty(LAYER, 'icon-image') !== id) map.setLayoutProperty(LAYER, 'icon-image', id);
  } catch { /* style loading */ }
}
function updatePortals() {
  const center = map.getCenter(), zoom = map.getZoom(), source = transportSource();
  if (zoom < ICON_ZOOM - 0.5 || !source) return;
  if (built && Math.abs(built.zoom - zoom) < 0.5 && map.project(built.center).dist(map.project(center)) < map.getContainer().clientWidth * 0.2) return;
  const origin: LngLat = [center.lng, center.lat], major: XY[][] = [], minor: XY[][] = [], tracks: XY[][] = [];
  const filter: maplibregl.FilterSpecification = [
    'any',
    ['all', ['==', ['get', 'brunnel'], 'tunnel'], ['in', ['get', 'class'], ['literal', [...ROADS, 'minor']]]],
    ['all', ['==', ['get', 'class'], 'rail'], ['!=', ['get', 'brunnel'], 'tunnel']],
  ];
  for (const f of map.querySourceFeatures(source, { sourceLayer: 'transportation', filter, validate: CHECK_STYLES })) {
    const cls = String(f.properties.class), tunnel = f.properties.brunnel === 'tunnel';
    const into = cls === 'rail' ? (tunnel ? null : tracks) : !tunnel ? null : ROADS.has(cls) ? major : minor, g = into ? f.geometry : null;
    for (const l of g?.type === 'LineString' ? [g.coordinates] : g?.type === 'MultiLineString' ? g.coordinates : []) into!.push(l.map((p) => mercatorMetres(origin, p as LngLat)));
  }
  const b = map.getBounds(), px = (b.getEast() - b.getWest()) * 0.03, py = (b.getNorth() - b.getSouth()) * 0.03, nearTrack = nearLines(tracks, NEAR_TRACK);
  const inside = (p: XY, [lng, lat] = mercatorLngLat(origin, p[0], p[1])) =>
    lng > b.getWest() + px && lng < b.getEast() - px && lat > b.getSouth() + py && lat < b.getNorth() - py && !nearTrack(p);
  portals = {
    type: 'FeatureCollection',
    features: [...tunnelPortals(major, inside), ...tunnelPortals(minor, inside, MINOR_LENGTH)].map((p) => ({
      type: 'Feature', properties: {}, geometry: { type: 'Point', coordinates: mercatorLngLat(origin, p[0], p[1]) },
    })),
  };
  built = { center, zoom };
  ensure();
  (map.getSource(SOURCE) as maplibregl.GeoJSONSource | undefined)?.setData(portals);
}

const lerp = (zoom: number, z0: number, v0: number, z1: number, v1: number) => v0 + (v1 - v0) * clamp((zoom - z0) / (z1 - z0), 0, 1);
const sameKey = (a: unknown[], b: unknown[]) => a.length === b.length && a.every((v, i) => v === b[i]);
const ground = (p: LngLat, z = map.queryTerrainElevation(p)): number | null => (z != null && z > 0 ? z : null);
const clearExtra = (prefix: string, from: number, prev: number) => {
  for (let i = from; i < prev; i++) setDrawable(prefix + i, null);
  return from;
};
function levelZ(level: number, model: StationModel | undefined): number {
  const table = model?.levels;
  if (!table || table.length < 2) return level * STOREY;
  const lo = Math.floor(level), hi = Math.ceil(level);
  const z = (id: number) => table.find((l) => l.id === id)?.z
    ?? (id < table[0].id ? table[0].z - (table[0].id - id) * STOREY : table[table.length - 1].z + (id - table[table.length - 1].id) * STOREY);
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
        const origin = levels[from] ? l[to] : l[from];
        const pts = sloped(
          l.slice(from, to + 1).map((p) => mercatorMetres(origin, p)),
          levels.slice(from, to + 1).map((lv) => levelZ(lv, model) + LIFT),
          (j) => isLift(l[from + j]) || isLift(l[from + j - 1]),
        );
        stretches.push({ origin, pts, under: pts.slice(1).map((q, m) => Math.min(q[2], pts[m][2]) < LIFT - 0.5) });
        i = to;
      }
    });
  }
  walkDrawn = clearExtra('walk-depth:', stretches.length, walkDrawn);
  stretches.forEach(({ origin, pts, under }, i) => {
    const b = new MeshBuilder(), mpp = metresPerPixel(origin[1], zoom), half = lerp(zoom, 10, 3.5, 17, 8) * mpp * 0.5;
    b.path(pts, false, KIND.walkCasing);
    for (let a = 0; a < under.length;) {
      let e = a;
      while (e + 1 < under.length && under[e + 1] === under[a]) e++;
      b.path(pts.slice(a, e + 2), false, under[a] ? KIND.walkUnder : KIND.walk);
      a = e + 1;
    }
    for (const [x, y, z, ux, uy] of stairTreads(pts))
      b.path([[x - uy * half, y + ux * half, z + 0.02], [x + uy * half, y - ux * half, z + 0.02]], false, KIND.walkTread);
    const spacing = lerp(zoom, 14.5, 18, 18, 30) * mpp, arm = 6 * lerp(zoom, 14.5, 0.6, 17, 1) * mpp;
    for (let j = 1, next = spacing / 2, d = 0; j < pts.length; j++) {
      const [ax, ay, az] = pts[j - 1], [bx, by, bz] = pts[j], len = Math.hypot(bx - ax, by - ay);
      if (!len || az !== bz) {
        d += len;
        if (next < d) next = d + spacing / 2;
        continue;
      }
      const ux = (bx - ax) / len, uy = (by - ay) / len;
      while (next <= d + len) {
        const t = next - d, tip = [ax + ux * (t + arm * 0.5), ay + uy * (t + arm * 0.5), az + 0.03];
        b.path([
          [tip[0] + (ux * ARROW_COS - uy * ARROW_SIN) * arm, tip[1] + (ux * ARROW_SIN + uy * ARROW_COS) * arm, tip[2]],
          tip,
          [tip[0] + (ux * ARROW_COS + uy * ARROW_SIN) * arm, tip[1] + (-ux * ARROW_SIN + uy * ARROW_COS) * arm, tip[2]],
        ], false, KIND.walkArrow);
        next += spacing;
      }
      d += len;
    }
    setDrawable('walk-depth:' + i, { origin, base: () => map.queryTerrainElevation(origin) ?? 0, mesh: b.build() });
  });
}

let rideKey: unknown[] = [], terrainCame = 0, rideDrawn = 0;
function buildRide() {
  const on = SETTINGS.prefs().stations3dMap && map.getPitch() > TILTED && !!map.terrain, dark = currentTheme() === 'dark';
  const stretches: { coords: LngLat[]; openStart: boolean; openEnd: boolean; step: number; color: string }[] = [];
  for (const [i, st] of on ? journey.steps.entries() : []) {
    if (st.type !== 'ride') continue;
    const parts = journeyRailParts.get(st.path), c = lineColor(st.s.line);
    parts?.forEach((part, k) => part.under && part.coords.length > 1 && stretches.push({
      coords: part.coords, openStart: !(k > 0 && part.portal), openEnd: !(k < parts.length - 1 && parts[k + 1].portal), step: i, color: dark ? c.dline : c.line,
    }));
  }
  const key: unknown[] = [on, dark, journey.overview, journey.step, terrainCame,
    ...stretches.flatMap((s) => [s.coords, s.color, Math.round(ground(s.coords[0]) ?? 0), Math.round(ground(s.coords[s.coords.length - 1]) ?? 0)])];
  if (sameKey(key, rideKey)) return;
  rideKey = key;
  rideDrawn = clearExtra('ride-depth:', stretches.length, rideDrawn);
  const edge: Rgba = dark ? [11, 13, 16, 0.8] : [255, 255, 255, 0.8];
  stretches.forEach((s, i) => {
    const { pts, z } = tunnelLine(s.coords, s.openStart, s.openEnd, ground, 40), origin = s.coords[0];
    const base = ground(origin) ?? z.find((v) => v != null) ?? 0, xyz = pts.map((p, j) => [...mercatorMetres(origin, p), (z[j] ?? base) - base]);
    const b = new MeshBuilder(), dim = journey.overview || journey.step === s.step ? 1 : 0.45;
    b.path(xyz, false, KIND.walkCasing);
    b.path(xyz, false, KIND.walkUnder);
    const m = /^#?([0-9a-f]{6})$/i.exec(s.color), n = m ? parseInt(m[1], 16) : 0x808080;
    setDrawable('ride-depth:' + i, {
      origin, base: () => base, mesh: b.build(),
      tint: [[KIND.walkCasing, [edge[0], edge[1], edge[2], edge[3] * dim]], [KIND.walkUnder, [n >> 16, (n >> 8) & 255, n & 255, 0.85 * dim]]],
    });
  });
}

export function start() {
  xrayLayer.start();
  try { indexedDB.deleteDatabase('santiago-glass'); } catch { /* ignore */ }
  buildings.start();
  startBridgeLayer();
  const rebuild = () => {
    buildWalk();
    buildRide();
  };
  let tilted = map.getPitch() > TILTED;
  for (const [ev, fn] of [
    ['styledata', ensure],
    ['idle', () => {
      updatePortals();
      rebuild();
    }],
    ['zoomend', buildWalk],
    ['sourcedata', (e: maplibregl.MapSourceDataEvent) => {
      if (e.sourceId === 'route' && e.sourceDataType === 'content') rebuild();
      if (e.sourceId === 'terrain-dem' && e.tile && rideKey.length > 5) terrainCame++;
    }],
    ['pitch', () => {
      const now = map.getPitch() > TILTED;
      if (now !== tilted) {
        tilted = now;
        buildRide();
      }
    }],
  ] as const) map.on(ev as never, fn as never);
  SETTINGS.onChange((patch) => 'stations3dMap' in patch && rebuild());
  ensure();
  updatePortals();
  rebuild();
}
