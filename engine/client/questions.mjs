// node questions.mjs FILES[,WASM[,LIVE]] OUT [n] [seed] [DAY] [days]
// Generates a reproducible set of local queries for the JS and Rust memory checks.
import { create, toBinary } from '@bufbuild/protobuf';
import { client } from './local.mjs';
import { writeFile } from 'node:fs/promises';
import { LocalEngine } from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import { cases, TOWNS } from './cases.mjs';

const [source, out, n = '100', seed = '1', day = '2027-01-11', days = '2'] = process.argv.slice(2),
  engine = client(source),
  stations = (await Promise.all(TOWNS.map((q) => engine.search({ q, limit: 1 }))))
    .map((r) => r.results[0])
    .filter((p) => p?.kind === 1),
  from = Math.floor(Date.parse(`${day}T00:00:00+01:00`) / 1000);
const lines = cases(stations, from, +n, +seed, +days).map(([m, q]) => {
  const { input } = LocalEngine.method[m];
  return `${m[0].toUpperCase()}${m.slice(1)} ${Buffer.from(toBinary(input, create(input, q))).toString('hex')}`;
});
await writeFile(out, lines.join('\n'));
engine.close();
