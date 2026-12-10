// 2y3w.dev landing animation.
// A bulb switches on in the dark. A thread of light leaves its base and drifts through the words, which float
// in space and only appear where the light reaches them. It circles "scalable" once, winds twice around a
// rocket (lighting it up as it goes), and the rocket carries the thread off to the top-right corner.
// Layers, back to front: light behind the words (canvas), the words, the bulb (SVG), the rocket (WebGL),
// light in front of everything (canvas).

import * as THREE from './vendor/three.module.min.js';
import { createRealisticRocket, createStudioEnvironment } from './models.js?v=16';

const TAU = Math.PI * 2;
const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
const lerp = (a, b, k) => a + (b - a) * k;
const prog = (a, b, t) => clamp((t - a) / (b - a), 0, 1);
const smooth = (a, b, t) => { const k = prog(a, b, t); return k * k * (3 - 2 * k); };
// Motion curves: whatever travels starts slow, picks up speed and settles slowly.
const inOutCubic = (k) => (k < 0.5 ? 4 * k * k * k : 1 - Math.pow(-2 * k + 2, 3) / 2);
const inOutQuart = (k) => (k < 0.5 ? 8 * k ** 4 : 1 - Math.pow(-2 * k + 2, 4) / 2);
const inOutSine = (k) => (1 - Math.cos(Math.PI * k)) / 2;
const inOutSineInv = (y) => Math.acos(clamp(1 - 2 * y, -1, 1)) / Math.PI;
const outExpo = (k) => (k >= 1 ? 1 : 1 - Math.pow(2, -10 * k));

// ---- Timeline (seconds) --------------------------------------------------------------------------------
const T = {
  bulbIn: 0.2,
  bulbOn: 0.6,
  streamStart: 0.95,
  rocketGo: 1.4, // the rocket climbs in from below and onto the thread's path, still dark...
  threadEnd: 6.6, // ...the light catches it mid-flight and winds up around it, then runs on off screen
  land: 7.0, // the rocket settles in the top-right corner
  done: 8.0,
};

// ---- DOM ----------------------------------------------------------------------------------------------
const stage = document.getElementById('stage');
const words = [...document.querySelectorAll('#headline .w')];
const back = document.getElementById('back');
const front = document.getElementById('front');
const glCanvas = document.getElementById('gl');
const bctx = back.getContext('2d');
const fctx = front.getContext('2d');
const backGlow = document.getElementById('backGlow'), frontGlow = document.getElementById('frontGlow');
const bgctx = backGlow.getContext('2d'), fgctx = frontGlow.getContext('2d');
const GLOW_RES = 0.5; // the halo is blurred anyway, so it renders at half resolution
const bulbEl = document.getElementById('bulb');
const replayBtn = document.getElementById('replay');

const query = new URLSearchParams(location.search);
const FIXED_T = query.has('t') ? parseFloat(query.get('t')) : null; // ?t=9.5 freezes the animation at 9.5 s
const REDUCED = matchMedia('(prefers-reduced-motion: reduce)').matches;

// ---- Light sprites ------------------------------------------------------------------------------------
function sprite(r, g, b) {
  const c = document.createElement('canvas');
  c.width = c.height = 128;
  const x = c.getContext('2d');
  const gr = x.createRadialGradient(64, 64, 0, 64, 64, 64);
  gr.addColorStop(0, `rgba(${r},${g},${b},1)`);
  gr.addColorStop(0.12, `rgba(${r},${g},${b},0.6)`);
  gr.addColorStop(0.35, `rgba(${r},${g},${b},0.16)`);
  gr.addColorStop(0.7, `rgba(${r},${g},${b},0.035)`);
  gr.addColorStop(1, `rgba(${r},${g},${b},0)`);
  x.fillStyle = gr;
  x.fillRect(0, 0, 128, 128);
  return c;
}
const SPR = {
  white: sprite(255, 255, 255),
  warm: sprite(255, 216, 150),
  amber: sprite(255, 178, 96),
  filament: sprite(255, 236, 200),
  sun: sprite(255, 211, 75),
  tang: sprite(255, 114, 65),
  cool: sprite(222, 234, 255),
  smoke: sprite(150, 142, 138),
};
function glow(ctx, spr, x, y, r, a) {
  if (a <= 0.003 || r <= 0.5) return;
  ctx.globalAlpha = Math.min(1, a);
  ctx.drawImage(spr, x - r, y - r, r * 2, r * 2);
}

// ---- Engine flame ------------------------------------------------------------------------------------
// Prebaked once from soft blobs: a short white-hot core, a yellow body, an orange-red tail that thins
// out, with faint shock diamonds. Nozzle at the top centre, flame pointing down the canvas.
function bakeFlame(seed) {
  const c = document.createElement('canvas');
  c.width = 128; c.height = 512;
  const x = c.getContext('2d');
  x.globalCompositeOperation = 'lighter';
  let rs = seed;
  const rand = () => ((rs = (rs * 16807) % 2147483647) / 2147483647);
  const blob = (cx, cy, r, col, a) => {
    const g = x.createRadialGradient(cx, cy, 0, cx, cy, r);
    g.addColorStop(0, `rgba(${col},${a})`);
    g.addColorStop(0.45, `rgba(${col},${a * 0.45})`);
    g.addColorStop(1, `rgba(${col},0)`);
    x.fillStyle = g;
    x.fillRect(cx - r, cy - r, r * 2, r * 2);
  };
  const mix = (a, b, k) => a.map((v, i) => Math.round(v + (b[i] - v) * k)).join(',');
  const RED = [200, 50, 18], ORANGE = [255, 120, 40], YELLOW = [255, 196, 90], WHITE = [255, 246, 228];
  for (let i = 0; i < 90; i++) {
    const u = i / 89, y = 10 + u * 470;
    const wob = (rand() - 0.5) * 10 * u;
    const r = 16 + 26 * Math.sin(Math.min(1, u * 2.2) * Math.PI * 0.5) * (1 - u * 0.55);
    const col = u < 0.35 ? mix(YELLOW, ORANGE, u / 0.35) : mix(ORANGE, RED, (u - 0.35) / 0.65);
    blob(64 + wob, y, r * (0.9 + rand() * 0.3), col, 0.2 * (1 - u) ** 1.3);
  }
  for (let i = 0; i < 40; i++) {
    const u = i / 39, y = 6 + u * 150;
    blob(64, y, 14 - u * 8, mix(WHITE, YELLOW, u), 0.34 * (1 - u * 0.7));
  }
  for (const [y, r] of [[78, 9], [138, 8], [192, 7]]) blob(64, y, r, '255,226,170', 0.32);
  return c;
}
const FLAMES = [bakeFlame(7), bakeFlame(91), bakeFlame(353)];

// The bulb is the real Edison photo: a dim copy for the cold glass, the lit copy faded in by power.
bulbEl.innerHTML = '<img class="off" src="./assets/bulb.jpg?v=16" alt=""><img class="on" src="./assets/bulb.jpg?v=16" alt="">';

// ---- Rocket (WebGL) -----------------------------------------------------------------------------------
// If WebGL is unavailable the rest of the animation still runs, just without the rocket model.
let renderer = null, scene, camera, rocket, pivot, threadLight, coilLight;
try {
  renderer = new THREE.WebGLRenderer({ canvas: glCanvas, alpha: true, antialias: true, powerPreference: 'high-performance' });
  renderer.setClearColor(0x000000, 0);
  renderer.outputColorSpace = THREE.SRGBColorSpace;
  renderer.toneMapping = THREE.ACESFilmicToneMapping;
  renderer.toneMappingExposure = 1.05;
  scene = new THREE.Scene();
  scene.environment = createStudioEnvironment(renderer).texture;
  camera = new THREE.PerspectiveCamera(16, 1, 0.1, 1000);
  rocket = createRealisticRocket();
  pivot = new THREE.Group(); // rolls the rocket in the screen plane; the rocket inside keeps a 3/4 view
  rocket.group.rotation.set(0.08, -0.5, 0);
  // The engine flare sprite renders as a dark disc on a transparent canvas; the 2D light layer draws the bloom instead.
  rocket.group.traverse((o) => { if (o.isSprite || o.material?.type === 'ShaderMaterial') o.visible = false; });
  pivot.add(rocket.group);
  scene.add(pivot);
  // The thread's own light follows its head around the rocket, so the rocket appears where it passes.
  threadLight = new THREE.PointLight(0xffdcae, 0, 2.6, 2);
  coilLight = new THREE.PointLight(0xffe6c4, 0, 4, 2); // the finished coil keeps the near side lit
  scene.add(threadLight, coilLight);
} catch (err) {
  console.warn('WebGL unavailable, rocket model skipped', err);
  renderer = null;
}
const ROCKET_UNITS = 2.95; // nozzle to nose tip, in model units

// ---- Layout -------------------------------------------------------------------------------------------
// Each word: centre (fraction of the screen), size (x base font size), tilt (degrees), and the direction the
// thread runs through it (1 left to right, -1 right to left, 0 = it circles the word instead).
// "software" (index 5) is placed relative to "solutions" in measure(): its "ware" sits right above "sol".
const LAYOUT_WIDE = [
  [0.22, 0.25, 0.58, -4, 1],
  [0.335, 0.18, 0.72, 3, 1],
  [0.53, 0.2, 1.15, -2, 1],
  [0.33, 0.385, 0.42, 3, 1],
  [0.48, 0.52, 1.12, -1.5, 0],
  [0, 0, 0.98, -6, 1],
  [0.6, 0.85, 1.08, -2, 1],
];
const LAYOUT_TALL = [
  [0.26, 0.15, 0.62, -4, 1],
  [0.52, 0.115, 0.76, 3, 1],
  [0.55, 0.21, 1.12, -2, 1],
  [0.3, 0.295, 0.46, 3, 1],
  [0.5, 0.37, 0.98, -1.5, 0],
  [0, 0, 0.96, -6, 1],
  [0.55, 0.61, 1.02, -2, 1],
];
// "scalable" grows letter by letter as it is lit: from 0.8 em each to 0.86 (s) ... 1.24 em (e).
const GROW_FROM = 0.8, GROW_TO = [0.6, 1.6];
const SCALABLE = 4;

let W = 0, H = 0, DPR = 1, L = null;
const BULB_TILT = (-12 * Math.PI) / 180; // leaning slightly to the left
const ROCKET_HEADING = (36 * Math.PI) / 180;

function measure() {
  DPR = Math.min(window.devicePixelRatio || 1, 2);
  W = stage.clientWidth;
  H = stage.clientHeight;
  for (const c of [back, front]) {
    c.width = Math.round(W * DPR);
    c.height = Math.round(H * DPR);
  }
  for (const c of [backGlow, frontGlow]) {
    c.width = Math.round(W * DPR * GLOW_RES);
    c.height = Math.round(H * DPR * GLOW_RES);
  }
  if (renderer) {
    renderer.setPixelRatio(DPR);
    renderer.setSize(W, H, false);
  }

  const vmin = Math.min(W, H);
  const k = clamp(vmin / 900, 0.6, 1.25);
  const tall = W / H < 0.85;
  const lay = tall ? LAYOUT_TALL : LAYOUT_WIDE;
  const base = tall ? Math.min(W * 0.165, H * 0.085) : Math.min(W * 0.076, H * 0.135);
  const wd = words.map((el, i) => {
    const [fx, fy, size, tilt, dir] = lay[i];
    const fs = base * size;
    el.style.fontSize = `${fs}px`;
    const w = el.offsetWidth, h = el.offsetHeight;
    return {
      cx: clamp(fx * W, w / 2 + 6, W - w / 2 - 6), cy: fy * H, w, h, fs,
      tilt: (tilt * Math.PI) / 180, dir, seed: i * 1.73 + 0.4,
      line: 0.08 * fs + 0.64 * fs - h / 2, // the x-height middle, from the box centre
    };
  });
  // "software" overlaps "solutions" like a stacked lockup: its right half ("ware") right above "sol".
  const sol = wd[6], sw = wd[5];
  sw.cx = clamp(sol.cx - sol.w / 2 + sol.w * 0.36 - sw.w / 2, sw.w / 2 + 6, W - sw.w / 2 - 6);
  sw.cy = sol.cy - sol.fs * 0.84;
  wd[SCALABLE].ax = letterX();

  const bulbH = clamp(vmin * 0.37, 150, 340);
  // Photo is 290x396; the glass and base span about 72% of its height.
  const eh = bulbH * 1.38, ew = eh * 290 / 396, ps = eh / 396;
  const bulb = { x: Math.max(W * 0.09, 120 * ps + 8), y: H - 205 * ps - Math.max(H * 0.03, 16), rot: BULB_TILT, s: ps };
  bulbEl.style.width = `${ew}px`;
  bulbEl.style.height = `${eh}px`;
  bulbEl.style.transform = `translate3d(${bulb.x - ew / 2}px, ${bulb.y - eh / 2}px, 0) rotate(${bulb.rot}rad)`;

  const rocketPx = clamp(vmin * 0.28, 120, 260);
  const U = rocketPx / ROCKET_UNITS; // pixels per model unit
  const margin = clamp(W * 0.035, 16, 60);
  const end = { x: W - margin - rocketPx * 0.3, y: margin + rocketPx * 0.5 };
  const dir = { x: Math.sin(ROCKET_HEADING), y: -Math.cos(ROCKET_HEADING) };

  // The rail: the thread's last stretch, out of "solutions", up to the corner and off screen. It is laid
  // first; the rocket then climbs in from below, merges onto it and flies along it, into the thread.
  const r0 = { x: sol.cx + sol.w * 0.56, y: sol.cy + sol.line };
  const dr = Math.hypot(end.x - r0.x, end.y - r0.y);
  const railCurve = [r0, { x: Math.min(r0.x + dr * 0.4, W - margin - U), y: r0.y - (tall ? dr * 0.2 : 0) }, { x: end.x - dir.x * dr * 0.55, y: end.y - dir.y * dr * 0.55 }, end];
  const railPts = [];
  for (let i = 0; i <= 160; i++) railPts.push(bezier(railCurve, i / 160));
  const ext = rocketPx * 1.4 + Math.max(W, H) * 0.12;
  for (let i = 1; i <= 16; i++) railPts.push({ x: end.x + dir.x * ext * (i / 16), y: end.y + dir.y * ext * (i / 16) });
  const rail = makePoly(railPts);
  const railLand = rail.s[160]; // the rocket's centre at the corner

  // The rocket's climb: in from below the screen, tangent onto the rail halfway along, then along it.
  const sMerge = railLand * 0.5, M = polyAt(rail, sMerge, {});
  const a0 = { x: Math.min(M.x + rocketPx * 0.45, W - U * 1.2), y: H + rocketPx * 0.8 };
  const da = Math.hypot(M.x - a0.x, M.y - a0.y);
  const climb = [a0, { x: a0.x, y: a0.y - da * 0.4 }, { x: M.x - M.tx * da * 0.4, y: M.y - M.ty * da * 0.4 }, M];
  const flightPts = [];
  for (let i = 0; i < 80; i++) flightPts.push(bezier(climb, i / 80));
  for (let i = 0; i <= 60; i++) flightPts.push(polyAt(rail, lerp(sMerge, railLand, i / 60), {}));
  const flight = makePoly(flightPts);
  const climbLen = flight.s[80];

  if (camera) {
    camera.aspect = W / H;
    camera.fov = 16;
    camera.position.set(0, 0, H / U / 2 / Math.tan((8 * Math.PI) / 180));
    camera.near = 0.1;
    camera.far = camera.position.z * 3;
    camera.updateProjectionMatrix();
    renderer.compile(scene, camera); // compile shaders now, not on the rocket's first frame
  }

  L = { k, wd, bulb, bulbH, rocketPx, U, rail, flight, climbLen, sMerge };
}

function bulbPt(lx, ly) {
  const b = L.bulb, dx = (lx - 145) * b.s, dy = (ly - 198) * b.s, c = Math.cos(b.rot), s = Math.sin(b.rot);
  return { x: b.x + dx * c - dy * s, y: b.y + dx * s + dy * c };
}
/** A point on the rocket, in model units: `lx` across, `ly` along the axis (nose up), to screen pixels. */
function rocketPt(r, lx, ly) {
  const dx = lx * L.U, dy = -ly * L.U, c = Math.cos(r.rot), s = Math.sin(r.rot);
  return { x: r.x + dx * c - dy * s, y: r.y + dx * s + dy * c };
}
function wordPose(i, t) {
  const d = L.wd[i], k = L.k;
  return {
    x: d.cx + Math.sin(t * 0.29 + d.seed) * 8 * k,
    y: d.cy + Math.sin(t * 0.41 + d.seed * 1.3) * 10 * k,
    rot: d.tilt + Math.sin(t * 0.23 + d.seed) * 0.01,
  };
}
/** A point in a word's own frame (`u` along the line, `v` down from the centre) to screen pixels. */
/** Centre of the first "a" in "scalable", across the word from its middle. */
function letterX() {
  const b = growLetters[2];
  return b.offsetLeft + b.offsetWidth / 2 - words[SCALABLE].offsetWidth / 2;
}

function wordPt(p, u, v) {
  const c = Math.cos(p.rot), s = Math.sin(p.rot);
  return { x: p.x + u * c - v * s, y: p.y + u * s + v * c };
}

// ---- Rocket motion ------------------------------------------------------------------------------------
function bezier(P, k) {
  const u = 1 - k;
  return {
    x: u * u * u * P[0].x + 3 * u * u * k * P[1].x + 3 * u * k * k * P[2].x + k * k * k * P[3].x,
    y: u * u * u * P[0].y + 3 * u * u * k * P[1].y + 3 * u * k * k * P[2].y + k * k * k * P[3].y,
    tx: 3 * u * u * (P[1].x - P[0].x) + 6 * u * k * (P[2].x - P[1].x) + 3 * k * k * (P[3].x - P[2].x),
    ty: 3 * u * u * (P[1].y - P[0].y) + 6 * u * k * (P[2].y - P[1].y) + 3 * k * k * (P[3].y - P[2].y),
  };
}

/** Distance covered (0..1) with a steady cruise: a gentle 15% speed-up and a 25% settle. */
function cruise(k) {
  const a = 0.15, d = 0.25, v = 1 / (1 - a / 2 - d / 2);
  if (k <= 0) return 0;
  if (k >= 1) return 1;
  if (k < a) return (v * k * k) / (2 * a);
  if (k <= 1 - d) return v * (k - a / 2);
  const r = 1 - k;
  return 1 - (v * r * r) / (2 * d);
}

/** A dense polyline with arc length and unit tangents, for sampling a path at a distance along it. */
function makePoly(pts) {
  const n = pts.length, P = { n, x: new Float64Array(n), y: new Float64Array(n), s: new Float64Array(n), tx: new Float64Array(n), ty: new Float64Array(n) };
  for (let i = 0; i < n; i++) {
    P.x[i] = pts[i].x; P.y[i] = pts[i].y;
    if (i) P.s[i] = P.s[i - 1] + Math.hypot(P.x[i] - P.x[i - 1], P.y[i] - P.y[i - 1]);
  }
  for (let i = 0; i < n; i++) {
    const a = Math.max(0, i - 1), b = Math.min(n - 1, i + 1);
    const dx = P.x[b] - P.x[a], dy = P.y[b] - P.y[a], l = Math.hypot(dx, dy) || 1;
    P.tx[i] = dx / l; P.ty[i] = dy / l;
  }
  return P;
}
function polyAt(P, s, out) {
  s = clamp(s, 0, P.s[P.n - 1]);
  let lo = 0, hi = P.n - 1;
  while (hi - lo > 1) { const m = (lo + hi) >> 1; if (P.s[m] < s) lo = m; else hi = m; }
  const q = P.s[hi] > P.s[lo] ? (s - P.s[lo]) / (P.s[hi] - P.s[lo]) : 0;
  out.x = lerp(P.x[lo], P.x[hi], q); out.y = lerp(P.y[lo], P.y[hi], q);
  const tx = lerp(P.tx[lo], P.tx[hi], q), ty = lerp(P.ty[lo], P.ty[hi], q), l = Math.hypot(tx, ty) || 1;
  out.tx = tx / l; out.ty = ty / l;
  return out;
}

/**
 * The rocket at time t: on its climb, then on the rail. `railS` is its centre's distance along the rail
 * (negative-going before it merges); `m` (0..1) is how far it has flown into the thread.
 */
function rocketState(t) {
  const { flight, climbLen, sMerge, rocketPx } = L;
  const s = cruise(prog(T.rocketGo, T.land, t)) * flight.s[flight.n - 1];
  const q = polyAt(flight, s, {});
  let { x, y } = q;
  let rot = Math.atan2(q.tx, -q.ty);
  const onRail = s - climbLen;
  const inFlight = t > T.rocketGo - 0.3 && t < T.land;
  const thrust = inFlight ? 0.85 * smooth(T.rocketGo - 0.3, T.rocketGo + 0.2, t) : t >= T.land ? lerp(0.85, 0.32, smooth(T.land - 0.6, T.land + 0.3, t)) : 0;
  const h = smooth(T.land - 0.2, T.land + 1.4, t);
  x += Math.sin(t * 1.2) * 2.4 * h;
  y += Math.sin(t * 1.7 + 0.6) * 3.4 * h;
  rot += Math.sin(t * 1.0) * 0.015 * h;
  return {
    x, y, rot,
    thrust: Math.max(thrust, t >= T.land ? 0.32 : 0),
    railS: sMerge + onRail,
    m: smooth(-rocketPx * 0.9, rocketPx * 0.1, onRail),
  };
}

// ---- The thread: waypoints -> dense samples ------------------------------------------------------------
// Waypoint: spine position; coil amplitude A and phase phi; base depth (1 in front, -1 behind); wrap (1 = the
// coil's phase decides front/back); gap (the
// stretch to the next waypoint hangs free and sways gently, like a real thread).
const HELIX = [ // along the axis, coil radius (model units), turns: a loose turn and a bit, fins to nose
  [-1.25, 0.9, 0], [-0.6, 0.84, 0.3], [0, 0.8, 0.6], [0.6, 0.74, 0.9], [1.15, 0.56, 1.15], [1.57, 0, 1.3],
];

/** HELIX column `c` (1 = radius, 2 = turns) at axis position ly, extended past both ends. */
function helixAt(ly, c) {
  const H0 = HELIX[0], Hn = HELIX[HELIX.length - 1];
  // Below the fins: at fin radius, held to one side (a quarter turn back), clear of the exhaust.
  if (ly <= H0[0]) return c === 1 ? H0[1] : H0[2] - 0.25 * (1 - smooth(H0[0] - 2.6, H0[0], ly));
  if (ly >= Hn[0]) return c === 1 ? 0 : Hn[2] + (ly - Hn[0]) * 0.69;
  let i = 1;
  while (HELIX[i][0] < ly) i++;
  const a = HELIX[i - 1], b = HELIX[i];
  return lerp(a[c], b[c], (ly - a[0]) / (b[0] - a[0]));
}

function waypoints(r, t) {
  const wp = [];
  const add = (p, o = {}) => { wp.push({ x: p.x, y: p.y, A: 0, af: 0, phi: 0, base: 1, wrap: 0, pin: 0, sig: 0, gap: false, ...o }); };
  const gapNext = () => { wp[wp.length - 1].gap = true; };

  // Out of the bulb's contact with a soft curl around the base, then up past the glass, free.
  for (const [lx, ly] of [[145, 366], [144, 392], [168, 416], [226, 404], [318, 280], [340, 140]]) add(bulbPt(lx, ly));
  gapNext();

  const poses = L.wd.map((d, i) => wordPose(i, t));
  const centre = (i) => wordPt(poses[i], 0, L.wd[i].line);
  const anchors = [];
  L.wd.forEach((d, i) => {
    const p = poses[i];
    if (d.dir !== 0) {
      // Through the word along the way the thread is already travelling, so it never kinks:
      // in behind the word, out in front of it (the other way round on odd words).
      const from = i === 0 ? wp[wp.length - 1] : centre(i - 1);
      const to = i === L.wd.length - 1 ? { x: L.rail.x[0], y: L.rail.y[0] } : centre(i + 1); // the last word aims up the rail
      const c = centre(i);
      const len = Math.hypot(to.x - from.x, to.y - from.y) || 1;
      const ux = (to.x - from.x) / len, uy = (to.y - from.y) / len;
      const half = Math.min(d.w * 0.16, len * 0.1);
      const b0 = i % 2 ? 1 : -1;
      add({ x: c.x - ux * half, y: c.y - uy * half }, { base: b0, pin: 0.3 });
      anchors.push(wp.length - 1);
      add({ x: c.x + ux * half, y: c.y + uy * half }, { base: -b0, pin: 0.3 });
    } else {
      // One slow, widening loop around the word, like a ring (behind across the top, in front across
      // the bottom), then down through the first "a" and on.
      const rx0 = d.w / 2 + d.fs * 0.4, ry0 = d.fs * 0.72, n = 18, R = d.fs * 0.5;
      const top = d.line - ry0 * 1.05;
      // End the ring over the top just right of the "a", then a rounded quarter turn straight down through it.
      const th0 = -Math.PI, th1 = -2 * Math.PI - Math.acos(clamp((d.ax + R * 1.6) / (rx0 * 1.1), -0.9, 0.9));
      for (let j = 0; j <= n; j++) {
        if (j === 3) anchors.push(wp.length);
        const th = lerp(th0, th1, j / n), grow = 1 + 0.1 * (j / n);
        const q = wordPt({ ...p, rot: p.rot - 0.13 * (1 - j / n) }, rx0 * grow * Math.cos(th), d.line + ry0 * grow * Math.sin(th));
        add(q, { base: Math.sin(th), pin: 0.6 * smooth(0, 4, j) });
      }
      for (let j = 1; j <= 4; j++) {
        const a = (j / 4) * Math.PI / 2; // from heading left to heading down
        add(wordPt(p, d.ax + R - R * Math.sin(a), top + R - R * Math.cos(a)), { base: -1, pin: 0.6 });
      }
      add(wordPt(p, d.ax, d.line), { base: 0, pin: 0.6 });
      add(wordPt(p, d.ax, d.line + d.fs * 0.55), { base: 1, pin: 0.3 });
      add(wordPt(p, d.ax - d.fs * 0.06, d.line + d.fs * 1.1), { base: 1 });
    }
    gapNext();
  });

  // The rail, up to the corner and off screen. Where the rocket is on it, the thread follows the rocket's
  // own straight axis and winds around its body (front or back by the coil's phase). Behind the rocket it
  // runs alongside the exhaust, not through it, easing back onto the rail further down. All of it grows in
  // as the rocket flies into the thread.
  const rail = L.rail, total = rail.s[rail.n - 1], step = 0.16 * L.U, q = {};
  let coilFrom = -1, coilTo = -1;
  for (let sR = 0; sR <= total; sR += step) {
    polyAt(rail, sR, q);
    const ly = (sR - r.railS) / L.U;
    const near = r.m * smooth(-4.4, -1.6, ly);
    const onAxis = r.m * smooth(-3.6, -1.2, ly) * (1 - smooth(1.6, 3.0, ly));
    const ax = rocketPt(r, 0, ly);
    const coil = r.m * smooth(-1.75, -1.2, ly);
    if (ly > -1.6 && coilFrom < 0) coilFrom = wp.length;
    if (ly < 1.6) coilTo = wp.length;
    add({ x: lerp(q.x, ax.x, onAxis), y: lerp(q.y, ax.y, onAxis) }, {
      // Wound so the side it runs along behind the rocket is the side away from the exhaust trail.
      A: -helixAt(ly, 1) * near * L.U, af: helixAt(ly, 1) * smooth(-4.4, -1.6, ly) * L.U, phi: helixAt(ly, 2) * TAU, base: 1, wrap: coil,
      pin: smooth(0, L.rocketPx * 0.6, sR), sig: r.m * (0.42 * coil + 0.85 * smooth(-5.5, -3.2, ly) * (1 - coil)),
    });
  }
  return { wp, anchors, coilFrom, coilTo };
}

const CAP = 12000;
const SX = new Float32Array(CAP), SY = new Float32Array(CAP), SWAY = new Float32Array(CAP);
const AMP = new Float32Array(CAP), PH = new Float32Array(CAP), BASE = new Float32Array(CAP);
const WRAP = new Float32Array(CAP), PIN = new Float32Array(CAP), SIG = new Float32Array(CAP), AF = new Float32Array(CAP);
const TX = new Float32Array(CAP), TY = new Float32Array(CAP), AR = new Float32Array(CAP);
const S0 = new Float64Array(CAP), ST = new Float64Array(CAP);
const X = new Float32Array(CAP), Y = new Float32Array(CAP), D = new Float32Array(CAP), S = new Float64Array(CAP);
let N = 0;
const tmp = { x: 0, y: 0 };

function catmull(p0, p1, p2, p3, k, out) {
  // Centripetal Catmull-Rom: smooth, no cusps or overshoot on uneven spacing.
  const d = (a, b) => Math.max(1e-3, Math.sqrt(Math.hypot(b.x - a.x, b.y - a.y)));
  const t1 = d(p0, p1), t2 = t1 + d(p1, p2), t3 = t2 + d(p2, p3);
  const t = t1 + (t2 - t1) * k;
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

function sampleThread(wp, t) {
  N = 0;
  const marks = [0];
  for (let i = 0; i < wp.length - 1; i++) {
    const p1 = wp[i], p2 = wp[i + 1];
    const p0 = i > 0 ? wp[i - 1] : { x: 2 * p1.x - p2.x, y: 2 * p1.y - p2.y };
    const p3 = i + 2 < wp.length ? wp[i + 2] : { x: 2 * p2.x - p1.x, y: 2 * p2.y - p1.y };
    const n = clamp(Math.ceil(Math.hypot(p2.x - p1.x, p2.y - p1.y) / 3.5), 2, 700);
    for (let j = i === 0 ? 0 : 1; j <= n && N < CAP; j++) {
      const k = j / n;
      catmull(p0, p1, p2, p3, k, tmp);
      SX[N] = tmp.x; SY[N] = tmp.y;
      AMP[N] = lerp(p1.A, p2.A, k); PH[N] = lerp(p1.phi, p2.phi, k);
      BASE[N] = lerp(p1.base, p2.base, k); WRAP[N] = lerp(p1.wrap, p2.wrap, k); PIN[N] = lerp(p1.pin, p2.pin, k); SIG[N] = lerp(p1.sig, p2.sig, k); AF[N] = lerp(p1.af, p2.af, k);
      SWAY[N] = p1.gap ? Math.sin(Math.PI * k) : 0;
      N++;
    }
    marks.push(N - 1);
  }
  // Let the free runs sway gently, then smooth everything so no bend is ever sharp.
  arcLength(SX, SY);
  const swayAmp = 14 * L.k;
  for (let i = 0; i < N; i++) {
    const a = Math.max(0, i - 1), b = Math.min(N - 1, i + 1);
    const tx = SX[b] - SX[a], ty = SY[b] - SY[a], l = Math.hypot(tx, ty) || 1;
    const off = SWAY[i] * swayAmp * Math.sin(S[i] * 0.0042 - t * 0.85);
    TX[i] = SX[i] - (ty / l) * off;
    TY[i] = SY[i] + (tx / l) * off;
  }
  SX.set(TX.subarray(0, N));
  SY.set(TY.subarray(0, N));
  // A wide kernel (twice, for a rounder one), pinned at the bulb and along the rail the rocket flies on
  // (the coil is wound on afterwards).
  const sigFree = 90 * L.k, pinLen = sigFree * 1.2;
  const freeKeep = (i, a) => Math.max(PIN[i], 1 - smooth(0, pinLen, a));
  smoothPath(SX, SY, N - 1, () => sigFree, freeKeep);
  smoothPath(SX, SY, N - 1, () => sigFree, freeKeep);
  // The head runs on a timing length: this un-coiled path plus the full coil's winding, so it keeps an even
  // pace along what's drawn (no dash through the coil) and the coil growing in never jolts it.
  arcLength(SX, SY);
  S0.set(S.subarray(0, N));
  ST[0] = 0;
  for (let i = 1; i < N; i++) {
    const ds = S0[i] - S0[i - 1], wind = 0.5 * (AF[i] + AF[i - 1]) * (PH[i] - PH[i - 1]);
    ST[i] = ST[i - 1] + Math.sqrt(ds * ds + wind * wind);
  }

  // The helix around the rocket: the thread winds about the axis (A, phi), front or back by its phase.
  for (let i = 0; i < N; i++) {
    const a = Math.max(0, i - 1), b = Math.min(N - 1, i + 1);
    const tx = SX[b] - SX[a], ty = SY[b] - SY[a], l = Math.hypot(tx, ty) || 1;
    // Across the axis by the coil's phase, and a little along it, as if seen slightly from above: the
    // turns read as soft rings instead of a flat zigzag.
    const off = AMP[i] * Math.sin(PH[i]), along = -0.35 * Math.abs(AMP[i]) * Math.cos(PH[i]);
    X[i] = SX[i] - (ty / l) * off + (tx / l) * along;
    Y[i] = SY[i] + (tx / l) * off + (ty / l) * along;
    D[i] = lerp(BASE[i], Math.cos(PH[i]), WRAP[i]);
  }
  // Then the whole thread once more, with a kernel sized per stretch (tight on the coils, so they keep
  // their shape), so the coils and where they meet the rail are one smooth piece.
  const sigAt = (i) => Math.max(SIG[i] * L.U, 18 * L.k);
  smoothPath(X, Y, N - 1, sigAt, (i, a) => 1 - smooth(0, 30, a));
  smoothPath(X, Y, N - 1, sigAt, (i, a) => 1 - smooth(0, 30, a));
  arcLength(X, Y);
  return marks;
}

function arcLength(xs, ys) {
  S[0] = 0;
  for (let i = 1; i < N; i++) S[i] = S[i - 1] + Math.hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]);
}

/**
 * Gaussian-smooths a polyline by arc length, so no bend is ever tighter than a gentle curve.
 * `sigmaAt(i)` is the kernel width in px at sample i; `keepAt(i, arc, len)` (0..1) pins a sample in place.
 */
function smoothPath(xs, ys, end, sigmaAt, keepAt) {
  end = Math.min(end, N - 1);
  const arc = AR;
  arc[0] = 0;
  for (let i = 1; i <= end; i++) arc[i] = arc[i - 1] + Math.hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]);
  const len = arc[end];
  for (let i = 0; i <= end; i++) {
    const sigma = sigmaAt(i), keep = keepAt(i, arc[i], len);
    if (sigma < 0.5 || keep >= 1) { TX[i] = xs[i]; TY[i] = ys[i]; continue; }
    const reach = sigma * 2.5;
    let wx = 0, wy = 0, ws = 0;
    for (let j = i; j >= 0 && arc[i] - arc[j] <= reach; j--) {
      const d = (arc[i] - arc[j]) / sigma, w = Math.exp(-0.5 * d * d);
      wx += xs[j] * w; wy += ys[j] * w; ws += w;
    }
    for (let j = i + 1; j <= end && arc[j] - arc[i] <= reach; j++) {
      const d = (arc[j] - arc[i]) / sigma, w = Math.exp(-0.5 * d * d);
      wx += xs[j] * w; wy += ys[j] * w; ws += w;
    }
    TX[i] = lerp(wx / ws, xs[i], keep); TY[i] = lerp(wy / ws, ys[i], keep);
  }
  xs.set(TX.subarray(0, end + 1));
  ys.set(TY.subarray(0, end + 1));
}

function indexIn(arr, s) {
  if (s <= 0) return 0;
  let lo = 0, hi = N - 1;
  if (s >= arr[hi]) return hi;
  while (hi - lo > 1) { const m = (lo + hi) >> 1; if (arr[m] < s) lo = m; else hi = m; }
  return hi;
}

function indexAt(s) {
  return indexIn(S, s);
}
function pointAt(s, out) {
  const i = indexAt(s), j = Math.max(0, i - 1);
  const q = S[i] > S[j] ? clamp((s - S[j]) / (S[i] - S[j]), 0, 1) : 1;
  out.x = lerp(X[j], X[i], q);
  out.y = lerp(Y[j], Y[i], q);
  out.d = D[i];
  return out;
}

// ---- Drawing the thread -------------------------------------------------------------------------------
// Matched to the lit filament in the photo, as pure light: a thin white-hot wire with a champagne edge;
// the halo is blurred separately. Every layer adds, so it never darkens what's beneath it.
const PROFILE = [
  { w: 3.4, a: 0.3, col: 'rgb(246,205,150)' },
  { w: 2.2, a: 0.75, col: 'rgb(255,232,196)' },
  { w: 1.2, a: 1, col: 'rgb(255,251,244)' },
];
// Into the blurred halo canvases: a near amber glow and a wider, fainter one.
const HALO = [
  { w: 9, a: 0.18, col: 'rgb(255,160,80)' },
  { w: 3.5, a: 0.85, col: 'rgb(255,190,120)' },
];
const runs = [];

function drawThread(sHead, intensity) {
  if (sHead <= 0) return;
  const hi = indexAt(sHead);
  const head = pointAt(sHead, {});
  runs.length = 0;
  let start = 0, isFront = D[0] >= 0;
  const flush = (end, last) => {
    const p = new Path2D();
    p.moveTo(X[start], Y[start]);
    for (let i = start + 1; i <= end; i++) p.lineTo(X[i], Y[i]);
    if (last) p.lineTo(head.x, head.y);
    runs.push({ p, front: isFront });
  };
  for (let i = 1; i < hi; i++) {
    const f = D[i] >= 0;
    if (f !== isFront || i - start >= 40) {
      flush(i, false);
      start = i; isFront = f;
    }
  }
  flush(Math.max(start, hi - 1), true);

  const k = L.k;
  for (const ctx of [bctx, fctx]) {
    ctx.globalCompositeOperation = 'lighter';
    ctx.lineCap = 'butt';
    ctx.lineJoin = 'round';
  }
  for (const layer of PROFILE) {
    for (const r of runs) {
      const ctx = r.front ? fctx : bctx;
      ctx.globalAlpha = layer.a * intensity;
      ctx.strokeStyle = layer.col;
      ctx.lineWidth = Math.max(layer.w * k, layer.w * 0.6);
      ctx.stroke(r.p);
    }
  }
  for (const layer of HALO) {
    for (const r of runs) {
      const ctx = r.front ? fgctx : bgctx;
      ctx.globalAlpha = layer.a * intensity;
      ctx.strokeStyle = layer.col;
      ctx.lineWidth = layer.w * k;
      ctx.stroke(r.p);
    }
  }
}

// ---- Frame --------------------------------------------------------------------------------------------
let t0 = performance.now(), lastNow = t0, lastP = -1;
const head = {};
const wordFill = words.map(() => '');
const growLetters = [...words[SCALABLE].querySelectorAll('b')];
const tmpW = new THREE.Vector3();

function bulbPower(t) {
  // A real filament catching: a couple of stutters, then a steady burn with a faint shimmer.
  const ft = t - T.bulbOn;
  if (ft <= 0) return 0;
  const keys = [[0, 0], [0.06, 0.45], [0.12, 0.1], [0.24, 0.7], [0.32, 0.3], [0.6, 1]];
  if (ft >= 0.6) return 0.975 + 0.025 * Math.sin(t * 9.1) * Math.sin(t * 3.7);
  for (let i = 1; i < keys.length; i++) {
    if (ft <= keys[i][0]) return lerp(keys[i - 1][1], keys[i][1], (ft - keys[i - 1][0]) / (keys[i][0] - keys[i - 1][0]));
  }
  return 1;
}

function toWorld(x, y, z, out) {
  return out.set((x - W / 2) / L.U, (H / 2 - y) / L.U, z);
}

function render(t, dt) {
  for (const ctx of [bctx, fctx]) {
    ctx.setTransform(DPR, 0, 0, DPR, 0, 0);
    ctx.globalCompositeOperation = 'source-over';
    ctx.globalAlpha = 1;
    ctx.clearRect(0, 0, W, H);
  }
  for (const ctx of [bgctx, fgctx]) {
    ctx.setTransform(DPR * GLOW_RES, 0, 0, DPR * GLOW_RES, 0, 0);
    ctx.globalAlpha = 1;
    ctx.clearRect(0, 0, W, H);
    ctx.globalCompositeOperation = 'lighter';
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
  }
  replayBtn.classList.toggle('visible', t > T.done && FIXED_T === null);

  // Bulb
  bulbEl.style.opacity = outExpo(prog(T.bulbIn, T.bulbIn + 1.2, t)).toFixed(3);
  const p = bulbPower(t);
  if (Math.abs(p - lastP) > 0.004) { bulbEl.style.setProperty('--p', p.toFixed(3)); lastP = p; }
  const gc = bulbPt(145, 150), fc = bulbPt(143, 165);
  for (const c of [bctx, fctx]) c.globalCompositeOperation = 'lighter';
  glow(bctx, SPR.amber, gc.x, gc.y, L.bulbH * 2.8, 0.3 * p);
  glow(bctx, SPR.sun, gc.x, gc.y, L.bulbH * 1.2, 0.28 * p);

  // Thread
  const r = rocketState(t);
  const { wp, anchors, coilFrom, coilTo } = waypoints(r, t);
  const marks = sampleThread(wp, t);
  // One slow-in, slow-out sweep from the bulb to off screen past the corner, on the timing length.
  const stEnd = ST[N - 1];
  const tAtST = (st) => T.streamStart + inOutSineInv(clamp(st / stEnd, 0, 1)) * (T.threadEnd - T.streamStart);
  let sHead = -1;
  if (t >= T.streamStart) {
    const target = inOutSine(prog(T.streamStart, T.threadEnd, t)) * stEnd;
    const i = clamp(indexIn(ST, target), 1, N - 1);
    sHead = lerp(S[i - 1], S[i], clamp((target - ST[i - 1]) / (ST[i] - ST[i - 1] || 1), 0, 1));
  }
  if (sHead > 0) pointAt(sHead, head);
  // How much of the coil around the rocket the light has wound so far (0..1).
  const c0 = S[marks[Math.max(coilFrom, 0)]], c1 = S[marks[Math.max(coilTo, 0)]];
  const wound = coilFrom >= 0 && c1 > c0 ? clamp((sHead - c0) / (c1 - c0), 0, 1) : 0;

  // Words: dark until the thread's light reaches them, lit from where the light is, then fully lit.
  const amb = 0.028 * p;
  L.wd.forEach((d, i) => {
    if (i === SCALABLE) {
      // Letter by letter, s first, each growing to its own size as the light reaches the word.
      const tAt = tAtST(ST[marks[anchors[i]]]);
      let sum = 0;
      growLetters.forEach((b, j) => {
        const g = inOutCubic(prog(tAt - 0.25 + j * 0.07, tAt + 0.75 + j * 0.07, t));
        sum += g;
        const v = g.toFixed(3);
        if (b._g !== v) { b.style.setProperty('--g', v); b._g = v; }
      });
      d.w = words[i].offsetWidth;
      d.h = words[i].offsetHeight;
      const scale = GROW_FROM + (sum / growLetters.length) * ((GROW_TO[0] + GROW_TO[1]) / 2 - GROW_FROM);
      d.line = d.h / 2 - 0.18 * d.fs - 0.5 * d.fs * scale;
      d.ax = letterX();
    }
    const pose = wordPose(i, t);
    words[i].style.transform = `translate3d(${(pose.x - d.w / 2).toFixed(2)}px, ${(pose.y - d.h / 2).toFixed(2)}px, 0) rotate(${pose.rot.toFixed(4)}rad)`;
    const tAt = tAtST(ST[marks[anchors[i]]]);
    const lit = inOutCubic(prog(tAt - 0.45, tAt + 1.1, t));
    let fill;
    if (lit >= 1) fill = 'linear-gradient(#fff,#fff)';
    else {
      const lx = clamp(sHead > 0 ? head.x - (pose.x - d.w / 2) : 0, -d.w * 0.6, d.w * 1.6);
      const ly = clamp(sHead > 0 ? head.y - (pose.y - d.h / 2) : d.h / 2, -d.h, d.h * 2);
      const R = lerp(0.35, 2.8, inOutSine(lit)) * d.w;
      const a0 = clamp(amb + lit * 1.7, 0, 1), a1 = amb + (1 - amb) * smooth(0.1, 0.85, lit), a2 = amb + (1 - amb) * lit ** 3;
      fill = `radial-gradient(circle at ${lx.toFixed(1)}px ${ly.toFixed(1)}px, rgba(255,255,255,${a0.toFixed(3)}) 0, rgba(255,255,255,${a1.toFixed(3)}) ${(R * 0.45).toFixed(1)}px, rgba(255,255,255,${a2.toFixed(3)}) ${R.toFixed(1)}px)`;
    }
    if (fill !== wordFill[i]) { words[i].style.backgroundImage = fill; wordFill[i] = fill; }
    // Light spilling onto the dark around a word as it is lit.
    glow(bctx, SPR.white, pose.x, pose.y + d.line, d.w * 0.75, 0.09 * Math.sin(Math.PI * lit));
  });

  drawThread(sHead, 1);
  for (const c of [bctx, fctx]) c.globalCompositeOperation = 'lighter';

  // Rocket: black on black until the thread's light catches it and winds around it; the coil lights its
  // near side, and once wound the studio reflections fade up.
  const rocketOn = t > T.rocketGo - 0.3;
  const lit = smooth(0.25, 1, wound);
  if (rocketOn && renderer) {
    pivot.position.copy(toWorld(r.x, r.y, 0, tmpW));
    pivot.rotation.z = -r.rot;
    rocket.setState({ reveal: 1, lit, thrust: r.thrust, time: t });
    const near = sHead > 0 ? 1 - smooth(L.rocketPx * 0.7, L.rocketPx * 1.6, Math.hypot(head.x - r.x, head.y - r.y)) : 0;
    threadLight.position.copy(toWorld(head.x, head.y, head.d * 0.75, tmpW));
    threadLight.intensity = 5 * near * (1 - lit * 0.6);
    const coil = wound;
    const c = rocketPt(r, 0, 0.2);
    coilLight.position.copy(toWorld(c.x - L.rocketPx * 0.2, c.y, 1.4, tmpW));
    coilLight.intensity = 2.2 * coil * (1 - lit * 0.7);
    renderer.render(scene, camera);
  } else if (renderer && glCanvas._drawn !== false) {
    renderer.clear();
    glCanvas._drawn = false;
  }
  if (rocketOn) glCanvas._drawn = true;
  if (lit > 0) {
    const rc = rocketPt(r, 0, 0.1);
    glow(bctx, SPR.amber, rc.x, rc.y, L.rocketPx * 0.9, 0.08 * lit);
  }

  // Engine flame, drawn along the rocket's axis from the nozzle.
  if (r.thrust > 0.02) {
    const n = rocketPt(r, 0, -1.27);
    const ang = r.rot; // rotating canvas 'down' by rot gives the rocket's 'down'
    const len = L.rocketPx * (0.35 + 1.1 * r.thrust), wid = L.rocketPx * 0.3;
    fctx.save();
    fctx.globalCompositeOperation = 'lighter';
    fctx.translate(n.x, n.y);
    fctx.rotate(ang);
    for (let i = 0; i < FLAMES.length; i++) {
      const fl = 1 + 0.08 * Math.sin(t * (31 + i * 7) + i * 2) + 0.05 * Math.sin(t * (53 + i * 11));
      const fw = 1 + 0.05 * Math.sin(t * (41 + i * 5) + i);
      fctx.globalAlpha = 0.75;
      fctx.drawImage(FLAMES[i], -wid * fw / 2, -wid * 0.04, wid * fw, len * fl);
    }
    fctx.restore();
    glow(fctx, SPR.tang, n.x, n.y, L.rocketPx * 0.5 * r.thrust, 0.22);
    glow(fctx, SPR.warm, n.x, n.y, L.rocketPx * 0.14, 0.5 * r.thrust);
  }

  glow(fctx, SPR.amber, gc.x, gc.y, L.bulbH * 0.75, 0.14 * p);
}

function loop(now) {
  const dt = Math.min(0.05, (now - lastNow) / 1000);
  lastNow = now;
  render((now - t0) / 1000, dt);
  requestAnimationFrame(loop);
}

function replay() {
  t0 = performance.now();
}

async function boot() {
  try {
    await Promise.race([document.fonts.ready, new Promise((r) => setTimeout(r, 1500))]);
  } catch { /* no font loading API: measure with the fallback font */ }
  measure();
  const still = FIXED_T !== null ? FIXED_T : REDUCED ? T.done + 2 : null;
  // A still renders twice: the second pass routes the thread around the letters' final sizes.
  const paintStill = () => { render(still, 0); render(still, 0); };
  addEventListener('resize', () => { measure(); if (still !== null) paintStill(); });
  if (still !== null) { paintStill(); return; }
  replayBtn.addEventListener('click', replay);
  addEventListener('keydown', (e) => { if (e.key === 'r' || e.key === 'R') replay(); });
  t0 = lastNow = performance.now();
  requestAnimationFrame(loop);
}
boot();
