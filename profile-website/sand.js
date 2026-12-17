// Sand-grain WebGL picture renderer and page mount/reveal hooks for project figures.
const VERT = `
attribute vec2 aPos;
attribute vec3 aCol;
attribute vec4 aSeed;
attribute float aA;
uniform vec2 uRes, uGf[4];
uniform float uSide, uAsp, uTime, uGather, uDpr, uK, uSize, uLive;
uniform vec4 uG[4];
varying vec3 vC;
varying float vA;
void main() {
  vec2 home = (uRes - vec2(uSide, uSide * uAsp)) * 0.5 + aPos * uSide;
  vec2 p = home;
  float a = aA;
  float size = uSize;
  if (aSeed.x > 3.5) size = uSize * uLive;
  else if (aSeed.x > 1.5) {
    float u = fract(uTime / (2.6 + 2.4 * aSeed.y) + aSeed.z);
    p += vec2(0.92, -0.39) * pow(u, 1.4) * (10.0 + 50.0 * aSeed.w) * uK
       + vec2(0.39, 0.92) * (aSeed.y - 0.5) * (2.0 + 20.0 * u) * uK;
    a *= 0.7 * smoothstep(0.0, 0.06, u) * pow(1.0 - u, 1.6);
    size = max(1.0, uSize * 0.8);
  }
  float g = smoothstep(aSeed.z * 0.55, aSeed.z * 0.55 + 0.45, uGather);
  float ang = aSeed.w * 6.2832;
  vec2 from = home + vec2(cos(ang), sin(ang)) * (30.0 + 160.0 * aSeed.y) * uK + vec2(-0.92, 0.39) * 140.0 * uK * fract(aSeed.x);
  p = mix(from, p, 1.0 - pow(1.0 - g, 3.0));
  a *= g;
  for (int i = 0; i < 4; i++) {
    vec2 d = p - uG[i].xy;
    float f = uGf[i].x * exp(-dot(d, d) * uGf[i].y) * (0.45 + 1.1 * aSeed.w);
    p += (uG[i].zw + vec2(-uG[i].w, uG[i].z) * (aSeed.w - 0.5) * 0.9) * f;
  }
  vC = aCol;
  vA = a;
  gl_Position = a < 0.004 ? vec4(2.0, 2.0, 2.0, 1.0) : vec4(p.x / uRes.x * 2.0 - 1.0, 1.0 - p.y / uRes.y * 2.0, 0.0, 1.0);
  gl_PointSize = max(1.0, size * uDpr);
}`;

const FRAG = `
precision mediump float;
varying vec3 vC;
varying float vA;
void main() {
  vec2 q = gl_PointCoord - 0.5;
  float a = (1.0 - smoothstep(0.3, 1.0, dot(q, q) * 4.0)) * vA;
  gl_FragColor = vec4(vC * a, a);
}`;

export function pushGust(gusts, last, x, y, now, max) {
  const next = { x, y, t: now };
  if (!last || now - last.t > 0.2 || now <= last.t) return next;
  const vx = (x - last.x) / (now - last.t);
  const vy = (y - last.y) / (now - last.t);
  const sp = Math.hypot(vx, vy);
  const g = gusts[gusts.length - 1];
  if (sp < 140 || (g && now - g.t < 0.035 && Math.hypot(x - g.x, y - g.y) < 24)) return next;
  gusts.push({ x, y, dx: vx / sp, dy: vy / sp, amp: Math.min(64, Math.max(6, sp * 0.03)), t: now });
  if (gusts.length > max) gusts.shift();
  return next;
}

const INK = [255, 246, 230];
const LIVE_MOST = 300;
function hash(n) {
  let x = Math.imul(n ^ 0x9e3779b9, 0x85ebca6b);
  x ^= x >>> 13;
  x = Math.imul(x, 0xc2b2ae35);
  return ((x ^ (x >>> 16)) >>> 0) / 4294967296;
}

function sample(img, cols, key, ink) {
  const rows = Math.max(1, Math.round(cols * img.naturalHeight / img.naturalWidth));
  const N = cols * rows;
  const c = Object.assign(document.createElement('canvas'), { width: cols, height: rows });
  const ctx = c.getContext('2d', { willReadFrequently: true });
  ctx.imageSmoothingQuality = 'high';
  ctx.drawImage(img, 0, 0, cols, rows);
  const px = ctx.getImageData(0, 0, cols, rows).data;
  const A = new Float32Array(N);
  const C = new Uint8ClampedArray(N * 3);
  const lum = (o) => (px[o] * 0.3 + px[o + 1] * 0.59 + px[o + 2] * 0.11) / 255;
  const setC = (i, r, g, b) => {
    C[i * 3] = r;
    C[i * 3 + 1] = g;
    C[i * 3 + 2] = b;
  };
  if (key === 'photo') {
    for (let i = 0; i < N; i++) {
      const o = i * 4, x = i % cols, y = (i - x) / cols;
      const e = Math.min(x, cols - 1 - x, y, rows - 1 - y) / (cols * 0.035);
      A[i] = lum(o) < 0.035 || hash(i * 3 + 9) > e * e ? 0 : 1;
      setC(i, px[o], px[o + 1], px[o + 2]);
    }
  } else {
    const go = (2 * cols + 2) * 4;
    const g = [px[go], px[go + 1], px[go + 2]];
    const gl = Math.max(0.01, lum(go));
    const dark = (o) => Math.max(0, (gl - lum(o)) / gl);
    if (key === 'ink') {
      for (let i = 0; i < N; i++) {
        A[i] = Math.min(1, dark(i * 4) * 2.4);
        setC(i, ink[0], ink[1], ink[2]);
      }
    } else {
      const off = (o) => Math.abs(px[o] - g[0]) + Math.abs(px[o + 1] - g[1]) + Math.abs(px[o + 2] - g[2]);
      const near = (o, p) => Math.abs(px[o] - px[p]) + Math.abs(px[o + 1] - px[p + 1]) + Math.abs(px[o + 2] - px[p + 2]);
      const panel = new Uint8Array(N);
      const sum = new Int32Array((cols + 1) * (rows + 1));
      for (let y = 0; y < rows; y++) {
        for (let x = 0; x < cols; x++) {
          const i = y * cols + x, o = i * 4;
          const x0 = Math.max(0, x - 2), x1 = Math.min(cols - 1, x + 2);
          const y0 = Math.max(0, y - 2), y1 = Math.min(rows - 1, y + 2);
          const flat = near(o, (y * cols + x0) * 4) + near(o, (y * cols + x1) * 4) + near(o, (y0 * cols + x) * 4) + near(o, (y1 * cols + x) * 4) < 26;
          panel[i] = flat && off(o) > 14 && lum(o) > 0.5 ? 1 : 0;
          sum[(y + 1) * (cols + 1) + x + 1] = panel[i] + sum[y * (cols + 1) + x + 1] + sum[(y + 1) * (cols + 1) + x] - sum[y * (cols + 1) + x];
        }
      }
      const R = Math.max(3, Math.round(cols * 0.013));
      for (let y = 0; y < rows; y++) {
        for (let x = 0; x < cols; x++) {
          const i = y * cols + x, o = i * 4;
          const x0 = Math.max(0, x - R), x1 = Math.min(cols, x + R + 1);
          const y0 = Math.max(0, y - R), y1 = Math.min(rows, y + R + 1);
          const on = (sum[y1 * (cols + 1) + x1] - sum[y0 * (cols + 1) + x1] - sum[y1 * (cols + 1) + x0] + sum[y0 * (cols + 1) + x0]) / ((x1 - x0) * (y1 - y0));
          const chroma = Math.max(px[o], px[o + 1], px[o + 2]) - Math.min(px[o], px[o + 1], px[o + 2]);
          if (panel[i] || on > 0.42 || (chroma > 18 && off(o) > 14)) {
            A[i] = 1;
            setC(i, px[o], px[o + 1], px[o + 2]);
          } else {
            const d = dark(o);
            A[i] = d < 0.07 ? 0 : Math.min(1, d * 1.3);
            setC(i, INK[0], INK[1], INK[2]);
          }
        }
      }
    }
  }
  return { cols, rows, A, C };
}

function build(grid, live, ink) {
  const { cols, rows, A, C } = grid;
  let most = 0, side = 0;
  for (let i = 0; i < A.length; i++) if (A[i] >= 0.04) most += 2;
  if (live) {
    side = Math.max(8, Math.min(LIVE_MOST, Math.round(2 * live.box[2] * cols)));
    most += side * side;
  }
  const pos = new Float32Array(most * 2);
  const col = new Float32Array(most * 3);
  const seed = new Float32Array(most * 4);
  const alpha = new Float32Array(most);
  let n = 0;
  const put = (gx, gy, r, g, b, a, kind) => {
    const k = (0.9 + 0.1 * hash(n * 7 + 5)) / 255;
    pos[n * 2] = gx;
    pos[n * 2 + 1] = gy;
    col[n * 3] = r * k;
    col[n * 3 + 1] = g * k;
    col[n * 3 + 2] = b * k;
    seed[n * 4] = hash(n * 7 + 1) + kind;
    seed[n * 4 + 1] = hash(n * 7 + 2);
    seed[n * 4 + 2] = hash(n * 7 + 3);
    seed[n * 4 + 3] = hash(n * 7 + 4);
    alpha[n++] = a;
  };
  for (let y = 0; y < rows; y++) {
    for (let x = 0; x < cols; x++) {
      const i = y * cols + x;
      if (A[i] < 0.04) continue;
      const gx = (x + 0.5 + (hash(i * 3 + 1) - 0.5) * 0.5) / cols;
      const gy = (y + 0.5 + (hash(i * 3 + 2) - 0.5) * 0.5) / cols;
      put(gx, gy, C[i * 3], C[i * 3 + 1], C[i * 3 + 2], A[i], 0);
      if (hash(i * 3 + 3) < 0.045) put(gx, gy, C[i * 3], C[i * 3 + 1], C[i * 3 + 2], A[i], 2);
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

export function sandPicture(canvas, img, { key = 'photo', ink = INK, live = null, onShow = () => {} } = {}) {
  const gl = canvas.getContext('webgl', { alpha: true, antialias: false, premultipliedAlpha: true });
  if (!gl) return false;
  const shown = canvas.clientWidth / 1.24 || 400;
  const ratio = Math.min(devicePixelRatio || 1, 2);
  const asp = img.naturalHeight / img.naturalWidth;
  const cols = Math.round(Math.min(img.naturalWidth, 820, shown * Math.max(1, ratio * 0.8), Math.sqrt(300000 / asp)));
  const data = build(sample(img, cols, key, ink), live, ink);
  let padCtx = null, liveA = null;
  if (live) {
    const pad = Object.assign(document.createElement('canvas'), { width: data.side, height: data.side });
    padCtx = pad.getContext('2d', { willReadFrequently: true });
    liveA = new Float32Array(data.n - data.fixed);
  }
  const U = {};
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
      const loc = gl.getAttribLocation(prog, name);
      gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
      gl.bufferData(gl.ARRAY_BUFFER, arr, name === 'aA' && live ? gl.DYNAMIC_DRAW : gl.STATIC_DRAW);
      gl.enableVertexAttribArray(loc);
      gl.vertexAttribPointer(loc, size, gl.FLOAT, false, 0, 0);
    }
    for (const name of ['uRes', 'uSide', 'uAsp', 'uTime', 'uGather', 'uDpr', 'uK', 'uSize', 'uLive', 'uG', 'uGf']) {
      U[name] = gl.getUniformLocation(prog, name);
    }
    gl.disable(gl.DEPTH_TEST);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.clearColor(0, 0, 0, 0);
  };
  try {
    setup();
  } catch (err) {
    console.warn('sand picture unavailable', err);
    return false;
  }

  const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
  let w = 0, h = 0, dpr = 1, visible = false, seen = null, raf = 0, lost = false, last = null, tick = false;
  const gusts = [], G = new Float32Array(16), Gf = new Float32Array(8);

  const resize = () => {
    w = canvas.clientWidth;
    h = canvas.clientHeight;
    dpr = Math.min(devicePixelRatio || 1, 2);
    canvas.width = Math.max(1, Math.round(w * dpr));
    canvas.height = Math.max(1, Math.round(h * dpr));
    gl.viewport(0, 0, canvas.width, canvas.height);
    tick = false;
  };
  const kick = () => {
    if (!raf && visible && !lost) raf = requestAnimationFrame(frame);
  };
  const frame = (now) => {
    raf = 0;
    if (!w || !h || lost) return;
    if (!reduced && !live && !gusts.length && seen !== null && now / 1000 - seen > 2.4 && (tick = !tick)) {
      if (visible && !reduced) raf = requestAnimationFrame(frame);
      return;
    }
    const t = now / 1000, side = w / 1.24;
    if (seen === null) seen = t;
    G.fill(0);
    Gf.fill(0);
    for (let i = gusts.length - 1, k = 0; i >= 0; i--) {
      const g = gusts[i], age = t - g.t;
      if (age > 3.2) { gusts.splice(i, 1); continue; }
      if (k >= 4) continue;
      const env = age < 0.16 ? Math.min(1, age / 0.16) : Math.exp(-(age - 0.16) / 0.65);
      const R = 20 + g.amp * 0.3;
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

  canvas.addEventListener('webglcontextlost', (e) => {
    e.preventDefault();
    lost = true;
    cancelAnimationFrame(raf);
    raf = 0;
    onShow(false);
  });
  canvas.addEventListener('webglcontextrestored', () => {
    try {
      setup();
      lost = false;
      resize();
      kick();
      onShow(true);
    } catch (err) {
      console.warn('sand picture not restored', err);
    }
  });
  new ResizeObserver(() => { resize(); kick(); }).observe(canvas);
  new IntersectionObserver(([e]) => { visible = e.isIntersecting; kick(); }, { threshold: 0.15 }).observe(canvas);
  resize();

  if (!reduced) {
    (canvas.parentElement || canvas).addEventListener('pointermove', (e) => {
      const r = canvas.getBoundingClientRect();
      last = pushGust(gusts, last, e.clientX - r.left, e.clientY - r.top, performance.now() / 1000, 4);
    }, { passive: true });
  }
  return true;
}

// Mount sand figures and scroll reveals on pages that include this script
if ('IntersectionObserver' in window && 'ResizeObserver' in window) {
  const rgb = (hex) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
  async function orb(fig, ink) {
    const { OrbField, ORB_BUILD_SECONDS } = await import('./vendor/cassie-orb.js?v=30');
    const [cx, cy, r] = fig.dataset.orb.split(',').map(Number);
    const field = new OrbField({ color: ink, accent: ink });
    return {
      box: [cx, cy, r * 1.62],
      draw(ctx, size, seconds, still) {
        const body = size / 2 / 1.62;
        if (still) return field.draw(ctx, size / 2, size / 2, body, 7.4);
        const talk = Math.max(0, Math.sin(seconds * 0.55 - 1.2));
        const energy = 0.5 * talk * talk * (0.75 + 0.25 * Math.sin(seconds * 7.3) * Math.sin(seconds * 3.1));
        field.draw(ctx, size / 2, size / 2, body, 7.4 + seconds, seconds >= ORB_BUILD_SECONDS ? Infinity : seconds, energy);
      },
    };
  }
  function mount(fig) {
    const shown = fig.querySelector('img'), canvas = fig.querySelector('canvas');
    const img = fig.dataset.src ? Object.assign(new Image(), { src: fig.dataset.src }) : shown;
    const go = async () => {
      try {
        const ink = fig.dataset.ink;
        const live = fig.dataset.orb ? await orb(fig, ink) : null;
        const onShow = (on) => fig.classList.toggle('sand', on);
        if (sandPicture(canvas, img, { key: fig.dataset.key, ink: ink ? rgb(ink) : undefined, live, onShow })) onShow(true);
      } catch (err) {
        console.warn('sand picture failed', err);
      }
    };
    if (img.complete && img.naturalWidth) go();
    else img.addEventListener('load', go, { once: true });
  }
  const near = new IntersectionObserver((es) => {
    for (const e of es) if (e.isIntersecting) { near.unobserve(e.target); mount(e.target); }
  }, { rootMargin: '50% 0px' });
  for (const fig of document.querySelectorAll('.pic')) near.observe(fig);
  const io = new IntersectionObserver((es) => {
    for (const e of es) if (e.isIntersecting) { e.target.classList.add('in'); io.unobserve(e.target); }
  }, { threshold: 0.12, rootMargin: '0px 0px -6% 0px' });
  for (const el of document.querySelectorAll('.reveal')) io.observe(el);
  document.documentElement.classList.add('reveal-on');
}
