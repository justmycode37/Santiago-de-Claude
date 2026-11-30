// ---------- The journey's rides through tunnels, under the land on the tilted map (docs/map-terrain.md) ----------
// Flat, a ride's stretch in a tunnel is drawn dashed on the map (journey-map.ts 'route-ride-tunnel'). Draped over the
// tilted land, that line would run over the hills the tunnel goes through. So tilted, each such stretch is drawn in
// 3D at the tunnel's depth (tunnel-depth.ts: never steeper than a railway climbs, under a city DEPTH down), in its line's
// colour in its edge, as the flat line is, seen through the ground; the draped line is put away meanwhile
// (journey-map.ts tiltRoute). A stretch that begins or ends under ground (an underground station) has no mouth there.
// Its heights come from the terrain the map has: drawn again (at the next settle) when more of it comes.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { journey } from './state.ts';
import { journeyRailParts, lineColor } from './journey-steps.ts';
import { setDrawable, type Rgba } from './ghost-layer.ts';
import { KIND, MeshBuilder } from '../ghost-geometry.ts';
import { tunnelLine } from '../tunnel-depth.ts';
import { SETTINGS } from '../settings.ts';
import { currentTheme } from '../theme.ts';
import { TILTED } from './vehicle-3d.ts';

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

let lastKey: unknown[] = [];
/** How many of the terrain's tiles have come (the next settle draws the tunnels again with them). */
let terrainCame = 0;
let drawn = 0;

function build() {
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
  if (key.length === lastKey.length && key.every((v, i) => v === lastKey[i])) return;
  lastKey = key;
  for (let i = stretches.length; i < drawn; i++) setDrawable('ride-depth:' + i, null);
  drawn = stretches.length;
  const edge: Rgba = dark ? [11, 13, 16, EDGE_ALPHA] : [255, 255, 255, EDGE_ALPHA];
  stretches.forEach((s, i) => {
    const { pts, z } = tunnelLine(s.coords, s.openStart, s.openEnd, ground, STEP);
    const origin = s.coords[0], base = ground(origin) ?? z.find((v) => v != null) ?? 0;
    const anchor = maplibregl.MercatorCoordinate.fromLngLat(origin), m = anchor.meterInMercatorCoordinateUnits();
    const xyz = pts.map((p, j) => {
      const q = maplibregl.MercatorCoordinate.fromLngLat(p);
      return [(q.x - anchor.x) / m, -(q.y - anchor.y) / m, (z[j] ?? base) - base];
    });
    // as the walk's band in its edge (walk-depth.ts), in the ride's colours; the other rides of the journey paler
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

/** What this part does when it starts (xray.ts). */
export function start() {
  // a new or changed journey (its tunnels are found bit by bit, as the map's tracks come)
  map.on('sourcedata', (e) => { if (e.sourceId === 'route' && e.sourceDataType === 'content') build(); });
  map.on('idle', build); // (more terrain may have come)
  map.on('sourcedata', (e) => { if (e.sourceId === 'terrain-dem' && e.tile && lastKey.length > 5) terrainCame++; });
  let tilted = map.getPitch() > TILTED;
  map.on('pitch', () => { const now = map.getPitch() > TILTED; if (now !== tilted) { tilted = now; build(); } });
  SETTINGS.onChange((patch) => { if ('stations3dMap' in patch) build(); });
  build();
}
