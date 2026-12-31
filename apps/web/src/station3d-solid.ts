import { signMatches } from './station-identity.ts';
import * as THREE from 'three';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import {
  StationRoute,
  openStation,
  placeWords,
  type StationRouteEndpoint,
  type StationRoutePrefs,
  type StationRouteResult,
  type StationRouteSnap,
  type StationRouteStep,
} from './station-route.ts';
import { layoutAtStop, layoutTrain, type StopPose, type TrainCar, type TrainLayout } from './train-layout.ts';
import {
  routeRows,
  stationPacket,
  stationResult,
  timelineCommand,
  wayCommand,
  worldCommand,
} from './station-viewer.ts';
import type { TrainCoach, TrainCrowd } from './train-formation.ts';
import { lookIs13 } from './shell/look.ts';
import { STATION_COLOURS, neutral, type StationColours } from './station3d-colours.ts';
import { segDist } from './geom2d.ts';
import { loadRules } from './rules.ts';
const {
  Box3,
  BoxGeometry,
  BufferAttribute,
  BufferGeometry,
  CanvasTexture,
  CircleGeometry,
  Color,
  DirectionalLight,
  DoubleSide,
  Float32BufferAttribute,
  Fog,
  Frustum,
  Group,
  HemisphereLight,
  InstancedMesh,
  LineBasicMaterial,
  LineSegments,
  Matrix4,
  Mesh,
  MeshBasicMaterial,
  MeshLambertMaterial,
  PerspectiveCamera,
  PlaneGeometry,
  Scene,
  ShaderMaterial,
  Texture,
  UniformsLib,
  UniformsUtils,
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
  SLAB_T = 0.4,
  RAD = Math.PI / 180;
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
type StationMark = { kind: string; x0: number; x1: number; h0: number; h1: number };
type MeshGroup = { name: string; count: number };
const LINEAR = Float32Array.from({ length: 256 }, (_, i) =>
  i < 11 ? i / 255 / 12.92 : ((i / 255 + 0.055) / 1.055) ** 2.4,
);
/** The parts of a scene from Rust. A vertex has its place, normal, sRGB colour with alpha, levels, material, texture and cut height. */
function viewerMeshes<T extends { groups: MeshGroup[] }>(command: object) {
  const { result, vertices } = stationPacket<T>(command),
    meshes = new Map<string, Geo>();
  let start = 0;
  for (const { name, count } of result.groups) {
    const geo = new BufferGeometry(),
      values = vertices.subarray(start, (start += count * 18)),
      data = new THREE.InterleavedBuffer(values, 18),
      colors = new Float32Array(count * 4);
    for (const [key, n, off] of [
      ['position', 3, 0],
      ['normal', 3, 3],
      ['uv', 2, 14],
      ['aCut', 1, 16],
    ] as const)
      geo.setAttribute(key, new THREE.InterleavedBufferAttribute(data, n, off));
    for (let i = 0, j = 6; i < colors.length; i += 4, j += 18) {
      for (const k of [0, 1, 2]) colors[i + k] = LINEAR[Math.round(values[j + k] * 255)];
      colors[i + 3] = values[j + 3];
    }
    meshes.set(name, geo.setAttribute('color', new BufferAttribute(colors, 4)));
  }
  return { result, meshes };
}
type SolidPalette = StationColours;
type SolidEnd = StationRouteEndpoint | null | undefined;
type SolidMode = { kind: 'whole' } | { kind: 'step' } | { kind: 'floor'; id: number };
type ShopKind = StationSolidPinKind | 'room';
/** What Rust built: the names in the scene, what hides them, the line one walks and what lies round it. */
interface SolidWorld {
  groups: MeshGroup[];
  labels: {
    kind: string;
    text: string;
    x: number;
    y: number;
    z: number;
    level: number;
    up: number;
    priority: number;
    near: number;
    room: number | null;
  }[];
  walls: [level: number, rows: number[][]][];
  way: { axis: XY | null } | null;
  focus: { levels: number[] } | null;
}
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
  /** The closed room it is in. */
  room?: number;
}
interface SolidLabel extends SolidLabelOptions {
  el: HTMLDivElement;
  pos: V3;
  prio: number;
  z: number;
  behind?: boolean;
  vis?: boolean;
  tf?: string;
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
interface PlayPiece {
  step: number;
  start: number;
  end: number;
  ride: boolean;
  /** When a jump to the step lets one see where it goes. */
  jump: number;
  first: number;
  count: number;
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
const expandBox4 = (box: V4, x0: number, y0: number, x1: number, y1: number, r: number) =>
  box.set(
    Math.min(box.x, x0 - r, x1 - r),
    Math.min(box.y, y0 - r, y1 - r),
    Math.max(box.z, x0 + r, x1 + r),
    Math.max(box.w, y0 + r, y1 + r),
  );
const isWalk = (k: StationRouteStep['kind']) => k === 'walk' || k === 'arrive';
const lambert = (p: THREE.MeshLambertMaterialParameters) => new MeshLambertMaterial(p),
  basic = (p: THREE.MeshBasicMaterialParameters) => new MeshBasicMaterial(p);
const lineMat = (p: THREE.LineBasicMaterialParameters) => new LineBasicMaterial(p);
const decal = <M extends Mat>(m: M, f = -2): M =>
  Object.assign(m, { polygonOffset: true, polygonOffsetFactor: f, polygonOffsetUnits: f });
const matsOf = (x: SolidDrawn) => (x.material ? (Array.isArray(x.material) ? x.material : [x.material]) : []);
const disposeAll = (xs: Iterable<{ dispose(): void } | null | undefined>) => {
  for (const x of xs) x?.dispose();
};
const rnd = (seed: number) => () => (seed = (seed * 16807) % 2147483647) / 2147483647;
const bufGeo = (pos: number[], uv?: number[], idx?: number[], normals = true) => {
  const g = new BufferGeometry().setAttribute('position', f32(pos, 3));
  if (uv) g.setAttribute('uv', f32(uv, 2));
  if (idx) g.setIndex(idx);
  return normals ? (g.computeVertexNormals(), g) : g;
};
const addObj = <T extends Obj>(p: Obj, o: T, order?: number) => {
  if (order != null) o.renderOrder = order;
  p.add(o);
  return o;
};
const addMesh = (p: Obj, g: Geo, m: Mat, order?: number) => addObj(p, new Mesh(g, m), order);
const addSegs = (p: Obj, g: Geo, m: Mat, order?: number) => addObj(p, new LineSegments(g, m), order);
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
  await loadRules();
  const model = model0,
    solid = solid0,
    station = openStation(model, solid).id,
    SR = StationRoute,
    b = model.bbox,
    cx = (b[0] + b[2]) / 2,
    cy = (b[1] + b[3]) / 2;
  let S = opts.stretch || 2.2;
  const dark = () =>
    document.documentElement.dataset.theme === 'dark' ||
    (!document.documentElement.dataset.theme && matchMedia('(prefers-color-scheme: dark)').matches);
  const look13 = lookIs13(),
    palettes = STATION_COLOURS[look13 ? 'new' : 'old'],
    pal = (): SolidPalette => (dark() ? palettes.dark : palettes.light);
  const levels = solid.levels.slice().sort((a, b2) => a.id - b2.id),
    levelById = new Map(levels.map((l) => [l.id, l])),
    zOf = (level: number) => SR.z(model, level);
  const levelOfZ = (z: number) =>
    levels.reduce((best, l) => (Math.abs(l.z - z) < Math.abs(best.z - z) ? l : best), levels[0]).id;
  const bedDepth = (level: number) => solid.trackBedDepths?.[level] ?? 1.1;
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
  const cutaway = <M extends Mat>(mat: M) =>
    pov
      ? mat
      : patchShader(
          mat,
          'sx-cut',
          CUT,
          '\nvarying float vCY;\nattribute float aCut;',
          'vWP=(modelMatrix*vec4(transformed,1.0)).xyz;\nvCY=aCut;',
          ` varying float vCY; uniform vec4 uSeg[${MAX_CUT}]; uniform float uSegY[${MAX_CUT}]; uniform float uSegR[${MAX_CUT}];` +
            ' uniform int uN; uniform float uCutY; uniform vec3 uEye; uniform vec3 uFocus; uniform float uXR; uniform float uXY; uniform vec4 uCutBox; uniform float uCutMinY;',
          'if (vCY > uCutY) discard;\n' +
            'if (uXR > 0.0 && vCY > uXY) { vec3 r = uEye - uFocus; float L = length(r); vec3 d = r / max(L, 1e-3); float s = dot(vWP - uFocus, d);' +
            ' if (s > 0.0 && s < L && length(vWP - uFocus - d * s) < uXR) discard; }\n' +
            `if (vCY > uCutMinY && vWP.x > uCutBox.x && vWP.z > uCutBox.y && vWP.x < uCutBox.z && vWP.z < uCutBox.w) for (int i = 0; i < ${MAX_CUT}; i++) {` +
            ' if (i >= uN) break; if (vCY > uSegY[i]) { vec2 a = uSeg[i].xy, ab = uSeg[i].zw - a, p = vWP.xz;' +
            ' if (length(p - a - ab * clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-4), 0.0, 1.0)) < uSegR[i]) discard; } }',
        );
  // Procedural canvas textures
  function canvasTex(
    w: number,
    h: number,
    draw: (g: CanvasRenderingContext2D) => void,
    aniso = Math.min(8, renderer.capabilities.getMaxAnisotropy()),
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
    const floor = canvasTex(512, 512, (g) => {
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
    });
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
      canvasTex(512, 512, (g) => {
        fill(g, glow ? '#000' : '#f4f4f1', 0, 0, 512, 512);
        if (!glow) grid4(g, 'rgba(140,140,135,0.45)');
        else Object.assign(g, { shadowColor: 'rgba(255,240,210,0.9)', shadowBlur: 18 });
        fill(g, glow ? '#fff6e6' : '#fffdf7', 64, 241, 384, 30);
      });
    const bed = canvasTex(256, 256, (g) => {
      fill(g, '#c9c6c0', 0, 0, 256, 256);
      for (let k = 0; k < 900; k++) {
        g.fillStyle = `rgba(60,58,54,${0.04 + r() * 0.08})`;
        g.beginPath();
        g.arc(r() * 256, r() * 256, 1 + r() * 4, 0, 7);
        g.fill();
      }
    });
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
  // The scene, built in Rust
  let showAll = false,
    buildings = false,
    built: SolidWorld | null = null,
    closing: Set<Mat> | null = null,
    route: StationRouteResult | null = null;
  const way = () => routeRows(model, route);
  const drawn = () => ({ pov, stretch: S, centre: [cx, cy] as XY, colours: pal() });
  /** What a part is made of. Its colours are in its vertices. The parts of the way's own lifts are not cut away. */
  function material(name: string, P: SolidPalette): Mat {
    const glassy = { vertexColors: true, transparent: true, depthWrite: false },
      S2 = pov ? surfaces() : null,
      shop = name.startsWith('front:') && S2?.shop[name.slice(6) as ShopKind];
    if (shop)
      return lambert({
        map: shop.map,
        emissive: 0xffffff,
        emissiveMap: shop.glow,
        emissiveIntensity: 0.9,
        side: DoubleSide,
      });
    switch (name) {
      case 'floors':
        return lambert({ vertexColors: true, map: S2?.floor });
      case 'walls':
        return lambert({ vertexColors: true, map: S2?.wall, side: DoubleSide });
      case 'beds':
        return lambert({ vertexColors: true, map: S2?.bed, side: DoubleSide });
      case 'ceilings':
        return lambert({
          vertexColors: true,
          map: S2?.ceil,
          emissive: 0xfff3dc,
          emissiveMap: S2?.ceilGlow,
          emissiveIntensity: 1.1,
        });
      case 'lines':
        return cutaway(lineMat(glassy));
      case 'wayLines':
        return lineMat({ color: P.handrail, transparent: true, opacity: 0.85 });
      case 'wayGlass':
        return lambert({ ...glassy, side: DoubleSide });
      case 'wayMarks':
        return basic({ vertexColors: true, side: DoubleSide });
      case 'glass':
      case 'shell':
        return cutaway(lambert({ ...glassy, side: DoubleSide }));
      default:
        return cutaway(lambert({ vertexColors: true, side: DoubleSide }));
    }
  }
  function build() {
    stale = false;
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
    const { result, meshes } = viewerMeshes<SolidWorld>(
      worldCommand(station, way(), {
        ...{ ...drawn(), focused: !showAll && !!route && !route.same },
        buildings: buildings && !pov,
      }),
    );
    built = result;
    for (const [name, geo] of meshes) {
      const mat = material(name, P);
      if (/lines$/i.test(name)) addSegs(world, geo, mat);
      else addMesh(world, geo, mat, name === 'wayGlass' ? 2 : undefined);
    }
    singlePass(world);
    scene.add(world);
    if (route) drawRoute();
  }
  const freeGroup = (g: Obj) => {
    const mats = new Set<Mat>();
    collectDispose(g, mats);
    mats.forEach((m) => (closing ? closing.add(m) : m.dispose()));
  };
  // Route
  let routeGroup: Grp | null = null,
    activeGroup: Grp | null = null,
    stepIdx = -1,
    activeDrawn = -2;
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
    routeGroup = dropGroup(routeGroup);
    if (!first && (built?.focus || route || stale)) build();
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
  /** The way, or only the step at hand to lie over it. */
  function drawWay(only: boolean) {
    const P = pal(),
      g = new Group();
    const { meshes } = viewerMeshes(
      wayCommand(way(), built?.way, {
        ...drawn(),
        doors: trains.flatMap(({ input: { door, role }, layout }) =>
          door ? [{ board: role === 'board', spot: door.xy, inside: door.inside, z: zOf(layout.level) }] : [],
        ),
        step: only ? stepIdx : undefined,
      }),
    );
    const flat = { vertexColors: true, side: DoubleSide },
      glow = { vertexColors: true, emissive: P.route, emissiveIntensity: only ? 0.5 : 0.35 };
    for (const [name, geo] of meshes)
      if (name === 'case') addMesh(g, geo, basic({ vertexColors: true, side: THREE.BackSide }));
      else if (name === 'line') addMesh(g, geo, decal(basic(flat), -3));
      else if (name === 'marks') addMesh(g, geo, pov ? decal(basic(flat), -4) : basic(flat));
      else addMesh(g, geo, lambert(glow));
    const core = meshes.get('core');
    if (core && !only)
      addMesh(
        g,
        core,
        basic({ color: P.route, transparent: true, opacity: 0.4, depthTest: false, depthWrite: false }),
        10,
      );
    scene.add(g);
    return g;
  }
  function drawRoute() {
    dropGroup(routeGroup);
    routeGroup = drawWay(false);
    activeDrawn = -2;
    drawActive();
  }
  function drawActive() {
    const i = route ? stepIdx : -1;
    if (activeGroup && activeDrawn === i && activeGroup.parent) return;
    activeGroup = dropGroup(activeGroup);
    activeDrawn = i;
    if (route && i >= 0 && !pov) activeGroup = drawWay(true);
  }
  function cutAlong(pts: V3[], R = CUT_R) {
    const pieces = stationResult<{ a: number[]; b: number[]; y: number; r: number }[]>({
      cut: {
        points: pts.map((p) => p.toArray()),
        ceilings: levels.map((l) => l.z * S - SLAB_T),
        way: ROUTE_Y,
        radius: R,
        limit: MAX_CUT,
      },
    }).map(({ a, b, y, r }) => ({ p: v3().fromArray(a), q: v3().fromArray(b), y, r }));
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
  const AMBIENT_M = 4 * 26.5;
  function skin(marks: StationMark[]) {
    const W = 1024,
      H = 256;
    const t = canvasTex(
      W,
      H,
      (g) => {
        const X = (m: number) => m * W,
          sides = [
            { y: (h: number) => (1 - h) * H, flip: -1 },
            { y: (h: number) => h * H, flip: 1 },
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
        for (const { kind, x0, x1, h0, h1 } of marks) {
          if (kind === '1' || kind === '2') {
            text(kind, (x0 + x1) / 2, (h0 + h1) / 2, 64, kind === '1' && !look13 ? '#ffd400' : '#ffffff');
            continue;
          }
          const col =
            kind === 'window'
              ? win
              : kind === 'faint'
                ? `rgba(${pane},0.35)`
                : kind === 'door'
                  ? doorFill
                  : !look13 && kind === 'yellow'
                    ? '#ffd400'
                    : !look13 && kind === 'red'
                      ? '#ff4650'
                      : frame;
          rect(x0, x1, h0, h1, col, kind === 'door' ? frame : undefined);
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
    const { result, meshes } = viewerMeshes<{
      groups: MeshGroup[];
      skins: { name: string; on: boolean; marks: StationMark[] }[];
      foot: number;
    }>({
      train: {
        kind: layout.kind,
        cars: layout.cars,
        narrow: layout.narrow,
        side: layout.side,
        heading: input.heading,
        centre: [cx, cy],
        floor: zOf(layout.level),
        depth: bedDepth(layout.level),
        stretch: S,
        targets: input.target ?? [],
      },
    });
    const y = result.foot,
      onCol = input.role === 'alight' ? P.holoOff : P.holoOn,
      baseCol = P.holo;
    const mats = new Map<string, THREE.ShaderMaterial>();
    for (const { name, on, marks } of result.skins) {
      const key = JSON.stringify([on, marks]);
      let mat = mats.get(key);
      if (!mat) {
        const tex = skin(marks);
        textures.push(tex);
        mat = holoMaterial(on ? onCol : baseCol, tex, light);
        if (input.ambient) mat.uniforms.uOpacity.value *= 0.8;
        mats.set(key, mat);
      }
      addMesh(group, meshes.get(name)!, mat, 6);
    }
    const edges = meshes.get('edges');
    if (edges) {
      const colors = edges.getAttribute('color');
      const yes = col3(onCol),
        no = col3(baseCol);
      for (let i = 0; i < colors.count; i++) {
        const c = colors.getZ(i) > 0 ? yes : no;
        colors.setXYZ(i, c.r, c.g, c.b);
      }
      addSegs(
        group,
        edges,
        lineMat({ vertexColors: true, transparent: true, opacity: light ? 0.9 : 0.85, depthWrite: false }),
        7,
      );
    }
    for (const name of ['ground', 'arrows']) {
      const g = meshes.get(name);
      if (g)
        addMesh(
          group,
          g,
          basic({
            color: baseCol,
            transparent: true,
            opacity: name === 'arrows' ? 0.5 : light ? 0.16 : 0.2,
            depthWrite: false,
            side: DoubleSide,
          }),
          6,
        );
    }
    const zoneGeo = meshes.get('zone');
    const zone = zoneGeo
      ? basic({
          color: input.role === 'alight' ? P.zoneOff : P.route,
          transparent: true,
          opacity: 0.85,
          depthWrite: false,
          side: DoubleSide,
        })
      : null;
    if (zone && zoneGeo) addMesh(group, zoneGeo, zone, 8);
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
  // Camera & Labels
  let anim: ((now: number) => void) | null = null;
  function frame(
    pts: V3[],
    { elev = 42, yaw = null, pad = 1.25 }: { elev?: number; yaw?: number | null; pad?: number } = {},
  ) {
    if (!pts.length) return;
    const seen = Math.max(0.3, (viewH - inset.top - inset.bottom) / viewH);
    const [eye, target] = stationResult<number[][]>({
      frame: {
        points: pts.map((p) => p.toArray()),
        elev,
        az: yaw,
        pad,
        aspect: camera.aspect,
        fov: camera.fov,
        viewport: [-0.9, 0.9, -seen, seen],
        room: 25,
      },
    });
    flyTo(v3().fromArray(eye), v3().fromArray(target));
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
      metres = StationRoute.beacon(aheadOf(i));
    return (
      (metres != null ? `<em>In ${metres} m</em> ` : '') +
      `<b>${escHtml(kindName(s.kind))} ${arrowOf(s)}</b>${markers[i].changes ? ' ' + escHtml(levelName(s.toLevel)) : ''}`
    );
  };
  let markers: ReturnType<typeof StationRoute.markers> = [];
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
      into.push(L);
      return L;
    };
    if (keyNow !== staticKey) {
      staticKey = keyNow;
      staticLabels.forEach((L) => L.el.remove());
      into = staticLabels = [];
      for (const l of built?.labels ?? []) {
        const { kind, text, x, y, z, room } = l,
          o: SolidLabelOptions = { up: l.up, near: l.near || undefined, room: room ?? undefined };
        if (kind === 'level') add(`${levelExact(l.level)}  ${text}`, x, y, z, 'sx-level', l.priority, o);
        else if (kind === 'platform') {
          const sel = signMatches(text, opts.platformRef);
          add(text, x, y, z, sel ? 'sx-plat sx-selected' : 'sx-plat', sel ? 95 : l.priority, o);
        } else if (kind === 'place' || kind === 'entrance')
          add(text, x, y, z, kind === 'place' ? 'sx-place' : 'sx-entr', l.priority, { ...o, words: placeWords(text) });
        else if (kind === 'sector') add(text, x, y, z, 'sx-sector', l.priority, o);
        else if (kind === 'facility') add(POI_NAME[text] || text, x, y, z, 'sx-poi sx-poi-' + text, l.priority, o);
        else
          add(text, x, y, z, kind === 'landmark' ? 'sx-landmark' : 'sx-pin sx-' + kind, l.priority, {
            ...o,
            name: true,
          });
      }
      if (route) {
        const pts = route.points;
        add('Start', pts[0][0], pts[0][1], zOf(pts[0][2]), 'sx-start', 100, { up: 3.2 });
        add('', pts.at(-1)![0], pts.at(-1)![1], zOf(pts.at(-1)![2]), 'sx-end', 100, { up: 3.2, words: endWords() });
      }
      trains.forEach((tr) => trainLabels(tr, add));
    }
    into = stepLabels;
    if (route) {
      markers = StationRoute.markers(model, route);
      const pts = route.points,
        man = markers[stepIdx]?.next ?? -1;
      route.steps.forEach((s, i) => {
        if (i === man || !markers[i].changes) return;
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
      items: number[][] = [],
      seen: { L: SolidLabel; item: number[] }[] = [],
      sights: SolidLabel[] = [];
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
    for (const [i, L] of labels.entries()) {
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
      if (ok && check && L.prio < 99) sights.push(L);
      const x = ((tmp.x + 1) / 2) * w,
        y = ((1 - tmp.y) / 2) * h;
      if (
        ok &&
        (L.z * S > CUT.uCutY.value || (L.prio < 80 && cutHere(L.pos)) || y > h - inset.bottom + 6 || y < inset.top - 4)
      )
        ok = false;
      if (ok) seen.push({ L, item: [i, L.prio, x, y, 112, 13, 0] });
    }
    if (sights.length) {
      const walls = built?.walls.find(([level]) => level === eyeLevel)?.[1] ?? [],
        to = sights.map((L) => [L.pos.x + cx, cy - L.pos.z, L.room ?? -1]);
      stationResult<boolean[]>({ sight: { from: [ex, ey], to, walls } }).forEach((hidden, i) => {
        sights[i].behind = hidden;
      });
    }
    for (const { L, item } of seen) if (!pov || !L.behind) items.push(item);
    const placed = new Map(
      stationResult<number[][]>({ labels: { most: cap, least, items } }).map(([i, x, y]) => [i, [x, y]]),
    );
    for (const [i, L] of labels.entries()) {
      const ok = placed.has(i),
        [x, y] = placed.get(i) ?? [0, 0];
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
    const xy = u.xy || SR.toLocal(model, u.ll!);
    const fix = SR.follow(route && !route.same ? route : null, xy, {
      bbox: b,
      accuracy: u.accuracy,
      level: u.levelSure ? u.level : null,
      hint: snapPrev,
      current: stepIdx,
      candidate: cand,
      seen: candN,
      manualAgo: (now - manualAt) / 1000,
      playing: isPlaying(),
    });
    if (fix.away != null) return hideUser({ visible: false, outside: true, far: fix.away, follow: following });
    const { snap: sn, accuracy: acc, onWay } = fix;
    const level =
      u.level ?? (onWay ? sn!.point[2] : (user.level ?? (route && stepIdx >= 0 ? route.steps[stepIdx].level : 0)));
    if (onWay) [snapPrev, onWayAt, here] = [sn, now, playing ? here : sn!.along];
    else if (!playing) here = null;
    [cand, candN] = [fix.candidate, fix.seen];
    if (fix.turn != null) cue(fix.turn);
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
  const FRAME = 10,
    CHASE_D = 80,
    CHASE_E = 56 * RAD,
    PLAY_CUT_R = 30,
    EYE = 1.65,
    FOG_FAR = 110;
  const LIFT_FOV = 64,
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
    frames = new Float32Array(),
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
  const pieceOf = (i: number) => timeline.find((x) => x.step === i),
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
  const timelineOf = (seek?: number) => timelineCommand(way(), built?.way, pov, seek);
  function buildTimeline() {
    const { result, vertices } = stationPacket<PlayPiece[]>(timelineOf());
    [timeline, frames] = [result, vertices];
    playEnd = timeline.at(-1)?.end ?? 0;
  }
  /** Where one is and looks at a time, between two of the frames from Rust. */
  function poseAt(t: number) {
    const piece = timeline.find((x) => t < x.end) ?? timeline.at(-1)!,
      at = clamp((t - piece.start) / (piece.end - piece.start), 0, 1) * (piece.count - 1),
      j = Math.min(piece.count - 2, Math.floor(at)),
      from = (piece.first + j) * FRAME,
      [x, y, , z, along, east, north, ...look] = Array.from({ length: FRAME }, (_, k) => {
        const [a, b2] = [frames[from + k], frames[from + FRAME + k]];
        return a + (b2 - a) * (at - j);
      });
    return {
      p: V(x, y, z, ROUTE_Y),
      i: piece.step,
      along,
      ride: piece.ride,
      dir: piece.ride ? null : Math.atan2(-north, east),
      look,
    };
  }
  /** Turns the view, smoothly where a time has passed. */
  const turn = (to: { to?: number[]; axis?: XY | null }, dt?: number) => {
    povDir.fromArray(stationResult<number[]>({ look: { from: povDir.toArray(), dt, ...to } }));
  };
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
      resumed = playT > 0 && playT < playEnd && !!pc && playT >= pc.start && playT < pc.end;
    if (!resumed) playT = pc ? pc.start : 0;
    [playing, playLast, cueNext] = [true, performance.now(), true];
    if (pov) {
      if (resumed) camera.getWorldDirection(povDir);
      else turn({ to: poseAt(playT).look });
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
      if (!pose.ride) turn({ to: pose.look }, dt);
      aimEye(eyeAt(pose.p));
      const st = route!.steps[pose.i];
      if (st?.kind === 'elevator') liftShow(st, levelOfZ((pose.p.y - ROUTE_Y) / S));
      else liftHide();
      if (car?.visible) syncCar();
    } else {
      const wp = pose.p;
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
      piece = pieceOf(i);
    playT = piece?.jump ?? 0;
    const pose = poseAt(piece ? playT : playEnd);
    if (piece) turn({ to: pose.look });
    else alongPlatform();
    if (st.kind === 'elevator' && stepper) liftShow(st, Math.round(st.level));
    else liftHide();
    lookFrom(eyeAt(pose.p));
    cue(i);
  }
  function lookFrom(eye: V3) {
    settle();
    aimEye(eye);
    anim = null;
    request();
  }
  /** At the end: to the door of the train, else along the track. */
  function alongPlatform() {
    const [x, y] = route!.points.at(-1)!,
      door = trains.find((t) => t.input.role === 'board' && t.input.door)?.input.door,
      to = door && [door.inside[0] - x, 0, y - door.inside[1]];
    if (to && Math.hypot(to[0], to[2]) < 40) turn({ to });
    else turn({ axis: built?.way?.axis });
  }
  function liftCar(): Grp {
    if (car) return car;
    const g = new Group();
    for (const [name, geo] of viewerMeshes({ car: {} }).meshes)
      addMesh(
        g,
        geo,
        name === 'light'
          ? basic({ vertexColors: true })
          : lambert({
              vertexColors: true,
              side: DoubleSide,
              ...(name === 'glass' && { transparent: true, depthWrite: false, forceSinglePass: true }),
            }),
      );
    const canvas = Object.assign(document.createElement('canvas'), { width: 256, height: 96 }),
      tex = new CanvasTexture(canvas);
    tex.colorSpace = THREE.SRGBColorSpace;
    addMesh(g, new PlaneGeometry(0.5, 0.19).rotateY(-Math.PI / 2).translate(1.28, 2.08, 0), basic({ map: tex }));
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
    const pts = solid.slabs.filter((s) => s.level === id).flatMap((s) => s.rings[0].map(([x, y]) => V(x, y, s.z)));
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
        const R = route,
          near = SR.snap(model, R, [at[0], at[1]], at[2]);
        const i = atEnd ? R.steps.length - 1 : (near?.step ?? 0);
        buildTimeline();
        if (pov) povJump(i);
        else step(i);
        const pc = pieceOf(i);
        if (pc && near && !atEnd) {
          playT = clamp(stationResult<number>(timelineOf(near.along)), pc.start, pc.end - 1e-3);
          if (pov) {
            const pose = poseAt(playT);
            turn({ to: pose.look });
            lookFrom(eyeAt(pose.p));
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
      was = pov;
    sc.fog = new Fog(P.bg, 16, FOG_FAR);
    sc.add(new HemisphereLight(0xffffff, 0xd6d0c6, 2.3), new DirectionalLight(0xffffff, 0.55));
    // (as at eye level, where nothing is cut away)
    pov = true;
    const names = [
      'floors',
      'ceilings',
      'walls',
      'front:shop',
      'body',
      'glass',
      'wayGlass',
      'wayMarks',
      'lines',
      'wayLines',
    ];
    warmMats = [
      ...names.map((name) => material(name, P)),
      basic({ color: P.route }),
      holoMaterial(P.holo, S2.floor, !dark()),
    ];
    pov = was;
    warmGeo = new BoxGeometry(0.1, 0.1, 0.1);
    warmGeo.setAttribute('color', f32(new Array(warmGeo.getAttribute('position').count * 4).fill(1), 4));
    warmMats.forEach((m) => (m instanceof LineBasicMaterial ? addSegs(sc, warmGeo!, m) : addMesh(sc, warmGeo!, m)));
    singlePass(sc);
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
      build();
      labelsDirty = true;
      if (pov) {
        noCut();
        request();
      } else reframe();
    },
    get focused() {
      return !!built?.focus;
    },
    /** What stands round the station, as clear blocks. */
    get hasBuildings() {
      return solid.shell.some((s) => s.kind === 'building');
    },
    get buildings() {
      return buildings;
    },
    showBuildings(on: boolean) {
      buildings = on;
      if (pov) return;
      build();
      labelsDirty = true;
      request();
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
      clearStepper();
      cancelAnimationFrame(raf);
      [activeGroup, you, walker, world, routeGroup, car].forEach((g) => g && freeGroup(g));
      document.removeEventListener('visibilitychange', onVisible);
      renderer.domElement.removeEventListener('webglcontextrestored', onRestored);
      dropTrain();
      freeTrains(ambient);
      ambient = [];
      disposeAll([warmGeo, carShow?.tex, controls]);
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
      if (inPov) turn({ to: poseAt(playT).look });
      while (playing && playT < t - 1e-6) playFrame((now += 50));
      if (playing) {
        [playing, controls.enabled] = [false, true];
        if (pov) lookFrom(camera.position.clone());
      }
      finishView(false);
      return { t: playT, end: playEnd, step: stepIdx };
    },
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
