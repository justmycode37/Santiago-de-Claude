// node cold.mjs FILES,WASM[,LIVE] [FILES,WASM[,LIVE]]. Each route gets a new session.
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { readFile } from 'node:fs/promises';
import { Worker, parentPort, workerData } from 'node:worker_threads';
import { join } from 'node:path';
import { setTimeout as pause } from 'node:timers/promises';
import * as pb from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import { coord } from '../../apps/web/src/kante-api.ts';
import { diff } from './cases.mjs';
import { open } from './local.mjs';

const routes = [
  ['Bern–Zürich', [7.4391, 46.949], [8.5402, 47.3779]],
  ['Across Bern', [7.469, 46.94], [7.465, 46.962]],
  ['Interlaken–Lausanne', [7.8632, 46.6863], [6.6291, 46.516]],
  ['Winterthur–St. Gallen', [8.7241, 47.5001], [9.37, 47.423]],
];
const sources = process.argv.slice(2).map((s) => s.split(','));
if (
  !parentPort &&
  (!sources.length ||
    sources.length > 2 ||
    sources.some(([files, wasm]) => !files || !wasm) ||
    Boolean(sources[0][2]) !== Boolean(sources.at(-1)[2]))
)
  throw Error('Supply one or two FILES,WASM[,LIVE] with matching live settings');
const time = Date.parse((process.env.DAY ?? '2027-01-11') + 'T13:15:00+01:00') / 1000;
const origin = 'http://local.bench';
async function run([files, wasm, live], request) {
  let free = 0,
    count = 0;
  const bytes = {};
  const download = async (url) => {
    const [kind, ...parts] = new URL(url).pathname.slice(1).split('/');
    const start = performance.now();
    const data = await readFile(join(kind === 'client' ? files : live, ...parts)).catch((e) => {
      if (e.code !== 'ENOENT') throw e;
    });
    const key = kind === 'live' ? 'live' : (parts[1] ?? parts[0]);
    bytes[key] = (bytes[key] ?? 0) + (data?.length ?? 0);
    count++;
    free =
      Math.max(free, start + Number(process.env.RTT ?? 0)) +
      ((data?.length ?? 0) * 0.008) / Number(process.env.MBIT ?? Infinity);
    if (free > performance.now()) await pause(free - performance.now());
    return new Response(data, {
      status: data ? 200 : 404,
      headers: { date: new Date((time - 600) * 1000).toUTCString() },
    });
  };
  const start = performance.now();
  const e = await open(origin, wasm, live && origin, time - 600, download);
  try {
    const opened = performance.now(),
      cpu = e.stats.engineMs;
    count = 0;
    const r = await e.ask('Plan', request);
    const end = performance.now();
    if (live && !r.live) throw Error('Expected a live answer. Check the overlay and timetable.');
    if (!r.done) throw Error(r.message ?? 'Plan failed');
    const result = fromBinary(pb.PlanResponseSchema, r.done);
    if (!result.journeys.length) throw Error('No journeys, check DAY and release dates');
    const { 'base.bin': base, 'release.json': header, ...assets } = bytes;
    return {
      result,
      row: {
        totalMs: Math.round(end - start),
        openMs: Math.round(opened - start),
        planMs: Math.round(end - opened),
        engineMs: Math.round(e.stats.engineMs - cpu),
        files: count,
        baseKB: Math.round(base / 1000),
        routeKB: Math.round(Object.values(assets).reduce((a, b) => a + b, 0) / 1000),
        ...Object.fromEntries(Object.entries(assets).map(([k, v]) => [k + 'KB', Math.round(v / 1000)])),
      },
    };
  } finally {
    e.close();
  }
}

// A new worker also resets the WASM allocator, compiled module and clock.
function cold(source, request) {
  return new Promise((resolve, reject) => {
    const worker = new Worker(new URL(import.meta.url), { workerData: { source, request } });
    worker.once('message', resolve);
    worker.once('error', reject);
  });
}
if (parentPort) {
  parentPort.postMessage(await run(workerData.source, workerData.request));
} else {
  const rows = [];
  for (const [route, from, to] of routes) {
    const request = toBinary(
      pb.PlanRequestSchema,
      create(pb.PlanRequestSchema, {
        start: { case: 'from', value: { pos: coord(from) } },
        to: { pos: coord(to) },
        time,
        choose: {},
        options: { walkSpeed: 1.306, maxWalkMin: 20, stairs: 1, escalators: true, hills: 1, flatterChanges: true },
      }),
    );
    let first;
    for (const [i, source] of sources.entries()) {
      const { result, row } = await cold(source, request);
      rows.push({ route, build: i + 1, ...row });
      if (first) {
        const changes = diff(first, result);
        if (changes.length) {
          console.error(route, changes.slice(0, 6));
          process.exitCode = 1;
        }
      }
      first = result;
    }
  }
  console.table(rows);
}
