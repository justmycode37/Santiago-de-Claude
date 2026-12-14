// A picture drawn in sand, in the style of the bulb and the rocket: a shape is painted once off screen and
// read as grains of light, which gather when the picture scrolls into view, shed loose sand downwind and
// are stirred by quick strokes of the cursor. One small WebGL canvas per picture, drawn only while visible.

const VERT = `
attribute vec2 aPos;
attribute vec3 aCol;
attribute vec4 aSeed;
uniform vec2 uRes;
uniform float uSide, uTime, uGather, uDpr, uK, uBright;
uniform vec4 uG[4];
uniform vec2 uGf[4];
varying vec3 vC;
void main() {
  vec2 home = (uRes - uSide) * 0.5 + aPos * uSide;
  vec2 p = home;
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
  gl_FragColor = vec4(vC * a, a);
}`;

function hash(n) {
  let x = Math.imul(n ^ 0x9e3779b9, 0x85ebca6b);
  x ^= x >>> 13; x = Math.imul(x, 0xc2b2ae35); x ^= x >>> 16;
  return (x >>> 0) / 4294967296;
}

/** Reads a painted shape as grains: more where it is brighter, each in the colour beneath it. */
function sample(draw, target) {
  const S = 360, c = document.createElement('canvas');
  c.width = c.height = S;
  const ctx = c.getContext('2d', { willReadFrequently: true });
  ctx.fillStyle = '#000';
  ctx.fillRect(0, 0, S, S);
  ctx.scale(S, S);
  draw(ctx);
  const px = ctx.getImageData(0, 0, S, S).data;
  let sum = 0;
  for (let i = 0; i < px.length; i += 4) sum += Math.max(px[i], px[i + 1], px[i + 2]) / 255;
  const density = Math.min(1.6, target / (sum || 1));
  const pos = [], col = [], seed = [];
  let n = 0;
  for (let y = 0; y < S; y++) {
    for (let x = 0; x < S; x++) {
      const o = (y * S + x) * 4, v = Math.max(px[o], px[o + 1], px[o + 2]) / 255;
      if (v < 0.02) continue;
      let want = v * density;
      for (let k = 0; want > 0; k++, want--) {
        const id = (y * S + x) * 4 + k;
        if (want < 1 && hash(id * 5 + 1) > want) break;
        const b = (0.8 + 0.8 * hash(id * 5 + 2)) / (v * 255);
        const gx = (x + hash(id * 5 + 3)) / S, gy = (y + hash(id * 5 + 4)) / S;
        const loose = hash(id * 5 + 5) < 0.16;
        for (let copy = 0; copy < (loose ? 2 : 1); copy++) {
          pos.push(gx, gy);
          col.push(px[o] * b * v, px[o + 1] * b * v, px[o + 2] * b * v);
          seed.push(hash(n * 4 + 11) + (copy ? 2 : 0), hash(n * 4 + 12), hash(n * 4 + 13), hash(n * 4 + 14));
          n++;
        }
      }
    }
  }
  return { n, pos: new Float32Array(pos), col: new Float32Array(col), seed: new Float32Array(seed) };
}

/**
 * Mounts a sand picture on `canvas`. `draw(ctx)` paints the shape on a unit square (white is dense, black
 * is empty). Returns nothing; the picture looks after itself (size, visibility, the cursor).
 */
export function sandPicture(canvas, draw, { grains = 22000 } = {}) {
  const gl = canvas.getContext('webgl', { alpha: true, antialias: false, premultipliedAlpha: true });
  if (!gl) return false;
  const compile = (type, src) => {
    const s = gl.createShader(type);
    gl.shaderSource(s, src);
    gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
    return s;
  };
  let prog;
  try {
    prog = gl.createProgram();
    gl.attachShader(prog, compile(gl.VERTEX_SHADER, VERT));
    gl.attachShader(prog, compile(gl.FRAGMENT_SHADER, FRAG));
    gl.linkProgram(prog);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(prog));
  } catch (err) {
    console.warn('sand picture unavailable', err);
    return false;
  }
  gl.useProgram(prog);
  const data = sample(draw, grains);
  for (const [name, arr, size] of [['aPos', data.pos, 2], ['aCol', data.col, 3], ['aSeed', data.seed, 4]]) {
    const loc = gl.getAttribLocation(prog, name);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, arr, gl.STATIC_DRAW);
    gl.enableVertexAttribArray(loc);
    gl.vertexAttribPointer(loc, size, gl.FLOAT, false, 0, 0);
  }
  const U = {};
  for (const name of ['uRes', 'uSide', 'uTime', 'uGather', 'uDpr', 'uK', 'uBright', 'uG', 'uGf']) U[name] = gl.getUniformLocation(prog, name);
  gl.disable(gl.DEPTH_TEST);
  gl.enable(gl.BLEND);
  gl.blendFunc(gl.ONE, gl.ONE);
  gl.clearColor(0, 0, 0, 0);

  const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
  let w = 0, h = 0, dpr = 1, visible = false, seen = null, raf = 0;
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
    if (!w || !h) return;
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
    gl.uniform1f(U.uK, side / 420);
    gl.uniform1f(U.uBright, Math.min(1.2, (side / 420) ** 2)); // the same grains in less room would glare
    gl.uniform4fv(U.uG, G);
    gl.uniform2fv(U.uGf, Gf);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.drawArrays(gl.POINTS, 0, data.n);
    if (visible && !reduced) raf = requestAnimationFrame(frame);
  };
  const kick = () => { if (!raf && visible) raf = requestAnimationFrame(frame); };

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
