import * as THREE from 'three';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import { mergeGeometries } from 'three/addons/utils/BufferGeometryUtils.js';
import {
  StationRoute,
  placeWords,
  type StationRouteEndpoint,
  type StationRoutePrefs,
  type StationRouteResult,
  type StationRouteSnap,
  type StationRouteStep,
} from './station-route.ts';
import {
  DOOR_IN_M,
  NOSE_DOOR_M,
  layoutAtStop,
  layoutTrain,
  type StopPose,
  type TrainCar,
  type TrainLayout,
} from './train-layout.ts';
import type { TrainCoach, TrainCrowd } from './train-formation.ts';
import { lookIs13 } from './shell/look.ts';
import { STATION_COLOURS, neutral, type StationColours } from './station3d-colours.ts';
import { inRing, lineDist, segDist, SegmentGrid, segT } from './geom2d.ts';
const {
  Box3,
  BoxGeometry,
  BufferAttribute,
  BufferGeometry,
  CanvasTexture,
  CircleGeometry,
  Color,
  CurvePath,
  CylinderGeometry,
  DirectionalLight,
  DoubleSide,
  ExtrudeGeometry,
  Float32BufferAttribute,
  Fog,
  Frustum,
  Group,
  HemisphereLight,
  InstancedMesh,
  LineBasicMaterial,
  LineCurve3,
  LineSegments,
  Matrix4,
  Mesh,
  MeshBasicMaterial,
  MeshLambertMaterial,
  PerspectiveCamera,
  PlaneGeometry,
  Quaternion,
  RingGeometry,
  Scene,
  ShaderMaterial,
  Shape,
  ShapeGeometry,
  SphereGeometry,
  Texture,
  Triangle,
  TubeGeometry,
  UniformsLib,
  UniformsUtils,
  Vector2,
  Vector3,
  Vector4,
  WebGLRenderer,
} = THREE;
type Geo = THREE.BufferGeometry;
type Mat = THREE.Material;
type V3 = THREE.Vector3;
type V4 = THREE.Vector4;
type Obj = THREE.Object3D;
type Grp = THREE.Group;
type Tex = THREE.Texture;
const MAX_CUT = 40,
  CUT_R = 14,
  XRAY_R = 9,
  ROUTE_Y = 0.55,
  WALL_H = 2.2,
  KERB_H = 0.22,
  RAIL_H = 1.0,
  SLAB_T = 0.4,
  ROOM_H = 1.6,
  RAD = Math.PI / 180;
const ARROW_M = 9,
  TUBE_R = 0.5,
  THIN_R = 0.24,
  POI_M = 35;
const ARROWHEAD = [0.75, 0.02, 0, -0.45, 0.02, -0.45, -0.2, 0.02, 0, 0.75, 0.02, 0, -0.2, 0.02, 0, -0.45, 0.02, 0.45];
const FLOOR_ARROW = [0.3, 0.02, 0, -0.18, 0.02, -0.2, -0.08, 0.02, 0, 0.3, 0.02, 0, -0.08, 0.02, 0, -0.18, 0.02, 0.2];
const POI_NAME: Record<string, string> = {
  tickets: 'Tickets',
  toilets: 'Toilets',
  info: 'Information',
  'meeting-point': 'Meeting point',
  lockers: 'Lockers',
};
const KIND_NAME: Record<string, string> = {
  escalator: 'Escalator',
  stairs: 'Stairs',
  elevator: 'Lift',
  ramp: 'Ramp',
  walk: 'Walk',
  arrive: 'Arrive',
};
const PROFILES: Record<'dd' | 'loco' | 'tram' | 'sd' | 'bus', [number, number][]> = {
  dd: [
    [-1.4, 0.6],
    [-1.42, 3.35],
    [-1.3, 4.1],
    [-0.9, 4.48],
    [0, 4.6],
    [0.9, 4.48],
    [1.3, 4.1],
    [1.42, 3.35],
    [1.4, 0.6],
  ],
  loco: [
    [-1.48, 0.7],
    [-1.5, 3.0],
    [-1.32, 3.65],
    [-0.8, 3.92],
    [0, 3.98],
    [0.8, 3.92],
    [1.32, 3.65],
    [1.5, 3.0],
    [1.48, 0.7],
  ],
  tram: [
    [-1.15, 0.35],
    [-1.17, 2.95],
    [-1.02, 3.35],
    [-0.5, 3.5],
    [0, 3.52],
    [0.5, 3.5],
    [1.02, 3.35],
    [1.17, 2.95],
    [1.15, 0.35],
  ],
  sd: [
    [-1.3, 0.5],
    [-1.33, 2.95],
    [-1.2, 3.5],
    [-0.62, 3.74],
    [0, 3.78],
    [0.62, 3.74],
    [1.2, 3.5],
    [1.33, 2.95],
    [1.3, 0.5],
  ],
  bus: [
    [-1.27, 0.3],
    [-1.28, 2.75],
    [-1.15, 3.05],
    [0, 3.12],
    [1.15, 3.05],
    [1.28, 2.75],
    [1.27, 0.3],
  ],
};
type SolidPalette = StationColours;
type SolidEnd = StationRouteEndpoint | null | undefined;
type SolidMode = { kind: 'whole' } | { kind: 'step' } | { kind: 'floor'; id: number };
type ShopKind = StationSolidPinKind | 'room';
type SkinKind = 'c1' | 'c2' | 'c12' | 'rest' | 'loco' | 'plain' | 'single' | 'tram' | 'bus';
type Crossing = [ax: number, ay: number, bx: number, by: number, gap: number];
type Box4 = [number, number, number, number];
type Boxed = { ring: XY[]; holes: XY[][]; b: Box4 };
type WallIdx = SegmentGrid;
export interface SolidChange {
  route: StationRouteResult | null;
  step: number;
  focusLevel: number | null;
  playing?: boolean;
  pov?: boolean;
}
export interface SolidUserState {
  visible: boolean;
  outside?: boolean;
  far?: number;
  x?: number;
  y?: number;
  level?: number | null;
  levelProb?: number | null;
  levelProbs?: Record<string, number> | null;
  sure?: boolean;
  acc?: number;
  mode?: 'route' | 'free';
  step?: number;
  offRouteSec?: number;
  follow: boolean;
}
export interface SolidOptions {
  mount: HTMLElement;
  key: string;
  platformRef?: string;
  journeyRoute?: StationRouteResult | null;
  from?: SolidEnd;
  to?: SolidEnd;
  prefs?: StationRoutePrefs | null;
  stretch?: number;
  onChange?: (state: SolidChange) => void;
  onUser?: (state: SolidUserState) => void;
}
export type SolidView = Awaited<ReturnType<typeof open>>;
export interface SolidTrainInput {
  role: 'board' | 'alight';
  kind: 'train' | 'tram' | 'bus';
  ref: string;
  coaches: TrainCoach[] | null;
  sectors: string[];
  target: number[];
  sector?: string | null;
  around?: XY | null;
  maxLen?: number;
  nearest?: boolean;
  crowd: { first: TrainCrowd | null; second: TrainCrowd | null } | null;
  cls: 1 | 2;
  door?: { xy: XY; inside: XY } | null;
  pose?: StopPose | null;
  heading?: number | null;
  title?: string;
  ambient?: boolean;
}
interface SolidDrawn extends Obj {
  geometry?: Geo;
  material?: Mat | Mat[];
}
interface SolidLabelOptions {
  up?: number;
  near?: number;
  step?: number;
  html?: string;
  name?: boolean;
  words?: (string | { name: string })[];
}
interface SolidLabel extends SolidLabelOptions {
  el: HTMLDivElement;
  pos: V3;
  prio: number;
  z: number;
  behind?: boolean;
  vis?: boolean;
  tf?: string;
  room?: number;
}
interface SolidTrain {
  input: SolidTrainInput;
  layout: TrainLayout;
  group: Grp;
  y: number;
  zone: THREE.MeshBasicMaterial | null;
  textures: Tex[];
  box: THREE.Box3;
}
interface Surfaces {
  floor: Tex;
  wall: Tex;
  ceil: Tex;
  ceilGlow: Tex;
  bed: Tex;
  shop: Record<ShopKind, { map: Tex; glow: Tex }>;
}
interface Holes {
  holes: V4[];
  r2: number[];
  n: number;
  box: V4;
}
interface SmoothWay {
  along: number[];
  x: number[];
  y: number[];
  l: number[];
  walk: boolean[];
}
interface PlayPiece {
  i: number;
  t0: number;
  t1: number;
  idx: number[];
  cum: number[];
  conn: boolean;
}
interface SolidUserIn {
  ll?: LngLat;
  xy?: XY;
  level?: number | null;
  accuracy?: number;
  heading?: number | null;
  levelProbs?: Record<string, number>;
  levelProb?: number;
  levelSure?: boolean;
}
const asWritten = (name: string) =>
  Object.assign(document.createElement('span'), { textContent: name, translate: false });
const elDiv = (className: string, hidden = false): HTMLDivElement =>
  Object.assign(document.createElement('div'), { className, ...(hidden ? { hidden } : {}) });
const clamp = (v: number, lo: number, hi: number) => Math.max(lo, Math.min(hi, v));
const wrapPi = (a: number) =>
  ((d) => (d > Math.PI ? d - 2 * Math.PI : d <= -Math.PI ? d + 2 * Math.PI : d))(a % (2 * Math.PI));
const escHtml = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);
const v3 = (x = 0, y = 0, z = 0) => new Vector3(x, y, z),
  v4 = (x = 0, y = 0, z = 0, w = 0) => new Vector4(x, y, z, w);
const sub3 = (a: V3, b: V3) => new Vector3().subVectors(a, b),
  col3 = (c?: THREE.ColorRepresentation) => new Color(c);
const f32 = (a: ArrayLike<number>, n: number) => new Float32BufferAttribute(a, n);
const flatX = <G extends Geo>(g: G) => g.rotateX(-Math.PI / 2),
  yawXZ = (dx: number, dz: number) => Math.atan2(-dz, dx);
const boxOf = (r: XY[]): Box4 =>
  r.reduce<Box4>(
    (b, [x, y]) => [Math.min(b[0], x), Math.min(b[1], y), Math.max(b[2], x), Math.max(b[3], y)],
    [Infinity, Infinity, -Infinity, -Infinity],
  );
const inBox4 = (x: number, y: number, b: Box4) => x >= b[0] && x <= b[2] && y >= b[1] && y <= b[3];
const expandBox4 = (box: V4, x0: number, y0: number, x1: number, y1: number, r: number) =>
  box.set(
    Math.min(box.x, x0 - r, x1 - r),
    Math.min(box.y, y0 - r, y1 - r),
    Math.max(box.z, x0 + r, x1 + r),
    Math.max(box.w, y0 + r, y1 + r),
  );
const sideXZ = (d: V3, w: number) => v3(-d.z, 0, d.x).normalize().multiplyScalar(w),
  isWalk = (k: StationRouteStep['kind']) => k === 'walk' || k === 'arrive';
const crosses = (
  ax: number,
  ay: number,
  bx: number,
  by: number,
  cx2: number,
  cy2: number,
  dx2: number,
  dy2: number,
) => {
  const o = (px: number, py: number, qx: number, qy: number, rx: number, ry: number) =>
    (qx - px) * (ry - py) - (qy - py) * (rx - px);
  return (
    o(cx2, cy2, dx2, dy2, ax, ay) > 0 !== o(cx2, cy2, dx2, dy2, bx, by) > 0 &&
    o(ax, ay, bx, by, cx2, cy2) > 0 !== o(ax, ay, bx, by, dx2, dy2) > 0
  );
};
const lambert = (p: THREE.MeshLambertMaterialParameters) => new MeshLambertMaterial(p),
  basic = (p: THREE.MeshBasicMaterialParameters) => new MeshBasicMaterial(p);
const lineMat = (p: THREE.LineBasicMaterialParameters) => new LineBasicMaterial(p);
const decal = <M extends Mat>(m: M, f = -2): M =>
  Object.assign(m, { polygonOffset: true, polygonOffsetFactor: f, polygonOffsetUnits: f });
const matsOf = (x: SolidDrawn) => (x.material ? (Array.isArray(x.material) ? x.material : [x.material]) : []);
const h2 = (ax: number, ay: number, bx: number, by: number) => Math.hypot(bx - ax, by - ay),
  hXZ = (a: V3, b: V3) => Math.hypot(b.x - a.x, b.z - a.z);
const inSegBox = (W: WallIdx, ax: number, ay: number, bx: number, by: number, fn: (i: number) => boolean | void) =>
  W.inBox(Math.min(ax, bx), Math.min(ay, by), Math.max(ax, bx), Math.max(ay, by), fn);
const disposeAll = (xs: Iterable<{ dispose(): void } | null | undefined>) => {
  for (const x of xs) x?.dispose();
};
const merged = (gs: Geo[]) => {
  const g = mergeGeometries(gs, false);
  disposeAll(gs);
  return g;
};
const mergePlain = (gs: Geo[]) =>
  merged(
    gs.map((x) => {
      const y = x.index ? x.toNonIndexed() : x;
      if (y !== x) x.dispose();
      y.deleteAttribute('uv');
      return y;
    }),
  );
const rnd = (seed: number) => () => (seed = (seed * 16807) % 2147483647) / 2147483647,
  ringLoop = (r: XY[]) => r.concat([r[0]]);
const pushMap = <K, V>(m: Map<K, V[]>, k: K, v: V) => (m.get(k) || m.set(k, []).get(k)!).push(v);
const bufGeo = (pos: number[], uv?: number[], idx?: number[], normals = true) => {
  const g = new BufferGeometry().setAttribute('position', f32(pos, 3));
  if (uv) g.setAttribute('uv', f32(uv, 2));
  if (idx) g.setIndex(idx);
  return normals ? (g.computeVertexNormals(), g) : g;
};
const fillColor = (g: Geo, c: THREE.Color) =>
  g.setAttribute(
    'color',
    new BufferAttribute(
      Float32Array.from({ length: g.getAttribute('position').count * 3 }, (_, i) => [c.r, c.g, c.b][i % 3]),
      3,
    ),
  );
const addObj = <T extends Obj>(p: Obj, o: T, order?: number) => {
  if (order != null) o.renderOrder = order;
  p.add(o);
  return o;
};
const addMesh = (p: Obj, g: Geo, m: Mat, order?: number) => addObj(p, new Mesh(g, m), order);
const addSegs = (p: Obj, g: Geo, m: Mat, order?: number) => addObj(p, new LineSegments(g, m), order);
// Numeric-keyed EdgesGeometry equivalent (avoids per-vertex string allocation).
const _tri = new Triangle(),
  _nrm = v3(),
  _e0 = v3(),
  _e1 = v3();
function edgesOf(geometry: Geo, thresholdAngle = 1): Geo {
  const dotMax = Math.cos(thresholdAngle * RAD),
    index = geometry.getIndex(),
    pos = geometry.getAttribute('position');
  const count = index ? index.count : pos.count,
    M = 2 ** 26,
    near = new Map<number, Map<number, number>>(),
    far = new Map<string, number>();
  let n = 0;
  const vid = (v: V3) => {
    const x = Math.round(v.x * 1e4),
      y = Math.round(v.y * 1e4),
      z = Math.round(v.z * 1e4);
    if (Math.abs(x) < 2 ** 25 && Math.abs(y) < 2 ** 25) {
      const zs = near.get(x * M + y) || near.set(x * M + y, new Map()).get(x * M + y)!;
      return zs.get(z) ?? zs.set(z, n++).get(z)!;
    }
    return far.get(`${x},${y},${z}`) ?? far.set(`${x},${y},${z}`, n++).get(`${x},${y},${z}`)!;
  };
  const edges = new Map<number, [number, number, number, number, number] | null>(),
    out: number[] = [],
    ix = [0, 0, 0],
    vs = [_tri.a, _tri.b, _tri.c],
    h = [0, 0, 0];
  for (let i = 0; i < count; i += 3) {
    for (let j = 0; j < 3; j++) vs[j].fromBufferAttribute(pos, (ix[j] = index ? index.getX(i + j) : i + j));
    _tri.getNormal(_nrm);
    for (let j = 0; j < 3; j++) h[j] = vid(vs[j]);
    if (h[0] === h[1] || h[1] === h[2] || h[2] === h[0]) continue;
    for (let j = 0; j < 3; j++) {
      const jn = (j + 1) % 3,
        key = h[j] * M + h[jn],
        rev = h[jn] * M + h[j],
        other = edges.get(rev);
      if (other) {
        if (_nrm.x * other[2] + _nrm.y * other[3] + _nrm.z * other[4] <= dotMax)
          out.push(vs[j].x, vs[j].y, vs[j].z, vs[jn].x, vs[jn].y, vs[jn].z);
        edges.set(rev, null);
      } else if (!edges.has(key)) edges.set(key, [ix[j], ix[jn], _nrm.x, _nrm.y, _nrm.z]);
    }
  }
  for (const e of edges.values())
    if (e) {
      _e0.fromBufferAttribute(pos, e[0]);
      _e1.fromBufferAttribute(pos, e[1]);
      out.push(_e0.x, _e0.y, _e0.z, _e1.x, _e1.y, _e1.z);
    }
  return bufGeo(out, undefined, undefined, false);
}
// Shared WebGL renderer pool (keeps compiled shader programs across reopens).
type Kept = { renderer: THREE.WebGLRenderer; mats: Set<Mat> };
let spare: Kept | null = null;
const wasLost = new WeakSet<THREE.WebGLRenderer>(),
  noCompile = () => {},
  noKey = () => '';
const collectDispose = (o: Obj, mats: Set<Mat>) =>
  o.traverse((x: SolidDrawn) => {
    if (x instanceof InstancedMesh) x.dispose();
    x.geometry?.dispose();
    matsOf(x).forEach((m) => mats.add(m));
  });
function letGo({ renderer, mats }: Kept) {
  disposeAll(mats);
  renderer.dispose();
  if (!renderer.getContext().isContextLost()) renderer.forceContextLoss();
}
function takeRenderer(): Kept {
  const k = spare;
  spare = null;
  if (k && !wasLost.has(k.renderer) && !k.renderer.getContext().isContextLost()) return k;
  if (k) letGo(k);
  const renderer = new WebGLRenderer({ antialias: true, alpha: false, powerPreference: 'high-performance' });
  renderer.domElement.addEventListener('webglcontextlost', () => wasLost.add(renderer));
  return { renderer, mats: new Set() };
}
function freeScene(scene: THREE.Scene, mats: Set<Mat>, renderer: THREE.WebGLRenderer) {
  collectDispose(scene, mats);
  const clearTex = (us?: Record<string, { value: unknown }>, dispose = false) => {
    if (us)
      for (const u of Object.values(us))
        if (u?.value instanceof Texture) {
          if (dispose) u.value.dispose();
          u.value = null;
        }
  };
  for (const m of mats) {
    const props = m as unknown as Record<string, unknown>;
    for (const k of Object.keys(props))
      if (props[k] instanceof Texture) {
        (props[k] as Tex).dispose();
        props[k] = null;
      }
    if (m instanceof ShaderMaterial) clearTex(m.uniforms, true);
    clearTex((renderer.properties.get(m) as { uniforms?: Record<string, { value: unknown }> }).uniforms);
    Object.assign(m, { onBeforeCompile: noCompile, customProgramCacheKey: noKey, userData: {} });
  }
}
export async function open(opts: SolidOptions) {
  const { mount, key } = opts,
    model0 = window.STATION3D?.[key],
    solid0 = window.STATION3D_SOLID?.[key];
  if (!model0 || !solid0) throw new Error('no model for ' + key);
  const model = model0,
    solid = solid0,
    av = solid.av || null,
    SR = StationRoute,
    b = model.bbox,
    cx = (b[0] + b[2]) / 2,
    cy = (b[1] + b[3]) / 2;
  let S = opts.stretch || 2.2;
  const dark = () =>
    document.documentElement.dataset.theme === 'dark' ||
    (!document.documentElement.dataset.theme && matchMedia('(prefers-color-scheme: dark)').matches);
  const look13 = lookIs13(),
    colours = STATION_COLOURS[look13 ? 'new' : 'old'],
    pal = (): SolidPalette => (dark() ? colours.dark : colours.light);
  const levels = solid.levels.slice().sort((a, b2) => a.id - b2.id),
    levelById = new Map(levels.map((l) => [l.id, l])),
    zOf = (level: number) => SR.z(model, level);
  const levelOfZ = (z: number) =>
    levels.reduce((best, l) => (Math.abs(l.z - z) < Math.abs(best.z - z) ? l : best), levels[0]).id;
  const bedDepth = (level: number) => solid.trackBedDepths?.[level] ?? 1.1,
    bedLevels = new Map(levels.map((l) => [Math.round((l.z - bedDepth(l.id)) * 100), l.id]));
  const railLevel = (z: number) => bedLevels.get(Math.round(z * 100)) ?? levelOfZ(z + 1.1);
  const trackLevel = (t: StationSolidTrack) => (t.kind === 'tram' ? levelOfZ(t.z) : railLevel(t.z));
  const V = (x: number, y: number, z: number, lift = 0) => v3(x - cx, z * S + lift, -(y - cy));
  const dropGroup = (g: Grp | null): null => {
    if (g) {
      scene.remove(g);
      freeGroup(g);
    }
    return null;
  };
  const later = (ms: number, fn: () => void) =>
    window.setTimeout(() => {
      fn();
      request();
    }, ms);
  // Three.js scene setup & shader patches
  const kept = takeRenderer(),
    renderer = kept.renderer;
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 1.5));
  mount.appendChild(renderer.domElement);
  const scene = new Scene(),
    camera = new PerspectiveCamera(38, 1, 1, 6000);
  const controls = Object.assign(new OrbitControls(camera, renderer.domElement), {
    enableDamping: true,
    maxPolarAngle: Math.PI * 0.49,
    minDistance: 15,
    maxDistance: 1600,
  });
  const hemi = new HemisphereLight(0xffffff, pal().hemi, 2.2),
    sun = new DirectionalLight(0xffffff, 1.4);
  sun.position.set(-300, 600, 400);
  scene.add(hemi, sun);
  const labelsEl = elDiv('sx-labels'),
    liftEl = elDiv('sx-lift', true);
  mount.append(labelsEl, liftEl);
  const CUT = {
    uSeg: { value: Array.from({ length: MAX_CUT }, () => v4()) },
    uSegY: { value: new Float32Array(MAX_CUT) },
    uSegR: { value: new Float32Array(MAX_CUT) },
    uN: { value: 0 },
    uCutY: { value: 1e6 },
    uCutBox: { value: v4() },
    uCutMinY: { value: 1e6 },
    uEye: { value: v3() },
    uFocus: { value: v3() },
    uXR: { value: 0 },
    uXY: { value: 0 },
  };
  function patchShader<M extends Mat>(
    mat: M,
    cacheKey: string,
    uniforms: Record<string, THREE.IUniform>,
    vHead: string,
    vBody: string,
    fHead: string,
    fBody: string,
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
  const cutaway = <M extends Mat>(mat: M, base = false) =>
    pov
      ? mat
      : patchShader(
          mat,
          base ? 'sx-cut-base' : 'sx-cut',
          CUT,
          `\nvarying float vCY;${base ? '\nattribute float aBase;' : ''}`,
          `#ifdef USE_INSTANCING\nvWP=(modelMatrix*instanceMatrix*vec4(transformed,1.0)).xyz;\n#else\n` +
            `vWP=(modelMatrix*vec4(transformed,1.0)).xyz;\n#endif\nvCY=${base ? 'aBase+0.05' : 'vWP.y'};`,
          ` varying float vCY; uniform vec4 uSeg[${MAX_CUT}]; uniform float uSegY[${MAX_CUT}]; uniform float uSegR[${MAX_CUT}];` +
            ' uniform int uN; uniform float uCutY; uniform vec3 uEye; uniform vec3 uFocus; uniform float uXR; uniform float uXY; uniform vec4 uCutBox; uniform float uCutMinY;',
          'if (vCY > uCutY) discard;\n' +
            'if (uXR > 0.0 && vCY > uXY) { vec3 r = uEye - uFocus; float L = length(r); vec3 d = r / max(L, 1e-3); float s = dot(vWP - uFocus, d);' +
            ' if (s > 0.0 && s < L && length(vWP - uFocus - d * s) < uXR) discard; }\n' +
            `if (vCY > uCutMinY && vWP.x > uCutBox.x && vWP.z > uCutBox.y && vWP.x < uCutBox.z && vWP.z < uCutBox.w) for (int i = 0; i < ${MAX_CUT}; i++) {` +
            ' if (i >= uN) break; if (vCY > uSegY[i]) { vec2 a = uSeg[i].xy, ab = uSeg[i].zw - a, p = vWP.xz;' +
            ' if (length(p - a - ab * clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-4), 0.0, 1.0)) < uSegR[i]) discard; } }',
        );
  const holed = <M extends Mat>(mat: M, h: Holes): M =>
    !h.n
      ? mat
      : patchShader(
          mat,
          'sx-holes',
          { uHole: { value: h.holes }, uHoleR2: { value: h.r2 }, uHoleN: { value: h.n }, uHoleBox: { value: h.box } },
          '',
          'vWP = (modelMatrix * vec4(transformed, 1.0)).xyz;',
          ` uniform vec4 uHole[${HOLES}]; uniform float uHoleR2[${HOLES}]; uniform int uHoleN; uniform vec4 uHoleBox;`,
          `vec2 p = vWP.xz;\nif (p.x > uHoleBox.x && p.y > uHoleBox.y && p.x < uHoleBox.z && p.y < uHoleBox.w) for (int i = 0; i < ${HOLES}; i++) {` +
            ' if (i >= uHoleN) break; vec2 a = uHole[i].xy, ab = uHole[i].zw - a, d = p - a - ab * clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-4), 0.0, 1.0);' +
            ' if (dot(d, d) < uHoleR2[i]) discard; }',
        );
  const levelColour = (id: number, P: SolidPalette) => {
    const i = levels.findIndex((l) => l.id === id),
      top = levels.findIndex((l) => l.id === 0);
    return col3(P.top).lerp(
      col3(P.deep),
      Math.min(1, top < 0 ? i / Math.max(1, levels.length - 1) : Math.max(0, (top - i) / Math.max(1, top))),
    );
  };
  // Geometry & procedural canvas textures
  const makeShape = (ring: XY[], holes: XY[][] = []) => {
    const pts = (r: XY[]) => r.map(([x, y]) => new Vector2(x - cx, y - cy)),
      sh = new Shape(pts(ring));
    holes.forEach((h) => sh.holes.push(new THREE.Path(pts(h))));
    return sh;
  };
  const prism = (ring: XY[], y0: number, depth: number, holes: XY[][] = []) =>
    flatX(new ExtrudeGeometry(makeShape(ring, holes), { depth, bevelEnabled: false, curveSegments: 1 })).translate(
      0,
      y0,
      0,
    );
  const flatShape = (ring: XY[], y0: number, holes: XY[][] = []) =>
    flatX(new ShapeGeometry(makeShape(ring, holes))).translate(0, y0, 0);
  function strip(lines: { line: XY[]; z: number }[], h: number, lift = 0, uvLen = 1) {
    const pos: number[] = [],
      uv: number[] = [];
    for (const { line, z } of lines)
      for (let i = 0, run = 0; i + 1 < line.length; i++) {
        const a = V(line[i][0], line[i][1], z),
          c = V(line[i + 1][0], line[i + 1][1], z),
          y0 = z * S + lift,
          y1 = y0 + h;
        const u0 = run / uvLen,
          u1 = (run += Math.hypot(c.x - a.x, c.z - a.z)) / uvLen;
        pos.push(a.x, y0, a.z, c.x, y0, c.z, c.x, y1, c.z, a.x, y0, a.z, c.x, y1, c.z, a.x, y1, a.z);
        uv.push(u0, 0, u1, 0, u1, 1, u0, 0, u1, 1, u0, 1);
      }
    return bufGeo(pos, uv);
  }
  function band(p0: V3, p1: V3, w: number, lift: number, uvLen = 1) {
    const d = sub3(p1, p0),
      side = sideXZ(d, w / 2),
      L = d.length() / uvLen;
    const vs = [p0.clone().add(side), p0.clone().sub(side), p1.clone().sub(side), p1.clone().add(side)];
    vs.forEach((v) => (v.y += lift));
    return bufGeo(
      [vs[0], vs[2], vs[1], vs[0], vs[3], vs[2]].flatMap((v) => [v.x, v.y, v.z]),
      [0, 0, 1, L, 1, 0, 0, 0, 0, L, 1, L],
    );
  }
  function canvasTex(
    w: number,
    h: number,
    draw: (g: CanvasRenderingContext2D) => void,
    aniso = Math.min(8, renderer.capabilities.getMaxAnisotropy()),
    rep?: number,
  ) {
    const c = Object.assign(document.createElement('canvas'), { width: w, height: h }),
      t = new CanvasTexture(c);
    draw(c.getContext('2d')!);
    Object.assign(t, {
      wrapS: THREE.RepeatWrapping,
      wrapT: THREE.RepeatWrapping,
      colorSpace: THREE.SRGBColorSpace,
      ...(aniso > 1 ? { anisotropy: aniso } : {}),
    });
    if (rep) t.repeat.set(rep, rep);
    return t;
  }
  /** In the new look the drawn surfaces are neutral. */
  const ink = (css: string) => (look13 ? neutral(css) : css);
  const fill = (
    g: CanvasRenderingContext2D,
    style: string | CanvasGradient,
    x: number,
    y: number,
    w: number,
    h: number,
  ) => {
    g.fillStyle = typeof style === 'string' ? ink(style) : style;
    g.fillRect(x, y, w, h);
  };
  const rects = (g: CanvasRenderingContext2D, ops: [string, number, number, number, number][]) =>
    ops.forEach((op) => fill(g, ...op));
  const poly = (g: CanvasRenderingContext2D, pts: [number, number][], fn: 'fill' | 'stroke') => {
    g.beginPath();
    pts.forEach(([x, y]) => g.lineTo(x, y));
    g[fn]();
  };
  const grad = (g: CanvasRenderingContext2D, y0: number, y1: number, c0: string, c1: string, w: number, x = 0) => {
    const gr = g.createLinearGradient(0, y0, 0, y1);
    gr.addColorStop(0, ink(c0));
    gr.addColorStop(1, ink(c1));
    fill(g, gr, x, Math.min(y0, y1), w, Math.abs(y1 - y0));
  };
  let world: Grp | null = null,
    surf: Surfaces | null = null;
  const textures = {
    chevron: canvasTex(
      64,
      64,
      (g) => {
        fill(g, '#d9dde3', 0, 0, 64, 64);
        Object.assign(g, { strokeStyle: '#ffffff', lineWidth: 9, lineCap: 'round', lineJoin: 'round' });
        poly(
          g,
          [
            [12, 42],
            [32, 20],
            [52, 42],
          ],
          'stroke',
        );
      },
      4,
    ),
    stripe: canvasTex(
      16,
      32,
      (g) =>
        rects(g, [
          ['#ffffff', 0, 0, 16, 32],
          ['#8a8378', 0, 0, 16, 6],
        ]),
      1,
    ),
  };
  function surfaces(): Surfaces {
    if (surf) return surf;
    const r = rnd(7),
      Y = (f: number) => 512 - f * 512;
    const grid4 = (g: CanvasRenderingContext2D, col: string) =>
      rects(
        g,
        [0, 1, 2, 3].flatMap((i): [string, number, number, number, number][] => [
          [col, i * 128, 0, 2, 512],
          [col, 0, i * 128, 512, 2],
        ]),
      );
    const floor = canvasTex(
      512,
      512,
      (g) => {
        for (let i = 0; i < 16; i++) {
          const v = 240 + Math.round(r() * 9);
          fill(g, `rgb(${v},${v - 1},${v - 4})`, (i >> 2) * 128, (i & 3) * 128, 128, 128);
        }
        for (let k = 0; k < 2600; k++)
          fill(
            g,
            `rgba(${r() < 0.5 ? '90,86,80' : '255,255,255'},${0.05 + r() * 0.08})`,
            r() * 512,
            r() * 512,
            1 + r() * 2,
            1 + r() * 2,
          );
        grid4(g, 'rgba(120,114,104,0.28)');
      },
      undefined,
      1 / 2.4,
    );
    const wall = canvasTex(128, 512, (g) => {
      fill(g, '#f3f1ed', 0, 0, 128, 512);
      grad(g, 512, 380, 'rgba(40,36,30,0.30)', 'rgba(40,36,30,0)', 128);
      grad(g, 0, 70, 'rgba(40,36,30,0.22)', 'rgba(40,36,30,0)', 128);
      rects(g, [
        ['#7a756d', 0, 494, 128, 18],
        ['rgba(90,84,76,0.35)', 0, 0, 2, 494],
      ]);
    });
    const ceilTex = (glow: boolean) =>
      canvasTex(
        512,
        512,
        (g) => {
          fill(g, glow ? '#000' : '#f4f4f1', 0, 0, 512, 512);
          if (!glow) grid4(g, 'rgba(140,140,135,0.45)');
          else Object.assign(g, { shadowColor: 'rgba(255,240,210,0.9)', shadowBlur: 18 });
          fill(g, glow ? '#fff6e6' : '#fffdf7', 64, 241, 384, 30);
        },
        undefined,
        1 / 2.4,
      );
    const bed = canvasTex(
      256,
      256,
      (g) => {
        fill(g, '#c9c6c0', 0, 0, 256, 256);
        for (let k = 0; k < 900; k++) {
          g.fillStyle = `rgba(60,58,54,${0.04 + r() * 0.08})`;
          g.beginPath();
          g.arc(r() * 256, r() * 256, 1 + r() * 4, 0, 7);
          g.fill();
        }
      },
      undefined,
      1 / 4,
    );
    const fascia: Record<ShopKind, string> = look13
      ? { shop: '#7a7a7a', food: '#7a7a7a', service: '#7a7a7a', toilets: '#7a7a7a', room: '#8c8c8c' }
      : { shop: '#3f4fb8', food: '#b8432f', service: '#1f7a46', toilets: '#6a4fb0', room: '#8c8a85' };
    const makeGlow = (glass: boolean) =>
      canvasTex(256, 512, (g) => {
        fill(g, '#000', 0, 0, 256, 512);
        if (glass) grad(g, Y(0.05), Y(0.72), '#6b5a40', '#3a3226', 248, 8);
        fill(g, '#2a2a2a', 0, Y(0.88), 256, 0.13 * 512);
      });
    const [glassGlow, roomGlow] = [makeGlow(true), makeGlow(false)];
    const shop = Object.fromEntries(
      (Object.keys(fascia) as ShopKind[]).map((k) => [
        k,
        {
          glow: k !== 'room' ? glassGlow : roomGlow,
          map: canvasTex(256, 512, (g) => {
            rects(g, [
              ['#efeeea', 0, 0, 256, 512],
              ['#56524c', 0, Y(0.05), 256, 0.05 * 512],
            ]);
            if (k !== 'room') {
              grad(g, Y(0.05), Y(0.72), '#9fb6c6', '#d9e6ee', 256);
              g.fillStyle = 'rgba(255,255,255,0.28)';
              poly(
                g,
                [
                  [40, Y(0.05)],
                  [110, Y(0.05)],
                  [200, Y(0.72)],
                  [130, Y(0.72)],
                ],
                'fill',
              );
              rects(g, [
                ['#35383d', 0, Y(0.72), 8, 0.67 * 512],
                ['#35383d', 0, Y(0.75), 256, 0.03 * 512],
              ]);
            } else
              rects(g, [
                ['#dedbd5', 6, Y(0.75), 244, 0.7 * 512],
                ['rgba(90,84,76,0.35)', 0, Y(0.75), 2, 0.7 * 512],
              ]);
            rects(g, [
              [fascia[k], 0, Y(0.88), 256, 0.13 * 512],
              ['rgba(255,255,255,0.75)', 0, Y(0.81), 256, 4],
            ]);
            grad(g, 512, Y(0.16), 'rgba(40,36,30,0.28)', 'rgba(40,36,30,0)', 256);
          }),
        },
      ]),
    ) as unknown as Surfaces['shop'];
    return (surf = { floor, wall, ceil: ceilTex(false), ceilGlow: ceilTex(true), bed, shop });
  }
  const freeSurfaces = () => {
    if (!surf) return;
    new Set([
      surf.floor,
      surf.wall,
      surf.ceil,
      surf.ceilGlow,
      surf.bed,
      ...Object.values(surf.shop).flatMap((x) => [x.map, x.glow]),
    ]).forEach((t) => t.dispose());
    surf = null;
  };
  // Focus culling & spatial indexes
  const FOCUS_M = 40,
    AROUND_M = 130,
    ROOM_MAX = 3.4,
    DOOR_M = 1.8,
    TRACK_SLAB = 1.2,
    WCELL = 6,
    KEEP_OFF = -2,
    TRACK_CEIL = 4.1,
    AV_BAND = 1.8,
    HOLES = 64;
  let showAll = false,
    focus: { levels: Set<number>; box: Box4; around: Box4 } | null = null;
  const shared: { outline: THREE.LineBasicMaterial | null } = { outline: null };
  let blocks: number[] = [],
    fronted = new Set<StationSolidPin>(),
    closing: Set<Mat> | null = null,
    trackLevels: Set<number> | null = null;
  let overCache = new Map<number, StationLevel | null>(),
    idxCache = new Map<string, WallIdx>(),
    boxCache = new Map<number, { ring: XY[]; box: Box4 }[]>();
  let wallIndex = new Map<number, WallIdx>(),
    tunnelSides: { line: XY[]; z: number; h: number }[] = [];
  function setFocus() {
    if (showAll || !route || route.same) return void (focus = null);
    const lv = new Set<number>(),
      pts = route.points,
      [x0, y0, x1, y1] = boxOf(pts.map(([x, y]) => [x, y]));
    pts.forEach((p, i) => {
      const l2 = i + 1 < pts.length ? pts[i + 1][2] : p[2];
      for (let k = Math.round(Math.min(p[2], l2)); k <= Math.round(Math.max(p[2], l2)); k++) lv.add(k);
    });
    focus = {
      levels: lv,
      box: [x0 - FOCUS_M, y0 - FOCUS_M, x1 + FOCUS_M, y1 + FOCUS_M],
      around: [x0 - AROUND_M, y0 - AROUND_M, x1 + AROUND_M, y1 + AROUND_M],
    };
  }
  const inBox = (x: number, y: number) => !focus || inBox4(x, y, focus.box),
    onLevel = (level: number) => !focus || focus.levels.has(Math.round(level));
  const lineIn = (line: XY[]) =>
    !focus ||
    line.some(([x, y]) => inBox(x, y)) ||
    (([x0, y0, x1, y1]) => x0 <= focus!.box[2] && x1 >= focus!.box[0] && y0 <= focus!.box[3] && y1 >= focus!.box[1])(
      boxOf(line),
    );
  const keep = (level: number, x: number, y: number) => onLevel(level) && inBox(x, y);
  const aroundIn = (ring: XY[]) => !focus || ring.some(([x, y]) => inBox4(x, y, focus!.around)),
    slabsAt = (lv: number) => solid.slabs.filter((s) => s.level === lv);
  const slabsIn = (lv: number) => solid.slabs.filter((s) => s.level === lv && lineIn(s.rings[0]));
  const tracksIn = () => solid.tracks.filter((t) => !(focus && (!onLevel(trackLevel(t)) || !lineIn(t.line))));
  const slabT = (level: number) =>
    !pov
      ? SLAB_T
      : (trackLevels ||= new Set(solid.tracks.filter((t) => t.kind !== 'tram').map(trackLevel))).has(level)
        ? TRACK_SLAB
        : SLAB_T;
  const segList = (g: WallIdx | undefined) => (g ? Array.from({ length: g.size }, (_, i) => g.seg(i)) : []);
  const indexWalls = (lines: XY[][], owners?: number[]) => {
    const grid = new SegmentGrid(WCELL);
    lines.forEach((l, n) => grid.addLine(l, owners ? owners[n] : -1));
    return grid;
  };
  const cachedIdx = (k: string, mk: () => WallIdx) => idxCache.get(k) ?? idxCache.set(k, mk()).get(k)!;
  const nearIdx = (W: WallIdx, x: number, y: number, r: number) => W.near(x, y, r, (i) => W.dist(i, x, y) < r);
  const crossesIdx = (W: WallIdx, ax: number, ay: number, bx: number, by: number) =>
    inSegBox(W, ax, ay, bx, by, (i) => crosses(ax, ay, bx, by, ...W.seg(i)));
  const nearIdxDist = (W: WallIdx, x: number, y: number, r: number) => {
    let best = r;
    W.near(x, y, r, (i) => {
      best = Math.min(best, W.dist(i, x, y));
    });
    return best;
  };
  const addMerged = (parent: Obj, gs: Geo[], mat: Mat, plain = false) =>
    gs.length ? addMesh(parent, plain ? mergePlain(gs) : merged(gs), mat) : null;
  const addOutlined = (parent: Obj, g: Geo, mat: Mat, angle = 40, line: THREE.LineBasicMaterial = shared.outline!) => {
    addSegs(parent, edgesOf(g, angle), line);
    return addMesh(parent, g, mat);
  };
  const addLines = (parent: Obj, pts: V3[], mat: Mat) => {
    if (pts.length) addSegs(parent, new BufferGeometry().setFromPoints(pts), mat);
  };
  const liftBoxes = (lvZ: number, r: number, rideXY: XY[]) =>
    solid.connectors.flatMap((c) => {
      if (
        c.kind !== 'elevator' ||
        !c.zs.some((z) => Math.abs(z - lvZ) < 0.6) ||
        rideXY.some((q) => h2(q[0], q[1], c.xy[0], c.xy[1]) < 1.5)
      )
        return [];
      const [x, y] = c.xy;
      return [
        [
          [x - r, y - r],
          [x + r, y - r],
          [x + r, y + r],
          [x - r, y + r],
          [x - r, y - r],
        ] as XY[],
      ];
    });
  const tracksOn = (level: number) =>
    cachedIdx('t' + level, () => indexWalls(solid.tracks.filter((t) => trackLevel(t) === level).map((t) => t.line)));
  const edgesOn = (level: number) =>
    cachedIdx('e' + level, () => indexWalls(slabsAt(level).map((s) => ringLoop(s.rings[0]))));
  const onFloor = (level: number, x: number, y: number) =>
    (
      boxCache.get(level) ??
      boxCache
        .set(
          level,
          slabsAt(level).map((s) => ({ ring: s.rings[0], box: boxOf(s.rings[0]) })),
        )
        .get(level)!
    ).some((s) => inBox4(x, y, s.box) && inRing(x, y, s.ring));
  const glassBase = (P: SolidPalette, opacity = 0.2) => ({
    color: P.glass,
    transparent: true,
    opacity,
    depthWrite: false,
  });
  function sampleRuns(
    line: XY[],
    closed: boolean,
    pred: (mx: number, my: number, nx: number, ny: number) => boolean,
    offset = 0,
  ): XY[][] {
    const out: XY[][] = [],
      nSeg = closed ? line.length : line.length - 1;
    let run: XY[] = [];
    const flush = () => {
      if (run.length > 1) out.push(run);
      run = [];
    };
    for (let k = 0; k < nSeg; k++) {
      const [ax, ay] = line[k],
        [bx, by] = line[(k + 1) % line.length],
        L = h2(ax, ay, bx, by);
      if (L < 0.05) continue;
      const nx = -(by - ay) / L,
        ny = (bx - ax) / L,
        n = Math.max(1, Math.ceil(L / 2));
      for (let j = 0; j < n; j++) {
        const f0 = j / n,
          f1 = (j + 1) / n,
          fm = (f0 + f1) / 2;
        if (pred(ax + (bx - ax) * fm, ay + (by - ay) * fm, nx, ny)) {
          if (!run.length) run.push([ax + (bx - ax) * f0 + nx * offset, ay + (by - ay) * f0 + ny * offset]);
          run.push([ax + (bx - ax) * f1 + nx * offset, ay + (by - ay) * f1 + ny * offset]);
        } else flush();
      }
    }
    flush();
    return out;
  }
  const edgeRuns = (level: number, near: (x: number, y: number) => boolean) =>
    slabsIn(level).flatMap((s) => sampleRuns(s.rings[0], true, (x, y) => near(x, y)));
  // Architecture build
  function build() {
    [stale, overCache, idxCache, boxCache] = [false, new Map(), new Map(), new Map()];
    buildN++;
    dropGroup(world);
    world = new Group();
    const P = pal();
    scene.background = col3(P.bg);
    skyCol.set(P.bg);
    underCol.set(P.under);
    if (scene.fog instanceof Fog) scene.fog.color.set(P.bg);
    hemi.groundColor.set(pov ? pal().hemiPov : pal().hemi);
    [hemi.intensity, sun.intensity] = [pov ? 2.3 : 2.2, pov ? 0.55 : 1.4];
    shared.outline?.dispose();
    shared.outline = lineMat({ color: P.outline, transparent: true, opacity: 0.35 });
    const byLevel = new Map<number, Geo[]>();
    for (const s of solid.slabs)
      if (onLevel(s.level) && lineIn(s.rings[0]))
        pushMap(byLevel, s.level, prism(s.rings[0], s.z * S - slabT(s.level), slabT(s.level), s.rings.slice(1)));
    for (const [lv, gs] of byLevel) {
      if (pov) {
        const z = levelById.get(lv)?.z ?? 0;
        addMesh(
          world,
          merged(gs),
          holed(
            lambert({ color: P.povFloor, map: surfaces().floor }),
            connectorHoles(z - slabT(lv) - 2.3, z - 0.05, false, true),
          ),
        ).userData.level = lv;
      } else {
        const g = merged(gs),
          top = levelColour(lv, P),
          side = top.clone().multiplyScalar(0.62),
          nrm = g.getAttribute('normal'),
          cols = new Float32Array(nrm.count * 3);
        for (let i = 0; i < nrm.count; i++)
          cols.set(((c) => [c.r, c.g, c.b])(Math.abs(nrm.getY(i)) > 0.5 ? top : side), i * 3);
        g.setAttribute('color', new BufferAttribute(cols, 3));
        addOutlined(world, g, cutaway(lambert({ vertexColors: true }))).userData.level = lv;
      }
    }
    const wallLines = (k: StationSolidWall['kind']) =>
      solid.walls.filter((w) => w.kind === k && onLevel(w.level) && lineIn(w.line));
    blocks = pov
      ? solid.rooms
          .map((r, i) => (onLevel(r.level) && lineIn(r.ring) && !routeThrough(r) ? i : -1))
          .filter((i) => i >= 0)
      : [];
    if (!pov) {
      wallIndex.clear();
      addMesh(world, strip(wallLines('wall'), WALL_H), cutaway(lambert({ color: P.wall, side: DoubleSide })));
      addMesh(world, strip(wallLines('edge'), KERB_H), cutaway(lambert({ color: P.kerb, side: DoubleSide })));
    } else enclose(P, wallLines);
    addMesh(world, strip(wallLines('rail'), RAIL_H), cutaway(lambert({ ...glassBase(P, 0.32), side: DoubleSide })));
    if (pov) shopFronts(P);
    else {
      const roomGs = solid.rooms
        .filter((r) => onLevel(r.level) && lineIn(r.ring))
        .map((r) =>
          fillColor(
            prism(r.ring, r.z * S + 0.02, Math.min(r.height, ROOM_H)),
            col3(P.room).lerp(col3(r.kind === 'room' ? P.room : P.pins[r.kind]), 0.22),
          ),
        );
      if (roomGs.length) addOutlined(world, merged(roomGs), cutaway(lambert({ vertexColors: true })));
    }
    if (pov) povTracks(P);
    else {
      const bedGs: Geo[] = [],
        railPts: V3[] = [];
      for (const t of tracksIn()) {
        const tram = t.kind === 'tram',
          lift = tram ? 0.04 : 0.15;
        for (let i = 0; i + 1 < t.line.length; i++) {
          const p0 = V(t.line[i][0], t.line[i][1], t.z),
            p1 = V(t.line[i + 1][0], t.line[i + 1][1], t.z),
            side = sideXZ(sub3(p1, p0), tram ? 0.5 : 0.72);
          if (!tram) bedGs.push(band(p0, p1, 3.0, 0));
          for (const sgn of [1, -1])
            railPts.push(
              p0
                .clone()
                .addScaledVector(side, sgn)
                .setY(p0.y + lift),
              p1
                .clone()
                .addScaledVector(side, sgn)
                .setY(p1.y + lift),
            );
        }
      }
      addMerged(world, bedGs, cutaway(lambert({ color: P.track })));
      addLines(world, railPts, cutaway(lineMat({ color: P.rail })));
    }
    buildConnectors(P);
    const pinList = solid.pins.filter(
      (p) => keep(p.level, p.x, p.y) && !(pov && (fronted.has(p) || roomAt(p.x, p.y, p.level) >= 0)),
    );
    if (pinList.length) {
      const pinGeo = merged([
        new CylinderGeometry(0.08, 0.08, 1.6, 4).translate(0, 0.8, 0),
        new SphereGeometry(0.45, 10, 8).translate(0, 1.8, 0),
      ]);
      const pins = new InstancedMesh(pinGeo, cutaway(lambert({ color: 0xffffff })), pinList.length),
        m4 = new Matrix4(),
        col = col3();
      pinList.forEach((p, i) => {
        pins.setMatrixAt(i, m4.makeTranslation(p.x - cx, p.z * S, -(p.y - cy)));
        pins.setColorAt(i, col.set(P.pins[p.kind] || P.pins.shop));
      });
      world.add(pins);
    }
    const fp: V3[] = [];
    for (const sh of pov ? [] : solid.shell)
      if (sh.kind !== 'deck' && aroundIn(sh.ring))
        sh.ring.forEach((a, i) =>
          fp.push(
            V(a[0], a[1], sh.base, 0.08),
            V(sh.ring[(i + 1) % sh.ring.length][0], sh.ring[(i + 1) % sh.ring.length][1], sh.base, 0.08),
          ),
        );
    if (model.layoutNote && solid.shell.length)
      addOutlined(
        world,
        merged(solid.shell.map((sh) => prism(sh.ring, sh.base * S, (sh.top - sh.base) * S, sh.holes))),
        cutaway(lambert({ color: P.room, transparent: true, opacity: 0.34, depthWrite: false })),
      );
    addLines(world, fp, cutaway(lineMat({ color: P.outline, transparent: true, opacity: 0.4, depthWrite: false })));
    singlePass(world);
    scene.add(world);
    if (route) {
      buildSmooth();
      drawRoute();
    }
  }
  const routeThrough = (r: StationSolidRoom) =>
    !!route &&
    route.points.some((p, i) => {
      if (Math.round(p[2]) !== r.level) return false;
      const q = route!.points[i + 1];
      return (
        inRing(p[0], p[1], r.ring) ||
        (!!q &&
          Math.round(q[2]) === r.level &&
          r.ring.some((a, k) =>
            crosses(
              p[0],
              p[1],
              q[0],
              q[1],
              a[0],
              a[1],
              r.ring[(k + 1) % r.ring.length][0],
              r.ring[(k + 1) % r.ring.length][1],
            ),
          ))
      );
    });
  const roomAt = (x: number, y: number, level: number) =>
    blocks.find((i) => solid.rooms[i].level === level && inRing(x, y, solid.rooms[i].ring)) ?? -1;
  // First-person enclosure, ceilings, shops & tracks
  function levelOver(level: number): StationLevel | null {
    if (overCache.has(level)) return overCache.get(level)!;
    const i = levels.findIndex((l) => l.id === level),
      pts: XY[] = [];
    for (const s of slabsIn(level)) {
      const r = s.rings[0],
        [x0, y0, x1, y1] = boxOf(r),
        step = Math.max(4, Math.sqrt(((x1 - x0) * (y1 - y0)) / 60));
      for (let x = x0 + step / 2; x < x1; x += step)
        for (let y = y0 + step / 2; y < y1; y += step) if (inRing(x, y, r)) pts.push([x, y]);
    }
    const found = pts.length
      ? (levels.slice(i + 1).find((upLv) => {
          const up = slabsAt(upLv.id);
          return pts.filter(([x, y]) => up.some((s) => inRing(x, y, s.rings[0]))).length >= Math.max(1, pts.length / 6);
        }) ?? null)
      : null;
    return overCache.set(level, found).get(level)!;
  }
  const roomHeight = (level: number) => {
    const lv = levelById.get(Math.round(level)),
      up = lv ? levelOver(lv.id) : null;
    const room = up && lv ? (up.z - lv.z) * S - slabT(up.id) - 0.05 : ROOM_MAX;
    return Math.min(ROOM_MAX, room > 0.5 ? room : 2.4);
  };
  function crossings(level: number, h: number): Crossing[] {
    const out: Crossing[] = [],
      lv = levelById.get(level);
    if (!lv) return out;
    const z0 = lv.z - 0.5,
      z1 = lv.z + h / S;
    const clip = (ax: number, ay: number, za: number, bx: number, by: number, zb: number, gap: number) => {
      let t0 = 0,
        t1 = 1;
      if (Math.abs(zb - za) > 1e-6) {
        const ta = (z0 - za) / (zb - za),
          tb = (z1 - za) / (zb - za);
        [t0, t1] = [Math.max(0, Math.min(ta, tb)), Math.min(1, Math.max(ta, tb))];
      } else if (za < z0 || za > z1) return;
      if (t1 > t0) out.push([ax + (bx - ax) * t0, ay + (by - ay) * t0, ax + (bx - ax) * t1, ay + (by - ay) * t1, gap]);
    };
    const N = model.graph.nodes;
    for (const e of model.graph.edges)
      if (!e.inferred) {
        const a = N[e.a],
          c = N[e.b];
        if (Math.abs(a[2] - level) <= 1.2 || Math.abs(c[2] - level) <= 1.2 || (a[2] - level) * (c[2] - level) <= 0)
          clip(a[0], a[1], zOf(a[2]), c[0], c[1], zOf(c[2]), DOOR_M);
      }
    if (route)
      for (let k = 0; k + 1 < route.points.length; k++)
        clip(
          route.points[k][0],
          route.points[k][1],
          zOf(route.points[k][2]),
          route.points[k + 1][0],
          route.points[k + 1][1],
          zOf(route.points[k + 1][2]),
          2.2,
        );
    for (const c of solid.connectors)
      if (c.kind !== 'elevator') {
        const gap = Math.max(DOOR_M, (c.width || 1.5) + 0.8);
        for (let k = 0; k + 1 < c.pts.length; k++)
          clip(c.pts[k][0], c.pts[k][1], c.pts[k][2], c.pts[k + 1][0], c.pts[k + 1][1], c.pts[k + 1][2], gap);
      }
    return out;
  }
  function withDoors(lines: XY[][], cross: Crossing[]): XY[][] {
    const grid = new SegmentGrid(8),
      out: XY[][] = [];
    cross.forEach((c) => grid.add(c[0], c[1], c[2], c[3]));
    for (const line of lines)
      for (let s = 0; s + 1 < line.length; s++) {
        const [ax, ay] = line[s],
          [bx, by] = line[s + 1],
          dx = bx - ax,
          dy = by - ay,
          L = Math.hypot(dx, dy);
        if (L < 0.05) continue;
        const cut: [number, number][] = [];
        inSegBox(grid, ax, ay, bx, by, (i) => {
          const [cx0, cy0, cx1, cy1, gap] = cross[i],
            ex = cx1 - cx0,
            ey = cy1 - cy0,
            den = dx * ey - dy * ex,
            el = Math.hypot(ex, ey);
          if (el < 1e-6) return;
          if (Math.abs(den) / (L * el) < 0.17) {
            if (
              Math.min(Math.abs((cx0 - ax) * dy - (cy0 - ay) * dx), Math.abs((cx1 - ax) * dy - (cy1 - ay) * dx)) / L >
              0.4
            )
              return;
            const s0 = ((cx0 - ax) * dx + (cy0 - ay) * dy) / (L * L),
              s1 = ((cx1 - ax) * dx + (cy1 - ay) * dy) / (L * L);
            if (Math.max(s0, s1) >= -0.02 && Math.min(s0, s1) <= 1.02)
              cut.push([Math.min(s0, s1) - 0.5 / L, Math.max(s0, s1) + 0.5 / L]);
            return;
          }
          const t = ((cx0 - ax) * ey - (cy0 - ay) * ex) / den,
            u = ((cx0 - ax) * dy - (cy0 - ay) * dx) / den;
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
        let t0 = 0,
          cutBefore = s === 0;
        const piece = (u0: number, u1: number, cutAfter: boolean) => {
          if (u1 - u0 > 0.02 / L && !((u1 - u0) * L < 1.0 && cutBefore && cutAfter && openGaps.length))
            out.push([
              [ax + dx * u0, ay + dy * u0],
              [ax + dx * u1, ay + dy * u1],
            ]);
        };
        for (const [c0, c1] of openGaps) {
          if (t0 >= 1) break;
          if (c0 > t0) piece(t0, Math.min(c0, 1), true);
          [t0, cutBefore] = [Math.max(t0, c1), true];
        }
        if (t0 < 1) piece(t0, 1, s + 2 === line.length);
      }
    return out.filter((l) => Math.hypot(l[1][0] - l[0][0], l[1][1] - l[0][1]) > 0.05);
  }
  function clearOfWalls(x: number, y: number, level: number, d: number): XY {
    const W = wallIndex.get(Math.round(level));
    if (!W) return [x, y];
    const inside = roomAt(x, y, Math.round(level));
    if (inside >= 0) {
      const r = solid.rooms[inside].ring;
      let best = Infinity,
        bx = x,
        by = y;
      r.forEach((a, k) => {
        const c = r[(k + 1) % r.length],
          t = segT(x, y, a[0], a[1], c[0], c[1]);
        const qx = a[0] + (c[0] - a[0]) * t,
          qy = a[1] + (c[1] - a[1]) * t,
          q = Math.hypot(qx - x, qy - y);
        if (q < best) [best, bx, by] = [q, qx, qy];
      });
      const L = Math.max(best, 1e-4);
      [x, y] = [bx + ((bx - x) / L) * d, by + ((by - y) / L) * d];
    }
    for (let pass = 0; pass < 2; pass++) {
      let px = 0,
        py = 0,
        best = 0;
      W.near(x, y, d, (i) => {
        const [ax, ay, bx, by] = W.seg(i),
          dx = bx - ax,
          dy = by - ay,
          dl = Math.hypot(dx, dy);
        if (dl < 1e-6) return;
        const t = segT(x, y, ax, ay, bx, by);
        let qx = x - ax - dx * t,
          qy = y - ay - dy * t,
          q = Math.hypot(qx, qy);
        if (q < 1e-4) [qx, qy, q] = [-dy / dl, dx / dl, 0];
        else [qx, qy] = [qx / q, qy / q];
        if (q < d && d - q > best) [best, px, py] = [d - q, qx * (d - q), qy * (d - q)];
      });
      if (!px && !py) break;
      [x, y] = [x + px, y + py];
    }
    return [x, y];
  }
  function enclose(P: SolidPalette, wallLines: (k: StationSolidWall['kind']) => StationSolidWall[]) {
    wallIndex = new Map();
    const walls: Geo[] = [],
      rideXY = routeLifts().map((r) => r.xy);
    for (const lv of levels)
      if (onLevel(lv.id)) {
        const lines: XY[][] = wallLines('wall')
          .filter((w) => w.level === lv.id)
          .map((w) => w.line);
        if (lv.id < 0) {
          const measured = (av?.walls || []).filter((w) => w.level === lv.id && lineIn(w.line)).map((w) => w.line),
            mIdx = indexWalls(measured);
          lines.push(
            ...measured,
            ...edgeRuns(lv.id, (x, y) => !(nearIdx(mIdx, x, y, AV_BAND) || nearIdx(tracksOn(lv.id), x, y, 4.5))),
          );
        } else
          lines.push(
            ...wallLines('edge')
              .filter((w) => w.level === lv.id)
              .map((w) => w.line),
          );
        const h = roomHeight(lv.id),
          openWalls = withDoors(lines, crossings(lv.id, h));
        const pillarRings = (av?.pillars || []).filter((p) => p.level === lv.id && lineIn(p.ring)).map((p) => p.ring);
        const keepOff = wallLines('rail')
          .filter((w) => w.level === lv.id)
          .map((w) => w.line)
          .concat(liftBoxes(lv.z, 0.95, rideXY));
        const shops = blocks.filter((i) => solid.rooms[i].level === lv.id);
        wallIndex.set(
          lv.id,
          indexWalls(
            openWalls.concat(
              pillarRings.map(ringLoop),
              keepOff,
              shops.map((i) => ringLoop(solid.rooms[i].ring)),
            ),
            openWalls
              .map(() => -1)
              .concat(
                pillarRings.map(() => -1),
                keepOff.map(() => KEEP_OFF),
                shops,
              ),
          ),
        );
        if (openWalls.length)
          walls.push(
            strip(
              openWalls.map((line) => ({ line, z: lv.z })),
              h,
              0,
              1.2,
            ),
          );
        if (lv.id < 0) ceiling(P, lv, h);
      }
    addMerged(world!, walls, lambert({ color: P.povWall, map: surfaces().wall, side: DoubleSide }));
    if (av) surveyed(P, av);
  }
  function shopFronts(P: SolidPalette) {
    const S2 = surfaces(),
      byKind = new Map<ShopKind, Geo[]>(),
      caps: Geo[] = [];
    for (const i of blocks) {
      const r = solid.rooms[i],
        h = roomHeight(r.level);
      pushMap(byKind, r.kind, strip([{ line: ringLoop(r.ring), z: r.z }], h - 0.02, 0.02, 2.0));
      caps.push(flatShape(r.ring, r.z * S + h));
    }
    fronted = new Set();
    const taken = new Map<string, [number, number][]>();
    for (const p of solid.pins) {
      if (!keep(p.level, p.x, p.y) || roomAt(p.x, p.y, p.level) >= 0) continue;
      const W = wallIndex.get(p.level),
        lv = levelById.get(p.level);
      if (!W || !lv) continue;
      let best = 5,
        bi = -1;
      W.near(p.x, p.y, best, (i) => {
        const d = W.tags[i] === -1 ? W.dist(i, p.x, p.y) : Infinity;
        if (d < best) [best, bi] = [d, i];
      });
      if (bi < 0) continue;
      const [ax, ay, bx, by] = W.seg(bi),
        dx = bx - ax,
        dy = by - ay,
        L = Math.hypot(dx, dy);
      if (L < 1.5) continue;
      const t = clamp(((p.x - ax) * dx + (p.y - ay) * dy) / L, 0, L),
        t0 = Math.max(0, t - 2),
        t1 = Math.min(L, t + 2),
        k = `${ax},${ay},${bx},${by}`;
      if (t1 - t0 < 1.5 || (taken.get(k) || []).some(([u0, u1]) => Math.min(u1, t1) - Math.max(u0, t0) > 0.5)) continue;
      pushMap(taken, k, [t0, t1]);
      const side = Math.sign(dx * (p.y - ay) - dy * (p.x - ax)) || 1,
        nx = (-dy / L) * side * 0.04,
        ny = (dx / L) * side * 0.04;
      const seg: XY[] = [
        [ax + (dx * t0) / L + nx, ay + (dy * t0) / L + ny],
        [ax + (dx * t1) / L + nx, ay + (dy * t1) / L + ny],
      ];
      pushMap(byKind, p.kind, strip([{ line: seg, z: lv.z }], roomHeight(lv.id) - 0.02, 0.02, 2.0));
      fronted.add(p);
    }
    for (const [k, gs] of byKind)
      addMerged(
        world!,
        gs,
        lambert({
          map: S2.shop[k].map,
          emissive: 0xffffff,
          emissiveMap: S2.shop[k].glow,
          emissiveIntensity: 0.9,
          side: DoubleSide,
        }),
      );
    addMerged(world!, caps, lambert({ color: P.povCeil }));
  }
  function povTracks(P: SolidPalette) {
    const S2 = surfaces(),
      beds: number[] = [],
      rails: number[] = [],
      tops: number[] = [],
      sides: { line: XY[]; z: number; h: number }[] = [];
    const flat = (out: number[], ax: number, az: number, bx: number, bz: number, y: number, w: number) => {
      const L = Math.hypot(bx - ax, bz - az),
        sx = ((-(bz - az) / L) * w) / 2,
        sz = (((bx - ax) / L) * w) / 2;
      out.push(
        ax + sx,
        y,
        az + sz,
        bx - sx,
        y,
        bz - sz,
        ax - sx,
        y,
        az - sz,
        ax + sx,
        y,
        az + sz,
        bx + sx,
        y,
        bz + sz,
        bx - sx,
        y,
        bz - sz,
      );
    };
    const flatMesh = (pos: number[], uvWorld: boolean) => {
      const n = pos.length / 3,
        uv = uvWorld
          ? Array.from({ length: n * 2 }, (_, i) => pos[Math.floor(i / 2) * 3 + (i % 2 ? 2 : 0)])
          : undefined;
      return bufGeo(pos, uv, undefined, false).setAttribute(
        'normal',
        f32(
          Array.from({ length: n * 3 }, (_, i) => (i % 3 === 1 ? 1 : 0)),
          3,
        ),
      );
    };
    const ts = tracksIn();
    for (const t of ts) {
      const tram = t.kind === 'tram',
        lvId = trackLevel(t),
        under = lvId < 0 && !tram;
      const railH = tram ? 0.03 : solid.trackBedDepths?.[lvId] != null ? 0.15 : 0.17,
        ceil = zOf(lvId) * S + Math.max(TRACK_CEIL, roomHeight(lvId) + 0.3);
      for (let i = 0; i + 1 < t.line.length; i++) {
        const p0 = V(t.line[i][0], t.line[i][1], t.z),
          p1 = V(t.line[i + 1][0], t.line[i + 1][1], t.z);
        if (p0.distanceTo(p1) < 0.05) continue;
        if (!tram) flat(beds, p0.x, p0.z, p1.x, p1.z, p0.y, under ? 9 : 3.2);
        const side = sideXZ(sub3(p1, p0), tram ? 0.5 : 0.72);
        for (const sgn of [1, -1])
          flat(
            rails,
            p0.x + side.x * sgn,
            p0.z + side.z * sgn,
            p1.x + side.x * sgn,
            p1.z + side.z * sgn,
            p0.y + railH,
            0.08,
          );
        if (under) flat(tops, p0.x, p0.z, p1.x, p1.z, ceil, 9);
      }
      if (!under) continue;
      const isOpen = (x: number, y: number) =>
        onFloor(lvId, x, y) || nearIdx(edgesOn(lvId), x, y, 1.2) || nearIdx(tracksOn(lvId), x, y, 1.8);
      for (const sgn of [1, -1])
        for (const line of sampleRuns(
          t.line,
          false,
          (mx, my, nx, ny) => !isOpen(mx + nx * sgn * 4.6, my + ny * sgn * 4.6),
          4.5 * sgn,
        ))
          sides.push({ line, z: t.z, h: ceil - t.z * S });
    }
    const drops: Geo[] = [],
      lines: Geo[] = [];
    for (const lv of levels)
      if (onLevel(lv.id)) {
        if (lv.id < 0 && ts.some((t) => t.kind !== 'tram' && railLevel(t.z) === lv.id)) {
          const h = roomHeight(lv.id),
            runs = edgeRuns(lv.id, (x, y) => nearIdx(tracksOn(lv.id), x, y, 4.5));
          if (runs.length)
            drops.push(
              strip(
                runs.map((line) => ({ line, z: lv.z })),
                Math.max(TRACK_CEIL, h + 0.3) - h,
                h,
                1.2,
              ),
            );
        }
        if (!solid.tracks.some((t) => t.kind !== 'tram' && railLevel(t.z) === lv.id)) continue;
        for (const run of edgeRuns(lv.id, (x, y) => nearIdx(tracksOn(lv.id), x, y, 3.2)))
          for (let k = 0; k + 1 < run.length; k++) {
            const [ax, ay] = run[k],
              [bx, by] = run[k + 1],
              L = Math.hypot(bx - ax, by - ay);
            if (L < 0.3) continue;
            let nx = -(by - ay) / L,
              ny = (bx - ax) / L;
            const mx = (ax + bx) / 2,
              my = (ay + by) / 2;
            if (!onFloor(lv.id, mx + nx * 1.2, my + ny * 1.2)) [nx, ny] = [-nx, -ny];
            if (onFloor(lv.id, mx + nx * 1.2, my + ny * 1.2))
              lines.push(
                band(V(ax + nx * 1.2, ay + ny * 1.2, lv.z), V(bx + nx * 1.2, by + ny * 1.2, lv.z), 0.1, 0.012),
              );
          }
      }
    if (beds.length) addMesh(world!, flatMesh(beds, true), lambert({ color: P.bed, map: S2.bed, side: DoubleSide }));
    if (rails.length) addMesh(world!, flatMesh(rails, false), lambert({ color: P.steel }));
    if (tops.length) addMesh(world!, flatMesh(tops, true), ceilingMat(P));
    tunnelSides = sides;
    addMerged(
      world!,
      sides.map((sd) => {
        const g = strip([{ line: sd.line, z: sd.z }], sd.h, 0, 1),
          uv = g.getAttribute('uv');
        for (let i = 0; i < uv.count; i++) uv.setY(i, uv.getY(i) * sd.h);
        return g;
      }),
      lambert({ color: P.povWall, map: S2.bed, side: DoubleSide }),
    );
    addMerged(world!, lines, decal(basic({ color: 0xf4f4f0 })));
    addMerged(world!, drops, lambert({ color: P.povWall, side: DoubleSide }));
  }
  function surveyed(P: SolidPalette, a: StationSolidAv) {
    const fills = new Map<number, Geo[]>(),
      pil: Geo[] = [],
      can: Geo[] = [];
    const lvOf = (x: { level: number; ring: XY[] }) =>
      onLevel(x.level) && lineIn(x.ring) ? levelById.get(x.level) : null;
    for (const f of a.fills) ((lv) => lv && pushMap(fills, f.level, prism(f.ring, lv.z * S - SLAB_T, SLAB_T)))(lvOf(f));
    for (const [lv, gs] of fills) addMerged(world!, gs, lambert({ color: levelColour(lv, P) }));
    for (const p of a.pillars)
      ((lv) =>
        lv &&
        pil.push(prism(p.ring, lv.z * S, p.level < 0 ? roomHeight(p.level) : ((p.top ?? lv.z + 4.6) - lv.z) * S)))(
        lvOf(p),
      );
    addMerged(world!, pil, lambert({ color: P.povWall }));
    for (const k of a.canopies) if (onLevel(k.level) && lineIn(k.ring)) can.push(prism(k.ring, k.top * S, 0.3));
    addMerged(world!, can, lambert({ color: P.povCeil }));
  }
  function connectorHoles(z0: number, z1: number, lifts: boolean, trimTop: boolean): Holes {
    const holes: V4[] = [],
      radii: number[] = [];
    const addHole = (x0: number, y0: number, x1: number, y1: number, r: number) => {
      holes.push(v4(x0 - cx, -(y0 - cy), x1 - cx, -(y1 - cy)));
      radii.push(r);
    };
    for (const c of solid.connectors) {
      if (c.kind === 'elevator') {
        if (lifts && Math.min(...c.zs) < z1 && Math.max(...c.zs) > z0 && inBox(c.xy[0], c.xy[1]))
          addHole(c.xy[0], c.xy[1], c.xy[0], c.xy[1], 1.6);
        continue;
      }
      if (!c.pts.some(([x, y]) => inBox(x, y))) continue;
      const r = (c.width || 1.5) / 2 + (trimTop ? 0.35 : 0.6);
      for (let k = 0; k + 1 < c.pts.length; k++) {
        let [x0, y0, za] = c.pts[k],
          [x1, y1, zb] = c.pts[k + 1];
        if (Math.max(za, zb) < z0 || Math.min(za, zb) > z1 || Math.abs(zb - za) < 0.05) continue;
        if (za > zb) [x0, y0, za, x1, y1, zb] = [x1, y1, zb, x0, y0, za];
        const t0 = Math.max(0, (z0 - za) / (zb - za)),
          t1 = Math.min(1, (z1 - za) / (zb - za));
        let ax = x0 + (x1 - x0) * t0,
          ay = y0 + (y1 - y0) * t0,
          bx = x0 + (x1 - x0) * t1,
          by = y0 + (y1 - y0) * t1;
        if (trimTop && zb <= z1 + 0.3) {
          const L = Math.hypot(bx - ax, by - ay);
          if (L <= r) continue;
          [bx, by] = [bx - ((bx - ax) / L) * r, by - ((by - ay) / L) * r];
        }
        addHole(ax, ay, bx, by, r);
      }
    }
    if (holes.length > HOLES && route) {
      const order = holes
        .map((v, i) => [i, nearRoute(v.x + cx, -v.y + cy)] as const)
        .sort((a, b2) => a[1] - b2[1])
        .slice(0, HOLES)
        .map((x) => x[0]);
      holes.splice(0, holes.length, ...order.map((i) => holes[i]));
      radii.splice(0, radii.length, ...order.map((i) => radii[i]));
    }
    const n = Math.min(HOLES, holes.length),
      box = v4(Infinity, Infinity, -Infinity, -Infinity);
    for (let i = 0; i < n; i++) expandBox4(box, holes[i].x, holes[i].y, holes[i].z, holes[i].w, radii[i]);
    const r2 = radii.slice(0, n).map((x) => x * x);
    while (holes.length < HOLES) holes.push(v4());
    while (r2.length < HOLES) r2.push(0);
    return { holes: holes.slice(0, HOLES), r2, n, box };
  }
  const ceilingMat = (P: SolidPalette) =>
    lambert({
      color: P.povCeil,
      map: surfaces().ceil,
      emissive: 0xfff3dc,
      emissiveMap: surfaces().ceilGlow,
      emissiveIntensity: 1.1,
      side: THREE.BackSide,
    });
  function ceiling(P: SolidPalette, lv: StationLevel, h: number) {
    const gs: Geo[] = [],
      above = levelOver(lv.id),
      wells = above ? slabsAt(above.id).flatMap((s) => s.rings.slice(1)) : [];
    const addRing = (ring: XY[]) =>
      gs.push(
        flatShape(
          ring,
          lv.z * S + h,
          wells.filter((w) => w.every(([x, y]) => inRing(x, y, ring))),
        ),
      );
    slabsIn(lv.id).forEach((s) => addRing(s.rings[0]));
    (av?.fills || []).filter((f) => f.level === lv.id && lineIn(f.ring)).forEach((f) => addRing(f.ring));
    if (gs.length)
      addMerged(world!, gs, holed(ceilingMat(P), connectorHoles(lv.z + h / S - 2.4, lv.z + h / S + 0.6, true, false)));
  }
  const freeGroup = (g: Obj) => {
    const mats = new Set<Mat>();
    collectDispose(g, mats);
    mats.forEach((m) => (closing ? closing.add(m) : m.dispose()));
  };
  function onSlab(x: number, y: number, z: number) {
    const lv = levels.find((l) => Math.abs(l.z - z) < 0.3);
    if (!lv) return true;
    const nearRing = (r: XY[]) =>
      r.some((p, i) => segDist(x, y, p[0], p[1], r[(i + 1) % r.length][0], r[(i + 1) % r.length][1]) < 1.0);
    return slabsAt(lv.id).some(
      (sl) =>
        nearRing(sl.rings[0]) ||
        sl.rings.slice(1).some(nearRing) ||
        (inRing(x, y, sl.rings[0]) && !sl.rings.slice(1).some((h) => inRing(x, y, h) && !nearRing(h))),
    );
  }
  const routeLifts = (): { xy: XY; zs: number[] }[] =>
    route
      ? route.steps
          .filter((s) => s.kind === 'elevator')
          .map((s) => {
            const a = route!.points[s.from],
              b2 = route!.points[s.to];
            return { xy: [a[0], a[1]] as XY, zs: [zOf(a[2]), zOf(b2[2])] };
          })
      : [];
  // Connectors (stairs, escalators, ramps, lifts)
  function buildConnectors(P: SolidPalette) {
    const mk = () => [] as Geo[],
      esc = { up: mk(), down: mk(), both: mk() };
    const [glass, slopes, ramps, shaftEdges, rings, ringsOn, glassOn, edgesOn, pads, shafts, bars] = Array.from(
      { length: 11 },
      mk,
    );
    const tCol = col3(P.step),
      rCol = col3(P.riser),
      trussCol = col3(P.truss),
      sCol = rCol.clone().lerp(tCol, 0.35),
      uCol = rCol.clone().multiplyScalar(0.7);
    const solidPos: number[] = [],
      solidCol: number[] = [],
      solidBase: number[] = [],
      rails: V3[] = [],
      railBase: number[] = [];
    let base = 0;
    const based = <G extends Geo>(g: G) =>
      g.setAttribute('aBase', f32(new Float32Array(g.getAttribute('position').count).fill(base), 1));
    const handrail = (a: V3, b2: V3, sz: number) => {
      if (!pov) {
        rails.push(a, b2);
        return void railBase.push(base, base);
      }
      const g = new BoxGeometry(sz, sz, a.distanceTo(b2));
      g.lookAt(sub3(b2, a));
      g.translate((a.x + b2.x) / 2, (a.y + b2.y) / 2, (a.z + b2.z) / 2);
      g.deleteAttribute('uv');
      bars.push(g);
    };
    const quad = (a: V3, b2: V3, c: V3, d: V3, colr: THREE.Color) =>
      [a, b2, c, a, c, d].forEach((v) => {
        solidPos.push(v.x, v.y, v.z);
        solidCol.push(colr.r, colr.g, colr.b);
        solidBase.push(base);
      });
    const lifts = routeLifts();
    for (const c of solid.connectors) {
      if (focus) {
        const pts: [number, number, number][] = c.kind === 'elevator' ? c.zs.map((z) => [c.xy[0], c.xy[1], z]) : c.pts;
        if (!pts.some(([x, y]) => inBox(x, y)) || !pts.some(([, , z]) => onLevel(levelOfZ(z)))) continue;
      }
      if (c.kind === 'elevator') {
        const zs = focus ? c.zs.filter((z) => onLevel(levelOfZ(z))) : c.zs;
        if (!zs.length) continue;
        const lo = Math.min(...zs),
          hi = Math.max(...zs),
          [x, y] = c.xy,
          H = (hi - lo) * S + 2.6;
        const box = new BoxGeometry(2.0, H, 2.0).translate(x - cx, lo * S + H / 2, -(y - cy)),
          mine = lifts.find((l) => Math.hypot(l.xy[0] - x, l.xy[1] - y) < 4);
        (mine ? glassOn : shafts).push(box);
        (mine ? edgesOn : shaftEdges).push(edgesOf(box));
        zs.forEach((z) => {
          const on = !!mine && mine.zs.some((q) => Math.abs(q - z) < 0.3);
          (on ? ringsOn : rings).push(
            flatX(new RingGeometry(1.25, on ? 1.75 : 1.5, 24)).translate(x - cx, z * S + 0.06, -(y - cy)),
          );
        });
        continue;
      }
      const all = c.pts.map(([x, y, z]) => V(x, y, z)),
        totalRise = Math.abs(all.at(-1)!.y - all[0].y) || 1;
      base = Math.min(...all.map((v) => v.y));
      for (const [k, k2] of [
        [0, 1],
        [c.pts.length - 1, c.pts.length - 2],
      ]) {
        const [x, y, z] = c.pts[k],
          out = k2 >= 0 && k2 < c.pts.length && !onSlab(x, y, z) ? sub3(all[k], all[k2]).setY(0) : null;
        if (!out || out.lengthSq() < 1e-4) continue;
        const centre = all[k].clone().addScaledVector(out.normalize(), 1.0);
        pads.push(
          new BoxGeometry(2.0, SLAB_T, Math.min(c.width || 1.5, 2.4) + 0.4)
            .rotateY(yawXZ(out.x, out.z))
            .translate(centre.x, all[k].y - SLAB_T / 2 - 0.02, centre.z),
        );
      }
      for (let si = 0; si + 1 < all.length; si++) {
        const p0 = all[si],
          p1 = all[si + 1];
        if (p0.distanceTo(p1) < 0.05) continue;
        if (Math.abs(p1.y - p0.y) < 0.05 && c.kind !== 'ramp') {
          ramps.push(based(band(p0, p1, Math.min(c.width || 2, 2.4), 0.03)));
          continue;
        }
        if (c.kind === 'escalator') {
          const upEnd = p1.y >= p0.y ? [p0, p1] : [p1, p0],
            [from, to] = c.dir === 'down' ? [upEnd[1], upEnd[0]] : upEnd,
            w = clamp(c.width || 1, 1, 1.2);
          (c.dir === 'up' ? esc.up : c.dir === 'down' ? esc.down : esc.both).push(based(band(from, to, w, 0.12, 1.4)));
          const half = sideXZ(sub3(to, from), w / 2 + 0.12),
            top = (p: V3, sgn: number, up: number) =>
              p
                .clone()
                .addScaledVector(half, sgn)
                .setY(p.y + up);
          for (const sgn of [1, -1]) {
            quad(top(from, sgn, -1.1), top(to, sgn, -1.1), top(to, sgn, 0.14), top(from, sgn, 0.14), trussCol);
            const a = top(from, sgn, 0.14),
              e = top(to, sgn, 0.14);
            glass.push(
              based(
                bufGeo([
                  a.x,
                  a.y,
                  a.z,
                  e.x,
                  e.y,
                  e.z,
                  e.x,
                  e.y + 0.95,
                  e.z,
                  a.x,
                  a.y,
                  a.z,
                  e.x,
                  e.y + 0.95,
                  e.z,
                  a.x,
                  a.y + 0.95,
                  a.z,
                ]),
              ),
            );
            handrail(a.clone().setY(a.y + (pov ? 0.97 : 0.95)), e.clone().setY(e.y + (pov ? 0.97 : 0.95)), 0.09);
          }
          quad(top(from, 1, -1.1), top(from, -1, -1.1), top(to, -1, -1.1), top(to, 1, -1.1), uCol);
          [from, to].forEach((p) =>
            quad(top(p, 1, -1.1), top(p, -1, -1.1), top(p, -1, 0.12), top(p, 1, 0.12), trussCol),
          );
        } else if (c.kind === 'stairs' && !c.steep && c.steps) {
          const [lo, hi] = p1.y >= p0.y ? [p0, p1] : [p1, p0],
            d = sub3(hi, lo),
            run = v3(d.x, 0, d.z),
            runLen = run.length();
          if (runLen < 0.2 || d.y < 0.05) continue;
          const w = Math.min(c.width || 1.5, 2.4),
            n = Math.max(
              2,
              Math.min(Math.round((c.steps * Math.abs(p1.y - p0.y)) / totalRise), 24, Math.floor(runLen / 0.28)),
            );
          const side = sideXZ(d, w / 2),
            T = Math.min(0.45 * S, d.y * 0.5),
            fc = Math.min(1, T / Math.max(d.y, 1e-3)),
            sScale = (w / 2 + 0.06) / (w / 2);
          const at = (f: number, y: number, sgn: number) =>
            lo.clone().addScaledVector(run, f).addScaledVector(side, sgn).setY(y);
          const under = (f: number) => Math.max(lo.y, lo.y + d.y * f - T),
            top = (f: number) => Math.min(hi.y, lo.y + d.y * (f + 1 / n)) + 0.12;
          const atS = (f: number, y: number, sgn: number) => at(f, y, sgn * sScale),
            inner = 1 - 0.12 / (w / 2);
          for (let k = 0; k < n; k++) {
            const f0 = k / n,
              f1 = (k + 1) / n,
              yb = lo.y + d.y * f0,
              yt = lo.y + d.y * f1 - (k === n - 1 ? 0.02 : 0);
            quad(at(f0, yb, 1), at(f0, yb, -1), at(f0, yt, -1), at(f0, yt, 1), rCol);
            quad(at(f0, yt, 1), at(f0, yt, -1), at(f1, yt, -1), at(f1, yt, 1), tCol);
          }
          for (const sgn of [1, -1]) {
            quad(atS(0, lo.y, sgn), atS(fc, lo.y, sgn), atS(fc, top(fc), sgn), atS(0, top(0), sgn), sCol);
            quad(atS(fc, lo.y, sgn), atS(1, under(1), sgn), atS(1, top(1), sgn), atS(fc, top(fc), sgn), sCol);
            quad(
              atS(0, top(0), sgn),
              atS(1, top(1), sgn),
              at(1, top(1), sgn * inner),
              at(0, top(0), sgn * inner),
              tCol,
            );
            if (pov) {
              const r0 = atS(0, top(0), sgn),
                r1 = atS(1, top(1), sgn),
                h0 = lo.y + d.y / n + 0.9,
                h1 = hi.y + 0.9;
              quad(r0, r1, r1.clone().setY(h1 - 0.04), r0.clone().setY(h0 - 0.04), sCol);
              handrail(r0.clone().setY(h0), r1.clone().setY(h1), 0.06);
            } else handrail(at(0, lo.y + 0.9, sgn * 0.96), at(1, hi.y + 0.9, sgn * 0.96), 0.06);
          }
          if (fc < 1) quad(at(fc, lo.y, 1), at(1, under(1), 1), at(1, under(1), -1), at(fc, lo.y, -1), uCol);
          quad(at(1, under(1), 1), at(1, under(1), -1), at(1, hi.y, -1), at(1, hi.y, 1), sCol);
        } else if (c.kind === 'stairs') slopes.push(based(band(p0, p1, Math.min(c.width || 2, 2.4), 0.05, 0.6)));
        else ramps.push(based(band(p0, p1, Math.min(c.width || 2, 3), 0.05)));
      }
    }
    const escMat = (color: number) => cutaway(lambert({ color, map: textures.chevron, side: DoubleSide }), true),
      gb = glassBase(P);
    const batches: [Geo[], Mat, boolean?][] = [
      [esc.up, escMat(P.up)],
      [esc.down, escMat(P.down)],
      [esc.both, cutaway(lambert({ color: P.both, side: DoubleSide }), true)],
      [bars, lambert({ color: P.handrail })],
      [slopes, cutaway(lambert({ color: P.step, map: textures.stripe, side: DoubleSide }), true)],
      [ramps, cutaway(decal(lambert({ color: P.step, side: DoubleSide })), true)],
      [glass, cutaway(lambert({ ...gb, side: DoubleSide }), true), true],
      [shafts, cutaway(lambert({ ...gb, side: pov ? THREE.FrontSide : DoubleSide })), true],
      [rings, cutaway(decal(basic({ color: P.glassEdge, side: DoubleSide })))],
      [ringsOn, decal(basic({ color: P.route, side: DoubleSide }))],
    ];
    batches.forEach(([gs, mat, plain]) => addMerged(world!, gs, mat, plain));
    if (solidPos.length)
      addMesh(
        world!,
        bufGeo(solidPos).setAttribute('color', f32(solidCol, 3)).setAttribute('aBase', f32(solidBase, 1)),
        cutaway(lambert({ vertexColors: true, side: DoubleSide }), true),
      );
    if (rails.length)
      addSegs(
        world!,
        new BufferGeometry().setFromPoints(rails).setAttribute('aBase', f32(railBase, 1)),
        cutaway(lineMat({ color: P.handrail }), true),
      );
    if (shaftEdges.length)
      addSegs(world!, merged(shaftEdges), cutaway(lineMat({ color: P.glassEdge, transparent: true, opacity: 0.7 })));
    if (pads.length) addOutlined(world!, mergePlain(pads), cutaway(lambert({ color: P.step })));
    if (glassOn.length) {
      addMesh(world!, merged(glassOn), lambert({ ...gb, opacity: 0.3, side: pov ? THREE.FrontSide : DoubleSide }), 2);
      addSegs(world!, merged(edgesOn), lineMat({ color: P.handrail, transparent: true, opacity: 0.85 }));
    }
  }
  // Route & smoothed walk
  let route: StationRouteResult | null = null,
    routeGroup: Grp | null = null,
    activeGroup: Grp | null = null;
  let stepIdx = -1,
    activeDrawn = -2,
    smooth: SmoothWay | null = null,
    walkRoute: StationRouteResult | null = null;
  let walkCache = new Map<number, { floors: Boxed[]; shops: Boxed[] }>();
  const SMOOTH_M = 0.5,
    SMOOTH_W = 2.5,
    OPEN_M = 2.8,
    TAPER_M = 4,
    SHIFT_W = 6,
    SHIFT_MAX = 4;
  function plan(
    from: SolidEnd,
    to: SolidEnd,
    p?: StationRoutePrefs | null,
    first?: boolean,
    journeyRoute?: StationRouteResult | null,
  ) {
    route = model.layoutNote ? (journeyRoute ?? null) : from && to ? SR.route(model, from, to, p || {}) : null;
    [stepIdx, here, playT, snapPrev] = [-1, null, 0, null];
    routeN++;
    const had = focus;
    setFocus();
    routeGroup = dropGroup(routeGroup);
    if (!first && (had || focus || route || stale)) build();
    syncAmbient();
    labelsDirty = true;
    if (!first) layLater(from, to, p);
    return route;
  }
  /** The line on the floors comes a moment later: drawn in the place of the other, wherever they are on it. */
  function layLater(from: SolidEnd, to: SolidEnd, p?: StationRoutePrefs | null) {
    if (!route || route.same || route.laid || model.layoutNote) return;
    const of = route;
    SR.shape(model, solid, from, to, p || {}).then((there) => {
      if (!there || disposed || route !== of) return;
      if (pov || stepIdx >= 0) return void reaim(from, to, p);
      // (nobody goes along it yet: the camera stays as they turned it)
      plan(from, to, p);
      if (mode.kind === 'whole') cutAlong(routePoints());
      replayFix();
      finishView();
    });
  }
  const routePoints = () => route!.points.map(([x, y, l]) => V(x, y, zOf(l), ROUTE_Y));
  function stepWorld(s: StationRouteStep, raw: V3[]): V3[] {
    const own = raw.slice(s.from, s.to + 1);
    if (!smooth || !route || !isWalk(s.kind) || route.dists[s.to] - route.dists[s.from] < 0.5) return own;
    const d0 = route.dists[s.from],
      d1 = route.dists[s.to],
      at = (q: XYL) => V(q[0], q[1], zOf(q[2]), ROUTE_Y),
      out = [at(smoothAt(d0)!)];
    for (let k = 0; k < smooth.along.length; k++)
      if (smooth.along[k] > d0 + 1e-3 && smooth.along[k] < d1 - 1e-3)
        out.push(at([smooth.x[k], smooth.y[k], smooth.l[k]]));
    out.push(at(smoothAt(d1)!));
    return out;
  }
  const openIdx = (level: number): WallIdx =>
    cachedIdx('o' + level, () => {
      const lines: XY[][] = [
        ...slabsIn(level).flatMap((sl) => sl.rings.map(ringLoop)),
        ...solid.rooms.filter((r) => r.level === level && !routeThrough(r)).map((r) => ringLoop(r.ring)),
        ...solid.walls.filter((w) => w.level === level && (w.kind === 'wall' || w.kind === 'rail')).map((w) => w.line),
        ...(av
          ? av.walls
              .filter((w) => w.level === level)
              .map((w) => w.line)
              .concat(av.pillars.filter((p) => p.level === level).map((p) => ringLoop(p.ring)))
          : []),
        ...liftBoxes(
          levelById.get(level)?.z ?? 0,
          1,
          routeLifts().map((r) => r.xy),
        ),
      ];
      const own = slabsAt(level),
        all = indexWalls(lines),
        keptLines: XY[][] = [];
      const on = (px: number, py: number) =>
        own.some((sl) => inRing(px, py, sl.rings[0]) && !sl.rings.slice(1).some((h) => inRing(px, py, h)));
      for (let i = 0; i < all.size; i++) {
        const [ax, ay, bx, by] = all.seg(i),
          mx = (ax + bx) / 2,
          my = (ay + by) / 2,
          L = Math.hypot(bx - ax, by - ay) || 1,
          ox = (-(by - ay) / L) * 0.3,
          oy = ((bx - ax) / L) * 0.3;
        if (!(on(mx + ox, my + oy) && on(mx - ox, my - oy)))
          keptLines.push([
            [ax, ay],
            [bx, by],
          ]);
      }
      return indexWalls(keptLines);
    });
  function walkable(level: number, x: number, y: number) {
    if (walkRoute !== route) [walkCache, walkRoute] = [new Map(), route];
    const c =
      walkCache.get(level) ??
      walkCache
        .set(level, {
          floors: slabsAt(level).map((sl) => ({ ring: sl.rings[0], holes: sl.rings.slice(1), b: boxOf(sl.rings[0]) })),
          shops: solid.rooms
            .filter((r) => r.level === level && !routeThrough(r))
            .map((r) => ({ ring: r.ring, holes: [], b: boxOf(r.ring) })),
        })
        .get(level)!;
    const inB = (q: Boxed) => inBox4(x, y, q.b) && inRing(x, y, q.ring);
    return c.floors.some((q) => inB(q) && !q.holes.some((h) => inRing(x, y, h))) && !c.shops.some(inB);
  }
  // (from the route and what build() has just put up: called there only, so a train drawn later costs none of it)
  function buildSmooth() {
    smooth = null;
    if (!route || route.same) return;
    const r = route,
      sw: SmoothWay = { along: [], x: [], y: [], l: [], walk: [] };
    for (const s of r.steps)
      for (let k = s.from; k < s.to; k++) {
        const [x0, y0, l0] = r.points[k],
          [x1, y1, l1] = r.points[k + 1],
          a0 = r.dists[k],
          a1 = r.dists[k + 1];
        if (a1 - a0 < 1e-3) continue;
        const n = Math.max(1, Math.ceil((a1 - a0) / SMOOTH_M)),
          j0 = sw.along.length && Math.abs(sw.along.at(-1)! - a0) < 1e-6 && sw.l.at(-1) === l0 ? 1 : 0;
        for (let j = j0; j <= n; j++) {
          const f = j / n;
          sw.along.push(a0 + (a1 - a0) * f);
          sw.x.push(x0 + (x1 - x0) * f);
          sw.y.push(y0 + (y1 - y0) * f);
          sw.l.push(l0 + (l1 - l0) * f);
          sw.walk.push(isWalk(s.kind));
        }
      }
    const N = sw.along.length;
    if (N < 2) return;
    if (r.laid) return void (smooth = sw);
    const same = (i: number, j: number) => sw.walk[i] && sw.walk[j] && Math.round(sw.l[i]) === Math.round(sw.l[j]);
    const scanWin = (i: number, w: number, fn: (j: number) => void) => {
      for (let j = i; j >= 0 && sw.along[i] - sw.along[j] <= w; j--) fn(j);
      for (let j = i + 1; j < N && sw.along[j] - sw.along[i] <= w; j++) fn(j);
    };
    const x = sw.x.slice(),
      y = sw.y.slice();
    for (let i = 0; i < N; i++)
      if (sw.walk[i]) {
        let w = i === 0 || i === N - 1 ? 0 : SMOOTH_W,
          sx = 0,
          sy = 0,
          n = 0;
        for (const dir of [-1, 1])
          for (let j = i + dir; j >= 0 && j < N && Math.abs(sw.along[j] - sw.along[i]) <= w; j += dir)
            if (!same(i, j)) {
              w = Math.min(w, Math.abs(sw.along[j - dir] - sw.along[i]));
              break;
            }
        scanWin(i, w + 1e-6, (j) => {
          [sx, sy, n] = [sx + sw.x[j], sy + sw.y[j], n + 1];
        });
        [x[i], y[i]] = [sx / n, sy / n];
      }
    const shift = new Float64Array(N),
      nx = new Float64Array(N),
      ny = new Float64Array(N),
      runA = new Float64Array(N),
      runB = new Float64Array(N),
      doors: number[] = [];
    for (let i = 0; i < N; i++) runA[i] = i > 0 && same(i - 1, i) ? runA[i - 1] : sw.along[i];
    for (let i = N - 1; i >= 0; i--) runB[i] = i < N - 1 && same(i, i + 1) ? runB[i + 1] : sw.along[i];
    for (let i = 0; i + 1 < N; i++)
      if (same(i, i + 1)) {
        const W = openIdx(Math.round(sw.l[i])),
          ax = sw.x[i],
          ay = sw.y[i],
          bx = sw.x[i + 1],
          by = sw.y[i + 1],
          L = h2(ax, ay, bx, by);
        if (L >= 1e-6)
          inSegBox(W, ax, ay, bx, by, (k) => {
            const [sx, sy, tx, ty] = W.seg(k),
              sl = h2(sx, sy, tx, ty) || 1;
            if (
              Math.abs((bx - ax) * (ty - sy) - (by - ay) * (tx - sx)) / (L * sl) > 0.5 &&
              crosses(ax, ay, bx, by, sx, sy, tx, ty)
            )
              doors.push(sw.along[i]);
          });
      }
    for (let i = 0; i < N; i++) {
      if (!sw.walk[i] || Math.abs(sw.l[i] - Math.round(sw.l[i])) > 0.05) continue;
      const a = Math.max(0, i - 3),
        b2 = Math.min(N - 1, i + 3),
        tl = Math.hypot(x[b2] - x[a], y[b2] - y[a]);
      if (tl < 0.5) continue;
      [nx[i], ny[i]] = [-(y[b2] - y[a]) / tl, (x[b2] - x[a]) / tl];
      const lv = Math.round(sw.l[i]),
        W = openIdx(lv),
        okHere = walkable(lv, x[i], y[i]),
        room0 = nearIdxDist(W, x[i], y[i], OPEN_M);
      if (room0 >= OPEN_M && okHere) continue;
      let best = okHere ? room0 : -1,
        bo = 0;
      for (let o = -SHIFT_MAX; o <= SHIFT_MAX + 1e-6; o += 0.25) {
        const px = x[i] + nx[i] * o,
          py = y[i] + ny[i] * o;
        if (Math.abs(o) < 1e-6 || !walkable(lv, px, py) || (okHere && crossesIdx(W, x[i], y[i], px, py))) continue;
        const room = nearIdxDist(W, px, py, OPEN_M) - 0.04 * Math.abs(o);
        if (room > best + 0.05) [best, bo] = [room, o];
      }
      shift[i] = bo;
    }
    for (let i = 0; i < N; i++)
      if (nx[i] || ny[i]) {
        let sum = 0,
          n = 0,
          near = Math.min(sw.along[i] - runA[i], runB[i] - sw.along[i]);
        doors.forEach((d) => (near = Math.min(near, Math.abs(sw.along[i] - d))));
        scanWin(i, SHIFT_W, (j) => {
          if (nx[j] || ny[j]) [sum, n] = [sum + shift[j], n + 1];
        });
        const k = (n ? sum / n : 0) * clamp(near / TAPER_M, 0, 1);
        [x[i], y[i]] = [x[i] + nx[i] * k, y[i] + ny[i] * k];
      }
    for (let i = 0; i < N; i++) if (sw.walk[i]) [x[i], y[i]] = clearOfWalls(x[i], y[i], sw.l[i], CLEAR_M);
    for (let pass = 0; pass < 3; pass++) {
      let fixed = 0;
      for (let i = 0; i + 1 < N; i++)
        if (same(i, i + 1)) {
          const lv = Math.round(sw.l[i]),
            C = openIdx(lv);
          const hit = (ax: number, ay: number, bx: number, by: number) =>
            wallBetween(ax, ay, bx, by, lv, -1, true) || crossesIdx(C, ax, ay, bx, by);
          if (!hit(x[i], y[i], x[i + 1], y[i + 1]) || hit(sw.x[i], sw.y[i], sw.x[i + 1], sw.y[i + 1])) continue;
          for (let j = Math.max(0, i - 4); j <= Math.min(N - 1, i + 5); j++)
            if (sw.walk[j]) [x[j], y[j], fixed] = [sw.x[j], sw.y[j], fixed + 1];
        }
      if (!fixed) break;
    }
    [sw.x, sw.y, smooth] = [x, y, sw];
  }
  function smoothAt(along: number): XYL | null {
    const s = smooth;
    if (!s) return null;
    let lo = 0,
      hi = s.along.length - 1;
    if (along <= s.along[0]) return [s.x[0], s.y[0], s.l[0]];
    if (along >= s.along[hi]) return [s.x[hi], s.y[hi], s.l[hi]];
    while (hi - lo > 1) {
      const m = (lo + hi) >> 1;
      if (s.along[m] <= along) lo = m;
      else hi = m;
    }
    const f = (along - s.along[lo]) / Math.max(1e-6, s.along[hi] - s.along[lo]);
    return [s.x[lo] + (s.x[hi] - s.x[lo]) * f, s.y[lo] + (s.y[hi] - s.y[lo]) * f, s.l[lo] + (s.l[hi] - s.l[lo]) * f];
  }
  const walkPos = (pose: { p: V3; i: number; along: number }) => {
    const st = route?.steps[pose.i],
      q = st && isWalk(st.kind) ? smoothAt(pose.along) : null;
    return q ? V(q[0], q[1], zOf(q[2]), ROUTE_Y) : pose.p;
  };
  const curveOf = (pts: V3[], minD = 0.01) => {
    const path = new CurvePath<V3>();
    for (let i = 0; i + 1 < pts.length; i++)
      if (pts[i].distanceTo(pts[i + 1]) > minD) path.add(new LineCurve3(pts[i], pts[i + 1]));
    return path;
  };
  function arrowInstances(
    parent: Obj,
    pts: V3[],
    stepM: number,
    lift: number,
    verts: number[],
    mat: Mat,
    minFlat: number,
    onWalk?: number[],
  ) {
    const marks: THREE.Matrix4[] = [],
      q = new Quaternion(),
      UP = v3(0, 1, 0),
      one = v3(1, 1, 1);
    for (let i = 0, run = 0, next = stepM / 2; i + 1 < pts.length; i++) {
      const a = pts[i],
        b2 = pts[i + 1],
        flat = hXZ(a, b2);
      if (flat < minFlat) continue;
      if (onWalk && !onWalk[i]) {
        [run, next] = [run + flat, Math.max(next, run + flat + stepM / 3)];
        continue;
      }
      const dir = sub3(b2, a).normalize(),
        zz = v3().crossVectors(dir, UP).normalize();
      q.setFromRotationMatrix(new Matrix4().makeBasis(dir, v3().crossVectors(zz, dir), zz));
      while (next <= run + flat) {
        marks.push(
          new Matrix4().compose(
            a
              .clone()
              .lerp(b2, (next - run) / flat)
              .add(v3(0, lift, 0)),
            q,
            one,
          ),
        );
        next += stepM;
      }
      run += flat;
    }
    if (!marks.length) return;
    const arrows = new InstancedMesh(bufGeo(verts, undefined, undefined, false), mat, marks.length);
    marks.forEach((m, i) => arrows.setMatrixAt(i, m));
    parent.add(arrows);
  }
  function addTube(
    p: Obj,
    path: THREE.CurvePath<V3>,
    seg: number,
    r: number,
    caseR: number,
    caseMat: Mat,
    coreMat: Mat,
    rad = 8,
    xrayMat?: Mat,
  ) {
    const tube = new TubeGeometry(path, seg, r, rad, false);
    addMesh(p, new TubeGeometry(path, seg, caseR, rad, false), caseMat);
    addMesh(p, tube, coreMat);
    if (xrayMat) addMesh(p, tube, xrayMat, 10);
  }
  function drawRoute() {
    dropGroup(routeGroup);
    routeGroup = new Group();
    if (pov) {
      floorLine(routeGroup);
      scene.add(routeGroup);
      activeDrawn = -2;
      return drawActive();
    }
    const pts = routePoints();
    if (!pts.some((p, i) => i > 0 && p.distanceTo(pts[i - 1]) > 0.01)) return;
    const P = pal(),
      caseMat = basic({ color: P.routeCase, side: THREE.BackSide }),
      coreMat = lambert({ color: P.route, emissive: P.route, emissiveIntensity: 0.35 });
    const xrayMat = basic({ color: P.route, transparent: true, opacity: 0.4, depthTest: false, depthWrite: false });
    const pieces = route!.steps
      .filter((s) => s.to > s.from)
      .map((s) => ({
        pts: stepWorld(s, pts),
        thin: s.kind !== 'walk' && s.kind !== 'elevator',
        walk: s.kind === 'walk',
      }));
    if (!pieces.length) pieces.push({ pts, thin: false, walk: true });
    for (const pc of pieces) {
      const path = curveOf(pc.pts),
        r = pc.thin ? THIN_R : TUBE_R;
      if (path.curves.length)
        addTube(
          routeGroup,
          path,
          clamp(Math.round(path.getLength() / 1.5), 4, 800),
          r,
          r * 1.55,
          caseMat,
          coreMat,
          8,
          xrayMat,
        );
    }
    for (let k = 1; k < pieces.length; k++) {
      const p = pieces[k].pts[0],
        r = pieces[k].thin && pieces[k - 1].thin ? THIN_R : TUBE_R;
      for (const [f, m] of [
        [1.55, caseMat],
        [1.02, coreMat],
      ] as const)
        addMesh(routeGroup, new SphereGeometry(r * f, 12, 8).translate(p.x, p.y, p.z), m);
    }
    for (const dp of doorPaths(pts)) {
      const path = curveOf(dp, 0.05);
      if (path.curves.length)
        addTube(routeGroup, path, Math.max(4, Math.round(path.getLength() / 1.5)), 0.5, 0.78, caseMat, coreMat);
    }
    for (const [p, color] of [
      [pts[0], P.start],
      [pts.at(-1)!, P.end],
    ] as const)
      addMesh(routeGroup, new CylinderGeometry(1.1, 1.1, 0.5, 20).translate(p.x, p.y, p.z), lambert({ color }));
    const line: V3[] = [],
      onWalk: number[] = [];
    for (const pc of pieces)
      if (pc.pts.length > 1) {
        line.push(...pc.pts);
        onWalk.push(...pc.pts.slice(0, -1).map(() => (pc.walk ? 1 : 0)), 0);
      }
    arrowInstances(
      routeGroup,
      line,
      ARROW_M,
      TUBE_R * 1.3,
      ARROWHEAD,
      basic({ color: P.onRoute, side: DoubleSide }),
      0.3,
      onWalk,
    );
    singlePass(routeGroup);
    scene.add(routeGroup);
    activeDrawn = -2;
    drawActive();
  }
  function floorLine(g: Grp) {
    const bands: Geo[] = [];
    const line = smooth
      ? smooth.along.map((_, i) =>
          V(smooth!.x[i], smooth!.y[i], zOf(smooth!.l[i]), 0.03 + (smooth!.walk[i] ? 0 : 0.22)),
        )
      : [];
    for (let k = 0; k + 1 < line.length; k++)
      if (hXZ(line[k], line[k + 1]) >= 0.05) bands.push(band(line[k], line[k + 1], 0.5, 0));
    if (route)
      for (const dp of doorPaths(routePoints()))
        for (let k = 0; k + 1 < dp.length; k++) {
          const a = dp[k].clone().setY(dp[k].y + 0.03 - ROUTE_Y),
            b2 = dp[k + 1].clone().setY(dp[k + 1].y + 0.03 - ROUTE_Y);
          if (hXZ(a, b2) > 0.1) bands.push(band(a, b2, 0.5, 0));
        }
    addMerged(g, bands, decal(basic({ color: pal().route, side: DoubleSide }), -3));
    arrowInstances(g, line, 4, 0.01, FLOOR_ARROW, decal(basic({ color: pal().onRoute, side: DoubleSide }), -4), 0.05);
  }
  function drawActive() {
    const i = route ? stepIdx : -1;
    if (activeGroup && activeDrawn === i && activeGroup.parent) return;
    activeGroup = dropGroup(activeGroup);
    activeDrawn = i;
    if (!route || i < 0 || pov) return;
    const s = route.steps[i],
      all = routePoints(),
      path = curveOf(s.to > s.from ? stepWorld(s, all) : all.slice(s.from, s.from + 1));
    if (!path.curves.length) return;
    const r = s.kind !== 'walk' && s.kind !== 'elevator' ? THIN_R * 1.2 : TUBE_R * 1.25;
    activeGroup = new Group();
    addTube(
      activeGroup,
      path,
      clamp(Math.round(path.getLength() / 1.5), 8, 600),
      r,
      r * 1.6,
      basic({ color: pal().rim, side: THREE.BackSide }),
      lambert({ color: pal().route, emissive: pal().route, emissiveIntensity: 0.5 }),
      10,
    );
    scene.add(activeGroup);
  }
  const ceilingAbove = (y: number) =>
    Math.min(
      y - ROUTE_Y + 3.0,
      Math.min(...levels.map((l) => l.z * S - SLAB_T).filter((ly) => ly > y - ROUTE_Y + 0.3)) - 0.05,
    );
  function cutAlong(pts: V3[], R = CUT_R) {
    const segs: { a: V3; c: V3; shaft: boolean; len: number }[] = [];
    for (let i = 0; i + 1 < pts.length; i++) {
      const a = pts[i],
        c = pts[i + 1],
        flat = hXZ(a, c);
      if (flat < 0.5 && Math.abs(c.y - a.y) > 1) segs.push({ a, c, shaft: true, len: 0 });
      else if (flat >= 0.01) segs.push({ a, c, shaft: false, len: flat });
    }
    const total = segs.reduce((t, s) => t + s.len, 0) || 1,
      budget = Math.max(1, MAX_CUT - segs.filter((s) => s.shaft).length);
    const pieces: { p: V3; q: V3; y: number; r: number }[] = [];
    for (const s of segs) {
      if (s.shaft) pieces.push({ p: s.a, q: s.c, y: ceilingAbove(Math.min(s.a.y, s.c.y)), r: 3.5 });
      else
        for (let n = Math.max(1, Math.round((s.len / total) * budget)), k = 0; k < n; k++) {
          const p = s.a.clone().lerp(s.c, k / n),
            q = s.a.clone().lerp(s.c, (k + 1) / n);
          pieces.push({ p, q, y: ceilingAbove(Math.max(p.y, q.y)), r: R });
        }
    }
    while (pieces.length > MAX_CUT) {
      let best = 0,
        bl = Infinity;
      for (let i = 0; i + 1 < pieces.length; i++) {
        const l = pieces[i].p.distanceTo(pieces[i + 1].q);
        if (pieces[i].r === R && pieces[i + 1].r === R && l < bl) [bl, best] = [l, i];
      }
      pieces.splice(best, 2, {
        p: pieces[best].p,
        q: pieces[best + 1].q,
        y: Math.max(pieces[best].y, pieces[best + 1].y),
        r: R,
      });
    }
    CUT.uN.value = pieces.length;
    const box = CUT.uCutBox.value.set(Infinity, Infinity, -Infinity, -Infinity);
    let minY = Infinity;
    pieces.forEach((pc, i) => {
      CUT.uSeg.value[i].set(pc.p.x, pc.p.z, pc.q.x, pc.q.z);
      [CUT.uSegY.value[i], CUT.uSegR.value[i]] = [pc.y, pc.r];
      expandBox4(box, pc.p.x, pc.p.z, pc.q.x, pc.q.z, pc.r);
      minY = Math.min(minY, pc.y);
    });
    [CUT.uCutMinY.value, CUT.uCutY.value] = [minY, 1e6];
  }
  const noCut = () => {
    [CUT.uN.value, CUT.uCutY.value] = [0, 1e6];
  };
  // Trains, trams & buses (holographic shells)
  let trains: SolidTrain[] = [],
    ambient: SolidTrain[] = [],
    ambientKey = '';
  const given = new Set<SolidTrainInput['role']>(),
    holoTime = { value: 0 },
    stillMotion = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const AMBIENT_M = 4 * 26.5,
    NOSE_M = 3.4;
  const profPerim = (prof: [number, number][]) =>
    prof.reduce(
      (p, pt, i) => (i ? p.concat(p[i - 1] + Math.hypot(pt[0] - prof[i - 1][0], pt[1] - prof[i - 1][1])) : [0]),
      [] as number[],
    );
  function coachGeometry(L: number, prof: [number, number][], noseA: boolean, noseB: boolean) {
    const N = Math.min(NOSE_M, L / 3),
      N1 = (N * 1.1) / NOSE_M,
      base = prof[0][1],
      n = prof.length,
      per = profPerim(prof),
      P = per[n - 1];
    const rings: [number, number, number][] = [
      ...((noseA
        ? [
            [0, 0.84, 0.5],
            [N1, 0.95, 0.8],
            [N, 1, 1],
          ]
        : [[0, 1, 1]]) as [number, number, number][]),
      ...((noseB
        ? [
            [L - N, 1, 1],
            [L - N1, 0.95, 0.8],
            [L, 0.84, 0.5],
          ]
        : [[L, 1, 1]]) as [number, number, number][]),
    ];
    const pos: number[] = [],
      uv: number[] = [],
      idx: number[] = [];
    for (const [x, sw, sh] of rings)
      prof.forEach(([z, y], k) => {
        pos.push(x, base + (y - base) * sh, z * sw);
        uv.push(x / L, per[k] / P);
      });
    for (let r = 0; r + 1 < rings.length; r++)
      for (let k = 0; k < n; k++) {
        const a = r * n + k,
          b2 = r * n + ((k + 1) % n);
        idx.push(a, b2, a + n, b2, b2 + n, a + n);
      }
    for (const r of [0, rings.length - 1]) {
      const [x, sw, sh] = rings[r],
        c0 = pos.length / 3,
        out = r === 0 ? -1 : 1;
      for (const [z, y] of [[0, 2.2] as [number, number], ...prof]) {
        pos.push(x, base + (y - base) * sh, z * sw);
        uv.push(x / L, 0.5);
      }
      for (let k = 0; k < n; k++)
        idx.push(c0, out > 0 ? c0 + 1 + k : c0 + 1 + ((k + 1) % n), out > 0 ? c0 + 1 + ((k + 1) % n) : c0 + 1 + k);
    }
    return bufGeo(pos, uv, idx);
  }
  function skin(kind: SkinKind, L: number, prof: [number, number][], noseA = false, noseB = false) {
    const W = 1024,
      H = 256,
      per = profPerim(prof),
      P = per.at(-1)!;
    const vOf = (h: number) => {
      for (let i = 1; i < prof.length; i++)
        if (prof[i][1] > prof[i - 1][1] && h <= prof[i][1])
          return (
            (per[i - 1] + (per[i] - per[i - 1]) * Math.max(0, (h - prof[i - 1][1]) / (prof[i][1] - prof[i - 1][1]))) / P
          );
      return 0.5;
    };
    const t = canvasTex(
      W,
      H,
      (g) => {
        const X = (m: number) => (m / L) * W,
          sides = [
            { y: (h: number) => (1 - vOf(h)) * H, flip: -1 },
            { y: (h: number) => vOf(h) * H, flip: 1 },
          ];
        const rect = (x0: number, x1: number, h0: number, h1: number, fillCol: string | null, stroke?: string) =>
          sides.forEach((s) => {
            const ya = s.y(h0),
              yb = s.y(h1),
              hh = Math.abs(yb - ya);
            g.beginPath();
            g.roundRect(X(x0), Math.min(ya, yb), X(x1) - X(x0), hh, Math.min(4, hh / 3));
            if (fillCol) {
              g.fillStyle = fillCol;
              g.fill();
            }
            if (stroke) {
              [g.strokeStyle, g.lineWidth] = [stroke, 2];
              g.stroke();
            }
          });
        const text = (txt: string, xm: number, h: number, size: number, col: string) =>
          sides.forEach((s) => {
            g.save();
            g.translate(X(xm), s.y(h));
            g.scale(s.flip < 0 ? -1 : 1, s.flip < 0 ? 1 : -1);
            Object.assign(g, {
              fillStyle: col,
              font: `800 ${size}px system-ui, sans-serif`,
              textAlign: 'center',
              textBaseline: 'middle',
            });
            g.fillText(txt, 0, 0);
            g.restore();
          });
        const pane = look13 ? '245,245,247' : '235,250,255',
          win = `rgba(${pane},0.92)`,
          frame = `rgba(${pane},0.75)`,
          doorFill = `rgba(${pane},0.18)`;
        const railDoors = () => [(noseA ? NOSE_DOOR_M : DOOR_IN_M) - 0.9, L - (noseB ? NOSE_DOOR_M : DOOR_IN_M) - 0.5];
        rect(0.3, L - 0.3, 0.62, 0.72, frame);
        if (kind === 'single' || kind === 'tram' || kind === 'bus') {
          const single = kind === 'single',
            top = single ? 2.45 : kind === 'tram' ? 2.55 : 2.6;
          const doors = single
            ? railDoors()
            : kind === 'tram'
              ? [L / 2 - 0.65]
              : L > 9
                ? [0.9, L / 2 - 0.6]
                : [L / 2 - 0.6];
          const w = single ? 1.3 : 1.1,
            stepX = single ? 1.75 : 1.55,
            pad = single ? 0.15 : 0.1;
          for (let x = single ? 0.6 : 0.5; x + w < L - (single ? 0.5 : 0.4); x += stepX)
            if (!doors.some((d) => x + w > d - pad && x < d + (single ? 1.45 : 1.4)))
              rect(x, x + w, single ? 1.2 : 1.15, top, win);
          doors.forEach((d) => rect(d, d + 1.3, single ? 0.55 : 0.45, single ? 2.5 : top, doorFill, frame));
        } else if (kind === 'loco') {
          [0.4, L - 2.6].forEach((x) => rect(x, x + 2.2, 2.3, 3.2, win));
          for (let x = 4.2; x + 1.2 < L - 4.2; x += 2.2) rect(x, x + 1.2, 2.2, 2.9, `rgba(${pane},0.35)`);
          rect(L / 2 - 1.6, L / 2 + 1.6, 1.4, 1.9, look13 ? frame : 'rgba(255,70,80,0.95)');
        } else {
          rect(0.3, L - 0.3, 4.02, 4.1, frame);
          railDoors().forEach((d) => rect(d, d + 1.4, 0.75, 2.55, doorFill, frame));
          for (let x = 4.4; x + 1.5 < L - 4.2; x += 1.95)
            for (const [y0, y1] of [
              [1.3, 2.15],
              [2.65, 3.55],
            ])
              rect(x, x + 1.5, y0, y1, win);
          if (kind === 'c1' || kind === 'c12')
            rect(0.3, kind === 'c1' ? L - 0.3 : L / 2, 3.72, 3.86, look13 ? frame : 'rgba(255,212,0,1)');
          if (kind === 'rest') rect(0.3, L - 0.3, 3.72, 3.86, look13 ? frame : 'rgba(255,70,80,1)');
          const num = kind === 'c1' ? ['1', '1'] : kind === 'c2' ? ['2', '2'] : kind === 'c12' ? ['1', '2'] : null;
          num?.forEach((n, i) => text(n, i ? L - 2.9 : 2.9, 3.1, 64, n === '1' && !look13 ? '#ffd400' : '#ffffff'));
        }
      },
      4,
    );
    t.wrapS = t.wrapT = THREE.ClampToEdgeWrapping;
    return t;
  }
  const holoMaterial = (color: number, map: Tex, light: boolean) =>
    new ShaderMaterial({
      uniforms: {
        ...UniformsUtils.clone(UniformsLib.fog),
        uColor: { value: col3(color) },
        uMap: { value: map },
        uTime: holoTime,
        uOpacity: { value: light ? 0.95 : 0.9 },
      },
      vertexShader:
        'varying vec2 vUv; varying vec3 vN; varying vec3 vV; varying float vH;\n#include <fog_pars_vertex>\n' +
        'void main() { vUv = uv; vec4 mv = modelViewMatrix * vec4(position, 1.0); vV = -mv.xyz; vN = normalMatrix * normal;' +
        ' vH = position.y; gl_Position = projectionMatrix * mv; vec4 mvPosition = mv;\n#include <fog_vertex>\n}',
      fragmentShader:
        'uniform vec3 uColor; uniform sampler2D uMap; uniform float uTime; uniform float uOpacity;\n#include <fog_pars_fragment>\n' +
        'varying vec2 vUv; varying vec3 vN; varying vec3 vV; varying float vH;\nvoid main() {' +
        ' float facing = dot(normalize(vN), normalize(vV)); float fres = pow(1.0 - abs(facing), 2.0);' +
        ' vec4 t = texture2D(uMap, vUv) * (facing > 0.0 ? 1.0 : 0.28); float scan = 0.6 + 0.4 * sin(vH * 10.0 - uTime * 2.6);' +
        ' float sweep = smoothstep(0.92, 1.0, fract(vH * 0.22 - uTime * 0.35));' +
        ' float a = uOpacity * ((0.08 + 0.7 * fres) * scan + 0.85 * t.a + 0.35 * sweep);' +
        ' vec3 col = mix(uColor * (0.75 + 0.7 * fres), t.rgb, t.a * 0.8) + sweep * 0.35; gl_FragColor = vec4(col, clamp(a, 0.0, 1.0));\n' +
        '#ifdef USE_FOG\ngl_FragColor.a *= 1.0 - smoothstep(fogNear, fogFar, vFogDepth);\n#endif\n}',
      transparent: true,
      depthWrite: false,
      side: DoubleSide,
      fog: true,
      blending: light ? THREE.NormalBlending : THREE.AdditiveBlending,
    });
  const skinKind = (c: TrainCoach | null): SkinKind =>
    !c
      ? 'plain'
      : c.kind === 'loco'
        ? 'loco'
        : c.kind === 'restaurant'
          ? 'rest'
          : c.cls === 1
            ? 'c1'
            : c.cls === 2
              ? 'c2'
              : c.cls === 12
                ? 'c12'
                : 'plain';
  const freeTrains = (list: SolidTrain[]) =>
    list.forEach((t) => {
      dropGroup(t.group);
      disposeAll(t.textures);
    });
  function dropTrain(role?: SolidTrainInput['role']) {
    trainsN++;
    freeTrains(trains.filter((x) => !role || x.input.role === role));
    trains = trains.filter((x) => role && x.input.role !== role);
  }
  function afterTrainChange() {
    syncAmbient();
    labelsDirty = true;
    if (route) drawRoute();
    request();
  }
  function drawTrain(input: SolidTrainInput) {
    dropTrain(input.role);
    const layout =
      input.kind === 'train'
        ? layoutTrain(model, input.ref, {
            coaches: input.coaches,
            sectors: input.sectors,
            approx: true,
            around: input.around,
            maxLen: input.maxLen,
          })
        : input.pose
          ? layoutAtStop(model, input.kind, input.pose)
          : null;
    const t = layout?.cars.length
      ? makeTrain(layout.approx ? { ...input, target: [], sector: null, door: null } : input, layout)
      : null;
    if (t) {
      scene.add(t.group);
      trains.push(t);
    }
    given.add(input.role);
    afterTrainChange();
    return layout;
  }
  function makeTrain(input: SolidTrainInput, layout: TrainLayout): SolidTrain {
    const light = !dark(),
      P = pal(),
      group = new Group(),
      textures: Tex[] = [];
    const floorY = zOf(layout.level) * S,
      y = layout.kind === 'train' ? (zOf(layout.level) - bedDepth(layout.level)) * S + 0.15 : floorY;
    const target = new Set(input.target),
      mats = new Map<string, THREE.ShaderMaterial>(),
      edgeMats: { on?: THREE.LineBasicMaterial; off?: THREE.LineBasicMaterial } = {};
    const onCol = input.role === 'alight' ? P.holoOff : P.holoOn,
      baseCol = P.holo;
    const edgeMat = (on: boolean) =>
      (edgeMats[on ? 'on' : 'off'] ||= lineMat({
        color: on ? onCol : baseCol,
        transparent: true,
        opacity: light ? 0.9 : 0.85,
        depthWrite: false,
      }));
    const ground: Geo[] = [],
      zoneGs: Geo[] = [],
      P3 = (xy: XY, up = 0) => V(xy[0], xy[1], 0, y + up);
    for (const car of layout.cars) {
      const on = target.has(car.idx),
        loco = car.coach?.kind === 'loco';
      const prof =
        layout.kind === 'tram'
          ? PROFILES.tram
          : layout.kind === 'bus'
            ? PROFILES.bus
            : loco
              ? PROFILES.loco
              : layout.narrow
                ? PROFILES.sd
                : PROFILES.dd;
      const a = P3(car.a),
        b2 = P3(car.b),
        d = sub3(b2, a),
        L = d.length();
      if (L < 3) continue;
      const kind: SkinKind =
        layout.kind === 'train' ? (layout.narrow && !loco ? 'single' : skinKind(car.coach)) : layout.kind;
      const mk = `${kind}${on ? '*' : ''}|${Math.round(L)}${car.noseA ? '<' : ''}${car.noseB ? '>' : ''}`;
      if (!mats.has(mk)) {
        const t = skin(kind, L - 0.4, prof, car.noseA, car.noseB),
          m = holoMaterial(on ? onCol : baseCol, t, light);
        textures.push(t);
        if (input.ambient) m.uniforms.uOpacity.value *= 0.8;
        mats.set(mk, m);
      }
      const g = coachGeometry(L - 0.4, prof, car.noseA, car.noseB).translate(0.2, 0, 0);
      for (const o of [addMesh(group, g, mats.get(mk)!, 6), addSegs(group, edgesOf(g, 28), edgeMat(on), 7)]) {
        o.position.copy(a);
        o.rotation.y = yawXZ(d.x, d.z);
      }
      ground.push(band(a, b2, 3.4, 0.2));
      if (on) {
        const s = v3(layout.side[0], 0, -layout.side[1]).multiplyScalar(3.0);
        zoneGs.push(band(a.clone().lerp(b2, 0.08).add(s), b2.clone().lerp(a, 0.08).add(s), 1.7, floorY - y + 0.1));
      }
    }
    addMerged(
      group,
      ground,
      basic({ color: baseCol, transparent: true, opacity: light ? 0.16 : 0.2, depthWrite: false, side: DoubleSide }),
    );
    const cs = layout.cars,
      hd = input.heading;
    if (cs.length && hd != null && isFinite(hd)) {
      const lo = cs[0].s0,
        hi = cs.at(-1)!.s1,
        dm = layout.dir((lo + hi) / 2),
        k = Math.sin(hd * RAD) * dm[0] + Math.cos(hd * RAD) * dm[1];
      if (Math.abs(k) >= 0.3) {
        const sg = Math.sign(k),
          end = k > 0 ? hi : lo;
        const gs = [2.5, 6].map((m) => {
          const p = P3(layout.at(end + sg * m)),
            d = p.clone().sub(P3(layout.at(end + sg * (m - 1))));
          return bufGeo(ARROWHEAD, undefined, undefined, false)
            .scale(2.5, 1, 2.5)
            .rotateY(yawXZ(d.x, d.z))
            .translate(p.x, floorY + 0.1, p.z);
        });
        addMerged(
          group,
          gs,
          basic({ color: baseCol, transparent: true, opacity: 0.5, depthWrite: false, side: DoubleSide }),
        )!.renderOrder = 6;
      }
    }
    let zone: THREE.MeshBasicMaterial | null = null;
    if (zoneGs.length) {
      zone = basic({
        color: input.role === 'alight' ? P.zoneOff : P.route,
        transparent: true,
        opacity: 0.85,
        depthWrite: false,
        side: DoubleSide,
      });
      addMerged(group, zoneGs, zone)!.renderOrder = 8;
    }
    singlePass(group);
    textures.forEach((t) => renderer.initTexture(t));
    return { input, layout, group, y, zone, textures, box: new Box3().setFromObject(group) };
  }
  function syncAmbient() {
    const want: { input: SolidTrainInput; at: XY }[] = [],
      pk = StationRoute.platformKey;
    if (route && !route.same) {
      for (const [stop, role, p] of [
        [route.toStop, 'board', route.points.at(-1)!],
        [route.fromStop, 'alight', route.points[0]],
      ] as const) {
        if (!stop || stop.mode !== 'train' || !stop.ref || given.has(role)) continue;
        if (trains.some((t) => pk(t.input.ref) === pk(stop.ref)) || want.some((w) => pk(w.input.ref) === pk(stop.ref)))
          continue;
        const secs = [...new Set((model.sectors || []).filter((x) => pk(x.ref) === pk(stop.ref)).map((x) => x.name))];
        want.push({
          input: {
            role,
            kind: 'train',
            ref: stop.ref,
            coaches: null,
            sectors: secs,
            target: [],
            crowd: null,
            cls: 2,
            ambient: true,
          },
          at: [p[0], p[1]],
        });
      }
    }
    const keyNow =
      want.map((w) => w.input.ref + w.input.role + w.at.map(Math.round)).join('|') + (dark() ? 'd' : 'l') + S;
    if (keyNow === ambientKey) return;
    ambientKey = keyNow;
    freeTrains(ambient);
    ambient = [];
    for (const w of want) {
      const layout = layoutTrain(model, w.input.ref, {
        coaches: null,
        sectors: w.input.sectors,
        approx: true,
        around: w.at,
        maxLen: AMBIENT_M,
      });
      if (!layout?.cars.length) continue;
      const t = makeTrain(w.input, layout);
      scene.add(t.group);
      ambient.push(t);
    }
    labelsDirty = true;
    request();
  }
  const singlePass = (o: Obj) =>
    o.traverse((x: SolidDrawn) =>
      matsOf(x).forEach((m) => {
        if (m.transparent && m.side === DoubleSide) m.forceSinglePass = true;
      }),
    );
  const trainFrame = (): V3[] =>
    trains.flatMap((tr) => {
      const t = new Set(tr.input.target),
        on = tr.layout.cars.filter((c) => t.has(c.idx));
      return (on.length ? on : tr.layout.cars).flatMap((c) => [
        V(c.a[0], c.a[1], 0, tr.y + 4.6),
        V(c.b[0], c.b[1], 0, tr.y),
      ]);
    });
  const doorPaths = (pts: V3[]): V3[][] =>
    trains.flatMap((tr) => {
      const d = tr.input.door;
      if (!d) return [];
      const lv = zOf(tr.layout.level) * S,
        spot = V(d.xy[0], d.xy[1], 0, lv + ROUTE_Y),
        inside = V(d.inside[0], d.inside[1], 0, lv + 1.3);
      const end = tr.input.role === 'board' ? pts.at(-1) : pts[0],
        path = end && end.distanceTo(spot) < 12 ? [end, spot, inside] : [spot, inside];
      return [tr.input.role === 'board' ? path : path.reverse()];
    });
  // Camera & Labels
  let anim: ((now: number) => void) | null = null;
  function frame(
    pts: V3[],
    { elev = 42, yaw = null, pad = 1.25 }: { elev?: number; yaw?: number | null; pad?: number } = {},
  ) {
    const box = new Box3().setFromPoints(pts),
      centre = box.getCenter(v3()),
      size = box.getSize(v3());
    const r = Math.max(25, Math.hypot(size.x, size.z) / 2 + size.y / 2) * pad,
      d = sub3(pts.at(-1)!, pts[0]);
    const az = yaw != null ? yaw * RAD : Math.hypot(d.x, d.z) > 2 ? Math.atan2(d.x, d.z) + Math.PI / 2 : Math.PI / 4;
    const e = elev * RAD,
      seen = Math.max(0.3, (viewH - inset.top - inset.bottom) / viewH),
      aspect = camera.aspect / seen;
    const dist =
      (r / Math.sin(Math.atan(Math.tan((camera.fov * RAD) / 2) * seen))) *
      (aspect < 1 ? 1 / Math.max(0.55, aspect) : 1);
    flyTo(
      v3(
        centre.x + dist * Math.cos(e) * Math.sin(az),
        centre.y + dist * Math.sin(e),
        centre.z + dist * Math.cos(e) * Math.cos(az),
      ),
      centre,
    );
  }
  function flyTo(pos: V3, target: V3) {
    const p0 = camera.position.clone(),
      t0 = controls.target.clone(),
      start = performance.now();
    anim = (now) => {
      const k = Math.min(1, (now - start) / 650),
        e = k < 0.5 ? 2 * k * k : 1 - Math.pow(-2 * k + 2, 2) / 2;
      camera.position.lerpVectors(p0, pos, e);
      controls.target.lerpVectors(t0, target, e);
      if (k >= 1) anim = null;
    };
    request();
  }
  let labels: SolidLabel[] = [],
    staticLabels: SolidLabel[] = [],
    stepLabels: SolidLabel[] = [];
  let labelsDirty = true,
    beacon: SolidLabel | null = null,
    beaconRides = false,
    staticKey = '',
    buildN = 0,
    routeN = 0,
    trainsN = 0;
  type SolidAdd = (
    text: string,
    x: number,
    y: number,
    z: number,
    cls: string,
    prio: number,
    o?: SolidLabelOptions,
  ) => SolidLabel;
  const kindName = (k: StationRouteStep['kind']) => KIND_NAME[k] || k;
  const levelTag = (l: number) => (Math.round(l) > 0 ? '+' : Math.round(l) < 0 ? '−' : '') + Math.abs(Math.round(l));
  const levelExact = (l: number) => ((r) => (r > 0 ? '+' : r < 0 ? '−' : '') + Math.abs(r))(Math.round(l * 10) / 10);
  const arrowOf = (s: StationRouteStep) =>
    s.dir === 'up'
      ? '↑'
      : s.dir === 'down'
        ? '↓'
        : Math.round(s.toLevel) > Math.round(s.level)
          ? '↑'
          : Math.round(s.toLevel) < Math.round(s.level)
            ? '↓'
            : '';
  const floorChange = (s: StationRouteStep) => !isWalk(s.kind) && Math.round(s.toLevel) !== Math.round(s.level);
  const levelName = (l: number) => {
    const lv = levelById.get(l) || levelById.get(Math.sign(l) * Math.round(Math.abs(l)));
    return lv ? `${levelExact(lv.id)}${lv.name ? ' ' + lv.name : ''}` : levelExact(l);
  };
  const endWords = (): (string | { name: string })[] => {
    const s = route?.toStop;
    if (!s) return ['Destination'];
    if (s.mode === 'train' && s.ref) return [`Platform ${s.ref}`];
    return [
      `${s.mode === 'tram' ? 'Tram' : 'Bus'} `,
      { name: String(s.name).replace(/^[^,]*,\s*/, '') },
      s.ref ? ' ' + s.ref : '',
    ];
  };
  const nearRoute = (x: number, y: number) =>
    route && route.points.length > 1 ? lineDist(x, y, route.points) : Infinity;
  const manoeuvre = () => {
    if (!route || stepIdx < 0) return -1;
    if (!isWalk(route.steps[stepIdx].kind)) return stepIdx;
    for (let k = stepIdx + 1; k < route.steps.length; k++) if (floorChange(route.steps[k])) return k;
    return -1;
  };
  const stepTop = (i: number) =>
    Math.max(...route!.points.slice(route!.steps[i].from, route!.steps[i].to + 1).map((p) => zOf(p[2]) * S + ROUTE_Y));
  const aheadOf = (i: number) => {
    if (!route || i <= stepIdx) return 0;
    const at =
      here != null && (playing || (user.mode === 'route' && user.step === stepIdx))
        ? here
        : route.dists[route.steps[stepIdx].from];
    return Math.max(0, route.dists[route.steps[i].from] - at);
  };
  const beaconHtml = (i: number) => {
    const s = route!.steps[i],
      ahead = aheadOf(i);
    return (
      (ahead > 4
        ? `<em>In ${ahead < 100 ? Math.max(5, Math.round(ahead / 5) * 5) : Math.round(ahead / 10) * 10} m</em> `
        : '') +
      `<b>${escHtml(kindName(s.kind))} ${arrowOf(s)}</b>${Math.round(s.toLevel) !== Math.round(s.level) ? ' ' + escHtml(levelName(s.toLevel)) : ''}`
    );
  };
  const refreshBeacon = () => {
    if (labelsDirty || !beacon || beacon.step == null) return;
    const html = beaconHtml(beacon.step);
    if (beacon.el.innerHTML !== html) beacon.el.innerHTML = html;
  };
  function makeLabels() {
    const keyNow = `${buildN}|${routeN}|${trainsN}|${pov}`;
    stepLabels.forEach((L) => L.el.remove());
    [stepLabels, beacon, occAt] = [[], null, 0];
    let into: SolidLabel[] = stepLabels;
    const add: SolidAdd = (text, x, y, z, cls, prio, o = {}) => {
      const el = elDiv('sx-label ' + cls);
      if (o.html) el.innerHTML = o.html;
      else if (o.words) el.replaceChildren(...o.words.map((p) => (typeof p === 'string' ? p : asWritten(p.name))));
      else el.textContent = text;
      if (o.name) el.translate = false;
      el.style.display = 'none';
      labelsEl.appendChild(el);
      const L: SolidLabel = Object.assign({ el, pos: V(x, y, z, o.up || 2.4), prio, z, vis: false }, o);
      if (pov) L.room = roomAt(x, y, levelOfZ(z));
      into.push(L);
      return L;
    };
    if (keyNow !== staticKey) {
      staticKey = keyNow;
      staticLabels.forEach((L) => L.el.remove());
      into = staticLabels = [];
      const used = new Set(route ? route.points.map((p) => Math.round(p[2])) : []);
      for (const lv of levels)
        if (onLevel(lv.id) && !pov) {
          const big = slabsIn(lv.id).sort((a, b2) => b2.rings[0].length - a.rings[0].length)[0];
          if (!big) continue;
          const corner = big.rings[0].reduce((m, p) => (p[0] - p[1] < m[0] - m[1] ? p : m), big.rings[0][0]);
          add(`${levelExact(lv.id)}  ${lv.name}`, corner[0], corner[1], lv.z, 'sx-level', 60, { up: 0.6 });
        }
      for (const l of solid.labels) {
        if (!keep(levelOfZ(l.z), l.x, l.y)) continue;
        if (l.kind === 'platform') {
          const sel = l.text === opts.platformRef;
          add(
            l.text,
            l.x,
            l.y,
            l.z,
            sel ? 'sx-plat sx-selected' : 'sx-plat',
            sel ? 95 : used.has(Math.round(levelOfZ(l.z))) ? 70 : 45,
          );
        } else if (l.kind === 'place' || l.kind === 'entrance')
          add(l.text, l.x, l.y, l.z, l.kind === 'place' ? 'sx-place' : 'sx-entr', l.kind === 'place' ? 55 : 50, {
            words: placeWords(l.text),
          });
        else if (l.kind === 'sector') add(l.text, l.x, l.y, l.z, 'sx-sector', 25, { near: 140 });
      }
      for (const p of solid.pins)
        if (p.name && keep(p.level, p.x, p.y))
          add(p.name, p.x, p.y, p.z, 'sx-pin sx-' + p.kind, 15, { near: 110, up: 2.9, name: true });
      const named = new Set<string>();
      for (const sh of solid.shell) {
        if (!sh.name || sh.kind !== 'building' || named.has(sh.name) || !aroundIn(sh.ring)) continue;
        named.add(sh.name);
        const [ax, ay] = sh.ring.reduce(([sx, sy], [x, y]) => [sx + x, sy + y], [0, 0]);
        add(sh.name, ax / sh.ring.length, ay / sh.ring.length, sh.base, 'sx-landmark', 20, {
          near: 220,
          up: 1.5,
          name: true,
        });
      }
      if (route) {
        const pts = route.points;
        add('Start', pts[0][0], pts[0][1], zOf(pts[0][2]), 'sx-start', 100, { up: 3.2 });
        add('', pts.at(-1)![0], pts.at(-1)![1], zOf(pts.at(-1)![2]), 'sx-end', 100, { up: 3.2, words: endWords() });
        for (const q of model.pois || [])
          if (used.has(Math.round(q.level)) && nearRoute(q.xy[0], q.xy[1]) <= POI_M)
            add(POI_NAME[q.kind] || q.kind, q.xy[0], q.xy[1], zOf(q.level), 'sx-poi sx-poi-' + q.kind, 40, {
              near: 160,
              up: 2.2,
            });
      }
      trains.forEach((tr) => trainLabels(tr, add));
    }
    into = stepLabels;
    if (route) {
      const pts = route.points,
        man = manoeuvre();
      route.steps.forEach((s, i) => {
        if (i === man || !floorChange(s)) return;
        const p = pts[s.from];
        add(
          `${kindName(s.kind)} ${arrowOf(s)} ${levelExact(s.toLevel)}`,
          p[0],
          p[1],
          zOf(p[2]),
          'sx-step sx-chip',
          80,
          { up: 3.0, step: i },
        );
      });
      if (man >= 0) {
        const s = route.steps[man],
          p = pts[s.from];
        beacon = add(kindName(s.kind), p[0], p[1], zOf(p[2]), 'sx-step sx-on sx-beacon sx-k-' + s.kind, 99, {
          up: 3.4,
          step: man,
          html: beaconHtml(man),
        });
        beaconRides = man === stepIdx;
      }
    }
    labels = staticLabels.concat(stepLabels).sort((a, b2) => b2.prio - a.prio);
    labelsDirty = false;
  }
  function trainLabels(t: SolidTrain, add: SolidAdd) {
    const tg = new Set(t.input.target),
      z = zOf(t.layout.level),
      mid = (c: TrainCar) => [(c.a[0] + c.b[0]) / 2, (c.a[1] + c.b[1]) / 2];
    if (t.layout.kind !== 'train') {
      const title = t.input.title || (t.layout.kind === 'tram' ? 'Tram' : 'Bus'),
        [x, y] = mid(t.layout.cars[Math.floor(t.layout.cars.length / 2)]);
      return void add(title, x, y, z, 'sx-coach sx-vehicle', t.input.role === 'board' ? 93 : 91, {
        up: 4.6,
        html: `<b>${escHtml(title)}</b> <em>${t.input.role === 'board' ? 'get on' : 'you arrive'} · approximate</em>`,
      });
    }
    for (const car of t.layout.cars) {
      const c = car.coach;
      if (!c || c.kind === 'loco' || c.kind === 'luggage' || c.kind === 'other') continue;
      const on = tg.has(car.idx),
        name =
          c.kind === 'restaurant'
            ? 'Restaurant'
            : c.kind === 'sleeper'
              ? 'Sleeper'
              : c.cls === 12
                ? '1 | 2'
                : String(c.cls || '');
      const [x, y] = mid(car),
        off = on && t.input.role === 'alight' ? ' sx-off' : '';
      const cls = `sx-coach${on ? ' sx-on' + off : ''}${c.cls === 1 || c.cls === 12 ? ' sx-c1' : ''}${c.closed ? ' sx-closed' : ''}`;
      const note = c.closed ? ' <em>closed</em>' : c.declassed ? ' <em>open to all</em>' : '';
      add(name, x, y, z, cls, on ? 96 : 34, { up: 5.3, near: on ? undefined : 190, html: `<b>${name}</b>${note}` });
    }
    const on = t.layout.cars.filter((c) => tg.has(c.idx));
    if (on.length) {
      const secs = t.input.sector ? [t.input.sector] : [...new Set(on.flatMap((c) => c.coach?.sectors || []))].sort(),
        [x, y] = mid(on[Math.floor((on.length - 1) / 2)]);
      const where = secs[0] ? ` · sector ${secs.length > 1 ? secs[0] + '–' + secs.at(-1) : secs[0]}` : '';
      add(
        t.input.role === 'board'
          ? `${t.input.nearest ? 'Nearest door' : 'Get on here'}${where}`
          : `You get off here${where}`,
        x + t.layout.side[0] * 3,
        y + t.layout.side[1] * 3,
        z,
        'sx-board' + (t.input.role === 'alight' ? ' sx-off' : ''),
        99,
        { up: 1.4 },
      );
    } else if (!t.input.coaches && t.input.sectors.length) {
      const [x, y] = mid(t.layout.cars[Math.floor(t.layout.cars.length / 2)]),
        s = t.input.sectors;
      add(
        `Train stops in sector${s.length > 1 ? 's ' + s[0] + '–' + s.at(-1) : ' ' + s[0]}`,
        x,
        y,
        z,
        'sx-coach sx-on',
        92,
        { up: 5.3 },
      );
    }
  }
  const tmp = v3();
  let occAt = 0,
    occTimer = 0;
  function wallBetween(ax: number, ay: number, bx: number, by: number, level: number, room: number, wholeSeg = false) {
    const W = wallIndex.get(level);
    if (!W) return false;
    const dx = bx - ax,
      dy = by - ay,
      L = Math.hypot(dx, dy);
    if (L < (wholeSeg ? 0.01 : 1)) return false;
    const k = wholeSeg ? 1 : Math.max(0, (L - 0.8) / L),
      qx = ax + dx * k,
      qy = ay + dy * k;
    return inSegBox(
      W,
      ax,
      ay,
      qx,
      qy,
      (i) =>
        !((room >= 0 && W.tags[i] === room) || (!wholeSeg && W.tags[i] === KEEP_OFF)) &&
        crosses(ax, ay, qx, qy, ...W.seg(i)),
    );
  }
  function cutHere(p: THREE.Vector3) {
    for (let i = 0; i < CUT.uN.value; i++)
      if (p.y - 2 > CUT.uSegY.value[i]) {
        const s = CUT.uSeg.value[i];
        if (segDist(p.x, p.z, s.x, s.y, s.z, s.w) < CUT.uSegR.value[i]) return true;
      }
    return false;
  }
  function placeLabels() {
    if (labelsDirty) makeLabels();
    const rider = pov
      ? null
      : playing && walker
        ? walker.position
        : user.mode === 'route' && user.step === stepIdx && youAt
          ? youAt
          : null;
    if (beacon && beaconRides && rider) beacon.pos.copy(rider).setY(rider.y + 3.4);
    const w = viewW,
      h = viewH,
      camDist = camera.position.distanceTo(controls.target),
      shown: Box4[] = [];
    const now = performance.now(),
      check = pov && now - occAt > 250;
    if (check) occAt = now;
    else if (pov && !occTimer)
      occTimer = later(260, () => {
        occTimer = 0;
      });
    const eyeFloor = camera.position.y - EYE,
      eyeLevel = pov ? levelOfZ(eyeFloor / S) : 0,
      ex = camera.position.x + cx,
      ey = -camera.position.z + cy,
      inCar = !!car?.visible;
    const focused = playing || pov,
      stepping = stepIdx >= 0,
      cap = !route ? 12 : focused ? 4 : stepping ? 6 : 8,
      least = !route ? 0 : focused ? 80 : stepping ? 56 : 41;
    for (const L of labels) {
      let ok =
        !inCar &&
        L.prio >= least &&
        !(
          pov &&
          L.prio < 99 &&
          (Math.abs(L.z * S - eyeFloor) > 2.8 || camera.position.distanceTo(L.pos) > (L.near ? 45 : 90))
        );
      if (ok) {
        tmp.copy(L.pos).project(camera);
        ok =
          tmp.z < 1 && Math.abs(tmp.x) < 1.05 && Math.abs(tmp.y) < 1.05 && !(L.near && camDist > L.near * 2.2 && !pov);
      }
      if (ok && check && L.prio < 99)
        L.behind = wallBetween(ex, ey, L.pos.x + cx, -L.pos.z + cy, eyeLevel, L.room ?? -1);
      const x = ((tmp.x + 1) / 2) * w,
        y = ((1 - tmp.y) / 2) * h;
      if (
        ok &&
        ((pov && L.behind) ||
          L.z * S > CUT.uCutY.value ||
          (L.prio < 80 && cutHere(L.pos)) ||
          y > h - inset.bottom + 6 ||
          y < inset.top - 4)
      )
        ok = false;
      if (ok) {
        const r: Box4 = [x - 60, y - 16, x + 60, y + 4];
        if (shown.length >= cap && L.prio < 99) ok = false;
        else if (shown.some((s) => !(r[2] < s[0] || r[0] > s[2] || r[3] < s[1] || r[1] > s[3]))) ok = L.prio >= 99;
        if (ok) shown.push(r);
      }
      if (ok !== L.vis) [L.vis, L.el.style.display] = [ok, ok ? '' : 'none'];
      if (ok) {
        const tf = `translate3d(${x.toFixed(1)}px, ${y.toFixed(1)}px, 0) translate(-50%, -100%)`;
        if (tf !== L.tf) L.el.style.transform = L.tf = tf;
      }
    }
  }
  // Render loop, resize & insets
  let pending = false,
    disposed = false,
    raf = 0,
    compiling = true,
    glowTimer = 0,
    glowTick = false,
    viewW = 1,
    viewH = 1;
  const skyCol = col3(),
    underCol = col3(),
    frustum = new Frustum(),
    projScreen = new Matrix4(),
    GLOW_MS = 70,
    inset = { top: 0, bottom: 0 };
  const request = () => {
    if (!pending && !disposed) [pending, raf] = [true, requestAnimationFrame(render)];
  };
  function render(now: number) {
    pending = false;
    if (compiling) return;
    const tick = glowTick;
    glowTick = false;
    anim?.(now);
    if (playing) playFrame(now);
    const moving = pov && playing ? (camera.lookAt(controls.target), false) : controls.update();
    const dist = camera.position.distanceTo(controls.target),
      near = pov ? 0.15 : clamp(dist / 250, 0.2, 1.5),
      far = pov ? FOG_FAR + 30 : dist + 2500;
    if (pov && scene.background instanceof Color && scene.fog instanceof Fog) {
      scene.background.copy(skyCol).lerp(underCol, clamp((0.8 - (camera.position.y - EYE) / S) / 2.6, 0, 1));
      scene.fog.color.copy(scene.background);
    }
    if (Math.abs(camera.near - near) > 0.05 || Math.abs(camera.far - far) > 200) {
      [camera.near, camera.far] = [near, far];
      camera.updateProjectionMatrix();
    }
    let glowing = false;
    if (trains.length || ambient.length) {
      camera.updateMatrixWorld();
      frustum.setFromProjectionMatrix(projScreen.multiplyMatrices(camera.projectionMatrix, camera.matrixWorldInverse));
      holoTime.value = now / 1000;
      for (const tr of trains.concat(ambient)) {
        tr.group.visible = CUT.uCutY.value > tr.y + 1;
        glowing ||=
          tr.group.visible && !stillMotion && document.visibilityState === 'visible' && frustum.intersectsBox(tr.box);
        if (tr.zone) tr.zone.opacity = stillMotion ? 0.85 : 0.55 + 0.35 * (0.5 + 0.5 * Math.sin(now / 380));
      }
    }
    CUT.uEye.value.copy(camera.position);
    CUT.uFocus.value.copy(controls.target);
    CUT.uXR.value = !pov && ((mode.kind === 'step' && stepIdx >= 0) || playing || following) ? XRAY_R : 0;
    CUT.uXY.value =
      Math.max(controls.target.y, route && stepIdx >= 0 && !following ? stepTop(stepIdx) : -Infinity) + 1.5;
    renderer.render(scene, camera);
    if (!tick || anim || moving || labelsDirty || playing) placeLabels();
    if (anim || moving || playing) request();
    else if (glowing && !glowTimer)
      glowTimer = later(GLOW_MS, () => {
        [glowTimer, glowTick] = [0, true];
      });
  }
  const onVisible = () => {
      if (document.visibilityState === 'visible') request();
    },
    onRestored = () => request();
  document.addEventListener('visibilitychange', onVisible);
  renderer.domElement.addEventListener('webglcontextrestored', onRestored);
  controls.addEventListener('change', request);
  controls.addEventListener('start', () => {
    [manualAt, anim] = [performance.now(), null];
    if (isPlaying()) pause();
    if (following) follow(false);
  });
  function applyInsets() {
    const dy = pov ? 0 : Math.round((Math.min(inset.bottom, viewH * 0.7) - Math.min(inset.top, viewH * 0.4)) / 2);
    if (dy) camera.setViewOffset(viewW, viewH, 0, dy, viewW, viewH);
    else camera.clearViewOffset();
    camera.updateProjectionMatrix();
    request();
  }
  function resize() {
    const w = mount.clientWidth || window.innerWidth,
      h = mount.clientHeight || window.innerHeight;
    renderer.setSize(w, h, false);
    [viewW, viewH, renderer.domElement.style.width, renderer.domElement.style.height, camera.aspect] = [
      w,
      h,
      w + 'px',
      h + 'px',
      w / h,
    ];
    applyInsets();
  }
  function setInsets(o: { top?: number; bottom?: number }) {
    const top = Math.max(0, o.top ?? inset.top),
      bottom = Math.max(0, o.bottom ?? inset.bottom);
    if (Math.abs(top - inset.top) < 2 && Math.abs(bottom - inset.bottom) < 2) return;
    [inset.top, inset.bottom, labelsDirty] = [top, bottom, true];
    applyInsets();
  }
  const ro = new ResizeObserver(resize),
    mq = matchMedia('(prefers-color-scheme: dark)');
  ro.observe(mount);
  const redrawTrains = () => trains.map((t) => t.input).forEach((inp) => drawTrain(inp));
  const rebuild = (withFix = false) => {
    build();
    redrawTrains();
    syncAmbient();
    if (withFix) replayFix();
  };
  const onScheme = () => {
    if (look13) {
      // (petrol is another one in the dark)
      const walks = walker?.visible;
      [you, walker] = [dropGroup(you), dropGroup(walker)];
      if (walks) ensureWalker();
    }
    rebuild(look13);
    request();
  };
  mq.addEventListener('change', onScheme);
  // Pucks & live user position
  function puck(fillCol: number, ring: number, arrow: number | null) {
    const g = new Group(),
      top = <M extends Mat>(m: M) => Object.assign(m, { depthTest: false, depthWrite: false, transparent: true });
    const parts: [Geo, Mat][] = [
      ...(arrow != null
        ? [
            [
              bufGeo([3.1, 0, 0, 1.2, 0, 1.25, 1.2, 0, -1.25], undefined, undefined, false),
              top(basic({ color: arrow, side: DoubleSide, opacity: 0.9, forceSinglePass: true })),
            ] as [Geo, Mat],
          ]
        : []),
      [flatX(new CircleGeometry(1.45, 28)), top(basic({ color: ring }))],
      [flatX(new CircleGeometry(1.05, 28)), top(basic({ color: fillCol }))],
    ];
    parts.forEach(([geo, m], k) => addMesh(g, geo.translate(0, 0.05 * k, 0), m, 12 + k));
    return g;
  }
  const MANUAL_MS = 20e3,
    ON_WAY_M = 25,
    MAX_ACC = 40;
  let user: SolidUserState = { visible: false, follow: false },
    you: Grp | null = null,
    accDisc: THREE.Mesh | null = null,
    youAt: V3 | null = null;
  let snapPrev: StationRouteSnap | null = null,
    onWayAt = 0,
    cand = -1,
    candN = 0,
    manualAt = -Infinity,
    following = false;
  let here: number | null = null,
    lastFix: SolidUserIn | null = null;
  const syncUser = () => {
    opts.onUser?.(user);
    request();
  };
  const stopFor3d = () => {
    if (pov) setPov(false);
    if (isPlaying()) pause();
  };
  function setUser(u: SolidUserIn | null | undefined) {
    const now = performance.now();
    lastFix = u || null;
    const hideUser = (state: SolidUserState) => {
      [user, youAt, here] = [state, null, playing ? here : null];
      if (you) you.visible = false;
      refreshBeacon();
      syncUser();
    };
    if (!u || (!u.xy && !u.ll)) return hideUser({ visible: false, follow: following });
    const xy = u.xy || SR.toLocal(model, u.ll!),
      acc = Math.max(1, u.accuracy != null && isFinite(u.accuracy) ? u.accuracy : 25);
    const bx = Math.max(b[0] - xy[0], 0, xy[0] - b[2]),
      by = Math.max(b[1] - xy[1], 0, xy[1] - b[3]);
    if (Math.hypot(bx, by) > 150)
      return hideUser({ visible: false, outside: true, far: Math.hypot(xy[0] - cx, xy[1] - cy), follow: following });
    const sn =
      route && !route.same
        ? SR.snap(model, route, xy, {
            ...(snapPrev
              ? { along: snapPrev.along, index: snapPrev.index, t: snapPrev.t, progress: snapPrev.progress }
              : {}),
            ...(u.levelSure && u.level != null ? { level: u.level } : {}),
          })
        : null;
    const sameFloor =
      !sn ||
      !(u.levelSure && u.level != null) ||
      Math.abs(sn.point[2] - u.level) < 0.6 ||
      !isWalk(route!.steps[sn.step]?.kind ?? 'walk');
    const onWay = !!sn && sameFloor && acc <= MAX_ACC && sn.dist <= Math.max(10, Math.min(acc, ON_WAY_M));
    const level =
      u.level ?? (onWay ? sn!.point[2] : (user.level ?? (route && stepIdx >= 0 ? route.steps[stepIdx].level : 0)));
    if (onWay) [snapPrev, onWayAt, here] = [sn, now, playing ? here : sn!.along];
    else if (!playing) here = null;
    if (onWay && !isPlaying() && now - manualAt > MANUAL_MS) {
      const st = sn!.step;
      if (st !== stepIdx) {
        [candN, cand] = [st === cand ? candN + 1 : 1, st];
        if (candN >= 2 || (st > stepIdx && sn!.along - route!.dists[route!.steps[st].from] > 3)) cue(st);
      } else candN = 0;
    }
    user = {
      visible: true,
      x: xy[0],
      y: xy[1],
      level: u.level ?? null,
      levelProb: u.levelProb ?? null,
      levelProbs: u.levelProbs || null,
      sure: !!u.levelSure,
      acc,
      mode: onWay ? 'route' : 'free',
      step: onWay ? sn!.step : undefined,
      offRouteSec: onWay || !onWayAt ? 0 : Math.round((now - onWayAt) / 1000),
      follow: following,
    };
    if (!you) {
      you = puck(pal().you, 0xffffff, pal().you);
      accDisc = addMesh(
        you,
        flatX(new CircleGeometry(1, 40)),
        basic({ color: pal().you, transparent: true, opacity: pal().youArea, depthWrite: false }),
        9,
      );
      scene.add(you);
    }
    youAt = V(xy[0], xy[1], zOf(level), 0.3);
    you.position.copy(youAt);
    you.visible = true;
    accDisc!.scale.setScalar(Math.min(acc, 60));
    you.children[0].visible = u.heading != null && isFinite(u.heading);
    if (you.children[0].visible) you.rotation.y = Math.PI / 2 - u.heading! * RAD;
    if (following) aimYou();
    refreshBeacon();
    syncUser();
  }
  const cutStep = (s: StationRouteStep, all: V3[], R = CUT_R) =>
    cutAlong(all.slice(Math.max(0, s.from - 3), Math.min(all.length, s.to + 4)), R);
  function cue(i: number) {
    if (!route) return;
    [stepIdx, mode, cand, candN] = [i, { kind: 'step' }, -1, 0];
    if (pov) noCut();
    else cutStep(route.steps[i], routePoints(), playing ? PLAY_CUT_R : CUT_R);
    drawActive();
    finishView();
  }
  function aimYou(fixedDist?: number) {
    if (!youAt) return;
    const off = sub3(camera.position, controls.target);
    if (off.length() < 1 || off.y < 5) off.set(-0.45, 0.8, 0.4);
    off.setLength(fixedDist ?? clamp(off.length(), 40, 110));
    flyTo(youAt.clone().add(off), youAt.clone());
  }
  function follow(on: boolean) {
    if (on) stopFor3d();
    [following, user] = [!!on, { ...user, follow: !!on }];
    if (following) aimYou();
    syncUser();
  }
  function locate() {
    if (!youAt) return;
    stopFor3d();
    aimYou(80);
  }
  // Play-through & First-person POV
  const PLAY_SPEED = 6,
    CHASE_D = 80,
    CHASE_E = 56 * RAD,
    PLAY_CUT_R = 30,
    CLEAR_M = 0.65,
    EYE = 1.65,
    POV_SPEED = 3.5,
    MAX_PITCH = Math.tan(20 * RAD),
    FOG_FAR = 110;
  const CAR_D = 1.6,
    CAR_W = 1.4,
    CAR_H = 2.3,
    CAR_BACK = 0.3,
    LIFT_FOV = 64,
    POV_FOV = 38;
  const CTRL_3D = {
    minDistance: 15,
    maxDistance: 1600,
    maxPolarAngle: Math.PI * 0.49,
    minPolarAngle: 0,
    enablePan: true,
    enableZoom: true,
    enabled: true,
  };
  const CTRL_POV = {
    minDistance: 0.01,
    maxDistance: 1e4,
    maxPolarAngle: Math.PI * 0.95,
    minPolarAngle: Math.PI * 0.05,
    enablePan: false,
    enableZoom: false,
  };
  let playing = false,
    playT = 0,
    playLast = 0,
    playEnd = 0,
    timeline: PlayPiece[] = [],
    walker: Grp | null = null;
  let heading = 0,
    labelTick = 0,
    stepper = 0,
    cueNext = false,
    pov = false,
    povS = 2.2,
    stale = false;
  let car: Grp | null = null,
    carShow: { canvas: HTMLCanvasElement; tex: THREE.CanvasTexture; said: string } | null = null;
  const povDir = v3(1, 0, 0),
    isPlaying = () => playing || !!stepper;
  const pieceOf = (i: number) => timeline.find((x) => x.i === i),
    clampStep = (i: number) => clamp(i, 0, route!.steps.length - 1);
  const chasePos = (p: V3, h: number) =>
    v3(
      p.x - Math.cos(h) * CHASE_D * Math.cos(CHASE_E),
      p.y + CHASE_D * Math.sin(CHASE_E),
      p.z - Math.sin(h) * CHASE_D * Math.cos(CHASE_E),
    );
  const eyeAt = (p: V3) => v3(p.x, p.y - ROUTE_Y + EYE, p.z),
    syncCar = () => car?.position.set(camera.position.x, camera.position.y - EYE, camera.position.z);
  const aimEye = (eye: V3) => {
    camera.position.copy(eye);
    controls.target.copy(eye).addScaledVector(povDir, 0.6);
  };
  const setFov = (fov: number) => {
    [camera.fov, labelsDirty] = [fov, true];
    camera.updateProjectionMatrix();
  };
  const ensureWalker = () => {
    if (!walker) scene.add((walker = puck(pal().route, pal().walkerRing, pal().routeCase)));
    walker.visible = true;
  };
  const settle = () => {
    controls.enableDamping = false;
    controls.update();
    controls.enableDamping = true;
  };
  function buildTimeline() {
    timeline = [];
    if (!route) return;
    let t = 0;
    route.steps.forEach((s, i) => {
      if (s.kind === 'arrive' || s.to <= s.from) return;
      const conn = s.kind !== 'walk';
      const d = pov
        ? clamp((s.seconds || 0) / POV_SPEED, conn ? 3 : 1.5, conn ? 14 : 30)
        : clamp((s.seconds || 0) / PLAY_SPEED, conn ? 2.5 : 1.2, conn ? 5 : 9);
      const idx = [s.from],
        cum = [0];
      for (let k = s.from + 1; k <= s.to; k++) {
        const p = route!.points[k - 1],
          q = route!.points[k];
        idx.push(k);
        cum.push(cum.at(-1)! + Math.hypot(q[0] - p[0], q[1] - p[1], zOf(q[2]) - zOf(p[2])));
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
    const seg = pc.cum[k + 1] - pc.cum[k],
      u = seg > 0 ? clamp((L - pc.cum[k]) / seg, 0, 1) : 1;
    const a = route!.points[pc.idx[k]],
      q = route!.points[pc.idx[Math.min(k + 1, pc.idx.length - 1)]],
      lv = a[2] + (q[2] - a[2]) * u;
    const da = route!.dists[pc.idx[k]],
      db = route!.dists[pc.idx[Math.min(k + 1, pc.idx.length - 1)]];
    const p = V(a[0] + (q[0] - a[0]) * u, a[1] + (q[1] - a[1]) * u, zOf(lv), ROUTE_Y);
    return {
      p,
      i: pc.i,
      along: da + (db - da) * u,
      dir: Math.hypot(q[0] - a[0], q[1] - a[1]) > 0.3 ? yawXZ(q[0] - a[0], q[1] - a[1]) : null,
    };
  }
  function play() {
    if (!route || route.same || isPlaying()) return;
    manualAt = performance.now();
    if (following) follow(false);
    if (stillMotion) {
      const go = (i: number) => (pov ? povJump(i) : step(i));
      stepper = window.setInterval(
        () => (!route || stepIdx >= route.steps.length - 1 ? pause() : go(stepIdx + 1)),
        3500,
      );
      if (stepIdx < 0 || stepIdx >= route.steps.length - 1) go(0);
      else changed();
      return;
    }
    buildTimeline();
    if (!timeline.length) return;
    const pc = pieceOf(stepIdx),
      resumed = playT > 0 && playT < playEnd && !!pc && playT >= pc.t0 && playT < pc.t1;
    if (!resumed) playT = pc ? pc.t0 : 0;
    [playing, playLast, cueNext] = [true, performance.now(), true];
    if (pov) {
      if (resumed) camera.getWorldDirection(povDir);
      else aimAlong(pieceOf(poseAt(playT).i)!.idx[0]);
      [controls.enabled, anim] = [false, null];
      return request();
    }
    ensureWalker();
    const p0 = poseAt(playT);
    heading = p0.dir ?? heading;
    flyTo(chasePos(p0.p, heading), p0.p.clone());
    request();
  }
  const clearStepper = () => {
    if (!stepper) return;
    clearInterval(stepper);
    stepper = 0;
  };
  function pause() {
    clearStepper();
    controls.enabled = true;
    liftHide();
    if (!playing) return changed();
    playing = false;
    if (pov) lookFrom(camera.position.clone());
    finishView(false);
  }
  function playFrame(now: number) {
    const dt = clamp((now - playLast) / 1000, 0, 0.1);
    [playLast, playT] = [now, Math.min(playEnd, playT + dt)];
    const done = playT >= playEnd,
      pose = poseAt(playT);
    here = pose.along;
    if (pose.dir != null) heading += wrapPi(pose.dir - heading) * Math.min(1, dt * 3.5);
    if (pose.i !== stepIdx || cueNext) {
      cueNext = false;
      cue(pose.i);
    } else if (now - labelTick > 400) {
      labelTick = now;
      refreshBeacon();
    }
    if (pov) {
      povLook(eyeAt(walkPos(pose)), pose.along, pose.dir == null, dt);
      const st = route!.steps[pose.i];
      if (st?.kind === 'elevator') liftShow(st, levelOfZ((pose.p.y - ROUTE_Y) / S));
      else liftHide();
      if (car?.visible) syncCar();
    } else {
      const wp = walkPos(pose);
      walker!.position.copy(wp).setY(wp.y - ROUTE_Y + 0.3);
      walker!.rotation.y = -heading;
      if (!anim) {
        const k = 1 - Math.exp(-dt * 2.5);
        controls.target.lerp(wp, k);
        camera.position.lerp(chasePos(wp, heading), k);
      }
    }
    if (!done) return;
    [playing, playT, here] = [false, 0, null];
    if (walker) walker.visible = false;
    if (pov) {
      liftHide();
      controls.enabled = true;
      alongPlatform();
      lookFrom(camera.position.clone());
      cue(route!.steps.length - 1);
    } else step(route!.steps.length - 1);
  }
  const startPov = (i: number) => {
    buildTimeline();
    povJump(i);
  };
  function setPov(on: boolean) {
    if (on === pov || (on && (!route || route.same))) return;
    halt();
    if (on) {
      [pov, povS, S, scene.fog] = [true, S, 1, new Fog(pal().bg, 16, FOG_FAR)];
      Object.assign(controls, CTRL_POV);
    } else leavePov();
    rebuild(true);
    applyInsets();
    labelsDirty = true;
    if (on) startPov(clampStep(stepIdx));
    else if (stepIdx >= 0) step(stepIdx);
    else whole();
    request();
  }
  function leavePov() {
    if (!pov) return;
    [pov, S, scene.fog, stale] = [false, povS, null, true];
    liftHide();
    Object.assign(controls, CTRL_3D);
    settle();
    camera.position.copy(controls.target).add(v3(-0.45, 0.8, 0.4).setLength(40));
  }
  function povJump(i: number) {
    if (!route) return;
    const st = route.steps[i],
      [x, y, l] = (isWalk(st.kind) && smoothAt(route.dists[st.from])) || route.points[st.from];
    aimAlong(st.from);
    playT = pieceOf(i)?.t0 ?? 0;
    if (st.kind === 'elevator' && stepper) liftShow(st, Math.round(st.level));
    else liftHide();
    lookFrom(eyeAt(V(x, y, zOf(l), ROUTE_Y)));
    cue(i);
  }
  function aimAlong(k0: number) {
    const [x, y] = route!.points[k0];
    for (let k = k0 + 1; k < route!.points.length; k++) {
      const [x2, y2] = route!.points[k];
      if (Math.hypot(x2 - x, y2 - y) > 1) return void povDir.set(x2 - x, 0, -(y2 - y)).normalize();
    }
    alongPlatform();
  }
  function lookFrom(eye: V3) {
    settle();
    aimEye(eye);
    anim = null;
    request();
  }
  function povLook(eye: V3, along: number, inLift: boolean, dt: number) {
    const L0 = route!.steps[stepIdx]?.kind !== 'walk' ? 2.5 : 7;
    let a: XYL | null = null;
    if (!inLift)
      for (const L of L0 > 2.5 ? [L0, 5, 3.5, 2.2] : [L0]) {
        a = smoothAt(along + L) || SR.pointAt(route!, along + L);
        if (
          !a ||
          Math.round(a[2]) !== levelOfZ((eye.y - EYE) / S) ||
          !wallBetween(eye.x + cx, -eye.z + cy, a[0], a[1], Math.round(a[2]), -1, true)
        )
          break;
      }
    if (a) {
      const want = V(a[0], a[1], zOf(a[2]), EYE).sub(eye),
        h = Math.hypot(want.x, want.z);
      if (h > 0.5) {
        const k = 1 - Math.exp(-dt * 3.5),
          yaw0 = Math.atan2(povDir.z, povDir.x),
          pitch0 = Math.asin(clamp(povDir.y, -1, 1));
        const yaw = yaw0 + wrapPi(Math.atan2(want.z, want.x) - yaw0) * k;
        const pitch = pitch0 + (clamp(Math.atan2(want.y, h), -Math.atan(MAX_PITCH), Math.atan(MAX_PITCH)) - pitch0) * k;
        povDir.set(Math.cos(pitch) * Math.cos(yaw), Math.sin(pitch), Math.cos(pitch) * Math.sin(yaw));
      }
    }
    aimEye(eye);
  }
  function alongPlatform() {
    const [x, y, l] = route!.points.at(-1)!,
      z = zOf(l),
      tr = trains.find((t) => t.input.role === 'board' && t.input.door);
    if (tr?.input.door) {
      const [ix, iy] = tr.input.door.inside,
        d = Math.hypot(ix - x, iy - y);
      if (d > 0.5 && d < 40) return void povDir.set(ix - x, 0, -(iy - y)).normalize();
    }
    let best = Infinity,
      dx = 0,
      dy = 0;
    for (const t of solid.tracks)
      if (Math.abs(t.z - z) <= 2)
        for (let k = 0; k + 1 < t.line.length; k++) {
          const [ax, ay] = t.line[k],
            [bx, by] = t.line[k + 1],
            d = segDist(x, y, ax, ay, bx, by);
          if (d < best) [best, dx, dy] = [d, bx - ax, by - ay];
        }
    if (best > 25 || !(dx || dy)) return;
    const along = v3(dx, 0, -dy).normalize();
    if (along.dot(povDir) < 0) along.negate();
    povDir.copy(along);
  }
  function liftCar(): Grp {
    if (car) return car;
    const g = new Group();
    const M = {
      steel: lambert({ color: 0xb9bec5, side: DoubleSide }),
      door: lambert({ color: 0x9ba2ab, side: DoubleSide }),
      dark: lambert({ color: 0x2b2e33, side: DoubleSide }),
      light: basic({ color: 0xfff8e6 }),
      rail: lambert({ color: 0x8c9198 }),
      glass: lambert({ color: 0xcfe6f2, transparent: true, opacity: 0.22, depthWrite: false, side: DoubleSide }),
    };
    const x0 = -CAR_BACK,
      x1 = CAR_D - CAR_BACK,
      xm = (x0 + x1) / 2,
      w = CAR_W / 2,
      DW = 0.9,
      DH = 1.95,
      x1e = x1 - 0.01,
      dh2 = DH - 1.25,
      hy = 1.05 + dh2 / 2;
    const specs: [number, number, number, number, number, number, keyof typeof M, boolean?][] = [
      [CAR_D, 0.04, CAR_W, xm, -0.02, 0, 'dark'],
      [CAR_D, 0.04, CAR_W, xm, CAR_H + 0.02, 0, 'steel'],
      [0.9, 0.01, 0.6, xm, CAR_H - 0.005, 0, 'light'],
      [0.03, CAR_H, CAR_W, x0, CAR_H / 2, 0, 'steel'],
      [0.05, 0.05, CAR_W - 0.2, x0 + 0.06, 0.92, 0, 'rail'],
      [0.03, CAR_H - DH, CAR_W, x1, DH + (CAR_H - DH) / 2, 0, 'steel'],
      [0.035, DH, 0.012, x1 - 0.02, DH / 2, 0, 'dark'],
      [0.03, 0.34, 0.12, x1 - 0.03, 1.15, -(DW / 2 + 0.13), 'dark'],
      [CAR_D, 1.0, 0.03, xm, 0.5, w, 'steel', true],
      [CAR_D, CAR_H - 1.0, 0.02, xm, 1.0 + (CAR_H - 1.0) / 2, w, 'glass', true],
      [0.04, CAR_H - 1.0, 0.05, x1 - 0.02, 1.0 + (CAR_H - 1.0) / 2, w, 'steel', true],
      [CAR_D - 0.2, 0.05, 0.05, xm, 0.92, w - 0.06, 'rail', true],
      [0.03, DH, (CAR_W - DW) / 2, x1, DH / 2, DW / 2 + (CAR_W - DW) / 4, 'steel', true],
      [0.025, 1.0, DW / 2 - 0.01, x1e, 0.5, DW / 4, 'door', true],
      [0.02, dh2, DW / 2 - 0.12, x1e, hy, DW / 4, 'glass', true],
      [0.025, 0.25, DW / 2 - 0.01, x1e, DH - 0.125, DW / 4, 'door', true],
      [0.025, dh2, 0.06, x1e, hy, DW / 2 - 0.03, 'door', true],
      [0.025, dh2, 0.05, x1e, hy, 0.03, 'door', true],
    ];
    for (const [sx, sy, sz, x, y, z, m, mir] of specs)
      for (const s of mir ? [1, -1] : [1]) addMesh(g, new BoxGeometry(sx, sy, sz).translate(x, y, z * s), M[m]);
    const canvas = Object.assign(document.createElement('canvas'), { width: 256, height: 96 }),
      tex = new CanvasTexture(canvas);
    tex.colorSpace = THREE.SRGBColorSpace;
    addMesh(
      g,
      new PlaneGeometry(0.5, 0.19).rotateY(-Math.PI / 2).translate(x1 - 0.02, DH + 0.13, 0),
      basic({ map: tex }),
    );
    [carShow, g.visible] = [{ canvas, tex, said: '' }, false];
    scene.add((car = g));
    return g;
  }
  function liftShow(st: StationRouteStep, now: number) {
    const arrow = arrowOf(st) || '↕',
      lvText = levelTag(now);
    const html =
      `<div class="sx-lift-car"><span class="sx-lift-arrow">${arrow}</span><span class="sx-lift-now">${escHtml(lvText)}</span>` +
      `<span class="sx-lift-to">Lift to <b>${escHtml(levelName(st.toLevel))}</b></span></div>`;
    if (liftEl.innerHTML !== html) liftEl.innerHTML = html;
    liftEl.hidden = false;
    if (!pov) return;
    const g = liftCar();
    if (!g.visible) {
      g.rotation.set(0, yawXZ(povDir.x, povDir.z), 0);
      [g.visible, povDir.y] = [true, 0];
      povDir.normalize();
      setFov(LIFT_FOV);
    }
    syncCar();
    if (carShow && carShow.said !== arrow + lvText) {
      carShow.said = arrow + lvText;
      const c = carShow.canvas.getContext('2d')!;
      fill(c, '#0d0f12', 0, 0, 256, 96);
      Object.assign(c, {
        fillStyle: look13 ? '#ffffff' : '#ffc928',
        textBaseline: 'middle',
        textAlign: 'center',
        font: '800 58px -apple-system, "Segoe UI", sans-serif',
      });
      c.fillText(arrow, 62, 50);
      c.fillText(lvText, 168, 50);
      carShow.tex.needsUpdate = true;
    }
  }
  function liftHide() {
    if (!liftEl.hidden) liftEl.hidden = true;
    if (car?.visible) {
      car.visible = false;
      setFov(POV_FOV);
    }
  }
  function replayFix() {
    if (!lastFix) return;
    const [f, c, n] = [lastFix, cand, candN];
    setUser(f);
    [cand, candN] = [c, n];
  }
  // View states & reaim
  let mode: SolidMode = { kind: 'whole' },
    quiet = false;
  const changed = () => {
    if (!quiet)
      opts.onChange?.({
        route,
        step: stepIdx,
        focusLevel: stepIdx < 0 && mode.kind === 'floor' ? mode.id : null,
        playing: isPlaying(),
        pov,
      });
  };
  const finishView = (dirty = true) => {
    if (dirty) labelsDirty = true;
    request();
    changed();
  };
  const reframe = () => (mode.kind === 'floor' ? floor(mode.id) : stepIdx >= 0 ? step(stepIdx) : whole());
  const jumpStep = (i: number) => {
    halt();
    if (pov && route) povJump(clampStep(i));
    else step(i);
  };
  function whole() {
    [stepIdx, mode] = [-1, { kind: 'whole' }];
    drawActive();
    if (route) {
      const pts = routePoints();
      cutAlong(pts);
      frame(pts.concat(trainFrame()), { elev: 34, pad: 1.1 });
    } else {
      noCut();
      overview();
    }
    finishView();
  }
  function step(i: number) {
    if (!route) return;
    [stepIdx, mode] = [clampStep(i), { kind: 'step' }];
    drawActive();
    const s = route.steps[stepIdx],
      all = routePoints(),
      conn = !isWalk(s.kind) && s.kind !== 'elevator';
    const pts = conn ? all.slice(s.from, s.to + 1) : all.slice(Math.max(0, s.from - 1), Math.min(all.length, s.to + 2));
    cutStep(s, all);
    frame(pts.length > 1 ? pts : all, { elev: s.kind === 'walk' ? 45 : conn ? 40 : 30, pad: conn ? 0.9 : 1.3 });
    finishView();
  }
  function floor(id: number | null) {
    if (id == null) return whole();
    const lv = levelById.get(id);
    if (!lv) return;
    [mode, stepIdx] = [{ kind: 'floor', id }, -1];
    noCut();
    CUT.uCutY.value = lv.z * S + WALL_H + 0.5;
    const pts = slabsAt(id).flatMap((s) => s.rings[0].map(([x, y]) => V(x, y, s.z)));
    frame(pts.length ? pts : [V(cx, cy, lv.z)], { elev: 55, yaw: 30, pad: 0.9 });
    drawActive();
    finishView();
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
    [manualAt, controls.enabled, playing, playT] = [performance.now(), true, false, 0];
    liftHide();
    if (following) follow(false);
    clearStepper();
    if (walker?.visible) [walker.visible, here] = [false, snapPrev && user.mode === 'route' ? snapPrev.along : null];
  }
  function reaim(from: SolidEnd, to: SolidEnd, p?: StationRoutePrefs | null) {
    prewarmSoon();
    const old = route,
      oldStep = stepIdx,
      was = mode,
      wasPlaying = isPlaying(),
      atEnd = !!old && oldStep === old.steps.length - 1;
    quiet = true;
    try {
      const at: XYL | null =
        old && !old.same && oldStep >= 0
          ? playing && here != null
            ? SR.pointAt(old, here)
            : old.points[old.steps[oldStep].from]
          : null;
      halt();
      plan(from, to, p);
      if (!route || route.same) {
        if (pov) setPov(false);
        whole();
      } else if (was.kind === 'floor' && !pov) floor(was.id);
      else if (!at) pov ? startPov(0) : whole();
      else {
        const R = route;
        let best = { d: Infinity, k: 0, along: 0 };
        for (let k = 0; k + 1 < R.points.length; k++) {
          const a = R.points[k],
            b2 = R.points[k + 1],
            t = segT(at[0], at[1], a[0], a[1], b2[0], b2[1]);
          const d =
            Math.hypot(a[0] + (b2[0] - a[0]) * t - at[0], a[1] + (b2[1] - a[1]) * t - at[1]) +
            30 * Math.abs(a[2] + (b2[2] - a[2]) * t - at[2]);
          if (d < best.d) best = { d, k, along: R.dists[k] + (R.dists[k + 1] - R.dists[k]) * t };
        }
        const i = atEnd
          ? R.steps.length - 1
          : Math.max(
              0,
              R.steps.findIndex((s) => s.from <= best.k && best.k < s.to),
            );
        buildTimeline();
        if (pov) povJump(i);
        else step(i);
        const pc = pieceOf(i),
          st = R.steps[i],
          span = R.dists[st.to] - R.dists[st.from];
        if (pc && span > 0 && !atEnd) {
          playT = pc.t0 + (pc.t1 - pc.t0) * clamp((best.along - R.dists[st.from]) / span, 0, 0.999);
          if (pov) {
            aimAlong(best.k);
            lookFrom(eyeAt(walkPos(poseAt(playT))));
          }
        }
        if (wasPlaying) play();
      }
      return route;
    } finally {
      quiet = false;
      changed();
    }
  }
  // Idle POV shader prewarm & initial compile
  let warmMats: Mat[] = [],
    warmGeo: Geo | null = null,
    warmTimer = 0,
    warmIdle = false;
  const dropLast = () => {
    disposeAll(kept.mats);
    kept.mats.clear();
  };
  function cancelWarm() {
    if (!warmTimer) return;
    const w = window as Window & { cancelIdleCallback?: (id: number) => void };
    if (warmIdle && w.cancelIdleCallback) w.cancelIdleCallback(warmTimer);
    else clearTimeout(warmTimer);
    warmTimer = 0;
  }
  function prewarm() {
    warmTimer = 0;
    if (disposed) return;
    if (warmMats.length || !route || route.same) return dropLast();
    const P = pal(),
      S2 = surfaces(),
      sc = new Scene(),
      glass = glassBase(P);
    sc.fog = new Fog(P.bg, 16, FOG_FAR);
    sc.add(new HemisphereLight(0xffffff, 0xd6d0c6, 2.3), new DirectionalLight(0xffffff, 0.55));
    const holes: Holes = {
      holes: Array.from({ length: HOLES }, () => v4()),
      r2: new Array(HOLES).fill(0),
      n: 1,
      box: v4(),
    };
    warmMats = [
      holed(lambert({ color: P.povFloor, map: S2.floor }), holes),
      holed(ceilingMat(P), holes),
      ceilingMat(P),
      lambert({ color: P.povWall, map: S2.wall, side: DoubleSide }),
      lambert({ map: S2.shop.shop.map, emissive: 0xffffff, emissiveMap: S2.shop.shop.glow, side: DoubleSide }),
      lambert({ color: P.povCeil }),
      lambert({ color: P.povWall, side: DoubleSide }),
      lambert({ vertexColors: true, side: DoubleSide }),
      lambert({ color: P.up, map: textures.chevron, side: DoubleSide }),
      lambert({ ...glass, side: DoubleSide, forceSinglePass: true }),
      lambert(glass),
      basic({ color: P.route, side: DoubleSide }),
      basic({ color: P.route }),
      lineMat({ color: P.glassEdge, transparent: true, opacity: 0.7 }),
      holoMaterial(P.holo, S2.floor, !dark()),
    ];
    warmGeo = new BoxGeometry(0.1, 0.1, 0.1);
    warmGeo.setAttribute('color', f32(new Array(warmGeo.getAttribute('position').count * 3).fill(1), 3));
    warmMats.forEach((m) => (m instanceof LineBasicMaterial ? addSegs(sc, warmGeo!, m) : addMesh(sc, warmGeo!, m)));
    const pins = new InstancedMesh(warmGeo, warmMats[5], 1);
    pins.setColorAt(0, col3(0xffffff));
    sc.add(new InstancedMesh(warmGeo, warmMats[11], 1), pins);
    renderer.compile(sc, camera);
    dropLast();
  }
  function prewarmSoon() {
    if (warmMats.length || warmTimer) return;
    const idle = (window as Window & { requestIdleCallback?: (f: () => void, o?: { timeout: number }) => number })
      .requestIdleCallback;
    [warmIdle, warmTimer] = [!!idle, idle ? idle(prewarm, { timeout: 2000 }) : window.setTimeout(prewarm, 1500)];
  }
  if (opts.journeyRoute) {
    [route, routeN] = [opts.journeyRoute, routeN + 1];
    setFocus();
  } else if (opts.from && opts.to) {
    plan(opts.from, opts.to, opts.prefs, true);
    layLater(opts.from, opts.to, opts.prefs);
  }
  build();
  resize();
  whole();
  renderer.compile(scene, camera);
  const gl = renderer.getContext();
  if (gl.getExtension('KHR_parallel_shader_compile')) {
    const programs = (renderer.info.programs || []) as unknown as { isReady(): boolean }[],
      until = performance.now() + 2000;
    await new Promise<void>((done) => {
      const check = () =>
        gl.isContextLost() || performance.now() > until || programs.every((p) => p.isReady())
          ? done()
          : setTimeout(check, 10);
      check();
    });
  }
  compiling = false;
  request();
  prewarmSoon();
  const leaveAnd = (fn: () => void) => {
    setPov(false);
    halt();
    fn();
  };
  return {
    model,
    solid,
    levels,
    get route() {
      return route;
    },
    plan(from: SolidEnd, to: SolidEnd, p?: StationRoutePrefs | null, journeyRoute?: StationRouteResult | null) {
      prewarmSoon();
      const wasPov = pov;
      if (pov) {
        leavePov();
        redrawTrains();
      }
      halt();
      snapPrev = null;
      plan(from, to, p, false, journeyRoute);
      if (wasPov) replayFix();
      whole();
      return route;
    },
    reaim,
    step: jumpStep,
    whole: () => leaveAnd(whole),
    floor: (id: number | null) => leaveAnd(() => floor(id)),
    next: () => jumpStep(stepIdx + 1),
    prev() {
      halt();
      if (pov && route) stepIdx > 0 ? povJump(stepIdx - 1) : setPov(false);
      else step(stepIdx - 1);
    },
    pov: (on: boolean) => setPov(!!on),
    get povOn() {
      return pov;
    },
    play,
    pause,
    get playing() {
      return isPlaying();
    },
    setUser,
    get user() {
      return user;
    },
    follow,
    locate,
    showAll(on: boolean) {
      showAll = !!on;
      setFocus();
      build();
      labelsDirty = true;
      if (pov) {
        noCut();
        request();
      } else reframe();
    },
    get focused() {
      return !!focus;
    },
    setStretch(s: number) {
      leavePov();
      halt();
      S = s;
      rebuild(true);
      reframe();
    },
    get stretch() {
      return S;
    },
    setInsets,
    setTrain: drawTrain,
    clearTrain(role?: SolidTrainInput['role']) {
      dropTrain(role);
      if (role) given.delete(role);
      else given.clear();
      afterTrainChange();
    },
    sectorWalks: (
      from: SolidEnd,
      uic: string,
      ref: string,
      names: string[],
      p?: StationRoutePrefs | null,
    ): Record<string, number> =>
      Object.fromEntries(
        names.map((n) => {
          const r = from ? SR.route(model, from, { stop: { uic, ref, sector: n } }, { ...(p || {}) }) : null;
          return [n, r && !r.incomplete && r.toSectors?.length ? r.seconds : Infinity];
        }),
      ),
    reset() {
      halt();
      if (pov && route) povJump(Math.max(0, stepIdx));
      else if (stepIdx >= 0) step(stepIdx);
      else whole();
    },
    dispose() {
      [disposed, playing, closing] = [true, false, kept.mats];
      cancelWarm();
      dropLast();
      warmMats.forEach((m) => closing!.add(m));
      [occTimer, glowTimer].forEach(clearTimeout);
      wallIndex.clear();
      clearStepper();
      cancelAnimationFrame(raf);
      [activeGroup, you, walker, world, routeGroup, car].forEach((g) => g && freeGroup(g));
      document.removeEventListener('visibilitychange', onVisible);
      renderer.domElement.removeEventListener('webglcontextrestored', onRestored);
      dropTrain();
      freeTrains(ambient);
      ambient = [];
      disposeAll([warmGeo, textures.chevron, textures.stripe, carShow?.tex, controls]);
      freeSurfaces();
      ro.disconnect();
      mq.removeEventListener('change', onScheme);
      freeScene(scene, closing, renderer);
      [renderer.domElement, labelsEl, liftEl].forEach((el) => mount.removeChild(el));
      if (
        spare ||
        wasLost.has(kept.renderer) ||
        kept.renderer.info.memory.geometries ||
        kept.renderer.info.memory.textures
      )
        letGo(kept);
      else {
        kept.renderer.setSize(1, 1, false);
        spare = kept;
      }
    },
    _look(x: number, y: number, level: number, dist = 40, elev = 35, yaw = 30) {
      const t = V(x, y, zOf(level)),
        e = elev * RAD,
        a = yaw * RAD;
      camera.position.set(
        t.x - Math.sin(a) * dist * Math.cos(e),
        t.y + dist * Math.sin(e),
        t.z + Math.cos(a) * dist * Math.cos(e),
      );
      controls.target.copy(t);
      anim = null;
      request();
    },
    _at(t: number, inPov = true) {
      if (!route || route.same) return null;
      halt();
      if (inPov !== pov) setPov(inPov);
      buildTimeline();
      if (!inPov) ensureWalker();
      let now = performance.now();
      [playing, cueNext, anim, playT, playLast] = [true, true, null, Math.max(0, Math.min(playEnd, t) - 2.5), now];
      heading = poseAt(playT).dir ?? heading;
      if (inPov) aimAlong(pieceOf(poseAt(playT).i)!.idx[0]);
      while (playing && playT < t - 1e-6) playFrame((now += 50));
      if (playing) {
        [playing, controls.enabled] = [false, true];
        if (pov) lookFrom(camera.position.clone());
      }
      finishView(false);
      return { t: playT, end: playEnd, step: stepIdx };
    },
    _plan: (level: number) => ({
      walls: segList(wallIndex.get(level)),
      rooms: solid.rooms.filter((r) => r.level === level).map((r) => r.ring),
      slabs: slabsAt(level).map((s) => s.rings),
      av: av ? av.walls.filter((w) => w.level === level).map((w) => w.line) : [],
      route: route ? route.points.filter((p) => Math.round(p[2]) === level) : [],
      graph: model.graph.edges
        .filter(
          (e) => Math.round(model.graph.nodes[e.a][2]) === level && Math.round(model.graph.nodes[e.b][2]) === level,
        )
        .map((e) => [model.graph.nodes[e.a], model.graph.nodes[e.b]]),
      tunnel: tunnelSides.filter((t) => railLevel(t.z) === level).map((t) => t.line),
      conns: solid.connectors.flatMap((c) =>
        c.kind !== 'elevator' && c.pts.some((p) => levelOfZ(p[2]) === level)
          ? [{ kind: c.kind, pts: c.pts, width: c.width }]
          : [],
      ),
    }),
    _smooth: () =>
      smooth
        ? {
            along: smooth.along.slice(),
            x: smooth.x.slice(),
            y: smooth.y.slice(),
            l: smooth.l.slice(),
            walk: smooth.walk.slice(),
          }
        : null,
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
