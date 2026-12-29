// Tilted-map extras: WebGL2 x-ray lines, 3D buildings/bridges bootstrap, road tunnel icons, 3D walk & ride tunnels.
import type * as maplibregl from 'maplibre-gl';
import { CHECK_STYLES, map, transportSource } from './map.ts';
import {
  KIND,
  KINDS,
  MeshBuilder,
  nearLines,
  sloped,
  stairTreads,
  tunnelLine,
  tunnelPortals,
  type LineMesh,
} from '../bridge-decks.ts';
import { mercatorLngLat, mercatorMetres } from '../building-tiles.ts';
import { currentTheme } from '../theme.ts';
import { overDraped, ramp } from './terrain.ts';
import * as buildings from './buildings.ts';
import { journey } from './state.ts';
import { s3Plan } from './station-walk.ts';
import { SETTINGS } from '../settings.ts';
import { TUNNEL_OPACITY, W, transitView } from './journey-map.ts';
import { colorsOnMap, journeyRailParts, lineColor } from './journey-steps.ts';
import { TUNNEL_RAMP_M } from '../live-lines.ts';
import { TILTED } from './vehicle-3d.ts';
import { startBridgeLayer } from './bridge-layer.ts';
import { clamp, metresPerPixel } from '../geo.ts';
import { lookIs13 } from '../shell/look.ts';

export type Rgba = [number, number, number, number];
type Drawable = {
  origin: LngLat;
  base: () => number;
  mesh: LineMesh;
  depths?: Float32Array;
  tunnel?: boolean;
  tint?: [kind: number, color: Rgba][];
  dots?: boolean;
};
type Held = Drawable & {
  gpu: { vao: WebGLVertexArrayObject; buffer: WebGLBuffer; depths?: WebGLBuffer } | null;
  matrix: Float32Array;
};
export const LAYER = 'xray';
const FLAT = 3,
  FADE_END = 12,
  SOFT = 0.6,
  WIDTH = [8, 8, 2.4, 10.5, 1.4],
  held = new Map<string, Held>();
const PORTAL_ID = 'tunnel-portals',
  ICON_ZOOM = 14,
  MINOR_LENGTH = 150,
  NEAR_TRACK = 8,
  STOREY = 4.5,
  LIFT = 0.4;
const ROADS = new Set(['motorway', 'trunk', 'primary', 'secondary', 'tertiary']),
  ARROW_COS = Math.cos(Math.PI - 0.62),
  ARROW_SIN = Math.sin(Math.PI - 0.62);
const COLORS = new Float32Array(
  [255, 211, 75, 255, 255, 225, 153, 255, 20, 22, 26, 255, 20, 22, 26, 191.25, 20, 22, 26, 204].map((v) => v / 255),
);
/** The new look: a walk is dots of one grey, half as strong as those above the ground, and a ride has one only where its colour needs it (`colorsOnMap`). */
const look13 = lookIs13(),
  quiet = (ink: number, sheet: number) =>
    new Float32Array(
      [ink, ink, ink, 255, ink, ink, ink, 127.5, sheet, sheet, sheet, 255, 0, 0, 0, 0, ink, ink, ink, 160].map(
        (v) => v / 255,
      ),
    );
const COLORS13 = { light: quiet(0x44, 0xff), dark: quiet(0xe5, 0x21) },
  colorsNow = () => (look13 ? COLORS13[currentTheme() === 'dark' ? 'dark' : 'light'] : COLORS);
const lerp = (zoom: number, z0: number, v0: number, z1: number, v1: number) =>
  v0 + (v1 - v0) * clamp((zoom - z0) / (z1 - z0), 0, 1);
const LINE_VS = `#version 300 es
precision highp float; uniform mat4 u_matrix; uniform vec2 u_half; uniform float u_near, u_fade, u_px, u_width[${KINDS}], u_soft[${KINDS}]; uniform vec4 u_color[${KINDS}];
layout(location = 0) in vec2 a_corner; layout(location = 1) in vec3 a_prev; layout(location = 2) in vec3 a_a;
layout(location = 3) in vec3 a_b; layout(location = 4) in vec3 a_next; layout(location = 5) in float a_kind; layout(location = 6) in vec2 a_deep;
out float v_across, v_core, v_along, v_deep, v_half, v_total, v_edge; out vec4 v_color;
vec2 screen(vec4 c) { return c.xy / c.w * u_half; }
void main() { vec4 ca = u_matrix * vec4(a_a, 1.0), cb = u_matrix * vec4(a_b, 1.0), cp = u_matrix * vec4(a_prev, 1.0), cn = u_matrix * vec4(a_next, 1.0);
  float da = a_deep.x, db = a_deep.y;
  if (ca.w < u_near && cb.w < u_near) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
  if (ca.w < u_near) { float t = (u_near - ca.w) / (cb.w - ca.w); ca = mix(ca, cb, t); da = mix(da, db, t); cp = ca; }
  if (cb.w < u_near) { float t = (u_near - cb.w) / (ca.w - cb.w); cb = mix(cb, ca, t); db = mix(db, da, t); cn = cb; }
  if (cp.w < u_near) cp = ca; if (cn.w < u_near) cn = cb;
  vec2 sa = screen(ca), sb = screen(cb), along = sb - sa, dir = length(along) > 1e-4 ? normalize(along) : vec2(1.0, 0.0); bool atA = a_corner.x < 0.5;
  vec2 other = atA ? sa - screen(cp) : screen(cn) - sb, tangent = normalize((length(other) > 1e-3 ? normalize(other) : dir) + dir + vec2(1e-6, 0.0));
  vec2 normal = vec2(-tangent.y, tangent.x); float mitre = 1.0 / max(dot(normal, vec2(-dir.y, dir.x)), 1e-3);
  if (mitre > 2.0) { normal = vec2(-dir.y, dir.x); mitre = 1.0; }
  int k = int(a_kind + 0.5); float half_w = 0.5 * u_width[k] * u_px, total = half_w + u_soft[k] * u_px; vec4 c = atA ? ca : cb;
  gl_Position = vec4(c.xy + (normal * a_corner.y * total * mitre) / u_half * c.w, 0.0, c.w);
  v_along = a_corner.x * 2.0 - 1.0; v_across = a_corner.y; v_core = half_w / total; v_half = half_w; v_total = total;
  v_deep = atA ? da : db; v_edge = k == ${KIND.walkCasing} ? 1.0 : 0.0; v_color = u_color[k]; v_color.a *= u_fade; }`;
const LINE_FS = `#version 300 es
precision mediump float; uniform float u_round, u_tunnel, u_pale; in float v_across, v_core, v_along, v_deep, v_half, v_total, v_edge; in vec4 v_color; out vec4 fragColor;
void main() { float d = u_round > 0.5 ? length(vec2(v_across, v_along)) : abs(v_across); float a;
  if (u_tunnel > 0.5) {
    float dist_px = d * v_total, feather = v_edge > 0.5 ? 0.0 : 0.5;
    float rim = clamp((v_half + 0.5 - dist_px) / (1.0 + v_deep * v_half * feather), 0.0, 1.0);
    float tone = v_edge > 0.5 ? (1.0 - v_deep) : mix(1.0, u_pale, v_deep);
    a = v_color.a * tone * rim;
  } else {
    a = v_color.a * max(1.0 - smoothstep(v_core - 0.08, v_core + 0.08, d), 0.25 * (1.0 - smoothstep(v_core, 1.0, d)));
  }
  fragColor = vec4(v_color.rgb * a, a); }`;
let gl: WebGL2RenderingContext | null = null,
  lineProg: buildings.Program | null = null,
  corners: WebGLBuffer | null = null,
  broken: string | null = null;
const widths = new Float32Array(KINDS),
  softs = new Float32Array(KINDS),
  tinted = new Float32Array(KINDS * 4);
const free = (d: Held) => (
  gl &&
    d.gpu &&
    (gl.deleteVertexArray(d.gpu.vao), gl.deleteBuffer(d.gpu.buffer), d.gpu.depths && gl.deleteBuffer(d.gpu.depths)),
  void (d.gpu = null)
);
const syncShown = () =>
  buildings.setVisible(LAYER, !!held.size && !(map.getPitch() <= FLAT && [...held.values()].every((d) => d.gpu)));
export const setDrawable = (id: string, d: Drawable | null) => (
  held.has(id) && free(held.get(id)!),
  d ? held.set(id, { ...d, gpu: null, matrix: new Float32Array(16) }) : held.delete(id),
  syncShown(),
  map.triggerRepaint()
);
function setup(g: WebGL2RenderingContext): boolean {
  if (lineProg || broken || g.isContextLost()) return !!lineProg;
  try {
    lineProg = buildings.program(g, LINE_VS, LINE_FS, [
      'u_matrix',
      'u_near',
      'u_color',
      'u_fade',
      'u_half',
      'u_px',
      'u_width',
      'u_soft',
      'u_round',
      'u_tunnel',
      'u_pale',
    ]);
    corners = buildings.makeBuf(g, new Float32Array([0, -1, 0, 1, 1, -1, 1, 1]));
    return true;
  } catch (e) {
    if (!g.isContextLost()) console.warn('x-ray layer:', (broken = String(e)));
    return false;
  }
}
const upload = (g: WebGL2RenderingContext, d: Held) => {
  const buffer = buildings.makeBuf(g, d.mesh.lines),
    depths = d.depths ? buildings.makeBuf(g, d.depths) : undefined;
  return {
    buffer,
    ...(depths && { depths }),
    vao: buildings.makeVao(g, [
      [corners!, 0, 2, g.FLOAT, 0, 0],
      ...(
        [
          [1, 3, 0],
          [2, 3, 3],
          [3, 3, 6],
          [4, 3, 9],
          [5, 1, 12],
        ] as const
      ).map(([l, s, o]) => [buffer, l, s, g.FLOAT, 52, o * 4, 1] as const),
      ...(depths ? ([[depths, 6, 2, g.FLOAT, 8, 0, 1]] as const) : []),
    ]),
  };
};
const xrayCustomLayer: maplibregl.CustomLayerInterface = {
  id: LAYER,
  type: 'custom',
  renderingMode: '3d',
  onAdd: (_map, g) => {
    gl = g;
  },
  onRemove: () => (
    held.forEach(free),
    gl && lineProg && gl.deleteProgram(lineProg.p),
    gl && corners && gl.deleteBuffer(corners),
    void ([gl, lineProg, corners] = [null, null, null])
  ),
  render(g, args) {
    if (!held.size || !setup(g)) return;
    const prog = lineProg!,
      u = prog.u;
    let uploaded = false;
    for (const d of held.values()) if (!d.gpu) [d.gpu, uploaded] = [upload(g, d), true];
    if (uploaded) setTimeout(syncShown);
    const fade = ramp(map.getPitch(), FLAT, FADE_END),
      zoom = map.getZoom();
    if (fade < 0.01) return;
    widths.set(WIDTH);
    widths[KIND.walk] = widths[KIND.walkUnder] = lerp(zoom, 10, 3.5, 17, look13 ? 6 : 8);
    widths[KIND.walkCasing] = lerp(zoom, 10, 5, 17, 10.5);
    widths[KIND.walkArrow] = WIDTH[KIND.walkArrow] * lerp(zoom, 14.5, 0.6, 17, 1);
    softs.fill(SOFT * (0.55 + 0.45 * ramp(zoom, 15, 16.5)));
    let begun = false;
    for (const d of held.values()) {
      if (!d.mesh.lines.length) continue;
      buildings.placeAt(d.matrix, args.defaultProjectionData.mainMatrix, d.origin, d.base());
      const b = d.mesh.box;
      if (!buildings.boxOnScreen(d.matrix, b[0], b[1], b[2], b[3], b[4], b[5], 1.1)) continue;
      if (!begun && (begun = true)) {
        [g.DEPTH_TEST, g.CULL_FACE, g.STENCIL_TEST, g.SCISSOR_TEST].forEach((c) => g.disable(c));
        g.colorMask(true, true, true, true);
        g.enable(g.BLEND);
        g.blendFunc(g.ONE, g.ONE_MINUS_SRC_ALPHA);
        g.useProgram(prog.p);
        buildings.setUniforms(g, u, {
          u_near: args.nearZ,
          u_fade: fade,
          u_half: [g.drawingBufferWidth / 2, g.drawingBufferHeight / 2],
          u_px: map.getPixelRatio(),
        });
        g.uniform1fv(u.u_width, widths);
        g.uniform1fv(u.u_soft, softs);
      }
      g.uniformMatrix4fv(u.u_matrix, false, d.matrix);
      g.uniform1f(u.u_round, d.dots ? 1 : 0);
      g.uniform1f(u.u_tunnel, d.tunnel ? 1 : 0);
      g.uniform1f(u.u_pale, TUNNEL_OPACITY);
      widths[KIND.walkUnder] = d.tunnel
        ? lerp(zoom, 10, W.ride[0], 17, W.ride[1])
        : lerp(zoom, 10, 3.5, 17, look13 ? 6 : 8);
      widths[KIND.walkCasing] = d.tunnel ? lerp(zoom, 10, W.edge[0], 17, W.edge[1]) : lerp(zoom, 10, 5, 17, 10.5);
      g.uniform1fv(u.u_width, widths);
      if (d.tint)
        tinted.set(colorsNow()),
          d.tint.forEach(([k, [r, gr, bl, a]]) => tinted.set([r / 255, gr / 255, bl / 255, a], k * 4));
      g.uniform4fv(u.u_color, d.tint ? tinted : colorsNow());
      if (!d.depths) g.vertexAttrib2f(6, 0, 0);
      g.bindVertexArray(d.gpu!.vao);
      g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, d.mesh.lines.length / 13);
    }
    g.bindVertexArray(null);
  },
};
let portals: GeoJSON.FeatureCollection<GeoJSON.Point> = { type: 'FeatureCollection', features: [] };
let built: { center: maplibregl.LngLat; zoom: number } | null = null,
  walkKey: unknown[] = [],
  rideKey: unknown[] = [],
  walkDrawn = 0,
  terrainCame = 0,
  rideDrawn = 0;
const rgb = (hex: string): [number, number, number] =>
  ((n) => [n >> 16, (n >> 8) & 255, n & 255])(parseInt(/^#?([0-9a-f]{6})$/i.exec(hex)?.[1] ?? '808080', 16));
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
    if (!map.getSource('route')) return;
    const id = 'tunnel-' + currentTheme();
    if (!map.hasImage(id)) map.addImage(id, icon(id === 'tunnel-dark'), { pixelRatio: 2 });
    if (!map.getSource(PORTAL_ID)) map.addSource(PORTAL_ID, { type: 'geojson', data: portals });
    buildings.ensureLayer(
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
      overDraped(PORTAL_ID, LAYER, buildings.LAYER, 'bridges'),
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
const sameKey = (a: unknown[], b: unknown[]) => a.length === b.length && a.every((v, i) => v === b[i]);
const ground = (p: LngLat): number | null => ((z) => (z != null && z > 0 ? z : null))(map.queryTerrainElevation(p));
const clearExtra = (prefix: string, from: number, prev: number) => (
  Array.from({ length: Math.max(0, prev - from) }, (_, i) => setDrawable(prefix + (from + i), null)), from
);
function levelZ(level: number, model: StationModel | undefined): number {
  const table = model?.levels;
  if (!table || table.length < 2) return level * STOREY;
  const lo = Math.floor(level),
    hi = Math.ceil(level),
    last = table[table.length - 1];
  const z = (id: number) =>
    table.find((l) => l.id === id)?.z ??
    (id < table[0].id ? table[0].z - (table[0].id - id) * STOREY : last.z + (id - last.id) * STOREY);
  return lo === hi ? z(lo) : z(lo) + (z(hi) - z(lo)) * (level - lo);
}
/** The new look's way below the ground: round dots, as the map's own above it. */
function dotted(b: MeshBuilder, pts: number[][], under: boolean[], size: number): LineMesh {
  for (let j = 1, next = size, d = 0; j < pts.length; j++) {
    const p = pts[j - 1],
      q = pts[j],
      len = Math.hypot(q[0] - p[0], q[1] - p[1], q[2] - p[2]);
    const on = (t: number) => p.map((v, k) => v + (q[k] - v) * (t / len));
    for (; len && next <= d + len; next += size * 1.76)
      if (under[j - 1]) b.path([on(next - d - size * 0.6), on(next - d + size * 0.6)], false, KIND.walkUnder);
    d += len;
  }
  return b.build();
}
function buildWalk() {
  const steps = journey.steps,
    on = SETTINGS.prefs().stations3dMap,
    zoom = Math.round(map.getZoom() * 2) / 2;
  const key = [
    on,
    zoom,
    ...steps.flatMap((st) => (st.type === 'walk' || st.type === 'change' ? [st.lines, st.walks] : [])),
  ];
  if (sameKey(key, walkKey)) return;
  walkKey = key;
  const stretches: { origin: LngLat; pts: number[][]; under: boolean[] }[] = [];
  for (const st of on ? steps : []) {
    if ((st.type !== 'walk' && st.type !== 'change') || !st.lines) continue;
    const plan = s3Plan(st),
      model = plan ? window.STATION3D?.[plan.key] : undefined;
    const lifts = (st.floors ?? []).filter((f) => f.connector === 'lift').map((f) => f.at);
    const isLift = (q: LngLat) => lifts.some((p) => Math.abs(p[0] - q[0]) < 1e-6 && Math.abs(p[1] - q[1]) < 1e-6);
    st.lines.forEach((l, k) => {
      const raw = st.walks?.[k]?.levels;
      if (!raw?.some((v) => v)) return;
      const levels = l.map((_, i) => raw[i] ?? 0);
      for (let i = 0; i < l.length; i++)
        if (levels[i]) {
          let from = Math.max(0, i - 1),
            to = i;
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
    const b = new MeshBuilder(),
      mpp = metresPerPixel(origin[1], zoom),
      half = lerp(zoom, 10, 3.5, 17, 8) * mpp * 0.5,
      base = () => map.queryTerrainElevation(origin) ?? 0;
    if (look13)
      return setDrawable('walk-depth:' + i, {
        origin,
        base,
        mesh: dotted(b, pts, under, lerp(zoom, 10, 3.5, 17, 6) * mpp),
        dots: true,
      });
    b.path(pts, false, KIND.walkCasing);
    for (let a = 0, e = 0; a < under.length; a = e + 1) {
      for (e = a; e + 1 < under.length && under[e + 1] === under[a]; e++);
      b.path(pts.slice(a, e + 2), false, under[a] ? KIND.walkUnder : KIND.walk);
    }
    for (const [x, y, z, ux, uy] of stairTreads(pts))
      b.path(
        [
          [x - uy * half, y + ux * half, z + 0.02],
          [x + uy * half, y - ux * half, z + 0.02],
        ],
        false,
        KIND.walkTread,
      );
    const spacing = lerp(zoom, 14.5, 18, 18, 30) * mpp,
      arm = 6 * lerp(zoom, 14.5, 0.6, 17, 1) * mpp;
    for (let j = 1, next = spacing / 2, d = 0; j < pts.length; j++) {
      const [ax, ay, az] = pts[j - 1],
        [bx, by, bz] = pts[j],
        len = Math.hypot(bx - ax, by - ay);
      if (!len || az !== bz) {
        if (next < (d += len)) next = d + spacing / 2;
        continue;
      }
      const ux = (bx - ax) / len,
        uy = (by - ay) / len;
      for (; next <= d + len; next += spacing) {
        const t = next - d,
          tip = [ax + ux * (t + arm * 0.5), ay + uy * (t + arm * 0.5), az + 0.03];
        b.path(
          [
            [
              tip[0] + (ux * ARROW_COS - uy * ARROW_SIN) * arm,
              tip[1] + (ux * ARROW_SIN + uy * ARROW_COS) * arm,
              tip[2],
            ],
            tip,
            [
              tip[0] + (ux * ARROW_COS + uy * ARROW_SIN) * arm,
              tip[1] + (-ux * ARROW_SIN + uy * ARROW_COS) * arm,
              tip[2],
            ],
          ],
          false,
          KIND.walkArrow,
        );
      }
      d += len;
    }
    setDrawable('walk-depth:' + i, { origin, base, mesh: b.build() });
  });
}
function densifyPortals(
  xyz: number[][],
  fromSurface: boolean,
  toSurface: boolean,
): { pts: number[][]; deep: number[] } {
  const step = 8,
    along: number[] = [0];
  for (let i = 1; i < xyz.length; i++)
    along.push(along[i - 1] + Math.hypot(xyz[i][0] - xyz[i - 1][0], xyz[i][1] - xyz[i - 1][1]));
  const total = along.at(-1)!,
    pts: number[][] = [xyz[0]],
    at: number[] = [0];
  for (let i = 1; i < xyz.length; i++) {
    const a = along[i - 1],
      b = along[i],
      len = b - a;
    if (len > step) {
      const cuts: number[] = [];
      if (fromSurface && a < TUNNEL_RAMP_M)
        for (let d = Math.floor(a / step + 1) * step; d < Math.min(b, TUNNEL_RAMP_M + 1e-3); d += step) cuts.push(d);
      if (toSurface && b > total - TUNNEL_RAMP_M) {
        const start = Math.max(a, total - TUNNEL_RAMP_M);
        for (
          let d = Math.floor((start - (total - TUNNEL_RAMP_M)) / step + 1) * step + (total - TUNNEL_RAMP_M);
          d < b;
          d += step
        )
          if (d > (cuts.at(-1) ?? a) + 1e-3) cuts.push(d);
      }
      for (const d of cuts) {
        const t = (d - a) / len;
        pts.push([
          xyz[i - 1][0] + (xyz[i][0] - xyz[i - 1][0]) * t,
          xyz[i - 1][1] + (xyz[i][1] - xyz[i - 1][1]) * t,
          xyz[i - 1][2] + (xyz[i][2] - xyz[i - 1][2]) * t,
        ]);
        at.push(d);
      }
    }
    pts.push(xyz[i]);
    at.push(b);
  }
  const deep = at.map((d) => {
    const near = Math.min(fromSurface ? d : Infinity, toSurface ? total - d : Infinity);
    return near >= TUNNEL_RAMP_M ? 1 : ramp(near, 0, TUNNEL_RAMP_M);
  });
  return { pts, deep };
}
function buildRide() {
  const on = !transitView && SETTINGS.prefs().stations3dMap && map.getPitch() > TILTED && !!map.terrain,
    dark = currentTheme() === 'dark';
  const stretches: {
    coords: LngLat[];
    fromSurface: boolean;
    toSurface: boolean;
    step: number;
    color: string;
  }[] = [];
  for (const [i, st] of on ? journey.steps.entries() : [])
    if (st.type === 'ride')
      journeyRailParts.get(st.path)?.forEach(
        (part, k, parts) =>
          part.under &&
          part.coords.length > 1 &&
          stretches.push({
            coords: part.coords,
            fromSurface: k > 0 && !parts[k - 1].under,
            toSurface: k < parts.length - 1 && !parts[k + 1].under,
            step: i,
            color: lineColor(st.s.line).bg,
          }),
      );
  const key: unknown[] = [
    on,
    dark,
    journey.overview,
    journey.step,
    terrainCame,
    ...stretches.flatMap((s) => [
      s.coords,
      s.color,
      Math.round(ground(s.coords[0]) ?? 0),
      Math.round(ground(s.coords[s.coords.length - 1]) ?? 0),
    ]),
  ];
  if (sameKey(key, rideKey)) return;
  rideKey = key;
  rideDrawn = clearExtra('ride-depth:', stretches.length, rideDrawn);
  stretches.forEach((s, i) => {
    const outline = colorsOnMap(s.color),
      edge = dark ? outline.dedge : outline.edge,
      active = journey.overview || journey.step === s.step,
      dim = active ? 1 : 0.4,
      bare = edge.length > 7 ? 0 : active ? 1 : 0.5,
      [er, eg, eb] = rgb(edge.slice(0, 7)),
      [r, g, bl] = rgb(s.color);
    const { pts, z } = tunnelLine(s.coords, !s.fromSurface, !s.toSurface, ground, 40),
      origin = s.coords[0];
    const base = ground(origin) ?? z.find((v) => v != null) ?? 0,
      xyz = pts.map((p, j) => [...mercatorMetres(origin, p), (z[j] ?? base) - base]);
    const fine = densifyPortals(xyz, s.fromSurface, s.toSurface),
      b = new MeshBuilder(),
      casingDepths: number[] = [],
      rideDepths: number[] = [];
    // Casing fades out over the 40 m portal ramp and is omitted inside the tunnel (deep == 1).
    if (bare > 0) {
      for (let a = 0; a + 1 < fine.pts.length; ) {
        if (fine.deep[a] >= 1 && fine.deep[a + 1] >= 1) {
          a++;
          continue;
        }
        let e = a + 1;
        while (e + 1 < fine.pts.length && (fine.deep[e] < 1 || fine.deep[e + 1] < 1)) e++;
        const sub = fine.pts.slice(a, e + 1);
        b.path(sub, false, KIND.walkCasing);
        for (let j = a; j < e; j++)
          if (
            fine.pts[j][0] !== fine.pts[j + 1][0] ||
            fine.pts[j][1] !== fine.pts[j + 1][1] ||
            fine.pts[j][2] !== fine.pts[j + 1][2]
          )
            casingDepths.push(fine.deep[j], fine.deep[j + 1]);
        a = e + 1;
      }
    }
    b.path(fine.pts, false, KIND.walkUnder);
    for (let j = 0; j + 1 < fine.pts.length; j++)
      if (
        fine.pts[j][0] !== fine.pts[j + 1][0] ||
        fine.pts[j][1] !== fine.pts[j + 1][1] ||
        fine.pts[j][2] !== fine.pts[j + 1][2]
      )
        rideDepths.push(fine.deep[j], fine.deep[j + 1]);
    setDrawable('ride-depth:' + i, {
      origin,
      base: () => base,
      mesh: b.build(),
      depths: new Float32Array([...casingDepths, ...rideDepths]),
      tunnel: true,
      tint: [
        [KIND.walkCasing, [er, eg, eb, bare]],
        [KIND.walkUnder, [r, g, bl, dim]],
      ],
    });
  });
}
export function start() {
  const onStyle = () => (
    buildings.ensureLayer(LAYER, xrayCustomLayer, overDraped(LAYER, 'buildings', 'bridges')) && syncShown(), ensure()
  );
  const rebuild = () => (buildWalk(), buildRide());
  let tilted = map.getPitch() > TILTED;
  for (const [ev, fn] of [
    ['styledata', onStyle],
    ['zoomend', buildWalk],
    ['idle', () => (updatePortals(), rebuild())],
    [
      'sourcedata',
      (e: maplibregl.MapSourceDataEvent) => (
        e.sourceId === 'route' && e.sourceDataType === 'content' && rebuild(),
        e.sourceId === 'terrain-dem' && e.tile && rideKey.length > 5 && terrainCame++
      ),
    ],
    ['pitch', () => (syncShown(), ((now) => now !== tilted && ((tilted = now), buildRide()))(map.getPitch() > TILTED))],
  ] as const)
    map.on(ev as never, fn as never);
  onStyle();
  try {
    indexedDB.deleteDatabase('santiago-glass');
  } catch {}
  [buildings.start, startBridgeLayer, updatePortals, rebuild].forEach((f) => f());
  SETTINGS.onChange((patch) => 'stations3dMap' in patch && rebuild());
}
