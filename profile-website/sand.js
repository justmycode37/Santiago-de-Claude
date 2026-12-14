// A picture drawn in sand, in the style of the bulb and the rocket: an image is read once as grains of
// light, which gather when the picture scrolls into view, shed loose sand downwind and
// are stirred by quick strokes of the cursor. One small WebGL canvas per picture, drawn only while visible.

const VERT = `
attribute vec2 aPos;
attribute vec3 aCol;
attribute vec4 aSeed;
uniform vec2 uRes;
uniform float uSide, uTime, uGather, uDpr, uK, uBright;
uniform vec3 uPulse;
uniform vec4 uG[4];
uniform vec2 uGf[4];
varying vec3 vC;
void main() {
  vec2 home = (uRes - uSide) * 0.5 + aPos * uSide;
  vec2 p = home;
  if (uPulse.z > 0.0) {
    // A part of the picture that breathes: rings of grains swell outwards from its centre, like a voice.
    vec2 d = aPos - uPulse.xy;
    float q = length(d) / uPulse.z;
    float on = 1.0 - smoothstep(0.95, 1.15, q);
    p += (d / max(length(d), 0.0001)) * sin(uTime * 2.2 - q * 5.5) * (0.012 + 0.02 * q) * uSide * on;
    p += vec2(-d.y, d.x) * sin(uTime * 0.7) * 0.18 * uSide * on;
  }
  float a = 1.0;
  float size = 1.3;
  if (aSeed.x > 1.5) {
    // Loose sand: lifted off the picture and carried downwind, fading, again and again.
    float period = 2.6 + 2.4 * aSeed.y;
    float u = fract(uTime / period + aSeed.z);
    p += vec2(0.92, -0.39) * pow(u, 1.4) * (12.0 + 56.0 * aSeed.w) * uK;
    p += vec2(0.39, 0.92) * (aSeed.y - 0.5) * (2.0 + 22.0 * u) * uK;
    a = 0.75 * smoothstep(0.0, 0.06, u) * pow(1.0 - u, 1.6);
    size = 1.1;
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
  vC = aCol * a * uBright;
  gl_Position = vec4(p.x / uRes.x * 2.0 - 1.0, 1.0 - p.y / uRes.y * 2.0, 0.0, 1.0);
  gl_PointSize = size * uDpr;
}`;

const FRAG = `
precision mediump float;
varying vec3 vC;
void main() {
  vec2 q = gl_PointCoord - 0.5;
  float a = clamp(1.0 - dot(q, q) * 4.0, 0.0, 1.0);
  a *= a;
  vec3 c = min(vC * a, vec3(1.0));
  gl_FragColor = vec4(c, max(c.r, max(c.g, c.b)));
}`;

function hash(n) {
  let x = Math.imul(n ^ 0x9e3779b9, 0x85ebca6b);
  x ^= x >>> 13; x = Math.imul(x, 0xc2b2ae35); x ^= x >>> 16;
  return (x >>> 0) / 4294967296;
}

/**
 * Reads a picture as grains, each in the colour beneath it. `key` says what counts as empty: 'light' for a
 * picture on a light page (grains where it is coloured), 'dark' for one on a dark ground (grains where it
 * is bright or coloured).
 */
function sample(img, target, key) {
  const S = 540, c = document.createElement('canvas');
  c.width = c.height = S;
  const ctx = c.getContext('2d', { willReadFrequently: true });
  const k = S / Math.max(img.naturalWidth, img.naturalHeight), w = img.naturalWidth * k, h = img.naturalHeight * k;
  const ox = (S - w) / 2, oy = (S - h) / 2;
  // The square around the picture takes the picture's own ground, so its edge leaves no line.
  ctx.drawImage(img, ox, oy, w, h);
  const g0 = ctx.getImageData(Math.ceil(ox) + 2, Math.ceil(oy) + 2, 1, 1).data;
  ctx.fillStyle = `rgb(${g0[0]}, ${g0[1]}, ${g0[2]})`;
  ctx.fillRect(0, 0, S, S);
  ctx.drawImage(img, ox, oy, w, h);
  const px = ctx.getImageData(0, 0, S, S).data, W = new Float32Array(S * S);
  let sum = 0;
  for (let i = 0; i < S * S; i++) {
    const r = px[i * 4], g = px[i * 4 + 1], b = px[i * 4 + 2];
    const mx = Math.max(r, g, b) / 255, mn = Math.min(r, g, b) / 255;
    let v = key === 'light' ? (1 - mn - (1 - Math.min(g0[0], g0[1], g0[2]) / 255) - 0.03) * 2.2 : (mx - 0.3) * 1.5 + (mx - mn) * 1.1 - 0.12;
    v = Math.min(1, Math.max(0, v));
    if (key === 'light' && v > 0 && mx < 0.45) {
      // Dark ink on a light page (type, icons) becomes light on the black one.
      px[i * 4] = 255; px[i * 4 + 1] = 242; px[i * 4 + 2] = 219;
      v = 1;
    }
    W[i] = v;
  }
  if (key === 'light') {
    // Flat areas of colour (a card, a panel) are a thin haze; their outlines carry the picture.
    const lum = (i) => px[i * 4] * 0.3 + px[i * 4 + 1] * 0.59 + px[i * 4 + 2] * 0.11;
    const E = new Float32Array(S * S);
    for (let y = 1; y < S - 1; y++) {
      for (let x = 1; x < S - 1; x++) {
        const i = y * S + x;
        E[i] = (Math.abs(lum(i + 1) - lum(i - 1)) + Math.abs(lum(i + S) - lum(i - S))) / 255;
      }
    }
    for (let i = 0; i < S * S; i++) if (W[i] < 1) W[i] = Math.min(1, W[i] * 0.2 + E[i] * 5);
  }
  for (let i = 0; i < S * S; i++) sum += W[i];
  const density = Math.min(3, target / (sum || 1));
  const pos = [], col = [], seed = [];
  let n = 0;
  for (let y = 0; y < S; y++) {
    for (let x = 0; x < S; x++) {
      const i = y * S + x, o = i * 4, v = W[i];
      if (v < 0.02) continue;
      let want = v * density;
      for (let q = 0; want > 0; q++, want--) {
        const id = i * 4 + q;
        if (want < 1 && hash(id * 5 + 1) > want) break;
        const b = (0.8 + 0.8 * hash(id * 5 + 2)) / 255;
        const gx = (x + hash(id * 5 + 3)) / S, gy = (y + hash(id * 5 + 4)) / S;
        const loose = hash(id * 5 + 5) < 0.16;
        for (let copy = 0; copy < (loose ? 2 : 1); copy++) {
          pos.push(gx, gy);
          col.push(px[o] * b, px[o + 1] * b, px[o + 2] * b);
          seed.push(hash(n * 4 + 11) + (copy ? 2 : 0), hash(n * 4 + 12), hash(n * 4 + 13), hash(n * 4 + 14));
          n++;
        }
      }
    }
  }
  return { n, pos: new Float32Array(pos), col: new Float32Array(col), seed: new Float32Array(seed) };
}

/**
 * Mounts a sand picture of the loaded image `img` on `canvas`. Returns false if it cannot (no WebGL); then
 * nothing is drawn. Otherwise the picture looks after itself: size, visibility, the cursor, a lost context.
 */
export function sandPicture(canvas, img, { grains = 22000, key = 'dark', pulse = null } = {}) {
  const gl = canvas.getContext('webgl', { alpha: true, antialias: false, premultipliedAlpha: true });
  if (!gl) return false;
  const data = sample(img, grains, key);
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
    for (const [name, arr, size] of [['aPos', data.pos, 2], ['aCol', data.col, 3], ['aSeed', data.seed, 4]]) {
      const loc = gl.getAttribLocation(prog, name);
      gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
      gl.bufferData(gl.ARRAY_BUFFER, arr, gl.STATIC_DRAW);
      gl.enableVertexAttribArray(loc);
      gl.vertexAttribPointer(loc, size, gl.FLOAT, false, 0, 0);
    }
    for (const name of ['uRes', 'uSide', 'uTime', 'uGather', 'uDpr', 'uK', 'uBright', 'uPulse', 'uG', 'uGf']) U[name] = gl.getUniformLocation(prog, name);
    gl.disable(gl.DEPTH_TEST);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE);
    gl.clearColor(0, 0, 0, 0);
  };
  try { setup(); } catch (err) {
    console.warn('sand picture unavailable', err);
    return false;
  }

  const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
  let w = 0, h = 0, dpr = 1, visible = false, seen = null, raf = 0, lost = false;
  const gusts = [], G = new Float32Array(16), Gf = new Float32Array(8);
  let last = null;

  const resize = () => {
    w = canvas.clientWidth; h = canvas.clientHeight;
    dpr = Math.min(devicePixelRatio || 1, 2);
    canvas.width = Math.max(1, Math.round(w * dpr));
    canvas.height = Math.max(1, Math.round(h * dpr));
    gl.viewport(0, 0, canvas.width, canvas.height);
  };

  const frame = (now) => {
    raf = 0;
    if (!w || !h || lost) return;
    const t = now / 1000, side = Math.min(w, h) * 0.86;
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
    gl.uniform3f(U.uPulse, pulse ? pulse[0] : 0, pulse ? pulse[1] : 0, pulse && !reduced ? pulse[2] : 0);
    gl.uniform1f(U.uK, side / 420);
    gl.uniform1f(U.uBright, Math.min(1.2, (side / 420) ** 2)); // the same grains in less room would glare
    gl.uniform4fv(U.uG, G);
    gl.uniform2fv(U.uGf, Gf);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.drawArrays(gl.POINTS, 0, data.n);
    if (visible && !reduced) raf = requestAnimationFrame(frame);
  };
  const kick = () => { if (!raf && visible && !lost) raf = requestAnimationFrame(frame); };

  // A phone may take the context away (a backgrounded tab, memory pressure) and give it back later.
  canvas.addEventListener('webglcontextlost', (e) => { e.preventDefault(); lost = true; cancelAnimationFrame(raf); raf = 0; });
  canvas.addEventListener('webglcontextrestored', () => {
    try { setup(); lost = false; resize(); kick(); } catch (err) { console.warn('sand picture not restored', err); }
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
