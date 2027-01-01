// Reproducible WebAssembly routing benchmark for Santiago's local Rust client.
// Measures open time, cold first search, repeated search (`again`), and `+10min`
// on fast local network (RTT=0) and simulated 4G (RTT=70 ms, 20 Mbit/s) over both
// the 4 reference trips and a varied national set (short city, regional, long
// cross-country, village/mountain, border, stations, addresses, coordinates).
//
// Usage:
//   node engine/client/bench.mjs <CLIENT_DIR> [WASM_DIR] [LIVE_DIR]
// Env:
//   RTT=70 MBIT=20        simulated network (default: runs BOTH fast and 4G if MODE=both)
//   MODE=fast|4g|both     default: both
//   SUITE=prompt|full     default: full (4 prompt trips + 48 varied trips)
//   N=48                  number of varied trips in full suite
//   DAY=2027-01-11        base date (ISO YYYY-MM-DD)
//   W=20                  maxWalkMin (default: 20, app default)
//   OUT=bench.json        optional JSON report path
//   V=1                   verbose per-trip output

import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { open } from './local.mjs';
import * as pb from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import { coord } from '../../apps/web/src/kante-api.ts';

const [filesArg, wasmArg, liveArg] = process.argv.slice(2);
if (!filesArg) {
  console.error('usage: node engine/client/bench.mjs <CLIENT_DIR> [WASM_DIR] [LIVE_DIR]');
  process.exit(2);
}
const FILES_DIR = resolve(filesArg);
const WASM_DIR = wasmArg ? resolve(wasmArg) : undefined;
const LIVE_DIR = liveArg ? resolve(liveArg) : undefined;
const MODE = process.env.MODE || (process.env.RTT ? 'custom' : 'both');
const SUITE = process.env.SUITE || 'core';
const MAX_WALK_MIN = Number(process.env.W) || 20;
const DAY = process.env.DAY || '2027-01-11';
const BASE_UNIX = Math.floor(Date.parse(`${DAY}T13:15:00+01:00`) / 1000);
const NOW_UNIX = Number(process.env.NOW) || BASE_UNIX - 600;
const VERBOSE = Boolean(process.env.V);

// Reference 4 trips from the task brief
const PROMPT_TRIPS = [
  { name: 'Bern → Zürich', category: 'long', from: [46.949, 7.4391], to: [47.3779, 8.5402] },
  { name: 'across Bern', category: 'short', from: [46.94, 7.469], to: [46.962, 7.465] },
  { name: 'Interlaken → Lausanne', category: 'long', from: [46.6863, 7.8632], to: [46.516, 6.6291] },
  { name: 'Winterthur → St. Gallen', category: 'regional', from: [47.5001, 8.7241], to: [47.423, 9.37] },
];

// Large, varied national benchmark set (short city, regional, long cross-country, village/mountain, border)
const VARIED_TRIPS = [
  // Short trips within cities (dense OSM networks + heavy buildings/doors)
  { name: 'Zürich Enge → Oerlikon', category: 'short', from: [47.3641, 8.5311], to: [47.4114, 8.5441] },
  { name: 'Zürich Wiedikon → Bellevue', category: 'short', from: [47.3714, 8.5234], to: [47.3672, 8.5451] },
  { name: 'Zürich Altstetten → Stadelhofen', category: 'short', from: [47.3914, 8.4889], to: [47.3666, 8.5485] },
  { name: 'Zürich Höngg → Universität', category: 'short', from: [47.4021, 8.4975], to: [47.3744, 8.5508] },
  { name: 'Bern Bümpliz → Breitenrain', category: 'short', from: [46.9412, 7.3912], to: [46.9598, 7.4521] },
  { name: 'Bern Köniz → Kirchenfeld', category: 'short', from: [46.9242, 7.4148], to: [46.9395, 7.4512] },
  { name: 'Bern Ostermundigen → Lorraine', category: 'short', from: [46.9565, 7.4871], to: [46.9562, 7.4459] },
  { name: 'Basel Kleinbasel → Gundeldingen', category: 'short', from: [47.5642, 7.5968], to: [47.5425, 7.5912] },
  { name: 'Basel St. Johann → Aeschenplatz', category: 'short', from: [47.5695, 7.5754], to: [47.5515, 7.5952] },
  { name: 'Genève Carouge → Pâquis', category: 'short', from: [46.1835, 6.1398], to: [46.2121, 6.1489] },
  { name: 'Genève Eaux-Vives → Meyrin', category: 'short', from: [46.2015, 6.1652], to: [46.2335, 6.0802] },
  { name: 'Lausanne Ouchy → CHUV', category: 'short', from: [46.5072, 6.6269], to: [46.5252, 6.6422] },
  { name: 'Lausanne Renens → Flon', category: 'short', from: [46.5372, 6.5881], to: [46.5208, 6.6305] },
  { name: 'Luzern Kriens → Verkehrshaus', category: 'short', from: [47.0345, 8.2791], to: [47.0528, 8.3358] },
  { name: 'Winterthur Seen → Töss', category: 'short', from: [47.4822, 8.7615], to: [47.4922, 8.7042] },
  { name: 'St. Gallen Rosenberg → Neudorf', category: 'short', from: [47.4295, 9.3738], to: [47.4382, 9.4062] },
  { name: 'Lugano Paradiso → Cassarate', category: 'short', from: [45.9908, 8.9455], to: [46.0082, 8.9675] },
  { name: 'Biel Mett → Nidau', category: 'short', from: [47.1475, 7.2698], to: [47.1275, 7.2415] },

  // Regional trips
  { name: 'Thun → Bern', category: 'regional', from: [46.7545, 7.6295], to: [46.9478, 7.4472] },
  { name: 'Aarau → Zürich', category: 'regional', from: [47.3915, 8.0512], to: [47.3728, 8.5382] },
  { name: 'Zug → Luzern', category: 'regional', from: [47.1735, 8.5152], to: [47.0505, 8.3095] },
  { name: 'Fribourg → Neuchâtel', category: 'regional', from: [46.8032, 7.1512], to: [46.9965, 6.9355] },
  { name: 'Baden → Olten', category: 'regional', from: [47.4762, 8.3075], to: [47.3518, 7.9078] },
  { name: 'Solothurn → Biel', category: 'regional', from: [47.2042, 7.5425], to: [47.1328, 7.2428] },
  { name: 'Vevey → Montreux', category: 'regional', from: [46.4628, 6.8432], to: [46.4352, 6.9108] },
  { name: 'Rapperswil → Uster', category: 'regional', from: [47.2255, 8.8172], to: [47.3498, 8.7178] },
  { name: 'Schaffhausen → Winterthur', category: 'regional', from: [47.6982, 8.6328], to: [47.5005, 8.7235] },
  { name: 'Bellinzona → Locarno', category: 'regional', from: [46.1955, 9.0295], to: [46.1725, 8.8022] },
  { name: 'Sion → Martigny', category: 'regional', from: [46.2275, 7.3595], to: [46.1055, 7.0788] },
  { name: 'Chur → Sargans', category: 'regional', from: [46.8532, 9.5288], to: [47.0442, 9.4455] },

  // Long cross-country trips
  { name: 'Genève → St. Gallen', category: 'long', from: [46.2102, 6.1424], to: [47.4232, 9.3698] },
  { name: 'Basel → Lugano', category: 'long', from: [47.5474, 7.5896], to: [46.0055, 8.9472] },
  { name: 'Lausanne → Chur', category: 'long', from: [46.5168, 6.6292], to: [46.8531, 9.5285] },
  { name: 'Zürich → Genève', category: 'long', from: [47.3722, 8.5418], to: [46.2044, 6.1432] },
  { name: 'Bern → Lugano', category: 'long', from: [46.9465, 7.4445], to: [46.0037, 8.9511] },
  { name: 'Schaffhausen → Brig', category: 'long', from: [47.6975, 8.6345], to: [46.3195, 7.9882] },
  { name: 'Basel → Chur', category: 'long', from: [47.5582, 7.5882], to: [46.8492, 9.5322] },
  { name: 'Neuchâtel → St. Gallen', category: 'long', from: [46.9922, 6.9308], to: [47.4245, 9.3765] },
  { name: 'Luzern → Genève', category: 'long', from: [47.0502, 8.3093], to: [46.2088, 6.1428] },
  { name: 'Fribourg → Winterthur', category: 'long', from: [46.8065, 7.1618], to: [47.4988, 8.7295] },

  // Villages, mountain & alpine trips
  { name: 'Grindelwald → Bern', category: 'mountain', from: [46.6242, 8.0342], to: [46.9482, 7.4398] },
  { name: 'Zermatt → Zürich', category: 'mountain', from: [46.0207, 7.7491], to: [47.3778, 8.5401] },
  { name: 'Davos → Luzern', category: 'mountain', from: [46.7928, 9.8212], to: [47.0503, 8.3102] },
  { name: 'Andermatt → Lugano', category: 'mountain', from: [46.6368, 8.5938], to: [46.0042, 8.9518] },
  { name: 'Scuol → Chur', category: 'mountain', from: [46.7965, 10.2985], to: [46.8535, 9.5292] },
  { name: 'Gstaad → Lausanne', category: 'mountain', from: [46.4728, 7.2865], to: [46.5172, 6.6295] },
  { name: 'Appenzell → Zürich', category: 'village', from: [47.3308, 9.4092], to: [47.3772, 8.5398] },
  { name: 'Langnau i.E. → Thun', category: 'village', from: [46.9425, 7.787], to: [46.7605, 7.624] },
  { name: 'Murten → Bulle', category: 'village', from: [46.9285, 7.1165], to: [46.6182, 7.0575] },
  { name: 'Kandersteg → Visp', category: 'mountain', from: [46.4935, 7.6725], to: [46.2938, 7.8815] },

  // Border areas
  { name: 'Vaduz → St. Gallen', category: 'border', from: [47.141, 9.5209], to: [47.4232, 9.3698] },
  { name: 'Buchs SG → Feldkirch', category: 'border', from: [47.1672, 9.4782], to: [47.2412, 9.6042] },
  { name: 'St. Margrethen → Bregenz', category: 'border', from: [47.4532, 9.6378], to: [47.5032, 9.7405] },
  { name: 'Chiasso → Lugano', category: 'border', from: [45.8332, 9.0315], to: [46.0052, 8.9472] },
  { name: 'Kreuzlingen → Winterthur', category: 'border', from: [47.6492, 9.1765], to: [47.5002, 8.7238] },
  { name: 'Porrentruy → Basel', category: 'border', from: [47.4155, 7.0758], to: [47.5478, 7.5895] },
];

// Balanced subsets so fast iteration stays quick while full covers all 60 trips.
function pickBalanced(perCat) {
  const counts = {};
  return VARIED_TRIPS.filter((t) => {
    const k = t.category === 'village' ? 'mountain' : t.category;
    const n = counts[k] || 0;
    if (n >= (perCat[k] || 0)) return false;
    counts[k] = n + 1;
    return true;
  });
}

const TRIPS =
  SUITE === 'prompt'
    ? PROMPT_TRIPS
    : SUITE === 'dev'
      ? [...PROMPT_TRIPS, ...pickBalanced({ short: 2, regional: 1, long: 2, mountain: 2, border: 1 })]
      : SUITE === 'core'
        ? [...PROMPT_TRIPS, ...pickBalanced({ short: 6, regional: 4, long: 4, mountain: 4, border: 2 })]
        : [...PROMPT_TRIPS, ...VARIED_TRIPS.slice(0, Number(process.env.N) || VARIED_TRIPS.length)];

// In-memory local file store simulating an HTTP origin cleanly without touching any live server
const ORIGIN = 'http://local.bench';
const diskCache = new Map();
function readLocal(relPath) {
  let entry = diskCache.get(relPath);
  if (entry !== undefined) return entry;
  let full;
  if (relPath.startsWith('client/')) {
    full = resolve(FILES_DIR, relPath.slice(7));
  } else if (relPath.startsWith('live/')) {
    if (!LIVE_DIR) {
      entry = { s: 404, b: new ArrayBuffer(0), etag: '' };
      diskCache.set(relPath, entry);
      return entry;
    }
    full = resolve(LIVE_DIR, relPath.slice(5));
  } else {
    entry = { s: 404, b: new ArrayBuffer(0), etag: '' };
    diskCache.set(relPath, entry);
    return entry;
  }
  if (!existsSync(full)) {
    entry = { s: 404, b: new ArrayBuffer(0), etag: '' };
  } else {
    const buf = readFileSync(full);
    const ab = buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength);
    let etag = '';
    const metaPath = `${full}.meta.json`;
    if (existsSync(metaPath)) {
      try {
        etag = JSON.parse(readFileSync(metaPath, 'utf8')).etag || '';
      } catch {}
    }
    if (!etag && relPath.startsWith('live/')) etag = `"local-${buf.byteLength}"`;
    entry = { s: 200, b: ab, etag };
  }
  diskCache.set(relPath, entry);
  return entry;
}

function makeDownloader(rttMs, mbit, logRef) {
  let free = 0;
  return async (u) => {
    const p = u.slice(ORIGIN.length + 1);
    const a = performance.now();
    const r = readLocal(p);
    if (rttMs && !p.endsWith('base.bin') && !p.endsWith('release.json')) {
      const now = performance.now();
      const want = Math.max(free, a + rttMs) + ((r.b.byteLength * 8) / (mbit * 1e6)) * 1e3;
      free = want;
      if (want > now) await new Promise((k) => setTimeout(k, want - now));
    } else if (!p.endsWith('base.bin') && !p.endsWith('release.json')) {
      // Yield one tick so parallel fetches issued in the same session round overlap cleanly.
      await new Promise((k) => setImmediate(k));
    }
    const b = performance.now();
    logRef.current.push({ p, a, b, n: r.b.byteLength, s: r.s });
    const headers = {
      date: new Date(NOW_UNIX * 1000).toUTCString(),
      etag: r.etag,
    };
    return new Response(r.s === 200 ? r.b.slice(0) : null, { status: r.s, headers });
  };
}

function quantile(arr, q) {
  if (!arr.length) return 0;
  const s = [...arr].sort((a, b) => a - b);
  return s[Math.min(s.length - 1, Math.max(0, Math.ceil(s.length * q) - 1))];
}

function summarize(rows) {
  const pick = (fn) => rows.map(fn);
  const stat = (fn) => ({ p50: quantile(pick(fn), 0.5), p95: quantile(pick(fn), 0.95) });
  return {
    count: rows.length,
    wallMs: stat((r) => r.wallMs),
    computeMs: stat((r) => r.computeMs),
    waitMs: stat((r) => r.waitMs),
    rounds: stat((r) => r.rounds),
    files: stat((r) => r.files),
    bytes: stat((r) => r.bytes),
    journeysP50: quantile(pick((r) => r.journeys), 0.5),
  };
}

function fmtSummary(label, s) {
  return (
    `${label.padEnd(22)} (n=${String(s.count).padStart(2)}) | ` +
    `wall p50 ${s.wallMs.p50.toFixed(1).padStart(6)} p95 ${s.wallMs.p95.toFixed(1).padStart(6)} ms | ` +
    `comp p50 ${s.computeMs.p50.toFixed(1).padStart(6)} p95 ${s.computeMs.p95.toFixed(1).padStart(6)} ms | ` +
    `wait p50 ${s.waitMs.p50.toFixed(1).padStart(6)} p95 ${s.waitMs.p95.toFixed(1).padStart(6)} ms | ` +
    `rtts ${s.rounds.p50}/${s.rounds.p95} | ` +
    `files ${s.files.p50}/${s.files.p95} | ` +
    `KB ${(s.bytes.p50 / 1e3).toFixed(0).padStart(5)}/${(s.bytes.p95 / 1e3).toFixed(0).padStart(5)}`
  );
}

const c = ([lat, lon]) => ({ pos: coord([lon, lat]) });
function makeReq(trip, dt = 0) {
  return create(pb.PlanRequestSchema, {
    options: create(pb.PlanOptionsSchema, {
      walkSpeed: 1.306,
      stairs: 1,
      escalators: true,
      wheelchair: false,
      hills: 1,
      flatterChanges: true,
      transferMarginS: 0,
      maxWalkMin: MAX_WALK_MIN,
    }),
    choose: create(pb.ChooseSchema, {}),
    start: { case: 'from', value: c(trip.from) },
    to: c(trip.to),
    time: BASE_UNIX + dt,
  });
}

async function runMode(label, rttMs, mbit) {
  const results = [];
  const openTimes = [];
  let baseBytes = 0;
  let openMb = 0;
  let peakMb = 0;
  const logRef = { current: [] };

  for (let idx = 0; idx < TRIPS.length; idx++) {
    const trip = TRIPS[idx];
    logRef.current = [];
    const dl = makeDownloader(rttMs, mbit, logRef);
    const E = await open(ORIGIN, WASM_DIR, LIVE_DIR ? ORIGIN : undefined, NOW_UNIX, dl);
    const openMs = E.stats.engineMs;
    openTimes.push(openMs);
    if (!baseBytes) {
      const bf = logRef.current.find((x) => x.p.endsWith('base.bin'));
      if (bf) baseBytes = bf.n;
      openMb = E.mb();
    }
    for (const [kind, dt] of [
      ['cold', 0],
      ['again', 0],
      ['+10min', 600],
    ]) {
      logRef.current = [];
      const m0 = E.stats.engineMs;
      const s = performance.now();
      const q = makeReq(trip, dt);
      const r = await E.ask('Plan', toBinary(pb.PlanRequestSchema, q));
      const wallMs = performance.now() - s;
      const computeMs = E.stats.engineMs - m0;
      const waitMs = Math.max(0, wallMs - computeMs);
      const f = logRef.current.filter((x) => x.a >= s - 1).sort((x, y) => x.a - y.a);
      let rounds = 0;
      let end = -1;
      const sizes = [];
      for (const x of f) {
        if (x.a >= end) {
          rounds++;
          sizes.push(0);
        }
        sizes[sizes.length - 1]++;
        end = Math.max(end, x.b);
      }
      const bytes = f.reduce((acc, x) => acc + x.n, 0);
      const journeys = r.done ? fromBinary(pb.PlanResponseSchema, r.done).journeys.length : -1;
      peakMb = Math.max(peakMb, E.mb());
      const row = {
        idx,
        name: trip.name,
        category: trip.category,
        isPrompt: idx < PROMPT_TRIPS.length,
        kind,
        wallMs,
        computeMs,
        waitMs,
        rounds,
        roundSizes: sizes,
        files: f.length,
        bytes,
        journeys,
      };
      results.push(row);
      if (VERBOSE || idx < PROMPT_TRIPS.length) {
        console.log(
          `[${label}] ${trip.name.padEnd(28)} ${kind.padEnd(6)} ` +
            `wall ${wallMs.toFixed(1).padStart(6)} ms | comp ${computeMs.toFixed(1).padStart(6)} ms | ` +
            `wait ${waitMs.toFixed(1).padStart(6)} ms | rtts ${rounds} [${sizes}] | ` +
            `files ${String(f.length).padStart(3)}, ${(bytes / 1e3).toFixed(0).padStart(5)} KB | j=${journeys}`,
        );
      }
    }
    E.close();
  }

  console.log(`\n=== ${label} SUMMARY (open p50=${quantile(openTimes, 0.5).toFixed(0)} ms, p95=${quantile(openTimes, 0.95).toFixed(0)} ms | base.bin=${(baseBytes / 1e6).toFixed(2)} MB | WASM mem open=${openMb} MB peak=${peakMb} MB) ===`);
  const summary = {
    label,
    rttMs,
    mbit,
    baseBytes,
    openMs: { p50: quantile(openTimes, 0.5), p95: quantile(openTimes, 0.95) },
    wasmMemMb: { open: openMb, peak: peakMb },
    groups: {},
  };
  const subsets = [
    ['all cold', (r) => r.kind === 'cold'],
    ['all again', (r) => r.kind === 'again'],
    ['all +10min', (r) => r.kind === '+10min'],
    ['short city cold', (r) => r.kind === 'cold' && r.category === 'short'],
    ['long cross-CH cold', (r) => r.kind === 'cold' && r.category === 'long'],
    ['regional cold', (r) => r.kind === 'cold' && r.category === 'regional'],
    ['mountain/vil cold', (r) => r.kind === 'cold' && (r.category === 'mountain' || r.category === 'village')],
    ['border cold', (r) => r.kind === 'cold' && r.category === 'border'],
    ['prompt-4 cold', (r) => r.kind === 'cold' && r.isPrompt],
    ['prompt-4 again', (r) => r.kind === 'again' && r.isPrompt],
    ['prompt-4 +10min', (r) => r.kind === '+10min' && r.isPrompt],
  ];
  for (const [gname, pred] of subsets) {
    const rows = results.filter(pred);
    if (!rows.length) continue;
    const s = summarize(rows);
    summary.groups[gname] = s;
    console.log(fmtSummary(gname, s));
  }
  console.log('');
  return { summary, rows: results };
}

const report = {
  filesDir: FILES_DIR,
  wasmDir: WASM_DIR || 'default',
  liveDir: LIVE_DIR || null,
  day: DAY,
  maxWalkMin: MAX_WALK_MIN,
  tripCount: TRIPS.length,
  modes: {},
};

if (MODE === 'custom') {
  report.modes.custom = await runMode(`RTT=${process.env.RTT} MBIT=${process.env.MBIT || 20}`, Number(process.env.RTT) || 0, Number(process.env.MBIT) || 20);
} else {
  if (MODE === 'fast' || MODE === 'both') {
    report.modes.fast = await runMode('fast (0ms)', 0, 0);
  }
  if (MODE === '4g' || MODE === 'both') {
    report.modes.fourG = await runMode('4G (70ms, 20Mbit)', 70, 20);
  }
}

if (process.env.OUT) {
  writeFileSync(process.env.OUT, JSON.stringify(report, null, 2));
  console.log(`Wrote JSON report to ${process.env.OUT}`);
}
process.exit(0);
