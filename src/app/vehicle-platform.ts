// Only a vehicle in focus or on the chosen journey calls this, when it comes up to its stop.
// Sector letters are ATLAS points. The kerb itself needs a surveyed span or a mapped platform outline.
import { Station3D, stationRouter } from '../station3d.ts';
import { PLATFORMS, platformDetail } from './platforms.ts';
import { KANTE_LIVE } from '../live.ts';
import type { KanteShownVehicle } from '../live.ts';
import { project, cumKm } from './ride-detect.ts';

type Point = { x: number; y: number };
const keyOf = (ll: LngLat) => Math.round(ll[0] * 1e5) + ',' + Math.round(ll[1] * 1e5);
const modelLines = new WeakMap<StationModel, Map<string, LngLat[][]>>();
const models = new Map<string, StationModel | null>();
let tramStops: Map<string, { uic: string; ref: string }> | undefined;

function modelAt(uic: string) {
  const key = Station3D.has(uic);
  if (!key) return null;
  if (!models.has(key)) {
    models.set(key, null);
    Station3D.loadData(key).then(m => models.set(key, m));
  }
  return models.get(key);
}
function tramEdge(s: KanteShownVehicle, key: string) {
  if (!tramStops && PLATFORMS.size) {
    tramStops = new Map();
    for (const uic of Object.keys(window.STATION3D_INDEX || {})) {
      for (const e of PLATFORMS.get(uic)?.edges || []) tramStops.set(keyOf(e.ll), { uic, ref: e.ref });
    }
  }
  const edge = tramStops?.get(key), m = edge && modelAt(edge.uic), router = stationRouter();
  if (!edge || !m || !router) return [];
  let cache = modelLines.get(m);
  if (!cache) { cache = new Map(); modelLines.set(m, cache); }
  const way = [key, s.rec.hopPath, s.prev?.hopPath, s.rec.onward?.hopPath, s.rec.behind?.hopPath].join('|');
  const cached = cache.get(way);
  if (cached) return cached;
  const stop = m.stops.find(st => st.mode === 'tram' && st.uic === edge.uic && st.ref === edge.ref);
  if (!stop) return [];
  // Only the long sides immediately beside this track, on a mapped platform with the same designation.
  const body = KANTE_LIVE.bodyAt(s.rec, 1, 65, s.prev);
  if (!body) return [];
  const cum = cumKm(body), lines: LngLat[][] = [];
  for (const area of m.areas) {
    if (area.derived || area.level !== stop.level || area.kind !== 'platform' || !area.refs?.includes(edge.ref)) continue;
    const ring = area.ring.map(xy => router.toLngLat(m, xy));
    for (let i = 0; i < ring.length; i++) {
      const a = ring[i], b = ring[(i + 1) % ring.length];
      const p = project(body, cum, a), q = project(body, cum, b);
      if (p && q && Math.max(p.d, q.d) < 4 && Math.abs(p.km - q.km) * 1000 > 0.85 * KANTE_LIVE.distKm(a, b) * 1000) lines.push([a, b]);
    }
  }
  if (cache.size > 150) cache.clear();
  cache.set(way, lines);
  return lines;
}
export function drawVehiclePlatform(ctx: CanvasRenderingContext2D, s: KanteShownVehicle,
  screen: (p: LngLat) => Point, color: string) {
  const mode = s.rec.line?.mode;
  if (mode !== 'tram' && mode !== 'rail') return;
  if (KANTE_LIVE.distKm(s.ll, s.rec.to) > 0.09) return;
  const key = keyOf(s.rec.to), data = platformDetail.sectors?.[key];
  let lines: LngLat[][] = [];
  if (mode === 'rail' && data) {
    const [uic, ref] = data, m = modelAt(uic), router = stationRouter();
    if (m && router) lines = (m.sectorSpans || []).filter(sp => sp.ref === ref).map(sp =>
      (sp.line || [sp.a, sp.b]).map(xy => router.toLngLat(m, xy)));
  } else if (mode === 'tram') lines = tramEdge(s, key);
  if (!lines.length && !data) return;
  ctx.save();
  ctx.globalAlpha = 0.7; ctx.strokeStyle = color; ctx.lineWidth = 1; ctx.beginPath();
  for (const line of lines) line.forEach((ll, i) => {
    const p = screen(ll);
    if (i) ctx.lineTo(p.x, p.y); else ctx.moveTo(p.x, p.y);
  });
  ctx.stroke();
  if (mode === 'rail' && data) {
    ctx.fillStyle = color; ctx.font = '600 11px system-ui'; ctx.textAlign = 'center';
    for (const [name, x, y] of data[2]) { const p = screen([x / 1e5, y / 1e5]); ctx.fillText(name, p.x, p.y - 3); }
  }
  ctx.restore();
}
