import * as THREE from './vendor/three.module.min.js';
import {
  createRealisticLightBulb,
  createRealisticRocket,
  createStudioEnvironment,
  getRocketHullRadius,
} from './models.js';

// ---- Easing utilities ----
const clamp = (v, min, max) => Math.max(min, Math.min(max, v));
const lerp = (a, b, t) => a + (b - a) * t;
const smoothstep = (edge0, edge1, x) => {
  const t = clamp((x - edge0) / (edge1 - edge0), 0, 1);
  return t * t * (3 - 2 * t);
};
const easeOutCubic = (t) => 1 - Math.pow(1 - clamp(t, 0, 1), 3);
const easeOutQuart = (t) => 1 - Math.pow(1 - clamp(t, 0, 1), 4);
const easeInOutCubic = (t) => {
  const x = clamp(t, 0, 1);
  return x < 0.5 ? 4 * x * x * x : 1 - Math.pow(-2 * x + 2, 3) / 2;
};
const easeInOutSine = (t) => -(Math.cos(Math.PI * clamp(t, 0, 1)) - 1) * 0.5;
const easeInCubic = (t) => {
  const x = clamp(t, 0, 1);
  return x * x * x;
};

// ---- Choreographed Timeline (seconds) ----
// "We turn ideas into scalable software solutions"
const WORD_STARTS = [
  0.30, // 0: We
  0.78, // 1: turn
  1.28, // 2: ideas       -> Bulb lights up in bottom-left; stream ignites right after
  2.05, // 3: into        -> Visible as stream sweeps down from "ideas" into Line 2
  2.65, // 4: scalable    -> Visible as stream crosses it and reveals the rocket launching
  3.08, // 5: software    -> Visible as stream threads through Line 3
  3.48, // 6: solutions   -> Headline complete as stream enters rocket helix
];
const WORD_DURATION = 0.72;

const TIMELINE = {
  bulbRevealStart: 1.18,
  bulbRevealEnd: 1.66,
  bulbIgniteStart: 1.28, // Synchronized with "ideas"
  bulbIgniteEnd: 2.02,

  streamStart: 1.68,     // Emerges from bottom of bulb
  streamReachTip: 6.25,  // Single smooth continuous flow up to exact rocket nosecone tip
  streamHoldEnd: 7.35,   // Hold complete connected composition at the tip
  streamExitEnd: 9.60,   // Stream glides smoothly off top-right edge of screen

  rocketRevealStart: 2.85, // Revealed right after "scalable" appears
  rocketRevealEnd: 3.35,
  rocketLaunchStart: 2.95,
  rocketLaunchEnd: 6.38,   // Settles smoothly in top-right corner

  replayShowAt: 9.60,
};

// Curve parameter milestones (0..1)
const U_TEXT_END = 0.54;
const U_TIP = 0.87;
const U_EXIT = 1.0;

// ---- DOM references ----
const stageEl = document.getElementById('stage');
const ambientGlowEl = document.getElementById('ambient-glow');
const backCanvas = document.getElementById('stream-back');
const frontCanvas = document.getElementById('stream-front');
const glCanvas = document.getElementById('scene-3d');
const replayBtn = document.getElementById('replay-btn');
const wordBoxEls = Array.from(document.querySelectorAll('.word'));
const wordInnerEls = wordBoxEls.map((el) => el.querySelector('.word-inner'));

const backCtx = backCanvas.getContext('2d');
const frontCtx = frontCanvas.getContext('2d');

// ---- Viewport & Three.js Setup ----
let vw = stageEl.clientWidth || window.innerWidth;
let vh = stageEl.clientHeight || window.innerHeight;
let dpr = Math.min(window.devicePixelRatio || 1, 2);

const CAMERA_FOV = 34;
const CAMERA_Z = 14;
const halfFovTan = Math.tan(THREE.MathUtils.degToRad(CAMERA_FOV * 0.5));

let renderer = null;
let scene = null;
let camera = null;
let studioEnv = null;
let bulb = null;
let rocket = null;
let rocketRevealLight = null;
let webglReady = false;

function rebuildStudioEnvironment() {
  if (!renderer || !scene) return;
  if (studioEnv) {
    studioEnv.dispose();
    studioEnv = null;
  }
  studioEnv = createStudioEnvironment(renderer);
  scene.environment = studioEnv.texture;
}

function initWebGL() {
  try {
    renderer = new THREE.WebGLRenderer({
      canvas: glCanvas,
      antialias: true,
      alpha: true,
      powerPreference: 'high-performance',
    });
    renderer.setClearColor(0x000000, 0);
    renderer.toneMapping = THREE.ACESFilmicToneMapping;
    renderer.toneMappingExposure = 1.18;
    renderer.outputColorSpace = THREE.SRGBColorSpace;
    renderer.setPixelRatio(dpr);
    renderer.setSize(vw, vh, false);

    scene = new THREE.Scene();
    camera = new THREE.PerspectiveCamera(CAMERA_FOV, vw / vh, 0.1, 100);
    camera.position.set(0, 0, CAMERA_Z);
    camera.updateMatrixWorld(true);

    rebuildStudioEnvironment();

    const keyLight = new THREE.DirectionalLight(0xffffff, 1.35);
    keyLight.position.set(-5.5, 6.0, 8.5);
    scene.add(keyLight);

    const coolRim = new THREE.DirectionalLight(0xc8e0ff, 1.45);
    coolRim.position.set(7.5, 4.5, -4.5);
    scene.add(coolRim);

    const bottomFill = new THREE.DirectionalLight(0x8ba8cc, 0.42);
    bottomFill.position.set(0, -6.0, 5.0);
    scene.add(bottomFill);

    rocketRevealLight = new THREE.PointLight(0xeef6ff, 0, 9.0, 1.4);
    scene.add(rocketRevealLight);

    bulb = createRealisticLightBulb();
    scene.add(bulb.group);

    rocket = createRealisticRocket();
    scene.add(rocket.group);

    glCanvas.addEventListener('webglcontextlost', (e) => {
      e.preventDefault();
      webglReady = false;
    });
    glCanvas.addEventListener('webglcontextrestored', () => {
      rebuildStudioEnvironment();
      webglReady = true;
      if (isStaticReducedMode) renderFrame(0);
    });

    webglReady = true;
  } catch (err) {
    console.warn('WebGL unavailable; running 2D fallback:', err);
    webglReady = false;
  }
}

/**
 * Maps normalized stage coordinates (nx: 0..1 left->right, ny: 0..1 top->bottom)
 * to exact 3D world space at depth z.
 */
function screenToWorld(nx, ny, z = 0, out = new THREE.Vector3()) {
  const dist = CAMERA_Z - z;
  const worldH = 2 * dist * halfFovTan;
  const worldW = worldH * (vw / vh);
  return out.set((nx - 0.5) * worldW, (0.5 - ny) * worldH, z);
}

/**
 * Projects a 3D world point into stage CSS pixel coordinates.
 */
const _projVec = new THREE.Vector3();
function worldToScreen(worldPos, out = { x: 0, y: 0 }) {
  _projVec.copy(worldPos).project(camera);
  out.x = (_projVec.x * 0.5 + 0.5) * vw;
  out.y = (-_projVec.y * 0.5 + 0.5) * vh;
  return out;
}

// ---- Untransformed Layout Measurement ----
let wordRects = [];
let headlineRect = { left: 0, right: 0, top: 0, bottom: 0 };

function measureLayout() {
  const stageRect = stageEl.getBoundingClientRect();
  let minL = Infinity;
  let maxR = -Infinity;
  let minT = Infinity;
  let maxB = -Infinity;

  // Measure outer `.word` boxes which are NEVER CSS-transformed
  wordRects = wordBoxEls.map((el) => {
    const r = el.getBoundingClientRect();
    const left = r.left - stageRect.left;
    const right = r.right - stageRect.left;
    const top = r.top - stageRect.top;
    const bottom = r.bottom - stageRect.top;
    if (left < minL) minL = left;
    if (right > maxR) maxR = right;
    if (top < minT) minT = top;
    if (bottom > maxB) maxB = bottom;
    return {
      left,
      right,
      top,
      bottom,
      width: r.width,
      height: r.height,
      cx: left + r.width * 0.5,
      cy: top + r.height * 0.5,
    };
  });

  if (Number.isFinite(minL)) {
    headlineRect = {
      left: minL - 10,
      right: maxR + 10,
      top: minT - 8,
      bottom: maxB + 8,
    };
  }
}

function getResponsiveConfig() {
  const aspect = vw / vh;
  const isCompact = vw < 680 || aspect < 0.95;
  const worldH = 2 * CAMERA_Z * halfFovTan;
  const worldW = worldH * aspect;

  if (isCompact) {
    // Clamp by worldW so narrow phones (360-390px) never clip the rocket or its helix
    const fitSpan = Math.min(worldH, worldW * 1.36);
    return {
      bulbPos: { nx: 0.19, ny: 0.81 },
      bulbScale: fitSpan * 0.088,
      rocketStart: { nx: 0.74, ny: 0.78 },
      rocketEnd: { nx: 0.80, ny: 0.165 },
      rocketScale: fitSpan * 0.074,
      streamWidth: 2.1,
    };
  }

  return {
    bulbPos: { nx: 0.115, ny: 0.77 },
    bulbScale: worldH * 0.116,
    rocketStart: { nx: 0.77, ny: 0.76 },
    rocketEnd: { nx: 0.88, ny: 0.22 },
    rocketScale: worldH * 0.102,
    streamWidth: clamp(vw * 0.0021, 2.2, 3.0),
  };
}

function resize() {
  vw = stageEl.clientWidth || window.innerWidth;
  vh = stageEl.clientHeight || window.innerHeight;
  dpr = Math.min(window.devicePixelRatio || 1, 2);

  for (const canvas of [backCanvas, frontCanvas]) {
    canvas.width = Math.round(vw * dpr);
    canvas.height = Math.round(vh * dpr);
    canvas.style.width = `${vw}px`;
    canvas.style.height = `${vh}px`;
  }

  if (renderer && camera) {
    renderer.setPixelRatio(dpr);
    renderer.setSize(vw, vh, false);
    camera.aspect = vw / vh;
    camera.updateProjectionMatrix();
    camera.updateMatrixWorld(true);
  }

  measureLayout();
  canvasesCleared = false;
  if (isStaticReducedMode) renderFrame(0);
}

// ---- Centripetal Catmull-Rom Spline (alpha = 0.5) + Arc-Length Resampling ----
function evalCentripetalSegment(p0, p1, p2, p3, u) {
  const dist = (a, b) => Math.max(1e-4, Math.hypot(b.x - a.x, b.y - a.y));
  const t0 = 0;
  const t1 = t0 + Math.sqrt(dist(p0, p1));
  const t2 = t1 + Math.sqrt(dist(p1, p2));
  const t3 = t2 + Math.sqrt(dist(p2, p3));
  const t = lerp(t1, t2, u);

  const mixPt = (a, b, ta, tb) => {
    const w = (t - ta) / (tb - ta || 1);
    return {
      x: lerp(a.x, b.x, w),
      y: lerp(a.y, b.y, w),
      z: lerp(a.z, b.z, w),
    };
  };

  const A1 = mixPt(p0, p1, t0, t1);
  const A2 = mixPt(p1, p2, t1, t2);
  const A3 = mixPt(p2, p3, t2, t3);
  const B1 = mixPt(A1, A2, t0, t2);
  const B2 = mixPt(A2, A3, t1, t3);
  return mixPt(B1, B2, t1, t2);
}

function sampleArcLengthSpline(waypoints, targetSamples, checkTextBounds) {
  const n = waypoints.length;
  if (n < 2) return [];

  // Oversample each centripetal segment first, then resample uniformly by Euclidean arc length
  const dense = [];
  const cumLen = [0];
  const segCount = n - 1;
  const subPerSeg = 18;

  for (let seg = 0; seg < segCount; seg++) {
    const p0 = waypoints[Math.max(0, seg - 1)];
    const p1 = waypoints[seg];
    const p2 = waypoints[Math.min(n - 1, seg + 1)];
    const p3 = waypoints[Math.min(n - 1, seg + 2)];
    const startJ = seg === 0 ? 0 : 1;
    for (let j = startJ; j <= subPerSeg; j++) {
      const pt = evalCentripetalSegment(p0, p1, p2, p3, j / subPerSeg);
      if (dense.length > 0) {
        const prev = dense[dense.length - 1];
        cumLen.push(cumLen[cumLen.length - 1] + Math.hypot(pt.x - prev.x, pt.y - prev.y));
      }
      dense.push(pt);
    }
  }

  const totalLen = cumLen[cumLen.length - 1] || 1;
  const out = [];
  let cursor = 0;

  for (let i = 0; i <= targetSamples; i++) {
    const targetDist = (i / targetSamples) * totalLen;
    while (cursor < cumLen.length - 2 && cumLen[cursor + 1] < targetDist) {
      cursor++;
    }
    const segLen = cumLen[cursor + 1] - cumLen[cursor] || 1;
    const f = clamp((targetDist - cumLen[cursor]) / segLen, 0, 1);
    const a = dense[cursor];
    const b = dense[cursor + 1];
    const x = lerp(a.x, b.x, f);
    const y = lerp(a.y, b.y, f);
    const z = lerp(a.z, b.z, f);
    const inText =
      checkTextBounds &&
      x >= headlineRect.left &&
      x <= headlineRect.right &&
      y >= headlineRect.top &&
      y <= headlineRect.bottom;
    out.push({ x, y, z, inText, u: 0 });
  }
  return out;
}

// Reusable scratch vectors (zero per-frame Vector3 allocations)
const _tmpWorld = new THREE.Vector3();
const _tmpAxis = new THREE.Vector3();
const _tmpLocal = new THREE.Vector3();
const _tmpDiff = new THREE.Vector3();
const _toCamera = new THREE.Vector3();
const _bulbWorldPos = new THREE.Vector3();
const _rocketWorldPos = new THREE.Vector3();
const _bulbBottomW = new THREE.Vector3();
const _bulbFilW = new THREE.Vector3();
const _rocketTipW = new THREE.Vector3();
const _rocketNozzleW = new THREE.Vector3();
const _scrA = { x: 0, y: 0 };
const _scrB = { x: 0, y: 0 };
const _scrBulbBottom = { x: 0, y: 0 };
const _scrBulbFil = { x: 0, y: 0 };
const _scrRocketCenter = { x: 0, y: 0 };
const _scrNozzle = { x: 0, y: 0 };

/**
 * Builds the complete unified path:
 *   0.00 -> U_TEXT_END : Bulb bottom -> weaving over/under all 7 words -> smooth left-side approach to rocket
 *   U_TEXT_END -> U_TIP: True 3D helical spiral strictly outside the rocket hull, ending cleanly at nose tip
 *   U_TIP -> U_EXIT    : Tangential exit straight off the top-right edge of the screen
 */
function buildUnifiedStreamPoints(bulbBottomPx, rocketGroup) {
  const w0 = wordRects[0] || { left: vw * 0.25, right: vw * 0.36, top: vh * 0.34, bottom: vh * 0.44, width: vw * 0.11, height: vh * 0.10, cx: vw * 0.30, cy: vh * 0.39 };
  const w1 = wordRects[1] || { left: vw * 0.38, right: vw * 0.50, top: vh * 0.34, bottom: vh * 0.44, width: vw * 0.12, height: vh * 0.10, cx: vw * 0.44, cy: vh * 0.39 };
  const w2 = wordRects[2] || { left: vw * 0.52, right: vw * 0.68, top: vh * 0.34, bottom: vh * 0.44, width: vw * 0.16, height: vh * 0.10, cx: vw * 0.60, cy: vh * 0.39 };
  const w3 = wordRects[3] || { left: vw * 0.29, right: vw * 0.42, top: vh * 0.45, bottom: vh * 0.55, width: vw * 0.13, height: vh * 0.10, cx: vw * 0.35, cy: vh * 0.50 };
  const w4 = wordRects[4] || { left: vw * 0.44, right: vw * 0.70, top: vh * 0.45, bottom: vh * 0.55, width: vw * 0.26, height: vh * 0.10, cx: vw * 0.57, cy: vh * 0.50 };
  const w5 = wordRects[5] || { left: vw * 0.22, right: vw * 0.48, top: vh * 0.56, bottom: vh * 0.66, width: vw * 0.26, height: vh * 0.10, cx: vw * 0.35, cy: vh * 0.61 };
  const w6 = wordRects[6] || { left: vw * 0.50, right: vw * 0.78, top: vh * 0.56, bottom: vh * 0.66, width: vw * 0.28, height: vh * 0.10, cx: vw * 0.64, cy: vh * 0.61 };

  // ---- 3D Helix around the rocket (computed first so text curve enters tangentially from the LEFT!) ----
  const helixSamples = 112;
  const helixPts = [];

  // 2.65 turns ending at thetaEnd = +0.48*PI (front side right onto tip):
  // thetaStart = 0.48*PI - 5.30*PI = -4.82*PI ≡ -0.82*PI (left-rear of aft skirt, moving right & upward!)
  const totalTurns = 2.65;
  const thetaEnd = Math.PI * 0.48;
  const thetaStart = thetaEnd - totalTurns * Math.PI * 2;

  if (rocketGroup && webglReady) {
    rocketGroup.updateMatrixWorld(true);
    for (let i = 0; i <= helixSamples; i++) {
      const f = i / helixSamples;
      const localY = lerp(-1.54, 1.57, f);
      const theta = lerp(thetaStart, thetaEnd, f);

      // Keep radius strictly outside the exact ogive hull + safety margin across all back-crossings;
      // only collapse smoothly to r = 0 once strictly on the front face (f >= 0.915 where relZ > 0)
      const hullR = getRocketHullRadius(localY);
      const bodyClearance = lerp(0.58, 0.23, smoothstep(0.0, 0.88, f));
      const finalConverge = 1 - smoothstep(0.915, 1.0, f);
      const r = (hullR + bodyClearance) * finalConverge;

      _tmpLocal.set(Math.cos(theta) * r, localY, Math.sin(theta) * r);
      _tmpWorld.copy(_tmpLocal).applyMatrix4(rocketGroup.matrixWorld);

      _tmpAxis.set(0, localY, 0).applyMatrix4(rocketGroup.matrixWorld);
      _toCamera.copy(camera.position).sub(_tmpAxis).normalize();
      const relZ = _tmpDiff.copy(_tmpWorld).sub(_tmpAxis).dot(_toCamera);

      const sp = worldToScreen(_tmpWorld, { x: 0, y: 0 });
      helixPts.push({
        x: sp.x,
        y: sp.y,
        z: f > 0.925 ? Math.max(0.08, relZ) : relZ,
        inText: false,
        u: lerp(U_TEXT_END, U_TIP, f),
      });
    }
  } else {
    const rx = vw * 0.85;
    const ry = vh * 0.24;
    for (let i = 0; i <= helixSamples; i++) {
      const f = i / helixSamples;
      const theta = lerp(thetaStart, thetaEnd, f);
      const r = (1 - f) * 52;
      helixPts.push({
        x: rx + Math.cos(theta) * r,
        y: lerp(ry + 115, ry - 88, f),
        z: Math.sin(theta),
        inText: false,
        u: lerp(U_TEXT_END, U_TIP, f),
      });
    }
  }

  const helixEntry = helixPts[0];
  const helixNext = helixPts[3] || helixPts[1];
  const entryDx = helixNext.x - helixEntry.x;
  const entryDy = helixNext.y - helixEntry.y;
  const entryLen = Math.hypot(entryDx, entryDy) || 1;
  const approachDist = Math.min(vw, vh) * 0.08;
  const approachPt = {
    x: helixEntry.x - (entryDx / entryLen) * approachDist,
    y: helixEntry.y - (entryDy / entryLen) * approachDist,
    z: helixEntry.z < 0 ? -0.75 : 0.75,
  };

  // Safe downward bulb exit loop (always genuinely below bulbBottomPx.y even on compact portrait screens)
  const loopDropY = Math.min(vh - 10, bulbBottomPx.y + Math.max(18, vh * 0.036));

  // ---- Waypoints weaving over & under ALL 7 headline words ----
  const textWaypoints = [
    // Emerge smoothly from bulb bottom contact
    { x: bulbBottomPx.x, y: bulbBottomPx.y, z: 0.65 },
    { x: bulbBottomPx.x + vw * 0.036, y: loopDropY, z: 0.65 },
    { x: lerp(bulbBottomPx.x, w0.left, 0.56), y: lerp(loopDropY, w5.bottom, 0.52), z: -0.45 },

    // Line 1: FRONT of "We", BACK of "turn", FRONT of "ideas"
    { x: w0.cx - w0.width * 0.08, y: w0.cy + w0.height * 0.06, z: 1.0 },
    { x: w1.cx, y: w1.top + w1.height * 0.36, z: -1.0 },
    { x: w2.cx + w2.width * 0.14, y: w2.cy + w2.height * 0.04, z: 1.0 },

    // Line 2: BACK of "into", FRONT of "scalable"
    { x: w2.right + vw * 0.018, y: lerp(w2.bottom, w4.top, 0.52), z: -0.5 },
    { x: w3.cx - w3.width * 0.06, y: w3.cy + w3.height * 0.04, z: -1.0 },
    { x: w4.cx + w4.width * 0.06, y: w4.top + w4.height * 0.44, z: 1.0 },

    // Line 3: BACK of "software", FRONT of "solutions", then sweeping smoothly into the rocket's left flank!
    { x: w5.cx + w5.width * 0.08, y: w5.cy + w5.height * 0.06, z: -1.0 },
    { x: w6.cx + w6.width * 0.10, y: w6.cy + w6.height * 0.04, z: 1.0 },
    approachPt,
    { x: helixEntry.x, y: helixEntry.y, z: helixEntry.z },
  ];

  const textSamples = 156;
  const textPts = sampleArcLengthSpline(textWaypoints, textSamples, true);
  for (let i = 0; i < textPts.length; i++) {
    textPts[i].u = (i / (textPts.length - 1)) * U_TEXT_END;
  }

  // ---- Exit extension past rocket nosecone tip, sweeping cleanly off top-right screen ----
  const tipPt = helixPts[helixPts.length - 1];
  let exitDx = 0.55;
  let exitDy = -0.84;
  if (rocketGroup && webglReady) {
    _rocketTipW.copy(rocket.noseTipAnchor.position).applyMatrix4(rocketGroup.matrixWorld);
    _tmpLocal.set(0, 0.5, 0).applyMatrix4(rocketGroup.matrixWorld);
    const pTip = worldToScreen(_rocketTipW, _scrA);
    const pBelow = worldToScreen(_tmpLocal, _scrB);
    const dx = pTip.x - pBelow.x;
    const dy = pTip.y - pBelow.y;
    const len = Math.hypot(dx, dy) || 1;
    exitDx = dx / len;
    exitDy = dy / len;
  }

  const exitReach = Math.hypot(vw, vh) * 0.42;
  const exitWaypoints = [
    { x: tipPt.x, y: tipPt.y, z: 1.0 },
    { x: tipPt.x + exitDx * exitReach * 0.36 + vw * 0.015, y: tipPt.y + exitDy * exitReach * 0.36, z: 1.0 },
    { x: tipPt.x + exitDx * exitReach * 0.78 + vw * 0.055, y: tipPt.y + exitDy * exitReach * 0.78 - vh * 0.035, z: 1.0 },
    { x: Math.max(vw + 160, tipPt.x + exitDx * exitReach * 1.25), y: Math.min(-140, tipPt.y + exitDy * exitReach * 1.25), z: 1.0 },
  ];
  const exitPts = sampleArcLengthSpline(exitWaypoints, 36, false);
  for (let i = 0; i < exitPts.length; i++) {
    exitPts[i].u = lerp(U_TIP, U_EXIT, i / (exitPts.length - 1));
  }

  const unified = textPts;
  for (let i = 1; i < helixPts.length; i++) unified.push(helixPts[i]);
  for (let i = 1; i < exitPts.length; i++) unified.push(exitPts[i]);

  return { unified, tipPt };
}

// ---- Micro Light Motes & Rocket Launch Sparks ----
const motes = [];
const sparks = [];

function spawnMote(x, y, vx, vy, warm = 0) {
  if (motes.length > 80) return;
  motes.push({
    x,
    y,
    vx: vx + (Math.random() - 0.5) * 26,
    vy: vy + (Math.random() - 0.5) * 26,
    age: 0,
    life: 0.45 + Math.random() * 0.62,
    size: 0.8 + Math.random() * 1.8,
    warm,
  });
}

function spawnRocketSpark(x, y, dirX, dirY, thrust) {
  if (sparks.length > 100) return;
  const spread = (Math.random() - 0.5) * 0.55;
  const cos = Math.cos(spread);
  const sin = Math.sin(spread);
  const rx = dirX * cos - dirY * sin;
  const ry = dirX * sin + dirY * cos;
  const speed = (110 + Math.random() * 185) * (0.45 + 0.72 * thrust);
  sparks.push({
    x: x + (Math.random() - 0.5) * 7,
    y: y + (Math.random() - 0.5) * 7,
    vx: rx * speed,
    vy: ry * speed,
    age: 0,
    life: 0.25 + Math.random() * 0.42,
    size: 0.9 + Math.random() * 2.0,
    hot: Math.random(),
  });
}

function updateAndDrawParticles(bCtx, fCtx, dt) {
  if (motes.length > 0) {
    fCtx.save();
    fCtx.globalCompositeOperation = 'lighter';
    for (let i = motes.length - 1; i >= 0; i--) {
      const m = motes[i];
      m.age += dt;
      if (m.age >= m.life) {
        motes.splice(i, 1);
        continue;
      }
      m.x += m.vx * dt;
      m.y += m.vy * dt;
      m.vx *= 0.96;
      m.vy *= 0.96;
      const p = 1 - m.age / m.life;
      const alpha = p * p * 0.82;
      fCtx.fillStyle =
        m.warm > 0.4
          ? `rgba(255, 240, 205, ${alpha})`
          : `rgba(235, 246, 255, ${alpha})`;
      fCtx.beginPath();
      fCtx.arc(m.x, m.y, m.size * (0.5 + 0.5 * p), 0, Math.PI * 2);
      fCtx.fill();
    }
    fCtx.restore();
  }

  if (sparks.length > 0) {
    bCtx.save();
    bCtx.globalCompositeOperation = 'lighter';
    for (let i = sparks.length - 1; i >= 0; i--) {
      const s = sparks[i];
      s.age += dt;
      if (s.age >= s.life) {
        sparks.splice(i, 1);
        continue;
      }
      const prevX = s.x;
      const prevY = s.y;
      s.x += s.vx * dt;
      s.y += s.vy * dt;
      s.vx *= 0.94;
      s.vy *= 0.94;
      const p = 1 - s.age / s.life;
      const alpha = p * p * 0.88;
      bCtx.strokeStyle =
        s.hot > 0.55
          ? `rgba(255, 248, 232, ${alpha})`
          : `rgba(255, 196, 118, ${alpha})`;
      bCtx.lineWidth = s.size * p;
      bCtx.lineCap = 'round';
      bCtx.beginPath();
      bCtx.moveTo(prevX, prevY);
      bCtx.lineTo(s.x, s.y);
      bCtx.stroke();
    }
    bCtx.restore();
  }
}

// ---- Batched Tapered Polygon Ribbon Renderer (Zero cap beading, ~18 draw calls/frame) ----
/**
 * Builds and fills one smooth tapered polygon ribbon along `pts` using per-vertex half-widths.
 * Eliminates round-cap overlap beading under additive blending and reduces draw calls by ~50x.
 */
function fillTaperedRibbon(ctx, pts, halfWidths, fillStyle, compositeOp = 'lighter') {
  const n = pts.length;
  if (n < 2) return;

  const leftX = new Float32Array(n);
  const leftY = new Float32Array(n);
  const rightX = new Float32Array(n);
  const rightY = new Float32Array(n);

  for (let i = 0; i < n; i++) {
    const prev = pts[Math.max(0, i - 1)];
    const next = pts[Math.min(n - 1, i + 1)];
    let tx = next.x - prev.x;
    let ty = next.y - prev.y;
    const len = Math.hypot(tx, ty) || 1;
    tx /= len;
    ty /= len;
    const nx = -ty;
    const ny = tx;
    const hw = halfWidths[i];
    leftX[i] = pts[i].x + nx * hw;
    leftY[i] = pts[i].y + ny * hw;
    rightX[i] = pts[i].x - nx * hw;
    rightY[i] = pts[i].y - ny * hw;
  }

  ctx.save();
  ctx.globalCompositeOperation = compositeOp;
  ctx.fillStyle = fillStyle;
  ctx.beginPath();
  ctx.moveTo(leftX[0], leftY[0]);
  for (let i = 1; i < n; i++) {
    ctx.lineTo(leftX[i], leftY[i]);
  }
  for (let i = n - 1; i >= 0; i--) {
    ctx.lineTo(rightX[i], rightY[i]);
  }
  ctx.closePath();
  ctx.fill();
  ctx.restore();
}

function renderLightStream(pts, tailU, headU, baseWidth, tipGlint) {
  backCtx.setTransform(dpr, 0, 0, dpr, 0, 0);
  frontCtx.setTransform(dpr, 0, 0, dpr, 0, 0);
  backCtx.clearRect(0, 0, vw, vh);
  frontCtx.clearRect(0, 0, vw, vh);

  if (headU - tailU <= 0.0015) return null;

  // Slice visible active points with smoothly interpolated endpoints
  const visible = [];
  for (let i = 0; i < pts.length - 1; i++) {
    const a = pts[i];
    const b = pts[i + 1];
    if (b.u < tailU || a.u > headU) continue;

    if (a.u < tailU && b.u >= tailU) {
      const f = (tailU - a.u) / (b.u - a.u || 1);
      visible.push({
        x: lerp(a.x, b.x, f),
        y: lerp(a.y, b.y, f),
        z: lerp(a.z, b.z, f),
        u: tailU,
        inText: a.inText || b.inText,
      });
    }
    if (a.u >= tailU && a.u <= headU) {
      visible.push(a);
    }
    if (a.u <= headU && b.u > headU) {
      const f = (headU - a.u) / (b.u - a.u || 1);
      visible.push({
        x: lerp(a.x, b.x, f),
        y: lerp(a.y, b.y, f),
        z: lerp(a.z, b.z, f),
        u: headU,
        inText: a.inText || b.inText,
      });
    }
  }
  if (visible.length < 2) return null;

  const span = Math.max(0.001, headU - tailU);
  // Smooth blend when tail detaches from bulb (eliminates width snap at tailU = 0.002)
  const tailDetachBlend = smoothstep(0.0, 0.045, tailU);

  const computeHalfWidth = (pt) => {
    const norm = (pt.u - tailU) / span;
    const tailTaper = lerp(1.0, smoothstep(0.0, 0.16, norm), tailDetachBlend);
    const headTaper = headU < U_EXIT - 0.01 ? 0.36 + 0.64 * (1 - smoothstep(0.84, 1.0, norm)) : 1.0;
    const rocketSlim = pt.u > U_TEXT_END ? lerp(1.0, 0.72, smoothstep(U_TEXT_END, U_TIP, pt.u)) : 1.0;
    return baseWidth * 0.5 * tailTaper * headTaper * rocketSlim;
  };

  // Partition into contiguous front / back runs with exact z=0 crossing interpolation
  const runs = [];
  let currentFront = visible[0].z >= 0;
  let run = [visible[0]];

  for (let i = 1; i < visible.length; i++) {
    const pt = visible[i];
    const isFront = pt.z >= 0;
    if (isFront !== currentFront) {
      const prev = visible[i - 1];
      const f = Math.abs(prev.z) / (Math.abs(prev.z) + Math.abs(pt.z) || 1);
      const mid = {
        x: lerp(prev.x, pt.x, f),
        y: lerp(prev.y, pt.y, f),
        z: 0,
        u: lerp(prev.u, pt.u, f),
        inText: prev.inText || pt.inText,
      };
      run.push(mid);
      runs.push({ isFront: currentFront, pts: run });
      currentFront = isFront;
      run = [mid, pt];
    } else {
      run.push(pt);
    }
  }
  if (run.length >= 2) {
    runs.push({ isFront: currentFront, pts: run });
  }

  // Pass 1: Subtle dark depth-separation shadow ONLY where front runs actually cross inside headlineRect
  for (const r of runs) {
    if (!r.isFront) continue;
    let sub = [];
    const flushSub = () => {
      if (sub.length < 2) {
        sub = [];
        return;
      }
      const hws = new Float32Array(sub.length);
      for (let i = 0; i < sub.length; i++) {
        const depthFade = clamp(sub[i].z * 1.4, 0, 1);
        hws[i] = computeHalfWidth(sub[i]) * 3.9 * depthFade;
      }
      fillTaperedRibbon(frontCtx, sub, hws, 'rgba(0, 0, 0, 0.52)', 'source-over');
      sub = [];
    };
    for (let i = 0; i < r.pts.length; i++) {
      if (r.pts[i].inText) {
        sub.push(r.pts[i]);
      } else {
        flushSub();
      }
    }
    flushSub();
  }

  // Pass 2: Volumetric 3-pass additive luminous light ribbon (batched polygon fills!)
  const glowPasses = [
    { mult: 6.2, style: 'rgba(205, 232, 255, 0.13)' },
    { mult: 2.7, style: 'rgba(235, 246, 255, 0.36)' },
    { mult: 1.0, style: 'rgba(255, 255, 255, 0.98)' },
  ];

  for (const r of runs) {
    const ctx = r.isFront ? frontCtx : backCtx;
    const baseHws = new Float32Array(r.pts.length);
    for (let i = 0; i < r.pts.length; i++) {
      baseHws[i] = computeHalfWidth(r.pts[i]);
    }
    const scaledHws = new Float32Array(r.pts.length);
    for (const pass of glowPasses) {
      for (let i = 0; i < r.pts.length; i++) {
        scaledHws[i] = baseHws[i] * pass.mult;
      }
      fillTaperedRibbon(ctx, r.pts, scaledHws, pass.style, 'lighter');
    }

    // Subtle warm incandescent gold-white bloom right at the bulb origin (u < 0.11)
    if (r.pts[0].u < 0.11) {
      const warmSub = [];
      const warmHws = [];
      for (let i = 0; i < r.pts.length; i++) {
        const wFactor = 1 - smoothstep(0.0, 0.11, r.pts[i].u);
        if (wFactor > 0.01) {
          warmSub.push(r.pts[i]);
          warmHws.push(baseHws[i] * 5.2 * wFactor);
        }
      }
      if (warmSub.length >= 2) {
        fillTaperedRibbon(ctx, warmSub, warmHws, 'rgba(255, 224, 158, 0.24)', 'lighter');
      }
    }
  }

  // Pass 3: Luminous leading comet head flare & nose-tip starlight glint
  const headPt = visible[visible.length - 1];
  const headOnScreen = headPt.x > -40 && headPt.x < vw + 40 && headPt.y > -40 && headPt.y < vh + 40;
  if (headOnScreen) {
    const headCtx = headPt.z >= 0 ? frontCtx : backCtx;
    const headIntensity = clamp((headU - tailU) * 14, 0, 1);
    drawStarGlint(headCtx, headPt.x, headPt.y, 17 + tipGlint * 14, 0.86 * headIntensity, tipGlint);
  }

  return headPt;
}

function drawStarGlint(ctx, x, y, radius, opacity, starBoost = 0) {
  if (opacity <= 0.01) return;
  ctx.save();
  ctx.globalCompositeOperation = 'lighter';

  const grad = ctx.createRadialGradient(x, y, 0, x, y, radius);
  grad.addColorStop(0.0, `rgba(255, 255, 255, ${opacity})`);
  grad.addColorStop(0.24, `rgba(235, 246, 255, ${opacity * 0.72})`);
  grad.addColorStop(0.6, `rgba(200, 228, 255, ${opacity * 0.18})`);
  grad.addColorStop(1.0, 'rgba(200, 228, 255, 0)');
  ctx.fillStyle = grad;
  ctx.beginPath();
  ctx.arc(x, y, radius, 0, Math.PI * 2);
  ctx.fill();

  if (starBoost > 0.05) {
    const arm = radius * (1.15 + starBoost * 0.9);
    const sAlpha = opacity * starBoost * 0.92;
    for (const angle of [0, Math.PI / 2, Math.PI / 4, -Math.PI / 4]) {
      const len = angle === 0 || angle === Math.PI / 2 ? arm : arm * 0.45;
      const g = ctx.createLinearGradient(
        x - Math.cos(angle) * len,
        y - Math.sin(angle) * len,
        x + Math.cos(angle) * len,
        y + Math.sin(angle) * len
      );
      g.addColorStop(0, 'rgba(255,255,255,0)');
      g.addColorStop(0.5, `rgba(255,255,255,${sAlpha})`);
      g.addColorStop(1, 'rgba(255,255,255,0)');
      ctx.strokeStyle = g;
      ctx.lineWidth = angle === 0 || angle === Math.PI / 2 ? 1.6 : 1.0;
      ctx.beginPath();
      ctx.moveTo(x - Math.cos(angle) * len, y - Math.sin(angle) * len);
      ctx.lineTo(x + Math.cos(angle) * len, y + Math.sin(angle) * len);
      ctx.stroke();
    }
  }

  ctx.restore();
}

/**
 * Clean minimal 2D fallback visuals for bulb & rocket glow when WebGL is unavailable.
 */
function drawNoWebGLFallback(bulbPx, bulbPower, rocketPx, rocketReveal) {
  backCtx.save();
  backCtx.globalCompositeOperation = 'lighter';
  if (bulbPower > 0.01) {
    const g = backCtx.createRadialGradient(bulbPx.x, bulbPx.y - 34, 2, bulbPx.x, bulbPx.y - 34, 68);
    g.addColorStop(0, `rgba(255, 248, 220, ${0.95 * bulbPower})`);
    g.addColorStop(0.35, `rgba(255, 200, 110, ${0.42 * bulbPower})`);
    g.addColorStop(1, 'rgba(255, 160, 60, 0)');
    backCtx.fillStyle = g;
    backCtx.beginPath();
    backCtx.arc(bulbPx.x, bulbPx.y - 34, 68, 0, Math.PI * 2);
    backCtx.fill();
  }
  if (rocketReveal > 0.01) {
    drawStarGlint(backCtx, rocketPx.x, rocketPx.y, 44, 0.85 * rocketReveal, 0.7);
  }
  backCtx.restore();
}

// ---- Main Animation State & Loop ----
const prefersReducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
let isStaticReducedMode = prefersReducedMotion;
let elapsed = isStaticReducedMode ? TIMELINE.replayShowAt : 0;
let lastFrameTime = performance.now();
let rafId = 0;
let replayShown = false;
let wordsSettled = false;
let canvasesCleared = false;
let lastHeadPt = null;

function setWordsAnimating(active) {
  for (const el of wordInnerEls) {
    el.classList.toggle('animating', active);
  }
}

function resetAnimation() {
  isStaticReducedMode = false;
  elapsed = 0;
  replayShown = false;
  wordsSettled = false;
  canvasesCleared = false;
  lastHeadPt = null;
  motes.length = 0;
  sparks.length = 0;
  replayBtn.classList.remove('visible');
  setWordsAnimating(true);
  for (const el of wordInnerEls) {
    el.style.opacity = '0';
    el.style.transform = 'translate3d(0, 26px, 0) scale(0.965)';
    el.style.filter = 'blur(11px)';
    el.style.setProperty('--word-glow', '0');
  }
  lastFrameTime = performance.now();
  if (!rafId) {
    rafId = requestAnimationFrame(step);
  }
}

function updateWords(t, headPt, streamActive) {
  if (wordsSettled && !streamActive) return;

  let allDone = true;
  let anyGlow = false;

  for (let i = 0; i < wordInnerEls.length; i++) {
    const el = wordInnerEls[i];
    const start = WORD_STARTS[i];
    const p = clamp((t - start) / WORD_DURATION, 0, 1);
    if (p < 1) allDone = false;

    const eased = easeOutQuart(p);
    const opacity = easeOutCubic(p);
    const y = (1 - eased) * 26;
    const scale = 0.965 + 0.035 * eased;
    const blur = (1 - eased) * 11;

    el.style.opacity = opacity.toFixed(4);
    el.style.transform = p >= 1 ? 'none' : `translate3d(0, ${y.toFixed(2)}px, 0) scale(${scale.toFixed(4)})`;
    el.style.filter = blur < 0.08 ? 'none' : `blur(${blur.toFixed(2)}px)`;

    let glow = 0;
    if (streamActive && headPt && wordRects[i] && p > 0.12) {
      const r = wordRects[i];
      const dist = Math.hypot(headPt.x - r.cx, headPt.y - r.cy);
      const radius = Math.max(r.width * 0.95, 160);
      glow = Math.max(0, 1 - dist / radius) * 0.85 * opacity;
      if (glow > 0.005) anyGlow = true;
    }
    el.style.setProperty('--word-glow', glow.toFixed(3));
  }

  if (allDone && !streamActive && !anyGlow) {
    wordsSettled = true;
    setWordsAnimating(false);
  }
}

function renderFrame(dt) {
  const t = elapsed;
  const motionScale = isStaticReducedMode ? 0 : 1;
  const cfg = getResponsiveConfig();

  // ---- 1. Light Bulb State (Bottom-Left Corner) ----
  const bulbReveal = smoothstep(TIMELINE.bulbRevealStart, TIMELINE.bulbRevealEnd, t);
  const bulbPowerRaw = smoothstep(TIMELINE.bulbIgniteStart, TIMELINE.bulbIgniteEnd, t);
  const igniteSurge =
    Math.exp(-Math.pow((t - (TIMELINE.bulbIgniteStart + 0.44)) * 4.5, 2)) * 0.16 * motionScale;
  const bulbPower = clamp(bulbPowerRaw + igniteSurge * bulbReveal, 0, 1);

  // ---- 2. Single Continuous Smooth Stream Progress (0 .. 1) ----
  let headU = 0;
  let tailU = 0;

  if (t >= TIMELINE.streamStart) {
    if (t < TIMELINE.streamReachTip) {
      // One smooth continuous curve across text + rocket helix -> zero stall/lurch at rocket entry!
      const p = (t - TIMELINE.streamStart) / (TIMELINE.streamReachTip - TIMELINE.streamStart);
      headU = easeInOutSine(p) * U_TIP;
    } else if (t < TIMELINE.streamHoldEnd) {
      headU = U_TIP;
    } else {
      const pHead = clamp((t - TIMELINE.streamHoldEnd) / 0.85, 0, 1);
      headU = lerp(U_TIP, U_EXIT, easeInCubic(pHead));
    }

    if (t >= TIMELINE.streamHoldEnd) {
      const pTail = clamp(
        (t - TIMELINE.streamHoldEnd) / (TIMELINE.streamExitEnd - TIMELINE.streamHoldEnd),
        0,
        1
      );
      tailU = easeInOutCubic(pTail) * U_EXIT;
    }
  }

  const streamEmittingFromBulb =
    t >= TIMELINE.streamStart && tailU < 0.08
      ? smoothstep(TIMELINE.streamStart, TIMELINE.streamStart + 0.18, t) * (1 - smoothstep(0.0, 0.08, tailU))
      : 0;

  // ---- 3. Rocket Trajectory & Flight State (Starts lower-right -> stays top-right) ----
  const rocketReveal = smoothstep(TIMELINE.rocketRevealStart, TIMELINE.rocketRevealEnd, t);
  const launchP = clamp(
    (t - TIMELINE.rocketLaunchStart) / (TIMELINE.rocketLaunchEnd - TIMELINE.rocketLaunchStart),
    0,
    1
  );
  const flightT = easeInOutCubic(launchP);

  const p0x = cfg.rocketStart.nx;
  const p0y = cfg.rocketStart.ny;
  const p1x = cfg.rocketStart.nx + 0.055;
  const p1y = lerp(cfg.rocketStart.ny, cfg.rocketEnd.ny, 0.35);
  const p2x = cfg.rocketEnd.nx + 0.014;
  const p2y = lerp(cfg.rocketStart.ny, cfg.rocketEnd.ny, 0.78);
  const p3x = cfg.rocketEnd.nx;
  const p3y = cfg.rocketEnd.ny;

  const inv = 1 - flightT;
  const rocketNx =
    inv * inv * inv * p0x +
    3 * inv * inv * flightT * p1x +
    3 * inv * flightT * flightT * p2x +
    flightT * flightT * flightT * p3x;
  const rocketNy =
    inv * inv * inv * p0y +
    3 * inv * inv * flightT * p1y +
    3 * inv * flightT * flightT * p2y +
    flightT * flightT * flightT * p3y;

  const hoverAmount = smoothstep(0.85, 1.0, launchP) * motionScale;
  const hoverDy = Math.sin(t * 2.15) * 0.0045 * hoverAmount;
  const hoverTilt = Math.sin(t * 1.45) * 0.025 * hoverAmount;

  const rocketTiltZ = lerp(-0.18, -0.40, easeOutCubic(launchP)) + hoverTilt;
  const launchThrust =
    rocketReveal *
    (lerp(1.18, 0.44, smoothstep(0.68, 1.0, launchP)) +
      Math.sin(t * 19.0) * 0.04 * (1 - 0.5 * hoverAmount) * motionScale);

  // ---- 4. Update 3D Scene (Bulb + Rocket) ----
  _scrBulbBottom.x = vw * cfg.bulbPos.nx;
  _scrBulbBottom.y = vh * (cfg.bulbPos.ny + 0.095);
  _scrRocketCenter.x = vw * rocketNx;
  _scrRocketCenter.y = vh * (rocketNy + hoverDy);

  if (webglReady && bulb && rocket) {
    screenToWorld(cfg.bulbPos.nx, cfg.bulbPos.ny, 0, _bulbWorldPos);
    bulb.group.position.copy(_bulbWorldPos);
    bulb.group.position.y += Math.sin(t * 1.25) * 0.045 * bulbReveal * motionScale;
    bulb.group.scale.setScalar(cfg.bulbScale * (0.94 + 0.06 * easeOutCubic(bulbReveal)));
    bulb.group.rotation.set(
      0.08 + Math.sin(t * 0.9) * 0.025 * motionScale,
      0.30 + Math.sin(t * 0.65) * 0.07 * motionScale,
      -0.23 + Math.cos(t * 0.8) * 0.015 * motionScale
    );
    bulb.setState({
      reveal: bulbReveal,
      power: bulbPower,
      streamEmit: streamEmittingFromBulb,
      time: t,
      motionScale,
    });
    bulb.group.updateMatrixWorld(true);

    bulb.bottomAnchor.getWorldPosition(_bulbBottomW);
    worldToScreen(_bulbBottomW, _scrBulbBottom);

    bulb.filamentCenterAnchor.getWorldPosition(_bulbFilW);
    worldToScreen(_bulbFilW, _scrBulbFil);

    screenToWorld(rocketNx, rocketNy + hoverDy, 0, _rocketWorldPos);
    rocket.group.position.copy(_rocketWorldPos);
    const scaleAnim = lerp(0.84, 1.0, easeOutCubic(launchP)) * (0.88 + 0.12 * rocketReveal);
    rocket.group.scale.setScalar(cfg.rocketScale * scaleAnim);
    rocket.group.rotation.set(
      0.10,
      -0.36 + Math.sin(t * 0.95) * 0.06 * motionScale,
      rocketTiltZ
    );
    rocket.setState({
      reveal: rocketReveal,
      thrust: launchThrust,
      time: t,
      motionScale,
    });
    rocket.group.updateMatrixWorld(true);

    const streamNearRocket =
      smoothstep(U_TEXT_END - 0.04, U_TEXT_END + 0.08, headU) *
      (1 - smoothstep(U_TIP, U_EXIT, tailU));
    rocketRevealLight.position.set(
      _rocketWorldPos.x - 1.2,
      _rocketWorldPos.y + 0.4,
      _rocketWorldPos.z + 2.8
    );
    rocketRevealLight.intensity = rocketReveal * 3.8 + streamNearRocket * 5.2;

    worldToScreen(_rocketWorldPos, _scrRocketCenter);

    if (!isStaticReducedMode && rocketReveal > 0.3 && launchP < 0.96) {
      rocket.nozzleAnchor.getWorldPosition(_rocketNozzleW);
      worldToScreen(_rocketNozzleW, _scrNozzle);
      const dx = _scrNozzle.x - _scrRocketCenter.x;
      const dy = _scrNozzle.y - _scrRocketCenter.y;
      const len = Math.hypot(dx, dy) || 1;
      if (Math.random() < 0.72) {
        spawnRocketSpark(_scrNozzle.x, _scrNozzle.y, dx / len, dy / len, launchThrust);
      }
    }

    renderer.render(scene, camera);
  } else {
    _scrBulbFil.x = _scrBulbBottom.x;
    _scrBulbFil.y = _scrBulbBottom.y - 40;
  }

  // Update ambient glow CSS vars while animating (avoid full-screen gradient churn after settle)
  if (!wordsSettled || t <= TIMELINE.replayShowAt + 0.25 || isStaticReducedMode) {
    ambientGlowEl.style.setProperty('--bulb-x', `${_scrBulbFil.x.toFixed(1)}px`);
    ambientGlowEl.style.setProperty('--bulb-y', `${_scrBulbFil.y.toFixed(1)}px`);
    ambientGlowEl.style.setProperty('--bulb-glow', (bulbPower * bulbReveal).toFixed(3));
    ambientGlowEl.style.setProperty('--rocket-x', `${_scrRocketCenter.x.toFixed(1)}px`);
    ambientGlowEl.style.setProperty('--rocket-y', `${_scrRocketCenter.y.toFixed(1)}px`);
    ambientGlowEl.style.setProperty(
      '--rocket-glow',
      (rocketReveal * (0.48 + 0.52 * launchThrust)).toFixed(3)
    );
  }

  // ---- 5. Build & Render Unified Intertwined White Light Stream ----
  const streamActive = headU - tailU > 0.0015;
  const hasParticles = motes.length > 0 || sparks.length > 0;
  let headPt = null;

  if (streamActive || hasParticles || !webglReady) {
    canvasesCleared = false;
    if (streamActive) {
      const { unified } = buildUnifiedStreamPoints(_scrBulbBottom, rocket ? rocket.group : null);
      const tipArrival = smoothstep(U_TIP - 0.035, U_TIP, headU);
      const tipDeparture = 1 - smoothstep(U_TIP - 0.04, U_TIP + 0.10, tailU);
      const tipGlint =
        tipArrival *
        tipDeparture *
        (headU <= U_TIP + 0.01 ? 1.0 : 1 - smoothstep(U_TIP, U_TIP + 0.08, headU));

      headPt = renderLightStream(unified, tailU, headU, cfg.streamWidth, tipGlint);

      if (!isStaticReducedMode && headPt && lastHeadPt && headU < U_EXIT - 0.01) {
        const moveDist = Math.hypot(headPt.x - lastHeadPt.x, headPt.y - lastHeadPt.y);
        if (moveDist > 2.5 && dt > 0 && Math.random() < 0.55) {
          const vx = ((headPt.x - lastHeadPt.x) / dt) * 0.08;
          const vy = ((headPt.y - lastHeadPt.y) / dt) * 0.08;
          spawnMote(headPt.x, headPt.y, vx, vy, headU < 0.12 ? 1 : 0);
        }
      }
      lastHeadPt = headPt;
    } else {
      backCtx.setTransform(dpr, 0, 0, dpr, 0, 0);
      frontCtx.setTransform(dpr, 0, 0, dpr, 0, 0);
      backCtx.clearRect(0, 0, vw, vh);
      frontCtx.clearRect(0, 0, vw, vh);
      lastHeadPt = null;
    }

    if (!webglReady) {
      drawNoWebGLFallback(_scrBulbBottom, bulbPower * bulbReveal, _scrRocketCenter, rocketReveal);
    }

    if (hasParticles) {
      backCtx.setTransform(dpr, 0, 0, dpr, 0, 0);
      frontCtx.setTransform(dpr, 0, 0, dpr, 0, 0);
      updateAndDrawParticles(backCtx, frontCtx, dt);
    }
  } else if (!canvasesCleared) {
    backCtx.setTransform(dpr, 0, 0, dpr, 0, 0);
    frontCtx.setTransform(dpr, 0, 0, dpr, 0, 0);
    backCtx.clearRect(0, 0, vw, vh);
    frontCtx.clearRect(0, 0, vw, vh);
    canvasesCleared = true;
    lastHeadPt = null;
  }

  // ---- 6. Smooth Word-by-Word Typography Animation ----
  updateWords(t, headPt, streamActive);

  // ---- 7. Whisper-Subtle Replay Control Once Settled ----
  if (!replayShown && t >= TIMELINE.replayShowAt) {
    replayShown = true;
    replayBtn.classList.add('visible');
  }
}

function step(now) {
  if (isStaticReducedMode) {
    rafId = 0;
    return;
  }
  rafId = requestAnimationFrame(step);

  const rawDt = (now - lastFrameTime) / 1000;
  lastFrameTime = now;
  const dt = clamp(rawDt, 0.001, 0.05);
  elapsed += dt;
  renderFrame(dt);
}

// ---- Boot ----
initWebGL();
resize();
if (!isStaticReducedMode) {
  setWordsAnimating(true);
}

let resizeRaf = 0;
window.addEventListener('resize', () => {
  cancelAnimationFrame(resizeRaf);
  resizeRaf = requestAnimationFrame(resize);
});

replayBtn.addEventListener('click', () => {
  resetAnimation();
});

window.addEventListener('keydown', (e) => {
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  if (e.key === 'r' || e.key === 'R' || e.key === ' ') {
    if (e.key === ' ') e.preventDefault();
    resetAnimation();
  }
});

const fontWait = document.fonts
  ? Promise.race([document.fonts.ready, new Promise((r) => setTimeout(r, 450))])
  : Promise.resolve();

fontWait.then(() => {
  measureLayout();
  if (document.fonts && document.fonts.addEventListener) {
    document.fonts.addEventListener('loadingdone', () => {
      measureLayout();
      if (isStaticReducedMode) renderFrame(0);
    });
  }
  if (isStaticReducedMode) {
    renderFrame(0);
  } else {
    lastFrameTime = performance.now();
    rafId = requestAnimationFrame(step);
  }
});
