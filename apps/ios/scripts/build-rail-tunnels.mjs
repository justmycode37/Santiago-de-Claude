#!/usr/bin/env node
// Writes the rail tunnels of Switzerland, for the map's engine (engine/rust/crates/map/src/transit/rails.rs) and the iPhone's vehicles
// (Map/Model/RailTunnels.swift; its copy: node tools/shared.mts): one encoded polyline (latitude first,
// precision 5) a line, those of trains, an empty line, those of trams and metros, from OpenStreetMap (© OpenStreetMap contributors, ODbL) through the Overpass API.
// Usage: node apps/ios/scripts/build-rail-tunnels.mjs [overpass-answer.json]
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const out = fileURLToPath(new URL('../../../shared/rail-tunnels.txt', import.meta.url));
const query = `[out:json][timeout:170];
way["railway"~"^(rail|light_rail|subway|tram|narrow_gauge|funicular)$"]["tunnel"]["tunnel"!="no"](45.8,5.9,47.85,10.55);
out geom;`;

const answer = process.argv[2]
  ? JSON.parse(readFileSync(process.argv[2], 'utf8'))
  : await (async () => {
      for (let wait = 15; ; wait *= 2) {
        // (the public server is often busy: asked again, later each time)
        const r = await fetch('https://overpass-api.de/api/interpreter', {
          method: 'POST',
          body: new URLSearchParams({ data: query }),
          headers: { 'User-Agent': 'rail-tunnels-build/1.0' },
        });
        if (r.ok) return r.json();
        if (wait > 240 || ![429, 502, 503, 504].includes(r.status)) throw new Error(`Overpass: ${r.status}`);
        await new Promise((done) => setTimeout(done, wait * 1000));
      }
    })();

const number = (v) => {
  let n = v < 0 ? ~(v << 1) : v << 1,
    s = '';
  for (; n >= 0x20; n >>= 5) s += String.fromCharCode((0x20 | (n & 0x1f)) + 63);
  return s + String.fromCharCode(n + 63);
};
const encode = (pts) => {
  let [y, x, s] = [0, 0, ''];
  for (const p of pts) {
    const [a, b] = [Math.round(p.lat * 1e5), Math.round(p.lon * 1e5)];
    s += number(a - y) + number(b - x);
    [y, x] = [a, b];
  }
  return s;
};
// (by id: the file changes only where the map did)
const ways = answer.elements.filter((e) => e.type === 'way' && e.geometry?.length > 1).sort((a, b) => a.id - b.id);
if (ways.length < 1000) throw new Error(`only ${ways.length} tunnels: not a whole answer`);
mkdirSync(dirname(out), { recursive: true });
const of = (...kinds) =>
  ways
    .filter((w) => kinds.includes(w.tags?.railway))
    .map((w) => encode(w.geometry) + '\n')
    .join('');
writeFileSync(out, of('rail', 'narrow_gauge', 'funicular', 'light_rail') + '\n' + of('tram', 'subway', 'light_rail'));
console.log(`${ways.length} rail tunnels → ${out}`);
