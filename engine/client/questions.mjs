// node questions.mjs URL OUT [n] [seed] [DAY] [days]: the questions of cases.mjs in a file, a line each of the method and
// the request in hex, for memory.mjs and engine/rust/crates/client/examples/memory.rs. URL: a server, for its stations.
import { create, toBinary } from '@bufbuild/protobuf';
import { createClient } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { writeFile } from 'node:fs/promises';
import { Engine } from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import { cases, TOWNS } from './cases.mjs';

const [url, out, n = '100', seed = '1', day = '2027-01-11', days = '2'] = process.argv.slice(2),
  server = createClient(Engine, createGrpcWebTransport({ baseUrl: url, useBinaryFormat: true })),
  stations = (await Promise.all(TOWNS.map((q) => server.search({ q, limit: 1 }))))
    .map((r) => r.results[0])
    .filter((p) => p?.kind === 1),
  from = Math.floor(Date.parse(`${day}T00:00:00+01:00`) / 1000);
const lines = cases(stations, from, +n, +seed, +days).map(([m, q]) => {
  const { input } = Engine.method[m];
  return `${m[0].toUpperCase()}${m.slice(1)} ${Buffer.from(toBinary(input, create(input, q))).toString('hex')}`;
});
await writeFile(out, lines.join('\n'));
