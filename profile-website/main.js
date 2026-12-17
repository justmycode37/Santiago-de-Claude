// 2y3w.dev landing animation, drawn in grains of light.
import * as THREE from './vendor/three.module.min.js';

const TAU = Math.PI * 2;
const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
const lerp = (a, b, k) => a + (b - a) * k;
const prog = (a, b, t) => clamp((t - a) / (b - a), 0, 1);
const smooth = (a, b, t) => { const k = prog(a, b, t); return k * k * (3 - 2 * k); };
const smoother = (a, b, t) => { const k = prog(a, b, t); return k * k * k * (k * (6 * k - 15) + 10); };
const inOutSine = (k) => (1 - Math.cos(Math.PI * k)) / 2;
const outCubic = (k) => 1 - (1 - k) ** 3;
const outExpo = (k) => (k >= 1 ? 1 : 1 - Math.pow(2, -10 * k));
function hash(n) {
  n = (n ^ 61) ^ (n >>> 16);
  n = (n + (n << 3)) | 0;
  n ^= n >>> 4;
  n = Math.imul(n, 0x27d4eb2d);
  return ((n ^ (n >>> 15)) >>> 0) / 4294967296;
}

// ---- 3D Rocket model (rendered once to offscreen target, then sampled as sand) ----
const ROCKET_HULL_PROFILE = [
  [0.19, -0.96], [0.245, -0.88], [0.295, -0.72], [0.328, -0.45], [0.34, -0.05], [0.336, 0.34],
  [0.302, 0.68], [0.232, 0.99], [0.138, 1.26], [0.052, 1.46], [0.008, 1.555], [0.0005, 1.57],
].map(([x, y]) => new THREE.Vector2(x, y));

function getRocketHullRadius(y) {
  if (y <= ROCKET_HULL_PROFILE[0].y) return ROCKET_HULL_PROFILE[0].x;
  const last = ROCKET_HULL_PROFILE[ROCKET_HULL_PROFILE.length - 1];
  if (y >= last.y) return 0;
  for (let i = 0; i < ROCKET_HULL_PROFILE.length - 1; i++) {
    const a = ROCKET_HULL_PROFILE[i], b = ROCKET_HULL_PROFILE[i + 1];
    if (y >= a.y && y <= b.y) return lerp(a.x, b.x, (y - a.y) / (b.y - a.y || 1));
  }
  return 0;
}

function createStudioEnvironment(r) {
  const pmrem = new THREE.PMREMGenerator(r);
  const scene = new THREE.Scene();
  scene.background = new THREE.Color(0x000000);
  const boxes = [
    [2.2, 9.5, 0xffffff, 2.8, [-6.2, 2.2, 4.4]],
    [1.5, 8.5, 0xdcecff, 2.4, [6.4, 2.6, 3.8]],
    [5.5, 1.4, 0xfff3de, 1.6, [0.4, 7.2, 2.5]],
    [1.1, 5.5, 0xffd7a0, 1.15, [-4.5, -3.5, 5.2]],
    [1.4, 6.0, 0xc8deff, 1.3, [4.8, -1.8, -5.0]],
  ];
  for (const [w, h, col, k, pos] of boxes) {
    const mat = new THREE.MeshBasicMaterial({ color: new THREE.Color(col).multiplyScalar(k), side: THREE.DoubleSide });
    const mesh = new THREE.Mesh(new THREE.PlaneGeometry(w, h), mat);
    mesh.position.set(...pos);
    mesh.lookAt(0, 0, 0);
    scene.add(mesh);
  }
  const rt = pmrem.fromScene(scene, 0.035);
  pmrem.dispose();
  scene.traverse((o) => {
    if (o.isMesh) {
      o.geometry.dispose();
      o.material.dispose();
    }
  });
  return rt;
}

function createRocketMesh() {
  const group = new THREE.Group();
  const S = 1024;
  const mkCanvas = () => Object.assign(document.createElement('canvas'), { width: S, height: S });
  const aC = mkCanvas(), rC = mkCanvas(), mC = mkCanvas();
  const actx = aC.getContext('2d'), rctx = rC.getContext('2d'), mctx = mC.getContext('2d');
  const band = (y, h, aStyle, rFill, mFill) => {
    actx.fillStyle = aStyle;
    actx.fillRect(0, y, S, h);
    rctx.fillStyle = rFill;
    rctx.fillRect(0, y, S, h);
    mctx.fillStyle = mFill;
    mctx.fillRect(0, y, S, h);
  };
  const grad = (y0, y1, stops) => {
    const g = actx.createLinearGradient(0, y0, 0, y1);
    stops.forEach(([k, c]) => g.addColorStop(k, c));
    return g;
  };
  band(0, S, '#eaedf2', '#5a5a5a', '#242424');
  band(0, S * 0.10, grad(0, S * 0.10, [[0, '#dde3ec'], [0.65, '#9ea8b8'], [1, '#303642']]), '#383838', '#e5e5e5');
  band(S * 0.10, S * 0.12, grad(S * 0.10, S * 0.22, [[0, '#2a303c'], [0.5, '#1f242e'], [1, '#2d3440']]), '#484848', '#c8c8c8');
  band(S * 0.22, S * 0.014, '#cfd7e2', '#2d2d2d', '#e8e8e8');
  band(S * 0.55, S * 0.055, '#292f3a', '#444444', '#d4d4d4');
  band(S * 0.82, S * 0.18, grad(S * 0.82, S, [[0, '#323845'], [0.5, '#20252f'], [1, '#161920']]), '#464646', '#d8d8d8');
  actx.strokeStyle = 'rgba(20, 26, 36, 0.22)';
  actx.lineWidth = 2;
  for (const f of [0.33, 0.44, 0.71, 0.82]) {
    actx.beginPath();
    actx.moveTo(0, S * f);
    actx.lineTo(S, S * f);
    actx.stroke();
  }
  actx.strokeStyle = 'rgba(20, 26, 36, 0.12)';
  actx.lineWidth = 1.5;
  for (let i = 0; i < 8; i++) {
    actx.beginPath();
    actx.moveTo((i / 8) * S, S * 0.235);
    actx.lineTo((i / 8) * S, S * 0.82);
    actx.stroke();
  }
  const map = new THREE.CanvasTexture(aC);
  map.colorSpace = THREE.SRGBColorSpace;
  map.anisotropy = 4;
  group.add(new THREE.Mesh(
    new THREE.LatheGeometry(new THREE.SplineCurve(ROCKET_HULL_PROFILE).getPoints(72), 96),
    new THREE.MeshPhysicalMaterial({
      map, roughnessMap: new THREE.CanvasTexture(rC), metalnessMap: new THREE.CanvasTexture(mC),
      metalness: 0.92, roughness: 0.82, clearcoat: 0.42, clearcoatRoughness: 0.24, specularIntensity: 1, envMapIntensity: 1.75,
    }),
  ));

  const vp = new THREE.Group();
  vp.position.set(0, 0.46, 0.315);
  vp.rotation.x = -0.08;
  vp.add(new THREE.Mesh(
    new THREE.TorusGeometry(0.105, 0.021, 20, 48),
    new THREE.MeshStandardMaterial({ color: 0xcbd3df, metalness: 0.96, roughness: 0.18, envMapIntensity: 2 }),
  ));
  const lens = new THREE.Mesh(
    new THREE.SphereGeometry(0.102, 32, 16, 0, TAU, 0, Math.PI * 0.48),
    new THREE.MeshPhysicalMaterial({
      color: 0x0c1b2e, emissive: 0x163252, emissiveIntensity: 0.45,
      metalness: 0.1, roughness: 0.04, clearcoat: 1, clearcoatRoughness: 0.03, specularIntensity: 1, envMapIntensity: 2.4,
    }),
  );
  lens.rotation.x = Math.PI / 2;
  lens.scale.set(1, 1, 0.36);
  lens.position.z = -0.008;
  vp.add(lens);
  group.add(vp);

  const finShape = new THREE.Shape();
  finShape.moveTo(0.24, -0.18);
  finShape.bezierCurveTo(0.46, -0.44, 0.65, -0.76, 0.70, -1.10);
  finShape.lineTo(0.57, -1.15);
  finShape.bezierCurveTo(0.44, -0.96, 0.32, -0.88, 0.21, -0.90);
  finShape.closePath();
  const finGeom = new THREE.ExtrudeGeometry(finShape, {
    depth: 0.028, bevelEnabled: true, bevelThickness: 0.012, bevelSize: 0.01, bevelSegments: 4, curveSegments: 24,
  });
  finGeom.translate(0, 0, -0.014);
  const finMat = new THREE.MeshStandardMaterial({ color: 0x272d38, metalness: 0.88, roughness: 0.26, envMapIntensity: 1.85 });
  for (const a of [Math.PI / 2, Math.PI / 2 + TAU / 3, Math.PI / 2 - TAU / 3]) {
    const fin = new THREE.Mesh(finGeom, finMat);
    fin.rotation.y = a;
    group.add(fin);
  }

  const nozzleMat = new THREE.MeshStandardMaterial({ color: 0x2d313a, metalness: 0.94, roughness: 0.3, envMapIntensity: 1.7 });
  const nozzlePts = [[0.095, -1.0], [0.145, -1.12], [0.202, -1.3], [0.222, -1.3], [0.205, -1.24], [0.155, -1.1], [0.115, -1.01], [0.145, -0.94]]
    .map(([x, y]) => new THREE.Vector2(x, y));
  group.add(new THREE.Mesh(new THREE.LatheGeometry(nozzlePts, 64), nozzleMat));
  for (const [ry, rr] of [[-1.08, 0.146], [-1.16, 0.181], [-1.24, 0.208]]) {
    const ring = new THREE.Mesh(new THREE.TorusGeometry(rr, 0.0075, 10, 48), nozzleMat);
    ring.rotation.x = Math.PI / 2;
    ring.position.y = ry;
    group.add(ring);
  }
  return group;
}

// ---- Timeline, DOM & WebGL point cloud ----
const T = { bulbIn: 0.1, bulbOn: 0.8, streamStart: 0.95, rocketGo: 0.9, threadEnd: 6.6, land: 7.0, done: 8.0 };
const ROCKET_GO = T.rocketGo;
const SCALABLE = 4;
const stage = document.getElementById('stage');
const headline = document.getElementById('headline');
const words = [...headline.querySelectorAll('.w')];
const growLetters = [...words[SCALABLE].querySelectorAll('b')];
const glCanvas = document.getElementById('gl');
const hudCanvas = document.getElementById('hud');
const hctx = hudCanvas.getContext('2d');
const hudEls = [...document.querySelectorAll('.hud')];
const cue = document.getElementById('cue');
document.documentElement.classList.add('js');
for (const el of words) el.insertAdjacentHTML('beforeend', '<i class="bl" aria-hidden="true"></i>');

const qT = parseFloat(new URLSearchParams(location.search).get('t'));
const FIXED_T = Number.isFinite(qT) ? qT : null;
const REDUCED = matchMedia('(prefers-reduced-motion: reduce)').matches;
let STILL = false;

const WIND = { x: 0.92, y: -0.39 };
const INK = [1, 0.95, 0.86];
const SUN = [1, 0.83, 0.29];
const TANG = [1, 0.45, 0.25];
const MAXP = 260000;
const PP = new Float32Array(MAXP * 3);
const PC = new Float32Array(MAXP * 3);
const PS = new Float32Array(MAXP);
let np = 0, renderer = null, pscene, pcam, pgeom, pmat;

try {
  renderer = new THREE.WebGLRenderer({ canvas: glCanvas, alpha: true, antialias: false, powerPreference: 'high-performance' });
  renderer.setClearColor(0x000000, 0);
  pscene = new THREE.Scene();
  pcam = new THREE.OrthographicCamera(0, 1, 0, 1, -1, 1);
  pgeom = new THREE.BufferGeometry();
  const attr = (a, n) => new THREE.BufferAttribute(a, n).setUsage(THREE.DynamicDrawUsage);
  pgeom.setAttribute('position', attr(PP, 3));
  pgeom.setAttribute('pcolor', attr(PC, 3));
  pgeom.setAttribute('psize', attr(PS, 1));
  pmat = new THREE.ShaderMaterial({
    uniforms: { uDpr: { value: 1 } },
    vertexShader: `
      attribute vec3 pcolor;
      attribute float psize;
      uniform float uDpr;
      varying vec3 vC;
      void main() {
        vC = pcolor;
        gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
        gl_PointSize = psize * uDpr;
      }`,
    fragmentShader: `
      varying vec3 vC;
      void main() {
        vec2 q = gl_PointCoord - 0.5;
        float a = clamp(1.0 - dot(q, q) * 4.0, 0.0, 1.0);
        a *= a;
        gl_FragColor = vec4(vC * a, a);
      }`,
    transparent: true,
    depthTest: false,
    depthWrite: false,
    blending: THREE.CustomBlending,
    blendSrc: THREE.OneFactor,
    blendDst: THREE.OneFactor,
  });
  const cloud = new THREE.Points(pgeom, pmat);
  cloud.frustumCulled = false;
  pscene.add(cloud);
} catch (err) {
  console.warn('WebGL unavailable: words only', err);
  renderer = null;
}

// ---- Cursor wind & particle emitter ----
const gusts = [], G = [], mouse = { x: -1e4, y: -1e4, on: false, last: null };

function onPointerMove(e) {
  const box = stage.getBoundingClientRect();
  const now = performance.now() / 1000;
  const x = e.clientX - box.left, y = e.clientY - box.top;
  mouse.x = x;
  mouse.y = y;
  mouse.on = true;
  const a = mouse.last;
  mouse.last = { x, y, t: now };
  if (!a || now - a.t > 0.2 || now <= a.t) return;
  const vx = (x - a.x) / (now - a.t), vy = (y - a.y) / (now - a.t), sp = Math.hypot(vx, vy);
  const g = gusts[gusts.length - 1];
  if (sp < 140 || (g && now - g.t < 0.035 && Math.hypot(x - g.x, y - g.y) < 24)) return;
  gusts.push({ x, y, dx: vx / sp, dy: vy / sp, amp: clamp(sp * 0.03, 6, 64), t: now });
  if (gusts.length > 8) gusts.shift();
}

function prepareWind(now) {
  G.length = 0;
  for (let i = gusts.length - 1; i >= 0; i--) {
    const g = gusts[i], a = now - g.t;
    if (a > 3.2) { gusts.splice(i, 1); continue; }
    const env = a < 0.16 ? smooth(0, 0.16, a) : Math.exp(-(a - 0.16) / 0.65);
    const R = 20 + g.amp * 0.3;
    G.push({ x: g.x, y: g.y, dx: g.dx, dy: g.dy, f: g.amp * env, reach: 2.4 * R, reach2: 5.76 * R * R, inv: 1 / (2 * R * R) });
  }
}

function emit(x, y, r, g, b, size, h) {
  if (np >= MAXP) return;
  for (let i = 0; i < G.length; i++) {
    const q = G[i], dx = x - q.x, dy = y - q.y;
    if (dx > q.reach || dx < -q.reach || dy > q.reach || dy < -q.reach) continue;
    const d2 = dx * dx + dy * dy;
    if (d2 > q.reach2) continue;
    const f = q.f * Math.exp(-d2 * q.inv) * (0.45 + 1.1 * h);
    const s = (h - 0.5) * 0.9;
    x += (q.dx - q.dy * s) * f;
    y += (q.dy + q.dx * s) * f;
  }
  const o = np * 3;
  PP[o] = x;
  PP[o + 1] = y;
  PP[o + 2] = 0;
  PC[o] = r;
  PC[o + 1] = g;
  PC[o + 2] = b;
  PS[np++] = size;
}

// ---- Sampled shapes (bulb photo, 3D rocket, DOM words) ----
let BP = null, RP = null, WS = [];
const ROCKET_UNITS = 2.95;

function sampleBulb(img) {
  const w = 290, h = 396;
  const c = Object.assign(document.createElement('canvas'), { width: w, height: h });
  const x = c.getContext('2d', { willReadFrequently: true });
  x.drawImage(img, 0, 0, w, h);
  const d = x.getImageData(0, 0, w, h).data;
  const xs = [], ys = [], cr = [], cg = [], cb = [], lu = [], hs = [];
  let n = 0;
  for (let j = 0; j < h; j++) {
    for (let i = 0; i < w; i++) {
      const o = (j * w + i) * 4;
      const r = d[o] / 255, g = d[o + 1] / 255, b = d[o + 2] / 255;
      const l = 0.3 * r + 0.59 * g + 0.11 * b;
      if (l < 0.045) continue;
      for (let k = Math.min(1.6, l * 1.5); k > 0; k -= 1, n++) {
        if (hash(n * 7 + 11) < k) {
          const m = Math.max(r, g, b) || 1;
          xs.push(i + hash(n * 7 + 12));
          ys.push(j + hash(n * 7 + 13));
          cr.push(r / m);
          cg.push(g / m);
          cb.push(b / m);
          lu.push(l);
          hs.push(hash(n * 7 + 14));
        }
      }
    }
  }
  BP = {
    n: xs.length, x: Float32Array.from(xs), y: Float32Array.from(ys),
    r: Float32Array.from(cr), g: Float32Array.from(cg), b: Float32Array.from(cb),
    l: Float32Array.from(lu), h: Float32Array.from(hs),
  };
}

function sampleRocket() {
  if (!renderer) return;
  const ppu = 110, x0 = -1.1, x1 = 1.1, y0 = -1.5, y1 = 1.85;
  const RW = Math.round((x1 - x0) * ppu), RH = Math.round((y1 - y0) * ppu);
  const scene = new THREE.Scene();
  const envRT = createStudioEnvironment(renderer);
  const rocket = createRocketMesh();
  scene.environment = envRT.texture;
  rocket.rotation.set(0.08, -0.5, 0);
  scene.add(rocket);
  const cam = new THREE.OrthographicCamera(x0, x1, y1, y0, 0.1, 100);
  cam.position.set(0, 0, 20);
  const rt = new THREE.WebGLRenderTarget(RW, RH);
  const buf = new Uint8Array(RW * RH * 4);
  renderer.setRenderTarget(rt);
  renderer.clear();
  renderer.render(scene, cam);
  renderer.readRenderTargetPixels(rt, 0, 0, RW, RH, buf);
  renderer.setRenderTarget(null);
  rt.dispose();
  envRT.dispose();
  rocket.traverse((o) => {
    o.geometry?.dispose();
    for (const m of [].concat(o.material || [])) {
      for (const v of Object.values(m)) if (v?.isTexture) v.dispose();
      m.dispose();
    }
  });
  const lx = [], ly = [], cr = [], cg = [], cb = [], hs = [];
  let n = 0;
  for (let j = 0; j < RH; j++) {
    for (let i = 0; i < RW; i++) {
      const o = (j * RW + i) * 4, a = buf[o + 3] / 255;
      if (a < 0.3) continue;
      const r = (buf[o] / 255) ** 0.45, g = (buf[o + 1] / 255) ** 0.45, b = (buf[o + 2] / 255) ** 0.45;
      const l = 0.3 * r + 0.59 * g + 0.11 * b;
      if (hash(n * 5 + 3) < a * (0.32 + 0.68 * l) * 0.95) {
        const v = 0.16 + 0.84 * l, m = Math.max(r, g, b) || 1;
        lx.push(x0 + (i + hash(n * 5 + 4)) / ppu);
        ly.push(y0 + (j + hash(n * 5 + 5)) / ppu);
        cr.push((r / m) * v);
        cg.push((g / m) * v);
        cb.push((b / m) * v);
        hs.push(hash(n * 5 + 6));
      }
      n++;
    }
  }
  RP = {
    n: lx.length, x: Float32Array.from(lx), y: Float32Array.from(ly),
    r: Float32Array.from(cr), g: Float32Array.from(cg), b: Float32Array.from(cb), h: Float32Array.from(hs),
  };
}

function sampleWords() {
  const c = document.createElement('canvas');
  const x = c.getContext('2d', { willReadFrequently: true });
  WS = L.wd.map((d, wi) => {
    const el = words[wi], cs = getComputedStyle(el), pad = Math.ceil(d.fs * 0.3);
    const cw = Math.ceil(d.w + pad * 2), ch = Math.ceil(d.h + pad * 2);
    c.width = cw;
    c.height = ch;
    x.font = `${cs.fontStyle} ${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`;
    const ls = cs.letterSpacing === 'normal' ? 0 : parseFloat(cs.letterSpacing) || 0;
    x.fillStyle = '#fff';
    x.textBaseline = 'alphabetic';
    const text = el.textContent.trim(), by = d.bl - d.y0 + pad, letters = el.querySelectorAll('b');
    if (letters.length) {
      for (const b of letters) {
        const bs = getComputedStyle(b);
        x.font = `${bs.fontStyle} ${bs.fontWeight} ${bs.fontSize} ${bs.fontFamily}`;
        x.fillText(b.textContent, b.getBoundingClientRect().left - d.x0 + pad, by);
      }
    } else if ('letterSpacing' in x) {
      x.letterSpacing = `${ls}px`;
      x.fillText(text, pad, by);
    } else {
      for (let i = 0; i < text.length; i++) x.fillText(text[i], pad + x.measureText(text.slice(0, i)).width + i * ls, by);
    }
    const data = x.getImageData(0, 0, cw, ch).data;
    const px = [], py = [], hs = [], dens = clamp(1.25 - d.fs / 160, 0.45, 1);
    let n = wi * 1000003;
    for (let j = 0; j < ch; j++) {
      for (let i = 0; i < cw; i++) {
        const a = data[(j * cw + i) * 4 + 3] / 255;
        n++;
        if (a >= 0.3 && hash(n * 3 + 1) <= a * dens) {
          px.push(d.x0 - pad + i + hash(n * 3 + 2));
          py.push(d.y0 - pad + j + hash(n * 3 + 3));
          hs.push(hash(n * 3 + 4));
        }
      }
    }
    return { n: px.length, x: Float32Array.from(px), y: Float32Array.from(py), h: Float32Array.from(hs) };
  });
}

// ---- Layout, rocket flight & thread spine ----
let W = 0, H = 0, DPR = 1, L = null;
const BULB_TILT = (-12 * Math.PI) / 180;
const ROCKET_HEADING = (36 * Math.PI) / 180;
const TAGS = { 2: '02  IDEA', 4: '03  SCALE', 6: '04  SHIP' };
const CAP = 12000;
const QX = new Float32Array(CAP), QY = new Float32Array(CAP), QTX = new Float32Array(CAP), QTY = new Float32Array(CAP);
const QS = new Float64Array(CAP), QR = new Float64Array(CAP), TP = new Float32Array(CAP), PIN = new Float32Array(CAP);
const TX = new Float32Array(CAP), TY = new Float32Array(CAP), AR = new Float32Array(CAP);
const X = new Float32Array(CAP), Y = new Float32Array(CAP), AL = new Float32Array(CAP), S = new Float64Array(CAP), D = new Float64Array(CAP);
let N = 0, M = 0;
const tmp = { x: 0, y: 0 }, SP = {}, head = { x: 0, y: 0 }, GP = { x: 0, y: 0 };

function bulbPt(lx, ly) {
  const b = L.bulb, dx = (lx - 145) * b.s, dy = (ly - 198) * b.s, c = Math.cos(b.rot), s = Math.sin(b.rot);
  return { x: b.x + dx * c - dy * s, y: b.y + dx * s + dy * c };
}
function rocketPt(r, lx, ly) {
  const dx = lx * L.U, dy = -ly * L.U, c = Math.cos(r.rot), s = Math.sin(r.rot);
  return { x: r.x + dx * c - dy * s, y: r.y + dx * s + dy * c };
}
function bezier(P, k) {
  const u = 1 - k;
  return {
    x: u * u * u * P[0].x + 3 * u * u * k * P[1].x + 3 * u * k * k * P[2].x + k * k * k * P[3].x,
    y: u * u * u * P[0].y + 3 * u * u * k * P[1].y + 3 * u * k * k * P[2].y + k * k * k * P[3].y,
  };
}
function cruise(k, a = 0.15, d = 0.25) {
  if (k <= 0) return 0;
  if (k >= 1) return 1;
  const v = 1 / (1 - a / 2 - d / 2);
  return k < a ? (v * k * k) / (2 * a) : k <= 1 - d ? v * (k - a / 2) : 1 - (v * (1 - k) ** 2) / (2 * d);
}
function makePoly(pts) {
  const n = pts.length;
  const P = { n, x: new Float64Array(n), y: new Float64Array(n), s: new Float64Array(n), tx: new Float64Array(n), ty: new Float64Array(n) };
  for (let i = 0; i < n; i++) {
    P.x[i] = pts[i].x;
    P.y[i] = pts[i].y;
    if (i) P.s[i] = P.s[i - 1] + Math.hypot(P.x[i] - P.x[i - 1], P.y[i] - P.y[i - 1]);
  }
  for (let i = 0; i < n; i++) {
    const a = Math.max(0, i - 1), b = Math.min(n - 1, i + 1);
    const dx = P.x[b] - P.x[a], dy = P.y[b] - P.y[a], l = Math.hypot(dx, dy) || 1;
    P.tx[i] = dx / l;
    P.ty[i] = dy / l;
  }
  return P;
}
function polyAt(P, s, out) {
  s = clamp(s, 0, P.s[P.n - 1]);
  let lo = 0, hi = P.n - 1;
  while (hi - lo > 1) {
    const m = (lo + hi) >> 1;
    if (P.s[m] < s) lo = m; else hi = m;
  }
  const q = P.s[hi] > P.s[lo] ? (s - P.s[lo]) / (P.s[hi] - P.s[lo]) : 0;
  out.x = lerp(P.x[lo], P.x[hi], q);
  out.y = lerp(P.y[lo], P.y[hi], q);
  const tx = lerp(P.tx[lo], P.tx[hi], q), ty = lerp(P.ty[lo], P.ty[hi], q), l = Math.hypot(tx, ty) || 1;
  out.tx = tx / l;
  out.ty = ty / l;
  return out;
}

function rocketState(t) {
  const { flight, climbLen, sMerge, rocketPx } = L;
  const s = cruise(prog(T.rocketGo, T.land, t), 0.12, 0.6) * flight.s[flight.n - 1];
  const q = polyAt(flight, s, {}), onRail = s - climbLen;
  const thrust = 0.85 * smooth(T.rocketGo - 0.3, T.rocketGo + 0.2, t) * lerp(1, 0.4, smooth(T.land - 0.5, T.land + 0.9, t));
  const h = smooth(T.land - 0.2, T.land + 1.4, t);
  return {
    x: q.x + Math.sin(t * 1.2) * 2.4 * h,
    y: q.y + Math.sin(t * 1.7 + 0.6) * 3.4 * h,
    rot: Math.atan2(q.tx, -q.ty) + Math.sin(t) * 0.015 * h,
    thrust,
    railS: sMerge + onRail,
    m: smooth(-rocketPx * 0.9, rocketPx * 0.1, onRail),
  };
}
function mergedAt() {
  let lo = T.rocketGo, hi = T.land;
  for (let j = 0; j < 24; j++) {
    const mid = (lo + hi) / 2;
    if (rocketState(mid).m < 1) lo = mid; else hi = mid;
  }
  return hi;
}

function catmull(p0, p1, p2, p3, k, out) {
  const d = (a, b) => Math.max(1e-3, Math.sqrt(Math.hypot(b.x - a.x, b.y - a.y)));
  const t1 = d(p0, p1), t2 = t1 + d(p1, p2), t3 = t2 + d(p2, p3), t = t1 + (t2 - t1) * k;
  const m = (ax, ay, bx, by, ta, tb) => { const q = (t - ta) / (tb - ta); return [ax + (bx - ax) * q, ay + (by - ay) * q]; };
  const a1 = m(p0.x, p0.y, p1.x, p1.y, 0, t1);
  const a2 = m(p1.x, p1.y, p2.x, p2.y, t1, t2);
  const a3 = m(p2.x, p2.y, p3.x, p3.y, t2, t3);
  const b1 = m(a1[0], a1[1], a2[0], a2[1], 0, t2);
  const b2 = m(a2[0], a2[1], a3[0], a3[1], t1, t3);
  const c = m(b1[0], b1[1], b2[0], b2[1], t1, t2);
  out.x = c[0];
  out.y = c[1];
}

function smoothPath(xs, ys, end, sigmaAt, keepAt) {
  end = Math.min(end, N - 1);
  AR[0] = 0;
  for (let i = 1; i <= end; i++) AR[i] = AR[i - 1] + Math.hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]);
  const len = AR[end];
  for (let i = 0; i <= end; i++) {
    const sigma = sigmaAt(i), keep = keepAt(i, AR[i], len);
    if (sigma < 0.5 || keep >= 1) { TX[i] = xs[i]; TY[i] = ys[i]; continue; }
    const reach = sigma * 2.5;
    let wx = 0, wy = 0, ws = 0;
    for (let j = i; j >= 0 && AR[i] - AR[j] <= reach; j--) {
      const d = (AR[i] - AR[j]) / sigma, w = Math.exp(-0.5 * d * d);
      wx += xs[j] * w;
      wy += ys[j] * w;
      ws += w;
    }
    for (let j = i + 1; j <= end && AR[j] - AR[i] <= reach; j++) {
      const d = (AR[j] - AR[i]) / sigma, w = Math.exp(-0.5 * d * d);
      wx += xs[j] * w;
      wy += ys[j] * w;
      ws += w;
    }
    TX[i] = lerp(wx / ws, xs[i], keep);
    TY[i] = lerp(wy / ws, ys[i], keep);
  }
  xs.set(TX.subarray(0, end + 1));
  ys.set(TY.subarray(0, end + 1));
}

function buildSpine() {
  const wp = [], anchors = [];
  const add = (p, o = {}) => wp.push({ x: p.x, y: p.y, pin: 0, ...o });
  for (const [lx, ly] of [[145, 366], [144, 392], [168, 416], [226, 404], [318, 280], [340, 140]]) add(bulbPt(lx, ly));
  const W5 = L.wd;
  const ringR = (d) => ({ rx: d.w / 2 + d.fs * 0.45, ry: d.fs * 0.7 });
  const arc = (x, y0, y1, dir) => Array.from({ length: 9 }, (_, j) => {
    const r = (y1 - y0) / 2, a = (j / 8) * Math.PI;
    return { x: x + dir * r * 1.35 * Math.sin(a), y: y0 + r - r * Math.cos(a) };
  });
  const turnR = () => {
    const a = W5[2], d = W5[SCALABLE], y1 = d.cy + ringR(d).ry, r = (y1 - a.cy) / 2;
    return arc(Math.min(W - 10 - r * 1.35, Math.max(a.x0 + a.w + a.fs * 0.15, d.cx + ringR(d).rx * 0.6)), a.cy, y1, 1);
  };
  const turnL = () => {
    const a = W5[3], b = W5[5], r = (b.cy - a.cy) / 2;
    return arc(Math.max(10 + r * 1.35, Math.min(a.x0, b.x0) - a.fs * 0.05), a.cy, b.cy, -1);
  };
  const ROUTE = [0, 1, 2, turnR, SCALABLE, 3, turnL, 5, 6];
  const at = (k) => (k === undefined ? { x: L.rail.x[0], y: L.rail.y[0] } : typeof k === 'function' ? k()[0] : { x: W5[k].cx, y: W5[k].cy });
  ROUTE.forEach((k, ri) => {
    if (typeof k === 'function') {
      for (const q of k()) add(q, { pin: k === turnL ? 0.8 : 0.55 });
      return;
    }
    const d = W5[k];
    if (k === SCALABLE) {
      const { rx: rx0, ry: ry0 } = ringR(d), n = 24;
      for (let j = 0; j <= n; j++) {
        if (j === 3) anchors[k] = wp.length;
        const th = lerp(0.5 * Math.PI, 2.72 * Math.PI, j / n), g = 1 + 0.08 * (j / n);
        add({ x: d.cx + rx0 * g * Math.cos(th), y: d.cy + ry0 * g * Math.sin(th) }, { pin: 0.55 * smooth(n, n - 4, j) });
      }
      return;
    }
    const from = wp[wp.length - 1], to = at(ROUTE[ri + 1]), len = Math.hypot(to.x - from.x, to.y - from.y) || 1;
    const ux = (to.x - from.x) / len, uy = (to.y - from.y) / len, half = Math.min(d.w * 0.16, len * 0.1);
    add({ x: d.cx - ux * half, y: d.cy - uy * half }, { pin: 0.3 });
    anchors[k] = wp.length - 1;
    add({ x: d.cx + ux * half, y: d.cy + uy * half }, { pin: 0.3 });
  });
  const rail = L.rail, total = rail.s[rail.n - 1], rn = Math.ceil(total / (0.16 * L.U)), q = {};
  for (let i = 0; i <= rn; i++) {
    const sR = (total * i) / rn;
    add(polyAt(rail, sR, q), { pin: smooth(0, L.rocketPx * 0.6, sR), sR });
  }

  N = 0;
  const marks = [0];
  for (let i = 0; i < wp.length - 1; i++) {
    const p1 = wp[i], p2 = wp[i + 1];
    const p0 = i > 0 ? wp[i - 1] : { x: 2 * p1.x - p2.x, y: 2 * p1.y - p2.y };
    const p3 = i + 2 < wp.length ? wp[i + 2] : { x: 2 * p2.x - p1.x, y: 2 * p2.y - p1.y };
    const n = clamp(Math.ceil(Math.hypot(p2.x - p1.x, p2.y - p1.y) / 3), 2, 700);
    for (let j = i === 0 ? 0 : 1; j <= n && N < CAP - 1; j++) {
      const k = j / n;
      catmull(p0, p1, p2, p3, k, tmp);
      QX[N] = tmp.x;
      QY[N] = tmp.y;
      PIN[N] = lerp(p1.pin, p2.pin, k);
      QR[N] = p2.sR === undefined ? NaN : p1.sR === undefined ? (j === n ? p2.sR : NaN) : lerp(p1.sR, p2.sR, k);
      N++;
    }
    marks.push(N - 1);
  }
  const sigFree = 90 * L.k, freeKeep = (i, a) => Math.max(PIN[i], 1 - smooth(0, sigFree * 1.2, a));
  smoothPath(QX, QY, N - 1, () => sigFree, freeKeep);
  smoothPath(QX, QY, N - 1, () => sigFree, freeKeep);
  smoothPath(QX, QY, N - 1, () => 18 * L.k, (i, a, len) => 1 - smooth(0, 30, Math.min(a, len - a)));
  QS[0] = 0;
  for (let i = 1; i < N; i++) QS[i] = QS[i - 1] + Math.hypot(QX[i] - QX[i - 1], QY[i] - QY[i - 1]);
  let first = 0;
  while (first < N - 1 && Number.isNaN(QR[first])) first++;
  for (let i = 0; i < first; i++) QR[i] = QR[first] - (QS[first] - QS[i]);
  for (let i = 0; i < N; i++) {
    const a = Math.max(0, i - 1), b = Math.min(N - 1, i + 1);
    const tx = QX[b] - QX[a], ty = QY[b] - QY[a], l = Math.hypot(tx, ty) || 1;
    QTX[i] = tx / l;
    QTY[i] = ty / l;
  }
  return { marks, anchors };
}

function threadAt(px, py, tx, ty, sR, r, out) {
  out.x = px;
  out.y = py;
  out.a = 1;
  const U = L.U, ly = (sR - r.railS) / U;
  if (r.m <= 0 || ly < -4.7 || ly > 3.3) return out;
  const w = r.m * smooth(-3.4, -1.6, ly) * (1 - smooth(1.7, 3.2, ly));
  const ax = Math.sin(r.rot), ay = -Math.cos(r.rot);
  let x = px + (r.x + ax * ly * U - px) * w;
  let y = py + (r.y + ay * ly * U - py) * w;
  let ux = tx + (ax - tx) * w, uy = ty + (ay - ty) * w, ul = Math.hypot(ux, uy) || 1;
  ux /= ul;
  uy /= ul;
  const rad = smoother(-4.6, -1.4, ly) * (0.88 - 0.14 * smooth(-1.3, 0.7, ly)) * (1 - smoother(0.3, 1.9, ly)) * r.m;
  if (rad > 1e-4) {
    const cx = (ly + 1.45) / 0.35;
    const ph = (-0.25 + 0.42 * 0.35 * (cx > 30 ? cx : Math.log1p(Math.exp(cx)))) * TAU;
    const sn = Math.sin(ph), cs = Math.cos(ph), off = -rad * U * sn, along = -0.1 * rad * U * cs;
    x += -uy * off + ux * along;
    y += ux * off + uy * along;
    const back = smooth(0, 0.4, -cs) * smooth(-1.5, -1.2, ly) * (1 - smooth(1.45, 1.62, ly));
    if (back > 0) {
      const hull = getRocketHullRadius(ly) + 0.3 * (1 - smooth(-0.9, -0.3, ly));
      out.a = 1 - 0.8 * back * r.m * (1 - smooth(hull, hull + 0.15, Math.abs(rad * sn)));
    }
  }
  out.x = x;
  out.y = y;
  return out;
}

function posAt(sig, r, out) {
  let lo = 0, hi = N - 1;
  if (sig <= 0) hi = 1;
  else if (sig >= QS[hi]) lo = hi - 1;
  else while (hi - lo > 1) {
    const m = (lo + hi) >> 1;
    if (QS[m] < sig) lo = m; else hi = m;
  }
  const q = clamp((sig - QS[lo]) / (QS[hi] - QS[lo] || 1), 0, 1);
  SP.x = lerp(QX[lo], QX[hi], q);
  SP.y = lerp(QY[lo], QY[hi], q);
  SP.tx = lerp(QTX[lo], QTX[hi], q);
  SP.ty = lerp(QTY[lo], QTY[hi], q);
  SP.r = lerp(QR[lo], QR[hi], q);
  return threadAt(SP.x, SP.y, SP.tx, SP.ty, SP.r, r, out);
}

const PACE_DT = 1 / 120;
function paceHead() {
  const t0 = T.streamStart, n = Math.ceil((T.threadEnd - t0) / PACE_DT), len = QS[N - 1];
  const rs = Array.from({ length: n + 1 }, (_, k) => rocketState(t0 + k * PACE_DT));
  const a = {}, b = {};
  let tNear = T.threadEnd;
  const run = (V, sig) => {
    let s = 0;
    tNear = T.threadEnd;
    for (let k = 0; k < n; k++) {
      if (sig) sig[k] = Math.min(s, len);
      const want = V * Math.sin(Math.PI * (k + 0.5) / n) * PACE_DT;
      posAt(s, rs[k], a);
      if (tNear === T.threadEnd && SP.r > rs[k].railS - 4.8 * L.U) tNear = t0 + k * PACE_DT;
      let lo = 0, hi = want * 1.6 + 0.01;
      for (let j = 0; j < 6; j++) {
        posAt(s + hi, rs[k + 1], b);
        if (Math.hypot(b.x - a.x, b.y - a.y) >= want) break;
        hi *= 2;
      }
      for (let j = 0; j < 14; j++) {
        const mid = (lo + hi) / 2;
        posAt(s + mid, rs[k + 1], b);
        if (Math.hypot(b.x - a.x, b.y - a.y) < want) lo = mid; else hi = mid;
      }
      s += (lo + hi) / 2;
    }
    if (sig) sig[n] = len;
    return s;
  };
  let lo = 0, hi = (len / (T.threadEnd - t0)) * 6;
  for (let j = 0; j < 22; j++) {
    const mid = (lo + hi) / 2;
    if (run(mid, null) < len) lo = mid; else hi = mid;
  }
  const sig = new Float64Array(n + 1);
  run(hi, sig);
  for (let i = 0, k = 0; i < N; i++) {
    while (k < n - 1 && sig[k + 1] < QS[i]) k++;
    TP[i] = t0 + (k + clamp((QS[i] - sig[k]) / (sig[k + 1] - sig[k] || 1), 0, 1)) * PACE_DT;
  }
  return { sig, n, tNear };
}

function measure() {
  DPR = Math.min(window.devicePixelRatio || 1, 2);
  W = stage.clientWidth;
  H = stage.clientHeight;
  hudCanvas.width = Math.round(W * DPR);
  hudCanvas.height = Math.round(H * DPR);
  if (renderer) {
    renderer.setPixelRatio(DPR);
    renderer.setSize(W, H, false);
    pcam.left = 0;
    pcam.right = W;
    pcam.top = 0;
    pcam.bottom = H;
    pcam.updateProjectionMatrix();
    pmat.uniforms.uDpr.value = DPR;
  }
  const vmin = Math.min(W, H), k = clamp(vmin / 900, 0.6, 1.25), tall = W / H < 0.85, margin = clamp(W * 0.035, 16, 60);
  const bulbH = clamp(vmin * 0.37, 150, 340), ps = (bulbH * 1.38) / 396;
  const bulb = { x: Math.max(W * 0.09, 120 * ps + 8), y: H - 205 * ps - Math.max(H * 0.03, 16), rot: BULB_TILT, s: ps };
  const rocketPx = clamp(vmin * 0.28, 120, 260), U = rocketPx / ROCKET_UNITS;
  const end = { x: W - margin - rocketPx * 0.3, y: margin + rocketPx * 0.5 };
  const dir = { x: Math.sin(ROCKET_HEADING), y: -Math.cos(ROCKET_HEADING) };
  const left = tall ? Math.max(margin, W * 0.07) : Math.max(W * 0.25, bulb.x + 150 * ps + 24);
  const fs = tall ? Math.min(W * 0.11, (W - left - margin) / 9.1) : Math.min((W - left - margin) / 10.2, H * 0.105);
  headline.classList.add('measuring');
  Object.assign(headline.style, { fontSize: `${fs}px`, left: `${left}px`, width: `${W - left - margin}px` });
  const hh = headline.offsetHeight;
  headline.style.top = `${tall ? Math.max(H * 0.25, margin + rocketPx * 1.15) : clamp((H - hh) / 2 + H * 0.02, margin + rocketPx * 0.9, H - hh - margin)}px`;
  const sb = stage.getBoundingClientRect();
  const wd = words.map((el) => {
    const q = el.getBoundingClientRect(), bl = el.querySelector('.bl').getBoundingClientRect().top - sb.top;
    const x0 = q.left - sb.left, y0 = q.top - sb.top, wfs = parseFloat(getComputedStyle(el).fontSize);
    return { x0, y0, w: q.width, h: q.height, fs: wfs, bl, cx: x0 + q.width / 2, cy: bl - wfs * 0.3, tAt: 1e9, on: 0 };
  });
  const sol = wd[wd.length - 1], r0 = { x: sol.x0 + sol.w + sol.fs * 0.3, y: sol.cy };
  const dr = Math.hypot(end.x - r0.x, end.y - r0.y);
  const railCurve = [
    r0, { x: Math.min(r0.x + dr * 0.24, W - margin - U), y: r0.y - dr * (tall ? 0.22 : 0.1) },
    { x: end.x - dir.x * dr * 0.5, y: end.y - dir.y * dr * 0.5 }, end,
  ];
  const railPts = Array.from({ length: 161 }, (_, i) => bezier(railCurve, i / 160));
  const ext = rocketPx * 1.4 + Math.max(W, H) * 0.12;
  for (let i = 1; i <= 16; i++) railPts.push({ x: end.x + dir.x * ext * (i / 16), y: end.y + dir.y * ext * (i / 16) });
  const rail = makePoly(railPts), railLand = rail.s[160], sMerge = railLand * 0.5, MP = polyAt(rail, sMerge, {});
  const a0 = { x: Math.min(MP.x + rocketPx * 0.45, W - U * 1.2), y: H + rocketPx * 0.8 };
  const da = Math.hypot(MP.x - a0.x, MP.y - a0.y);
  const climb = [a0, { x: a0.x, y: a0.y - da * 0.4 }, { x: MP.x - MP.tx * da * 0.4, y: MP.y - MP.ty * da * 0.4 }, MP];
  const flightPts = Array.from({ length: 80 }, (_, i) => bezier(climb, i / 80));
  for (let i = 0; i <= 60; i++) flightPts.push(polyAt(rail, lerp(sMerge, railLand, i / 60), {}));
  const flight = makePoly(flightPts);

  L = { k, wd, bulb, bulbH, rocketPx, U, rail, flight, climbLen: flight.s[80], sMerge };
  const { marks, anchors } = buildSpine();
  T.rocketGo = ROCKET_GO;
  L.pace = paceHead();
  for (let pass = 0; pass < 2; pass++) {
    const tNear = L.pace.tNear - 0.1;
    if (mergedAt() <= tNear) break;
    let lo = ROCKET_GO - 4, hi = T.rocketGo;
    for (let j = 0; j < 20; j++) {
      T.rocketGo = (lo + hi) / 2;
      if (mergedAt() <= tNear) lo = T.rocketGo; else hi = T.rocketGo;
    }
    T.rocketGo = lo;
    L.pace = paceHead();
  }
  wd.forEach((d, i) => { d.tAt = TP[marks[anchors[i]]]; });
  sampleWords();
  headline.classList.remove('measuring');
}

// ---- Sand drawing & HUD ----
function bulbPower(t) {
  const ft = t - T.bulbOn;
  if (ft <= 0) return 0;
  if (ft >= 0.6) return 0.975 + 0.025 * Math.sin(t * 9.1) * Math.sin(t * 3.7);
  const keys = [[0, 0], [0.06, 0.45], [0.12, 0.1], [0.24, 0.7], [0.32, 0.3], [0.6, 1]];
  for (let i = 1; i < keys.length; i++) {
    if (ft <= keys[i][0]) return lerp(keys[i - 1][1], keys[i][1], (ft - keys[i - 1][0]) / (keys[i][0] - keys[i - 1][0]));
  }
  return 1;
}

function gathered(x, y, g, h, reach) {
  if (g >= 1) { GP.x = x; GP.y = y; return GP; }
  const u = 1 - g, dist = u * u * reach * (0.25 + 1.5 * h), side = Math.sin(g * Math.PI) * (h - 0.5) * reach * 0.35;
  GP.x = x + WIND.x * dist - WIND.y * side;
  GP.y = y + WIND.y * dist + WIND.x * side;
  return GP;
}

const FLAME = 4500, flameStates = new Map();
const sgn = (v) => (v < 0 ? '−' : '+') + Math.abs(v).toFixed(2);

function render(t) {
  np = 0;
  prepareWind(performance.now() / 1000);
  for (const el of hudEls) el.classList.toggle('visible', t > 0.3);
  cue?.classList.toggle('visible', t > T.done);

  if (BP) {
    const p = bulbPower(t), b = L.bulb, c = Math.cos(b.rot), s = Math.sin(b.rot), reach = 260 * L.k;
    for (let i = 0; i < BP.n; i++) {
      const h = BP.h[i], g = outCubic(prog(T.bulbIn + h * 0.5, T.bulbIn + 0.8 + h * 0.5, t));
      if (g <= 0) continue;
      const dx = (BP.x[i] - 145) * b.s, dy = (BP.y[i] - 198) * b.s, l = BP.l[i];
      const { x, y } = gathered(b.x + dx * c - dy * s, b.y + dx * s + dy * c, g, h, reach);
      const a = lerp(0.07 + 0.3 * l, (0.12 + 0.75 * l) * (0.92 + 0.08 * Math.sin(t * 6 + h * 40)), p) * (0.4 + 0.6 * g);
      emit(x, y, lerp(0.86, BP.r[i], p) * a, lerp(0.88, BP.g[i], p) * a, lerp(0.92, BP.b[i], p) * a, l > 0.75 && p > 0 ? 1.7 : 1.25, h);
    }
  }

  const r = rocketState(t), o = {};
  let sig = -1;
  if (t >= T.streamStart) {
    const { sig: sg, n } = L.pace, k = Math.min((t - T.streamStart) / PACE_DT, n), i = Math.min(Math.floor(k), n - 1);
    sig = lerp(sg[i], sg[i + 1], k - i);
  }
  M = 0;
  let sHead = -1, wound = 0;
  if (sig > 0) {
    for (; M < N && QS[M] < sig; M++) {
      threadAt(QX[M], QY[M], QTX[M], QTY[M], QR[M], r, o);
      X[M] = o.x;
      Y[M] = o.y;
      AL[M] = o.a;
      D[M] = QS[M];
    }
    posAt(sig, r, o);
    X[M] = head.x = o.x;
    Y[M] = head.y = o.y;
    AL[M] = o.a;
    D[M++] = sig;
    S[0] = 0;
    for (let i = 1; i < M; i++) S[i] = S[i - 1] + Math.hypot(X[i] - X[i - 1], Y[i] - Y[i - 1]);
    sHead = S[M - 1];
    wound = r.m * prog(-1.5, 1.6, (SP.r - r.railS) / L.U);
  }

  L.wd.forEach((d, i) => {
    d.on = renderer ? smooth(d.tAt + 0.45, d.tAt + 1.05, t) : smooth(d.tAt - 0.3, d.tAt + 0.5, t);
    const v = d.on.toFixed(3);
    if (words[i]._o !== v) { words[i].style.opacity = v; words[i]._o = v; }
  });
  const tg = L.wd[SCALABLE].tAt + 0.5;
  growLetters.forEach((b, j) => {
    const g = inOutSine(prog(tg + j * 0.07, tg + 1 + j * 0.07, t)).toFixed(3);
    if (b._g !== g) { b.style.setProperty('--g', g); b._g = g; }
  });

  const wReach = 220 * L.k;
  L.wd.forEach((d, wi) => {
    const P = WS[wi], fade = 1 - d.on;
    if (!P || fade <= 0.02 || t < d.tAt - 0.6) return;
    for (let i = 0; i < P.n; i++) {
      const h = P.h[i], g = outCubic(prog(d.tAt - 0.45 + h * 0.4, d.tAt + 0.35 + h * 0.4, t));
      if (g <= 0) continue;
      const { x, y } = gathered(P.x[i], P.y[i], g, h, wReach);
      const a = (0.25 + 0.55 * g) * smooth(0, 0.25, g) * fade;
      emit(x, y, INK[0] * a, INK[1] * a, INK[2] * a, 1.2, h);
    }
  });

  if (sHead > 0 && M >= 2) {
    const k = L.k, sp = 0.55, dEnd = D[M - 1];
    for (let n = 0, d = 0, i = 1; d < dEnd; n++, d = n * sp) {
      while (i < M - 1 && D[i] < d) i++;
      const j = i - 1, span = D[i] - D[j] || 1, seg = S[i] - S[j] || 1, stretch = seg / span;
      const nx = -(Y[i] - Y[j]) / seg, ny = (X[i] - X[j]) / seg;
      for (let e = 0; e < 4 && e < stretch; e++) {
        const fill = e === 0 ? 1 : clamp(stretch - e, 0, 1);
        const q = clamp((d + (e ? hash(n * 7 + e) * sp : 0) - D[j]) / span, 0, 1);
        const x = lerp(X[j], X[i], q), y = lerp(Y[j], Y[i], q), m = n * 4 + e * 977;
        const h1 = hash(m + 1), h2 = hash(m + 2), h3 = hash(m + 3), h4 = hash(m + 4);
        const gauss = (h1 + h2 + h3 - 1.5) * 2;
        let a = fill * lerp(AL[j], AL[i], q);
        const lead = sHead - lerp(S[j], S[i], q);
        if (lead < 36) a *= 1 + 0.9 * (1 - lead / 36) ** 2;
        const off = gauss * 0.6 * k, ca = 0.9 * a;
        emit(x + nx * off, y + ny * off, INK[0] * ca, INK[1] * ca, INK[2] * ca, 1.35, h4);
        if (h3 < 0.4) {
          const o2 = gauss * 2.6 * k, sa = 0.3 * a;
          emit(x + nx * o2, y + ny * o2, INK[0] * sa, INK[1] * sa, INK[2] * sa, 1.2, h3);
        }
        if (h4 < 0.55) {
          const age = t - lerp(TP[j], i < M - 1 ? TP[i] : t, q);
          if (age > 0) {
            const period = 2.4 + 2.2 * h2, u = (age % period) / period;
            const dr = u ** 1.4 * (16 + 70 * h3) * k, spread = gauss * (1.5 + 14 * u) * k;
            const la = 0.6 * a * smooth(0, 0.06, u) * (1 - u) ** 1.6;
            if (la > 0.004) emit(x + WIND.x * dr + nx * spread, y + WIND.y * dr + ny * spread, INK[0] * la, INK[1] * la, INK[2] * la, 1.1, h1);
          }
        }
      }
    }
  }

  if (t > T.rocketGo - 0.3) {
    if (RP) {
      const c = Math.cos(r.rot), s = Math.sin(r.rot), U = L.U, lit = smooth(0.25, 1, wound);
      const near = sHead > 0, hr = 1 / (2 * (L.rocketPx * 0.28) ** 2);
      for (let i = 0; i < RP.n; i++) {
        const dx = RP.x[i] * U, dy = -RP.y[i] * U;
        const x = r.x + dx * c - dy * s, y = r.y + dx * s + dy * c;
        let v = 0.16 + 1.05 * lit;
        if (near) {
          const ex = x - head.x, ey = y - head.y;
          v += 0.55 * (1 - lit) * Math.exp(-(ex * ex + ey * ey) * hr);
        }
        emit(x, y, RP.r[i] * v, RP.g[i] * v, RP.b[i] * v, 1.3, RP.h[i]);
      }
    }
    const U = L.U;
    flameStates.clear();
    for (let i = 0; i < FLAME; i++) {
      const h1 = hash(i * 3 + 101), h2 = hash(i * 3 + 102), h3 = hash(i * 3 + 103);
      const life = 0.32 + 0.4 * h1, age = ((t / life + h2) % 1) * life, tb = t - age;
      if (tb < T.rocketGo - 0.3) continue;
      const key = Math.round(tb * 240);
      let rb = flameStates.get(key);
      if (!rb) { rb = rocketState(key / 240); flameStates.set(key, rb); }
      if (rb.thrust < 0.02) continue;
      const u = age / life, sn = Math.sin(rb.rot), cs = Math.cos(rb.rot), nz = rocketPt(rb, 0, -1.3);
      const along = age * U * (5 + 5 * h3) * rb.thrust, side = (h1 - 0.5) * (0.18 + u) * U * rb.thrust;
      const col = u < 0.18 ? [1, 0.97, 0.9] : u < 0.45 ? SUN : TANG;
      const a = (1 - u) ** 1.5 * (0.5 + 0.5 * rb.thrust) * 1.05;
      emit(nz.x - sn * along + cs * side, nz.y + cs * along + sn * side, col[0] * a, col[1] * a, col[2] * a, u < 0.2 ? 1.6 : 1.4, h3);
    }
  }

  if (renderer) {
    for (const [name, n] of [['position', 3], ['pcolor', 3], ['psize', 1]]) {
      const a = pgeom.attributes[name];
      a.clearUpdateRanges();
      a.addUpdateRange(0, np * n);
      a.needsUpdate = true;
    }
    pgeom.setDrawRange(0, np);
    renderer.render(pscene, pcam);
  }

  hctx.setTransform(DPR, 0, 0, DPR, 0, 0);
  hctx.clearRect(0, 0, W, H);
  hctx.strokeStyle = hctx.fillStyle = '#ecece8';
  hctx.lineWidth = 1;
  hctx.font = '500 10px Inter, -apple-system, sans-serif';
  if ('letterSpacing' in hctx) hctx.letterSpacing = '2.2px';
  hctx.textBaseline = 'middle';
  const tracker = (x, y, w, h, since, label, sub) => {
    const lk = outExpo(prog(since, since + 0.7, t));
    if (lk <= 0) return;
    const sc = lerp(1.9, 1, lk), a = lk * lerp(0.8, 0.42, smooth(since + 1.2, since + 2.6, t));
    const hw = (w * sc) / 2, hh = (h * sc) / 2, c = Math.min(9, hw * 0.4, hh * 0.4);
    hctx.globalAlpha = a;
    hctx.beginPath();
    for (const [sx, sy] of [[-1, -1], [1, -1], [1, 1], [-1, 1]]) {
      const cx = x + sx * hw, cy = y + sy * hh;
      hctx.moveTo(cx, cy - sy * c);
      hctx.lineTo(cx, cy);
      hctx.lineTo(cx - sx * c, cy);
    }
    hctx.stroke();
    const lw = Math.max(hctx.measureText(label).width, sub ? hctx.measureText(sub).width : 0);
    const right = x + hw + 8 + lw < W - 8;
    if (!right && !sub) return;
    hctx.textAlign = right ? 'left' : 'right';
    const lx = right ? x + hw + 8 : x - hw - 8;
    hctx.fillText(label, lx, y - hh + 8);
    if (sub) {
      hctx.globalAlpha = a * 0.7;
      hctx.fillText(sub, lx, y - hh + 22);
    }
    hctx.textAlign = 'left';
  };
  const bc = bulbPt(145, 175);
  tracker(bc.x, bc.y, L.bulbH * 0.62, L.bulbH * 0.78, T.bulbOn + 0.35, '01  SPARK');
  for (const [i, label] of Object.entries(TAGS)) {
    const d = L.wd[i];
    tracker(d.cx, d.y0 + d.h * 0.52, d.w + d.fs * 0.3, d.h * 0.9, d.tAt + 0.2, label);
  }
  if (t > T.rocketGo + 0.5) {
    const c = rocketPt(r, 0, 0.1);
    tracker(c.x, c.y, L.rocketPx * 0.62, L.rocketPx * 0.62, T.rocketGo + 0.5, '05  LAUNCH', `${sgn((c.x / W) * 2 - 1)} ${sgn(1 - (c.y / H) * 2)}`);
  }
  hctx.globalAlpha = 1;
}

let t0 = performance.now(), onScreen = true, looping = false;
function loop(now) {
  render((now - t0) / 1000);
  looping = onScreen;
  if (looping) requestAnimationFrame(loop);
}

async function boot() {
  const img = Object.assign(new Image(), { src: './assets/bulb.jpg?v=30' });
  const fonts = Promise.all([
    document.fonts.load('700 80px Inter'),
    document.fonts.load('italic 400 80px "Instrument Serif"'),
    document.fonts.load('500 10px Inter'),
  ]).catch(() => {});
  await Promise.race([Promise.all([fonts, img.decode().catch(() => {})]), new Promise((r) => setTimeout(r, 2500))]);
  const still = FIXED_T !== null ? FIXED_T : REDUCED ? T.done + 2 : null;
  STILL = still !== null;
  if (img.complete && img.naturalWidth) sampleBulb(img);
  else img.addEventListener('load', () => { sampleBulb(img); if (STILL) render(still); }, { once: true });
  try { sampleRocket(); } catch (err) { console.warn('rocket sampling failed', err); }
  measure();
  let pending = false, force = false;
  const relayout = (e) => {
    force = force || e?.type !== 'resize';
    if (pending) return;
    pending = true;
    requestAnimationFrame(() => {
      pending = false;
      if (!force && stage.clientWidth === W && stage.clientHeight === H && Math.min(devicePixelRatio || 1, 2) === DPR) return;
      force = false;
      measure();
      if (STILL) render(still);
    });
  };
  addEventListener('resize', relayout);
  document.fonts?.addEventListener?.('loadingdone', relayout);
  if (STILL) { render(still); return; }
  addEventListener('pointermove', onPointerMove, { passive: true });
  document.documentElement.addEventListener('pointerleave', () => { mouse.on = false; mouse.last = null; });
  t0 = performance.now();
  new IntersectionObserver(([e]) => {
    onScreen = e.isIntersecting;
    if (onScreen && !looping) { looping = true; requestAnimationFrame(loop); }
  }).observe(stage);
  looping = true;
  requestAnimationFrame(loop);
}
boot();
