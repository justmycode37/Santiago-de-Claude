// 2y3w.dev landing animation.
// A light bulb switches on, a thread of light leaves its base, coils around the headline like a spring
// (in front of some letters, behind others), wraps a rocket, and the rocket carries it to the top-right corner.
// Everything is 2D: two canvases (behind and in front of the text) for light, two inline SVGs for the props.

const TAU = Math.PI * 2;
const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
const lerp = (a, b, k) => a + (b - a) * k;
const prog = (a, b, t) => clamp((t - a) / (b - a), 0, 1);
const smooth = (a, b, t) => { const k = prog(a, b, t); return k * k * (3 - 2 * k); };
// Motion curves: everything that travels starts slow, speeds up and settles slowly.
const inOutCubic = (k) => (k < 0.5 ? 4 * k * k * k : 1 - Math.pow(-2 * k + 2, 3) / 2);
const inOutQuart = (k) => (k < 0.5 ? 8 * k ** 4 : 1 - Math.pow(-2 * k + 2, 4) / 2);
const inOutSine = (k) => (1 - Math.cos(Math.PI * k)) / 2;
const outExpo = (k) => (k >= 1 ? 1 : 1 - Math.pow(2, -10 * k));
const inCubic = (k) => k * k * k;

// ---- Timeline (seconds) --------------------------------------------------------------------------------
const T = {
  words: [0.45, 0.85, 1.25, 3.0, 3.6, 7.25, 7.6], // We turn ideas into scalable software solutions
  bulbIn: 1.2,
  bulbOn: 1.55,
  streamStart: 2.05,
  streamEnd: 4.25, // the thread reaches the rocket's base
  helixEnd: 5.15, // ...and has wrapped it up to the nose
  launch: 5.55,
  land: 7.35,
  beamStart: 7.05,
  beamEnd: 7.75, // the thread leaves the screen past the nose
  done: 8.6,
};

// ---- DOM ----------------------------------------------------------------------------------------------
const stage = document.getElementById('stage');
const headline = document.getElementById('headline');
const words = [...headline.querySelectorAll('.w')];
const back = document.getElementById('back');
const front = document.getElementById('front');
const bctx = back.getContext('2d');
const fctx = front.getContext('2d');
const bulbEl = document.getElementById('bulb');
const rocketEl = document.getElementById('rocket');
const replayBtn = document.getElementById('replay');

const query = new URLSearchParams(location.search);
const FIXED_T = query.has('t') ? parseFloat(query.get('t')) : null; // ?t=5.2 freezes the animation at 5.2 s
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

const BODY = 'M50 4 C62 22 72 48 72 78 L72 192 Q72 202 68 206 L32 206 Q28 202 28 192 L28 78 C28 48 38 22 50 4 Z';
const ROCKET_SVG = `
<svg viewBox="0 0 100 260">
  <defs>
    <linearGradient id="rBody" x1="28" y1="0" x2="72" y2="0" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#3f4651"/><stop offset=".1" stop-color="#8f96a1"/>
      <stop offset=".3" stop-color="#e8ecf1"/><stop offset=".42" stop-color="#fff"/>
      <stop offset=".6" stop-color="#dce1e7"/><stop offset=".82" stop-color="#8a919c"/>
      <stop offset="1" stop-color="#3a404a"/>
    </linearGradient>
    <linearGradient id="rNose" x1="28" y1="0" x2="72" y2="0" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#3d1828"/><stop offset=".18" stop-color="#8e3c5d"/>
      <stop offset=".36" stop-color="#C55A82"/><stop offset=".46" stop-color="#ec9dbb"/>
      <stop offset=".62" stop-color="#C55A82"/><stop offset=".85" stop-color="#7a3050"/>
      <stop offset="1" stop-color="#341421"/>
    </linearGradient>
    <linearGradient id="rNavy" x1="28" y1="0" x2="72" y2="0" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#0e1626"/><stop offset=".3" stop-color="#344D77"/>
      <stop offset=".44" stop-color="#6283c2"/><stop offset=".62" stop-color="#344D77"/>
      <stop offset="1" stop-color="#0b1220"/>
    </linearGradient>
    <linearGradient id="rFinL" x1="6" y1="0" x2="29" y2="0" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#0c1322"/><stop offset="1" stop-color="#2e4670"/>
    </linearGradient>
    <linearGradient id="rFinR" x1="71" y1="0" x2="94" y2="0" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#4562a0"/><stop offset="1" stop-color="#101a2c"/>
    </linearGradient>
    <linearGradient id="rFinC" x1="46" y1="0" x2="54" y2="0" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#1d2b46"/><stop offset=".45" stop-color="#6283c2"/><stop offset="1" stop-color="#22324f"/>
    </linearGradient>
    <linearGradient id="rNoz" x1="30" y1="0" x2="70" y2="0" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#0b0c0e"/><stop offset=".2" stop-color="#454a52"/>
      <stop offset=".4" stop-color="#a3a9b1"/><stop offset=".56" stop-color="#585e66"/>
      <stop offset=".8" stop-color="#202328"/><stop offset="1" stop-color="#08090b"/>
    </linearGradient>
    <linearGradient id="rHeat" x1="0" y1="206" x2="0" y2="228" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#FF7241" stop-opacity="0"/><stop offset="1" stop-color="#FFB347" stop-opacity=".95"/>
    </linearGradient>
    <radialGradient id="rWin" cx="38%" cy="34%" r="72%">
      <stop offset="0" stop-color="#9cbcf0"/><stop offset=".45" stop-color="#344D77"/><stop offset="1" stop-color="#060a14"/>
    </radialGradient>
    <linearGradient id="rRim" x1="37" y1="0" x2="63" y2="0" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#4b5058"/><stop offset=".35" stop-color="#f1f3f6"/>
      <stop offset=".6" stop-color="#959ba3"/><stop offset="1" stop-color="#33373e"/>
    </linearGradient>
    <clipPath id="rClip"><path d="${BODY}"/></clipPath>
  </defs>
  <path d="M29 146 C19 158 9 178 6 213 Q6 218 10.5 216 L29 202 Z" fill="url(#rFinL)"/>
  <path d="M71 146 C81 158 91 178 94 213 Q94 218 89.5 216 L71 202 Z" fill="url(#rFinR)"/>
  <path d="M36 206 L64 206 L70 227 Q50 231 30 227 Z" fill="url(#rNoz)"/>
  <path d="M36 206 L64 206 L70 227 Q50 231 30 227 Z" fill="url(#rHeat)" style="opacity:var(--heat,0)"/>
  <ellipse cx="50" cy="227.3" rx="20" ry="2.6" fill="#15171b" stroke="#8d939b" stroke-width=".6"/>
  <path d="${BODY}" fill="url(#rBody)"/>
  <g clip-path="url(#rClip)">
    <rect x="0" y="0" width="100" height="62" fill="url(#rNose)"/>
    <path d="M20 62 Q50 66 80 62" stroke="#1d2026" stroke-opacity=".55" stroke-width="1.2" fill="none"/>
    <path d="M20 166 Q50 170 80 166 L80 176 Q50 180 20 176 Z" fill="url(#rNavy)"/>
    <path d="M20 132 Q50 135.5 80 132 M20 192 Q50 195.5 80 192" stroke="#000" stroke-opacity=".16" stroke-width=".8" fill="none"/>
    <path d="M41.5 66 C39.6 96 39.2 150 39.6 200" stroke="#fff" stroke-opacity=".55" stroke-width="2.4" stroke-linecap="round" fill="none"/>
    <path d="M46.5 13 C42.5 25 40.6 40 40 56" stroke="#fff" stroke-opacity=".38" stroke-width="1.6" stroke-linecap="round" fill="none"/>
    <path d="M71.3 30 V200" stroke="#cfe0ff" stroke-opacity=".22" stroke-width="1.2" fill="none"/>
  </g>
  <circle cx="50" cy="104" r="12.5" fill="url(#rRim)"/>
  <circle cx="50" cy="104" r="9.2" fill="url(#rWin)"/>
  <path d="M43.4 100.6 A7 7 0 0 1 50.2 96.6" stroke="#fff" stroke-opacity=".85" stroke-width="1.6" stroke-linecap="round" fill="none"/>
  <circle cx="54.2" cy="109" r="1.1" fill="#fff" fill-opacity=".35"/>
  <path d="M47.6 170 L52.4 170 L53.7 224 Q50 228.5 46.3 224 Z" fill="url(#rFinC)"/>
</svg>`;

bulbEl.innerHTML = BULB_SVG;
rocketEl.innerHTML = ROCKET_SVG;
const filD = filamentPath();
for (const p of bulbEl.querySelectorAll('.fil')) p.setAttribute('d', filD);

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

// ---- Layout -------------------------------------------------------------------------------------------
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
  const fs = parseFloat(getComputedStyle(headline).fontSize);
  // The word boxes carry a mask padding (styles.css: .w); take it back off.
  const rects = words.map((w) => {
    const r = w.getBoundingClientRect();
    return { l: r.left, r: r.right, t: r.top + 0.06 * fs, b: r.bottom - 0.14 * fs };
  });
  const rows = [];
  rects.forEach((r, i) => {
    let row = rows.find((o) => Math.abs(o.t - r.t) < (r.b - r.t) * 0.5);
    if (!row) rows.push((row = { t: r.t, b: r.b, ids: [] }));
    row.ids.push(i);
  });
  rows.sort((a, b) => a.t - b.t);
  // The thread coils around the rows up to "scalable" (word 4).
  const textRows = rows
    .filter((row) => row.ids.some((i) => i <= 4))
    .map((row) => {
      const ids = row.ids.filter((i) => i <= 4);
      return {
        l: Math.min(...ids.map((i) => rects[i].l)),
        r: Math.max(...ids.map((i) => rects[i].r)),
        cy: row.t + (row.b - row.t) * 0.56,
      };
    });
  const textBottom = Math.max(...rects.map((r) => r.b));

  const vmin = Math.min(W, H);
  const k = clamp(vmin / 900, 0.62, 1.25); // stroke scale

  const bulbH = clamp(vmin * 0.27, 120, 240);
  const bw = bulbH * 0.6;
  const bulb = {
    x: Math.max(W * 0.085, bw * 0.75 + 12),
    y: H - bulbH * 0.5 - Math.max(H * 0.085, 44),
    rot: BULB_TILT,
    s: bulbH / 200,
  };
  bulbEl.style.width = `${bw}px`;
  bulbEl.style.height = `${bulbH}px`;
  bulbEl.style.transform = `translate3d(${bulb.x - bw / 2}px, ${bulb.y - bulbH / 2}px, 0) rotate(${bulb.rot}rad)`;

  const rocketH = clamp(vmin * 0.25, 108, 210);
  const rs = rocketH / 260;
  const rw = rocketH * (100 / 260);
  rocketEl.style.width = `${rw}px`;
  rocketEl.style.height = `${rocketH}px`;
  const sc = rects[4];
  const half = 46 * rs;
  let start;
  if (sc.r + fs * 0.6 + half * 2 < W - 12) {
    start = { x: clamp(sc.r + fs * 0.6 + half, W * 0.55, W - half - 12), y: (sc.t + sc.b) / 2 + rocketH * 0.12 };
  } else {
    start = { x: W * 0.72, y: textBottom + rocketH * 0.6 + 8 };
  }
  start.y = clamp(start.y, rocketH * 0.55 + 10, H - rocketH * 0.62 - 12);
  const margin = clamp(W * 0.035, 16, 60);
  const end = { x: W - margin - rocketH * 0.3, y: margin + rocketH * 0.46 };

  L = { fs, rects, textRows, k, bulb, bulbH, bw, rocketH, rw, rs, start, end };
}

function bulbPt(lx, ly) {
  const b = L.bulb, dx = (lx - 60) * b.s, dy = (ly - 100) * b.s, c = Math.cos(b.rot), s = Math.sin(b.rot);
  return { x: b.x + dx * c - dy * s, y: b.y + dx * s + dy * c };
}
function rocketPt(r, lx, ly) {
  const dx = (lx - 50) * r.s, dy = (ly - 130) * r.s, c = Math.cos(r.rot), s = Math.sin(r.rot);
  return { x: r.x + dx * c - dy * s, y: r.y + dx * s + dy * c };
}

// ---- Rocket motion ------------------------------------------------------------------------------------
function rocketState(t) {
  const { start: S0, end: E, rs } = L;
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

  // Engine: ignition rumble, full burn, then an idle hover burn.
  let thrust = 0;
  if (t > T.helixEnd - 0.1) thrust = 0.5 * smooth(T.helixEnd - 0.1, T.launch, t);
  if (t > T.launch - 0.05) thrust = lerp(0.5, 1.15, smooth(T.launch - 0.05, T.launch + 0.35, t));
  if (t > T.land - 0.7) thrust = lerp(1.15, 0.38, smooth(T.land - 0.7, T.land + 0.25, t));
  const rumble = t > T.helixEnd && t < T.launch + 0.5 ? (1 - smooth(T.launch, T.launch + 0.5, t)) * 1.3 : 0;
  if (rumble) { x += Math.sin(t * 97) * rumble; y += Math.sin(t * 131 + 1) * rumble * 0.6; }

  // A soft hover once it has arrived.
  const h = smooth(T.land - 0.2, T.land + 1.2, t);
  x += Math.sin(t * 1.3) * 2.2 * h;
  y += Math.sin(t * 1.9 + 0.6) * 3.2 * h;
  rot += Math.sin(t * 1.1) * 0.014 * h;
  return { x, y, rot, s: rs, thrust };
}

// ---- The thread: waypoints -> dense samples ------------------------------------------------------------
// Each waypoint: position on the spine, coil amplitude A, coil phase phi, base depth (1 front, -1 behind)
// and wrap weight (1 = coiled, depth follows the coil). Between waypoints the spine is a centripetal
// Catmull-Rom curve; the coil is a sine offset along the normal, with cos(phase) telling front from back.
const HELIX = [ // rocket-local y, radius (SVG units), turns
  [222, 46, 0], [190, 34, 0.55], [150, 30, 1.15], [110, 29.5, 1.75],
  [76, 28.5, 2.3], [44, 20, 2.72], [18, 9, 3.0], [4, 0, 3.18],
];

function waypoints(r) {
  const { fs, textRows } = L;
  const amp = fs * 0.4, lam = fs * 1.5;
  const wp = [];
  const add = (x, y, A = 0, phi = 0, base = 1, wrap = 0) => wp.push({ x, y, A, phi, base, wrap });

  // Out of the bulb's contact, a curl under the bulb, then up towards the first line.
  for (const [lx, ly] of [[60, 196], [58.5, 212], [67, 228], [91, 234], [120, 219]]) {
    const p = bulbPt(lx, ly);
    add(p.x, p.y);
  }
  const lastCurl = wp[wp.length - 1];
  const r0 = textRows[0];
  const e0 = { x: Math.max(8, r0.l - fs * 0.75), y: r0.cy };
  const dx = e0.x - lastCurl.x, dy = e0.y - lastCurl.y;
  add(lastCurl.x + dx * 0.35 + dy * 0.1, lastCurl.y + dy * 0.6 - dx * 0.1);

  textRows.forEach((row, k) => {
    const { l, r: rr, cy } = row;
    const ph = (x) => (TAU * (x - l)) / lam;
    if (k > 0) {
      // Behind the text, back to the left edge of the next line.
      const p = textRows[k - 1], gap = cy - p.cy;
      add(Math.min(W - 8, p.r + fs * 0.9), p.cy + gap * 0.55, 0, 0, -1);
      add(lerp(p.r, l, 0.5), cy - gap * 0.22, 0, 0, -1);
      add(Math.max(8, l - fs * 0.95), cy - gap * 0.12, 0, 0, -1);
    }
    const lx = Math.max(6, l - fs * 0.75);
    add(lx, cy, 0, ph(lx), k === 0 ? 1 : -1, 0);
    const n = Math.max(1, Math.round((rr - l) / (fs * 1.5)));
    for (let j = 0; j <= n; j++) {
      const x = lerp(l, rr, j / n);
      add(x, cy, amp, ph(x), 0, 1);
    }
    const rx = Math.min(W - 6, rr + fs * 0.75);
    add(rx, cy, 0, ph(rx), k === textRows.length - 1 ? 1 : -1, 0);
  });

  // Over to the rocket, in a gentle bow that stretches as the rocket flies.
  const ex = wp[wp.length - 1];
  const ent = rocketPt(r, 14, 242);
  const ddx = ent.x - ex.x, ddy = ent.y - ex.y;
  add(ex.x + ddx * 0.5 + ddy * 0.18, ex.y + ddy * 0.5 - ddx * 0.18);
  add(ent.x, ent.y, 0, -0.15 * TAU, 1, 0);
  const helixStart = wp.length;
  for (const [ly, a, turns] of HELIX) {
    const p = rocketPt(r, 50, ly);
    add(p.x, p.y, a * r.s, turns * TAU, 0, 1);
  }
  const tip = wp.length - 1;
  // Off the nose and out of the screen.
  const b1 = rocketPt(r, 50, -28);
  const far = rocketPt(r, 50, -28 - (Math.hypot(W, H) * 1.2) / r.s);
  add(b1.x, b1.y, 0, 0, 1, 0);
  add(far.x, far.y, 0, 0, 1, 0);
  return { wp, helixStart, tip };
}

const CAP = 9000;
const SX = new Float32Array(CAP), SY = new Float32Array(CAP);
const AMP = new Float32Array(CAP), PH = new Float32Array(CAP), BASE = new Float32Array(CAP), WRAP = new Float32Array(CAP);
const X = new Float32Array(CAP), Y = new Float32Array(CAP), D = new Float32Array(CAP), S = new Float64Array(CAP);
let N = 0;
const tmp = { x: 0, y: 0 };

function catmull(p0, p1, p2, p3, k, out) {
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

function sampleThread(wp) {
  N = 0;
  const marks = [0];
  for (let i = 0; i < wp.length - 1; i++) {
    const p1 = wp[i], p2 = wp[i + 1];
    const p0 = i > 0 ? wp[i - 1] : { x: 2 * p1.x - p2.x, y: 2 * p1.y - p2.y };
    const p3 = i + 2 < wp.length ? wp[i + 2] : { x: 2 * p2.x - p1.x, y: 2 * p2.y - p1.y };
    const n = clamp(Math.ceil(Math.hypot(p2.x - p1.x, p2.y - p1.y) / 3.5), 2, 600);
    for (let j = i === 0 ? 0 : 1; j <= n && N < CAP; j++) {
      const k = j / n;
      catmull(p0, p1, p2, p3, k, tmp);
      SX[N] = tmp.x; SY[N] = tmp.y;
      AMP[N] = lerp(p1.A, p2.A, k); PH[N] = lerp(p1.phi, p2.phi, k);
      BASE[N] = lerp(p1.base, p2.base, k); WRAP[N] = lerp(p1.wrap, p2.wrap, k);
      N++;
    }
    marks.push(N - 1);
  }
  S[0] = 0;
  for (let i = 0; i < N; i++) {
    const a = Math.max(0, i - 1), b = Math.min(N - 1, i + 1);
    let tx = SX[b] - SX[a], ty = SY[b] - SY[a];
    const l = Math.hypot(tx, ty) || 1;
    tx /= l; ty /= l;
    const off = AMP[i] * Math.sin(PH[i]);
    X[i] = SX[i] - ty * off;
    Y[i] = SY[i] + tx * off;
    D[i] = lerp(BASE[i], Math.cos(PH[i]), WRAP[i]);
    if (i) S[i] = S[i - 1] + Math.hypot(SX[i] - SX[i - 1], SY[i] - SY[i - 1]);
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
// Soft wide halos to a hairline white core, added with 'lighter' so overlaps bloom like real light.
const LAYERS = [
  { w: 30, a: 0.028 },
  { w: 14, a: 0.06 },
  { w: 6, a: 0.17 },
  { w: 2.6, a: 0.5, core: true },
  { w: 1.15, a: 1, core: true },
];
const runs = [];

function threadColor(s) {
  // Warm near the bulb, cooling to clean white light further out.
  const k = clamp(1 - s / 1100, 0, 1);
  return `rgb(${Math.round(lerp(226, 255, k))},${Math.round(lerp(236, 206, k))},${Math.round(lerp(255, 140, k))})`;
}

function drawThread(sHead, intensity) {
  if (sHead <= 0) return;
  const hi = indexAt(sHead);
  const head = pointAt(sHead, {});
  runs.length = 0;
  let start = 0;
  let isFront = D[0] >= 0;
  let cased = isFront && WRAP[0] > 0.35;
  const flush = (end, last) => {
    if (end <= start && !last) return;
    const p = new Path2D();
    p.moveTo(X[start], Y[start]);
    for (let i = start + 1; i <= end; i++) p.lineTo(X[i], Y[i]);
    if (last) p.lineTo(head.x, head.y);
    runs.push({ p, front: isFront, cased, col: threadColor(S[(start + end) >> 1]) });
  };
  for (let i = 1; i < hi; i++) {
    const f = D[i] >= 0, c = f && WRAP[i] > 0.35;
    if (f !== isFront || c !== cased || i - start >= 40) {
      flush(i, false);
      start = i; isFront = f; cased = c;
    }
  }
  flush(Math.max(start, hi - 1), true);

  const k = L.k;
  // Where the thread crosses over a letter or the rocket, a thin dark gap sells the "over" (like a knot).
  fctx.globalCompositeOperation = 'source-over';
  fctx.globalAlpha = 0.92;
  fctx.strokeStyle = '#000';
  fctx.lineWidth = 6.5 * k;
  fctx.lineCap = 'round';
  for (const r of runs) if (r.cased) fctx.stroke(r.p);

  for (const ctx of [bctx, fctx]) {
    ctx.globalCompositeOperation = 'lighter';
    ctx.lineCap = 'butt';
    ctx.lineJoin = 'round';
  }
  for (const layer of LAYERS) {
    for (const r of runs) {
      const ctx = r.front ? fctx : bctx;
      ctx.globalAlpha = layer.a * intensity * (r.front ? 1 : 0.34);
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
const rnd = (a, b) => a + Math.random() * (b - a);

// ---- Flame --------------------------------------------------------------------------------------------
function flameShape(ctx, w, len, stops) {
  const g = ctx.createLinearGradient(0, 0, 0, len);
  for (const [o, c] of stops) g.addColorStop(o, c);
  ctx.fillStyle = g;
  ctx.beginPath();
  ctx.moveTo(-w, 0);
  ctx.bezierCurveTo(-w * 1.12, len * 0.28, -w * 0.32, len * 0.74, 0, len);
  ctx.bezierCurveTo(w * 0.32, len * 0.74, w * 1.12, len * 0.28, w, 0);
  ctx.closePath();
  ctx.fill();
}

function drawFlame(r, t) {
  const th = r.thrust;
  if (th <= 0.01) return;
  const n = rocketPt(r, 50, 228);
  const ctx = fctx;
  ctx.save();
  ctx.globalCompositeOperation = 'lighter';
  ctx.translate(n.x, n.y);
  ctx.rotate(r.rot);
  ctx.scale(r.s, r.s);
  const flick = 1 + 0.09 * Math.sin(t * 41) + 0.06 * Math.sin(t * 67 + 1.3) + 0.05 * Math.sin(t * 23 + 0.4);
  const len = 84 * th * flick, w = 13 + 4 * th;
  glow(ctx, SPR.tang, 0, len * 0.3, len * 1.25 + 30, 0.42 * Math.min(1, th));
  glow(ctx, SPR.sun, 0, len * 0.12, len * 0.6 + 18, 0.55 * Math.min(1, th));
  ctx.globalAlpha = 1;
  flameShape(ctx, w * 1.2, len, [[0, 'rgba(255,214,130,0.85)'], [0.3, 'rgba(255,165,70,0.5)'], [0.7, 'rgba(255,114,65,0.18)'], [1, 'rgba(255,114,65,0)']]);
  flameShape(ctx, w * 0.78, len * 0.66, [[0, 'rgba(255,255,255,1)'], [0.35, 'rgba(255,236,170,0.8)'], [1, 'rgba(255,211,75,0)']]);
  flameShape(ctx, w * 0.42, len * 0.3, [[0, 'rgba(255,255,255,1)'], [1, 'rgba(255,255,255,0)']]);
  for (const [yy, rr] of [[0.15, 14], [0.29, 11], [0.42, 8]]) glow(ctx, SPR.white, 0, len * yy, rr, 0.45 * th);
  ctx.restore();
}

// ---- Frame --------------------------------------------------------------------------------------------
let t0 = performance.now(), lastNow = t0, lastP = -1, lastHeat = -1;
const head = {};

function bulbPower(t) {
  // A real filament catching: a couple of stutters, then a steady burn with a faint shimmer.
  const ft = t - T.bulbOn;
  if (ft <= 0) return 0;
  const keys = [[0, 0], [0.05, 0.5], [0.1, 0.12], [0.2, 0.72], [0.27, 0.35], [0.5, 1]];
  if (ft >= 0.5) return 0.975 + 0.025 * Math.sin(t * 9.1) * Math.sin(t * 3.7);
  for (let i = 1; i < keys.length; i++) {
    if (ft <= keys[i][0]) return lerp(keys[i - 1][1], keys[i][1], (ft - keys[i - 1][0]) / (keys[i][0] - keys[i - 1][0]));
  }
  return 1;
}

function render(t, dt) {
  for (const ctx of [bctx, fctx]) {
    ctx.setTransform(DPR, 0, 0, DPR, 0, 0);
    ctx.globalCompositeOperation = 'source-over';
    ctx.globalAlpha = 1;
    ctx.clearRect(0, 0, W, H);
  }

  words.forEach((w, i) => {
    const on = t >= T.words[i];
    if (on !== w._on) { w._on = on; w.classList.toggle('on', on); }
  });
  replayBtn.classList.toggle('visible', t > T.done + 0.4 && FIXED_T === null);

  // Bulb
  const bulbVis = outExpo(prog(T.bulbIn, T.bulbIn + 0.9, t));
  bulbEl.style.opacity = bulbVis.toFixed(3);
  const p = bulbPower(t);
  if (Math.abs(p - lastP) > 0.004) { bulbEl.style.setProperty('--p', p.toFixed(3)); lastP = p; }
  const gc = bulbPt(60, 64), fc = bulbPt(60, 69);
  for (const c of [bctx, fctx]) c.globalCompositeOperation = 'lighter';
  glow(bctx, SPR.warm, gc.x, gc.y, L.bulbH * 3, 0.3 * p);
  glow(bctx, SPR.sun, gc.x, gc.y, L.bulbH * 1.3, 0.3 * p);

  // Rocket
  const r = rocketState(t);
  const { wp, helixStart, tip } = waypoints(r);
  const marks = sampleThread(wp);
  const sHelix = S[marks[helixStart]], sTip = S[marks[tip]], sEnd = S[N - 1];
  let sHead = -1;
  if (t >= T.streamStart) sHead = inOutCubic(prog(T.streamStart, T.streamEnd, t)) * sHelix;
  if (t >= T.streamEnd) sHead = lerp(sHelix, sTip, inOutSine(prog(T.streamEnd, T.helixEnd, t)));
  if (t >= T.beamStart) sHead = lerp(sTip, sEnd, inCubic(prog(T.beamStart, T.beamEnd, t)));

  const reveal = clamp((sHead - sHelix) / (sTip - sHelix), 0, 1);
  rocketEl.style.opacity = Math.min(1, reveal * 5).toFixed(3);
  rocketEl.style.clipPath = reveal >= 1 ? 'none'
    : `polygon(-60% ${(lerp(232, 0, reveal) / 2.6).toFixed(2)}%, 160% ${(lerp(232, 0, reveal) / 2.6).toFixed(2)}%, 160% 160%, -60% 160%)`;
  rocketEl.style.transform = `translate3d(${r.x - L.rw / 2}px, ${r.y - L.rocketH / 2}px, 0) rotate(${r.rot}rad)`;
  const heat = clamp(r.thrust * 0.9, 0, 1);
  if (Math.abs(heat - lastHeat) > 0.01) { rocketEl.style.setProperty('--heat', heat.toFixed(2)); lastHeat = heat; }
  if (reveal >= 1) {
    const rc = rocketPt(r, 50, 120);
    glow(bctx, SPR.cool, rc.x, rc.y, L.rocketH * 1.1, 0.1);
  }

  // Thread
  const breathe = 0.9 + 0.1 * Math.sin(t * 1.6);
  drawThread(sHead, breathe);
  for (const c of [bctx, fctx]) c.globalCompositeOperation = 'lighter';

  const moving = (t > T.streamStart && t < T.helixEnd) || (t > T.beamStart && t < T.beamEnd);
  if (sHead > 0) {
    pointAt(sHead, head);
    const hc = head.d >= 0 ? fctx : bctx;
    if (moving) {
      glow(hc, SPR.white, head.x, head.y, 46 * L.k, 0.85);
      glow(hc, SPR.white, head.x, head.y, 12 * L.k, 1);
      if (dt > 0) for (let i = 0; i < 3; i++) {
        emit({ x: head.x, y: head.y, vx: rnd(-40, 40), vy: rnd(-40, 30), g: -10, drag: 0.94, age: 0, life: rnd(0.5, 1.1), r: rnd(5, 10) * L.k, grow: 0, a: 0.9, spr: SPR.white, front: head.d >= 0 });
      }
    }
    const o = pointAt(0, {});
    glow(fctx, SPR.warm, o.x, o.y, 26 * L.k, 0.8 * p);
  }

  // Light pulses travelling along the finished thread.
  if (t > T.beamEnd) {
    const period = 2.4, v = 1000 * L.k;
    for (let n = Math.max(0, Math.floor((t - T.beamEnd) / period) - 6); ; n++) {
      const st = T.beamEnd + n * period;
      if (st > t) break;
      const ps = (t - st) * v;
      if (ps - 200 > sHead) continue;
      for (let j = 0; j < 20; j++) {
        const s = ps - j * 7 * L.k;
        if (s < 0 || s > sHead) continue;
        const q = pointAt(s, head);
        const fall = (1 - j / 20) ** 2;
        glow(q.d >= 0 ? fctx : bctx, SPR.white, q.x, q.y, 20 * L.k * (1 - j / 40), 0.5 * fall * (q.d >= 0 ? 1 : 0.5));
      }
    }
    // Drifting motes of light off the thread.
    if (dt > 0 && Math.random() < dt * 7) {
      const q = pointAt(Math.random() * Math.min(sHead, sTip), {});
      emit({ x: q.x, y: q.y, vx: rnd(-6, 6), vy: rnd(-22, -8), g: 0, drag: 0.995, age: 0, life: rnd(1.6, 2.8), r: rnd(5, 8) * L.k, grow: 0, a: 0.55, spr: SPR.white, front: q.d >= 0 });
    }
  }

  // Engine particles
  if (dt > 0 && r.thrust > 0.02) {
    const n = rocketPt(r, 50, 232);
    const dx = -Math.sin(r.rot), dy = Math.cos(r.rot);
    const burn = r.thrust;
    const sparks = t < T.land ? 4 : 1;
    for (let i = 0; i < sparks; i++) {
      const sp = rnd(160, 420) * burn;
      emit({ x: n.x, y: n.y, vx: dx * sp + rnd(-50, 50), vy: dy * sp + rnd(-50, 50), g: 0, drag: 0.93, age: 0, life: rnd(0.25, 0.6), r: rnd(4, 8) * L.k, grow: 0, a: 0.8, spr: Math.random() < 0.5 ? SPR.sun : SPR.tang, front: true });
    }
    if (t > T.helixEnd && t < T.launch + 0.9) {
      for (let i = 0; i < 2; i++) {
        const side = Math.random() < 0.5 ? -1 : 1;
        emit({ x: n.x, y: n.y + 6, vx: side * rnd(30, 140) + dx * 40, vy: rnd(-10, 40), g: -8, drag: 0.965, age: 0, life: rnd(1.4, 2.4), r: rnd(16, 26) * L.k, grow: 2.6, a: 0.16, spr: SPR.smoke, front: false });
      }
    }
  }
  stepParticles(dt);
  drawParticles();

  drawFlame(r, t);

  // The glass glows over the SVG bulb.
  glow(fctx, SPR.warm, gc.x, gc.y, L.bulbH * 0.7, 0.5 * p);
  glow(fctx, SPR.white, fc.x, fc.y, L.bulbH * 0.28, 0.9 * p);
}

function loop(now) {
  const dt = Math.min(0.05, (now - lastNow) / 1000);
  lastNow = now;
  render((now - t0) / 1000, dt);
  requestAnimationFrame(loop);
}

function replay() {
  stage.classList.add('instant');
  for (const w of words) { w._on = false; w.classList.remove('on'); }
  parts.length = 0;
  void stage.offsetWidth;
  stage.classList.remove('instant');
  t0 = performance.now();
}

async function boot() {
  try {
    await Promise.race([document.fonts.ready, new Promise((r) => setTimeout(r, 1500))]);
  } catch { /* fonts API missing: measure with the fallback font */ }
  measure();
  const still = FIXED_T !== null ? FIXED_T : REDUCED ? T.done + 2 : null;
  addEventListener('resize', () => { measure(); if (still !== null) render(still, 0); });
  if (still !== null) {
    stage.classList.add('instant');
    render(still, 0);
    return;
  }
  replayBtn.addEventListener('click', replay);
  addEventListener('keydown', (e) => { if (e.key === 'r' || e.key === 'R') replay(); });
  t0 = lastNow = performance.now();
  requestAnimationFrame(loop);
}
boot();
