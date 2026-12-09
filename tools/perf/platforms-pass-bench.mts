// A pass over every stop and edge, as Scan makes one when it opens and every 3 s (findCandidates, src/stopvision.ts),
// on PLATFORMS (src/platform-index.ts) and on the Map of all stops the page built before. Node, no throttling:
//
//   node tools/perf/platforms-pass-bench.mts [passes]
import fs from 'node:fs';
import vm from 'node:vm';
import { packPlatforms, stopMode, stopName, unpackPlatforms, type PlatformPack } from '../../src/platform-pack.ts';
import { PlatformIndex, type PlatformEdge, type PlatformStop } from '../../src/platform-index.ts';
import { platformKey } from '../../src/util.ts';

const passes = Number(process.argv[2]) || 200;
const sandbox = { window: {} as { PLATFORM_DATA?: PlatformData } };
vm.runInNewContext(fs.readFileSync(new URL('../../platforms.js', import.meta.url), 'utf8'), sandbox);
const pack = unpackPlatforms(packPlatforms(sandbox.window.PLATFORM_DATA!))!;

// the Map as the page built it before (all stops and edges, when the data came)
function mapOf(pack: PlatformPack) {
  const MODES: Record<string, PlatformStop['mode']> = { t: 'train', m: 'tram', b: 'bus', s: 'boat', c: 'cable' };
  const keys = new Map<string, string>();
  const keyOf = (ref: string) => { let k = keys.get(ref); if (k == null) keys.set(ref, k = platformKey(ref)); return k; };
  const out = new Map<string, PlatformStop>();
  for (let s = 0; s < pack.uic.length; s++) {
    const edges: PlatformEdge[] = [];
    for (let e = pack.first[s]; e < pack.first[s + 1]; e++) {
      const ref = pack.refNames[pack.ref[e]];
      edges.push({ ref, key: keyOf(ref), bearing: pack.bearing[e] < 0 ? null : pack.bearing[e], level: pack.level.get(e) ?? null, ll: [pack.x[e] / 1e5, pack.y[e] / 1e5] });
    }
    out.set(String(pack.uic[s]), { name: stopName(pack, s), mode: MODES[stopMode(pack, s)] || 'bus', edges });
  }
  return out;
}

// findCandidates' loop: the nearest edge of every stop within 600 m of Bern station
const M_PER_DEG = 111320, here: LngLat = [7.4391, 46.9489];
const distM = (a: LngLat, b: LngLat) => Math.hypot((a[0] - b[0]) * M_PER_DEG * Math.cos(a[1] * Math.PI / 180), (a[1] - b[1]) * M_PER_DEG);
function pass(stops: Iterable<[string, PlatformStop]>) {
  const dLat = 601 / M_PER_DEG, lat0 = here[1] - dLat, lat1 = here[1] + dLat;
  let found = 0;
  for (const [, st] of stops) {
    let best = Infinity;
    st.edges.forEach((e) => {
      if (e.ll[1] < lat0 || e.ll[1] > lat1) return;
      const d = distM(here, e.ll);
      if (d < best) best = d;
    });
    if (best <= 600) found++;
  }
  return found;
}

const ms = (f: () => unknown) => { const t = performance.now(); f(); return performance.now() - t; };
const median = (v: number[]) => [...v].sort((a, b) => a - b)[v.length >> 1];
const round = (v: number) => +v.toFixed(2);
// made, and the first pass (which makes PLATFORMS' stops and edges)
const made: Record<string, Iterable<[string, PlatformStop]>> = {};
const kinds: [string, () => Iterable<[string, PlatformStop]>][] = [
  ['Map (before)', () => mapOf(pack)],
  ['PlatformIndex', () => { const i = new PlatformIndex(); i.load(pack); return i; }],
];
for (const [name, make] of kinds) {
  const madeMs = ms(() => { made[name] = make(); });
  let found = 0;
  const firstPassMs = ms(() => { found = pass(made[name]); });
  console.log(JSON.stringify({ name, madeMs: round(madeMs), firstPassMs: round(firstPassMs), found }));
}
// the passes after, taking turns so both see the same noise of the machine
const later: Record<string, number[]> = Object.fromEntries(kinds.map(([name]) => [name, []]));
for (let i = 0; i < passes; i++) for (const [name] of kinds) later[name].push(ms(() => pass(made[name])));
for (const [name] of kinds) console.log(JSON.stringify({ name, passMs: round(median(later[name])), minMs: round(Math.min(...later[name])) }));
