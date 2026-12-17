import * as THREE from 'three';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import { mergeGeometries } from 'three/addons/utils/BufferGeometryUtils.js';
import { StationRoute, type StationRouteEndpoint, type StationRoutePrefs, type StationRouteResult, type StationRouteSnap, type StationRouteStep } from './station-route.ts';
import { layoutAtStop, layoutTrain, type StopPose, type TrainCar, type TrainLayout } from './train-layout.ts';
import type { TrainCoach, TrainCrowd } from './train-formation.ts';
import { DOOR_IN_M, NOSE_DOOR_M } from './coach-plan.ts';
import { inRing, lineDist, segDist, SegmentGrid, segT } from './geom2d.ts';

const MAX_CUT = 40, CUT_R = 14, XRAY_R = 9, ROUTE_Y = 0.55;
const WALL_H = 2.2, KERB_H = 0.22, RAIL_H = 1.0, SLAB_T = 0.4, ROOM_H = 1.6;
const ESC_UP = 0x0f9d8a, ESC_DOWN = 0xe07b00, ESC_BOTH = 0x8a929c;
const ROUTE = 0xffc928, ROUTE_CASE = 0x14161a, ARROW_M = 9, TUBE_R = 0.5, THIN_R = 0.24, POI_M = 35;
const ARROWHEAD = [0.75, 0.02, 0, -0.45, 0.02, -0.45, -0.2, 0.02, 0, 0.75, 0.02, 0, -0.2, 0.02, 0, -0.45, 0.02, 0.45];
const FLOOR_ARROW = [0.3, 0.02, 0, -0.18, 0.02, -0.2, -0.08, 0.02, 0, 0.3, 0.02, 0, -0.08, 0.02, 0, -0.18, 0.02, 0.2];
const PIN = { shop: 0x5b6cff, food: 0xe0533d, service: 0x1f8a4c, toilets: 0x7a5cc4 };
const POI_NAME: Record<string, string> = { tickets: 'Tickets', toilets: 'Toilets', info: 'Information', 'meeting-point': 'Meeting point', lockers: 'Lockers' };
const KIND_NAME: Record<string, string> = { escalator: 'Escalator', stairs: 'Stairs', elevator: 'Lift', ramp: 'Ramp', walk: 'Walk', arrive: 'Arrive' };
const HOLO = 0x52d6ff, HOLO_TARGET = 0xffc928, HOLO_LIGHT = 0x0a7fb5, HOLO_TARGET_LIGHT = 0xc98a00, HOLO_OFF = 0x3ddc84, HOLO_OFF_LIGHT = 0x1f8a4c;
const PROFILES: Record<'dd' | 'loco' | 'tram' | 'sd' | 'bus', [number, number][]> = {
  dd: [[-1.4, 0.6], [-1.42, 3.35], [-1.3, 4.1], [-0.9, 4.48], [0, 4.6], [0.9, 4.48], [1.3, 4.1], [1.42, 3.35], [1.4, 0.6]],
  loco: [[-1.48, 0.7], [-1.5, 3.0], [-1.32, 3.65], [-0.8, 3.92], [0, 3.98], [0.8, 3.92], [1.32, 3.65], [1.5, 3.0], [1.48, 0.7]],
  tram: [[-1.15, 0.35], [-1.17, 2.95], [-1.02, 3.35], [-0.5, 3.5], [0, 3.52], [0.5, 3.5], [1.02, 3.35], [1.17, 2.95], [1.15, 0.35]],
  sd: [[-1.3, 0.5], [-1.33, 2.95], [-1.2, 3.5], [-0.62, 3.74], [0, 3.78], [0.62, 3.74], [1.2, 3.5], [1.33, 2.95], [1.3, 0.5]],
  bus: [[-1.27, 0.3], [-1.28, 2.75], [-1.15, 3.05], [0, 3.12], [1.15, 3.05], [1.28, 2.75], [1.27, 0.3]],
};
const PALETTES = {
  dark: {
    bg: 0x101317, top: 0x5a554c, deep: 0x2d3a4d, edge: 0x0a0c0f, wall: 0x6d7480, kerb: 0x1b2027, glass: 0x9fc2e6,
    track: 0x1a1d22, rail: 0x6b717a, step: 0xb9b2a5, riser: 0x55524c, room: 0x6b6f86, outline: 0x8a94a3,
    truss: 0x3d434c, handrail: 0x0d0f12, glassEdge: 0x7f9fc4, povWall: 0x4a4f58, povCeil: 0x3a3d42,
    povFloor: 0x55524d, under: 0x1d1c1a, bed: 0x23221f, steel: 0x8d939b,
  },
  light: {
    bg: 0xeef1f4, top: 0xe9e2d4, deep: 0x8e9cb0, edge: 0x3a4250, wall: 0xf7f5f0, kerb: 0x6a7180, glass: 0x7fb2e5,
    track: 0x50545b, rail: 0x9aa0a8, step: 0xf2ece0, riser: 0x9c9384, room: 0xd9dcef, outline: 0x56606e,
    truss: 0xaeb5bf, handrail: 0x2a2f37, glassEdge: 0x5d8fc4, povWall: 0xe4e1da, povCeil: 0xe2e2df,
    povFloor: 0xd9d5cd, under: 0x3b3934, bed: 0x4a4843, steel: 0x9aa1aa,
  },
};
type SolidPalette = typeof PALETTES.dark;
type SolidEnd = StationRouteEndpoint | null | undefined;
type SolidMode = { kind: 'whole' } | { kind: 'step' } | { kind: 'floor'; id: number };
type ShopKind = StationSolidPinKind | 'room';
type SkinKind = 'c1' | 'c2' | 'c12' | 'rest' | 'loco' | 'plain' | 'single' | 'tram' | 'bus';
type Crossing = [ax: number, ay: number, bx: number, by: number, gap: number];
type Box4 = [number, number, number, number];
type Boxed = { ring: XY[]; holes: XY[][]; b: Box4 };
type WallIdx = SegmentGrid;

export interface SolidChange { route: StationRouteResult | null; step: number; focusLevel: number | null; playing?: boolean; pov?: boolean }
export interface SolidUserState {
  visible: boolean; outside?: boolean; far?: number; x?: number; y?: number;
  level?: number | null; levelProb?: number | null; levelProbs?: Record<string, number> | null; sure?: boolean;
  acc?: number; mode?: 'route' | 'free'; step?: number; offRouteSec?: number; follow: boolean;
}
export interface SolidOptions {
  mount: HTMLElement; key: string; platformRef?: string; journeyRoute?: StationRouteResult | null;
  from?: SolidEnd; to?: SolidEnd; prefs?: StationRoutePrefs | null; stretch?: number;
  onChange?: (state: SolidChange) => void; onUser?: (state: SolidUserState) => void;
}
export type SolidView = Awaited<ReturnType<typeof open>>;
export interface SolidTrainInput {
  role: 'board' | 'alight'; kind: 'train' | 'tram' | 'bus'; ref: string;
  coaches: TrainCoach[] | null; sectors: string[]; target: number[]; sector?: string | null;
  around?: XY | null; maxLen?: number; nearest?: boolean;
  crowd: { first: TrainCrowd | null; second: TrainCrowd | null } | null; cls: 1 | 2;
  door?: { xy: XY; inside: XY } | null; pose?: StopPose | null; heading?: number | null;
  title?: string; ambient?: boolean;
}
interface SolidDrawn extends THREE.Object3D { geometry?: THREE.BufferGeometry; material?: THREE.Material | THREE.Material[] }
interface SolidLabelOptions { up?: number; near?: number; step?: number; html?: string }
interface SolidLabel extends SolidLabelOptions { el: HTMLDivElement; pos: THREE.Vector3; prio: number; z: number; behind?: boolean; vis?: boolean; tf?: string; room?: number }
interface SolidTrain {
  input: SolidTrainInput; layout: TrainLayout; group: THREE.Group; y: number;
  zone: THREE.MeshBasicMaterial | null; textures: THREE.Texture[]; box: THREE.Box3;
}
interface Surfaces {
  floor: THREE.Texture; wall: THREE.Texture; ceil: THREE.Texture; ceilGlow: THREE.Texture;
  bed: THREE.Texture; shop: Record<ShopKind, { map: THREE.Texture; glow: THREE.Texture }>;
}
interface Holes { holes: THREE.Vector4[]; r2: number[]; n: number; box: THREE.Vector4 }
interface SmoothWay { along: number[]; x: number[]; y: number[]; l: number[]; walk: boolean[] }
interface PlayPiece { i: number; t0: number; t1: number; idx: number[]; cum: number[]; conn: boolean }
interface SolidUserIn {
  ll?: LngLat; xy?: XY; level?: number | null; accuracy?: number; heading?: number | null;
  levelProbs?: Record<string, number>; levelProb?: number; levelSure?: boolean;
}

const clamp = (v: number, lo: number, hi: number) => Math.max(lo, Math.min(hi, v));
const wrapPi = (a: number) => { while (a > Math.PI) a -= 2 * Math.PI; while (a <= -Math.PI) a += 2 * Math.PI; return a; };
const escHtml = (s: string) => s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' } as Record<string, string>)[c]);
const boxOf = (r: XY[]): Box4 => {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (const [px, py] of r) { if (px < x0) x0 = px; if (py < y0) y0 = py; if (px > x1) x1 = px; if (py > y1) y1 = py; }
  return [x0, y0, x1, y1];
};
const crosses = (ax: number, ay: number, bx: number, by: number, cx2: number, cy2: number, dx2: number, dy2: number) => {
  const o = (px: number, py: number, qx: number, qy: number, rx: number, ry: number) => (qx - px) * (ry - py) - (qy - py) * (rx - px);
  return ((o(cx2, cy2, dx2, dy2, ax, ay) > 0) !== (o(cx2, cy2, dx2, dy2, bx, by) > 0))
    && ((o(ax, ay, bx, by, cx2, cy2) > 0) !== (o(ax, ay, bx, by, dx2, dy2) > 0));
};
const lambert = (p: THREE.MeshLambertMaterialParameters) => new THREE.MeshLambertMaterial(p);
const basic = (p: THREE.MeshBasicMaterialParameters) => new THREE.MeshBasicMaterial(p);
const lineMat = (p: THREE.LineBasicMaterialParameters) => new THREE.LineBasicMaterial(p);
function decal<M extends THREE.Material>(m: M, f = -2): M {
  m.polygonOffset = true;
  m.polygonOffsetFactor = m.polygonOffsetUnits = f;
  return m;
}
function merged(gs: THREE.BufferGeometry[]) {
  const g = mergeGeometries(gs, false);
  gs.forEach((x) => x.dispose());
  return g;
}
function mergePlain(gs: THREE.BufferGeometry[]) {
  return merged(gs.map((x) => {
    const y = x.index ? x.toNonIndexed() : x;
    if (y !== x) x.dispose();
    y.deleteAttribute('uv');
    return y;
  }));
}
const rnd = (seed: number) => () => ((seed = (seed * 16807) % 2147483647) / 2147483647);
const ringLoop = (r: XY[]) => r.concat([r[0]]);
function pushMap<K, V>(m: Map<K, V[]>, k: K, v: V) {
  let list = m.get(k);
  if (!list) m.set(k, list = []);
  list.push(v);
}
function bufGeo(pos: number[], uv?: number[], idx?: number[], normals = true) {
  const g = new THREE.BufferGeometry().setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
  if (uv) g.setAttribute('uv', new THREE.Float32BufferAttribute(uv, 2));
  if (idx) g.setIndex(idx);
  if (normals) g.computeVertexNormals();
  return g;
}
function fillColor(g: THREE.BufferGeometry, c: THREE.Color) {
  const n = g.getAttribute('position').count, cols = new Float32Array(n * 3);
  for (let i = 0; i < n; i++) cols.set([c.r, c.g, c.b], i * 3);
  return g.setAttribute('color', new THREE.BufferAttribute(cols, 3));
}

// Fast numeric-keyed EdgesGeometry equivalent (avoids per-vertex string allocation).
const _tri = new THREE.Triangle(), _nrm = new THREE.Vector3(), _e0 = new THREE.Vector3(), _e1 = new THREE.Vector3();
function edgesOf(geometry: THREE.BufferGeometry, thresholdAngle = 1): THREE.BufferGeometry {
  const thresholdDot = Math.cos(THREE.MathUtils.DEG2RAD * thresholdAngle);
  const index = geometry.getIndex(), pos = geometry.getAttribute('position');
  const count = index ? index.count : pos.count, M = 2 ** 26;
  let n = 0;
  const near = new Map<number, Map<number, number>>(), far = new Map<string, number>();
  const vid = (v: THREE.Vector3) => {
    const x = Math.round(v.x * 1e4), y = Math.round(v.y * 1e4), z = Math.round(v.z * 1e4);
    if (Math.abs(x) < 2 ** 25 && Math.abs(y) < 2 ** 25) {
      const xy = x * M + y;
      let zs = near.get(xy);
      if (!zs) near.set(xy, zs = new Map());
      let id = zs.get(z);
      if (id === undefined) zs.set(z, id = n++);
      return id;
    }
    const k = `${x},${y},${z}`;
    let id = far.get(k);
    if (id === undefined) far.set(k, id = n++);
    return id;
  };
  const edges = new Map<number, { i0: number; i1: number; nx: number; ny: number; nz: number } | null>();
  const out: number[] = [], ix = [0, 0, 0], vs = [_tri.a, _tri.b, _tri.c], h = [0, 0, 0];
  for (let i = 0; i < count; i += 3) {
    for (let j = 0; j < 3; j++) { ix[j] = index ? index.getX(i + j) : i + j; vs[j].fromBufferAttribute(pos, ix[j]); }
    _tri.getNormal(_nrm);
    for (let j = 0; j < 3; j++) h[j] = vid(vs[j]);
    if (h[0] === h[1] || h[1] === h[2] || h[2] === h[0]) continue;
    for (let j = 0; j < 3; j++) {
      const jn = (j + 1) % 3, key = h[j] * M + h[jn], rev = h[jn] * M + h[j], other = edges.get(rev);
      if (other) {
        if (_nrm.x * other.nx + _nrm.y * other.ny + _nrm.z * other.nz <= thresholdDot) out.push(vs[j].x, vs[j].y, vs[j].z, vs[jn].x, vs[jn].y, vs[jn].z);
        edges.set(rev, null);
      } else if (!edges.has(key)) edges.set(key, { i0: ix[j], i1: ix[jn], nx: _nrm.x, ny: _nrm.y, nz: _nrm.z });
    }
  }
  for (const e of edges.values()) {
    if (!e) continue;
    _e0.fromBufferAttribute(pos, e.i0); _e1.fromBufferAttribute(pos, e.i1);
    out.push(_e0.x, _e0.y, _e0.z, _e1.x, _e1.y, _e1.z);
  }
  return new THREE.BufferGeometry().setAttribute('position', new THREE.Float32BufferAttribute(out, 3));
}

// ---- Shared WebGL renderer pool (keeps compiled shader programs across reopens)
type Kept = { renderer: THREE.WebGLRenderer; mats: Set<THREE.Material> };
let spare: Kept | null = null;
const wasLost = new WeakSet<THREE.WebGLRenderer>();
const noCompile = () => {}, noKey = () => '';

function letGo({ renderer, mats }: Kept) {
  mats.forEach((m) => m.dispose());
  renderer.dispose();
  if (!renderer.getContext().isContextLost()) renderer.forceContextLoss();
}
function takeRenderer(): Kept {
  const k = spare;
  spare = null;
  if (k && !wasLost.has(k.renderer) && !k.renderer.getContext().isContextLost()) return k;
  if (k) letGo(k);
  const renderer = new THREE.WebGLRenderer({ antialias: true, alpha: false, powerPreference: 'high-performance' });
  renderer.domElement.addEventListener('webglcontextlost', () => wasLost.add(renderer));
  return { renderer, mats: new Set() };
}
function giveBack(k: Kept) {
  const { geometries, textures } = k.renderer.info.memory;
  if (spare || wasLost.has(k.renderer) || geometries || textures) { letGo(k); return; }
  k.renderer.setSize(1, 1, false);
  spare = k;
}
function freeScene(scene: THREE.Scene, mats: Set<THREE.Material>, renderer: THREE.WebGLRenderer) {
  scene.traverse((o) => {
    const d = o as SolidDrawn;
    if (o instanceof THREE.InstancedMesh) o.dispose();
    d.geometry?.dispose();
    if (d.material) (Array.isArray(d.material) ? d.material : [d.material]).forEach((m) => mats.add(m));
  });
  for (const m of mats) {
    const props = m as unknown as Record<string, unknown>;
    for (const k of Object.keys(props)) if (props[k] instanceof THREE.Texture) { (props[k] as THREE.Texture).dispose(); props[k] = null; }
    if (m instanceof THREE.ShaderMaterial) for (const u of Object.values(m.uniforms)) if (u?.value instanceof THREE.Texture) { u.value.dispose(); u.value = null; }
    const own = (renderer.properties.get(m) as { uniforms?: Record<string, { value: unknown }> }).uniforms;
    if (own) for (const u of Object.values(own)) if (u?.value instanceof THREE.Texture) u.value = null;
    m.onBeforeCompile = noCompile;
    m.customProgramCacheKey = noKey;
    m.userData = {};
  }
}

export async function open(opts: SolidOptions) {
  const { mount, key } = opts;
  const model0 = window.STATION3D?.[key], solid0 = window.STATION3D_SOLID?.[key];
  if (!model0 || !solid0) throw new Error('no model for ' + key);
  const model = model0, solid = solid0;
  const av = solid.av || null, SR = StationRoute, b = model.bbox;
  const cx = (b[0] + b[2]) / 2, cy = (b[1] + b[3]) / 2;
  let S = opts.stretch || 2.2;
  const dark = () => document.documentElement.dataset.theme === 'dark' || (!document.documentElement.dataset.theme && matchMedia('(prefers-color-scheme: dark)').matches);
  const pal = (): SolidPalette => (dark() ? PALETTES.dark : PALETTES.light);

  const levels = solid.levels.slice().sort((a, b2) => a.id - b2.id);
  const zOf = (level: number) => SR.z(model, level);
  const levelOfZ = (z: number) => levels.reduce((best, l) => (Math.abs(l.z - z) < Math.abs(best.z - z) ? l : best), levels[0]).id;
  const bedDepth = (level: number) => solid.trackBedDepths?.[level] ?? 1.1;
  const bedLevels = new Map(levels.map(l => [Math.round((l.z - bedDepth(l.id)) * 100), l.id]));
  const railLevel = (z: number) => bedLevels.get(Math.round(z * 100)) ?? levelOfZ(z + 1.1);
  const trackLevel = (t: StationSolidTrack) => (t.kind === 'tram' ? levelOfZ(t.z) : railLevel(t.z));
  const V = (x: number, y: number, z: number) => new THREE.Vector3(x - cx, z * S, -(y - cy));

  // ---- Three.js scene setup
  const kept = takeRenderer(), renderer = kept.renderer;
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 1.5));
  mount.appendChild(renderer.domElement);
  const scene = new THREE.Scene();
  const camera = new THREE.PerspectiveCamera(38, 1, 1, 6000);
  const controls = new OrbitControls(camera, renderer.domElement);
  Object.assign(controls, { enableDamping: true, maxPolarAngle: Math.PI * 0.49, minDistance: 15, maxDistance: 1600 });
  const hemi = new THREE.HemisphereLight(0xffffff, 0x8a8f99, 2.2);
  const sun = new THREE.DirectionalLight(0xffffff, 1.4);
  sun.position.set(-300, 600, 400);
  scene.add(hemi, sun);
  const labelsEl = document.createElement('div');
  labelsEl.className = 'sx-labels';
  const liftEl = document.createElement('div');
  liftEl.className = 'sx-lift';
  liftEl.hidden = true;
  mount.append(labelsEl, liftEl);

  // ---- Cutaway & holes shader patches
  const CUT = {
    uSeg: { value: Array.from({ length: MAX_CUT }, () => new THREE.Vector4()) },
    uSegY: { value: new Float32Array(MAX_CUT) }, uSegR: { value: new Float32Array(MAX_CUT) },
    uN: { value: 0 }, uCutY: { value: 1e6 }, uCutBox: { value: new THREE.Vector4() }, uCutMinY: { value: 1e6 },
    uEye: { value: new THREE.Vector3() }, uFocus: { value: new THREE.Vector3() }, uXR: { value: 0 }, uXY: { value: 0 },
  };
  function patchShader<M extends THREE.Material>(
    mat: M, cacheKey: string, uniforms: Record<string, THREE.IUniform>,
    vHead: string, vBody: string, fHead: string, fBody: string,
  ): M {
    mat.customProgramCacheKey = () => cacheKey;
    mat.onBeforeCompile = (sh) => {
      Object.assign(sh.uniforms, uniforms);
      sh.vertexShader = sh.vertexShader
        .replace('#include <common>', `#include <common>\nvarying vec3 vWP;${vHead}`)
        .replace('#include <project_vertex>', `#include <project_vertex>\n${vBody}`);
      sh.fragmentShader = sh.fragmentShader
        .replace('#include <common>', `#include <common>\nvarying vec3 vWP;${fHead}`)
        .replace('void main() {', `void main() {\n${fBody}`);
    };
    return mat;
  }
  function cutaway<M extends THREE.Material>(mat: M, base = false) {
    if (pov) return mat;
    return patchShader(
      mat, base ? 'sx-cut-base' : 'sx-cut', CUT,
      `\nvarying float vCY;${base ? '\nattribute float aBase;' : ''}`,
      `#ifdef USE_INSTANCING
        vWP = (modelMatrix * instanceMatrix * vec4(transformed, 1.0)).xyz;
      #else
        vWP = (modelMatrix * vec4(transformed, 1.0)).xyz;
      #endif
      vCY = ${base ? 'aBase + 0.05' : 'vWP.y'};`,
      ` varying float vCY;
        uniform vec4 uSeg[${MAX_CUT}]; uniform float uSegY[${MAX_CUT}]; uniform float uSegR[${MAX_CUT}];
        uniform int uN; uniform float uCutY; uniform vec3 uEye; uniform vec3 uFocus;
        uniform float uXR; uniform float uXY; uniform vec4 uCutBox; uniform float uCutMinY;`,
      `if (vCY > uCutY) discard;
        if (uXR > 0.0 && vCY > uXY) {
          vec3 ray = uEye - uFocus; float L = length(ray); vec3 dir = ray / max(L, 1e-3);
          float s = dot(vWP - uFocus, dir);
          if (s > 0.0 && s < L && length(vWP - uFocus - dir * s) < uXR) discard;
        }
        if (vCY > uCutMinY && vWP.x > uCutBox.x && vWP.z > uCutBox.y && vWP.x < uCutBox.z && vWP.z < uCutBox.w)
        for (int i = 0; i < ${MAX_CUT}; i++) {
          if (i >= uN) break;
          if (vCY > uSegY[i]) {
            vec2 a = uSeg[i].xy, ab = uSeg[i].zw - uSeg[i].xy, p = vWP.xz;
            if (length(p - a - ab * clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-4), 0.0, 1.0)) < uSegR[i]) discard;
          }
        }`,
    );
  }

  function levelColour(id: number, P: SolidPalette) {
    const i = levels.findIndex((l) => l.id === id), n = Math.max(1, levels.length - 1), top = levels.findIndex((l) => l.id === 0);
    const f = top < 0 ? i / n : Math.max(0, (top - i) / Math.max(1, top));
    return new THREE.Color(P.top).lerp(new THREE.Color(P.deep), Math.min(1, f));
  }

  // ---- Geometry & texture helpers
  const makeShape = (ring: XY[], holes: XY[][] = []) => {
    const pts = (r: XY[]) => r.map(([x, y]) => new THREE.Vector2(x - cx, y - cy));
    const sh = new THREE.Shape(pts(ring));
    for (const h of holes) sh.holes.push(new THREE.Path(pts(h)));
    return sh;
  };
  const prism = (ring: XY[], y0: number, depth: number, holes: XY[][] = []) => {
    const g = new THREE.ExtrudeGeometry(makeShape(ring, holes), { depth, bevelEnabled: false, curveSegments: 1 });
    return g.rotateX(-Math.PI / 2).translate(0, y0, 0);
  };
  const flatShape = (ring: XY[], y0: number, holes: XY[][] = []) =>
    new THREE.ShapeGeometry(makeShape(ring, holes)).rotateX(-Math.PI / 2).translate(0, y0, 0);

  function strip(lines: { line: XY[]; z: number }[], h: number, lift = 0, uvLen = 1) {
    const pos: number[] = [], uv: number[] = [];
    for (const { line, z } of lines) {
      let run = 0;
      for (let i = 0; i + 1 < line.length; i++) {
        const a = V(line[i][0], line[i][1], z), c = V(line[i + 1][0], line[i + 1][1], z);
        const y0 = z * S + lift, y1 = y0 + h, u0 = run / uvLen, u1 = (run += Math.hypot(c.x - a.x, c.z - a.z)) / uvLen;
        pos.push(a.x, y0, a.z, c.x, y0, c.z, c.x, y1, c.z, a.x, y0, a.z, c.x, y1, c.z, a.x, y1, a.z);
        uv.push(u0, 0, u1, 0, u1, 1, u0, 0, u1, 1, u0, 1);
      }
    }
    return bufGeo(pos, uv);
  }

  function band(p0: THREE.Vector3, p1: THREE.Vector3, w: number, lift: number, uvLen = 1) {
    const d = new THREE.Vector3().subVectors(p1, p0), side = new THREE.Vector3(-d.z, 0, d.x).normalize().multiplyScalar(w / 2);
    const a = p0.clone().add(side), bb = p0.clone().sub(side), c = p1.clone().sub(side), e = p1.clone().add(side);
    for (const v of [a, bb, c, e]) v.y += lift;
    const L = d.length() / uvLen;
    return bufGeo([a, c, bb, a, e, c].flatMap((v) => [v.x, v.y, v.z]), [0, 0, 1, L, 1, 0, 0, 0, 0, L, 1, L]);
  }

  function canvasTex(w: number, h: number, draw: (g: CanvasRenderingContext2D) => void, aniso = Math.min(8, renderer.capabilities.getMaxAnisotropy())) {
    const c = document.createElement('canvas');
    c.width = w; c.height = h;
    draw(c.getContext('2d')!);
    const t = new THREE.CanvasTexture(c);
    t.wrapS = t.wrapT = THREE.RepeatWrapping;
    t.colorSpace = THREE.SRGBColorSpace;
    if (aniso > 1) t.anisotropy = aniso;
    return t;
  }

  let world: THREE.Group | null = null;
  let surf: Surfaces | null = null;
  const textures = {
    chevron: canvasTex(64, 64, (g) => {
      g.fillStyle = '#d9dde3'; g.fillRect(0, 0, 64, 64);
      g.strokeStyle = '#ffffff'; g.lineWidth = 9; g.lineCap = 'round'; g.lineJoin = 'round';
      g.beginPath(); g.moveTo(12, 42); g.lineTo(32, 20); g.lineTo(52, 42); g.stroke();
    }, 4),
    stripe: canvasTex(16, 32, (g) => {
      g.fillStyle = '#ffffff'; g.fillRect(0, 0, 16, 32);
      g.fillStyle = '#8a8378'; g.fillRect(0, 0, 16, 6);
    }, 1),
  };

  function surfaces(): Surfaces {
    if (surf) return surf;
    const r = rnd(7);
    const grad = (g: CanvasRenderingContext2D, y0: number, y1: number, c0: string, c1: string, w: number, x = 0) => {
      const gr = g.createLinearGradient(0, y0, 0, y1);
      gr.addColorStop(0, c0); gr.addColorStop(1, c1);
      g.fillStyle = gr; g.fillRect(x, Math.min(y0, y1), w, Math.abs(y1 - y0));
    };
    const floor = canvasTex(512, 512, (g) => {
      for (let i = 0; i < 4; i++) for (let j = 0; j < 4; j++) {
        const v = 240 + Math.round(r() * 9);
        g.fillStyle = `rgb(${v},${v - 1},${v - 4})`; g.fillRect(i * 128, j * 128, 128, 128);
      }
      for (let k = 0; k < 2600; k++) {
        g.fillStyle = `rgba(${r() < 0.5 ? '90,86,80' : '255,255,255'},${0.05 + r() * 0.08})`;
        g.fillRect(r() * 512, r() * 512, 1 + r() * 2, 1 + r() * 2);
      }
      g.fillStyle = 'rgba(120,114,104,0.28)';
      for (let i = 0; i < 4; i++) { g.fillRect(i * 128, 0, 2, 512); g.fillRect(0, i * 128, 512, 2); }
    });
    floor.repeat.set(1 / 2.4, 1 / 2.4);
    const wall = canvasTex(128, 512, (g) => {
      g.fillStyle = '#f3f1ed'; g.fillRect(0, 0, 128, 512);
      grad(g, 512, 380, 'rgba(40,36,30,0.30)', 'rgba(40,36,30,0)', 128);
      grad(g, 0, 70, 'rgba(40,36,30,0.22)', 'rgba(40,36,30,0)', 128);
      g.fillStyle = '#7a756d'; g.fillRect(0, 494, 128, 18);
      g.fillStyle = 'rgba(90,84,76,0.35)'; g.fillRect(0, 0, 2, 494);
    });
    const ceilDraw = (glow: boolean) => (g: CanvasRenderingContext2D) => {
      g.fillStyle = glow ? '#000' : '#f4f4f1'; g.fillRect(0, 0, 512, 512);
      if (!glow) { g.fillStyle = 'rgba(140,140,135,0.45)'; for (let i = 0; i < 4; i++) { g.fillRect(i * 128, 0, 2, 512); g.fillRect(0, i * 128, 512, 2); } }
      else { g.shadowColor = 'rgba(255,240,210,0.9)'; g.shadowBlur = 18; }
      g.fillStyle = glow ? '#fff6e6' : '#fffdf7'; g.fillRect(64, 241, 384, 30);
    };
    const ceil = canvasTex(512, 512, ceilDraw(false)), ceilGlow = canvasTex(512, 512, ceilDraw(true));
    ceil.repeat.set(1 / 2.4, 1 / 2.4); ceilGlow.repeat.set(1 / 2.4, 1 / 2.4);
    const bed = canvasTex(256, 256, (g) => {
      g.fillStyle = '#c9c6c0'; g.fillRect(0, 0, 256, 256);
      for (let k = 0; k < 900; k++) { g.fillStyle = `rgba(60,58,54,${0.04 + r() * 0.08})`; g.beginPath(); g.arc(r() * 256, r() * 256, 1 + r() * 4, 0, 7); g.fill(); }
    });
    bed.repeat.set(1 / 4, 1 / 4);
    const fascia: Record<ShopKind, string> = { shop: '#3f4fb8', food: '#b8432f', service: '#1f7a46', toilets: '#6a4fb0', room: '#8c8a85' };
    const shop = {} as Surfaces['shop'], Y = (f: number) => 512 - f * 512;
    const makeGlow = (glass: boolean) => canvasTex(256, 512, (g) => {
      g.fillStyle = '#000'; g.fillRect(0, 0, 256, 512);
      if (glass) grad(g, Y(0.05), Y(0.72), '#6b5a40', '#3a3226', 248, 8);
      g.fillStyle = '#2a2a2a'; g.fillRect(0, Y(0.88), 256, 0.13 * 512);
    });
    const glassGlow = makeGlow(true), roomGlow = makeGlow(false);
    for (const k of Object.keys(fascia) as ShopKind[]) {
      const glass = k !== 'room';
      shop[k] = {
        map: canvasTex(256, 512, (g) => {
          g.fillStyle = '#efeeea'; g.fillRect(0, 0, 256, 512);
          g.fillStyle = '#56524c'; g.fillRect(0, Y(0.05), 256, 0.05 * 512);
          if (glass) {
            grad(g, Y(0.05), Y(0.72), '#9fb6c6', '#d9e6ee', 256);
            g.fillStyle = 'rgba(255,255,255,0.28)'; g.beginPath(); g.moveTo(40, Y(0.05)); g.lineTo(110, Y(0.05)); g.lineTo(200, Y(0.72)); g.lineTo(130, Y(0.72)); g.fill();
            g.fillStyle = '#35383d'; g.fillRect(0, Y(0.72), 8, 0.67 * 512); g.fillRect(0, Y(0.75), 256, 0.03 * 512);
          } else {
            g.fillStyle = '#dedbd5'; g.fillRect(6, Y(0.75), 244, 0.70 * 512);
            g.fillStyle = 'rgba(90,84,76,0.35)'; g.fillRect(0, Y(0.75), 2, 0.70 * 512);
          }
          g.fillStyle = fascia[k]; g.fillRect(0, Y(0.88), 256, 0.13 * 512);
          g.fillStyle = 'rgba(255,255,255,0.75)'; g.fillRect(0, Y(0.81), 256, 4);
          grad(g, 512, Y(0.16), 'rgba(40,36,30,0.28)', 'rgba(40,36,30,0)', 256);
        }),
        glow: glass ? glassGlow : roomGlow,
      };
    }
    return (surf = { floor, wall, ceil, ceilGlow, bed, shop });
  }
  function freeSurfaces() {
    if (!surf) return;
    for (const t of new Set([surf.floor, surf.wall, surf.ceil, surf.ceilGlow, surf.bed, ...Object.values(surf.shop).flatMap((x) => [x.map, x.glow])])) t.dispose();
    surf = null;
  }

  // ---- Focus culling
  const FOCUS_M = 40, AROUND_M = 130;
  let showAll = false;
  let focus: { levels: Set<number>; box: Box4; around: Box4 } | null = null;
  function setFocus() {
    if (showAll || !route || route.same) { focus = null; return; }
    const lv = new Set<number>();
    let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
    const pts = route.points;
    for (let i = 0; i < pts.length; i++) {
      const [x, y, l] = pts[i], l2 = i + 1 < pts.length ? pts[i + 1][2] : l;
      x0 = Math.min(x0, x); y0 = Math.min(y0, y); x1 = Math.max(x1, x); y1 = Math.max(y1, y);
      for (let k = Math.round(Math.min(l, l2)); k <= Math.round(Math.max(l, l2)); k++) lv.add(k);
    }
    focus = { levels: lv, box: [x0 - FOCUS_M, y0 - FOCUS_M, x1 + FOCUS_M, y1 + FOCUS_M], around: [x0 - AROUND_M, y0 - AROUND_M, x1 + AROUND_M, y1 + AROUND_M] };
  }
  const inBox = (x: number, y: number) => !focus || (x >= focus.box[0] && x <= focus.box[2] && y >= focus.box[1] && y <= focus.box[3]);
  const onLevel = (level: number) => !focus || focus.levels.has(Math.round(level));
  const lineIn = (line: XY[]) => {
    if (!focus || line.some(([x, y]) => inBox(x, y))) return true;
    const [x0, y0, x1, y1] = boxOf(line);
    return x0 <= focus.box[2] && x1 >= focus.box[0] && y0 <= focus.box[3] && y1 >= focus.box[1];
  };
  const keep = (level: number, x: number, y: number) => onLevel(level) && inBox(x, y);
  const aroundIn = (ring: XY[]) => !focus || ring.some(([x, y]) => x >= focus!.around[0] && x <= focus!.around[2] && y >= focus!.around[1] && y <= focus!.around[3]);

  // ---- Architecture build
  const shared: { outline: THREE.LineBasicMaterial | null } = { outline: null };
  let blocks: number[] = [], fronted = new Set<StationSolidPin>(), closing: Set<THREE.Material> | null = null;
  let trackLevels: Set<number> | null = null;
  let overCache = new Map<number, StationLevel | null>();
  let idxCache = new Map<string, WallIdx>(), boxCache = new Map<number, { ring: XY[]; box: Box4 }[]>();
  let wallIndex = new Map<number, WallIdx>(), tunnelSides: { line: XY[]; z: number; h: number }[] = [];
  const ROOM_MAX = 3.4, DOOR_M = 1.8, TRACK_SLAB = 1.2, WCELL = 6, KEEP_OFF = -2, TRACK_CEIL = 4.1, AV_BAND = 1.8, HOLES = 64;

  const slabT = (level: number) => {
    if (!pov) return SLAB_T;
    trackLevels ||= new Set(solid.tracks.filter((t) => t.kind !== 'tram').map(trackLevel));
    return trackLevels.has(level) ? TRACK_SLAB : SLAB_T;
  };
  const segList = (g: WallIdx | undefined) => (g ? Array.from({ length: g.size }, (_, i) => g.seg(i)) : []);
  const indexWalls = (lines: XY[][], owners?: number[]) => {
    const grid = new SegmentGrid(WCELL);
    lines.forEach((l, n) => grid.addLine(l, owners ? owners[n] : -1));
    return grid;
  };
  const nearIdx = (W: WallIdx, x: number, y: number, r: number) => W.near(x, y, r, (i) => W.dist(i, x, y) < r);
  const crossesIdx = (W: WallIdx, ax: number, ay: number, bx: number, by: number) =>
    W.inBox(Math.min(ax, bx), Math.min(ay, by), Math.max(ax, bx), Math.max(ay, by), (i) => crosses(ax, ay, bx, by, ...W.seg(i)));
  const nearIdxDist = (W: WallIdx, x: number, y: number, r: number) => { let best = r; W.near(x, y, r, (i) => { best = Math.min(best, W.dist(i, x, y)); }); return best; };
  const addMerged = (parent: THREE.Object3D, gs: THREE.BufferGeometry[], mat: THREE.Material, plain = false) => {
    if (!gs.length) return null;
    const m = new THREE.Mesh(plain ? mergePlain(gs) : merged(gs), mat);
    parent.add(m);
    return m;
  };

  function build() {
    stale = false;
    buildN++;
    overCache = new Map(); idxCache = new Map(); boxCache = new Map();
    if (world) { scene.remove(world); freeGroup(world); }
    world = new THREE.Group();
    const P = pal();
    scene.background = new THREE.Color(P.bg);
    skyCol.set(P.bg); underCol.set(P.under);
    if (scene.fog instanceof THREE.Fog) scene.fog.color.set(P.bg);
    hemi.color.set(0xffffff); hemi.groundColor.set(pov ? (dark() ? 0x6a665f : 0xd6d0c6) : 0x8a8f99); hemi.intensity = pov ? 2.3 : 2.2;
    sun.intensity = pov ? 0.55 : 1.4;
    shared.outline?.dispose();
    shared.outline = lineMat({ color: P.outline, transparent: true, opacity: 0.35 });

    const byLevel = new Map<number, THREE.BufferGeometry[]>();
    for (const s of solid.slabs) {
      if (!onLevel(s.level) || !lineIn(s.rings[0])) continue;
      const T = slabT(s.level);
      pushMap(byLevel, s.level, prism(s.rings[0], s.z * S - T, T, s.rings.slice(1)));
    }
    for (const [lv, gs] of byLevel) {
      if (pov) {
        const z = levels.find((l) => l.id === lv)?.z ?? 0;
        const m = new THREE.Mesh(merged(gs), holed(lambert({ color: P.povFloor, map: surfaces().floor }), connectorHoles(z - slabT(lv) - 2.3, z - 0.05, false, true)));
        m.userData.level = lv;
        world.add(m);
      } else {
        const g = merged(gs), top = levelColour(lv, P), side = top.clone().multiplyScalar(0.62);
        const nrm = g.getAttribute('normal'), cols = new Float32Array(nrm.count * 3);
        for (let i = 0; i < nrm.count; i++) { const c = Math.abs(nrm.getY(i)) > 0.5 ? top : side; cols.set([c.r, c.g, c.b], i * 3); }
        g.setAttribute('color', new THREE.BufferAttribute(cols, 3));
        const m = new THREE.Mesh(g, cutaway(lambert({ vertexColors: true })));
        m.userData.level = lv;
        world.add(m, new THREE.LineSegments(edgesOf(g, 40), shared.outline));
      }
    }

    const wallLines = (k: StationSolidWall['kind']) => solid.walls.filter((w) => w.kind === k && onLevel(w.level) && lineIn(w.line));
    blocks = pov ? solid.rooms.map((r, i) => (onLevel(r.level) && lineIn(r.ring) && !routeThrough(r) ? i : -1)).filter((i) => i >= 0) : [];
    if (!pov) {
      wallIndex.clear();
      world.add(
        new THREE.Mesh(strip(wallLines('wall'), WALL_H), cutaway(lambert({ color: P.wall, side: THREE.DoubleSide }))),
        new THREE.Mesh(strip(wallLines('edge'), KERB_H), cutaway(lambert({ color: P.kerb, side: THREE.DoubleSide }))),
      );
    } else enclose(P, wallLines);
    world.add(new THREE.Mesh(strip(wallLines('rail'), RAIL_H), cutaway(lambert({ color: P.glass, side: THREE.DoubleSide, transparent: true, opacity: 0.32, depthWrite: false }))));

    if (pov) shopFronts(P);
    else {
      const roomGs: THREE.BufferGeometry[] = [];
      for (const r of solid.rooms) {
        if (!onLevel(r.level) || !lineIn(r.ring)) continue;
        const c = new THREE.Color(P.room).lerp(new THREE.Color(r.kind === 'room' ? P.room : PIN[r.kind]), 0.22);
        roomGs.push(fillColor(prism(r.ring, r.z * S + 0.02, Math.min(r.height, ROOM_H)), c));
      }
      if (roomGs.length) {
        const g = merged(roomGs);
        world.add(new THREE.Mesh(g, cutaway(lambert({ vertexColors: true }))), new THREE.LineSegments(edgesOf(g, 40), shared.outline));
      }
    }

    if (pov) povTracks(P);
    else {
      const bedGs: THREE.BufferGeometry[] = [], railPts: THREE.Vector3[] = [];
      for (const t of solid.tracks) {
        if (focus && (!onLevel(trackLevel(t)) || !lineIn(t.line))) continue;
        const tram = t.kind === 'tram';
        for (let i = 0; i + 1 < t.line.length; i++) {
          const p0 = V(t.line[i][0], t.line[i][1], t.z), p1 = V(t.line[i + 1][0], t.line[i + 1][1], t.z);
          if (!tram) bedGs.push(band(p0, p1, 3.0, 0));
          const d = new THREE.Vector3().subVectors(p1, p0), side = new THREE.Vector3(-d.z, 0, d.x).normalize().multiplyScalar(tram ? 0.5 : 0.72);
          const lift = tram ? 0.04 : 0.15;
          for (const sgn of [1, -1]) railPts.push(p0.clone().addScaledVector(side, sgn).setY(p0.y + lift), p1.clone().addScaledVector(side, sgn).setY(p1.y + lift));
        }
      }
      addMerged(world, bedGs, cutaway(lambert({ color: P.track })));
      if (railPts.length) world.add(new THREE.LineSegments(new THREE.BufferGeometry().setFromPoints(railPts), cutaway(lineMat({ color: P.rail }))));
    }

    buildConnectors(P);
    const pinList = solid.pins.filter((p) => keep(p.level, p.x, p.y) && !(pov && (fronted.has(p) || roomAt(p.x, p.y, p.level) >= 0)));
    if (pinList.length) {
      const pinGeo = merged([new THREE.CylinderGeometry(0.08, 0.08, 1.6, 4).translate(0, 0.8, 0), new THREE.SphereGeometry(0.45, 10, 8).translate(0, 1.8, 0)]);
      const pins = new THREE.InstancedMesh(pinGeo, cutaway(lambert({ color: 0xffffff })), pinList.length);
      const m4 = new THREE.Matrix4(), col = new THREE.Color();
      pinList.forEach((p, i) => { pins.setMatrixAt(i, m4.makeTranslation(p.x - cx, p.z * S, -(p.y - cy))); pins.setColorAt(i, col.set(PIN[p.kind] || PIN.shop)); });
      world.add(pins);
    }

    const fp: THREE.Vector3[] = [];
    for (const sh of pov ? [] : solid.shell) {
      if (sh.kind === 'deck' || !aroundIn(sh.ring)) continue;
      const y = sh.base * S + 0.08;
      for (let i = 0; i < sh.ring.length; i++) {
        const a = sh.ring[i], c = sh.ring[(i + 1) % sh.ring.length];
        fp.push(new THREE.Vector3(a[0] - cx, y, -(a[1] - cy)), new THREE.Vector3(c[0] - cx, y, -(c[1] - cy)));
      }
    }
    if (model.layoutNote && solid.shell.length) {
      const g = merged(solid.shell.map(sh => prism(sh.ring, sh.base * S, (sh.top - sh.base) * S, sh.holes)));
      world.add(
        new THREE.Mesh(g, cutaway(lambert({ color: P.room, transparent: true, opacity: 0.34, depthWrite: false }))),
        new THREE.LineSegments(edgesOf(g, 40), shared.outline),
      );
    }
    if (fp.length) {
      world.add(new THREE.LineSegments(
        new THREE.BufferGeometry().setFromPoints(fp),
        cutaway(lineMat({ color: P.outline, transparent: true, opacity: 0.4, depthWrite: false })),
      ));
    }
    singlePass(world);
    scene.add(world);
    if (route) drawRoute();
  }

  function routeThrough(r: StationSolidRoom) {
    if (!route) return false;
    const P = route.points, ring = r.ring;
    for (let i = 0; i < P.length; i++) {
      if (Math.round(P[i][2]) !== r.level) continue;
      if (inRing(P[i][0], P[i][1], ring)) return true;
      const q = P[i + 1];
      if (q && Math.round(q[2]) === r.level) {
        for (let k = 0; k < ring.length; k++) {
          const a = ring[k], b2 = ring[(k + 1) % ring.length];
          if (crosses(P[i][0], P[i][1], q[0], q[1], a[0], a[1], b2[0], b2[1])) return true;
        }
      }
    }
    return false;
  }
  function roomAt(x: number, y: number, level: number) {
    for (const i of blocks) { const r = solid.rooms[i]; if (r.level === level && inRing(x, y, r.ring)) return i; }
    return -1;
  }

  // ---- First-person enclosure, ceilings, shops, tracks
  function levelOver(level: number): StationLevel | null {
    if (overCache.has(level)) return overCache.get(level)!;
    const i = levels.findIndex((l) => l.id === level), pts: XY[] = [];
    for (const s of solid.slabs) {
      if (s.level !== level || !lineIn(s.rings[0])) continue;
      const r = s.rings[0], [x0, y0, x1, y1] = boxOf(r);
      const step = Math.max(4, Math.sqrt((x1 - x0) * (y1 - y0) / 60));
      for (let x = x0 + step / 2; x < x1; x += step) for (let y = y0 + step / 2; y < y1; y += step) if (inRing(x, y, r)) pts.push([x, y]);
    }
    let found: StationLevel | null = null;
    for (let k = i + 1; k < levels.length && pts.length && !found; k++) {
      const up = solid.slabs.filter((s) => s.level === levels[k].id);
      if (pts.filter(([x, y]) => up.some((s) => inRing(x, y, s.rings[0]))).length >= Math.max(1, pts.length / 6)) found = levels[k];
    }
    overCache.set(level, found);
    return found;
  }
  function roomHeight(level: number) {
    const i = levels.findIndex((l) => l.id === Math.round(level)), up = i >= 0 ? levelOver(levels[i].id) : null;
    const room = up ? (up.z - levels[i].z) * S - slabT(up.id) - 0.05 : ROOM_MAX;
    return Math.min(ROOM_MAX, room > 0.5 ? room : 2.4);
  }

  function crossings(level: number, h: number): Crossing[] {
    const out: Crossing[] = [], lv = levels.find((l) => l.id === level);
    if (!lv) return out;
    const z0 = lv.z - 0.5, z1 = lv.z + h / S;
    const clip = (ax: number, ay: number, za: number, bx: number, by: number, zb: number, gap: number) => {
      let t0 = 0, t1 = 1;
      if (Math.abs(zb - za) > 1e-6) {
        const ta = (z0 - za) / (zb - za), tb = (z1 - za) / (zb - za);
        t0 = Math.max(0, Math.min(ta, tb)); t1 = Math.min(1, Math.max(ta, tb));
      } else if (za < z0 || za > z1) return;
      if (t1 > t0) out.push([ax + (bx - ax) * t0, ay + (by - ay) * t0, ax + (bx - ax) * t1, ay + (by - ay) * t1, gap]);
    };
    const N = model.graph.nodes;
    for (const e of model.graph.edges) {
      if (e.inferred) continue;
      const a = N[e.a], c = N[e.b];
      if (Math.abs(a[2] - level) > 1.2 && Math.abs(c[2] - level) > 1.2 && (a[2] - level) * (c[2] - level) > 0) continue;
      clip(a[0], a[1], zOf(a[2]), c[0], c[1], zOf(c[2]), DOOR_M);
    }
    if (route) for (let k = 0; k + 1 < route.points.length; k++) {
      const a = route.points[k], c = route.points[k + 1];
      clip(a[0], a[1], zOf(a[2]), c[0], c[1], zOf(c[2]), 2.2);
    }
    for (const c of solid.connectors) {
      if (c.kind === 'elevator') continue;
      const gap = Math.max(DOOR_M, (c.width || 1.5) + 0.8);
      for (let k = 0; k + 1 < c.pts.length; k++) clip(c.pts[k][0], c.pts[k][1], c.pts[k][2], c.pts[k + 1][0], c.pts[k + 1][1], c.pts[k + 1][2], gap);
    }
    return out;
  }

  function withDoors(lines: XY[][], cross: Crossing[]): XY[][] {
    const grid = new SegmentGrid(8), out: XY[][] = [];
    for (const c of cross) grid.add(c[0], c[1], c[2], c[3]);
    for (const line of lines) {
      for (let s = 0; s + 1 < line.length; s++) {
        const [ax, ay] = line[s], [bx, by] = line[s + 1], dx = bx - ax, dy = by - ay, L = Math.hypot(dx, dy);
        if (L < 0.05) continue;
        const cut: [number, number][] = [];
        grid.inBox(Math.min(ax, bx), Math.min(ay, by), Math.max(ax, bx), Math.max(ay, by), (i) => {
          const [cx0, cy0, cx1, cy1, gap] = cross[i], ex = cx1 - cx0, ey = cy1 - cy0, den = dx * ey - dy * ex, el = Math.hypot(ex, ey);
          if (el < 1e-6) return;
          if (Math.abs(den) / (L * el) < 0.17) {
            const off0 = Math.abs((cx0 - ax) * dy - (cy0 - ay) * dx) / L, off1 = Math.abs((cx1 - ax) * dy - (cy1 - ay) * dx) / L;
            if (Math.min(off0, off1) > 0.4) return;
            const s0 = ((cx0 - ax) * dx + (cy0 - ay) * dy) / (L * L), s1 = ((cx1 - ax) * dx + (cy1 - ay) * dy) / (L * L);
            if (Math.max(s0, s1) < -0.02 || Math.min(s0, s1) > 1.02) return;
            cut.push([Math.min(s0, s1) - 0.5 / L, Math.max(s0, s1) + 0.5 / L]);
            return;
          }
          const t = ((cx0 - ax) * ey - (cy0 - ay) * ex) / den, u = ((cx0 - ax) * dy - (cy0 - ay) * dx) / den;
          if (t < -0.5 / L || t > 1 + 0.5 / L || u < -0.05 || u > 1.05) return;
          const half = Math.min(gap / 2 / Math.max(Math.abs(den) / (L * el), 0.35), 4) / L;
          cut.push([t - half, t + half]);
        });
        cut.sort((p, q) => p[0] - q[0]);
        const openGaps: [number, number][] = [];
        for (const c of cut) {
          const last = openGaps.at(-1);
          if (last && c[0] - last[1] < 1.2 / L) last[1] = Math.max(last[1], c[1]);
          else openGaps.push([c[0], c[1]]);
        }
        let t0 = 0, cutBefore = s === 0;
        const piece = (u0: number, u1: number, cutAfter: boolean) => {
          if (u1 - u0 <= 0.02 / L || ((u1 - u0) * L < 1.0 && cutBefore && cutAfter && openGaps.length)) return;
          out.push([[ax + dx * u0, ay + dy * u0], [ax + dx * u1, ay + dy * u1]]);
        };
        for (const [c0, c1] of openGaps) {
          if (t0 >= 1) break;
          if (c0 > t0) piece(t0, Math.min(c0, 1), true);
          t0 = Math.max(t0, c1);
          cutBefore = true;
        }
        if (t0 < 1) piece(t0, 1, s + 2 === line.length);
      }
    }
    return out.filter((l) => Math.hypot(l[1][0] - l[0][0], l[1][1] - l[0][1]) > 0.05);
  }

  function clearOfWalls(x: number, y: number, level: number, d: number): XY {
    const W = wallIndex.get(Math.round(level));
    if (!W) return [x, y];
    const inside = roomAt(x, y, Math.round(level));
    if (inside >= 0) {
      const r = solid.rooms[inside].ring;
      let best = Infinity, bx = x, by = y;
      for (let k = 0; k < r.length; k++) {
        const a = r[k], c = r[(k + 1) % r.length], t = segT(x, y, a[0], a[1], c[0], c[1]);
        const qx = a[0] + (c[0] - a[0]) * t, qy = a[1] + (c[1] - a[1]) * t, q = Math.hypot(qx - x, qy - y);
        if (q < best) { best = q; bx = qx; by = qy; }
      }
      const L = Math.max(best, 1e-4);
      x = bx + (bx - x) / L * d; y = by + (by - y) / L * d;
    }
    for (let pass = 0; pass < 2; pass++) {
      let px = 0, py = 0, best = 0;
      W.near(x, y, d, (i) => {
        const [ax, ay, bx, by] = W.seg(i), dx = bx - ax, dy = by - ay, dl = Math.hypot(dx, dy);
        if (dl < 1e-6) return;
        const t = segT(x, y, ax, ay, bx, by);
        let qx = x - ax - dx * t, qy = y - ay - dy * t, q = Math.hypot(qx, qy);
        if (q < 1e-4) { qx = -dy / dl; qy = dx / dl; q = 0; } else { qx /= q; qy /= q; }
        if (q < d && d - q > best) { best = d - q; px = qx * best; py = qy * best; }
      });
      if (!px && !py) break;
      x += px; y += py;
    }
    return [x, y];
  }

  function enclose(P: SolidPalette, wallLines: (k: StationSolidWall['kind']) => StationSolidWall[]) {
    wallIndex = new Map();
    const walls: THREE.BufferGeometry[] = [], rideXY = routeLifts().map((r) => r.xy);
    for (const lv of levels) {
      if (!onLevel(lv.id)) continue;
      const lines: XY[][] = wallLines('wall').filter((w) => w.level === lv.id).map((w) => w.line);
      if (lv.id < 0) {
        const measured = (av ? av.walls : []).filter((w) => w.level === lv.id && lineIn(w.line)).map((w) => w.line);
        lines.push(...measured);
        const mIdx = indexWalls(measured);
        lines.push(...edgeRuns(lv.id, (x, y) => !(nearIdx(mIdx, x, y, AV_BAND) || nearIdx(tracksOn(lv.id), x, y, 4.5))));
      } else lines.push(...wallLines('edge').filter((w) => w.level === lv.id).map((w) => w.line));
      const h = roomHeight(lv.id), openWalls = withDoors(lines, crossings(lv.id, h));
      const pillarRings = (av ? av.pillars : []).filter((p) => p.level === lv.id && lineIn(p.ring)).map((p) => p.ring);
      const keepOff: XY[][] = wallLines('rail').filter((w) => w.level === lv.id).map((w) => w.line);
      for (const c of solid.connectors) {
        if (c.kind !== 'elevator' || !c.zs.some((z) => Math.abs(z - lv.z) < 0.6) || rideXY.some((q) => Math.hypot(q[0] - c.xy[0], q[1] - c.xy[1]) < 1.5)) continue;
        const [x, y] = c.xy, r = 0.95;
        keepOff.push([[x - r, y - r], [x + r, y - r], [x + r, y + r], [x - r, y + r], [x - r, y - r]]);
      }
      const shops = blocks.filter((i) => solid.rooms[i].level === lv.id);
      wallIndex.set(lv.id, indexWalls(
        openWalls.concat(pillarRings.map(ringLoop), keepOff, shops.map((i) => ringLoop(solid.rooms[i].ring))),
        openWalls.map(() => -1).concat(pillarRings.map(() => -1), keepOff.map(() => KEEP_OFF), shops),
      ));
      if (openWalls.length) walls.push(strip(openWalls.map((line) => ({ line, z: lv.z })), h, 0, 1.2));
      if (lv.id < 0) ceiling(P, lv, h);
    }
    addMerged(world!, walls, lambert({ color: P.povWall, map: surfaces().wall, side: THREE.DoubleSide }));
    if (av) surveyed(P, av);
  }

  function shopFronts(P: SolidPalette) {
    const S2 = surfaces(), byKind = new Map<ShopKind, THREE.BufferGeometry[]>(), caps: THREE.BufferGeometry[] = [];
    for (const i of blocks) {
      const r = solid.rooms[i], h = roomHeight(r.level);
      pushMap(byKind, r.kind, strip([{ line: ringLoop(r.ring), z: r.z }], h - 0.02, 0.02, 2.0));
      caps.push(flatShape(r.ring, r.z * S + h));
    }
    fronted = new Set();
    const taken = new Map<string, [number, number][]>();
    for (const p of solid.pins) {
      if (!keep(p.level, p.x, p.y) || roomAt(p.x, p.y, p.level) >= 0) continue;
      const W = wallIndex.get(p.level), lv = levels.find((l) => l.id === p.level);
      if (!W || !lv) continue;
      let best = 5, bi = -1;
      W.near(p.x, p.y, best, (i) => { if (W.tags[i] === -1) { const d = W.dist(i, p.x, p.y); if (d < best) { best = d; bi = i; } } });
      if (bi < 0) continue;
      const [ax, ay, bx, by] = W.seg(bi), dx = bx - ax, dy = by - ay, L = Math.hypot(dx, dy);
      if (L < 1.5) continue;
      const t = clamp(((p.x - ax) * dx + (p.y - ay) * dy) / L, 0, L), t0 = Math.max(0, t - 2), t1 = Math.min(L, t + 2), k = `${ax},${ay},${bx},${by}`;
      if (t1 - t0 < 1.5) continue;
      const occ = taken.get(k) || [];
      if (occ.some(([u0, u1]) => Math.min(u1, t1) - Math.max(u0, t0) > 0.5)) continue;
      occ.push([t0, t1]); taken.set(k, occ);
      const side = Math.sign(dx * (p.y - ay) - dy * (p.x - ax)) || 1, nx = -dy / L * side * 0.04, ny = dx / L * side * 0.04;
      const seg: XY[] = [[ax + dx * t0 / L + nx, ay + dy * t0 / L + ny], [ax + dx * t1 / L + nx, ay + dy * t1 / L + ny]];
      pushMap(byKind, p.kind, strip([{ line: seg, z: lv.z }], roomHeight(lv.id) - 0.02, 0.02, 2.0));
      fronted.add(p);
    }
    for (const [k, gs] of byKind) {
      addMerged(world!, gs, lambert({
        map: S2.shop[k].map, emissive: 0xffffff, emissiveMap: S2.shop[k].glow, emissiveIntensity: 0.9, side: THREE.DoubleSide,
      }));
    }
    addMerged(world!, caps, lambert({ color: P.povCeil }));
  }

  function povTracks(P: SolidPalette) {
    const S2 = surfaces(), beds: number[] = [], rails: number[] = [], tops: number[] = [], sides: { line: XY[]; z: number; h: number }[] = [];
    const flat = (out: number[], ax: number, az: number, bx: number, bz: number, y: number, w: number) => {
      const L = Math.hypot(bx - ax, bz - az), sx = -(bz - az) / L * w / 2, sz = (bx - ax) / L * w / 2;
      out.push(ax + sx, y, az + sz, bx - sx, y, bz - sz, ax - sx, y, az - sz, ax + sx, y, az + sz, bx + sx, y, bz + sz, bx - sx, y, bz - sz);
    };
    const flatMesh = (pos: number[], uvWorld: boolean) => {
      const g = new THREE.BufferGeometry(), n = pos.length / 3;
      g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
      g.setAttribute('normal', new THREE.Float32BufferAttribute(Array.from({ length: n * 3 }, (_, i) => (i % 3 === 1 ? 1 : 0)), 3));
      if (uvWorld) g.setAttribute('uv', new THREE.Float32BufferAttribute(Array.from({ length: n * 2 }, (_, i) => pos[Math.floor(i / 2) * 3 + (i % 2 ? 2 : 0)]), 2));
      return g;
    };
    const ts = solid.tracks.filter((t) => !(focus && (!onLevel(trackLevel(t)) || !lineIn(t.line))));
    for (const t of ts) {
      const tram = t.kind === 'tram', lvId = trackLevel(t), under = lvId < 0 && !tram;
      const railH = tram ? 0.03 : solid.trackBedDepths?.[lvId] != null ? 0.15 : 0.17;
      const ceil = zOf(lvId) * S + Math.max(TRACK_CEIL, roomHeight(lvId) + 0.3);
      for (let i = 0; i + 1 < t.line.length; i++) {
        const p0 = V(t.line[i][0], t.line[i][1], t.z), p1 = V(t.line[i + 1][0], t.line[i + 1][1], t.z);
        if (p0.distanceTo(p1) < 0.05) continue;
        if (!tram) flat(beds, p0.x, p0.z, p1.x, p1.z, p0.y, under ? 9 : 3.2);
        const d = new THREE.Vector3().subVectors(p1, p0), side = new THREE.Vector3(-d.z, 0, d.x).normalize().multiplyScalar(tram ? 0.5 : 0.72);
        for (const sgn of [1, -1]) flat(rails, p0.x + side.x * sgn, p0.z + side.z * sgn, p1.x + side.x * sgn, p1.z + side.z * sgn, p0.y + railH, 0.08);
        if (under) flat(tops, p0.x, p0.z, p1.x, p1.z, ceil, 9);
      }
      if (!under) continue;
      const isOpen = (x: number, y: number) => onFloor(lvId, x, y) || nearIdx(edgesOn(lvId), x, y, 1.2) || nearIdx(tracksOn(lvId), x, y, 1.8);
      for (const sgn of [1, -1]) {
        let run: XY[] = [];
        const flush = () => { if (run.length > 1) sides.push({ line: run, z: t.z, h: ceil - t.z * S }); run = []; };
        for (let i = 0; i + 1 < t.line.length; i++) {
          const [ax, ay] = t.line[i], [bx, by] = t.line[i + 1], L = Math.hypot(bx - ax, by - ay);
          if (L < 0.05) continue;
          const nx = -(by - ay) / L * sgn, ny = (bx - ax) / L * sgn, n = Math.max(1, Math.ceil(L / 2));
          for (let j = 0; j < n; j++) {
            const f0 = j / n, f1 = (j + 1) / n;
            if (isOpen(ax + (bx - ax) * (f0 + f1) / 2 + nx * 4.6, ay + (by - ay) * (f0 + f1) / 2 + ny * 4.6)) { flush(); continue; }
            if (!run.length) run.push([ax + (bx - ax) * f0 + nx * 4.5, ay + (by - ay) * f0 + ny * 4.5]);
            run.push([ax + (bx - ax) * f1 + nx * 4.5, ay + (by - ay) * f1 + ny * 4.5]);
          }
        }
        flush();
      }
    }
    const drops: THREE.BufferGeometry[] = [], lines: THREE.BufferGeometry[] = [];
    for (const lv of levels) {
      if (!onLevel(lv.id)) continue;
      if (lv.id < 0 && ts.some((t) => t.kind !== 'tram' && railLevel(t.z) === lv.id)) {
        const h = roomHeight(lv.id), runs = edgeRuns(lv.id, (x, y) => nearIdx(tracksOn(lv.id), x, y, 4.5));
        if (runs.length) drops.push(strip(runs.map((line) => ({ line, z: lv.z })), Math.max(TRACK_CEIL, h + 0.3) - h, h, 1.2));
      }
      if (!solid.tracks.some((t) => t.kind !== 'tram' && railLevel(t.z) === lv.id)) continue;
      for (const run of edgeRuns(lv.id, (x, y) => nearIdx(tracksOn(lv.id), x, y, 3.2))) {
        for (let k = 0; k + 1 < run.length; k++) {
          const [ax, ay] = run[k], [bx, by] = run[k + 1], L = Math.hypot(bx - ax, by - ay);
          if (L < 0.3) continue;
          let nx = -(by - ay) / L, ny = (bx - ax) / L;
          const mx = (ax + bx) / 2, my = (ay + by) / 2;
          if (!onFloor(lv.id, mx + nx * 1.2, my + ny * 1.2)) { nx = -nx; ny = -ny; }
          if (onFloor(lv.id, mx + nx * 1.2, my + ny * 1.2)) lines.push(band(V(ax + nx * 1.2, ay + ny * 1.2, lv.z), V(bx + nx * 1.2, by + ny * 1.2, lv.z), 0.1, 0.012));
        }
      }
    }
    if (beds.length) world!.add(new THREE.Mesh(flatMesh(beds, true), lambert({ color: P.bed, map: S2.bed, side: THREE.DoubleSide })));
    if (rails.length) world!.add(new THREE.Mesh(flatMesh(rails, false), lambert({ color: P.steel })));
    if (tops.length) world!.add(new THREE.Mesh(flatMesh(tops, true), ceilingMat(P)));
    tunnelSides = sides;
    const walls = sides.map((sd) => {
      const g = strip([{ line: sd.line, z: sd.z }], sd.h, 0, 1), uv = g.getAttribute('uv');
      for (let i = 0; i < uv.count; i++) uv.setY(i, uv.getY(i) * sd.h);
      return g;
    });
    addMerged(world!, walls, lambert({ color: P.povWall, map: S2.bed, side: THREE.DoubleSide }));
    addMerged(world!, lines, decal(basic({ color: 0xf4f4f0 })));
    addMerged(world!, drops, lambert({ color: P.povWall, side: THREE.DoubleSide }));
  }

  function tracksOn(level: number) {
    const k = 't' + level;
    if (!idxCache.has(k)) idxCache.set(k, indexWalls(solid.tracks.filter((t) => trackLevel(t) === level).map((t) => t.line)));
    return idxCache.get(k)!;
  }
  function edgesOn(level: number) {
    const k = 'e' + level;
    if (!idxCache.has(k)) idxCache.set(k, indexWalls(solid.slabs.filter((s) => s.level === level).map((s) => s.rings[0].concat([s.rings[0][0]]))));
    return idxCache.get(k)!;
  }
  function onFloor(level: number, x: number, y: number) {
    if (!boxCache.has(level)) boxCache.set(level, solid.slabs.filter((s) => s.level === level).map((s) => ({ ring: s.rings[0], box: boxOf(s.rings[0]) })));
    return boxCache.get(level)!.some((s) => x >= s.box[0] && x <= s.box[2] && y >= s.box[1] && y <= s.box[3] && inRing(x, y, s.ring));
  }
  function edgeRuns(level: number, near: (x: number, y: number) => boolean): XY[][] {
    const out: XY[][] = [];
    for (const s of solid.slabs) {
      if (s.level !== level || !lineIn(s.rings[0])) continue;
      const r = s.rings[0], pts: XY[] = [];
      for (let k = 0; k < r.length; k++) {
        const p = r[k], q = r[(k + 1) % r.length], n = Math.max(1, Math.ceil(Math.hypot(q[0] - p[0], q[1] - p[1]) / 2));
        for (let j = 0; j < n; j++) pts.push([p[0] + (q[0] - p[0]) * j / n, p[1] + (q[1] - p[1]) * j / n]);
      }
      let run: XY[] = [];
      for (let k = 0; k <= pts.length; k++) {
        const p = pts[k % pts.length], q = pts[(k + 1) % pts.length];
        if (k < pts.length && near((p[0] + q[0]) / 2, (p[1] + q[1]) / 2)) { if (!run.length) run.push(p); run.push(q); }
        else if (run.length) { out.push(run); run = []; }
      }
    }
    return out;
  }

  function surveyed(P: SolidPalette, a: StationSolidAv) {
    const fills = new Map<number, THREE.BufferGeometry[]>(), pil: THREE.BufferGeometry[] = [], can: THREE.BufferGeometry[] = [];
    for (const f of a.fills) {
      const lv = onLevel(f.level) && lineIn(f.ring) ? levels.find((l) => l.id === f.level) : null;
      if (lv) pushMap(fills, f.level, prism(f.ring, lv.z * S - SLAB_T, SLAB_T));
    }
    for (const [lv, gs] of fills) addMerged(world!, gs, lambert({ color: levelColour(lv, P) }));
    for (const p of a.pillars) {
      const lv = onLevel(p.level) && lineIn(p.ring) ? levels.find((l) => l.id === p.level) : null;
      if (lv) pil.push(prism(p.ring, lv.z * S, p.level < 0 ? roomHeight(p.level) : ((p.top ?? lv.z + 4.6) - lv.z) * S));
    }
    addMerged(world!, pil, lambert({ color: P.povWall }));
    for (const k of a.canopies) if (onLevel(k.level) && lineIn(k.ring)) can.push(prism(k.ring, k.top * S, 0.3));
    addMerged(world!, can, lambert({ color: P.povCeil }));
  }

  function connectorHoles(z0: number, z1: number, lifts: boolean, trimTop: boolean): Holes {
    const holes: THREE.Vector4[] = [], radii: number[] = [];
    for (const c of solid.connectors) {
      if (c.kind === 'elevator') {
        if (lifts && Math.min(...c.zs) < z1 && Math.max(...c.zs) > z0 && inBox(c.xy[0], c.xy[1])) {
          holes.push(new THREE.Vector4(c.xy[0] - cx, -(c.xy[1] - cy), c.xy[0] - cx, -(c.xy[1] - cy)));
          radii.push(1.6);
        }
        continue;
      }
      if (!c.pts.some(([x, y]) => inBox(x, y))) continue;
      const r = (c.width || 1.5) / 2 + (trimTop ? 0.35 : 0.6);
      for (let k = 0; k + 1 < c.pts.length; k++) {
        let [x0, y0, za] = c.pts[k], [x1, y1, zb] = c.pts[k + 1];
        if (Math.max(za, zb) < z0 || Math.min(za, zb) > z1 || Math.abs(zb - za) < 0.05) continue;
        if (za > zb) [x0, y0, za, x1, y1, zb] = [x1, y1, zb, x0, y0, za];
        const t0 = Math.max(0, (z0 - za) / (zb - za)), t1 = Math.min(1, (z1 - za) / (zb - za));
        let ax = x0 + (x1 - x0) * t0, ay = y0 + (y1 - y0) * t0, bx = x0 + (x1 - x0) * t1, by = y0 + (y1 - y0) * t1;
        if (trimTop && zb <= z1 + 0.3) {
          const L = Math.hypot(bx - ax, by - ay);
          if (L <= r) continue;
          bx -= (bx - ax) / L * r; by -= (by - ay) / L * r;
        }
        holes.push(new THREE.Vector4(ax - cx, -(ay - cy), bx - cx, -(by - cy)));
        radii.push(r);
      }
    }
    if (holes.length > HOLES && route) {
      const order = holes.map((v, i) => [i, nearRoute(v.x + cx, -v.y + cy)] as const).sort((a, b2) => a[1] - b2[1]).slice(0, HOLES).map((x) => x[0]);
      const h2 = order.map((i) => holes[i]), r2 = order.map((i) => radii[i]);
      holes.length = radii.length = 0; holes.push(...h2); radii.push(...r2);
    }
    const n = Math.min(HOLES, holes.length), box = new THREE.Vector4(Infinity, Infinity, -Infinity, -Infinity);
    for (let i = 0; i < n; i++) {
      const v = holes[i], rr = radii[i];
      box.set(Math.min(box.x, v.x - rr, v.z - rr), Math.min(box.y, v.y - rr, v.w - rr), Math.max(box.z, v.x + rr, v.z + rr), Math.max(box.w, v.y + rr, v.w + rr));
    }
    const r2 = radii.slice(0, n).map((x) => x * x);
    while (holes.length < HOLES) holes.push(new THREE.Vector4());
    while (r2.length < HOLES) r2.push(0);
    return { holes: holes.slice(0, HOLES), r2, n, box };
  }

  function holed<M extends THREE.Material>(mat: M, h: Holes): M {
    if (!h.n) return mat;
    return patchShader(
      mat, 'sx-holes', { uHole: { value: h.holes }, uHoleR2: { value: h.r2 }, uHoleN: { value: h.n }, uHoleBox: { value: h.box } },
      '', 'vWP = (modelMatrix * vec4(transformed, 1.0)).xyz;',
      ` uniform vec4 uHole[${HOLES}]; uniform float uHoleR2[${HOLES}]; uniform int uHoleN; uniform vec4 uHoleBox;`,
      `vec2 p = vWP.xz;
        if (p.x > uHoleBox.x && p.y > uHoleBox.y && p.x < uHoleBox.z && p.y < uHoleBox.w)
        for (int i = 0; i < ${HOLES}; i++) {
          if (i >= uHoleN) break;
          vec2 a = uHole[i].xy, ab = uHole[i].zw - uHole[i].xy;
          vec2 d = p - a - ab * clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-4), 0.0, 1.0);
          if (dot(d, d) < uHoleR2[i]) discard;
        }`,
    );
  }

  const ceilingMat = (P: SolidPalette) => lambert({
    color: P.povCeil, map: surfaces().ceil, emissive: 0xfff3dc, emissiveMap: surfaces().ceilGlow, emissiveIntensity: 1.1, side: THREE.BackSide,
  });
  function ceiling(P: SolidPalette, lv: StationLevel, h: number) {
    const gs: THREE.BufferGeometry[] = [], above = levelOver(lv.id);
    const wells = above ? solid.slabs.filter((s) => s.level === above.id).flatMap((s) => s.rings.slice(1)) : [];
    const addRing = (ring: XY[]) => gs.push(flatShape(ring, lv.z * S + h, wells.filter((w) => w.every(([x, y]) => inRing(x, y, ring)))));
    for (const s of solid.slabs) if (s.level === lv.id && lineIn(s.rings[0])) addRing(s.rings[0]);
    for (const f of av ? av.fills : []) if (f.level === lv.id && lineIn(f.ring)) addRing(f.ring);
    if (gs.length) addMerged(world!, gs, holed(ceilingMat(P), connectorHoles(lv.z + h / S - 2.4, lv.z + h / S + 0.6, true, false)));
  }

  function freeGroup(g: THREE.Object3D) {
    const mats = new Set<THREE.Material>();
    g.traverse((o: SolidDrawn) => {
      if (o instanceof THREE.InstancedMesh) o.dispose();
      o.geometry?.dispose();
      if (o.material) (Array.isArray(o.material) ? o.material : [o.material]).forEach((m) => mats.add(m));
    });
    mats.forEach((m) => (closing ? closing.add(m) : m.dispose()));
  }
  function onSlab(x: number, y: number, z: number) {
    const lv = levels.find((l) => Math.abs(l.z - z) < 0.3);
    if (!lv) return true;
    const nearRing = (r: XY[]) => r.some((p, i) => segDist(x, y, p[0], p[1], r[(i + 1) % r.length][0], r[(i + 1) % r.length][1]) < 1.0);
    return solid.slabs.some((sl) => sl.level === lv.id && (nearRing(sl.rings[0])
      || (inRing(x, y, sl.rings[0]) && !sl.rings.slice(1).some((h) => inRing(x, y, h) && !nearRing(h)))
      || sl.rings.slice(1).some(nearRing)));
  }
  function routeLifts(): { xy: XY; zs: number[] }[] {
    return route ? route.steps.filter((s) => s.kind === 'elevator').map((s) => {
      const a = route!.points[s.from], b2 = route!.points[s.to];
      return { xy: [a[0], a[1]] as XY, zs: [zOf(a[2]), zOf(b2[2])] };
    }) : [];
  }

  // ---- Connectors (stairs, escalators, ramps, lifts)
  function buildConnectors(P: SolidPalette) {
    const esc: Record<'up' | 'down' | 'both', THREE.BufferGeometry[]> = { up: [], down: [], both: [] };
    const glass: THREE.BufferGeometry[] = [], slopes: THREE.BufferGeometry[] = [], ramps: THREE.BufferGeometry[] = [];
    const shaftEdges: THREE.BufferGeometry[] = [], rings: THREE.BufferGeometry[] = [], ringsOn: THREE.BufferGeometry[] = [];
    const glassOn: THREE.BufferGeometry[] = [], edgesOn: THREE.BufferGeometry[] = [];
    const pads: THREE.BufferGeometry[] = [], shafts: THREE.BufferGeometry[] = [], bars: THREE.BufferGeometry[] = [];
    const tCol = new THREE.Color(P.step), rCol = new THREE.Color(P.riser);
    const sCol = rCol.clone().lerp(tCol, 0.35), uCol = rCol.clone().multiplyScalar(0.7), trussCol = new THREE.Color(P.truss);
    const solidPos: number[] = [], solidCol: number[] = [], solidBase: number[] = [], rails: THREE.Vector3[] = [], railBase: number[] = [];
    let base = 0;
    const based = <G extends THREE.BufferGeometry>(g: G) => {
      g.setAttribute('aBase', new THREE.Float32BufferAttribute(new Float32Array(g.getAttribute('position').count).fill(base), 1));
      return g;
    };
    const rail = (a: THREE.Vector3, b2: THREE.Vector3) => { rails.push(a, b2); railBase.push(base, base); };
    const quad = (a: THREE.Vector3, b2: THREE.Vector3, c: THREE.Vector3, d: THREE.Vector3, colr: THREE.Color) => {
      for (const v of [a, b2, c, a, c, d]) { solidPos.push(v.x, v.y, v.z); solidCol.push(colr.r, colr.g, colr.b); solidBase.push(base); }
    };
    const bar = (a: THREE.Vector3, b2: THREE.Vector3, s: number) => {
      const g = new THREE.BoxGeometry(s, s, a.distanceTo(b2));
      g.lookAt(new THREE.Vector3().subVectors(b2, a));
      g.translate((a.x + b2.x) / 2, (a.y + b2.y) / 2, (a.z + b2.z) / 2);
      g.deleteAttribute('uv');
      return g;
    };
    const lifts = routeLifts();

    for (const c of solid.connectors) {
      if (focus) {
        const pts: [number, number, number][] = c.kind === 'elevator' ? c.zs.map((z) => [c.xy[0], c.xy[1], z]) : c.pts;
        if (!pts.some(([x, y]) => inBox(x, y)) || !pts.some(([, , z]) => onLevel(levelOfZ(z)))) continue;
      }
      if (c.kind === 'elevator') {
        const zs = focus ? c.zs.filter((z) => onLevel(levelOfZ(z))) : c.zs;
        if (!zs.length) continue;
        const lo = Math.min(...zs), hi = Math.max(...zs), [x, y] = c.xy, H = (hi - lo) * S + 2.6;
        const box = new THREE.BoxGeometry(2.0, H, 2.0).translate(x - cx, lo * S + H / 2, -(y - cy));
        const mine = lifts.find((l) => Math.hypot(l.xy[0] - x, l.xy[1] - y) < 4);
        (mine ? glassOn : shafts).push(box);
        (mine ? edgesOn : shaftEdges).push(edgesOf(box));
        for (const z of zs) {
          const on = !!mine && mine.zs.some((q) => Math.abs(q - z) < 0.3);
          (on ? ringsOn : rings).push(new THREE.RingGeometry(1.25, on ? 1.75 : 1.5, 24).rotateX(-Math.PI / 2).translate(x - cx, z * S + 0.06, -(y - cy)));
        }
        continue;
      }
      const all = c.pts.map(([x, y, z]) => V(x, y, z)), totalRise = Math.abs(all.at(-1)!.y - all[0].y) || 1;
      base = Math.min(...all.map((v) => v.y));
      for (const [k, k2] of [[0, 1], [c.pts.length - 1, c.pts.length - 2]]) {
        const [x, y, z] = c.pts[k];
        if (k2 < 0 || k2 >= c.pts.length || onSlab(x, y, z)) continue;
        const out = new THREE.Vector3().subVectors(all[k], all[k2]).setY(0);
        if (out.lengthSq() < 1e-4) continue;
        out.normalize();
        const centre = all[k].clone().addScaledVector(out, 1.0);
        pads.push(new THREE.BoxGeometry(2.0, SLAB_T, Math.min(c.width || 1.5, 2.4) + 0.4)
          .rotateY(Math.atan2(-out.z, out.x))
          .translate(centre.x, all[k].y - SLAB_T / 2 - 0.02, centre.z));
      }
      for (let si = 0; si + 1 < all.length; si++) {
        const p0 = all[si], p1 = all[si + 1];
        if (p0.distanceTo(p1) < 0.05) continue;
        if (Math.abs(p1.y - p0.y) < 0.05 && c.kind !== 'ramp') { ramps.push(based(band(p0, p1, Math.min(c.width || 2, 2.4), 0.03))); continue; }
        if (c.kind === 'escalator') {
          const upEnd = p1.y >= p0.y ? [p0, p1] : [p1, p0];
          const [from, to] = c.dir === 'down' ? [upEnd[1], upEnd[0]] : upEnd, w = clamp(c.width || 1, 1, 1.2);
          (c.dir === 'up' ? esc.up : c.dir === 'down' ? esc.down : esc.both).push(based(band(from, to, w, 0.12, 1.4)));
          const d = new THREE.Vector3().subVectors(to, from), half = new THREE.Vector3(-d.z, 0, d.x).normalize().multiplyScalar(w / 2 + 0.12);
          const top = (p: THREE.Vector3, sgn: number, up: number) => p.clone().addScaledVector(half, sgn).setY(p.y + up);
          for (const sgn of [1, -1]) {
            quad(top(from, sgn, -1.1), top(to, sgn, -1.1), top(to, sgn, 0.14), top(from, sgn, 0.14), trussCol);
            const a = top(from, sgn, 0.14), e = top(to, sgn, 0.14);
            glass.push(based(bufGeo([a.x, a.y, a.z, e.x, e.y, e.z, e.x, e.y + 0.95, e.z, a.x, a.y, a.z, e.x, e.y + 0.95, e.z, a.x, a.y + 0.95, a.z])));
            if (pov) bars.push(bar(a.clone().setY(a.y + 0.97), e.clone().setY(e.y + 0.97), 0.09));
            else rail(a.clone().setY(a.y + 0.95), e.clone().setY(e.y + 0.95));
          }
          quad(top(from, 1, -1.1), top(from, -1, -1.1), top(to, -1, -1.1), top(to, 1, -1.1), uCol);
          for (const p of [from, to]) quad(top(p, 1, -1.1), top(p, -1, -1.1), top(p, -1, 0.12), top(p, 1, 0.12), trussCol);
        } else if (c.kind === 'stairs' && !c.steep && c.steps) {
          const [lo, hi] = p1.y >= p0.y ? [p0, p1] : [p1, p0], d = new THREE.Vector3().subVectors(hi, lo), run = new THREE.Vector3(d.x, 0, d.z), runLen = run.length();
          if (runLen < 0.2 || d.y < 0.05) continue;
          const w = Math.min(c.width || 1.5, 2.4), n = Math.max(2, Math.min(Math.round(c.steps * Math.abs(p1.y - p0.y) / totalRise), 24, Math.floor(runLen / 0.28)));
          const side = new THREE.Vector3(-d.z, 0, d.x).normalize().multiplyScalar(w / 2), T = Math.min(0.45 * S, d.y * 0.5);
          const at = (f: number, y: number, sgn: number) => lo.clone().addScaledVector(run, f).addScaledVector(side, sgn).setY(y);
          const under = (f: number) => Math.max(lo.y, lo.y + d.y * f - T), fc = Math.min(1, T / Math.max(d.y, 1e-3));
          const top = (f: number) => Math.min(hi.y, lo.y + d.y * (f + 1 / n)) + 0.12, sScale = (w / 2 + 0.06) / (w / 2);
          const atS = (f: number, y: number, sgn: number) => at(f, y, sgn * sScale);
          for (let k = 0; k < n; k++) {
            const f0 = k / n, f1 = (k + 1) / n, yb = lo.y + d.y * f0, yt = lo.y + d.y * f1 - (k === n - 1 ? 0.02 : 0);
            quad(at(f0, yb, 1), at(f0, yb, -1), at(f0, yt, -1), at(f0, yt, 1), rCol);
            quad(at(f0, yt, 1), at(f0, yt, -1), at(f1, yt, -1), at(f1, yt, 1), tCol);
          }
          for (const sgn of [1, -1]) {
            quad(atS(0, lo.y, sgn), atS(fc, lo.y, sgn), atS(fc, top(fc), sgn), atS(0, top(0), sgn), sCol);
            quad(atS(fc, lo.y, sgn), atS(1, under(1), sgn), atS(1, top(1), sgn), atS(fc, top(fc), sgn), sCol);
            quad(
              atS(0, top(0), sgn), atS(1, top(1), sgn),
              at(1, top(1), sgn).addScaledVector(side, -sgn * 0.12 / (w / 2)).setY(top(1)),
              at(0, top(0), sgn).addScaledVector(side, -sgn * 0.12 / (w / 2)).setY(top(0)),
              tCol,
            );
            if (pov) {
              const r0 = atS(0, top(0), sgn), r1 = atS(1, top(1), sgn), h0 = lo.y + d.y / n + 0.9, h1 = hi.y + 0.9;
              quad(r0, r1, r1.clone().setY(h1 - 0.04), r0.clone().setY(h0 - 0.04), sCol);
              bars.push(bar(r0.clone().setY(h0), r1.clone().setY(h1), 0.06));
            } else rail(at(0, lo.y + 0.9, sgn * 0.96), at(1, hi.y + 0.9, sgn * 0.96));
          }
          if (fc < 1) quad(at(fc, lo.y, 1), at(1, under(1), 1), at(1, under(1), -1), at(fc, lo.y, -1), uCol);
          quad(at(1, under(1), 1), at(1, under(1), -1), at(1, hi.y, -1), at(1, hi.y, 1), sCol);
        } else if (c.kind === 'stairs') slopes.push(based(band(p0, p1, Math.min(c.width || 2, 2.4), 0.05, 0.6)));
        else ramps.push(based(band(p0, p1, Math.min(c.width || 2, 3), 0.05)));
      }
    }

    const escMat = (color: number) => cutaway(lambert({ color, map: textures.chevron, side: THREE.DoubleSide }), true);
    addMerged(world!, esc.up, escMat(ESC_UP));
    addMerged(world!, esc.down, escMat(ESC_DOWN));
    addMerged(world!, esc.both, cutaway(lambert({ color: ESC_BOTH, side: THREE.DoubleSide }), true));
    if (solidPos.length) {
      const g = bufGeo(solidPos);
      g.setAttribute('color', new THREE.Float32BufferAttribute(solidCol, 3));
      g.setAttribute('aBase', new THREE.Float32BufferAttribute(solidBase, 1));
      world!.add(new THREE.Mesh(g, cutaway(lambert({ vertexColors: true, side: THREE.DoubleSide }), true)));
    }
    if (rails.length) {
      const g = new THREE.BufferGeometry().setFromPoints(rails);
      g.setAttribute('aBase', new THREE.Float32BufferAttribute(railBase, 1));
      world!.add(new THREE.LineSegments(g, cutaway(lineMat({ color: P.handrail }), true)));
    }
    addMerged(world!, bars, lambert({ color: P.handrail }));
    addMerged(world!, slopes, cutaway(lambert({ color: P.step, map: textures.stripe, side: THREE.DoubleSide }), true));
    addMerged(world!, ramps, cutaway(decal(lambert({ color: P.step, side: THREE.DoubleSide })), true));
    addMerged(world!, glass, cutaway(lambert({ color: P.glass, transparent: true, opacity: 0.2, depthWrite: false, side: THREE.DoubleSide }), true), true);
    addMerged(world!, shafts, cutaway(lambert({ color: P.glass, transparent: true, opacity: 0.2, depthWrite: false, side: pov ? THREE.FrontSide : THREE.DoubleSide })), true);
    if (shaftEdges.length) world!.add(new THREE.LineSegments(merged(shaftEdges), cutaway(lineMat({ color: P.glassEdge, transparent: true, opacity: 0.7 }))));
    addMerged(world!, rings, cutaway(decal(basic({ color: P.glassEdge, side: THREE.DoubleSide }))));
    addMerged(world!, ringsOn, decal(basic({ color: ROUTE, side: THREE.DoubleSide })));
    if (pads.length) {
      const g = mergePlain(pads);
      world!.add(new THREE.Mesh(g, cutaway(lambert({ color: P.step }))), new THREE.LineSegments(edgesOf(g, 40), shared.outline!));
    }
    if (glassOn.length) {
      const m = new THREE.Mesh(merged(glassOn), lambert({ color: P.glass, transparent: true, opacity: 0.3, depthWrite: false, side: pov ? THREE.FrontSide : THREE.DoubleSide }));
      m.renderOrder = 2;
      world!.add(m, new THREE.LineSegments(merged(edgesOn), lineMat({ color: P.handrail, transparent: true, opacity: 0.85 })));
    }
  }

  // ---- Route & smoothed walk
  let route: StationRouteResult | null = null, routeGroup: THREE.Group | null = null, activeGroup: THREE.Group | null = null;
  let stepIdx = -1, activeDrawn = -2, smooth: SmoothWay | null = null;
  let walkCache = new Map<number, { floors: Boxed[]; shops: Boxed[] }>(), walkRoute: StationRouteResult | null = null;
  const SMOOTH_M = 0.5, SMOOTH_W = 2.5, OPEN_M = 2.8, TAPER_M = 4, SHIFT_W = 6, SHIFT_MAX = 4;

  function plan(from: SolidEnd, to: SolidEnd, p?: StationRoutePrefs | null, first?: boolean, journeyRoute?: StationRouteResult | null) {
    route = model.layoutNote ? journeyRoute ?? null : from && to ? SR.route(model, from, to, p || {}) : null;
    stepIdx = -1; here = null; playT = 0; snapPrev = null; routeN++;
    const had = focus;
    setFocus();
    if (routeGroup) { scene.remove(routeGroup); freeGroup(routeGroup); routeGroup = null; }
    if (!first && (had || focus || route || stale)) build();
    else if (route) drawRoute();
    syncAmbient();
    labelsDirty = true;
    return route;
  }
  const routePoints = () => route!.points.map(([x, y, l]) => V(x, y, zOf(l)).setY(zOf(l) * S + ROUTE_Y));
  function stepWorld(s: StationRouteStep, raw: THREE.Vector3[]): THREE.Vector3[] {
    const own = raw.slice(s.from, s.to + 1);
    if (!smooth || !route || (s.kind !== 'walk' && s.kind !== 'arrive')) return own;
    const d0 = route.dists[s.from], d1 = route.dists[s.to];
    if (d1 - d0 < 0.5) return own;
    const at = (q: XYL) => V(q[0], q[1], zOf(q[2])).setY(zOf(q[2]) * S + ROUTE_Y);
    const out = [at(smoothAt(d0)!)];
    for (let k = 0; k < smooth.along.length; k++) if (smooth.along[k] > d0 + 1e-3 && smooth.along[k] < d1 - 1e-3) out.push(at([smooth.x[k], smooth.y[k], smooth.l[k]]));
    out.push(at(smoothAt(d1)!));
    return out;
  }

  function openIdx(level: number): WallIdx {
    const k = 'o' + level;
    if (idxCache.has(k)) return idxCache.get(k)!;
    const lines: XY[][] = [], z = levels.find((l) => l.id === level)?.z ?? 0, ride = routeLifts().map((r) => r.xy);
    for (const sl of solid.slabs) if (sl.level === level && lineIn(sl.rings[0])) for (const r of sl.rings) lines.push(r.concat([r[0]]));
    for (const r of solid.rooms) if (r.level === level && !routeThrough(r)) lines.push(r.ring.concat([r.ring[0]]));
    for (const w of solid.walls) if (w.level === level && (w.kind === 'wall' || w.kind === 'rail')) lines.push(w.line);
    if (av) {
      for (const w of av.walls) if (w.level === level) lines.push(w.line);
      for (const p of av.pillars) if (p.level === level) lines.push(p.ring.concat([p.ring[0]]));
    }
    for (const c of solid.connectors) {
      if (c.kind !== 'elevator' || !c.zs.some((q) => Math.abs(q - z) < 0.6) || ride.some((q) => Math.hypot(q[0] - c.xy[0], q[1] - c.xy[1]) < 1.5)) continue;
      const [x0, y0] = c.xy;
      lines.push([[x0 - 1, y0 - 1], [x0 + 1, y0 - 1], [x0 + 1, y0 + 1], [x0 - 1, y0 + 1], [x0 - 1, y0 - 1]]);
    }
    const own = solid.slabs.filter((sl) => sl.level === level);
    const on = (px: number, py: number) => own.some((sl) => inRing(px, py, sl.rings[0]) && !sl.rings.slice(1).some((h) => inRing(px, py, h)));
    const all = indexWalls(lines), keptLines: XY[][] = [];
    for (let i = 0; i < all.size; i++) {
      const [ax, ay, bx, by] = all.seg(i), mx = (ax + bx) / 2, my = (ay + by) / 2, L = Math.hypot(bx - ax, by - ay) || 1, ox = -(by - ay) / L * 0.3, oy = (bx - ax) / L * 0.3;
      if (!(on(mx + ox, my + oy) && on(mx - ox, my - oy))) keptLines.push([[ax, ay], [bx, by]]);
    }
    const out = indexWalls(keptLines);
    idxCache.set(k, out);
    return out;
  }

  function walkable(level: number, x: number, y: number) {
    if (walkRoute !== route) { walkCache = new Map(); walkRoute = route; }
    let c = walkCache.get(level);
    if (!c) {
      c = {
        floors: solid.slabs.filter((sl) => sl.level === level).map((sl) => ({ ring: sl.rings[0], holes: sl.rings.slice(1), b: boxOf(sl.rings[0]) })),
        shops: solid.rooms.filter((r) => r.level === level && !routeThrough(r)).map((r) => ({ ring: r.ring, holes: [], b: boxOf(r.ring) })),
      };
      walkCache.set(level, c);
    }
    const inB = (q: Boxed) => x >= q.b[0] && x <= q.b[2] && y >= q.b[1] && y <= q.b[3] && inRing(x, y, q.ring);
    return c.floors.some((q) => inB(q) && !q.holes.some((h) => inRing(x, y, h))) && !c.shops.some(inB);
  }

  function buildSmooth() {
    smooth = null;
    if (!route || route.same) return;
    const r = route, sw: SmoothWay = { along: [], x: [], y: [], l: [], walk: [] };
    for (const s of r.steps) {
      const walk = s.kind === 'walk' || s.kind === 'arrive';
      for (let k = s.from; k < s.to; k++) {
        const [x0, y0, l0] = r.points[k], [x1, y1, l1] = r.points[k + 1], a0 = r.dists[k], a1 = r.dists[k + 1];
        if (a1 - a0 < 1e-3) continue;
        const n = Math.max(1, Math.ceil((a1 - a0) / SMOOTH_M));
        const j0 = sw.along.length && Math.abs(sw.along.at(-1)! - a0) < 1e-6 && sw.l.at(-1) === l0 ? 1 : 0;
        for (let j = j0; j <= n; j++) {
          const f = j / n;
          sw.along.push(a0 + (a1 - a0) * f); sw.x.push(x0 + (x1 - x0) * f); sw.y.push(y0 + (y1 - y0) * f); sw.l.push(l0 + (l1 - l0) * f); sw.walk.push(walk);
        }
      }
    }
    const N = sw.along.length;
    if (N < 2) return;
    const same = (i: number, j: number) => sw.walk[i] && sw.walk[j] && Math.round(sw.l[i]) === Math.round(sw.l[j]);
    const x = sw.x.slice(), y = sw.y.slice();
    for (let i = 0; i < N; i++) {
      if (!sw.walk[i]) continue;
      let w = i === 0 || i === N - 1 ? 0 : SMOOTH_W;
      for (let j = i - 1; j >= 0 && sw.along[i] - sw.along[j] <= w; j--) if (!same(i, j)) { w = Math.min(w, sw.along[i] - sw.along[j + 1]); break; }
      for (let j = i + 1; j < N && sw.along[j] - sw.along[i] <= w; j++) if (!same(i, j)) { w = Math.min(w, sw.along[j - 1] - sw.along[i]); break; }
      let sx = 0, sy = 0, n = 0;
      for (let j = i; j >= 0 && sw.along[i] - sw.along[j] <= w + 1e-6; j--) { sx += sw.x[j]; sy += sw.y[j]; n++; }
      for (let j = i + 1; j < N && sw.along[j] - sw.along[i] <= w + 1e-6; j++) { sx += sw.x[j]; sy += sw.y[j]; n++; }
      x[i] = sx / n; y[i] = sy / n;
    }
    // Centre walk in open corridors, tapering near ends and doorways
    const shift = new Float64Array(N), nx = new Float64Array(N), ny = new Float64Array(N), runA = new Float64Array(N), runB = new Float64Array(N), doors: number[] = [];
    for (let i = 0; i < N; i++) runA[i] = i > 0 && same(i - 1, i) ? runA[i - 1] : sw.along[i];
    for (let i = N - 1; i >= 0; i--) runB[i] = i < N - 1 && same(i, i + 1) ? runB[i + 1] : sw.along[i];
    for (let i = 0; i + 1 < N; i++) {
      if (!same(i, i + 1)) continue;
      const W = openIdx(Math.round(sw.l[i])), ax = sw.x[i], ay = sw.y[i], bx = sw.x[i + 1], by = sw.y[i + 1], L = Math.hypot(bx - ax, by - ay);
      if (L < 1e-6) continue;
      W.inBox(Math.min(ax, bx), Math.min(ay, by), Math.max(ax, bx), Math.max(ay, by), (k) => {
        const [sx, sy, tx, ty] = W.seg(k), sl = Math.hypot(tx - sx, ty - sy) || 1;
        if (Math.abs((bx - ax) * (ty - sy) - (by - ay) * (tx - sx)) / (L * sl) > 0.5 && crosses(ax, ay, bx, by, sx, sy, tx, ty)) doors.push(sw.along[i]);
      });
    }
    for (let i = 0; i < N; i++) {
      if (!sw.walk[i] || Math.abs(sw.l[i] - Math.round(sw.l[i])) > 0.05) continue;
      const a = Math.max(0, i - 3), b2 = Math.min(N - 1, i + 3), tl = Math.hypot(x[b2] - x[a], y[b2] - y[a]);
      if (tl < 0.5) continue;
      nx[i] = -(y[b2] - y[a]) / tl; ny[i] = (x[b2] - x[a]) / tl;
      const lv = Math.round(sw.l[i]), W = openIdx(lv), okHere = walkable(lv, x[i], y[i]), room0 = nearIdxDist(W, x[i], y[i], OPEN_M);
      if (room0 >= OPEN_M && okHere) continue;
      let best = okHere ? room0 : -1, bo = 0;
      for (let o = -SHIFT_MAX; o <= SHIFT_MAX + 1e-6; o += 0.25) {
        if (Math.abs(o) < 1e-6) continue;
        const px = x[i] + nx[i] * o, py = y[i] + ny[i] * o;
        if (!walkable(lv, px, py) || (okHere && crossesIdx(W, x[i], y[i], px, py))) continue;
        const room = nearIdxDist(W, px, py, OPEN_M) - 0.04 * Math.abs(o);
        if (room > best + 0.05) { best = room; bo = o; }
      }
      shift[i] = bo;
    }
    for (let i = 0; i < N; i++) {
      if (!nx[i] && !ny[i]) continue;
      let sum = 0, n = 0, near = Math.min(sw.along[i] - runA[i], runB[i] - sw.along[i]);
      for (const d of doors) near = Math.min(near, Math.abs(sw.along[i] - d));
      for (let j = i; j >= 0 && sw.along[i] - sw.along[j] <= SHIFT_W; j--) if (nx[j] || ny[j]) { sum += shift[j]; n++; }
      for (let j = i + 1; j < N && sw.along[j] - sw.along[i] <= SHIFT_W; j++) if (nx[j] || ny[j]) { sum += shift[j]; n++; }
      const k = (n ? sum / n : 0) * clamp(near / TAPER_M, 0, 1);
      x[i] += nx[i] * k; y[i] += ny[i] * k;
    }
    for (let i = 0; i < N; i++) if (sw.walk[i]) [x[i], y[i]] = clearOfWalls(x[i], y[i], sw.l[i], CLEAR_M);
    for (let pass = 0; pass < 3; pass++) {
      let fixed = 0;
      for (let i = 0; i + 1 < N; i++) {
        if (!same(i, i + 1)) continue;
        const lv = Math.round(sw.l[i]), C = openIdx(lv);
        const hit = (ax: number, ay: number, bx: number, by: number) => wallBetween(ax, ay, bx, by, lv, -1, true) || crossesIdx(C, ax, ay, bx, by);
        if (!hit(x[i], y[i], x[i + 1], y[i + 1]) || hit(sw.x[i], sw.y[i], sw.x[i + 1], sw.y[i + 1])) continue;
        for (let j = Math.max(0, i - 4); j <= Math.min(N - 1, i + 5); j++) if (sw.walk[j]) { x[j] = sw.x[j]; y[j] = sw.y[j]; fixed++; }
      }
      if (!fixed) break;
    }
    sw.x = x; sw.y = y;
    smooth = sw;
  }

  function smoothAt(along: number): XYL | null {
    const s = smooth;
    if (!s) return null;
    let lo = 0, hi = s.along.length - 1;
    if (along <= s.along[0]) return [s.x[0], s.y[0], s.l[0]];
    if (along >= s.along[hi]) return [s.x[hi], s.y[hi], s.l[hi]];
    while (hi - lo > 1) { const m = (lo + hi) >> 1; if (s.along[m] <= along) lo = m; else hi = m; }
    const f = (along - s.along[lo]) / Math.max(1e-6, s.along[hi] - s.along[lo]);
    return [s.x[lo] + (s.x[hi] - s.x[lo]) * f, s.y[lo] + (s.y[hi] - s.y[lo]) * f, s.l[lo] + (s.l[hi] - s.l[lo]) * f];
  }
  function walkPos(pose: { p: THREE.Vector3; i: number; along: number }) {
    const st = route?.steps[pose.i], q = st && (st.kind === 'walk' || st.kind === 'arrive') ? smoothAt(pose.along) : null;
    return q ? V(q[0], q[1], zOf(q[2])).setY(zOf(q[2]) * S + ROUTE_Y) : pose.p;
  }

  function curveOf(pts: THREE.Vector3[], minD = 0.01) {
    const path = new THREE.CurvePath<THREE.Vector3>();
    for (let i = 0; i + 1 < pts.length; i++) if (pts[i].distanceTo(pts[i + 1]) > minD) path.add(new THREE.LineCurve3(pts[i], pts[i + 1]));
    return path;
  }
  function arrowInstances(pts: THREE.Vector3[], stepM: number, lift: number, verts: number[], mat: THREE.Material, minFlat: number, onWalk?: number[]) {
    const marks: THREE.Matrix4[] = [], q = new THREE.Quaternion(), UP = new THREE.Vector3(0, 1, 0), one = new THREE.Vector3(1, 1, 1);
    for (let i = 0, run = 0, next = stepM / 2; i + 1 < pts.length; i++) {
      const a = pts[i], b2 = pts[i + 1], flat = Math.hypot(b2.x - a.x, b2.z - a.z);
      if (flat < minFlat) continue;
      if (onWalk && !onWalk[i]) { run += flat; next = Math.max(next, run + stepM / 3); continue; }
      const dir = new THREE.Vector3().subVectors(b2, a).normalize();
      const zz = new THREE.Vector3().crossVectors(dir, UP).normalize(), yy = new THREE.Vector3().crossVectors(zz, dir);
      q.setFromRotationMatrix(new THREE.Matrix4().makeBasis(dir, yy, zz));
      while (next <= run + flat) {
        const p = a.clone().lerp(b2, (next - run) / flat);
        p.y += lift;
        marks.push(new THREE.Matrix4().compose(p, q, one));
        next += stepM;
      }
      run += flat;
    }
    if (!marks.length) return null;
    const g = new THREE.BufferGeometry().setAttribute('position', new THREE.Float32BufferAttribute(verts, 3));
    const arrows = new THREE.InstancedMesh(g, mat, marks.length);
    marks.forEach((m, i) => arrows.setMatrixAt(i, m));
    return arrows;
  }

  function drawRoute() {
    if (routeGroup) { scene.remove(routeGroup); freeGroup(routeGroup); }
    buildSmooth();
    routeGroup = new THREE.Group();
    if (pov) { floorLine(routeGroup); scene.add(routeGroup); activeDrawn = -2; drawActive(); return; }
    const pts = routePoints();
    if (!pts.some((p, i) => i > 0 && p.distanceTo(pts[i - 1]) > 0.01)) return;
    const caseMat = basic({ color: ROUTE_CASE, side: THREE.BackSide });
    const coreMat = lambert({ color: ROUTE, emissive: ROUTE, emissiveIntensity: 0.35 });
    const xrayMat = basic({ color: ROUTE, transparent: true, opacity: 0.4, depthTest: false, depthWrite: false });
    const pieces = route!.steps.filter((s) => s.to > s.from).map((s) => ({ pts: stepWorld(s, pts), thin: s.kind !== 'walk' && s.kind !== 'elevator', walk: s.kind === 'walk' }));
    if (!pieces.length) pieces.push({ pts, thin: false, walk: true });
    for (const pc of pieces) {
      const path = curveOf(pc.pts);
      if (!path.curves.length) continue;
      const seg = clamp(Math.round(path.getLength() / 1.5), 4, 800), r = pc.thin ? THIN_R : TUBE_R;
      const tube = new THREE.TubeGeometry(path, seg, r, 8, false), xray = new THREE.Mesh(tube, xrayMat);
      xray.renderOrder = 10;
      routeGroup.add(new THREE.Mesh(new THREE.TubeGeometry(path, seg, r * 1.55, 8, false), caseMat), new THREE.Mesh(tube, coreMat), xray);
    }
    for (let k = 1; k < pieces.length; k++) {
      const p = pieces[k].pts[0], r = pieces[k].thin && pieces[k - 1].thin ? THIN_R : TUBE_R;
      routeGroup.add(
        new THREE.Mesh(new THREE.SphereGeometry(r * 1.55, 12, 8).translate(p.x, p.y, p.z), caseMat),
        new THREE.Mesh(new THREE.SphereGeometry(r * 1.02, 12, 8).translate(p.x, p.y, p.z), coreMat),
      );
    }
    for (const dp of doorPaths(pts)) {
      const path = curveOf(dp, 0.05);
      if (!path.curves.length) continue;
      const n = Math.max(4, Math.round(path.getLength() / 1.5));
      routeGroup.add(new THREE.Mesh(new THREE.TubeGeometry(path, n, 0.78, 8, false), caseMat), new THREE.Mesh(new THREE.TubeGeometry(path, n, 0.5, 8, false), coreMat));
    }
    for (const [p, color] of [[pts[0], 0x1f8a4c], [pts.at(-1)!, 0xd7263d]] as const) {
      routeGroup.add(new THREE.Mesh(new THREE.CylinderGeometry(1.1, 1.1, 0.5, 20).translate(p.x, p.y, p.z), lambert({ color })));
    }
    const line: THREE.Vector3[] = [], onWalk: number[] = [];
    for (const pc of pieces) for (let k = 0; k + 1 < pc.pts.length; k++) {
      line.push(pc.pts[k]); onWalk.push(pc.walk ? 1 : 0);
      if (k + 2 === pc.pts.length) { line.push(pc.pts[k + 1]); onWalk.push(0); }
    }
    const arrows = arrowInstances(line, ARROW_M, TUBE_R * 1.3, ARROWHEAD, basic({ color: ROUTE_CASE, side: THREE.DoubleSide }), 0.3, onWalk);
    if (arrows) routeGroup.add(arrows);
    singlePass(routeGroup);
    scene.add(routeGroup);
    activeDrawn = -2;
    drawActive();
  }

  function floorLine(g: THREE.Group) {
    const bands: THREE.BufferGeometry[] = [], line: THREE.Vector3[] = [];
    if (smooth) for (let i = 0; i < smooth.along.length; i++) {
      const l = smooth.l[i];
      line.push(V(smooth.x[i], smooth.y[i], zOf(l)).setY(zOf(l) * S + 0.03 + (smooth.walk[i] ? 0 : 0.22)));
    }
    for (let k = 0; k + 1 < line.length; k++) if (Math.hypot(line[k + 1].x - line[k].x, line[k + 1].z - line[k].z) >= 0.05) bands.push(band(line[k], line[k + 1], 0.5, 0));
    if (route) for (const dp of doorPaths(routePoints())) {
      for (let k = 0; k + 1 < dp.length; k++) {
        const a = dp[k].clone(), b2 = dp[k + 1].clone();
        a.y += 0.03 - ROUTE_Y; b2.y += 0.03 - ROUTE_Y;
        if (Math.hypot(b2.x - a.x, b2.z - a.z) > 0.1) bands.push(band(a, b2, 0.5, 0));
      }
    }
    addMerged(g, bands, decal(basic({ color: ROUTE, side: THREE.DoubleSide }), -3));
    const arrows = arrowInstances(line, 4, 0.01, FLOOR_ARROW, decal(basic({ color: ROUTE_CASE, side: THREE.DoubleSide }), -4), 0.05);
    if (arrows) g.add(arrows);
  }

  function drawActive() {
    const i = route ? stepIdx : -1;
    if (activeGroup && activeDrawn === i && activeGroup.parent) return;
    if (activeGroup) { scene.remove(activeGroup); freeGroup(activeGroup); activeGroup = null; }
    activeDrawn = i;
    if (!route || i < 0 || pov) return;
    const s = route.steps[i], all = routePoints();
    const path = curveOf(s.to > s.from ? stepWorld(s, all) : all.slice(s.from, s.from + 1));
    if (!path.curves.length) return;
    const seg = clamp(Math.round(path.getLength() / 1.5), 8, 600), r = s.kind !== 'walk' && s.kind !== 'elevator' ? THIN_R * 1.2 : TUBE_R * 1.25;
    activeGroup = new THREE.Group();
    activeGroup.add(
      new THREE.Mesh(new THREE.TubeGeometry(path, seg, r * 1.6, 10, false), basic({ color: 0xffffff, side: THREE.BackSide })),
      new THREE.Mesh(new THREE.TubeGeometry(path, seg, r, 10, false), lambert({ color: ROUTE, emissive: ROUTE, emissiveIntensity: 0.5 })),
    );
    scene.add(activeGroup);
  }

  function ceilingAbove(y: number) {
    const floorY = y - ROUTE_Y;
    let next = Infinity;
    for (const l of levels) { const ly = l.z * S - SLAB_T; if (ly > floorY + 0.3 && ly < next) next = ly; }
    return Math.min(floorY + 3.0, next - 0.05);
  }
  function cutAlong(pts: THREE.Vector3[], R = CUT_R) {
    const segs: { a: THREE.Vector3; c: THREE.Vector3; shaft: boolean; len: number }[] = [];
    for (let i = 0; i + 1 < pts.length; i++) {
      const a = pts[i], c = pts[i + 1], flat = Math.hypot(c.x - a.x, c.z - a.z);
      if (flat < 0.5 && Math.abs(c.y - a.y) > 1) segs.push({ a, c, shaft: true, len: 0 });
      else if (flat >= 0.01) segs.push({ a, c, shaft: false, len: flat });
    }
    const shafts = segs.filter((s) => s.shaft).length, total = segs.reduce((t, s) => t + s.len, 0) || 1, budget = Math.max(1, MAX_CUT - shafts);
    const pieces: { p: THREE.Vector3; q: THREE.Vector3; y: number; r: number }[] = [];
    for (const s of segs) {
      if (s.shaft) { pieces.push({ p: s.a, q: s.c, y: ceilingAbove(Math.min(s.a.y, s.c.y)), r: 3.5 }); continue; }
      const n = Math.max(1, Math.round(s.len / total * budget));
      for (let k = 0; k < n; k++) {
        const p = s.a.clone().lerp(s.c, k / n), q = s.a.clone().lerp(s.c, (k + 1) / n);
        pieces.push({ p, q, y: ceilingAbove(Math.max(p.y, q.y)), r: R });
      }
    }
    while (pieces.length > MAX_CUT) {
      let best = 0, bl = Infinity;
      for (let i = 0; i + 1 < pieces.length; i++) {
        const l = pieces[i].p.distanceTo(pieces[i + 1].q);
        if (pieces[i].r === R && pieces[i + 1].r === R && l < bl) { bl = l; best = i; }
      }
      pieces.splice(best, 2, { p: pieces[best].p, q: pieces[best + 1].q, y: Math.max(pieces[best].y, pieces[best + 1].y), r: R });
    }
    CUT.uN.value = pieces.length;
    const box = CUT.uCutBox.value.set(Infinity, Infinity, -Infinity, -Infinity);
    let minY = Infinity;
    pieces.forEach((pc, i) => {
      CUT.uSeg.value[i].set(pc.p.x, pc.p.z, pc.q.x, pc.q.z);
      CUT.uSegY.value[i] = pc.y;
      CUT.uSegR.value[i] = pc.r;
      box.set(
        Math.min(box.x, pc.p.x - pc.r, pc.q.x - pc.r), Math.min(box.y, pc.p.z - pc.r, pc.q.z - pc.r),
        Math.max(box.z, pc.p.x + pc.r, pc.q.x + pc.r), Math.max(box.w, pc.p.z + pc.r, pc.q.z + pc.r),
      );
      minY = Math.min(minY, pc.y);
    });
    CUT.uCutMinY.value = minY;
    CUT.uCutY.value = 1e6;
  }
  const noCut = () => { CUT.uN.value = 0; CUT.uCutY.value = 1e6; };

  // ---- Trains, trams & buses (holographic shells)
  let trains: SolidTrain[] = [], ambient: SolidTrain[] = [], ambientKey = '';
  const given = new Set<SolidTrainInput['role']>(), holoTime = { value: 0 };
  const stillMotion = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const AMBIENT_M = 4 * 26.5, NOSE_M = 3.4;

  const profPerim = (prof: [number, number][]) => {
    const per = [0];
    for (let i = 1; i < prof.length; i++) per.push(per[i - 1] + Math.hypot(prof[i][0] - prof[i - 1][0], prof[i][1] - prof[i - 1][1]));
    return per;
  };
  function coachGeometry(L: number, prof: [number, number][], noseA: boolean, noseB: boolean) {
    const N = Math.min(NOSE_M, L / 3), N1 = N * 1.1 / NOSE_M;
    const rings: [number, number, number][] = [
      ...(noseA ? [[0, 0.84, 0.5], [N1, 0.95, 0.8], [N, 1, 1]] : [[0, 1, 1]]) as [number, number, number][],
      ...(noseB ? [[L - N, 1, 1], [L - N1, 0.95, 0.8], [L, 0.84, 0.5]] : [[L, 1, 1]]) as [number, number, number][],
    ];
    const base = prof[0][1], n = prof.length, per = profPerim(prof), P = per[n - 1];
    const pos: number[] = [], uv: number[] = [], idx: number[] = [];
    for (const [x, sw, sh] of rings) prof.forEach(([z, y], k) => { pos.push(x, base + (y - base) * sh, z * sw); uv.push(x / L, per[k] / P); });
    for (let r = 0; r + 1 < rings.length; r++) {
      for (let k = 0; k + 1 < n; k++) { const a = r * n + k, c = a + n; idx.push(a, a + 1, c, a + 1, c + 1, c); }
      const a = r * n + n - 1, b2 = r * n;
      idx.push(a, b2, a + n, b2, b2 + n, a + n);
    }
    for (const r of [0, rings.length - 1]) {
      const [x, sw, sh] = rings[r], c0 = pos.length / 3, out = r === 0 ? -1 : 1;
      pos.push(x, base + (2.2 - base) * sh, 0); uv.push(x / L, 0.5);
      for (const [z, y] of prof) { pos.push(x, base + (y - base) * sh, z * sw); uv.push(x / L, 0.5); }
      for (let k = 0; k < n; k++) { const p = c0 + 1 + k, q = c0 + 1 + ((k + 1) % n); if (out > 0) idx.push(c0, p, q); else idx.push(c0, q, p); }
    }
    return bufGeo(pos, uv, idx);
  }

  function skin(kind: SkinKind, L: number, prof: [number, number][], noseA = false, noseB = false) {
    const W = 1024, H = 256, per = profPerim(prof), P = per.at(-1)!;
    const vOf = (h: number) => {
      for (let i = 1; i < prof.length; i++) {
        const [, y0] = prof[i - 1], [, y1] = prof[i];
        if (y1 > y0 && h <= y1) return (per[i - 1] + (per[i] - per[i - 1]) * Math.max(0, (h - y0) / (y1 - y0))) / P;
      }
      return 0.5;
    };
    const t = canvasTex(W, H, (g) => {
      const X = (m: number) => m / L * W;
      const sides = [{ y: (h: number) => (1 - vOf(h)) * H, flip: -1 }, { y: (h: number) => vOf(h) * H, flip: 1 }];
      const rect = (x0: number, x1: number, h0: number, h1: number, fill: string | null, stroke?: string) => {
        for (const s of sides) {
          const ya = s.y(h0), yb = s.y(h1), y = Math.min(ya, yb), hh = Math.abs(yb - ya);
          if (fill) { g.fillStyle = fill; g.beginPath(); g.roundRect(X(x0), y, X(x1) - X(x0), hh, Math.min(4, hh / 3)); g.fill(); }
          if (stroke) { g.strokeStyle = stroke; g.lineWidth = 2; g.beginPath(); g.roundRect(X(x0), y, X(x1) - X(x0), hh, 3); g.stroke(); }
        }
      };
      const text = (txt: string, xm: number, h: number, size: number, col: string) => {
        for (const s of sides) {
          g.save(); g.translate(X(xm), s.y(h)); g.scale(s.flip < 0 ? -1 : 1, s.flip < 0 ? 1 : -1);
          g.fillStyle = col; g.font = `800 ${size}px system-ui, sans-serif`; g.textAlign = 'center'; g.textBaseline = 'middle';
          g.fillText(txt, 0, 0); g.restore();
        }
      };
      const win = 'rgba(235,250,255,0.92)', frame = 'rgba(235,250,255,0.75)', doorFill = 'rgba(235,250,255,0.18)';
      const railDoors = () => [(noseA ? NOSE_DOOR_M : DOOR_IN_M) - 0.9, L - (noseB ? NOSE_DOOR_M : DOOR_IN_M) - 0.5];
      rect(0.3, L - 0.3, 0.62, 0.72, frame);
      if (kind === 'single' || kind === 'tram' || kind === 'bus') {
        const single = kind === 'single', top = single ? 2.45 : kind === 'tram' ? 2.55 : 2.6;
        const doors = single ? railDoors() : kind === 'tram' ? [L / 2 - 0.65] : L > 9 ? [0.9, L / 2 - 0.6] : [L / 2 - 0.6];
        const w = single ? 1.3 : 1.1, stepX = single ? 1.75 : 1.55, pad = single ? 0.15 : 0.1;
        for (let x = single ? 0.6 : 0.5; x + w < L - (single ? 0.5 : 0.4); x += stepX) {
          if (!doors.some((d) => x + w > d - pad && x < d + (single ? 1.45 : 1.4))) rect(x, x + w, single ? 1.2 : 1.15, top, win);
        }
        for (const d of doors) rect(d, d + 1.3, single ? 0.55 : 0.45, single ? 2.5 : top, doorFill, frame);
      } else if (kind === 'loco') {
        rect(0.4, 2.6, 2.3, 3.2, win); rect(L - 2.6, L - 0.4, 2.3, 3.2, win);
        for (let x = 4.2; x + 1.2 < L - 4.2; x += 2.2) rect(x, x + 1.2, 2.2, 2.9, 'rgba(235,250,255,0.35)');
        rect(L / 2 - 1.6, L / 2 + 1.6, 1.4, 1.9, 'rgba(255,70,80,0.95)');
      } else {
        rect(0.3, L - 0.3, 4.02, 4.1, frame);
        for (const d of railDoors()) rect(d, d + 1.4, 0.75, 2.55, doorFill, frame);
        for (let x = 4.4; x + 1.5 < L - 4.2; x += 1.95) { rect(x, x + 1.5, 1.3, 2.15, win); rect(x, x + 1.5, 2.65, 3.55, win); }
        if (kind === 'c1' || kind === 'c12') rect(0.3, kind === 'c1' ? L - 0.3 : L / 2, 3.72, 3.86, 'rgba(255,212,0,1)');
        if (kind === 'rest') rect(0.3, L - 0.3, 3.72, 3.86, 'rgba(255,70,80,1)');
        const num = kind === 'c1' ? ['1', '1'] : kind === 'c2' ? ['2', '2'] : kind === 'c12' ? ['1', '2'] : null;
        if (num) { text(num[0], 2.9, 3.1, 64, kind === 'c2' ? '#ffffff' : '#ffd400'); text(num[1], L - 2.9, 3.1, 64, num[1] === '1' ? '#ffd400' : '#ffffff'); }
      }
    }, 4);
    t.wrapS = t.wrapT = THREE.ClampToEdgeWrapping;
    return t;
  }

  function holoMaterial(color: number, map: THREE.Texture, light: boolean) {
    return new THREE.ShaderMaterial({
      uniforms: {
        ...THREE.UniformsUtils.clone(THREE.UniformsLib.fog),
        uColor: { value: new THREE.Color(color) }, uMap: { value: map },
        uTime: holoTime, uOpacity: { value: light ? 0.95 : 0.9 },
      },
      vertexShader: `varying vec2 vUv; varying vec3 vN; varying vec3 vV; varying float vH;
        #include <fog_pars_vertex>
        void main() { vUv = uv; vec4 mv = modelViewMatrix * vec4(position, 1.0); vV = -mv.xyz; vN = normalMatrix * normal; vH = position.y;
          gl_Position = projectionMatrix * mv; vec4 mvPosition = mv;
          #include <fog_vertex>
        }`,
      fragmentShader: `uniform vec3 uColor; uniform sampler2D uMap; uniform float uTime; uniform float uOpacity;
        #include <fog_pars_fragment>
        varying vec2 vUv; varying vec3 vN; varying vec3 vV; varying float vH;
        void main() {
          float facing = dot(normalize(vN), normalize(vV));
          float fres = pow(1.0 - abs(facing), 2.0);
          vec4 t = texture2D(uMap, vUv) * (facing > 0.0 ? 1.0 : 0.28);
          float scan = 0.6 + 0.4 * sin(vH * 10.0 - uTime * 2.6);
          float sweep = smoothstep(0.92, 1.0, fract(vH * 0.22 - uTime * 0.35));
          float a = uOpacity * ((0.08 + 0.7 * fres) * scan + 0.85 * t.a + 0.35 * sweep);
          vec3 col = mix(uColor * (0.75 + 0.7 * fres), t.rgb, t.a * 0.8) + sweep * 0.35;
          gl_FragColor = vec4(col, clamp(a, 0.0, 1.0));
          #ifdef USE_FOG
            gl_FragColor.a *= 1.0 - smoothstep(fogNear, fogFar, vFogDepth);
          #endif
        }`,
      transparent: true, depthWrite: false, side: THREE.DoubleSide, fog: true,
      blending: light ? THREE.NormalBlending : THREE.AdditiveBlending,
    });
  }

  const skinKind = (c: TrainCoach | null): SkinKind => {
    if (!c) return 'plain';
    if (c.kind === 'loco') return 'loco';
    if (c.kind === 'restaurant') return 'rest';
    return c.cls === 1 ? 'c1' : c.cls === 2 ? 'c2' : c.cls === 12 ? 'c12' : 'plain';
  };
  function freeTrains(list: SolidTrain[]) {
    for (const t of list) { scene.remove(t.group); freeGroup(t.group); t.textures.forEach((x) => x.dispose()); }
  }
  function dropTrain(role?: SolidTrainInput['role']) {
    trainsN++;
    freeTrains(trains.filter((x) => !role || x.input.role === role));
    trains = trains.filter((x) => role && x.input.role !== role);
  }
  function drawTrain(input: SolidTrainInput) {
    dropTrain(input.role);
    const layout = input.kind === 'train'
      ? layoutTrain(model, input.ref, { coaches: input.coaches, sectors: input.sectors, approx: true, around: input.around, maxLen: input.maxLen })
      : input.pose ? layoutAtStop(model, input.kind, input.pose) : null;
    const shown = layout?.approx ? { ...input, target: [], sector: null, door: null } : input;
    const t = layout?.cars.length ? makeTrain(shown, layout) : null;
    if (t) { scene.add(t.group); trains.push(t); }
    given.add(input.role);
    syncAmbient();
    labelsDirty = true;
    if (route) drawRoute();
    request();
    return layout;
  }

  function makeTrain(input: SolidTrainInput, layout: TrainLayout): SolidTrain {
    const light = !dark(), group = new THREE.Group(), textures: THREE.Texture[] = [];
    const floorY = zOf(layout.level) * S, y = layout.kind === 'train' ? (zOf(layout.level) - bedDepth(layout.level)) * S + 0.15 : floorY;
    const target = new Set(input.target), mats = new Map<string, THREE.ShaderMaterial>();
    const edgeMats: { on?: THREE.LineBasicMaterial; off?: THREE.LineBasicMaterial } = {};
    const onCol = input.role === 'alight' ? (light ? HOLO_OFF_LIGHT : HOLO_OFF) : (light ? HOLO_TARGET_LIGHT : HOLO_TARGET);
    const baseCol = light ? HOLO_LIGHT : HOLO;
    const edgeMat = (on: boolean) => edgeMats[on ? 'on' : 'off'] ||= lineMat({ color: on ? onCol : baseCol, transparent: true, opacity: light ? 0.9 : 0.85, depthWrite: false });
    const ground: THREE.BufferGeometry[] = [], zoneGs: THREE.BufferGeometry[] = [];
    const P3 = (xy: XY, up = 0) => V(xy[0], xy[1], 0).setY(y + up);
    for (const car of layout.cars) {
      const on = target.has(car.idx), loco = car.coach?.kind === 'loco';
      const prof = layout.kind === 'tram' ? PROFILES.tram : layout.kind === 'bus' ? PROFILES.bus : loco ? PROFILES.loco : layout.narrow ? PROFILES.sd : PROFILES.dd;
      const a = P3(car.a), b2 = P3(car.b), d = new THREE.Vector3().subVectors(b2, a), L = d.length();
      if (L < 3) continue;
      const kind: SkinKind = layout.kind === 'train' ? (layout.narrow && !loco ? 'single' : skinKind(car.coach)) : layout.kind;
      const mk = `${kind}${on ? '*' : ''}|${Math.round(L)}${car.noseA ? '<' : ''}${car.noseB ? '>' : ''}`;
      if (!mats.has(mk)) {
        const t = skin(kind, L - 0.4, prof, car.noseA, car.noseB);
        textures.push(t);
        const m = holoMaterial(on ? onCol : baseCol, t, light);
        if (input.ambient) m.uniforms.uOpacity.value *= 0.8;
        mats.set(mk, m);
      }
      const g = coachGeometry(L - 0.4, prof, car.noseA, car.noseB).translate(0.2, 0, 0);
      const body = new THREE.Mesh(g, mats.get(mk)!), lines = new THREE.LineSegments(edgesOf(g, 28), edgeMat(on));
      body.renderOrder = 6; lines.renderOrder = 7;
      for (const o of [body, lines]) { o.position.copy(a); o.rotation.y = Math.atan2(-d.z, d.x); group.add(o); }
      ground.push(band(a, b2, 3.4, 0.2));
      if (on) {
        const s = new THREE.Vector3(layout.side[0], 0, -layout.side[1]).multiplyScalar(3.0);
        zoneGs.push(band(a.clone().lerp(b2, 0.08).add(s), b2.clone().lerp(a, 0.08).add(s), 1.7, floorY - y + 0.1));
      }
    }
    addMerged(group, ground, basic({ color: baseCol, transparent: true, opacity: light ? 0.16 : 0.2, depthWrite: false, side: THREE.DoubleSide }));
    const cs = layout.cars, hd = input.heading;
    if (cs.length && hd != null && isFinite(hd)) {
      const lo = cs[0].s0, hi = cs.at(-1)!.s1, dm = layout.dir((lo + hi) / 2);
      const k = Math.sin(hd * Math.PI / 180) * dm[0] + Math.cos(hd * Math.PI / 180) * dm[1];
      if (Math.abs(k) >= 0.3) {
        const sg = Math.sign(k), end = k > 0 ? hi : lo;
        const gs = [2.5, 6].map((m) => {
          const p = P3(layout.at(end + sg * m)), d = p.clone().sub(P3(layout.at(end + sg * (m - 1))));
          return new THREE.BufferGeometry().setAttribute('position', new THREE.Float32BufferAttribute(ARROWHEAD, 3))
            .scale(2.5, 1, 2.5).rotateY(Math.atan2(-d.z, d.x)).translate(p.x, floorY + 0.1, p.z);
        });
        const arrows = addMerged(group, gs, basic({ color: baseCol, transparent: true, opacity: 0.5, depthWrite: false, side: THREE.DoubleSide }))!;
        arrows.renderOrder = 6;
      }
    }
    let zone: THREE.MeshBasicMaterial | null = null;
    if (zoneGs.length) {
      zone = basic({ color: input.role === 'alight' ? HOLO_OFF : ROUTE, transparent: true, opacity: 0.85, depthWrite: false, side: THREE.DoubleSide });
      addMerged(group, zoneGs, zone)!.renderOrder = 8;
    }
    singlePass(group);
    for (const t of textures) renderer.initTexture(t);
    return { input, layout, group, y, zone, textures, box: new THREE.Box3().setFromObject(group) };
  }

  function syncAmbient() {
    const want: { input: SolidTrainInput; at: XY }[] = [], pk = StationRoute.platformKey;
    if (route && !route.same) {
      const pts = route.points;
      for (const [stop, role, p] of [[route.toStop, 'board', pts.at(-1)!], [route.fromStop, 'alight', pts[0]]] as const) {
        if (!stop || stop.mode !== 'train' || !stop.ref || given.has(role)) continue;
        if (trains.some((t) => pk(t.input.ref) === pk(stop.ref)) || want.some((w) => pk(w.input.ref) === pk(stop.ref))) continue;
        const secs = [...new Set((model.sectors || []).filter((x) => pk(x.ref) === pk(stop.ref)).map((x) => x.name))];
        want.push({ input: { role, kind: 'train', ref: stop.ref, coaches: null, sectors: secs, target: [], crowd: null, cls: 2, ambient: true }, at: [p[0], p[1]] });
      }
    }
    const keyNow = want.map((w) => w.input.ref + w.input.role + w.at.map(Math.round)).join('|') + (dark() ? 'd' : 'l') + S;
    if (keyNow === ambientKey) return;
    ambientKey = keyNow;
    freeTrains(ambient); ambient = [];
    for (const w of want) {
      const layout = layoutTrain(model, w.input.ref, { coaches: null, sectors: w.input.sectors, approx: true, around: w.at, maxLen: AMBIENT_M });
      if (!layout?.cars.length) continue;
      const t = makeTrain(w.input, layout);
      scene.add(t.group);
      ambient.push(t);
    }
    labelsDirty = true;
    request();
  }
  function singlePass(o: THREE.Object3D) {
    o.traverse((x: SolidDrawn) => {
      const mats = x.material ? (Array.isArray(x.material) ? x.material : [x.material]) : [];
      for (const m of mats) if (m.transparent && m.side === THREE.DoubleSide) m.forceSinglePass = true;
    });
  }
  function trainFrame(): THREE.Vector3[] {
    return trains.flatMap((tr) => {
      const t = new Set(tr.input.target), on = tr.layout.cars.filter((c) => t.has(c.idx));
      return (on.length ? on : tr.layout.cars).flatMap((c) => [V(c.a[0], c.a[1], 0).setY(tr.y + 4.6), V(c.b[0], c.b[1], 0).setY(tr.y)]);
    });
  }
  function doorPaths(pts: THREE.Vector3[]): THREE.Vector3[][] {
    const out: THREE.Vector3[][] = [];
    for (const tr of trains) {
      const d = tr.input.door;
      if (!d) continue;
      const lv = zOf(tr.layout.level) * S, spot = V(d.xy[0], d.xy[1], 0).setY(lv + ROUTE_Y), inside = V(d.inside[0], d.inside[1], 0).setY(lv + 1.3);
      const end = tr.input.role === 'board' ? pts.at(-1) : pts[0];
      const path = end && end.distanceTo(spot) < 12 ? [end, spot, inside] : [spot, inside];
      out.push(tr.input.role === 'board' ? path : path.reverse());
    }
    return out;
  }

  // ---- Camera & Labels
  let anim: ((now: number) => void) | null = null;
  function frame(pts: THREE.Vector3[], { elev = 42, yaw = null, pad = 1.25 }: { elev?: number; yaw?: number | null; pad?: number } = {}) {
    const box = new THREE.Box3().setFromPoints(pts), centre = box.getCenter(new THREE.Vector3()), size = box.getSize(new THREE.Vector3());
    const r = Math.max(25, Math.hypot(size.x, size.z) / 2 + size.y / 2) * pad;
    let az = yaw != null ? yaw * Math.PI / 180 : Math.PI / 4;
    if (yaw == null) {
      const d = new THREE.Vector3().subVectors(pts.at(-1)!, pts[0]);
      if (Math.hypot(d.x, d.z) > 2) az = Math.atan2(d.x, d.z) + Math.PI / 2;
    }
    const e = elev * Math.PI / 180, seen = Math.max(0.3, (viewH - inset.top - inset.bottom) / viewH), aspect = camera.aspect / seen;
    const fov = 2 * Math.atan(Math.tan(camera.fov * Math.PI / 360) * seen);
    const dist = r / Math.sin(fov / 2) * (aspect < 1 ? 1 / Math.max(0.55, aspect) : 1);
    flyTo(new THREE.Vector3(centre.x + dist * Math.cos(e) * Math.sin(az), centre.y + dist * Math.sin(e), centre.z + dist * Math.cos(e) * Math.cos(az)), centre);
  }
  function flyTo(pos: THREE.Vector3, target: THREE.Vector3) {
    const p0 = camera.position.clone(), t0 = controls.target.clone(), start = performance.now();
    anim = (now) => {
      const k = Math.min(1, (now - start) / 650), e = k < 0.5 ? 2 * k * k : 1 - Math.pow(-2 * k + 2, 2) / 2;
      camera.position.lerpVectors(p0, pos, e); controls.target.lerpVectors(t0, target, e);
      if (k >= 1) anim = null;
    };
    request();
  }

  let labels: SolidLabel[] = [], staticLabels: SolidLabel[] = [], stepLabels: SolidLabel[] = [];
  let labelsDirty = true, beacon: SolidLabel | null = null, beaconRides = false, staticKey = '', buildN = 0, routeN = 0, trainsN = 0;
  type SolidAdd = (text: string, x: number, y: number, z: number, cls: string, prio: number, o?: SolidLabelOptions) => SolidLabel;

  const kindName = (k: StationRouteStep['kind']) => KIND_NAME[k] || k;
  const levelTag = (l: number) => (Math.round(l) > 0 ? '+' : Math.round(l) < 0 ? '−' : '') + Math.abs(Math.round(l));
  const levelExact = (l: number) => { const r = Math.round(l * 10) / 10; return (r > 0 ? '+' : r < 0 ? '−' : '') + Math.abs(r); };
  const arrowOf = (s: StationRouteStep) => {
    if (s.dir === 'up' || s.dir === 'down') return s.dir === 'up' ? '↑' : '↓';
    return Math.round(s.toLevel) > Math.round(s.level) ? '↑' : Math.round(s.toLevel) < Math.round(s.level) ? '↓' : '';
  };
  const floorChange = (s: StationRouteStep) => s.kind !== 'walk' && s.kind !== 'arrive' && Math.round(s.toLevel) !== Math.round(s.level);
  const levelName = (l: number) => {
    const lv = levels.find((x) => x.id === l) || levels.find((x) => x.id === Math.sign(l) * Math.round(Math.abs(l)));
    return lv ? `${levelExact(lv.id)}${lv.name ? ' ' + lv.name : ''}` : levelExact(l);
  };
  const endName = () => {
    const s = route?.toStop;
    if (!s) return 'Destination';
    if (s.mode === 'train' && s.ref) return `Platform ${s.ref}`;
    return `${s.mode === 'tram' ? 'Tram' : 'Bus'} ${String(s.name).replace(/^[^,]*,\s*/, '')}${s.ref ? ' ' + s.ref : ''}`;
  };
  const nearRoute = (x: number, y: number) => (route && route.points.length > 1 ? lineDist(x, y, route.points) : Infinity);
  function manoeuvre(): number {
    if (!route || stepIdx < 0) return -1;
    const s = route.steps[stepIdx];
    if (s.kind !== 'walk' && s.kind !== 'arrive') return stepIdx;
    for (let k = stepIdx + 1; k < route.steps.length; k++) if (floorChange(route.steps[k])) return k;
    return -1;
  }
  function stepTop(i: number) {
    const st = route!.steps[i];
    let y = -Infinity;
    for (let k = st.from; k <= st.to; k++) y = Math.max(y, zOf(route!.points[k][2]) * S + ROUTE_Y);
    return y;
  }
  function aheadOf(i: number): number {
    if (!route || i <= stepIdx) return 0;
    const at = here != null && (playing || (user.mode === 'route' && user.step === stepIdx)) ? here : route.dists[route.steps[stepIdx].from];
    return Math.max(0, route.dists[route.steps[i].from] - at);
  }
  function beaconHtml(i: number) {
    const s = route!.steps[i], ahead = aheadOf(i);
    return (ahead > 4 ? `<em>In ${ahead < 100 ? Math.max(5, Math.round(ahead / 5) * 5) : Math.round(ahead / 10) * 10} m</em> ` : '')
      + `<b>${escHtml(kindName(s.kind))} ${arrowOf(s)}</b>${Math.round(s.toLevel) !== Math.round(s.level) ? ' ' + escHtml(levelName(s.toLevel)) : ''}`;
  }
  function refreshBeacon() {
    if (labelsDirty || !beacon || beacon.step == null) return;
    const html = beaconHtml(beacon.step);
    if (beacon.el.innerHTML !== html) beacon.el.innerHTML = html;
  }

  function makeLabels() {
    const keyNow = `${buildN}|${routeN}|${trainsN}|${pov}`;
    for (const L of stepLabels) L.el.remove();
    stepLabels = []; beacon = null; occAt = 0;
    let into: SolidLabel[] = stepLabels;
    const add: SolidAdd = (text, x, y, z, cls, prio, o = {}) => {
      const el = document.createElement('div');
      el.className = 'sx-label ' + cls;
      if (o.html) el.innerHTML = o.html; else el.textContent = text;
      el.style.display = 'none';
      labelsEl.appendChild(el);
      const L: SolidLabel = Object.assign({ el, pos: V(x, y, z).setY(z * S + (o.up || 2.4)), prio, z, vis: false }, o);
      if (pov) L.room = roomAt(x, y, levelOfZ(z));
      into.push(L);
      return L;
    };
    if (keyNow !== staticKey) {
      staticKey = keyNow;
      for (const L of staticLabels) L.el.remove();
      staticLabels = []; into = staticLabels;
      const used = new Set(route ? route.points.map((p) => Math.round(p[2])) : []);
      for (const lv of levels) {
        if (!onLevel(lv.id) || pov) continue;
        const big = solid.slabs.filter((s) => s.level === lv.id && lineIn(s.rings[0])).sort((a, b2) => b2.rings[0].length - a.rings[0].length)[0];
        if (!big) continue;
        const corner = big.rings[0].reduce((m, p) => (p[0] - p[1] < m[0] - m[1] ? p : m), big.rings[0][0]);
        add(`${levelExact(lv.id)}  ${lv.name}`, corner[0], corner[1], lv.z, 'sx-level', 60, { up: 0.6 });
      }
      for (const l of solid.labels) {
        if (!keep(levelOfZ(l.z), l.x, l.y)) continue;
        if (l.kind === 'platform') {
          const sel = l.text === opts.platformRef;
          add(l.text, l.x, l.y, l.z, sel ? 'sx-plat sx-selected' : 'sx-plat', sel ? 95 : used.has(Math.round(levelOfZ(l.z))) ? 70 : 45);
        } else if (l.kind === 'place') add(l.text, l.x, l.y, l.z, 'sx-place', 55);
        else if (l.kind === 'entrance') add(l.text, l.x, l.y, l.z, 'sx-entr', 50);
        else if (l.kind === 'sector') add(l.text, l.x, l.y, l.z, 'sx-sector', 25, { near: 140 });
      }
      for (const p of solid.pins) if (p.name && keep(p.level, p.x, p.y)) add(p.name, p.x, p.y, p.z, 'sx-pin sx-' + p.kind, 15, { near: 110, up: 2.9 });
      const named = new Set<string>();
      for (const sh of solid.shell) {
        if (!sh.name || sh.kind !== 'building' || named.has(sh.name) || !aroundIn(sh.ring)) continue;
        named.add(sh.name);
        let ax = 0, ay = 0;
        for (const [x, y] of sh.ring) { ax += x; ay += y; }
        add(sh.name, ax / sh.ring.length, ay / sh.ring.length, sh.base, 'sx-landmark', 20, { near: 220, up: 1.5 });
      }
      if (route) {
        const pts = route.points;
        add('Start', pts[0][0], pts[0][1], zOf(pts[0][2]), 'sx-start', 100, { up: 3.2 });
        add(endName(), pts.at(-1)![0], pts.at(-1)![1], zOf(pts.at(-1)![2]), 'sx-end', 100, { up: 3.2 });
        for (const q of model.pois || []) {
          if (used.has(Math.round(q.level)) && nearRoute(q.xy[0], q.xy[1]) <= POI_M) {
            add(POI_NAME[q.kind] || q.kind, q.xy[0], q.xy[1], zOf(q.level), 'sx-poi sx-poi-' + q.kind, 40, { near: 160, up: 2.2 });
          }
        }
      }
      for (const tr of trains) trainLabels(tr, add);
    }
    into = stepLabels;
    if (route) {
      const pts = route.points, man = manoeuvre();
      route.steps.forEach((s, i) => {
        if (i === man || !floorChange(s)) return;
        const p = pts[s.from];
        add(`${kindName(s.kind)} ${arrowOf(s)} ${levelExact(s.toLevel)}`, p[0], p[1], zOf(p[2]), 'sx-step sx-chip', 80, { up: 3.0, step: i });
      });
      if (man >= 0) {
        const s = route.steps[man], p = pts[s.from];
        beacon = add(kindName(s.kind), p[0], p[1], zOf(p[2]), 'sx-step sx-on sx-beacon sx-k-' + s.kind, 99, { up: 3.4, step: man, html: beaconHtml(man) });
        beaconRides = man === stepIdx;
      }
    }
    labels = staticLabels.concat(stepLabels).sort((a, b2) => b2.prio - a.prio);
    labelsDirty = false;
  }

  function trainLabels(t: SolidTrain, add: SolidAdd) {
    const tg = new Set(t.input.target), z = zOf(t.layout.level);
    const mid = (c: TrainCar) => [(c.a[0] + c.b[0]) / 2, (c.a[1] + c.b[1]) / 2];
    if (t.layout.kind !== 'train') {
      const title = t.input.title || (t.layout.kind === 'tram' ? 'Tram' : 'Bus'), [x, y] = mid(t.layout.cars[Math.floor(t.layout.cars.length / 2)]);
      add(title, x, y, z, 'sx-coach sx-vehicle', t.input.role === 'board' ? 93 : 91, {
        up: 4.6,
        html: `<b>${escHtml(title)}</b> <em>${t.input.role === 'board' ? 'get on' : 'you arrive'} · approximate</em>`,
      });
      return;
    }
    for (const car of t.layout.cars) {
      const c = car.coach;
      if (!c || c.kind === 'loco' || c.kind === 'luggage' || c.kind === 'other') continue;
      const on = tg.has(car.idx), name = c.kind === 'restaurant' ? 'Restaurant' : c.kind === 'sleeper' ? 'Sleeper' : c.cls === 12 ? '1 | 2' : String(c.cls || '');
      const [x, y] = mid(car);
      const cls = `sx-coach${on ? ' sx-on' + (t.input.role === 'alight' ? ' sx-off' : '') : ''}${c.cls === 1 || c.cls === 12 ? ' sx-c1' : ''}${c.closed ? ' sx-closed' : ''}`;
      add(name, x, y, z, cls, on ? 96 : 34, {
        up: 5.3, near: on ? undefined : 190, html: `<b>${name}</b>${c.closed ? ' <em>closed</em>' : c.declassed ? ' <em>open to all</em>' : ''}`,
      });
    }
    const on = t.layout.cars.filter((c) => tg.has(c.idx));
    if (on.length) {
      const secs = t.input.sector ? [t.input.sector] : [...new Set(on.flatMap((c) => c.coach?.sectors || []))].sort();
      const [x, y] = mid(on[Math.floor((on.length - 1) / 2)]);
      const where = secs[0] ? ` · sector ${secs.length > 1 ? secs[0] + '–' + secs.at(-1) : secs[0]}` : '';
      add(t.input.role === 'board' ? `${t.input.nearest ? 'Nearest door' : 'Get on here'}${where}` : `You get off here${where}`,
        x + t.layout.side[0] * 3, y + t.layout.side[1] * 3, z, 'sx-board' + (t.input.role === 'alight' ? ' sx-off' : ''), 99, { up: 1.4 });
    } else if (!t.input.coaches && t.input.sectors.length) {
      const [x, y] = mid(t.layout.cars[Math.floor(t.layout.cars.length / 2)]), s = t.input.sectors;
      add(`Train stops in sector${s.length > 1 ? 's ' + s[0] + '–' + s.at(-1) : ' ' + s[0]}`, x, y, z, 'sx-coach sx-on', 92, { up: 5.3 });
    }
  }

  const tmp = new THREE.Vector3();
  let occAt = 0, occTimer = 0;
  function wallBetween(ax: number, ay: number, bx: number, by: number, level: number, room: number, wholeSeg = false) {
    const W = wallIndex.get(level);
    if (!W) return false;
    const dx = bx - ax, dy = by - ay, L = Math.hypot(dx, dy);
    if (L < (wholeSeg ? 0.01 : 1)) return false;
    const k = wholeSeg ? 1 : Math.max(0, (L - 0.8) / L), qx = ax + dx * k, qy = ay + dy * k;
    return W.inBox(Math.min(ax, qx), Math.min(ay, qy), Math.max(ax, qx), Math.max(ay, qy), (i) =>
      !((room >= 0 && W.tags[i] === room) || (!wholeSeg && W.tags[i] === KEEP_OFF)) && crosses(ax, ay, qx, qy, ...W.seg(i)));
  }
  function cutHere(p: THREE.Vector3) {
    for (let i = 0; i < CUT.uN.value; i++) {
      if (p.y - 2 > CUT.uSegY.value[i]) {
        const s = CUT.uSeg.value[i];
        if (segDist(p.x, p.z, s.x, s.y, s.z, s.w) < CUT.uSegR.value[i]) return true;
      }
    }
    return false;
  }
  function placeLabels() {
    if (labelsDirty) makeLabels();
    const rider = pov ? null : playing && walker ? walker.position : user.mode === 'route' && user.step === stepIdx && youAt ? youAt : null;
    if (beacon && beaconRides && rider) beacon.pos.copy(rider).setY(rider.y + 3.4);
    const w = viewW, h = viewH, camDist = camera.position.distanceTo(controls.target), shown: Box4[] = [];
    const now = performance.now(), check = pov && now - occAt > 250;
    if (check) occAt = now;
    else if (pov && !occTimer) occTimer = window.setTimeout(() => { occTimer = 0; request(); }, 260);
    const eyeFloor = camera.position.y - EYE, eyeLevel = pov ? levelOfZ(eyeFloor / S) : 0;
    const ex = camera.position.x + cx, ey = -camera.position.z + cy, inCar = !!car?.visible;
    const focused = playing || pov, stepping = stepIdx >= 0;
    const cap = !route ? 12 : focused ? 4 : stepping ? 6 : 8, least = !route ? 0 : focused ? 80 : stepping ? 56 : 41;
    for (const L of labels) {
      let ok = !inCar && L.prio >= least;
      if (pov && L.prio < 99 && (Math.abs(L.z * S - eyeFloor) > 2.8 || camera.position.distanceTo(L.pos) > (L.near ? 45 : 90))) ok = false;
      if (ok) { tmp.copy(L.pos).project(camera); ok = tmp.z < 1 && Math.abs(tmp.x) < 1.05 && Math.abs(tmp.y) < 1.05; }
      if (ok && L.near && camDist > L.near * 2.2 && !pov) ok = false;
      if (ok && check && L.prio < 99) L.behind = wallBetween(ex, ey, L.pos.x + cx, -L.pos.z + cy, eyeLevel, L.room ?? -1);
      if (ok && ((pov && L.behind) || L.z * S > CUT.uCutY.value || (L.prio < 80 && cutHere(L.pos)))) ok = false;
      const x = (tmp.x + 1) / 2 * w, y = (1 - tmp.y) / 2 * h;
      if (ok && (y > h - inset.bottom + 6 || y < inset.top - 4)) ok = false;
      if (ok) {
        const r: Box4 = [x - 60, y - 16, x + 60, y + 4];
        if (shown.length >= cap && L.prio < 99) ok = false;
        else if (shown.some((s) => !(r[2] < s[0] || r[0] > s[2] || r[3] < s[1] || r[1] > s[3]))) ok = L.prio >= 99;
        if (ok) shown.push(r);
      }
      if (ok !== L.vis) { L.vis = ok; L.el.style.display = ok ? '' : 'none'; }
      if (ok) {
        const tf = `translate3d(${x.toFixed(1)}px, ${y.toFixed(1)}px, 0) translate(-50%, -100%)`;
        if (tf !== L.tf) { L.tf = tf; L.el.style.transform = tf; }
      }
    }
  }

  // ---- Render loop, resize & insets
  let pending = false, disposed = false, raf = 0, compiling = true, glowTimer = 0, glowTick = false, viewW = 1, viewH = 1;
  const skyCol = new THREE.Color(), underCol = new THREE.Color(), frustum = new THREE.Frustum(), projScreen = new THREE.Matrix4();
  const GLOW_MS = 70, inset = { top: 0, bottom: 0 };
  const request = () => { if (!pending && !disposed) { pending = true; raf = requestAnimationFrame(render); } };

  function render(now: number) {
    pending = false;
    if (compiling) return;
    const tick = glowTick; glowTick = false;
    anim?.(now);
    if (playing) playFrame(now);
    const moving = pov && playing ? (camera.lookAt(controls.target), false) : controls.update();
    const dist = camera.position.distanceTo(controls.target);
    const near = pov ? 0.15 : clamp(dist / 250, 0.2, 1.5), far = pov ? FOG_FAR + 30 : dist + 2500;
    if (pov && scene.background instanceof THREE.Color && scene.fog instanceof THREE.Fog) {
      scene.background.copy(skyCol).lerp(underCol, clamp((0.8 - (camera.position.y - EYE) / S) / 2.6, 0, 1));
      scene.fog.color.copy(scene.background);
    }
    if (Math.abs(camera.near - near) > 0.05 || Math.abs(camera.far - far) > 200) { camera.near = near; camera.far = far; camera.updateProjectionMatrix(); }
    let glowing = false;
    if (trains.length || ambient.length) {
      camera.updateMatrixWorld();
      frustum.setFromProjectionMatrix(projScreen.multiplyMatrices(camera.projectionMatrix, camera.matrixWorldInverse));
      holoTime.value = now / 1000;
      for (const tr of trains.concat(ambient)) {
        tr.group.visible = CUT.uCutY.value > tr.y + 1;
        glowing = glowing || (tr.group.visible && !stillMotion && document.visibilityState === 'visible' && frustum.intersectsBox(tr.box));
        if (tr.zone) tr.zone.opacity = stillMotion ? 0.85 : 0.55 + 0.35 * (0.5 + 0.5 * Math.sin(now / 380));
      }
    }
    CUT.uEye.value.copy(camera.position);
    CUT.uFocus.value.copy(controls.target);
    CUT.uXR.value = !pov && ((mode.kind === 'step' && stepIdx >= 0) || playing || following) ? XRAY_R : 0;
    CUT.uXY.value = Math.max(controls.target.y, route && stepIdx >= 0 && !following ? stepTop(stepIdx) : -Infinity) + 1.5;
    renderer.render(scene, camera);
    if (!tick || anim || moving || labelsDirty || playing) placeLabels();
    if (anim || moving || playing) request();
    else if (glowing && !glowTimer) glowTimer = window.setTimeout(() => { glowTimer = 0; glowTick = true; request(); }, GLOW_MS);
  }

  const onVisible = () => { if (document.visibilityState === 'visible') request(); };
  const onRestored = () => request();
  document.addEventListener('visibilitychange', onVisible);
  renderer.domElement.addEventListener('webglcontextrestored', onRestored);
  controls.addEventListener('change', request);
  controls.addEventListener('start', () => { manualAt = performance.now(); anim = null; if (isPlaying()) pause(); if (following) follow(false); });

  function applyInsets() {
    const dy = pov ? 0 : Math.round((Math.min(inset.bottom, viewH * 0.7) - Math.min(inset.top, viewH * 0.4)) / 2);
    if (dy) camera.setViewOffset(viewW, viewH, 0, dy, viewW, viewH); else camera.clearViewOffset();
    camera.updateProjectionMatrix();
    request();
  }
  function resize() {
    const w = mount.clientWidth || window.innerWidth, h = mount.clientHeight || window.innerHeight;
    renderer.setSize(w, h, false);
    viewW = w; viewH = h;
    renderer.domElement.style.width = w + 'px'; renderer.domElement.style.height = h + 'px';
    camera.aspect = w / h;
    applyInsets();
  }
  function setInsets(o: { top?: number; bottom?: number }) {
    const top = Math.max(0, o.top ?? inset.top), bottom = Math.max(0, o.bottom ?? inset.bottom);
    if (Math.abs(top - inset.top) < 2 && Math.abs(bottom - inset.bottom) < 2) return;
    inset.top = top; inset.bottom = bottom;
    applyInsets();
    labelsDirty = true;
  }
  const ro = new ResizeObserver(resize); ro.observe(mount);
  const mq = matchMedia('(prefers-color-scheme: dark)');
  const redrawTrains = () => { for (const inp of trains.map((t) => t.input)) drawTrain(inp); syncAmbient(); };
  const onScheme = () => { build(); redrawTrains(); request(); };
  mq.addEventListener('change', onScheme);

  // ---- Pucks & live user position
  function puck(fill: number, ring: number, arrow: number | null) {
    const g = new THREE.Group(), top = (m: THREE.Material) => { m.depthTest = m.depthWrite = false; m.transparent = true; return m; };
    const parts: [THREE.BufferGeometry, THREE.Material][] = [
      [new THREE.CircleGeometry(1.45, 28), top(basic({ color: ring }))],
      [new THREE.CircleGeometry(1.05, 28), top(basic({ color: fill }))],
    ];
    if (arrow != null) {
      parts.unshift([new THREE.BufferGeometry().setAttribute('position', new THREE.Float32BufferAttribute([3.1, 0, 0, 1.2, 0, 1.25, 1.2, 0, -1.25], 3)),
        top(basic({ color: arrow, side: THREE.DoubleSide, opacity: 0.9, forceSinglePass: true }))]);
    }
    parts.forEach(([geo, m], k) => {
      if (geo.type === 'CircleGeometry') geo.rotateX(-Math.PI / 2);
      const o = new THREE.Mesh(geo, m); o.position.y = 0.05 * k; o.renderOrder = 12 + k; g.add(o);
    });
    return g;
  }

  const MANUAL_MS = 20e3, ON_WAY_M = 25, MAX_ACC = 40;
  let user: SolidUserState = { visible: false, follow: false }, you: THREE.Group | null = null, accDisc: THREE.Mesh | null = null, youAt: THREE.Vector3 | null = null;
  let snapPrev: StationRouteSnap | null = null, onWayAt = 0, cand = -1, candN = 0;
  let manualAt = -Infinity, following = false, here: number | null = null, lastFix: SolidUserIn | null = null;
  const tellUser = () => opts.onUser?.(user);

  function setUser(u: SolidUserIn | null | undefined) {
    const now = performance.now();
    lastFix = u || null;
    const hideUser = (state: SolidUserState) => {
      user = state; youAt = null; if (you) you.visible = false; here = playing ? here : null;
      refreshBeacon(); tellUser(); request();
    };
    if (!u || (!u.xy && !u.ll)) { hideUser({ visible: false, follow: following }); return; }
    const xy = u.xy || SR.toLocal(model, u.ll!), acc = Math.max(1, u.accuracy != null && isFinite(u.accuracy) ? u.accuracy : 25);
    const bx = Math.max(b[0] - xy[0], 0, xy[0] - b[2]), by = Math.max(b[1] - xy[1], 0, xy[1] - b[3]);
    if (Math.hypot(bx, by) > 150) { hideUser({ visible: false, outside: true, far: Math.hypot(xy[0] - cx, xy[1] - cy), follow: following }); return; }
    const sn = route && !route.same ? SR.snap(model, route, xy, {
      ...(snapPrev ? { along: snapPrev.along, index: snapPrev.index, t: snapPrev.t, progress: snapPrev.progress } : {}),
      ...(u.levelSure && u.level != null ? { level: u.level } : {}),
    }) : null;
    const sameFloor = !sn || !(u.levelSure && u.level != null) || Math.abs(sn.point[2] - u.level) < 0.6
      || (route!.steps[sn.step]?.kind !== 'walk' && route!.steps[sn.step]?.kind !== 'arrive');
    const onWay = !!sn && sameFloor && acc <= MAX_ACC && sn.dist <= Math.max(10, Math.min(acc, ON_WAY_M));
    const level = u.level ?? (onWay ? sn!.point[2] : user.level ?? (route && stepIdx >= 0 ? route.steps[stepIdx].level : 0));
    if (onWay) { snapPrev = sn; onWayAt = now; if (!playing) here = sn!.along; }
    else if (!playing) here = null;
    if (onWay && !isPlaying() && now - manualAt > MANUAL_MS) {
      const st = sn!.step;
      if (st !== stepIdx) {
        candN = st === cand ? candN + 1 : 1; cand = st;
        if (candN >= 2 || (st > stepIdx && sn!.along - route!.dists[route!.steps[st].from] > 3)) cue(st);
      } else candN = 0;
    }
    user = {
      visible: true, x: xy[0], y: xy[1], level: u.level ?? null, levelProb: u.levelProb ?? null, levelProbs: u.levelProbs || null,
      sure: !!u.levelSure, acc, mode: onWay ? 'route' : 'free', step: onWay ? sn!.step : undefined,
      offRouteSec: onWay || !onWayAt ? 0 : Math.round((now - onWayAt) / 1000), follow: following,
    };
    if (!you) {
      you = puck(0x0a84ff, 0xffffff, 0x0a84ff);
      accDisc = new THREE.Mesh(new THREE.CircleGeometry(1, 40).rotateX(-Math.PI / 2), basic({ color: 0x0a84ff, transparent: true, opacity: 0.13, depthWrite: false }));
      accDisc.renderOrder = 9;
      you.add(accDisc); scene.add(you);
    }
    youAt = V(xy[0], xy[1], zOf(level)).setY(zOf(level) * S + 0.3);
    you.position.copy(youAt); you.visible = true;
    accDisc!.scale.setScalar(Math.min(acc, 60));
    you.children[0].visible = u.heading != null && isFinite(u.heading);
    if (you.children[0].visible) you.rotation.y = Math.PI / 2 - u.heading! * Math.PI / 180;
    if (following) aimYou();
    refreshBeacon(); tellUser(); request();
  }
  function cue(i: number) {
    if (!route) return;
    stepIdx = i; mode = { kind: 'step' }; cand = -1; candN = 0;
    const s = route.steps[i], all = routePoints();
    if (pov) noCut();
    else cutAlong(all.slice(Math.max(0, s.from - 3), Math.min(all.length, s.to + 4)), playing ? PLAY_CUT_R : CUT_R);
    drawActive(); labelsDirty = true; request(); changed();
  }
  function aimYou(fixedDist?: number) {
    if (!youAt) return;
    const off = new THREE.Vector3().subVectors(camera.position, controls.target);
    if (off.length() < 1 || off.y < 5) off.set(-0.45, 0.8, 0.4);
    off.setLength(fixedDist ?? clamp(off.length(), 40, 110));
    flyTo(youAt.clone().add(off), youAt.clone());
  }
  function follow(on: boolean) {
    if (on && pov) setPov(false);
    if (on && isPlaying()) pause();
    following = !!on;
    user = { ...user, follow: following };
    if (following) aimYou();
    tellUser(); request();
  }
  function locate() {
    if (!youAt) return;
    if (pov) setPov(false);
    if (isPlaying()) pause();
    aimYou(80);
  }

  // ---- Play-through & First-person POV
  const PLAY_SPEED = 6, CHASE_D = 80, CHASE_E = 56 * Math.PI / 180, PLAY_CUT_R = 30;
  const CLEAR_M = 0.65, EYE = 1.65, POV_SPEED = 3.5, MAX_PITCH = Math.tan(20 * Math.PI / 180), FOG_FAR = 110;
  const CAR_D = 1.6, CAR_W = 1.4, CAR_H = 2.3, CAR_BACK = 0.3, LIFT_FOV = 64, POV_FOV = 38;
  let playing = false, playT = 0, playLast = 0, playEnd = 0, timeline: PlayPiece[] = [], walker: THREE.Group | null = null;
  let heading = 0, labelTick = 0, stepper = 0, cueNext = false, pov = false, povS = 2.2, stale = false;
  let car: THREE.Group | null = null, carShow: { canvas: HTMLCanvasElement; tex: THREE.CanvasTexture; said: string } | null = null;
  const povDir = new THREE.Vector3(1, 0, 0);
  const isPlaying = () => playing || !!stepper;
  const chasePos = (p: THREE.Vector3, h: number) => new THREE.Vector3(
    p.x - Math.cos(h) * CHASE_D * Math.cos(CHASE_E),
    p.y + CHASE_D * Math.sin(CHASE_E),
    p.z - Math.sin(h) * CHASE_D * Math.cos(CHASE_E),
  );
  const eyeAt = (p: THREE.Vector3) => new THREE.Vector3(p.x, p.y - ROUTE_Y + EYE, p.z);
  const settle = () => { controls.enableDamping = false; controls.update(); controls.enableDamping = true; };

  function buildTimeline() {
    timeline = [];
    if (!route) return;
    let t = 0;
    route.steps.forEach((s, i) => {
      if (s.kind === 'arrive' || s.to <= s.from) return;
      const conn = s.kind !== 'walk';
      const d = pov ? clamp((s.seconds || 0) / POV_SPEED, conn ? 3 : 1.5, conn ? 14 : 30) : clamp((s.seconds || 0) / PLAY_SPEED, conn ? 2.5 : 1.2, conn ? 5 : 9);
      const idx = [s.from], cum = [0];
      for (let k = s.from + 1; k <= s.to; k++) {
        const p = route!.points[k - 1], q = route!.points[k];
        idx.push(k); cum.push(cum.at(-1)! + Math.hypot(q[0] - p[0], q[1] - p[1], zOf(q[2]) - zOf(p[2])));
      }
      timeline.push({ i, t0: t, t1: t + d, idx, cum, conn });
      t += d;
    });
    playEnd = t;
  }
  function poseAt(t: number) {
    const pc = timeline.find((x) => t < x.t1) || timeline.at(-1)!;
    let f = clamp((t - pc.t0) / Math.max(1e-6, pc.t1 - pc.t0), 0, 1);
    if (pc.conn) f = f * f * (3 - 2 * f);
    const L = pc.cum.at(-1)! * f;
    let k = 0;
    while (k + 2 < pc.cum.length && pc.cum[k + 1] < L) k++;
    const seg = pc.cum[k + 1] - pc.cum[k], u = seg > 0 ? clamp((L - pc.cum[k]) / seg, 0, 1) : 1;
    const a = route!.points[pc.idx[k]], q = route!.points[pc.idx[Math.min(k + 1, pc.idx.length - 1)]], lv = a[2] + (q[2] - a[2]) * u;
    const da = route!.dists[pc.idx[k]], db = route!.dists[pc.idx[Math.min(k + 1, pc.idx.length - 1)]];
    const p = V(a[0] + (q[0] - a[0]) * u, a[1] + (q[1] - a[1]) * u, zOf(lv)).setY(zOf(lv) * S + ROUTE_Y);
    return { p, i: pc.i, along: da + (db - da) * u, dir: Math.hypot(q[0] - a[0], q[1] - a[1]) > 0.3 ? Math.atan2(-(q[1] - a[1]), q[0] - a[0]) : null };
  }
  function play() {
    if (!route || route.same || isPlaying()) return;
    manualAt = performance.now();
    if (following) follow(false);
    if (stillMotion) {
      stepper = window.setInterval(() => { if (!route || stepIdx >= route.steps.length - 1) pause(); else if (pov) povJump(stepIdx + 1); else step(stepIdx + 1); }, 3500);
      if (stepIdx < 0 || stepIdx >= route.steps.length - 1) { if (pov) povJump(0); else step(0); } else changed();
      return;
    }
    buildTimeline();
    if (!timeline.length) return;
    const pc = timeline.find((x) => x.i === stepIdx);
    const resumed = playT > 0 && playT < playEnd && !!pc && playT >= pc.t0 && playT < pc.t1;
    if (!resumed) playT = pc ? pc.t0 : 0;
    playing = true; playLast = performance.now(); cueNext = true;
    if (pov) {
      if (resumed) camera.getWorldDirection(povDir); else aimAlong(timeline.find((x) => x.i === poseAt(playT).i)!.idx[0]);
      controls.enabled = false; anim = null; request(); return;
    }
    if (!walker) { walker = puck(ROUTE, ROUTE_CASE, ROUTE_CASE); scene.add(walker); }
    walker.visible = true;
    const p0 = poseAt(playT);
    heading = p0.dir ?? heading;
    flyTo(chasePos(p0.p, heading), p0.p.clone());
    request();
  }
  function pause() {
    if (stepper) { clearInterval(stepper); stepper = 0; }
    controls.enabled = true; liftHide();
    if (!playing) { changed(); return; }
    playing = false;
    if (pov) lookFrom(camera.position.clone());
    changed(); request();
  }
  function playFrame(now: number) {
    const dt = clamp((now - playLast) / 1000, 0, 0.1);
    playLast = now; playT += dt;
    const done = playT >= playEnd;
    if (done) playT = playEnd;
    const pose = poseAt(playT);
    here = pose.along;
    if (pose.dir != null) heading += wrapPi(pose.dir - heading) * Math.min(1, dt * 3.5);
    if (pose.i !== stepIdx || cueNext) { cueNext = false; cue(pose.i); }
    else if (now - labelTick > 400) { labelTick = now; refreshBeacon(); }
    if (pov) {
      povLook(eyeAt(walkPos(pose)), pose.along, pose.dir == null, dt);
      const st = route!.steps[pose.i];
      if (st?.kind === 'elevator') liftShow(st, levelOfZ((pose.p.y - ROUTE_Y) / S)); else liftHide();
      if (car?.visible) car.position.set(camera.position.x, camera.position.y - EYE, camera.position.z);
    } else {
      const wp = walkPos(pose);
      walker!.position.copy(wp).setY(wp.y - ROUTE_Y + 0.3); walker!.rotation.y = -heading;
      if (!anim) { const k = 1 - Math.exp(-dt * 2.5); controls.target.lerp(wp, k); camera.position.lerp(chasePos(wp, heading), k); }
    }
    if (done) {
      playing = false; playT = 0; if (walker) walker.visible = false; here = null;
      if (pov) { liftHide(); controls.enabled = true; alongPlatform(); lookFrom(camera.position.clone()); cue(route!.steps.length - 1); }
      else step(route!.steps.length - 1);
    }
  }

  function setPov(on: boolean) {
    if (on === pov || (on && (!route || route.same))) return;
    halt();
    if (on) {
      pov = true; povS = S; S = 1;
      scene.fog = new THREE.Fog(pal().bg, 16, FOG_FAR);
      Object.assign(controls, { minDistance: 0.01, maxDistance: 1e4, maxPolarAngle: Math.PI * 0.95, minPolarAngle: Math.PI * 0.05, enablePan: false, enableZoom: false });
    } else leavePov();
    build(); redrawTrains(); replayFix(); applyInsets(); labelsDirty = true;
    if (on) { buildTimeline(); povJump(clamp(stepIdx, 0, route!.steps.length - 1)); }
    else if (stepIdx >= 0) step(stepIdx); else whole();
    request();
  }
  function leavePov() {
    if (!pov) return;
    pov = false; S = povS; scene.fog = null; liftHide();
    Object.assign(controls, { minDistance: 15, maxDistance: 1600, maxPolarAngle: Math.PI * 0.49, minPolarAngle: 0, enablePan: true, enableZoom: true, enabled: true });
    settle();
    camera.position.copy(controls.target).add(new THREE.Vector3(-0.45, 0.8, 0.4).setLength(40));
    stale = true;
  }
  function povJump(i: number) {
    if (!route) return;
    const st = route.steps[i], [x, y, l] = ((st.kind === 'walk' || st.kind === 'arrive') && smoothAt(route.dists[st.from])) || route.points[st.from];
    aimAlong(st.from);
    playT = timeline.find((t) => t.i === i)?.t0 ?? 0;
    if (st.kind === 'elevator' && stepper) liftShow(st, Math.round(st.level)); else liftHide();
    lookFrom(eyeAt(V(x, y, zOf(l)).setY(zOf(l) * S + ROUTE_Y)));
    cue(i);
  }
  function aimAlong(k0: number) {
    const [x, y] = route!.points[k0];
    for (let k = k0 + 1; k < route!.points.length; k++) {
      const [x2, y2] = route!.points[k];
      if (Math.hypot(x2 - x, y2 - y) > 1) { povDir.set(x2 - x, 0, -(y2 - y)).normalize(); return; }
    }
    alongPlatform();
  }
  function lookFrom(eye: THREE.Vector3) { settle(); camera.position.copy(eye); controls.target.copy(eye).addScaledVector(povDir, 0.6); anim = null; request(); }
  function povLook(eye: THREE.Vector3, along: number, inLift: boolean, dt: number) {
    const L0 = route!.steps[stepIdx]?.kind !== 'walk' ? 2.5 : 7;
    let a: XYL | null = null;
    if (!inLift) for (const L of L0 > 2.5 ? [L0, 5, 3.5, 2.2] : [L0]) {
      a = smoothAt(along + L) || SR.pointAt(route!, along + L);
      if (!a || Math.round(a[2]) !== levelOfZ((eye.y - EYE) / S) || !wallBetween(eye.x + cx, -eye.z + cy, a[0], a[1], Math.round(a[2]), -1, true)) break;
    }
    if (a) {
      const want = V(a[0], a[1], zOf(a[2])).setY(zOf(a[2]) * S + EYE).sub(eye), h = Math.hypot(want.x, want.z);
      if (h > 0.5) {
        const k = 1 - Math.exp(-dt * 3.5), yaw0 = Math.atan2(povDir.z, povDir.x), pitch0 = Math.asin(clamp(povDir.y, -1, 1));
        const yaw = yaw0 + wrapPi(Math.atan2(want.z, want.x) - yaw0) * k;
        const pitch = pitch0 + (clamp(Math.atan2(want.y, h), -Math.atan(MAX_PITCH), Math.atan(MAX_PITCH)) - pitch0) * k;
        povDir.set(Math.cos(pitch) * Math.cos(yaw), Math.sin(pitch), Math.cos(pitch) * Math.sin(yaw));
      }
    }
    camera.position.copy(eye); controls.target.copy(eye).addScaledVector(povDir, 0.6);
  }
  function alongPlatform() {
    const [x, y, l] = route!.points.at(-1)!, z = zOf(l);
    const tr = trains.find((t) => t.input.role === 'board' && t.input.door);
    if (tr?.input.door) {
      const [ix, iy] = tr.input.door.inside, d = Math.hypot(ix - x, iy - y);
      if (d > 0.5 && d < 40) { povDir.set(ix - x, 0, -(iy - y)).normalize(); return; }
    }
    let best = Infinity, dx = 0, dy = 0;
    for (const t of solid.tracks) {
      if (Math.abs(t.z - z) > 2) continue;
      for (let k = 0; k + 1 < t.line.length; k++) {
        const [ax, ay] = t.line[k], [bx, by] = t.line[k + 1], d = segDist(x, y, ax, ay, bx, by);
        if (d < best) { best = d; dx = bx - ax; dy = by - ay; }
      }
    }
    if (best > 25 || !(dx || dy)) return;
    const along = new THREE.Vector3(dx, 0, -dy).normalize();
    if (along.dot(povDir) < 0) along.negate();
    povDir.copy(along);
  }

  function liftCar(): THREE.Group {
    if (car) return car;
    const g = new THREE.Group();
    const M = {
      steel: lambert({ color: 0xb9bec5, side: THREE.DoubleSide }), door: lambert({ color: 0x9ba2ab, side: THREE.DoubleSide }),
      dark: lambert({ color: 0x2b2e33, side: THREE.DoubleSide }), glass: lambert({ color: 0xcfe6f2, transparent: true, opacity: 0.22, depthWrite: false, side: THREE.DoubleSide }),
      light: basic({ color: 0xfff8e6 }), rail: lambert({ color: 0x8c9198 }),
    };
    const x0 = -CAR_BACK, x1 = CAR_D - CAR_BACK, xm = (x0 + x1) / 2, w = CAR_W / 2, DW = 0.9, DH = 1.95;
    const addBox = (sx: number, sy: number, sz: number, x: number, y: number, z: number, m: keyof typeof M) => {
      const b2 = new THREE.Mesh(new THREE.BoxGeometry(sx, sy, sz), M[m]); b2.position.set(x, y, z); g.add(b2);
    };
    const parts: [number, number, number, number, number, number, keyof typeof M][] = [
      [CAR_D, 0.04, CAR_W, xm, -0.02, 0, 'dark'], [CAR_D, 0.04, CAR_W, xm, CAR_H + 0.02, 0, 'steel'],
      [0.9, 0.01, 0.6, xm, CAR_H - 0.005, 0, 'light'], [0.03, CAR_H, CAR_W, x0, CAR_H / 2, 0, 'steel'],
      [0.05, 0.05, CAR_W - 0.2, x0 + 0.06, 0.92, 0, 'rail'], [0.03, CAR_H - DH, CAR_W, x1, DH + (CAR_H - DH) / 2, 0, 'steel'],
      [0.035, DH, 0.012, x1 - 0.02, DH / 2, 0, 'dark'], [0.03, 0.34, 0.12, x1 - 0.03, 1.15, -(DW / 2 + 0.13), 'dark'],
    ];
    for (const p of parts) addBox(...p);
    for (const sz of [1, -1]) {
      const mirrored: [number, number, number, number, number, number, keyof typeof M][] = [
        [CAR_D, 1.0, 0.03, xm, 0.5, sz * w, 'steel'], [CAR_D, CAR_H - 1.0, 0.02, xm, 1.0 + (CAR_H - 1.0) / 2, sz * w, 'glass'],
        [0.04, CAR_H - 1.0, 0.05, x1 - 0.02, 1.0 + (CAR_H - 1.0) / 2, sz * w, 'steel'], [CAR_D - 0.2, 0.05, 0.05, xm, 0.92, sz * (w - 0.06), 'rail'],
        [0.03, DH, (CAR_W - DW) / 2, x1, DH / 2, sz * (DW / 2 + (CAR_W - DW) / 4), 'steel'],
        [0.025, 1.0, DW / 2 - 0.01, x1 - 0.01, 0.5, sz * DW / 4, 'door'],
        [0.02, DH - 1.25, DW / 2 - 0.12, x1 - 0.01, 1.05 + (DH - 1.25) / 2, sz * DW / 4, 'glass'],
        [0.025, 0.25, DW / 2 - 0.01, x1 - 0.01, DH - 0.125, sz * DW / 4, 'door'],
        [0.025, DH - 1.25, 0.06, x1 - 0.01, 1.05 + (DH - 1.25) / 2, sz * (DW / 2 - 0.03), 'door'],
        [0.025, DH - 1.25, 0.05, x1 - 0.01, 1.05 + (DH - 1.25) / 2, sz * 0.03, 'door'],
      ];
      for (const p of mirrored) addBox(...p);
    }
    const canvas = document.createElement('canvas'); canvas.width = 256; canvas.height = 96;
    const tex = new THREE.CanvasTexture(canvas); tex.colorSpace = THREE.SRGBColorSpace;
    const screen = new THREE.Mesh(new THREE.PlaneGeometry(0.5, 0.19), basic({ map: tex }));
    screen.rotation.y = -Math.PI / 2; screen.position.set(x1 - 0.02, DH + 0.13, 0);
    g.add(screen);
    carShow = { canvas, tex, said: '' }; g.visible = false; scene.add(car = g);
    return g;
  }
  function liftShow(st: StationRouteStep, now: number) {
    const arrow = arrowOf(st) || '↕', lvText = levelTag(now);
    const html = `<div class="sx-lift-car"><span class="sx-lift-arrow">${arrow}</span>`
      + `<span class="sx-lift-now">${escHtml(lvText)}</span>`
      + `<span class="sx-lift-to">Lift to <b>${escHtml(levelName(st.toLevel))}</b></span></div>`;
    if (liftEl.innerHTML !== html) liftEl.innerHTML = html;
    liftEl.hidden = false;
    if (!pov) return;
    const g = liftCar();
    if (!g.visible) {
      g.rotation.set(0, Math.atan2(-povDir.z, povDir.x), 0); g.visible = true;
      povDir.y = 0; povDir.normalize(); camera.fov = LIFT_FOV; camera.updateProjectionMatrix(); labelsDirty = true;
    }
    g.position.set(camera.position.x, camera.position.y - EYE, camera.position.z);
    if (carShow && carShow.said !== arrow + lvText) {
      carShow.said = arrow + lvText;
      const c = carShow.canvas.getContext('2d')!;
      c.fillStyle = '#0d0f12'; c.fillRect(0, 0, 256, 96);
      c.fillStyle = '#ffc928'; c.textBaseline = 'middle'; c.textAlign = 'center'; c.font = '800 58px -apple-system, "Segoe UI", sans-serif';
      c.fillText(arrow, 62, 50); c.fillText(lvText, 168, 50);
      carShow.tex.needsUpdate = true;
    }
  }
  function liftHide() {
    if (!liftEl.hidden) liftEl.hidden = true;
    if (car?.visible) { car.visible = false; camera.fov = POV_FOV; camera.updateProjectionMatrix(); labelsDirty = true; }
  }
  const replayFix = () => { if (lastFix) { const f = lastFix, c = cand, n = candN; setUser(f); cand = c; candN = n; } };

  // ---- View states & reaim
  let mode: SolidMode = { kind: 'whole' }, quiet = false;
  const changed = () => { if (!quiet) opts.onChange?.({ route, step: stepIdx, focusLevel: stepIdx < 0 && mode.kind === 'floor' ? mode.id : null, playing: isPlaying(), pov }); };
  function whole() {
    stepIdx = -1; mode = { kind: 'whole' }; drawActive();
    if (route) { const pts = routePoints(); cutAlong(pts); frame(pts.concat(trainFrame()), { elev: 34, pad: 1.1 }); }
    else { noCut(); overview(); }
    labelsDirty = true; request(); changed();
  }
  function step(i: number) {
    if (!route) return;
    stepIdx = clamp(i, 0, route.steps.length - 1); mode = { kind: 'step' }; drawActive();
    const s = route.steps[stepIdx], all = routePoints(), conn = s.kind !== 'walk' && s.kind !== 'arrive' && s.kind !== 'elevator';
    const pts = conn ? all.slice(s.from, s.to + 1) : all.slice(Math.max(0, s.from - 1), Math.min(all.length, s.to + 2));
    cutAlong(all.slice(Math.max(0, s.from - 3), Math.min(all.length, s.to + 4)));
    frame(pts.length > 1 ? pts : all, { elev: s.kind === 'walk' ? 45 : conn ? 40 : 30, pad: conn ? 0.9 : 1.3 });
    labelsDirty = true; request(); changed();
  }
  function floor(id: number | null) {
    if (id == null) { whole(); return; }
    const lv = levels.find((l) => l.id === id);
    if (!lv) return;
    mode = { kind: 'floor', id }; noCut(); CUT.uCutY.value = lv.z * S + WALL_H + 0.5;
    const pts = solid.slabs.filter((s) => s.level === id).flatMap((s) => s.rings[0].map(([x, y]) => V(x, y, s.z)));
    frame(pts.length ? pts : [V(cx, cy, lv.z)], { elev: 55, yaw: 30, pad: 0.9 });
    stepIdx = -1; drawActive(); labelsDirty = true; request(); changed();
  }
  function overview() {
    const pts = solid.slabs.flatMap((s) => s.rings[0].map(([x, y]) => V(x, y, s.z)));
    if (model.layoutNote) {
      for (const t of solid.tracks) for (const [x, y] of t.line) pts.push(V(x, y, t.z));
      for (const l of solid.labels) pts.push(V(l.x, l.y, l.z));
    }
    frame(pts, { elev: 32, yaw: 30, pad: 0.8 });
  }
  function halt() {
    manualAt = performance.now(); liftHide(); controls.enabled = true;
    if (following) follow(false);
    playing = false; playT = 0;
    if (stepper) { clearInterval(stepper); stepper = 0; }
    if (walker?.visible) { walker.visible = false; here = snapPrev && user.mode === 'route' ? snapPrev.along : null; }
  }
  function reaim(from: SolidEnd, to: SolidEnd, p?: StationRoutePrefs | null) {
    const old = route, oldStep = stepIdx, was = mode, wasPlaying = isPlaying(), atEnd = !!old && oldStep === old.steps.length - 1;
    quiet = true;
    try {
      const at: XYL | null = old && !old.same && oldStep >= 0 ? (playing && here != null ? SR.pointAt(old, here) : old.points[old.steps[oldStep].from]) : null;
      halt(); plan(from, to, p);
      if (!route || route.same) { if (pov) setPov(false); whole(); return route; }
      if (was.kind === 'floor' && !pov) { floor(was.id); return route; }
      if (!at) { if (pov) { buildTimeline(); povJump(0); } else whole(); return route; }
      const R = route;
      let best = { d: Infinity, k: 0, along: 0 };
      for (let k = 0; k + 1 < R.points.length; k++) {
        const a = R.points[k], b2 = R.points[k + 1], t = segT(at[0], at[1], a[0], a[1], b2[0], b2[1]);
        const d = Math.hypot(a[0] + (b2[0] - a[0]) * t - at[0], a[1] + (b2[1] - a[1]) * t - at[1]) + 30 * Math.abs(a[2] + (b2[2] - a[2]) * t - at[2]);
        if (d < best.d) best = { d, k, along: R.dists[k] + (R.dists[k + 1] - R.dists[k]) * t };
      }
      const i = atEnd ? R.steps.length - 1 : Math.max(0, R.steps.findIndex((s) => s.from <= best.k && best.k < s.to));
      buildTimeline();
      if (pov) povJump(i); else step(i);
      const pc = timeline.find((x) => x.i === i), st = R.steps[i], span = R.dists[st.to] - R.dists[st.from];
      if (pc && span > 0 && !atEnd) {
        playT = pc.t0 + (pc.t1 - pc.t0) * clamp((best.along - R.dists[st.from]) / span, 0, 0.999);
        if (pov) { aimAlong(best.k); lookFrom(eyeAt(walkPos(poseAt(playT)))); }
      }
      if (wasPlaying) play();
      return route;
    } finally { quiet = false; changed(); }
  }

  // ---- Idle POV shader prewarm & initial compile
  let warmMats: THREE.Material[] = [], warmGeo: THREE.BufferGeometry | null = null, warmTimer = 0, warmIdle = false;
  const dropLast = () => { kept.mats.forEach((m) => m.dispose()); kept.mats.clear(); };
  function cancelWarm() {
    if (!warmTimer) return;
    const w = window as Window & { cancelIdleCallback?: (id: number) => void };
    if (warmIdle && w.cancelIdleCallback) w.cancelIdleCallback(warmTimer); else clearTimeout(warmTimer);
    warmTimer = 0;
  }
  function prewarm() {
    warmTimer = 0;
    if (disposed) return;
    if (warmMats.length || !route || route.same) { dropLast(); return; }
    const P = pal(), S2 = surfaces(), sc = new THREE.Scene();
    sc.fog = new THREE.Fog(P.bg, 16, FOG_FAR);
    sc.add(new THREE.HemisphereLight(0xffffff, 0xd6d0c6, 2.3), new THREE.DirectionalLight(0xffffff, 0.55));
    const holes: Holes = { holes: Array.from({ length: HOLES }, () => new THREE.Vector4()), r2: new Array(HOLES).fill(0), n: 1, box: new THREE.Vector4() };
    const glass = { color: P.glass, transparent: true, opacity: 0.2, depthWrite: false };
    warmMats = [
      holed(lambert({ color: P.povFloor, map: S2.floor }), holes), holed(ceilingMat(P), holes), ceilingMat(P),
      lambert({ color: P.povWall, map: S2.wall, side: THREE.DoubleSide }),
      lambert({ map: S2.shop.shop.map, emissive: 0xffffff, emissiveMap: S2.shop.shop.glow, side: THREE.DoubleSide }),
      lambert({ color: P.povCeil }), lambert({ color: P.povWall, side: THREE.DoubleSide }),
      lambert({ vertexColors: true, side: THREE.DoubleSide }), lambert({ color: ESC_UP, map: textures.chevron, side: THREE.DoubleSide }),
      lambert({ ...glass, side: THREE.DoubleSide, forceSinglePass: true }), lambert(glass),
      basic({ color: ROUTE, side: THREE.DoubleSide }), basic({ color: ROUTE }),
      lineMat({ color: P.glassEdge, transparent: true, opacity: 0.7 }), holoMaterial(HOLO, S2.floor, !dark()),
    ];
    warmGeo = new THREE.BoxGeometry(0.1, 0.1, 0.1);
    warmGeo.setAttribute('color', new THREE.Float32BufferAttribute(new Array(warmGeo.getAttribute('position').count * 3).fill(1), 3));
    for (const m of warmMats) sc.add(m instanceof THREE.LineBasicMaterial ? new THREE.LineSegments(warmGeo, m) : new THREE.Mesh(warmGeo, m));
    const arrows = new THREE.InstancedMesh(warmGeo, warmMats[11], 1), pins = new THREE.InstancedMesh(warmGeo, warmMats[5], 1);
    pins.setColorAt(0, new THREE.Color(1, 1, 1));
    sc.add(arrows, pins);
    renderer.compile(sc, camera);
    dropLast();
  }
  function prewarmSoon() {
    if (warmMats.length || warmTimer) return;
    const idle = (window as Window & { requestIdleCallback?: (f: () => void, o?: { timeout: number }) => number }).requestIdleCallback;
    warmIdle = !!idle;
    warmTimer = idle ? idle(prewarm, { timeout: 2000 }) : window.setTimeout(prewarm, 1500);
  }

  if (opts.journeyRoute) { route = opts.journeyRoute; routeN++; setFocus(); }
  else if (opts.from && opts.to) plan(opts.from, opts.to, opts.prefs, true);
  build(); resize(); whole();
  renderer.compile(scene, camera);
  const gl = renderer.getContext();
  if (gl.getExtension('KHR_parallel_shader_compile')) {
    const programs = (renderer.info.programs || []) as unknown as { isReady(): boolean }[], until = performance.now() + 2000;
    await new Promise<void>((done) => {
      const check = () => (gl.isContextLost() || performance.now() > until || programs.every((p) => p.isReady()) ? done() : setTimeout(check, 10));
      check();
    });
  }
  compiling = false; request(); prewarmSoon();

  return {
    model, solid, levels,
    get route() { return route; },
    plan(from: SolidEnd, to: SolidEnd, p?: StationRoutePrefs | null, journeyRoute?: StationRouteResult | null) {
      prewarmSoon();
      const wasPov = pov;
      if (pov) {
        const tr = trains.map((t) => t.input);
        leavePov();
        tr.forEach((t) => drawTrain(t));
      }
      halt();
      snapPrev = null;
      plan(from, to, p, false, journeyRoute);
      if (wasPov) replayFix();
      whole();
      return route;
    },
    reaim(from: SolidEnd, to: SolidEnd, p?: StationRoutePrefs | null) {
      prewarmSoon();
      return reaim(from, to, p);
    },
    step(i: number) {
      halt();
      if (pov && route) povJump(clamp(i, 0, route.steps.length - 1));
      else step(i);
    },
    whole() {
      setPov(false);
      halt();
      whole();
    },
    floor(id: number | null) {
      setPov(false);
      halt();
      floor(id);
    },
    next() {
      halt();
      if (pov && route) povJump(Math.min(route.steps.length - 1, stepIdx + 1));
      else step(stepIdx + 1);
    },
    prev() {
      halt();
      if (pov && route) {
        if (stepIdx > 0) povJump(stepIdx - 1);
        else setPov(false);
      } else step(stepIdx - 1);
    },
    pov: (on: boolean) => setPov(!!on),
    get povOn() { return pov; },
    play, pause,
    get playing() { return isPlaying(); },
    setUser,
    get user() { return user; },
    follow, locate,
    showAll(on: boolean) {
      showAll = !!on;
      setFocus();
      build();
      labelsDirty = true;
      if (pov) {
        noCut();
        request();
        return;
      }
      if (mode.kind === 'floor') floor(mode.id);
      else if (stepIdx >= 0) step(stepIdx);
      else whole();
    },
    get focused() { return !!focus; },
    setStretch(s: number) {
      leavePov();
      halt();
      S = s;
      build();
      redrawTrains();
      replayFix();
      if (mode.kind === 'floor') floor(mode.id);
      else if (stepIdx >= 0) step(stepIdx);
      else whole();
    },
    get stretch() { return S; },
    setInsets,
    setTrain: (t: SolidTrainInput): TrainLayout | null => drawTrain(t),
    clearTrain(role?: SolidTrainInput['role']) {
      dropTrain(role);
      if (role) given.delete(role);
      else given.clear();
      syncAmbient();
      labelsDirty = true;
      if (route) drawRoute();
      request();
    },
    sectorWalks: (from: SolidEnd, uic: string, ref: string, names: string[], p?: StationRoutePrefs | null): Record<string, number> =>
      Object.fromEntries(names.map((n) => {
        const r = from ? SR.route(model, from, { stop: { uic, ref, sector: n } }, { ...(p || {}) }) : null;
        return [n, r && !r.incomplete && r.toSectors?.length ? r.seconds : Infinity];
      })),
    reset() {
      halt();
      if (pov && route) povJump(Math.max(0, stepIdx));
      else if (stepIdx >= 0) step(stepIdx);
      else whole();
    },
    dispose() {
      disposed = true;
      playing = false;
      cancelWarm();
      dropLast();
      closing = kept.mats;
      warmMats.forEach((m) => closing!.add(m));
      warmGeo?.dispose();
      clearTimeout(occTimer);
      wallIndex.clear();
      if (stepper) clearInterval(stepper);
      cancelAnimationFrame(raf);
      clearTimeout(glowTimer);
      for (const g of [activeGroup, you, walker, world, routeGroup, car]) if (g) freeGroup(g);
      document.removeEventListener('visibilitychange', onVisible);
      renderer.domElement.removeEventListener('webglcontextrestored', onRestored);
      dropTrain();
      freeTrains(ambient);
      ambient = [];
      textures.chevron.dispose();
      textures.stripe.dispose();
      freeSurfaces();
      carShow?.tex.dispose();
      ro.disconnect();
      mq.removeEventListener('change', onScheme);
      controls.dispose();
      freeScene(scene, closing, renderer);
      mount.removeChild(renderer.domElement);
      mount.removeChild(labelsEl);
      mount.removeChild(liftEl);
      giveBack(kept);
    },
    _look(x: number, y: number, level: number, dist = 40, elev = 35, yaw = 30) {
      const t = V(x, y, zOf(level)), e = elev * Math.PI / 180, a = yaw * Math.PI / 180;
      camera.position.set(t.x - Math.sin(a) * dist * Math.cos(e), t.y + dist * Math.sin(e), t.z + Math.cos(a) * dist * Math.cos(e));
      controls.target.copy(t);
      anim = null;
      request();
    },
    _at(t: number, inPov = true) {
      if (!route || route.same) return null;
      halt();
      if (inPov !== pov) setPov(inPov);
      buildTimeline();
      if (!inPov) {
        if (!walker) {
          walker = puck(ROUTE, ROUTE_CASE, ROUTE_CASE);
          scene.add(walker);
        }
        walker.visible = true;
      }
      playing = true;
      cueNext = true;
      anim = null;
      let now = performance.now();
      playT = Math.max(0, Math.min(playEnd, t) - 2.5);
      playLast = now;
      heading = poseAt(playT).dir ?? heading;
      if (inPov) aimAlong(timeline.find((x) => x.i === poseAt(playT).i)!.idx[0]);
      while (playing && playT < t - 1e-6) {
        now += 50;
        playFrame(now);
      }
      if (playing) {
        playing = false;
        controls.enabled = true;
        if (pov) lookFrom(camera.position.clone());
      }
      changed();
      request();
      return { t: playT, end: playEnd, step: stepIdx };
    },
    _plan: (level: number) => ({
      walls: segList(wallIndex.get(level)),
      rooms: solid.rooms.filter((r) => r.level === level).map((r) => r.ring),
      slabs: solid.slabs.filter((s) => s.level === level).map((s) => s.rings),
      av: av ? av.walls.filter((w) => w.level === level).map((w) => w.line) : [],
      route: route ? route.points.filter((p) => Math.round(p[2]) === level) : [],
      graph: model.graph.edges
        .filter((e) => Math.round(model.graph.nodes[e.a][2]) === level && Math.round(model.graph.nodes[e.b][2]) === level)
        .map((e) => [model.graph.nodes[e.a], model.graph.nodes[e.b]]),
      tunnel: tunnelSides.filter((t) => railLevel(t.z) === level).map((t) => t.line),
      conns: solid.connectors.flatMap((c) => c.kind !== 'elevator' && c.pts.some((p) => levelOfZ(p[2]) === level) ? [{ kind: c.kind, pts: c.pts, width: c.width }] : []),
    }),
    _smooth: () => (smooth ? { along: smooth.along.slice(), x: smooth.x.slice(), y: smooth.y.slice(), l: smooth.l.slice(), walk: smooth.walk.slice() } : null),
    _open: (level: number) => segList(openIdx(level)),
    _three: () => ({ renderer, scene, camera, THREE }),
    _debug: () => ({
      cut: CUT.uN.value,
      labels: labels.filter((l) => l.el.style.display !== 'none').map((l) => l.el.textContent),
      calls: renderer.info.render.calls,
      tris: renderer.info.render.triangles,
      mem: { ...renderer.info.memory },
    }),
  };
}
