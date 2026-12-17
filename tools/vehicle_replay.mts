// Live vehicle replay harness: measures backwards/sideways motion, leaps, hard accel, stop-and-go, overlaps & tunnel flicker.
// Usage: node tools/vehicle_replay.mts [--engine URL] [--at lon,lat] [--minutes 10] [--layout path] [--tiles dir] [--pan 600] [--show 0] [--t0 S]
import fs from 'node:fs';
import path from 'node:path';
import { KANTE_LIVE, tramStopMark } from '../src/live.ts';
import { tileLines } from '../src/vector-lines.ts';
import { tileOf } from '../src/geo.ts';
import { DrawnLines, layRoad, railTunnels, RAIL_CLASSES, ROAD_CLASSES } from '../src/live-lines.ts';
import { VehicleLayout, mergeAnswer, type LayoutVehicle } from '../src/live-layout.ts';
import { makeClock } from '../src/clock.ts';
import { fromSwiss } from '../src/swiss-time.ts';
import type { Vehicle } from '../src/kante-api.ts';
import { kanteClient, opt } from './lib.mts';

const kante = kanteClient(opt('--engine', 'http://127.0.0.1:8161')), [CX, CY] = opt('--at', '7.4440,46.9480').split(',').map(Number);
const MINUTES = Number(opt('--minutes', '10')), LAYOUT = opt('--layout'), TILES = opt('--tiles');
const FPS = 60, EVERY = 15, PAN_S = 90, PAN_M = Number(opt('--pan', '600')), SHOW = Number(opt('--show', '0'));
const VIEW_W = 0.012, VIEW_H = 0.008, kx = 111320 * Math.cos((CY * Math.PI) / 180), KY = 110540;
const TILE_URL = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/{x}/{y}.pbf';
const shownEv = new Map<string, number>(), tileBytes = new Map<string, Uint8Array>();

function ev(kind: string, text: string) {
  const n = shownEv.get(kind) || 0;
  if (n < SHOW) {
    shownEv.set(kind, n + 1);
    console.log(`  [${kind}] ${text}`);
  }
}

async function tile(x: number, y: number): Promise<Uint8Array> {
  const key = `${x}_${y}`, cached = tileBytes.get(key);
  if (cached) return cached;
  const file = TILES && path.join(TILES, `14_${key}.pbf`);
  let b: Uint8Array;
  if (file && fs.existsSync(file)) b = new Uint8Array(fs.readFileSync(file));
  else {
    b = new Uint8Array(await (await fetch(TILE_URL.replace('{x}', String(x)).replace('{y}', String(y)))).arrayBuffer());
    if (file) fs.writeFileSync(file, b);
  }
  tileBytes.set(key, b);
  return b;
}

export interface Drawn {
  k: string; mode: string; cars: [[number, number], [number, number]][]; tunnel?: boolean[]; tunnelNearest?: boolean[];
}
export interface Layout {
  name: string;
  lines(view: KanteBbox, box: KanteBbox, get: (x: number, y: number) => Promise<Uint8Array>): Promise<void>;
  answer(list: Vehicle[], t: number, atMs: number): void;
  frame(ms: number, view: KanteBbox): Drawn[];
}

function pageLayout(): Layout {
  const prefix = 'window.PLATFORM_DATA.tramMarks = ';
  const packed = fs.readFileSync(new URL('../platforms.js', import.meta.url), 'utf8').split('\n').find((s) => s.startsWith(prefix));
  const marks = packed && JSON.parse(packed.slice(prefix.length).trim().replace(/;$/, ''));
  const roads = new DrawnLines(), rails = new DrawnLines(), L = new VehicleLayout<LayoutVehicle>();
  const classes = new Set([...ROAD_CLASSES, ...RAIL_CLASSES]);
  let perf = 0, list: LayoutVehicle[] = [], known = false;
  const clock = makeClock({ now: () => perf, perf: () => perf, param: null, fromSwiss });
  KANTE_LIVE.setTramMarks((ll, line) => tramStopMark(marks, ll, line));
  KANTE_LIVE.setLineRefiner((pts) => layRoad(pts, roads));
  KANTE_LIVE.setTunneler((pts) => railTunnels(pts, rails));
  return {
    name: 'now',
    async lines(_view, box, get) {
      const [x0, y1] = tileOf([box[0], box[1]], 14), [x1, y0] = tileOf([box[2], box[3]], 14);
      let added = false;
      for (let x = x0; x <= x1; x++) {
        for (let y = y0; y <= y1; y++) {
          const tk = `${x}/${y}`;
          if (roads.tiles.has(tk)) continue;
          const all = tileLines(await get(x, y), 14, x, y, 'transportation', classes);
          roads.add(tk, all.filter((l) => ROAD_CLASSES.has(l.cls)));
          rails.add(tk, all.filter((l) => RAIL_CLASSES.has(l.cls)));
          added = true;
        }
      }
      if (added) {
        KANTE_LIVE.linesCame();
        KANTE_LIVE.relayLines();
      }
    },
    answer(vs, t, atMs) {
      clock.noteT(t, atMs);
      known = true;
      list = mergeAnswer(list, vs.map((v) => ({ ...v, line: v.line || {}, t })));
      L.forget(new Set(list.map((v) => VehicleLayout.key(v))));
    },
    frame(ms, view) {
      if (!known) return [];
      perf = ms;
      L.step(list, clock.engineNow(), ms);
      const w = view[2] - view[0], h = view[3] - view[1];
      const inside = (p: LngLat, m: number, n: number) =>
        p[0] > view[0] - m && p[0] < view[2] + m && p[1] > view[1] - n && p[1] < view[3] + n;
      const placed = L.place(list, ms, (p) => (inside(p, 0.01, 0.01) ? true : inside(p, w, h) ? 'near' : false));
      return placed.filter((P) => P.cars).map((P) => ({
        k: P.k, mode: String(P.v.line.mode), tunnel: P.tunnel,
        tunnelNearest: P.make.rail
          ? P.cars!.map(([a, b]) => rails.tunnelAt([(a[0] + b[0]) / 2, (a[1] + b[1]) / 2], a, b))
          : undefined,
        cars: P.cars!.map(([a, b]) => [[a[0] * kx, a[1] * KY], [b[0] * kx, b[1] * KY]] as [[number, number], [number, number]]),
      }));
    },
  };
}
const layout = LAYOUT
  ? ((await import('file://' + path.resolve(LAYOUT).replace(/\\/g, '/'))) as { makeLayout: () => Layout }).makeLayout()
  : pageLayout();

const T0 = Number(opt('--t0', String(Math.floor(Date.now() / 600000) * 600))), END = MINUTES * 60;
function viewAt(s: number): KanteBbox {
  const k = Math.floor(s / PAN_S), dx = ((k % 4 === 1 ? 1 : k % 4 === 3 ? -1 : 0) * PAN_M) / kx;
  const dy = ((k % 4 === 2 ? 1 : 0) * PAN_M) / KY;
  return [CX + dx - VIEW_W / 2, CY + dy - VIEW_H / 2, CX + dx + VIEW_W / 2, CY + dy + VIEW_H / 2];
}
const answers: { at: number; t: number; list: Vehicle[] }[] = [], boxes: { at: number; box: KanteBbox }[] = [];
let box: KanteBbox | null = null, boxFrom = 0, seed = 7;
const rnd = () => ((seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648);
for (let s = 0; s < END; s++) {
  const view = viewAt(s);
  if (!box || !KANTE_LIVE.bboxContains(box, view)) {
    box = KANTE_LIVE.padBbox(view, 0.35);
    boxFrom = s;
    boxes.push({ at: s, box });
  }
  if ((s - boxFrom) % EVERY === 0) {
    const real = T0 + s + rnd(), res = await kante.vehicles({ bbox: KANTE_LIVE.bboxOf(box), t: Math.floor(real) });
    answers.push({ at: (real - T0 + 0.1 + 0.3 * rnd()) * 1000, t: res.t, list: res.vehicles });
  }
}
const pans = new Set(Array.from({ length: Math.ceil(END / PAN_S) }, (_, k) => k * PAN_S));

type Stat = {
  frames: number; back: number; backM: number; side: number; sideM: number;
  leaps: number; hard: number; stopGo: number; overlapS: number; overlaps: number;
};
type Track = { m: [number, number]; backRun: number; sideRun: number; v: number[]; hard: boolean; stopAt: number; fast: boolean };
const tracks = new Map<string, Track>(), by = new Map<string, Stat>(), overlapping = new Set<string>();
const flags = new Map<string, [boolean[], number[], boolean[], number[]]>();
const emptyStat = (): Stat => ({
  frames: 0, back: 0, backM: 0, side: 0, sideM: 0, leaps: 0, hard: 0, stopGo: 0, overlapS: 0, overlaps: 0,
});
const stat = (mode: string) => by.get(mode) ?? by.set(mode, emptyStat()).get(mode)!;
const WIDTH: Record<string, number> = { tram: 2.4, bus: 2.55, ondemand: 2.55, rail: 2.9, metro: 2.7, rack: 2.65, funicular: 2.6 };

function rect(p: number[], q: number[], w: number) {
  const dx = q[0] - p[0], dy = q[1] - p[1], l = Math.hypot(dx, dy) || 1, nx = (-dy / l) * (w / 2), ny = (dx / l) * (w / 2);
  return [[p[0] + nx, p[1] + ny], [q[0] + nx, q[1] + ny], [q[0] - nx, q[1] - ny], [p[0] - nx, p[1] - ny]];
}
function carsOverlap(p1: number[], q1: number[], w1: number, p2: number[], q2: number[], w2: number) {
  const A = rect(p1, q1, w1), B = rect(p2, q2, w2);
  for (const R of [A, B]) {
    for (let i = 0; i < 2; i++) {
      const ax = R[i + 1][0] - R[i][0], ay = R[i + 1][1] - R[i][1], l = Math.hypot(ax, ay) || 1;
      const a = A.map((c) => (c[0] * ax + c[1] * ay) / l), b = B.map((c) => (c[0] * ax + c[1] * ay) / l);
      if (Math.min(...a) > Math.max(...b) - 0.1 || Math.min(...b) > Math.max(...a) - 0.1) return false;
    }
  }
  return true;
}
function tickFlags(cur: boolean[], prev: boolean[], at: number[], s: number) {
  let ch = 0, fl = 0;
  cur.forEach((x, j) => {
    if (x === prev[j]) return;
    ch++;
    if (s - at[j] < 5) fl++;
    at[j] = s;
    prev[j] = x;
  });
  return [ch, fl] as const;
}

let flick = 0, flickOld = 0, portal = 0, portalOld = 0, cpu = 0, frames = 0, drawnMax = 0, ai = 0;
for (let f = 0; f < END * FPS; f++) {
  const ms = (f * 1000) / FPS, s = ms / 1000, view = viewAt(s);
  if (pans.has(Math.round(s * FPS) / FPS) || f === 0) {
    await layout.lines(view, [...boxes].reverse().find((x) => x.at <= s)!.box, tile);
  }
  while (ai < answers.length && answers[ai].at <= ms) {
    layout.answer(answers[ai].list, answers[ai].t, answers[ai].at);
    ai++;
  }
  const c0 = performance.now(), drawn = layout.frame(ms, view);
  cpu += performance.now() - c0;
  frames++;
  drawnMax = Math.max(drawnMax, drawn.length);
  const now = new Set<string>();
  for (const d of drawn) {
    const [p, q] = d.cars[Math.floor(d.cars.length / 2)], m: [number, number] = [(p[0] + q[0]) / 2, (p[1] + q[1]) / 2];
    const hl = Math.hypot(q[0] - p[0], q[1] - p[1]);
    if (m[0] < view[0] * kx || m[0] > view[2] * kx || m[1] < view[1] * KY || m[1] > view[3] * KY) continue;
    now.add(d.k);
    if (d.tunnel && d.tunnelNearest) {
      const init: [boolean[], number[], boolean[], number[]] = [
        d.tunnel.slice(), d.tunnel.map(() => -1e9), d.tunnelNearest.slice(), d.tunnel.map(() => -1e9),
      ];
      const fl = flags.get(d.k) ?? flags.set(d.k, init).get(d.k)!;
      const [c1, f1] = tickFlags(d.tunnel, fl[0], fl[1], s), [c2, f2] = tickFlags(d.tunnelNearest, fl[2], fl[3], s);
      portal += c1;
      flick += f1;
      portalOld += c2;
      flickOld += f2;
    }
    const tr = tracks.get(d.k), st = stat(d.mode);
    st.frames++;
    if (!tr || !hl) {
      tracks.set(d.k, { m, backRun: 0, sideRun: 0, v: [], hard: false, stopAt: -1, fast: false });
      continue;
    }
    const h = [(q[0] - p[0]) / hl, (q[1] - p[1]) / hl], dm = [m[0] - tr.m[0], m[1] - tr.m[1]];
    const along = dm[0] * h[0] + dm[1] * h[1], side = Math.abs(-dm[0] * h[1] + dm[1] * h[0]), moved = Math.hypot(dm[0], dm[1]);
    tr.m = m;
    if (moved > 3) {
      st.leaps++;
      ev('leap', `${d.mode} ${d.k} at ${s.toFixed(2)} s: ${moved.toFixed(1)} m`);
      tr.backRun = tr.sideRun = 0;
      tr.v = [];
      continue;
    }
    const v = Math.max(0, along) * FPS;
    tr.v.push(v);
    if (tr.v.length > 16) tr.v.shift();
    if (tr.v.length === 16) {
      const acc = ((tr.v[12] + tr.v[13] + tr.v[14] + tr.v[15]) - (tr.v[0] + tr.v[1] + tr.v[2] + tr.v[3])) / (48 / FPS);
      const hard = Math.abs(acc) > 3.5;
      if (hard && !tr.hard) {
        st.hard++;
        ev('hard', `${d.mode} ${d.k} at ${s.toFixed(2)} s: ${acc.toFixed(1)} m/s²`);
      }
      tr.hard = hard;
    }
    if (v > 2) {
      if (tr.stopAt >= 0 && tr.fast && s - tr.stopAt < 3) {
        st.stopGo++;
        ev('stopgo', `${d.mode} ${d.k} at ${s.toFixed(2)} s`);
      }
      tr.stopAt = -1;
      tr.fast = true;
    } else if (v < 0.2 && tr.stopAt < 0 && tr.fast) tr.stopAt = s;
    if (along < -0.01) tr.backRun -= along;
    else {
      if (tr.backRun >= 0.3) {
        st.back++;
        st.backM += tr.backRun;
        ev('back', `${d.mode} ${d.k}: ${tr.backRun.toFixed(2)} m`);
      }
      tr.backRun = 0;
    }
    if (side > Math.max(0.03, 0.35 * Math.abs(along))) tr.sideRun += side;
    else {
      if (tr.sideRun >= 0.3) {
        st.side++;
        st.sideM += tr.sideRun;
        ev('side', `${d.mode} ${d.k}: ${tr.sideRun.toFixed(2)} m`);
      }
      tr.sideRun = 0;
    }
  }
  for (const k of tracks.keys()) if (!now.has(k)) tracks.delete(k);
  const shown = drawn.filter((d) => now.has(d.k)), still = new Set<string>();
  for (let a = 0; a < shown.length; a++) {
    for (let b = a + 1; b < shown.length; b++) {
      const A = shown[a], B = shown[b], wa = WIDTH[A.mode] || 2.5, wb = WIDTH[B.mode] || 2.5;
      if (Math.abs(A.cars[0][0][0] - B.cars[0][0][0]) > 400 || Math.abs(A.cars[0][0][1] - B.cars[0][0][1]) > 400) continue;
      const hit = A.cars.some(([p, q]) => B.cars.some(([r2, t2]) => {
        const da = [q[0] - p[0], q[1] - p[1]], db = [t2[0] - r2[0], t2[1] - r2[1]];
        const denom = Math.hypot(da[0], da[1]) * Math.hypot(db[0], db[1]) || 1;
        return Math.abs(da[0] * db[0] + da[1] * db[1]) / denom >= 0.7 && carsOverlap(p, q, wa, r2, t2, wb);
      }));
      if (!hit) continue;
      const key = A.k < B.k ? `${A.k} ${B.k}` : `${B.k} ${A.k}`, st = stat(A.mode);
      still.add(key);
      st.overlapS += 1 / FPS;
      if (!overlapping.has(key)) {
        st.overlaps++;
        ev('overlap', `${A.mode}/${B.mode} ${key} at ${s.toFixed(2)} s`);
      }
    }
  }
  overlapping.clear();
  for (const k of still) overlapping.add(k);
}

console.log(
  `${layout.name}: ${MINUTES} min from ${T0} at ${CX},${CY}, ${answers.length} answers, ${boxes.length} boxes;`
    + ` max ${drawnMax} drawn; ${(cpu / frames).toFixed(2)} ms/frame`,
);
function row(name: string, x: Stat) {
  const vh = x.frames / FPS / 3600;
  console.log(
    `  ${name.padEnd(9)} ${vh.toFixed(1).padStart(5)} vh  back ${String(x.back).padStart(4)} (${x.backM.toFixed(1)} m)`
      + `  side ${String(x.side).padStart(4)} (${x.sideM.toFixed(1)} m)  leaps ${String(x.leaps).padStart(3)}`
      + `  hard ${String(x.hard).padStart(4)} (${(x.hard / vh).toFixed(1)}/vh)`
      + `  stopGo ${String(x.stopGo).padStart(3)}  overlaps ${String(x.overlaps).padStart(3)} (${x.overlapS.toFixed(0)} s)`,
  );
}
const all = emptyStat();
for (const [m, x] of [...by].sort()) {
  row(m, x);
  for (const k of Object.keys(all) as (keyof Stat)[]) all[k] += x[k];
}
row('all', all);
if (portal || portalOld) {
  console.log(`  tunnels: changes ${portal}, flickers ${flick}; nearest-line: changes ${portalOld}, flickers ${flickOld}`);
}
