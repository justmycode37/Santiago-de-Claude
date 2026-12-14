// A picture drawn in sand, in the style of the bulb and the rocket: an image is read once as fine grains,
// one for nearly every pixel it is shown at, each in the exact colour beneath it. The grains gather when
// the picture scrolls into view, shed a little loose sand downwind and are stirred by quick strokes of
// the cursor. A part of the picture may be live: redrawn every frame and shown through its grains.
// One small WebGL canvas per picture, drawn only while visible.

const VERT = `
attribute vec2 aPos;
attribute vec3 aCol;
attribute vec4 aSeed;
attribute float aA;
uniform vec2 uRes;
uniform float uSide, uAsp, uTime, uGather, uDpr, uK, uSize, uLive;
uniform vec4 uG[4];
uniform vec2 uGf[4];
varying vec3 vC;
varying float vA;
void main() {
  vec2 home = (uRes - vec2(uSide, uSide * uAsp)) * 0.5 + aPos * uSide;
  vec2 p = home;
  float a = aA;
  float size = uSize;
  if (aSeed.x > 3.5) size = uSize * uLive; // a live grain: coarser than the picture's own
  else if (aSeed.x > 1.5) {
    // Loose sand: lifted off the picture and carried downwind, fading, again and again.
    float period = 2.6 + 2.4 * aSeed.y;
    float u = fract(uTime / period + aSeed.z);
    p += vec2(0.92, -0.39) * pow(u, 1.4) * (10.0 + 50.0 * aSeed.w) * uK;
    p += vec2(0.39, 0.92) * (aSeed.y - 0.5) * (2.0 + 20.0 * u) * uK;
    a *= 0.7 * smoothstep(0.0, 0.06, u) * pow(1.0 - u, 1.6);
    size = max(1.0, uSize * 0.8);
  }
  // Gathering: each grain comes in from upwind in its own time.
  float g = smoothstep(aSeed.z * 0.55, aSeed.z * 0.55 + 0.45, uGather);
  float ang = aSeed.w * 6.2832;
  vec2 from = home + vec2(cos(ang), sin(ang)) * (30.0 + 160.0 * aSeed.y) * uK + vec2(-0.92, 0.39) * 140.0 * uK * fract(aSeed.x);
  p = mix(from, p, 1.0 - pow(1.0 - g, 3.0));
  a *= g;
  for (int i = 0; i < 4; i++) {
    vec2 d = p - uG[i].xy;
    float f = uGf[i].x * exp(-dot(d, d) * uGf[i].y) * (0.45 + 1.1 * aSeed.w);
    float s = (aSeed.w - 0.5) * 0.9;
    p += (uG[i].zw + vec2(-uG[i].w, uG[i].z) * s) * f;
  }
  vC = aCol;
  vA = a;
  // A grain that shows nothing (a live one, mostly) is not drawn at all.
  gl_Position = a < 0.004 ? vec4(2.0, 2.0, 2.0, 1.0) : vec4(p.x / uRes.x * 2.0 - 1.0, 1.0 - p.y / uRes.y * 2.0, 0.0, 1.0);
  gl_PointSize = max(1.0, size * uDpr);
}`;

// Grains lie over one another like paint, not light: a colour stays the colour it is, however many overlap.
const FRAG = `
precision mediump float;
varying vec3 vC;
varying float vA;
void main() {
  vec2 q = gl_PointCoord - 0.5;
  float a = (1.0 - smoothstep(0.3, 1.0, dot(q, q) * 4.0)) * vA;
  gl_FragColor = vec4(vC * a, a);
}`;

function hash(n) {
  let x = Math.imul(n ^ 0x9e3779b9, 0x85ebca6b);
  x ^= x >>> 13; x = Math.imul(x, 0xc2b2ae35); x ^= x >>> 16;
  return (x >>> 0) / 4294967296;
}

const INK = [255, 246, 230]; // dark type on a light page becomes this light on the black one

/**
 * Reads a picture as a grid of `cols` grains across, each in the colour beneath it. `key` says how:
 *  - 'photo': every pixel is a grain (black ones are left out: the page is black).
 *  - 'page': a screenshot of a light page. The page itself is left out; panels of colour keep their colour,
 *    with whatever is written on them; type on the bare page turns light.
 *  - 'ink': one-colour artwork on a light ground: grains of `ink` where there is artwork.
 */
function sample(img, cols, key, ink) {
  const rows = Math.max(1, Math.round(cols * img.naturalHeight / img.naturalWidth)), N = cols * rows;
  const c = document.createElement('canvas');
  c.width = cols; c.height = rows;
  const ctx = c.getContext('2d', { willReadFrequently: true });
  ctx.imageSmoothingQuality = 'high';
  ctx.drawImage(img, 0, 0, cols, rows);
  const px = ctx.getImageData(0, 0, cols, rows).data;
  const A = new Float32Array(N), C = new Uint8ClampedArray(N * 3);
  const lum = (o) => (px[o] * 0.3 + px[o + 1] * 0.59 + px[o + 2] * 0.11) / 255;
  if (key === 'photo') {
    for (let i = 0; i < N; i++) {
      const o = i * 4;
      // The photo has no frame: towards its edge it thins out into loose grains.
      const x = i % cols, y = (i - x) / cols, e = Math.min(x, cols - 1 - x, y, rows - 1 - y) / (cols * 0.035);
      A[i] = lum(o) < 0.035 || hash(i * 3 + 9) > e * e ? 0 : 1;
      C[i * 3] = px[o]; C[i * 3 + 1] = px[o + 1]; C[i * 3 + 2] = px[o + 2];
    }
  } else {
    const go = (2 * cols + 2) * 4, g = [px[go], px[go + 1], px[go + 2]], gl = Math.max(0.01, (g[0] * 0.3 + g[1] * 0.59 + g[2] * 0.11) / 255);
    const dark = (o) => Math.max(0, (gl - lum(o)) / gl);
    if (key === 'ink') {
      for (let i = 0; i < N; i++) {
        A[i] = Math.min(1, dark(i * 4) * 2.4);
        C[i * 3] = ink[0]; C[i * 3 + 1] = ink[1]; C[i * 3 + 2] = ink[2];
      }
    } else {
      // A panel: an even stretch of some colour other than the page's. Counted over a window, it tells
      // type on a panel (kept dark, as written) from type on the bare page (turned light).
      const off = (o) => Math.abs(px[o] - g[0]) + Math.abs(px[o + 1] - g[1]) + Math.abs(px[o + 2] - g[2]);
      const near = (o, p) => Math.abs(px[o] - px[p]) + Math.abs(px[o + 1] - px[p + 1]) + Math.abs(px[o + 2] - px[p + 2]);
      const panel = new Uint8Array(N), sum = new Int32Array((cols + 1) * (rows + 1));
      for (let y = 0; y < rows; y++) {
        for (let x = 0; x < cols; x++) {
          const i = y * cols + x, o = i * 4;
          const x0 = Math.max(0, x - 2), x1 = Math.min(cols - 1, x + 2), y0 = Math.max(0, y - 2), y1 = Math.min(rows - 1, y + 2);
          const flat = near(o, (y * cols + x0) * 4) + near(o, (y * cols + x1) * 4) + near(o, (y0 * cols + x) * 4) + near(o, (y1 * cols + x) * 4) < 26;
          panel[i] = flat && off(o) > 14 && lum(o) > 0.5 ? 1 : 0;
          sum[(y + 1) * (cols + 1) + x + 1] = panel[i] + sum[y * (cols + 1) + x + 1] + sum[(y + 1) * (cols + 1) + x] - sum[y * (cols + 1) + x];
        }
      }
      const R = Math.max(3, Math.round(cols * 0.013));
      for (let y = 0; y < rows; y++) {
        for (let x = 0; x < cols; x++) {
          const i = y * cols + x, o = i * 4;
          const x0 = Math.max(0, x - R), x1 = Math.min(cols, x + R + 1), y0 = Math.max(0, y - R), y1 = Math.min(rows, y + R + 1);
          const on = (sum[y1 * (cols + 1) + x1] - sum[y0 * (cols + 1) + x1] - sum[y1 * (cols + 1) + x0] + sum[y0 * (cols + 1) + x0]) / ((x1 - x0) * (y1 - y0));
          const chroma = Math.max(px[o], px[o + 1], px[o + 2]) - Math.min(px[o], px[o + 1], px[o + 2]);
          if (panel[i] || on > 0.42 || (chroma > 18 && off(o) > 14)) {
            A[i] = 1;
            C[i * 3] = px[o]; C[i * 3 + 1] = px[o + 1]; C[i * 3 + 2] = px[o + 2];
          } else {
            const d = dark(o);
            A[i] = d < 0.07 ? 0 : Math.min(1, d * 1.3);
            C[i * 3] = INK[0]; C[i * 3 + 1] = INK[1]; C[i * 3 + 2] = INK[2];
          }
        }
      }
    }
  }
  return { cols, rows, A, C };
}

const LIVE_MOST = 300; // grains across a live square: every one is rewritten each frame

/** Turns grids of grains into the buffers the shader reads. `live` adds a square of grains whose
 *  strength is set every frame (see `sandPicture`). */
function build(grid, live, ink) {
  const { cols, rows, A, C } = grid;
  let most = 0, side = 0;
  for (let i = 0; i < A.length; i++) if (A[i] >= 0.04) most += 2;
  if (live) {
    side = Math.max(8, Math.min(LIVE_MOST, Math.round(2 * live.box[2] * cols)));
    most += side * side;
  }
  const pos = new Float32Array(most * 2), col = new Float32Array(most * 3), seed = new Float32Array(most * 4), alpha = new Float32Array(most);
  let n = 0;
  const put = (gx, gy, r, g, b, a, kind) => {
    // No two grains are quite the same shade: that is what makes it sand and not a print.
    const k = (0.9 + 0.1 * hash(n * 7 + 5)) / 255;
    pos[n * 2] = gx; pos[n * 2 + 1] = gy;
    col[n * 3] = r * k; col[n * 3 + 1] = g * k; col[n * 3 + 2] = b * k;
    seed[n * 4] = hash(n * 7 + 1) + kind; seed[n * 4 + 1] = hash(n * 7 + 2); seed[n * 4 + 2] = hash(n * 7 + 3); seed[n * 4 + 3] = hash(n * 7 + 4);
    alpha[n] = a;
    n++;
  };
  for (let y = 0; y < rows; y++) {
    for (let x = 0; x < cols; x++) {
      const i = y * cols + x;
      if (A[i] < 0.04) continue;
      const gx = (x + 0.5 + (hash(i * 3 + 1) - 0.5) * 0.5) / cols, gy = (y + 0.5 + (hash(i * 3 + 2) - 0.5) * 0.5) / cols;
      put(gx, gy, C[i * 3], C[i * 3 + 1], C[i * 3 + 2], A[i], 0);
      if (hash(i * 3 + 3) < 0.045) put(gx, gy, C[i * 3], C[i * 3 + 1], C[i * 3 + 2], A[i], 2); // a loose copy
    }
  }
  const fixed = n;
  if (live) {
    const [cx, cy, half] = live.box;
    for (let y = 0; y < side; y++) {
      for (let x = 0; x < side; x++) {
        const i = y * side + x;
        const gx = cx - half + (x + 0.5 + (hash(i * 3 + 7) - 0.5) * 0.6) / side * 2 * half;
        const gy = cy - half + (y + 0.5 + (hash(i * 3 + 8) - 0.5) * 0.6) / side * 2 * half;
        put(gx, gy, ink[0], ink[1], ink[2], 0, 4);
      }
    }
  }
  return {
    n, fixed, side, coarse: live ? 2 * live.box[2] * cols / side : 1,
    pos: pos.subarray(0, n * 2), col: col.subarray(0, n * 3), seed: seed.subarray(0, n * 4), alpha: alpha.subarray(0, n),
  };
}

/**
 * Mounts a sand picture of the loaded image `img` on `canvas`. Returns false if it cannot (no WebGL); then
 * nothing is drawn. Otherwise the picture looks after itself: size, visibility, the cursor, a lost context.
 *
 * `key` is how the image is read (see `sample`) and `ink` the colour of 'ink' artwork, as [r, g, b].
 * `live` is `{ box: [cx, cy, half], draw(ctx, size, seconds, still) }`: a square of the picture, in units of
 * its width, that `draw` paints afresh each frame on a `size` by `size` canvas; its grains show what is painted.
 * `onShow(false)` is called when the picture can no longer be drawn (a lost context), `onShow(true)` when it is back.
 */
export function sandPicture(canvas, img, { key = 'photo', ink = INK, live = null, onShow = () => {} } = {}) {
  const gl = canvas.getContext('webgl', { alpha: true, antialias: false, premultipliedAlpha: true });
  if (!gl) return false;
  // About one grain for every pixel the picture is shown at (fewer on a dense phone screen: it is small there).
  const shown = canvas.clientWidth / 1.24 || 400, ratio = Math.min(devicePixelRatio || 1, 2);
  const asp = img.naturalHeight / img.naturalWidth;
  const cols = Math.round(Math.min(img.naturalWidth, 820, shown * Math.max(1, ratio * 0.8), Math.sqrt(300000 / asp)));
  const data = build(sample(img, cols, key, ink), live, ink);
  let pad = null, padCtx = null, liveBuf = null, liveA = null;
  if (live) {
    pad = document.createElement('canvas');
    pad.width = pad.height = data.side;
    padCtx = pad.getContext('2d', { willReadFrequently: true });
    liveA = new Float32Array(data.n - data.fixed);
  }
  const U = {};
  /** Program, buffers and state: everything a new (or restored) context needs. */
  const setup = () => {
    const compile = (type, src) => {
      const sh = gl.createShader(type);
      gl.shaderSource(sh, src);
      gl.compileShader(sh);
      if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(sh));
      return sh;
    };
    const prog = gl.createProgram();
    gl.attachShader(prog, compile(gl.VERTEX_SHADER, VERT));
    gl.attachShader(prog, compile(gl.FRAGMENT_SHADER, FRAG));
    gl.linkProgram(prog);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(prog));
    gl.useProgram(prog);
    for (const [name, arr, size] of [['aPos', data.pos, 2], ['aCol', data.col, 3], ['aSeed', data.seed, 4], ['aA', data.alpha, 1]]) {
      const loc = gl.getAttribLocation(prog, name), buf = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, buf);
      gl.bufferData(gl.ARRAY_BUFFER, arr, name === 'aA' && live ? gl.DYNAMIC_DRAW : gl.STATIC_DRAW);
      gl.enableVertexAttribArray(loc);
      gl.vertexAttribPointer(loc, size, gl.FLOAT, false, 0, 0);
      if (name === 'aA') liveBuf = buf; // left bound: the live grains are written to it each frame
    }
    for (const name of ['uRes', 'uSide', 'uAsp', 'uTime', 'uGather', 'uDpr', 'uK', 'uSize', 'uLive', 'uG', 'uGf']) U[name] = gl.getUniformLocation(prog, name);
    gl.disable(gl.DEPTH_TEST);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.clearColor(0, 0, 0, 0);
  };
  try { setup(); } catch (err) {
    console.warn('sand picture unavailable', err);
    return false;
  }

  const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
  let w = 0, h = 0, dpr = 1, visible = false, seen = null, raf = 0, lost = false;
  const gusts = [], G = new Float32Array(16), Gf = new Float32Array(8);
  let last = null, tick = false;

  const resize = () => {
    w = canvas.clientWidth; h = canvas.clientHeight;
    dpr = Math.min(devicePixelRatio || 1, 2);
    canvas.width = Math.max(1, Math.round(w * dpr));
    canvas.height = Math.max(1, Math.round(h * dpr));
    gl.viewport(0, 0, canvas.width, canvas.height);
    tick = false; // a resized canvas is empty: draw the next frame
  };

  const frame = (now) => {
    raf = 0;
    if (!w || !h || lost) return;
    // Once gathered and left alone, only the loose sand moves: half the frames are enough for it.
    if (!reduced && !live && !gusts.length && seen !== null && now / 1000 - seen > 2.4 && (tick = !tick)) {
      if (visible && !reduced) raf = requestAnimationFrame(frame);
      return;
    }
    const t = now / 1000, side = w / 1.24; // the canvas is a quarter wider than the picture, for the sand that leaves it
    if (seen === null) seen = t;
    G.fill(0); Gf.fill(0);
    for (let i = gusts.length - 1, k = 0; i >= 0; i--) {
      const g = gusts[i], age = t - g.t;
      if (age > 3.2) { gusts.splice(i, 1); continue; }
      if (k >= 4) continue;
      const env = age < 0.16 ? Math.min(1, age / 0.16) : Math.exp(-(age - 0.16) / 0.65), R = 20 + g.amp * 0.3;
      G.set([g.x, g.y, g.dx, g.dy], k * 4);
      Gf.set([g.amp * env, 1 / (2 * R * R)], k * 2);
      k++;
    }
    gl.uniform2f(U.uRes, w, h);
    gl.uniform1f(U.uSide, side);
    gl.uniform1f(U.uTime, reduced ? 0 : t);
    gl.uniform1f(U.uGather, reduced ? 1 : Math.min(1, (t - seen) / 2.2));
    gl.uniform1f(U.uDpr, dpr);
    gl.uniform1f(U.uAsp, asp);
    gl.uniform1f(U.uSize, side / cols * 2.0);
    gl.uniform1f(U.uLive, data.coarse);
    gl.uniform1f(U.uK, side / 420);
    gl.uniform4fv(U.uG, G);
    gl.uniform2fv(U.uGf, Gf);
    if (live) {
      padCtx.clearRect(0, 0, data.side, data.side);
      live.draw(padCtx, data.side, t - seen, reduced);
      const a = padCtx.getImageData(0, 0, data.side, data.side).data;
      for (let i = 0; i < liveA.length; i++) liveA[i] = a[i * 4 + 3] / 255;
      gl.bufferSubData(gl.ARRAY_BUFFER, data.fixed * 4, liveA);
    }
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.drawArrays(gl.POINTS, 0, data.n);
    if (visible && !reduced) raf = requestAnimationFrame(frame);
  };
  const kick = () => { if (!raf && visible && !lost) raf = requestAnimationFrame(frame); };

  // A phone may take the context away (a backgrounded tab, memory pressure) and give it back later.
  canvas.addEventListener('webglcontextlost', (e) => { e.preventDefault(); lost = true; cancelAnimationFrame(raf); raf = 0; onShow(false); });
  canvas.addEventListener('webglcontextrestored', () => {
    try { setup(); lost = false; resize(); kick(); onShow(true); } catch (err) { console.warn('sand picture not restored', err); }
  });

  new ResizeObserver(() => { resize(); kick(); }).observe(canvas);
  new IntersectionObserver(([e]) => { visible = e.isIntersecting; kick(); }, { threshold: 0.15 }).observe(canvas);
  resize();

  if (!reduced) {
    (canvas.parentElement || canvas).addEventListener('pointermove', (e) => {
      const r = canvas.getBoundingClientRect(), now = performance.now() / 1000, x = e.clientX - r.left, y = e.clientY - r.top;
      const a = last;
      last = { x, y, t: now };
      if (!a || now - a.t > 0.2 || now <= a.t) return;
      const vx = (x - a.x) / (now - a.t), vy = (y - a.y) / (now - a.t), sp = Math.hypot(vx, vy);
      const g = gusts[gusts.length - 1];
      if (sp < 140 || (g && now - g.t < 0.035 && Math.hypot(x - g.x, y - g.y) < 24)) return;
      gusts.push({ x, y, dx: vx / sp, dy: vy / sp, amp: Math.min(64, Math.max(6, sp * 0.03)), t: now });
      if (gusts.length > 4) gusts.shift();
    }, { passive: true });
  }
  return true;
}
