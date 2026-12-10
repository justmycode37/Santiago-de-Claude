// 2y3w.dev landing animation.
// A bulb switches on in the dark. A thread of light leaves its base and drifts through the words, which float
// in space and only appear where the light reaches them. It circles "scalable" once, winds twice around a
// rocket (lighting it up as it goes), and the rocket carries the thread off to the top-right corner.
// Layers, back to front: light behind the words (canvas), the words, the bulb (SVG), the rocket (WebGL),
// light in front of everything (canvas).

import * as THREE from './vendor/three.module.min.js';
import { createRealisticRocket, createStudioEnvironment } from './models.js?v=3';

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
const inCubic = (k) => k * k * k;
const rnd = (a, b) => a + Math.random() * (b - a);

// ---- Timeline (seconds) --------------------------------------------------------------------------------
const T = {
  bulbIn: 0.4,
  bulbOn: 1.0,
  streamStart: 1.8,
  streamEnd: 9.2, // the thread has crossed every word and reaches the rocket
  helixEnd: 11.0, // ...and has wound twice around it, up to the nose
  launch: 11.6,
  land: 13.6,
  beamStart: 13.3,
  beamEnd: 14.3, // the thread leaves the screen past the nose
  done: 15,
};

// ---- DOM ----------------------------------------------------------------------------------------------
const stage = document.getElementById('stage');
const words = [...document.querySelectorAll('#headline .w')];
const back = document.getElementById('back');
const front = document.getElementById('front');
const glCanvas = document.getElementById('gl');
const bctx = back.getContext('2d');
const fctx = front.getContext('2d');
const bulbEl = document.getElementById('bulb');
const replayBtn = document.getElementById('replay');

const query = new URLSearchParams(location.search);
const FIXED_T = query.has('t') ? parseFloat(query.get('t')) : null; // ?t=9.5 freezes the animation at 9.5 s
const REDUCED = matchMedia('(prefers-reduced-motion: reduce)').matches;

// ---- Props (SVG) --------------------------------------------------------------------------------------
const GLASS = 'M40 131 C40 114 10 99 10 63 A50 50 0 1 1 110 63 C110 99 80 114 80 131 Z';

function filamentPath() {
  // A tungsten coil seen from the side, strung in a shallow arc between the two lead wires.
  const loops = 14, n = loops * 14;
  let d = '';
  for (let i = 0; i <= n; i++) {
    const k = i / n, a = k * loops * TAU;
    const x = lerp(44, 76, k) - 1.15 * Math.sin(a);
    const y = 73 - 8 * Math.sin(Math.PI * k) + 1.9 * Math.cos(a);
    d += `${i ? 'L' : 'M'}${x.toFixed(2)} ${y.toFixed(2)}`;
  }
  return d;
}

function screwThreads() {
  let s = '';
  for (const y of [139, 148.5, 158, 167.5]) {
    s += `<path d="M38 ${y} C35.6 ${y + 1.6} 35.6 ${y + 7.9} 38 ${y + 9.5} L82 ${y + 9.5} C84.4 ${y + 7.9} 84.4 ${y + 1.6} 82 ${y} Z" fill="url(#bMetal)"/>`;
    s += `<path d="M37.5 ${y + 9.4} Q60 ${y + 12.6} 82.5 ${y + 7.2}" stroke="#000" stroke-opacity=".6" stroke-width="1.3" fill="none"/>`;
    s += `<path d="M37.5 ${y + 1} Q60 ${y + 4} 82.5 ${y - 1.2}" stroke="#fff" stroke-opacity=".18" stroke-width=".8" fill="none"/>`;
  }
  return s;
}

const BULB_SVG = `
<svg viewBox="0 0 120 200">
  <defs>
    <radialGradient id="bGlass" cx="40%" cy="32%" r="68%">
      <stop offset="0" stop-color="#fff" stop-opacity=".09"/>
      <stop offset=".6" stop-color="#fff" stop-opacity=".02"/>
      <stop offset=".88" stop-color="#fff" stop-opacity=".08"/>
      <stop offset="1" stop-color="#fff" stop-opacity=".24"/>
    </radialGradient>
    <radialGradient id="bLit" cx="50%" cy="40%" r="62%">
      <stop offset="0" stop-color="#FFFDF5"/>
      <stop offset=".22" stop-color="#FFF1C9" stop-opacity=".9"/>
      <stop offset=".55" stop-color="#FFD34B" stop-opacity=".42"/>
      <stop offset=".85" stop-color="#FF7241" stop-opacity=".14"/>
      <stop offset="1" stop-color="#FF7241" stop-opacity=".06"/>
    </radialGradient>
    <linearGradient id="bMetal" x1="36" y1="0" x2="84" y2="0" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#202327"/><stop offset=".15" stop-color="#7f858d"/>
      <stop offset=".33" stop-color="#eef1f4"/><stop offset=".45" stop-color="#c0c5cc"/>
      <stop offset=".7" stop-color="#555b63"/><stop offset=".88" stop-color="#9aa0a8"/>
      <stop offset="1" stop-color="#202327"/>
    </linearGradient>
    <linearGradient id="bIns" x1="41" y1="0" x2="79" y2="0" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#050505"/><stop offset=".35" stop-color="#3b3b3b"/>
      <stop offset=".6" stop-color="#121212"/><stop offset="1" stop-color="#000"/>
    </linearGradient>
    <linearGradient id="bWarm" x1="0" y1="129" x2="0" y2="178" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#FFD34B" stop-opacity=".55"/><stop offset="1" stop-color="#FF7241" stop-opacity="0"/>
    </linearGradient>
  </defs>
  <path d="${GLASS}" fill="url(#bGlass)"/>
  <path d="${GLASS}" fill="url(#bLit)" style="opacity:var(--p,0)"/>
  <path d="M49 131 L52 103 Q60 97 68 103 L71 131" fill="#fff" fill-opacity=".05" stroke="#fff" stroke-opacity=".2" stroke-width=".7"/>
  <ellipse cx="60" cy="103" rx="8" ry="2.2" fill="#fff" fill-opacity=".12"/>
  <path d="M56 104 L44 73 M64 104 L76 73 M60 101 L60 67" stroke="#a3a9b0" stroke-width=".8" fill="none"/>
  <path class="fil" stroke="#5c4a3a" stroke-width=".9" fill="none" stroke-linejoin="round"/>
  <path class="fil" stroke="#FFF8E6" stroke-width="1.3" fill="none" stroke-linejoin="round" style="opacity:var(--p,0)"/>
  <path d="${GLASS}" fill="none" stroke="#fff" stroke-opacity=".36" stroke-width=".9"/>
  <path d="M27 42 C31 27 43 17 57 14" stroke="#fff" stroke-opacity=".62" stroke-width="3.2" stroke-linecap="round" fill="none"/>
  <path d="M21.5 61 C21 56.5 21.4 52.5 22.4 49" stroke="#fff" stroke-opacity=".35" stroke-width="2" stroke-linecap="round" fill="none"/>
  <path d="M99 84 C102 74 102 64 100 55" stroke="#fff" stroke-opacity=".16" stroke-width="2" stroke-linecap="round" fill="none"/>
  <path d="M39 129 H81 V139 H39 Z" fill="url(#bMetal)"/>
  ${screwThreads()}
  <path d="M36 129 H84 V177 H36 Z" fill="url(#bWarm)" style="opacity:calc(var(--p,0) * .5)"/>
  <path d="M41 177 L79 177 L74 188 L46 188 Z" fill="url(#bIns)"/>
  <path d="M51 188 L69 188 Q67.5 195 60 195.8 Q52.5 195 51 188 Z" fill="url(#bMetal)"/>
</svg>`;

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

bulbEl.innerHTML = BULB_SVG;
const filD = filamentPath();
for (const p of bulbEl.querySelectorAll('.fil')) p.setAttribute('d', filD);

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
  rocket.group.traverse((o) => { if (o.isSprite) o.visible = false; });
  pivot.add(rocket.group);
  scene.add(pivot);
  // The thread's own light follows its head around the rocket, so the rocket appears where it passes.
  threadLight = new THREE.PointLight(0xfff2e0, 0, 2.6, 2);
  coilLight = new THREE.PointLight(0xffffff, 0, 4, 2); // the finished coil keeps the near side lit
  scene.add(threadLight, coilLight);
} catch (err) {
  console.warn('WebGL unavailable, rocket model skipped', err);
  renderer = null;
}
const ROCKET_UNITS = 2.95; // nozzle to nose tip, in model units

// ---- Layout -------------------------------------------------------------------------------------------
// Each word: centre (fraction of the screen), size (x base font size), tilt (degrees), and the direction the
// thread runs through it (1 left to right, -1 right to left, 0 = it circles the word instead).
const LAYOUT_WIDE = [
  [0.15, 0.27, 0.58, -4, 1],
  [0.3, 0.17, 0.72, 3, 1],
  [0.56, 0.2, 1.15, -2, 1],
  [0.8, 0.33, 0.58, 4, 1],
  [0.45, 0.51, 1.22, -1.5, 0],
  [0.31, 0.79, 0.78, 2, 1],
  [0.68, 0.84, 0.98, -2.5, 1],
];
const LAYOUT_TALL = [
  [0.22, 0.14, 0.62, -4, 1],
  [0.55, 0.11, 0.76, 3, 1],
  [0.56, 0.21, 1.12, -2, 1],
  [0.7, 0.31, 0.62, 4, 1],
  [0.48, 0.41, 1.06, -1.5, 0],
  [0.4, 0.54, 0.82, 2, 1],
  [0.58, 0.63, 0.96, -2.5, 1],
];

let W = 0, H = 0, DPR = 1, L = null;
const BULB_TILT = (16 * Math.PI) / 180;
const ROCKET_HEADING = (36 * Math.PI) / 180;

function measure() {
  DPR = Math.min(window.devicePixelRatio || 1, 2);
  W = stage.clientWidth;
  H = stage.clientHeight;
  for (const c of [back, front]) {
    c.width = Math.round(W * DPR);
    c.height = Math.round(H * DPR);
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

  const bulbH = clamp(vmin * 0.37, 150, 340);
  const bw = bulbH * 0.6;
  const bulb = { x: Math.max(W * 0.085, bw * 0.72 + 10), y: H - bulbH * 0.5 - Math.max(H * 0.05, 28), rot: BULB_TILT, s: bulbH / 200 };
  bulbEl.style.width = `${bw}px`;
  bulbEl.style.height = `${bulbH}px`;
  bulbEl.style.transform = `translate3d(${bulb.x - bw / 2}px, ${bulb.y - bulbH / 2}px, 0) rotate(${bulb.rot}rad)`;

  const rocketPx = clamp(vmin * 0.28, 120, 260);
  const U = rocketPx / ROCKET_UNITS; // pixels per model unit
  const start = tall ? { x: W * 0.82, y: H * 0.78 } : { x: W * 0.9, y: H * 0.6 };
  start.x = Math.min(start.x, W - U * 0.85 - 8);
  start.y = clamp(start.y, rocketPx * 0.6, H - rocketPx * 0.65);
  const margin = clamp(W * 0.035, 16, 60);
  const end = { x: W - margin - rocketPx * 0.3, y: margin + rocketPx * 0.5 };

  if (camera) {
    camera.aspect = W / H;
    camera.fov = 16;
    camera.position.set(0, 0, H / U / 2 / Math.tan((8 * Math.PI) / 180));
    camera.near = 0.1;
    camera.far = camera.position.z * 3;
    camera.updateProjectionMatrix();
  }

  L = { k, wd, bulb, bulbH, rocketPx, U, start, end };
}

function bulbPt(lx, ly) {
  const b = L.bulb, dx = (lx - 60) * b.s, dy = (ly - 100) * b.s, c = Math.cos(b.rot), s = Math.sin(b.rot);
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
function wordPt(p, u, v) {
  const c = Math.cos(p.rot), s = Math.sin(p.rot);
  return { x: p.x + u * c - v * s, y: p.y + u * s + v * c };
}

// ---- Rocket motion ------------------------------------------------------------------------------------
function rocketState(t) {
  const { start: S0, end: E } = L;
  const dir = { x: Math.sin(ROCKET_HEADING), y: -Math.cos(ROCKET_HEADING) };
  const dist = Math.hypot(E.x - S0.x, E.y - S0.y);
  const P1 = { x: S0.x, y: S0.y - dist * 0.55 };
  const P2 = { x: E.x - dir.x * dist * 0.42, y: E.y - dir.y * dist * 0.42 };
  const k = inOutQuart(prog(T.launch, T.land, t));
  const u = 1 - k;
  let x = u * u * u * S0.x + 3 * u * u * k * P1.x + 3 * u * k * k * P2.x + k * k * k * E.x;
  let y = u * u * u * S0.y + 3 * u * u * k * P1.y + 3 * u * k * k * P2.y + k * k * k * E.y;
  const tx = 3 * u * u * (P1.x - S0.x) + 6 * u * k * (P2.x - P1.x) + 3 * k * k * (E.x - P2.x);
  const ty = 3 * u * u * (P1.y - S0.y) + 6 * u * k * (P2.y - P1.y) + 3 * k * k * (E.y - P2.y);
  let rot = Math.atan2(tx, -ty);

  let thrust = 0;
  if (t > T.helixEnd - 0.1) thrust = 0.45 * smooth(T.helixEnd - 0.1, T.launch, t);
  if (t > T.launch - 0.05) thrust = lerp(0.45, 1.1, smooth(T.launch - 0.05, T.launch + 0.4, t));
  if (t > T.land - 0.8) thrust = lerp(1.1, 0.32, smooth(T.land - 0.8, T.land + 0.3, t));
  const rumble = t > T.helixEnd && t < T.launch + 0.5 ? (1 - smooth(T.launch, T.launch + 0.5, t)) * 1.2 : 0;
  if (rumble) { x += Math.sin(t * 97) * rumble; y += Math.sin(t * 131 + 1) * rumble * 0.6; }

  const h = smooth(T.land - 0.2, T.land + 1.4, t);
  x += Math.sin(t * 1.2) * 2.4 * h;
  y += Math.sin(t * 1.7 + 0.6) * 3.4 * h;
  rot += Math.sin(t * 1.0) * 0.015 * h;
  return { x, y, rot, thrust };
}

// ---- The thread: waypoints -> dense samples ------------------------------------------------------------
// Waypoint: spine position; coil amplitude A and phase phi; base depth (1 in front, -1 behind); wrap (1 = the
// coil's phase decides front/back); cas (1 = draw a dark gap where it crosses over something); gap (the
// stretch to the next waypoint hangs free and sways gently, like a real thread).
const HELIX = [ // along the axis, coil radius (model units), turns — two turns from the fins to the nose
  [-1.25, 0.84, 0], [-0.9, 0.68, 0.24], [-0.5, 0.53, 0.53], [-0.05, 0.5, 0.84], [0.4, 0.49, 1.15],
  [0.8, 0.44, 1.45], [1.15, 0.34, 1.7], [1.42, 0.18, 1.88], [1.57, 0, 2.0],
];

function waypoints(r, t) {
  const wp = [];
  const add = (p, o = {}) => { wp.push({ x: p.x, y: p.y, A: 0, phi: 0, base: 1, wrap: 0, cas: 0, gap: false, ...o }); };
  const gapNext = () => { wp[wp.length - 1].gap = true; };

  // Out of the bulb's contact with a soft curl around the base, then up past the glass, free.
  for (const [lx, ly] of [[60, 196], [60, 216], [78, 236], [118, 226], [176, 150], [190, 60]]) add(bulbPt(lx, ly));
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
      const to = i === L.wd.length - 1 ? L.start : centre(i + 1); // where the rocket waits, so the pass stays put during the flight
      const c = centre(i);
      const len = Math.hypot(to.x - from.x, to.y - from.y) || 1;
      const ux = (to.x - from.x) / len, uy = (to.y - from.y) / len;
      const half = Math.min(d.w * 0.32, len * 0.2);
      const b0 = i % 2 ? 1 : -1;
      add({ x: c.x - ux * half, y: c.y - uy * half }, { base: b0, cas: 1 });
      anchors.push(wp.length - 1);
      add({ x: c.x + ux * half, y: c.y + uy * half }, { base: -b0, cas: 1 });
    } else {
      // One slow, widening loop around the word, like a ring: behind across the top, in front across the bottom.
      const n = 22, th0 = -0.5 * Math.PI, th1 = -3 * Math.PI;
      for (let j = 0; j <= n; j++) {
        if (j === 3) anchors.push(wp.length);
        const th = lerp(th0, th1, j / n);
        const grow = 1 + 0.16 * (j / n);
        const rx = (d.w / 2 + d.fs * 0.4) * grow, ry = d.fs * 0.6 * grow;
        const q = wordPt({ ...p, rot: p.rot - 0.13 }, rx * Math.cos(th), d.line + ry * Math.sin(th));
        add(q, { base: Math.sin(th), cas: 1 });
      }
    }
    gapNext();
  });

  // Into the rocket from below its fins, then two turns up to the nose.
  add(rocketPt(r, -0.95, -1.55), { phi: -0.12 * TAU });
  const helixStart = wp.length;
  for (const [ly, a, turns] of HELIX) {
    const q = rocketPt(r, 0, ly);
    add(q, { A: a * L.U, phi: turns * TAU, base: 0, wrap: 1, cas: 1 });
  }
  const tip = wp.length - 1;
  add(rocketPt(r, 0, 1.85));
  add(rocketPt(r, 0, 1.85 + (Math.hypot(W, H) * 1.2) / L.U));
  return { wp, helixStart, tip, anchors };
}

const CAP = 12000;
const SX = new Float32Array(CAP), SY = new Float32Array(CAP), SWAY = new Float32Array(CAP);
const AMP = new Float32Array(CAP), PH = new Float32Array(CAP), BASE = new Float32Array(CAP);
const WRAP = new Float32Array(CAP), CAS = new Float32Array(CAP);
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
      BASE[N] = lerp(p1.base, p2.base, k); WRAP[N] = lerp(p1.wrap, p2.wrap, k); CAS[N] = lerp(p1.cas, p2.cas, k);
      SWAY[N] = p1.gap ? Math.sin(Math.PI * k) : 0;
      N++;
    }
    marks.push(N - 1);
  }
  S[0] = 0;
  for (let i = 1; i < N; i++) S[i] = S[i - 1] + Math.hypot(SX[i] - SX[i - 1], SY[i] - SY[i - 1]);
  const swayAmp = 14 * L.k;
  for (let i = 0; i < N; i++) {
    const a = Math.max(0, i - 1), b = Math.min(N - 1, i + 1);
    let tx = SX[b] - SX[a], ty = SY[b] - SY[a];
    const l = Math.hypot(tx, ty) || 1;
    tx /= l; ty /= l;
    const off = AMP[i] * Math.sin(PH[i]) + SWAY[i] * swayAmp * Math.sin(S[i] * 0.0042 - t * 0.85);
    X[i] = SX[i] - ty * off;
    Y[i] = SY[i] + tx * off;
    D[i] = lerp(BASE[i], Math.cos(PH[i]), WRAP[i]);
  }
  return marks;
}

function indexAt(s) {
  if (s <= 0) return 0;
  let lo = 0, hi = N - 1;
  if (s >= S[hi]) return hi;
  while (hi - lo > 1) { const m = (lo + hi) >> 1; if (S[m] < s) lo = m; else hi = m; }
  return hi;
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
// From wide, faint halos to a hairline white core, added with 'lighter' so it blooms like real light.
const LAYERS = [
  { w: 34, a: 0.022 },
  { w: 15, a: 0.055 },
  { w: 6.5, a: 0.16 },
  { w: 2.6, a: 0.5, core: true },
  { w: 1.1, a: 1, core: true },
];
const runs = [];

function threadColor(s) {
  const k = clamp(1 - s / 1300, 0, 1); // warm near the bulb, clean white further out
  return `rgb(${Math.round(lerp(228, 255, k))},${Math.round(lerp(237, 208, k))},${Math.round(lerp(255, 145, k))})`;
}

function drawThread(sHead, intensity) {
  if (sHead <= 0) return;
  const hi = indexAt(sHead);
  const head = pointAt(sHead, {});
  runs.length = 0;
  let start = 0, isFront = D[0] >= 0, cased = isFront && CAS[0] > 0.5;
  const flush = (end, last) => {
    const p = new Path2D();
    p.moveTo(X[start], Y[start]);
    for (let i = start + 1; i <= end; i++) p.lineTo(X[i], Y[i]);
    if (last) p.lineTo(head.x, head.y);
    runs.push({ p, front: isFront, cased, col: threadColor(S[(start + end) >> 1]) });
  };
  for (let i = 1; i < hi; i++) {
    const f = D[i] >= 0, c = f && CAS[i] > 0.5;
    if (f !== isFront || c !== cased || i - start >= 40) {
      flush(i, false);
      start = i; isFront = f; cased = c;
    }
  }
  flush(Math.max(start, hi - 1), true);

  const k = L.k;
  // A thin dark gap where the thread crosses over a letter or the rocket sells the "over".
  fctx.globalCompositeOperation = 'source-over';
  fctx.globalAlpha = 0.9;
  fctx.strokeStyle = '#000';
  fctx.lineWidth = 6.5 * k;
  fctx.lineCap = 'butt';
  for (const r of runs) if (r.cased) fctx.stroke(r.p);

  for (const ctx of [bctx, fctx]) {
    ctx.globalCompositeOperation = 'lighter';
    ctx.lineCap = 'butt';
    ctx.lineJoin = 'round';
  }
  for (const layer of LAYERS) {
    for (const r of runs) {
      const ctx = r.front ? fctx : bctx;
      ctx.globalAlpha = layer.a * intensity * (r.front ? 1 : 0.38);
      ctx.strokeStyle = layer.core ? '#fff' : r.col;
      ctx.lineWidth = layer.w * k;
      ctx.stroke(r.p);
    }
  }
}

// ---- Particles ----------------------------------------------------------------------------------------
const parts = [];
function emit(p) { if (parts.length < 600) parts.push(p); }
function stepParticles(dt) {
  for (let i = parts.length - 1; i >= 0; i--) {
    const p = parts[i];
    p.age += dt;
    if (p.age >= p.life) { parts[i] = parts[parts.length - 1]; parts.pop(); continue; }
    const drag = Math.pow(p.drag, dt * 60);
    p.vx *= drag; p.vy *= drag;
    p.vy += p.g * dt;
    p.x += p.vx * dt; p.y += p.vy * dt;
  }
}
function drawParticles() {
  for (const p of parts) {
    const k = p.age / p.life;
    const a = p.a * (1 - k) * (1 - k) * Math.min(1, k * 8);
    glow(p.front ? fctx : bctx, p.spr, p.x, p.y, p.r * (1 + p.grow * k), a);
  }
}


// ---- Frame --------------------------------------------------------------------------------------------
let t0 = performance.now(), lastNow = t0, lastP = -1;
const head = {};
const wordFill = words.map(() => '');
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
  replayBtn.classList.toggle('visible', t > T.done && FIXED_T === null);

  // Bulb
  bulbEl.style.opacity = outExpo(prog(T.bulbIn, T.bulbIn + 1.2, t)).toFixed(3);
  const p = bulbPower(t);
  if (Math.abs(p - lastP) > 0.004) { bulbEl.style.setProperty('--p', p.toFixed(3)); lastP = p; }
  const gc = bulbPt(60, 64), fc = bulbPt(60, 69);
  for (const c of [bctx, fctx]) c.globalCompositeOperation = 'lighter';
  glow(bctx, SPR.warm, gc.x, gc.y, L.bulbH * 2.8, 0.3 * p);
  glow(bctx, SPR.sun, gc.x, gc.y, L.bulbH * 1.2, 0.28 * p);

  // Thread
  const r = rocketState(t);
  const { wp, helixStart, tip, anchors } = waypoints(r, t);
  const marks = sampleThread(wp, t);
  const sHelix = S[marks[helixStart]], sTip = S[marks[tip]], sEnd = S[N - 1];
  let sHead = -1;
  if (t >= T.streamStart) sHead = inOutSine(prog(T.streamStart, T.streamEnd, t)) * sHelix;
  if (t >= T.streamEnd) sHead = lerp(sHelix, sTip, inOutSine(prog(T.streamEnd, T.helixEnd, t)));
  if (t >= T.beamStart) sHead = lerp(sTip, sEnd, inCubic(prog(T.beamStart, T.beamEnd, t)));
  if (sHead > 0) pointAt(sHead, head);

  // Words: dark until the thread's light reaches them, lit from where the light is, then fully lit.
  const amb = 0.028 * p;
  L.wd.forEach((d, i) => {
    const pose = wordPose(i, t);
    words[i].style.transform = `translate3d(${(pose.x - d.w / 2).toFixed(2)}px, ${(pose.y - d.h / 2).toFixed(2)}px, 0) rotate(${pose.rot.toFixed(4)}rad)`;
    const sAt = S[marks[anchors[i]]];
    const tAt = T.streamStart + inOutSineInv(clamp(sAt / sHelix, 0, 1)) * (T.streamEnd - T.streamStart);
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

  const breathe = 0.9 + 0.1 * Math.sin(t * 1.3);
  drawThread(sHead, breathe);
  for (const c of [bctx, fctx]) c.globalCompositeOperation = 'lighter';

  const moving = (t > T.streamStart && t < T.helixEnd) || (t > T.beamStart && t < T.beamEnd);
  if (sHead > 0) {
    const hc = head.d >= 0 ? fctx : bctx;
    if (moving) {
      glow(hc, SPR.white, head.x, head.y, 54 * L.k, 0.8);
      glow(hc, SPR.white, head.x, head.y, 13 * L.k, 1);
      if (dt > 0) for (let i = 0; i < 2; i++) {
        emit({ x: head.x, y: head.y, vx: rnd(-30, 30), vy: rnd(-30, 20), g: -8, drag: 0.95, age: 0, life: rnd(0.6, 1.3), r: rnd(5, 10) * L.k, grow: 0, a: 0.85, spr: SPR.white, front: head.d >= 0 });
      }
    }
    const o = pointAt(0, {});
    glow(fctx, SPR.warm, o.x, o.y, 28 * L.k, 0.8 * p);
  }

  // Slow pulses of light running along the finished thread, and motes drifting off it.
  if (t > T.beamEnd) {
    const period = 3.2, v = 620 * L.k;
    for (let n = Math.max(0, Math.floor((t - T.beamEnd) / period) - 8); ; n++) {
      const st = T.beamEnd + n * period;
      if (st > t) break;
      const ps = (t - st) * v;
      if (ps - 240 > sHead) continue;
      for (let j = 0; j < 24; j++) {
        const s = ps - j * 7 * L.k;
        if (s < 0 || s > sHead) continue;
        const q = pointAt(s, {});
        const fall = (1 - j / 24) ** 2;
        glow(q.d >= 0 ? fctx : bctx, SPR.white, q.x, q.y, 20 * L.k * (1 - j / 48), 0.45 * fall * (q.d >= 0 ? 1 : 0.45));
      }
    }
    if (dt > 0 && Math.random() < dt * 6) {
      const q = pointAt(Math.random() * Math.min(sHead, sTip), {});
      emit({ x: q.x, y: q.y, vx: rnd(-5, 5), vy: rnd(-18, -6), g: 0, drag: 0.995, age: 0, life: rnd(1.8, 3), r: rnd(5, 8) * L.k, grow: 0, a: 0.5, spr: SPR.white, front: q.d >= 0 });
    }
  }

  // Rocket: black on black until light reaches it. The thread's head carries a point light around it,
  // the coil keeps the near side softly lit, and once wound the studio reflections fade up.
  const rocketOn = t > T.streamEnd - 1.2;
  const lit = smooth(T.helixEnd - 0.5, T.helixEnd + 1.2, t);
  if (rocketOn && renderer) {
    pivot.position.copy(toWorld(r.x, r.y, 0, tmpW));
    pivot.rotation.z = -r.rot;
    rocket.setState({ reveal: 1, lit, thrust: r.thrust, time: t });
    const near = sHead > 0 ? 1 - smooth(L.rocketPx * 0.7, L.rocketPx * 1.6, Math.hypot(head.x - r.x, head.y - r.y)) : 0;
    threadLight.position.copy(toWorld(head.x, head.y, head.d * 0.75, tmpW));
    threadLight.intensity = 5 * near * (1 - lit * 0.6);
    const coil = clamp((sHead - sHelix) / (sTip - sHelix), 0, 1);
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
    glow(bctx, SPR.cool, rc.x, rc.y, L.rocketPx * 0.9, 0.1 * lit);
  }

  // Engine: bloom, sparks and a puff of smoke at lift-off.
  if (r.thrust > 0.02) {
    const n = rocketPt(r, 0, -1.32);
    glow(fctx, SPR.tang, n.x, n.y, L.rocketPx * 0.55 * r.thrust, 0.4);
    glow(fctx, SPR.sun, n.x, n.y, L.rocketPx * 0.22 * r.thrust, 0.5);
    if (dt > 0) {
      const dx = -Math.sin(r.rot), dy = Math.cos(r.rot); // the rocket's 'down', on screen
      const sparks = t < T.land ? 3 : 1;
      for (let i = 0; i < sparks; i++) {
        const sp = rnd(160, 400) * r.thrust;
        emit({ x: n.x, y: n.y, vx: dx * sp + rnd(-40, 40), vy: dy * sp + rnd(-40, 40), g: 0, drag: 0.93, age: 0, life: rnd(0.25, 0.6), r: rnd(4, 8) * L.k, grow: 0, a: 0.75, spr: Math.random() < 0.5 ? SPR.sun : SPR.tang, front: true });
      }
      if (t > T.helixEnd && t < T.launch + 0.9) {
        for (let i = 0; i < 2; i++) {
          const side = Math.random() < 0.5 ? -1 : 1;
          emit({ x: n.x, y: n.y + 8, vx: side * rnd(30, 140), vy: rnd(-10, 40), g: -8, drag: 0.965, age: 0, life: rnd(1.4, 2.4), r: rnd(16, 26) * L.k, grow: 2.6, a: 0.15, spr: SPR.smoke, front: false });
        }
      }
    }
  }
  stepParticles(dt);
  drawParticles();

  glow(fctx, SPR.warm, gc.x, gc.y, L.bulbH * 0.7, 0.5 * p);
  glow(fctx, SPR.white, fc.x, fc.y, L.bulbH * 0.26, 0.9 * p);
}

function loop(now) {
  const dt = Math.min(0.05, (now - lastNow) / 1000);
  lastNow = now;
  render((now - t0) / 1000, dt);
  requestAnimationFrame(loop);
}

function replay() {
  parts.length = 0;
  t0 = performance.now();
}

async function boot() {
  try {
    await Promise.race([document.fonts.ready, new Promise((r) => setTimeout(r, 1500))]);
  } catch { /* no font loading API: measure with the fallback font */ }
  measure();
  const still = FIXED_T !== null ? FIXED_T : REDUCED ? T.done + 2 : null;
  addEventListener('resize', () => { measure(); if (still !== null) render(still, 0); });
  if (still !== null) { render(still, 0); return; }
  replayBtn.addEventListener('click', replay);
  addEventListener('keydown', (e) => { if (e.key === 'r' || e.key === 'R') replay(); });
  t0 = lastNow = performance.now();
  requestAnimationFrame(loop);
}
boot();
