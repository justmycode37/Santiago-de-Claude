// How long the engine takes over a journey's first plan from a big station, asked as the app asks it: from the
// station's point as the search gives it (a station picked as the start), or from a point near it (where GPS has
// you), to another big station by its id. Each start is asked once, so its walk search is not one the engine kept
// from an earlier plan; run it against a freshly started engine (after its warm-up, kante/engine/crates/server/src/
// warm.rs). `node tools/perf/kante-first-ask.mts [url] [out dir]`, KANTE_BENCH_AT as in kante-latency.mts; with an out
// dir, each answer is kept there (its search time left out), to compare two engines' answers byte for byte.
import { create, toBinary } from '@bufbuild/protobuf';
import type { CallOptions } from '@connectrpc/connect';
import { mkdirSync, writeFileSync } from 'node:fs';
import { kanteClient } from '../kante-client.mts';
import { coord, Hills, ll, Stairs } from '../../src/kante-api.ts';
import { PlanResponseSchema } from '../../src/gen/kante/v1/engine_pb.js';

const [base = 'http://127.0.0.1:9471', out] = process.argv.slice(2);
if (out) mkdirSync(out, { recursive: true });
const k = kanteClient(base);
const now = Math.floor((process.env.KANTE_BENCH_AT ? Date.parse(process.env.KANTE_BENCH_AT) : Date.now()) / 1000);
// the app's default settings, as it sends them (kante/engine/crates/server/src/warm.rs `app_options`)
const options = { walkSpeed: 1.306, stairs: Stairs.OK, escalators: true, wheelchair: false, hills: Hills.NORMAL, flatterChanges: true, transferMarginS: 0, maxWalkMin: 20 };
const names = ['Zürich HB', 'Bern', 'Basel SBB', 'Genève', 'Lausanne', 'Luzern', 'Winterthur', 'Zürich Oerlikon', 'Zürich Stadelhofen', 'St. Gallen',
  'Olten', 'Biel/Bienne', 'Zug', 'Fribourg/Freiburg', 'Lugano', 'Chur', 'Thun', 'Aarau', 'Baden', 'Zürich Hardbrücke'];

const stations: { name: string; id: string; ll: [number, number] }[] = [];
for (const n of names) {
  const h = (await k.search({ q: n, limit: 1 })).results[0];
  if (h?.pos && h.id.startsWith('st:')) stations.push({ name: n, id: h.id, ll: ll(h.pos) as [number, number] });
}

const pct = (xs: number[], p: number) => xs.slice().sort((a, b) => a - b)[Math.min(xs.length - 1, Math.floor(p * xs.length))];
const mean = (xs: number[]) => xs.reduce((a, b) => a + b, 0) / xs.length;
// 60 m north-east of the station's point: a start the engine cannot have searched ahead
const aside = ([lon, lat]: [number, number]): [number, number] => [lon + 42 / (111320 * Math.cos((lat * Math.PI) / 180)), lat + 42 / 111320];
for (const [label, start] of [['station point', (s: typeof stations[0]) => s.ll], ['60 m away', (s: typeof stations[0]) => aside(s.ll)]] as const) {
  const server: number[] = [];
  for (const [i, s] of stations.entries()) {
    const to = stations[(i + 7) % stations.length];
    let dur = NaN;
    const o: CallOptions = { onHeader: (h) => { const m = /engine;dur=([\d.]+)/.exec(h.get('server-timing') ?? ''); if (m) dur = Number(m[1]); } };
    const r = await k.plan({ start: { case: 'from', value: { pos: coord(start(s)) } }, to: { pos: coord(to.ll), id: to.id }, options, time: now }, o);
    server.push(dur);
    if (out) writeFileSync(`${out}/${label.replace(/ /g, '-')}-${i}.bin`, toBinary(PlanResponseSchema, create(PlanResponseSchema, { ...r, tookMs: 0 })));
  }
  console.log(`${label.padEnd(14)} ${server.length} first plans: engine median ${pct(server, 0.5).toFixed(0)} ms, mean ${mean(server).toFixed(0)} ms, p90 ${pct(server, 0.9).toFixed(0)} ms`);
}
