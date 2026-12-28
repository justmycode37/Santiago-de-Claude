// Sand-grain WebGL pictures, scroll reveals, and landing hero animation for 2y3w.dev.
const TAU = Math.PI * 2,
  REDUCED = matchMedia('(prefers-reduced-motion: reduce)').matches,
  INK_RGB = [255, 246, 230],
  LIVE_MOST = 300;
const clamp = (v, a, b) => Math.min(b, Math.max(a, v)),
  lerp = (a, b, k) => a + (b - a) * k,
  prog = (a, b, t) => clamp((t - a) / (b - a), 0, 1);
const smooth = (a, b, t, k = prog(a, b, t)) => k * k * (3 - 2 * k),
  smoother = (a, b, t, k = prog(a, b, t)) => k * k * k * (k * (6 * k - 15) + 10);
const inOutSine = (k) => (1 - Math.cos(Math.PI * k)) / 2,
  outCubic = (k) => 1 - (1 - k) ** 3,
  outExpo = (k) => (k >= 1 ? 1 : 1 - 2 ** (-10 * k));
const mkCanvas = (w, h) => Object.assign(document.createElement('canvas'), { width: w, height: h }),
  $ = (id) => document.getElementById(id);
const ctx2d = (c) => c.getContext('2d', { willReadFrequently: true }),
  getDpr = () => Math.min(devicePixelRatio || 1, 2);
const lum3 = (r, g, b) => 0.3 * r + 0.59 * g + 0.11 * b,
  arr = (n, fn) => Array.from({ length: n }, (_, i) => fn(i));
const onVisible = (el, cb, opts) => new IntersectionObserver(([e]) => cb(e.isIntersecting), opts).observe(el);
const hash = (n, x = Math.imul(n ^ 0x9e3779b9, 0x85ebca6b)) =>
  (((x = Math.imul(x ^ (x >>> 13), 0xc2b2ae35)) ^ (x >>> 16)) >>> 0) / 4294967296;
const scanPx = (w, h, fn) => {
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) fn(x, y, y * w + x);
};
const warnTry = (msg, fn) => {
  try {
    fn();
    return true;
  } catch (err) {
    console.warn(msg, err);
    return false;
  }
};
const observeOnce = (sel, opts, fn) => {
  const io = new IntersectionObserver((es) => {
    for (const e of es)
      if (e.isIntersecting) {
        io.unobserve(e.target);
        fn(e.target);
      }
  }, opts);
  document.querySelectorAll(sel).forEach((el) => io.observe(el));
};
const trackGusts = (target, boxEl, gusts, max) => {
  let last = null;
  target.addEventListener(
    'pointermove',
    (e) => {
      const r = boxEl.getBoundingClientRect();
      last = pushGust(gusts, last, e.clientX - r.left, e.clientY - r.top, performance.now() / 1000, max);
    },
    { passive: true },
  );
  return () => (last = null);
};
const stepGusts = (gusts, now, max, cb) => {
  for (let i = gusts.length - 1, k = 0; i >= 0; i--) {
    const g = gusts[i],
      age = now - g.t;
    if (age > 3.2) gusts.splice(i, 1);
    else if (k < max)
      cb(g, g.amp * (age < 0.16 ? smooth(0, 0.16, age) : Math.exp(-(age - 0.16) / 0.65)), 20 + g.amp * 0.3, k++);
  }
};
export function pushGust(gusts, last, x, y, now, max) {
  const next = { x, y, t: now };
  if (!last || now - last.t > 0.2 || now <= last.t) return next;
  const dt = now - last.t,
    vx = (x - last.x) / dt,
    vy = (y - last.y) / dt,
    sp = Math.hypot(vx, vy),
    g = gusts[gusts.length - 1];
  if (sp < 140 || (g && now - g.t < 0.035 && Math.hypot(x - g.x, y - g.y) < 24)) return next;
  gusts.push({ x, y, dx: vx / sp, dy: vy / sp, amp: clamp(sp * 0.03, 6, 64), t: now });
  if (gusts.length > max) gusts.shift();
  return next;
}
const VERT = `attribute vec2 aPos; attribute vec3 aCol; attribute vec4 aSeed; attribute float aA;
uniform vec2 uRes, uGf[4]; uniform float uSide, uAsp, uTime, uGather, uDpr, uK, uSize, uLive; uniform vec4 uG[4]; varying vec3 vC; varying float vA;
void main() {
  vec2 home = (uRes - vec2(uSide, uSide * uAsp)) * 0.5 + aPos * uSide, p = home; float a = aA, size = uSize;
  if (aSeed.x > 3.5) size = uSize * uLive;
  else if (aSeed.x > 1.5) { float u = fract(uTime / (2.6 + 2.4 * aSeed.y) + aSeed.z);
    p += vec2(0.92, -0.39) * pow(u, 1.4) * (10.0 + 50.0 * aSeed.w) * uK + vec2(0.39, 0.92) * (aSeed.y - 0.5) * (2.0 + 20.0 * u) * uK;
    a *= 0.7 * smoothstep(0.0, 0.06, u) * pow(1.0 - u, 1.6); size = max(1.0, uSize * 0.8); }
  float g = smoothstep(aSeed.z * 0.55, aSeed.z * 0.55 + 0.45, uGather), ang = aSeed.w * 6.2832;
  vec2 from = home + vec2(cos(ang), sin(ang)) * (30.0 + 160.0 * aSeed.y) * uK + vec2(-0.92, 0.39) * 140.0 * uK * fract(aSeed.x);
  p = mix(from, p, 1.0 - pow(1.0 - g, 3.0)); a *= g;
  for (int i = 0; i < 4; i++) { vec2 d = p - uG[i].xy; float f = uGf[i].x * exp(-dot(d, d) * uGf[i].y) * (0.45 + 1.1 * aSeed.w);
    p += (uG[i].zw + vec2(-uG[i].w, uG[i].z) * (aSeed.w - 0.5) * 0.9) * f; }
  vC = aCol; vA = a; gl_PointSize = max(1.0, size * uDpr);
  gl_Position = a < 0.004 ? vec4(2.0, 2.0, 2.0, 1.0) : vec4(p.x / uRes.x * 2.0 - 1.0, 1.0 - p.y / uRes.y * 2.0, 0.0, 1.0);
}`;
const FRAG = `precision mediump float; varying vec3 vC; varying float vA;
void main() { vec2 q = gl_PointCoord - 0.5; float a = (1.0 - smoothstep(0.3, 1.0, dot(q, q) * 4.0)) * vA; gl_FragColor = vec4(vC * a, a); }`;

function samplePic(img, cols, key, ink) {
  const rows = Math.max(1, Math.round((cols * img.naturalHeight) / img.naturalWidth)),
    N = cols * rows,
    ctx = ctx2d(mkCanvas(cols, rows));
  Object.assign(ctx, { imageSmoothingQuality: 'high' }).drawImage(img, 0, 0, cols, rows);
  const px = ctx.getImageData(0, 0, cols, rows).data,
    A = new Float32Array(N),
    C = new Uint8ClampedArray(N * 3);
  const lum = (o) => lum3(px[o], px[o + 1], px[o + 2]) / 255,
    go = (2 * cols + 2) * 4,
    gl = Math.max(0.01, lum(go));
  const dark = (o) => Math.max(0, (gl - lum(o)) / gl),
    set = (i, a, r, g, b) => ([A[i], C[i * 3], C[i * 3 + 1], C[i * 3 + 2]] = [a, r, g, b]);
  if (key === 'photo') {
    scanPx(cols, rows, (x, y, i) => {
      const o = i * 4,
        e = Math.min(x, cols - 1 - x, y, rows - 1 - y) / (cols * 0.035);
      set(i, lum(o) < 0.035 || hash(i * 3 + 9) > e * e ? 0 : 1, px[o], px[o + 1], px[o + 2]);
    });
  } else if (key === 'ink') {
    for (let i = 0; i < N; i++) set(i, Math.min(1, dark(i * 4) * 2.4), ink[0], ink[1], ink[2]);
  } else {
    const diff = (a, b) => Math.abs(px[a] - px[b]) + Math.abs(px[a + 1] - px[b + 1]) + Math.abs(px[a + 2] - px[b + 2]);
    const W = cols + 1,
      panel = new Uint8Array(N),
      sum = new Int32Array(W * (rows + 1)),
      R = Math.max(3, Math.round(cols * 0.013));
    scanPx(cols, rows, (x, y, i) => {
      const o = i * 4,
        x0 = Math.max(0, x - 2),
        x1 = Math.min(cols - 1, x + 2),
        y0 = Math.max(0, y - 2),
        y1 = Math.min(rows - 1, y + 2);
      const flat =
        diff(o, (y * cols + x0) * 4) +
          diff(o, (y * cols + x1) * 4) +
          diff(o, (y0 * cols + x) * 4) +
          diff(o, (y1 * cols + x) * 4) <
        26;
      panel[i] = flat && diff(o, go) > 14 && lum(o) > 0.5 ? 1 : 0;
      sum[(y + 1) * W + x + 1] = panel[i] + sum[y * W + x + 1] + sum[(y + 1) * W + x] - sum[y * W + x];
    });
    scanPx(cols, rows, (x, y, i) => {
      const o = i * 4,
        x0 = Math.max(0, x - R),
        x1 = Math.min(cols, x + R + 1),
        y0 = Math.max(0, y - R),
        y1 = Math.min(rows, y + R + 1);
      const on = (sum[y1 * W + x1] - sum[y0 * W + x1] - sum[y1 * W + x0] + sum[y0 * W + x0]) / ((x1 - x0) * (y1 - y0));
      const chroma = Math.max(px[o], px[o + 1], px[o + 2]) - Math.min(px[o], px[o + 1], px[o + 2]);
      if (panel[i] || on > 0.42 || (chroma > 18 && diff(o, go) > 14)) set(i, 1, px[o], px[o + 1], px[o + 2]);
      else set(i, dark(o) < 0.07 ? 0 : Math.min(1, dark(o) * 1.3), INK_RGB[0], INK_RGB[1], INK_RGB[2]);
    });
  }
  return { cols, rows, A, C };
}
function buildPic({ cols, rows, A, C }, live, ink) {
  let most = 0,
    n = 0;
  for (let i = 0; i < A.length; i++) if (A[i] >= 0.04) most += 2;
  const side = live ? Math.max(8, Math.min(LIVE_MOST, Math.round(2 * live.box[2] * cols))) : 0,
    cap = most + side * side;
  const pos = new Float32Array(cap * 2),
    col = new Float32Array(cap * 3),
    seed = new Float32Array(cap * 4),
    alpha = new Float32Array(cap);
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
  scanPx(cols, rows, (x, y, i) => {
    if (A[i] < 0.04) return;
    const gx = (x + 0.5 + (hash(i * 3 + 1) - 0.5) * 0.5) / cols,
      gy = (y + 0.5 + (hash(i * 3 + 2) - 0.5) * 0.5) / cols;
    put(gx, gy, C[i * 3], C[i * 3 + 1], C[i * 3 + 2], A[i], 0);
    if (hash(i * 3 + 3) < 0.045) put(gx, gy, C[i * 3], C[i * 3 + 1], C[i * 3 + 2], A[i], 2);
  });
  const fixed = n;
  if (live) {
    const [cx, cy, half] = live.box;
    scanPx(side, side, (x, y, i) =>
      put(
        cx - half + ((x + 0.5 + (hash(i * 3 + 7) - 0.5) * 0.6) / side) * 2 * half,
        cy - half + ((y + 0.5 + (hash(i * 3 + 8) - 0.5) * 0.6) / side) * 2 * half,
        ink[0],
        ink[1],
        ink[2],
        0,
        4,
      ),
    );
  }
  return {
    n,
    fixed,
    side,
    coarse: live ? (2 * live.box[2] * cols) / side : 1,
    pos: pos.subarray(0, n * 2),
    col: col.subarray(0, n * 3),
    seed: seed.subarray(0, n * 4),
    alpha: alpha.subarray(0, n),
  };
}
export function sandPicture(canvas, img, { key = 'photo', ink = INK_RGB, live = null, onShow = () => {} } = {}) {
  const gl = canvas.getContext('webgl', { alpha: true, antialias: false, premultipliedAlpha: true });
  if (!gl) return false;
  const shown = canvas.clientWidth / 1.24 || 400,
    asp = img.naturalHeight / img.naturalWidth;
  const cols = Math.round(
    Math.min(img.naturalWidth, 820, shown * Math.max(1, getDpr() * 0.8), Math.sqrt(300000 / asp)),
  );
  const data = buildPic(samplePic(img, cols, key, ink), live, ink);
  const padCtx = live ? ctx2d(mkCanvas(data.side, data.side)) : null,
    liveA = live ? new Float32Array(data.n - data.fixed) : null,
    U = {};
  const setup = () => {
    const prg = gl.createProgram();
    for (const [type, src] of [
      [gl.VERTEX_SHADER, VERT],
      [gl.FRAGMENT_SHADER, FRAG],
    ]) {
      const sh = gl.createShader(type);
      gl.shaderSource(sh, src);
      gl.compileShader(sh);
      if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(sh));
      gl.attachShader(prg, sh);
    }
    gl.linkProgram(prg);
    if (!gl.getProgramParameter(prg, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(prg));
    gl.useProgram(prg);
    for (const [name, a, size] of [
      ['aPos', data.pos, 2],
      ['aCol', data.col, 3],
      ['aSeed', data.seed, 4],
      ['aA', data.alpha, 1],
    ]) {
      const loc = gl.getAttribLocation(prg, name);
      gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
      gl.bufferData(gl.ARRAY_BUFFER, a, name === 'aA' && live ? gl.DYNAMIC_DRAW : gl.STATIC_DRAW);
      gl.enableVertexAttribArray(loc);
      gl.vertexAttribPointer(loc, size, gl.FLOAT, false, 0, 0);
    }
    for (const name of 'uRes uSide uAsp uTime uGather uDpr uK uSize uLive uG uGf'.split(' '))
      U[name] = gl.getUniformLocation(prg, name);
    gl.disable(gl.DEPTH_TEST);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.clearColor(0, 0, 0, 0);
  };
  if (!warnTry('sand picture unavailable', setup)) return false;
  let w = 0,
    h = 0,
    dpr = 1,
    visible = false,
    seen = null,
    raf = 0,
    lost = false,
    tick = false;
  const gusts = [],
    G = new Float32Array(16),
    Gf = new Float32Array(8);
  const resize = () => {
    [w, h, dpr, tick] = [canvas.clientWidth, canvas.clientHeight, getDpr(), false];
    Object.assign(canvas, { width: Math.max(1, Math.round(w * dpr)), height: Math.max(1, Math.round(h * dpr)) });
    gl.viewport(0, 0, canvas.width, canvas.height);
  };
  const wake = (fn) => {
    fn();
    if (!raf && visible && !lost) raf = requestAnimationFrame(frame);
  };
  const frame = (now) => {
    raf = 0;
    if (!w || !h || lost) return;
    if (!REDUCED && !live && !gusts.length && seen !== null && now / 1000 - seen > 2.4 && (tick = !tick))
      return visible && (raf = requestAnimationFrame(frame));
    const t = now / 1000,
      side = w / 1.24;
    seen ??= t;
    G.fill(0);
    Gf.fill(0);
    stepGusts(gusts, t, 4, (g, f, R, k) => {
      G[k * 4] = g.x;
      G[k * 4 + 1] = g.y;
      G[k * 4 + 2] = g.dx;
      G[k * 4 + 3] = g.dy;
      Gf[k * 2] = f;
      Gf[k * 2 + 1] = 1 / (2 * R * R);
    });
    gl.uniform2f(U.uRes, w, h);
    gl.uniform1f(U.uSide, side);
    gl.uniform1f(U.uTime, REDUCED ? 0 : t);
    gl.uniform1f(U.uGather, REDUCED ? 1 : Math.min(1, (t - seen) / 2.2));
    gl.uniform1f(U.uDpr, dpr);
    gl.uniform1f(U.uAsp, asp);
    gl.uniform1f(U.uSize, (side / cols) * 2);
    gl.uniform1f(U.uLive, data.coarse);
    gl.uniform1f(U.uK, side / 420);
    gl.uniform4fv(U.uG, G);
    gl.uniform2fv(U.uGf, Gf);
    if (live) {
      padCtx.clearRect(0, 0, data.side, data.side);
      live.draw(padCtx, data.side, t - seen, REDUCED);
      const a = padCtx.getImageData(0, 0, data.side, data.side).data;
      for (let i = 0; i < liveA.length; i++) liveA[i] = a[i * 4 + 3] / 255;
      gl.bufferSubData(gl.ARRAY_BUFFER, data.fixed * 4, liveA);
    }
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.drawArrays(gl.POINTS, 0, data.n);
    if (visible && !REDUCED) raf = requestAnimationFrame(frame);
  };
  canvas.addEventListener('webglcontextlost', (e) => {
    e.preventDefault();
    cancelAnimationFrame(raf);
    [lost, raf] = [true, 0];
    onShow(false);
  });
  canvas.addEventListener('webglcontextrestored', () =>
    warnTry('sand picture not restored', () => {
      setup();
      lost = false;
      wake(resize);
      onShow(true);
    }),
  );
  new ResizeObserver(() => wake(resize)).observe(canvas);
  onVisible(canvas, (v) => wake(() => (visible = v)), { threshold: 0.15 });
  resize();
  if (!REDUCED) trackGusts(canvas.parentElement || canvas, canvas, gusts, 4);
  return true;
}
if ('IntersectionObserver' in window && 'ResizeObserver' in window) {
  const rgb = (hex) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
  const orb = async (fig, ink) => {
    const { OrbField, ORB_BUILD_SECONDS } = await import('./vendor/cassie-orb.js?v=30');
    const [cx, cy, r] = fig.dataset.orb.split(',').map(Number),
      field = new OrbField({ color: ink, accent: ink });
    return {
      box: [cx, cy, r * 1.62],
      draw(ctx, size, s, still) {
        const c = size / 2,
          body = c / 1.62,
          talk = Math.max(0, Math.sin(s * 0.55 - 1.2));
        if (still) return field.draw(ctx, c, c, body, 7.4);
        const energy = 0.5 * talk * talk * (0.75 + 0.25 * Math.sin(s * 7.3) * Math.sin(s * 3.1));
        field.draw(ctx, c, c, body, 7.4 + s, s >= ORB_BUILD_SECONDS ? Infinity : s, energy);
      },
    };
  };
  observeOnce('.pic', { rootMargin: '50% 0px' }, (fig) => {
    const img = fig.dataset.src ? Object.assign(new Image(), { src: fig.dataset.src }) : fig.querySelector('img');
    const go = () =>
      (async () => {
        const ink = fig.dataset.ink,
          live = fig.dataset.orb ? await orb(fig, ink) : null,
          onShow = (on) => fig.classList.toggle('sand', on);
        if (
          sandPicture(fig.querySelector('canvas'), img, {
            key: fig.dataset.key,
            ink: ink ? rgb(ink) : undefined,
            live,
            onShow,
          })
        )
          onShow(true);
      })().catch((err) => console.warn('sand picture failed', err));
    if (img.complete && img.naturalWidth) go();
    else img.addEventListener('load', go, { once: true });
  });
  observeOnce('.reveal', { threshold: 0.12, rootMargin: '0px 0px -6% 0px' }, (el) => el.classList.add('in'));
  document.documentElement.classList.add('reveal-on');
}

// ---- Landing hero animation (lazy-loads Three.js only on pages with #stage) ----
const stageEl = $('stage');
if (stageEl) import('./vendor/three.module.min.js').then((THREE) => bootHero(THREE, stageEl));
async function bootHero(THREE, stage) {
  const vec2s = (pts) => pts.map(([x, y]) => new THREE.Vector2(x, y));
  const HULL = vec2s([
    [0.19, -0.96],
    [0.245, -0.88],
    [0.295, -0.72],
    [0.328, -0.45],
    [0.34, -0.05],
    [0.336, 0.34],
    [0.302, 0.68],
    [0.232, 0.99],
    [0.138, 1.26],
    [0.052, 1.46],
    [0.008, 1.555],
    [0.0005, 1.57],
  ]);
  const hullR = (y) => {
    if (y <= HULL[0].y) return HULL[0].x;
    for (let i = 0; i < HULL.length - 1; i++)
      if (y <= HULL[i + 1].y) return lerp(HULL[i].x, HULL[i + 1].x, (y - HULL[i].y) / (HULL[i + 1].y - HULL[i].y || 1));
    return 0;
  };
  const arcLen = (xs, ys, out, n) => {
    out[0] = 0;
    for (let i = 1; i < n; i++) out[i] = out[i - 1] + Math.hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]);
  };
  const fillTangents = (n, xs, ys, txs, tys) => {
    for (let i = 0; i < n; i++) {
      const a = Math.max(0, i - 1),
        b = Math.min(n - 1, i + 1),
        dx = xs[b] - xs[a],
        dy = ys[b] - ys[a],
        l = Math.hypot(dx, dy) || 1;
      txs[i] = dx / l;
      tys[i] = dy / l;
    }
  };
  const bisectIdx = (a, hi, v) => {
    let lo = 0;
    while (hi - lo > 1) {
      const m = (lo + hi) >> 1;
      if (a[m] < v) lo = m;
      else hi = m;
    }
    return lo;
  };
  const bisect = (lo, hi, n, pred) => {
    for (let j = 0, m; j < n; j++) [lo, hi] = pred((m = (lo + hi) / 2)) ? [m, hi] : [lo, m];
    return [lo, hi];
  };
  const packCloud = (keys, cols = keys.map(() => [])) => ({
    push: (...v) => v.forEach((x, i) => cols[i].push(x)),
    done: () => ({ n: cols[0].length, ...Object.fromEntries(keys.map((k, i) => [k, Float32Array.from(cols[i])])) }),
  });
  const stdMat = (color, metalness, roughness, envMapIntensity) =>
    new THREE.MeshStandardMaterial({ color, metalness, roughness, envMapIntensity });
  const physMat = (p) => new THREE.MeshPhysicalMaterial(p),
    lathe = (pts, s) => new THREE.LatheGeometry(pts, s);
  const torus = (r, t, rs, ts) => new THREE.TorusGeometry(r, t, rs, ts);
  const addMesh = (parent, geom, mat, { pos, rot, scale, look } = {}) => {
    const m = new THREE.Mesh(geom, mat);
    if (pos) m.position.set(...pos);
    if (rot) m.rotation.set(...rot);
    if (scale) m.scale.set(...scale);
    if (look) m.lookAt(0, 0, 0);
    parent.add(m);
    return m;
  };
  const createStudioEnv = (r) => {
    const pmrem = new THREE.PMREMGenerator(r),
      scene = Object.assign(new THREE.Scene(), { background: new THREE.Color(0x000000) });
    for (const [w, h, col, k, pos] of [
      [2.2, 9.5, 0xffffff, 2.8, [-6.2, 2.2, 4.4]],
      [1.5, 8.5, 0xdcecff, 2.4, [6.4, 2.6, 3.8]],
      [5.5, 1.4, 0xfff3de, 1.6, [0.4, 7.2, 2.5]],
      [1.1, 5.5, 0xffd7a0, 1.15, [-4.5, -3.5, 5.2]],
      [1.4, 6.0, 0xc8deff, 1.3, [4.8, -1.8, -5.0]],
    ])
      addMesh(
        scene,
        new THREE.PlaneGeometry(w, h),
        new THREE.MeshBasicMaterial({ color: new THREE.Color(col).multiplyScalar(k), side: THREE.DoubleSide }),
        { pos, look: 1 },
      );
    const rt = pmrem.fromScene(scene, 0.035);
    pmrem.dispose();
    scene.traverse((o) => o.isMesh && [o.geometry, o.material].forEach((x) => x.dispose()));
    return rt;
  };
  const createRocketMesh = () => {
    const group = new THREE.Group(),
      S = 1024,
      [aC, rC, mC] = arr(3, () => mkCanvas(S, S)),
      ctxs = [aC, rC, mC].map((c) => c.getContext('2d'));
    const tex = (c) => new THREE.CanvasTexture(c);
    const grad = (y0, y1, stops) => {
      const g = ctxs[0].createLinearGradient(0, y0, 0, y1);
      stops.forEach(([k, c]) => g.addColorStop(k, c));
      return g;
    };
    for (const [y, h, ...fills] of [
      [0, S, '#eaedf2', '#5a5a5a', '#242424'],
      [
        0,
        S * 0.1,
        grad(0, S * 0.1, [
          [0, '#dde3ec'],
          [0.65, '#9ea8b8'],
          [1, '#303642'],
        ]),
        '#383838',
        '#e5e5e5',
      ],
      [
        S * 0.1,
        S * 0.12,
        grad(S * 0.1, S * 0.22, [
          [0, '#2a303c'],
          [0.5, '#1f242e'],
          [1, '#2d3440'],
        ]),
        '#484848',
        '#c8c8c8',
      ],
      [S * 0.22, S * 0.014, '#cfd7e2', '#2d2d2d', '#e8e8e8'],
      [S * 0.55, S * 0.055, '#292f3a', '#444444', '#d4d4d4'],
      [
        S * 0.82,
        S * 0.18,
        grad(S * 0.82, S, [
          [0, '#323845'],
          [0.5, '#20252f'],
          [1, '#161920'],
        ]),
        '#464646',
        '#d8d8d8',
      ],
    ])
      ctxs.forEach((c, idx) => Object.assign(c, { fillStyle: fills[idx] }).fillRect(0, y, S, h));
    for (const [strokeStyle, lineWidth, segs] of [
      ['rgba(20, 26, 36, 0.22)', 2, [0.33, 0.44, 0.71, 0.82].map((f) => [0, S * f, S, S * f])],
      ['rgba(20, 26, 36, 0.12)', 1.5, arr(8, (i) => [(i / 8) * S, S * 0.235, (i / 8) * S, S * 0.82])],
    ]) {
      Object.assign(ctxs[0], { strokeStyle, lineWidth }).beginPath();
      for (const [x0, y0, x1, y1] of segs) {
        ctxs[0].moveTo(x0, y0);
        ctxs[0].lineTo(x1, y1);
      }
      ctxs[0].stroke();
    }
    const map = Object.assign(tex(aC), { colorSpace: THREE.SRGBColorSpace, anisotropy: 4 }),
      vp = new THREE.Group();
    addMesh(
      group,
      lathe(new THREE.SplineCurve(HULL).getPoints(72), 96),
      physMat({
        map,
        roughnessMap: tex(rC),
        metalnessMap: tex(mC),
        metalness: 0.92,
        roughness: 0.82,
        clearcoat: 0.42,
        clearcoatRoughness: 0.24,
        specularIntensity: 1,
        envMapIntensity: 1.75,
      }),
    );
    vp.position.set(0, 0.46, 0.315);
    vp.rotation.x = -0.08;
    addMesh(vp, torus(0.105, 0.021, 20, 48), stdMat(0xcbd3df, 0.96, 0.18, 2));
    addMesh(
      vp,
      new THREE.SphereGeometry(0.102, 32, 16, 0, TAU, 0, Math.PI * 0.48),
      physMat({
        color: 0x0c1b2e,
        emissive: 0x163252,
        emissiveIntensity: 0.45,
        metalness: 0.1,
        roughness: 0.04,
        clearcoat: 1,
        clearcoatRoughness: 0.03,
        specularIntensity: 1,
        envMapIntensity: 2.4,
      }),
      { rot: [Math.PI / 2, 0, 0], scale: [1, 1, 0.36], pos: [0, 0, -0.008] },
    );
    group.add(vp);
    const finShape = new THREE.Shape()
      .moveTo(0.24, -0.18)
      .bezierCurveTo(0.46, -0.44, 0.65, -0.76, 0.7, -1.1)
      .lineTo(0.57, -1.15)
      .bezierCurveTo(0.44, -0.96, 0.32, -0.88, 0.21, -0.9)
      .closePath();
    const finGeom = new THREE.ExtrudeGeometry(finShape, {
        depth: 0.028,
        bevelEnabled: true,
        bevelThickness: 0.012,
        bevelSize: 0.01,
        bevelSegments: 4,
        curveSegments: 24,
      }).translate(0, 0, -0.014),
      finMat = stdMat(0x272d38, 0.88, 0.26, 1.85),
      nozzleMat = stdMat(0x2d313a, 0.94, 0.3, 1.7);
    for (const a of [0, TAU / 3, -TAU / 3]) addMesh(group, finGeom, finMat, { rot: [0, Math.PI / 2 + a, 0] });
    const nPts = [
      [0.095, -1],
      [0.145, -1.12],
      [0.202, -1.3],
      [0.222, -1.3],
      [0.205, -1.24],
      [0.155, -1.1],
      [0.115, -1.01],
      [0.145, -0.94],
    ];
    addMesh(group, lathe(vec2s(nPts), 64), nozzleMat);
    for (const [ry, rr] of [
      [-1.08, 0.146],
      [-1.16, 0.181],
      [-1.24, 0.208],
    ])
      addMesh(group, torus(rr, 0.0075, 10, 48), nozzleMat, { rot: [Math.PI / 2, 0, 0], pos: [0, ry, 0] });
    return group;
  };
  const T = { bulbIn: 0.1, bulbOn: 0.8, streamStart: 0.95, rocketGo: 0.9, threadEnd: 6.6, land: 7.0, done: 8.0 };
  const ROCKET_GO = T.rocketGo,
    SCALABLE = 4,
    ROCKET_UNITS = 2.95,
    WIND = { x: 0.92, y: -0.39 },
    MAXP = 260000,
    PACE_DT = 1 / 120;
  const INK = [1, 0.95, 0.86],
    WHITE = [1, 0.97, 0.9],
    SUN = [1, 0.83, 0.29],
    TANG = [1, 0.45, 0.25];
  const headline = $('headline'),
    words = [...headline.querySelectorAll('.w')],
    growLetters = [...words[SCALABLE].querySelectorAll('b')];
  const glCanvas = $('gl'),
    hudCanvas = $('hud'),
    hctx = hudCanvas.getContext('2d'),
    hudEls = [...document.querySelectorAll('.hud')],
    cue = $('cue');
  document.documentElement.classList.add('js');
  for (const el of words) el.insertAdjacentHTML('beforeend', '<i class="bl" aria-hidden="true"></i>');
  const qT = parseFloat(new URLSearchParams(location.search).get('t')),
    FIXED_T = Number.isFinite(qT) ? qT : null;
  const PP = new Float32Array(MAXP * 3),
    PC = new Float32Array(MAXP * 3),
    PS = new Float32Array(MAXP);
  let STILL = false,
    np = 0,
    renderer = null,
    pscene,
    pcam,
    pgeom,
    pmat;
  if (
    !warnTry('WebGL unavailable: words only', () => {
      renderer = new THREE.WebGLRenderer({
        canvas: glCanvas,
        alpha: true,
        antialias: false,
        powerPreference: 'high-performance',
      });
      renderer.setClearColor(0x000000, 0);
      [pscene, pcam, pgeom] = [
        new THREE.Scene(),
        new THREE.OrthographicCamera(0, 1, 0, 1, -1, 1),
        new THREE.BufferGeometry(),
      ];
      for (const [name, a, n] of [
        ['position', PP, 3],
        ['pcolor', PC, 3],
        ['psize', PS, 1],
      ])
        pgeom.setAttribute(name, new THREE.BufferAttribute(a, n).setUsage(THREE.DynamicDrawUsage));
      pmat = new THREE.ShaderMaterial({
        uniforms: { uDpr: { value: 1 } },
        vertexShader:
          'attribute vec3 pcolor; attribute float psize; uniform float uDpr; varying vec3 vC;\n' +
          'void main(){ vC=pcolor; gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.0); gl_PointSize=psize*uDpr; }',
        fragmentShader:
          'varying vec3 vC;\nvoid main(){ vec2 q=gl_PointCoord-0.5; float a=clamp(1.0-dot(q,q)*4.0,0.0,1.0); a*=a; gl_FragColor=vec4(vC*a,a); }',
        transparent: true,
        depthTest: false,
        depthWrite: false,
        blending: THREE.CustomBlending,
        blendSrc: THREE.OneFactor,
        blendDst: THREE.OneFactor,
      });
      pscene.add(Object.assign(new THREE.Points(pgeom, pmat), { frustumCulled: false }));
    })
  )
    renderer = null;
  const gusts = [],
    G = [],
    CAP = 12000,
    TAGS = { 2: '02  IDEA', 4: '03  SCALE', 6: '04  SHIP' };
  const BULB_KEYS = [
    [0, 0],
    [0.06, 0.45],
    [0.12, 0.1],
    [0.24, 0.7],
    [0.32, 0.3],
    [0.6, 1],
  ];
  let BP = null,
    RP = null,
    WS = [],
    W = 0,
    H = 0,
    DPR = 1,
    L = null,
    N = 0,
    M = 0;
  const [QX, QY, QTX, QTY, TP, PIN, TX, TY, AR, X, Y, AL] = arr(12, () => new Float32Array(CAP)),
    [QS, QR, S, D] = arr(4, () => new Float64Array(CAP));
  const tmp = { x: 0, y: 0 },
    SP = {},
    head = { x: 0, y: 0 },
    GP = { x: 0, y: 0 },
    RQ = {},
    RO = { x: 0, y: 0, a: 1 };

  function emit(x, y, r, g, b, size, h) {
    if (np >= MAXP) return;
    for (let i = 0; i < G.length; i++) {
      const q = G[i],
        dx = x - q.x,
        dy = y - q.y;
      if (dx > q.reach || dx < -q.reach || dy > q.reach || dy < -q.reach) continue;
      const d2 = dx * dx + dy * dy;
      if (d2 > q.reach2) continue;
      const f = q.f * Math.exp(-d2 * q.inv) * (0.45 + 1.1 * h),
        s = (h - 0.5) * 0.9;
      x += (q.dx - q.dy * s) * f;
      y += (q.dy + q.dx * s) * f;
    }
    const o = np * 3;
    PP[o] = x;
    PP[o + 1] = y;
    PC[o] = r;
    PC[o + 1] = g;
    PC[o + 2] = b;
    PS[np++] = size;
  }
  const emitCol = (x, y, c, a, size, h) => emit(x, y, c[0] * a, c[1] * a, c[2] * a, size, h);
  function sampleBulb(img) {
    const w = 290,
      h = 396,
      x = ctx2d(mkCanvas(w, h));
    x.drawImage(img, 0, 0, w, h);
    const d = x.getImageData(0, 0, w, h).data,
      out = packCloud(['x', 'y', 'r', 'g', 'b', 'l', 'h']);
    let n = 0;
    scanPx(w, h, (i, j, idx) => {
      const o = idx * 4,
        r = d[o] / 255,
        g = d[o + 1] / 255,
        b = d[o + 2] / 255,
        l = lum3(r, g, b),
        m = Math.max(r, g, b) || 1;
      if (l >= 0.045)
        for (let k = Math.min(1.6, l * 1.5); k > 0; k -= 1, n++)
          if (hash(n * 7 + 11) < k)
            out.push(i + hash(n * 7 + 12), j + hash(n * 7 + 13), r / m, g / m, b / m, l, hash(n * 7 + 14));
    });
    BP = out.done();
  }
  function sampleRocket() {
    if (!renderer) return;
    const ppu = 110,
      x0 = -1.1,
      x1 = 1.1,
      y0 = -1.5,
      y1 = 1.85,
      RW = Math.round((x1 - x0) * ppu),
      RH = Math.round((y1 - y0) * ppu);
    const envRT = createStudioEnv(renderer),
      scene = Object.assign(new THREE.Scene(), { environment: envRT.texture }),
      rocket = createRocketMesh();
    rocket.rotation.set(0.08, -0.5, 0);
    scene.add(rocket);
    const cam = new THREE.OrthographicCamera(x0, x1, y1, y0, 0.1, 100),
      rt = new THREE.WebGLRenderTarget(RW, RH),
      buf = new Uint8Array(RW * RH * 4);
    cam.position.set(0, 0, 20);
    renderer.setRenderTarget(rt);
    renderer.clear();
    renderer.render(scene, cam);
    renderer.readRenderTargetPixels(rt, 0, 0, RW, RH, buf);
    renderer.setRenderTarget(null);
    for (const x of [rt, envRT]) x.dispose();
    rocket.traverse((o) => {
      o.geometry?.dispose();
      for (const m of [].concat(o.material || [])) {
        Object.values(m).forEach((v) => v?.isTexture && v.dispose());
        m.dispose();
      }
    });
    const out = packCloud(['x', 'y', 'r', 'g', 'b', 'h']);
    scanPx(RW, RH, (i, j, n) => {
      const o = n * 4,
        a = buf[o + 3] / 255;
      if (a < 0.3) return;
      const r = (buf[o] / 255) ** 0.45,
        g = (buf[o + 1] / 255) ** 0.45,
        b = (buf[o + 2] / 255) ** 0.45,
        l = lum3(r, g, b);
      if (hash(n * 5 + 3) < a * (0.32 + 0.68 * l) * 0.95) {
        const v = 0.16 + 0.84 * l,
          m = Math.max(r, g, b) || 1;
        out.push(
          x0 + (i + hash(n * 5 + 4)) / ppu,
          y0 + (j + hash(n * 5 + 5)) / ppu,
          (r / m) * v,
          (g / m) * v,
          (b / m) * v,
          hash(n * 5 + 6),
        );
      }
    });
    RP = out.done();
  }
  function sampleWords() {
    const c = document.createElement('canvas'),
      x = ctx2d(c),
      fontOf = (s) => `${s.fontStyle} ${s.fontWeight} ${s.fontSize} ${s.fontFamily}`;
    WS = L.wd.map((d, wi) => {
      const el = words[wi],
        cs = getComputedStyle(el),
        pad = Math.ceil(d.fs * 0.3);
      const cw = Math.ceil(d.w + pad * 2),
        ch = Math.ceil(d.h + pad * 2),
        ls = cs.letterSpacing === 'normal' ? 0 : parseFloat(cs.letterSpacing) || 0;
      Object.assign(c, { width: cw, height: ch });
      Object.assign(x, { font: fontOf(cs), fillStyle: '#fff', textBaseline: 'alphabetic' });
      const text = el.textContent.trim(),
        by = d.bl - d.y0 + pad,
        letters = el.querySelectorAll('b');
      if (letters.length)
        for (const b of letters)
          Object.assign(x, { font: fontOf(getComputedStyle(b)) }).fillText(
            b.textContent,
            b.getBoundingClientRect().left - d.x0 + pad,
            by,
          );
      else if ('letterSpacing' in x) Object.assign(x, { letterSpacing: `${ls}px` }).fillText(text, pad, by);
      else
        for (let i = 0; i < text.length; i++)
          x.fillText(text[i], pad + x.measureText(text.slice(0, i)).width + i * ls, by);
      const data = x.getImageData(0, 0, cw, ch).data,
        out = packCloud(['x', 'y', 'h']),
        dens = clamp(1.25 - d.fs / 160, 0.45, 1),
        base = wi * 1000003 + 1;
      scanPx(cw, ch, (i, j, idx) => {
        const a = data[idx * 4 + 3] / 255,
          n = base + idx;
        if (a >= 0.3 && hash(n * 3 + 1) <= a * dens)
          out.push(d.x0 - pad + i + hash(n * 3 + 2), d.y0 - pad + j + hash(n * 3 + 3), hash(n * 3 + 4));
      });
      return out.done();
    });
  }
  const rotPt = (ox, oy, dx, dy, rot, c = Math.cos(rot), s = Math.sin(rot)) => ({
    x: ox + dx * c - dy * s,
    y: oy + dx * s + dy * c,
  });
  const bulbPt = (lx, ly) => rotPt(L.bulb.x, L.bulb.y, (lx - 145) * L.bulb.s, (ly - 198) * L.bulb.s, L.bulb.rot);
  const rocketPt = (r, lx, ly) => rotPt(r.x, r.y, lx * L.U, -ly * L.U, r.rot);
  const bezier = (P, k, u = 1 - k) => ({
    x: u ** 3 * P[0].x + 3 * u * u * k * P[1].x + 3 * u * k * k * P[2].x + k ** 3 * P[3].x,
    y: u ** 3 * P[0].y + 3 * u * u * k * P[1].y + 3 * u * k * k * P[2].y + k ** 3 * P[3].y,
  });
  const cruise = (k, a = 0.15, d = 0.25, v = 1 / (1 - a / 2 - d / 2)) =>
    k <= 0
      ? 0
      : k >= 1
        ? 1
        : k < a
          ? (v * k * k) / (2 * a)
          : k <= 1 - d
            ? v * (k - a / 2)
            : 1 - (v * (1 - k) ** 2) / (2 * d);
  const makePoly = (pts) => {
    const n = pts.length,
      [x, y, s, tx, ty] = arr(5, () => new Float64Array(n));
    for (let i = 0; i < n; i++) [x[i], y[i]] = [pts[i].x, pts[i].y];
    arcLen(x, y, s, n);
    fillTangents(n, x, y, tx, ty);
    return { n, x, y, s, tx, ty };
  };
  const polyAt = (P, s, out) => {
    s = clamp(s, 0, P.s[P.n - 1]);
    const lo = bisectIdx(P.s, P.n - 1, s),
      hi = lo + 1,
      q = P.s[hi] > P.s[lo] ? (s - P.s[lo]) / (P.s[hi] - P.s[lo]) : 0;
    const tx = lerp(P.tx[lo], P.tx[hi], q),
      ty = lerp(P.ty[lo], P.ty[hi], q),
      l = Math.hypot(tx, ty) || 1;
    out.x = lerp(P.x[lo], P.x[hi], q);
    out.y = lerp(P.y[lo], P.y[hi], q);
    out.tx = tx / l;
    out.ty = ty / l;
    return out;
  };
  const rocketState = (t) => {
    const { flight, climbLen, sMerge, rocketPx } = L,
      s = cruise(prog(T.rocketGo, T.land, t), 0.12, 0.6) * flight.s[flight.n - 1];
    const q = polyAt(flight, s, RQ),
      onRail = s - climbLen,
      h = smooth(T.land - 0.2, T.land + 1.4, t);
    return {
      x: q.x + Math.sin(t * 1.2) * 2.4 * h,
      y: q.y + Math.sin(t * 1.7 + 0.6) * 3.4 * h,
      rot: Math.atan2(q.tx, -q.ty) + Math.sin(t) * 0.015 * h,
      thrust:
        0.85 * smooth(T.rocketGo - 0.3, T.rocketGo + 0.2, t) * lerp(1, 0.4, smooth(T.land - 0.5, T.land + 0.9, t)),
      railS: sMerge + onRail,
      m: smooth(-rocketPx * 0.9, rocketPx * 0.1, onRail),
    };
  };
  const mergedAt = () => bisect(T.rocketGo, T.land, 24, (m) => rocketState(m).m < 1)[1];
  const catmull = (p0, p1, p2, p3, k, out) => {
    const d = (a, b) => Math.max(1e-3, Math.sqrt(Math.hypot(b.x - a.x, b.y - a.y))),
      t1 = d(p0, p1),
      t2 = t1 + d(p1, p2),
      t3 = t2 + d(p2, p3);
    const t = t1 + (t2 - t1) * k,
      m = (a, b, ta, tb, q = (t - ta) / (tb - ta)) => [lerp(a[0], b[0], q), lerp(a[1], b[1], q)];
    const a1 = m([p0.x, p0.y], [p1.x, p1.y], 0, t1),
      a2 = m([p1.x, p1.y], [p2.x, p2.y], t1, t2),
      a3 = m([p2.x, p2.y], [p3.x, p3.y], t2, t3);
    [out.x, out.y] = m(m(a1, a2, 0, t2), m(a2, a3, t1, t3), t1, t2);
  };
  const smoothPath = (xs, ys, end, sigmaAt, keepAt) => {
    end = Math.min(end, N - 1);
    arcLen(xs, ys, AR, end + 1);
    for (let i = 0, len = AR[end]; i <= end; i++) {
      const sigma = sigmaAt(i),
        keep = keepAt(i, AR[i], len);
      if (sigma < 0.5 || keep >= 1) [TX[i], TY[i]] = [xs[i], ys[i]];
      else {
        let wx = 0,
          wy = 0,
          ws = 0;
        for (const [start, step] of [
          [i, -1],
          [i + 1, 1],
        ])
          for (let j = start; j >= 0 && j <= end && Math.abs(AR[j] - AR[i]) <= sigma * 2.5; j += step) {
            const d = (AR[j] - AR[i]) / sigma,
              w = Math.exp(-0.5 * d * d);
            wx += xs[j] * w;
            wy += ys[j] * w;
            ws += w;
          }
        [TX[i], TY[i]] = [lerp(wx / ws, xs[i], keep), lerp(wy / ws, ys[i], keep)];
      }
    }
    xs.set(TX.subarray(0, end + 1));
    ys.set(TY.subarray(0, end + 1));
  };
  function buildSpine() {
    const wp = [],
      anchors = [],
      add = (p, o = {}) => wp.push({ x: p.x, y: p.y, pin: 0, ...o }),
      W5 = L.wd;
    for (const [lx, ly] of [
      [145, 366],
      [144, 392],
      [168, 416],
      [226, 404],
      [318, 280],
      [340, 140],
    ])
      add(bulbPt(lx, ly));
    const ringR = (d) => ({ rx: d.w / 2 + d.fs * 0.45, ry: d.fs * 0.7 });
    const arc = (x, y0, y1, dir, r = (y1 - y0) / 2) =>
      arr(9, (j) => ({
        x: x + dir * r * 1.35 * Math.sin((j / 8) * Math.PI),
        y: y0 + r - r * Math.cos((j / 8) * Math.PI),
      }));
    const turnR = (a = W5[2], d = W5[SCALABLE], rr = ringR(d), y1 = d.cy + rr.ry, r = (y1 - a.cy) / 2) =>
      arc(Math.min(W - 10 - r * 1.35, Math.max(a.x0 + a.w + a.fs * 0.15, d.cx + rr.rx * 0.6)), a.cy, y1, 1);
    const turnL = (a = W5[3], b = W5[5], r = (b.cy - a.cy) / 2) =>
      arc(Math.max(10 + r * 1.35, Math.min(a.x0, b.x0) - a.fs * 0.05), a.cy, b.cy, -1);
    const ROUTE = [0, 1, 2, turnR, SCALABLE, 3, turnL, 5, 6];
    const at = (k) =>
      k === undefined
        ? { x: L.rail.x[0], y: L.rail.y[0] }
        : typeof k === 'function'
          ? k()[0]
          : { x: W5[k].cx, y: W5[k].cy };
    ROUTE.forEach((k, ri) => {
      if (typeof k === 'function') return k().forEach((q) => add(q, { pin: k === turnL ? 0.8 : 0.55 }));
      const d = W5[k];
      if (k === SCALABLE) {
        const { rx: rx0, ry: ry0 } = ringR(d),
          n = 24;
        for (let j = 0; j <= n; j++) {
          if (j === 3) anchors[k] = wp.length;
          const th = lerp(0.5 * Math.PI, 2.72 * Math.PI, j / n),
            g = 1 + 0.08 * (j / n);
          add(
            { x: d.cx + rx0 * g * Math.cos(th), y: d.cy + ry0 * g * Math.sin(th) },
            { pin: 0.55 * smooth(n, n - 4, j) },
          );
        }
        return;
      }
      const from = wp[wp.length - 1],
        to = at(ROUTE[ri + 1]),
        len = Math.hypot(to.x - from.x, to.y - from.y) || 1;
      const ux = (to.x - from.x) / len,
        uy = (to.y - from.y) / len,
        half = Math.min(d.w * 0.16, len * 0.1);
      add({ x: d.cx - ux * half, y: d.cy - uy * half }, { pin: 0.3 });
      anchors[k] = wp.length - 1;
      add({ x: d.cx + ux * half, y: d.cy + uy * half }, { pin: 0.3 });
    });
    const rail = L.rail,
      total = rail.s[rail.n - 1],
      rn = Math.ceil(total / (0.16 * L.U)),
      q = {};
    for (let i = 0; i <= rn; i++)
      add(polyAt(rail, (total * i) / rn, q), {
        pin: smooth(0, L.rocketPx * 0.6, (total * i) / rn),
        sR: (total * i) / rn,
      });
    N = 0;
    const marks = [0];
    for (let i = 0; i < wp.length - 1; i++) {
      const p1 = wp[i],
        p2 = wp[i + 1],
        n = clamp(Math.ceil(Math.hypot(p2.x - p1.x, p2.y - p1.y) / 3), 2, 700);
      const p0 = i > 0 ? wp[i - 1] : { x: 2 * p1.x - p2.x, y: 2 * p1.y - p2.y };
      const p3 = i + 2 < wp.length ? wp[i + 2] : { x: 2 * p2.x - p1.x, y: 2 * p2.y - p1.y };
      for (let j = i === 0 ? 0 : 1; j <= n && N < CAP - 1; j++, N++) {
        const k = j / n;
        catmull(p0, p1, p2, p3, k, tmp);
        [QX[N], QY[N], PIN[N]] = [tmp.x, tmp.y, lerp(p1.pin, p2.pin, k)];
        QR[N] = p2.sR === undefined ? NaN : p1.sR === undefined ? (j === n ? p2.sR : NaN) : lerp(p1.sR, p2.sR, k);
      }
      marks.push(N - 1);
    }
    const sigFree = 90 * L.k,
      freeKeep = (i, a) => Math.max(PIN[i], 1 - smooth(0, sigFree * 1.2, a));
    for (let p = 0; p < 2; p++) smoothPath(QX, QY, N - 1, () => sigFree, freeKeep);
    smoothPath(
      QX,
      QY,
      N - 1,
      () => 18 * L.k,
      (i, a, len) => 1 - smooth(0, 30, Math.min(a, len - a)),
    );
    arcLen(QX, QY, QS, N);
    const first = QR.subarray(0, N).findIndex((v) => !Number.isNaN(v));
    for (let i = 0; i < first; i++) QR[i] = QR[first] - (QS[first] - QS[i]);
    fillTangents(N, QX, QY, QTX, QTY);
    return { marks, anchors };
  }
  function threadAt(px, py, tx, ty, sR, r, out) {
    out.x = px;
    out.y = py;
    out.a = 1;
    const U = L.U,
      ly = (sR - r.railS) / U;
    if (r.m <= 0 || ly < -4.7 || ly > 3.3) return out;
    const w = r.m * smooth(-3.4, -1.6, ly) * (1 - smooth(1.7, 3.2, ly)),
      ax = Math.sin(r.rot),
      ay = -Math.cos(r.rot);
    let x = px + (r.x + ax * ly * U - px) * w,
      y = py + (r.y + ay * ly * U - py) * w;
    const ux0 = tx + (ax - tx) * w,
      uy0 = ty + (ay - ty) * w,
      ul = Math.hypot(ux0, uy0) || 1,
      ux = ux0 / ul,
      uy = uy0 / ul;
    const rad = smoother(-4.6, -1.4, ly) * (0.88 - 0.14 * smooth(-1.3, 0.7, ly)) * (1 - smoother(0.3, 1.9, ly)) * r.m;
    if (rad > 1e-4) {
      const cx = (ly + 1.45) / 0.35,
        ph = (-0.25 + 0.42 * 0.35 * (cx > 30 ? cx : Math.log1p(Math.exp(cx)))) * TAU;
      const sn = Math.sin(ph),
        cs = Math.cos(ph),
        off = -rad * U * sn,
        along = -0.1 * rad * U * cs;
      x += -uy * off + ux * along;
      y += ux * off + uy * along;
      const back = smooth(0, 0.4, -cs) * smooth(-1.5, -1.2, ly) * (1 - smooth(1.45, 1.62, ly));
      if (back > 0) {
        const hull = hullR(ly) + 0.3 * (1 - smooth(-0.9, -0.3, ly));
        out.a = 1 - 0.8 * back * r.m * (1 - smooth(hull, hull + 0.15, Math.abs(rad * sn)));
      }
    }
    out.x = x;
    out.y = y;
    return out;
  }
  function posAt(sig, r, out) {
    const lo = sig <= 0 ? 0 : sig >= QS[N - 1] ? N - 2 : bisectIdx(QS, N - 1, sig),
      hi = lo + 1;
    const q = clamp((sig - QS[lo]) / (QS[hi] - QS[lo] || 1), 0, 1);
    SP.x = lerp(QX[lo], QX[hi], q);
    SP.y = lerp(QY[lo], QY[hi], q);
    SP.tx = lerp(QTX[lo], QTX[hi], q);
    SP.ty = lerp(QTY[lo], QTY[hi], q);
    SP.r = lerp(QR[lo], QR[hi], q);
    return threadAt(SP.x, SP.y, SP.tx, SP.ty, SP.r, r, out);
  }
  function paceHead() {
    const t0 = T.streamStart,
      n = Math.ceil((T.threadEnd - t0) / PACE_DT),
      len = QS[N - 1];
    const rs = arr(n + 1, (k) => rocketState(t0 + k * PACE_DT)),
      a = {},
      b = {};
    let tNear = T.threadEnd;
    const run = (V, sig) => {
      let s = 0;
      tNear = T.threadEnd;
      for (let k = 0; k < n; k++) {
        if (sig) sig[k] = Math.min(s, len);
        const want = V * Math.sin((Math.PI * (k + 0.5)) / n) * PACE_DT;
        posAt(s, rs[k], a);
        if (tNear === T.threadEnd && SP.r > rs[k].railS - 4.8 * L.U) tNear = t0 + k * PACE_DT;
        let hi = want * 1.6 + 0.01;
        for (let j = 0; j < 6 && Math.hypot(posAt(s + hi, rs[k + 1], b).x - a.x, b.y - a.y) < want; j++) hi *= 2;
        const [loB, hiB] = bisect(
          0,
          hi,
          14,
          (mid) => Math.hypot(posAt(s + mid, rs[k + 1], b).x - a.x, b.y - a.y) < want,
        );
        s += (loB + hiB) / 2;
      }
      if (sig) sig[n] = len;
      return s;
    };
    const [, hiV] = bisect(0, (len / (T.threadEnd - t0)) * 6, 22, (mid) => run(mid, null) < len),
      sig = new Float64Array(n + 1);
    run(hiV, sig);
    for (let i = 0, k = 0; i < N; i++) {
      while (k < n - 1 && sig[k + 1] < QS[i]) k++;
      TP[i] = t0 + (k + clamp((QS[i] - sig[k]) / (sig[k + 1] - sig[k] || 1), 0, 1)) * PACE_DT;
    }
    return { sig, n, tNear };
  }
  function measure() {
    [DPR, W, H] = [getDpr(), stage.clientWidth, stage.clientHeight];
    Object.assign(hudCanvas, { width: Math.round(W * DPR), height: Math.round(H * DPR) });
    if (renderer) {
      renderer.setPixelRatio(DPR);
      renderer.setSize(W, H, false);
      Object.assign(pcam, { left: 0, right: W, top: 0, bottom: H });
      pcam.updateProjectionMatrix();
      pmat.uniforms.uDpr.value = DPR;
    }
    const vmin = Math.min(W, H),
      k = clamp(vmin / 900, 0.6, 1.25),
      tall = W / H < 0.85,
      margin = clamp(W * 0.035, 16, 60);
    const bulbH = clamp(vmin * 0.37, 150, 340),
      ps = (bulbH * 1.38) / 396,
      rot = (-12 * Math.PI) / 180;
    const bulb = { x: Math.max(W * 0.09, 120 * ps + 8), y: H - 205 * ps - Math.max(H * 0.03, 16), s: ps, rot };
    const rocketPx = clamp(vmin * 0.28, 120, 260),
      U = rocketPx / ROCKET_UNITS,
      hdg = (36 * Math.PI) / 180;
    const end = { x: W - margin - rocketPx * 0.3, y: margin + rocketPx * 0.5 },
      dir = { x: Math.sin(hdg), y: -Math.cos(hdg) };
    const left = tall ? Math.max(margin, W * 0.07) : Math.max(W * 0.25, bulb.x + 150 * ps + 24);
    const fs = tall ? Math.min(W * 0.11, (W - left - margin) / 9.1) : Math.min((W - left - margin) / 10.2, H * 0.105);
    headline.classList.add('measuring');
    Object.assign(headline.style, { fontSize: `${fs}px`, left: `${left}px`, width: `${W - left - margin}px` });
    const hh = headline.offsetHeight;
    headline.style.top = `${
      tall
        ? Math.max(H * 0.25, margin + rocketPx * 1.15)
        : clamp((H - hh) / 2 + H * 0.02, margin + rocketPx * 0.9, H - hh - margin)
    }px`;
    const sb = stage.getBoundingClientRect();
    const wd = words.map((el) => {
      const q = el.getBoundingClientRect(),
        bl = el.querySelector('.bl').getBoundingClientRect().top - sb.top;
      const x0 = q.left - sb.left,
        y0 = q.top - sb.top,
        wfs = parseFloat(getComputedStyle(el).fontSize);
      return {
        x0,
        y0,
        w: q.width,
        h: q.height,
        fs: wfs,
        bl,
        cx: x0 + q.width / 2,
        cy: bl - wfs * 0.3,
        tAt: 1e9,
        on: 0,
      };
    });
    const sol = wd[wd.length - 1],
      r0 = { x: sol.x0 + sol.w + sol.fs * 0.3, y: sol.cy },
      dr = Math.hypot(end.x - r0.x, end.y - r0.y);
    const railCurve = [
        r0,
        { x: Math.min(r0.x + dr * 0.24, W - margin - U), y: r0.y - dr * (tall ? 0.22 : 0.1) },
        { x: end.x - dir.x * dr * 0.5, y: end.y - dir.y * dr * 0.5 },
        end,
      ],
      ext = rocketPx * 1.4 + Math.max(W, H) * 0.12;
    const rail = makePoly([
      ...arr(161, (i) => bezier(railCurve, i / 160)),
      ...arr(16, (i) => ({ x: end.x + dir.x * ext * ((i + 1) / 16), y: end.y + dir.y * ext * ((i + 1) / 16) })),
    ]);
    const railLand = rail.s[160],
      sMerge = railLand * 0.5,
      MP = polyAt(rail, sMerge, {});
    const a0 = { x: Math.min(MP.x + rocketPx * 0.45, W - U * 1.2), y: H + rocketPx * 0.8 },
      da = Math.hypot(MP.x - a0.x, MP.y - a0.y);
    const climb = [a0, { x: a0.x, y: a0.y - da * 0.4 }, { x: MP.x - MP.tx * da * 0.4, y: MP.y - MP.ty * da * 0.4 }, MP];
    const flight = makePoly([
      ...arr(80, (i) => bezier(climb, i / 80)),
      ...arr(61, (i) => polyAt(rail, lerp(sMerge, railLand, i / 60), {})),
    ]);
    L = { k, wd, bulb, bulbH, rocketPx, U, rail, flight, climbLen: flight.s[80], sMerge };
    const { marks, anchors } = buildSpine();
    T.rocketGo = ROCKET_GO;
    L.pace = paceHead();
    for (let pass = 0; pass < 2; pass++) {
      const tNear = L.pace.tNear - 0.1;
      if (mergedAt() <= tNear) break;
      T.rocketGo = bisect(ROCKET_GO - 4, T.rocketGo, 20, (mid) => {
        T.rocketGo = mid;
        return mergedAt() <= tNear;
      })[0];
      L.pace = paceHead();
    }
    wd.forEach((d, i) => (d.tAt = TP[marks[anchors[i]]]));
    sampleWords();
    headline.classList.remove('measuring');
  }
  const bulbPower = (t, ft = t - T.bulbOn) => {
    if (ft <= 0) return 0;
    if (ft >= 0.6) return 0.975 + 0.025 * Math.sin(t * 9.1) * Math.sin(t * 3.7);
    for (let i = 1; i < BULB_KEYS.length; i++)
      if (ft <= BULB_KEYS[i][0])
        return lerp(BULB_KEYS[i - 1][1], BULB_KEYS[i][1], prog(BULB_KEYS[i - 1][0], BULB_KEYS[i][0], ft));
    return 1;
  };
  const gathered = (x, y, g, h, reach) => {
    const u = g >= 1 ? 0 : 1 - g,
      dist = u * u * reach * (0.25 + 1.5 * h),
      side = g >= 1 ? 0 : Math.sin(g * Math.PI) * (h - 0.5) * reach * 0.35;
    GP.x = x + WIND.x * dist - WIND.y * side;
    GP.y = y + WIND.y * dist + WIND.x * side;
    return GP;
  };
  const FLAME = 4500,
    flameStates = new Map(),
    sgn = (v) => (v < 0 ? '−' : '+') + Math.abs(v).toFixed(2);
  const ATTRS = [
      ['position', 3],
      ['pcolor', 3],
      ['psize', 1],
    ],
    CORNERS = [
      [-1, -1],
      [1, -1],
      [1, 1],
      [-1, 1],
    ],
    TAG_ENTRIES = Object.entries(TAGS);
  const HUD_STYLE = {
    strokeStyle: '#ecece8',
    fillStyle: '#ecece8',
    lineWidth: 1,
    font: '500 10px Inter, -apple-system, sans-serif',
    textBaseline: 'middle',
  };
  function render(t) {
    np = 0;
    G.length = 0;
    stepGusts(gusts, performance.now() / 1000, gusts.length, (g, f, R) =>
      G.push({ x: g.x, y: g.y, dx: g.dx, dy: g.dy, f, reach: 2.4 * R, reach2: 5.76 * R * R, inv: 1 / (2 * R * R) }),
    );
    for (const el of hudEls) el.classList.toggle('visible', t > 0.3);
    cue?.classList.toggle('visible', t > T.done);
    if (BP) {
      const p = bulbPower(t),
        b = L.bulb,
        c = Math.cos(b.rot),
        s = Math.sin(b.rot),
        reach = 260 * L.k;
      for (let i = 0; i < BP.n; i++) {
        const h = BP.h[i],
          g = outCubic(prog(T.bulbIn + h * 0.5, T.bulbIn + 0.8 + h * 0.5, t));
        if (g <= 0) continue;
        const dx = (BP.x[i] - 145) * b.s,
          dy = (BP.y[i] - 198) * b.s,
          l = BP.l[i];
        const pt = gathered(b.x + dx * c - dy * s, b.y + dx * s + dy * c, g, h, reach);
        const a =
          lerp(0.07 + 0.3 * l, (0.12 + 0.75 * l) * (0.92 + 0.08 * Math.sin(t * 6 + h * 40)), p) * (0.4 + 0.6 * g);
        emit(
          pt.x,
          pt.y,
          lerp(0.86, BP.r[i], p) * a,
          lerp(0.88, BP.g[i], p) * a,
          lerp(0.92, BP.b[i], p) * a,
          l > 0.75 && p > 0 ? 1.7 : 1.25,
          h,
        );
      }
    }
    const r = rocketState(t);
    let sig = -1,
      sHead = -1,
      wound = 0;
    if (t >= T.streamStart) {
      const { sig: sg, n } = L.pace,
        k = Math.min((t - T.streamStart) / PACE_DT, n),
        i = Math.min(Math.floor(k), n - 1);
      sig = lerp(sg[i], sg[i + 1], k - i);
    }
    M = 0;
    if (sig > 0) {
      for (; M < N && QS[M] < sig; M++) {
        threadAt(QX[M], QY[M], QTX[M], QTY[M], QR[M], r, RO);
        X[M] = RO.x;
        Y[M] = RO.y;
        AL[M] = RO.a;
        D[M] = QS[M];
      }
      posAt(sig, r, RO);
      X[M] = head.x = RO.x;
      Y[M] = head.y = RO.y;
      AL[M] = RO.a;
      D[M++] = sig;
      arcLen(X, Y, S, M);
      sHead = S[M - 1];
      wound = r.m * prog(-1.5, 1.6, (SP.r - r.railS) / L.U);
    }
    const tg = L.wd[SCALABLE].tAt + 0.5;
    growLetters.forEach((b, j) => {
      const g = inOutSine(prog(tg + j * 0.07, tg + 1 + j * 0.07, t)).toFixed(3);
      if (b._g !== g) b.style.setProperty('--g', (b._g = g));
    });
    L.wd.forEach((d, wi) => {
      d.on = renderer ? smooth(d.tAt + 0.45, d.tAt + 1.05, t) : smooth(d.tAt - 0.3, d.tAt + 0.5, t);
      const v = d.on.toFixed(3),
        P = WS[wi],
        fade = 1 - d.on;
      if (words[wi]._o !== v) words[wi].style.opacity = words[wi]._o = v;
      if (!P || fade <= 0.02 || t < d.tAt - 0.6) return;
      for (let i = 0; i < P.n; i++) {
        const h = P.h[i],
          g = outCubic(prog(d.tAt - 0.45 + h * 0.4, d.tAt + 0.35 + h * 0.4, t));
        if (g <= 0) continue;
        const pt = gathered(P.x[i], P.y[i], g, h, 220 * L.k);
        emitCol(pt.x, pt.y, INK, (0.25 + 0.55 * g) * smooth(0, 0.25, g) * fade, 1.2, h);
      }
    });
    if (sHead > 0 && M >= 2) {
      const k = L.k,
        sp = 0.55,
        dEnd = D[M - 1];
      for (let n = 0, d = 0, i = 1; d < dEnd; n++, d = n * sp) {
        while (i < M - 1 && D[i] < d) i++;
        const j = i - 1,
          span = D[i] - D[j] || 1,
          seg = S[i] - S[j] || 1,
          stretch = seg / span;
        const nx = -(Y[i] - Y[j]) / seg,
          ny = (X[i] - X[j]) / seg;
        for (let e = 0; e < 4 && e < stretch; e++) {
          const fill = e === 0 ? 1 : clamp(stretch - e, 0, 1),
            q = clamp((d + (e ? hash(n * 7 + e) * sp : 0) - D[j]) / span, 0, 1);
          const x = lerp(X[j], X[i], q),
            y = lerp(Y[j], Y[i], q),
            m = n * 4 + e * 977;
          const h1 = hash(m + 1),
            h2 = hash(m + 2),
            h3 = hash(m + 3),
            h4 = hash(m + 4),
            gauss = (h1 + h2 + h3 - 1.5) * 2;
          let a = fill * lerp(AL[j], AL[i], q);
          const lead = sHead - lerp(S[j], S[i], q);
          if (lead < 36) a *= 1 + 0.9 * (1 - lead / 36) ** 2;
          emitCol(x + nx * gauss * 0.6 * k, y + ny * gauss * 0.6 * k, INK, 0.9 * a, 1.35, h4);
          if (h3 < 0.4) emitCol(x + nx * gauss * 2.6 * k, y + ny * gauss * 2.6 * k, INK, 0.3 * a, 1.2, h3);
          if (h4 < 0.55) {
            const age = t - lerp(TP[j], i < M - 1 ? TP[i] : t, q);
            if (age > 0) {
              const period = 2.4 + 2.2 * h2,
                u = (age % period) / period;
              const dr = u ** 1.4 * (16 + 70 * h3) * k,
                spread = gauss * (1.5 + 14 * u) * k,
                la = 0.6 * a * smooth(0, 0.06, u) * (1 - u) ** 1.6;
              if (la > 0.004) emitCol(x + WIND.x * dr + nx * spread, y + WIND.y * dr + ny * spread, INK, la, 1.1, h1);
            }
          }
        }
      }
    }
    if (t > T.rocketGo - 0.3) {
      if (RP) {
        const c = Math.cos(r.rot),
          s = Math.sin(r.rot),
          U = L.U,
          lit = smooth(0.25, 1, wound),
          near = sHead > 0,
          hr = 1 / (2 * (L.rocketPx * 0.28) ** 2);
        for (let i = 0; i < RP.n; i++) {
          const dx = RP.x[i] * U,
            dy = -RP.y[i] * U,
            x = r.x + dx * c - dy * s,
            y = r.y + dx * s + dy * c;
          let v = 0.16 + 1.05 * lit;
          if (near) v += 0.55 * (1 - lit) * Math.exp(-((x - head.x) ** 2 + (y - head.y) ** 2) * hr);
          emit(x, y, RP.r[i] * v, RP.g[i] * v, RP.b[i] * v, 1.3, RP.h[i]);
        }
      }
      flameStates.clear();
      for (let i = 0; i < FLAME; i++) {
        const h1 = hash(i * 3 + 101),
          h2 = hash(i * 3 + 102),
          h3 = hash(i * 3 + 103);
        const life = 0.32 + 0.4 * h1,
          age = ((t / life + h2) % 1) * life,
          tb = t - age;
        if (tb < T.rocketGo - 0.3) continue;
        const key = Math.round(tb * 240);
        let rb = flameStates.get(key);
        if (!rb) flameStates.set(key, (rb = rocketState(key / 240)));
        if (rb.thrust < 0.02) continue;
        const u = age / life,
          sn = Math.sin(rb.rot),
          cs = Math.cos(rb.rot);
        const along = (1.3 + age * (5 + 5 * h3) * rb.thrust) * L.U,
          side = (h1 - 0.5) * (0.18 + u) * L.U * rb.thrust;
        const col = u < 0.18 ? WHITE : u < 0.45 ? SUN : TANG,
          a = (1 - u) ** 1.5 * (0.5 + 0.5 * rb.thrust) * 1.05;
        emitCol(rb.x - sn * along + cs * side, rb.y + cs * along + sn * side, col, a, u < 0.2 ? 1.6 : 1.4, h3);
      }
    }
    if (renderer) {
      for (let i = 0; i < ATTRS.length; i++) {
        const a = pgeom.attributes[ATTRS[i][0]];
        a.clearUpdateRanges();
        a.addUpdateRange(0, np * ATTRS[i][1]);
        a.needsUpdate = true;
      }
      pgeom.setDrawRange(0, np);
      renderer.render(pscene, pcam);
    }
    hctx.setTransform(DPR, 0, 0, DPR, 0, 0);
    hctx.clearRect(0, 0, W, H);
    Object.assign(hctx, HUD_STYLE);
    if ('letterSpacing' in hctx) hctx.letterSpacing = '2.2px';
    const tracker = (x, y, w, h, since, label, sub) => {
      const lk = outExpo(prog(since, since + 0.7, t));
      if (lk <= 0) return;
      const sc = lerp(1.9, 1, lk),
        a = lk * lerp(0.8, 0.42, smooth(since + 1.2, since + 2.6, t));
      const hw = (w * sc) / 2,
        hh = (h * sc) / 2,
        c = Math.min(9, hw * 0.4, hh * 0.4);
      hctx.globalAlpha = a;
      hctx.beginPath();
      for (let i = 0; i < 4; i++) {
        const sx = CORNERS[i][0],
          sy = CORNERS[i][1],
          cx = x + sx * hw,
          cy = y + sy * hh;
        hctx.moveTo(cx, cy - sy * c);
        hctx.lineTo(cx, cy);
        hctx.lineTo(cx - sx * c, cy);
      }
      hctx.stroke();
      const lw = Math.max(hctx.measureText(label).width, sub ? hctx.measureText(sub).width : 0),
        right = x + hw + 8 + lw < W - 8;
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
    for (let i = 0; i < TAG_ENTRIES.length; i++) {
      const d = L.wd[TAG_ENTRIES[i][0]];
      tracker(d.cx, d.y0 + d.h * 0.52, d.w + d.fs * 0.3, d.h * 0.9, d.tAt + 0.2, TAG_ENTRIES[i][1]);
    }
    if (t > T.rocketGo + 0.5) {
      const c = rocketPt(r, 0, 0.1),
        sub = `${sgn((c.x / W) * 2 - 1)} ${sgn(1 - (c.y / H) * 2)}`;
      tracker(c.x, c.y, L.rocketPx * 0.62, L.rocketPx * 0.62, T.rocketGo + 0.5, '05  LAUNCH', sub);
    }
    hctx.globalAlpha = 1;
  }
  let t0 = performance.now(),
    onScreen = true,
    looping = false,
    pending = false,
    force = false;
  const loop = (now) => {
    render((now - t0) / 1000);
    if ((looping = onScreen)) requestAnimationFrame(loop);
  };
  const start = () => {
    if (looping) return;
    looping = true;
    requestAnimationFrame(loop);
  };
  const img = Object.assign(new Image(), { src: './assets/bulb.jpg?v=30' });
  const fonts = Promise.all(
    ['700 80px Inter', 'italic 400 80px "Instrument Serif"', '500 10px Inter'].map((f) => document.fonts.load(f)),
  ).catch(() => {});
  await Promise.race([Promise.all([fonts, img.decode().catch(() => {})]), new Promise((r) => setTimeout(r, 2500))]);
  const still = FIXED_T !== null ? FIXED_T : REDUCED ? T.done + 2 : null;
  STILL = still !== null;
  if (img.complete && img.naturalWidth) sampleBulb(img);
  else
    img.addEventListener(
      'load',
      () => {
        sampleBulb(img);
        if (STILL) render(still);
      },
      { once: true },
    );
  warnTry('rocket sampling failed', sampleRocket);
  measure();
  const relayout = (e) => {
    force = force || e?.type !== 'resize';
    if (pending) return;
    pending = true;
    requestAnimationFrame(() => {
      pending = false;
      if (!force && stage.clientWidth === W && stage.clientHeight === H && getDpr() === DPR) return;
      force = false;
      measure();
      if (STILL) render(still);
    });
  };
  addEventListener('resize', relayout);
  document.fonts?.addEventListener?.('loadingdone', relayout);
  if (STILL) return render(still);
  document.documentElement.addEventListener('pointerleave', trackGusts(window, stage, gusts, 8));
  t0 = performance.now();
  onVisible(stage, (v) => {
    onScreen = v;
    if (onScreen) start();
  });
  start();
}
