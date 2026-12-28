import { createClient } from '@connectrpc/connect'; import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { create, toBinary } from '@bufbuild/protobuf'; import * as pb from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import { cases, TOWNS } from './cases.mjs'; import { writeFileSync } from 'node:fs';
const [n, seed, out, days='2'] = process.argv.slice(2);
const s = createClient(pb.Engine, createGrpcWebTransport({ baseUrl: 'http://127.0.0.1:8480', useBinaryFormat: true }));
const stations = (await Promise.all(TOWNS.map((q) => s.search({ q, limit: 1 })))).map((r) => r.results[0]).filter((p) => p?.kind === 1);
const base = Math.floor(Date.parse('2026-12-28T00:00:00+01:00') / 1000), name = (m) => m[0].toUpperCase() + m.slice(1), lines = [];
for (const [m, q] of cases(stations, base, +n, +seed, +days)) { const S = pb.Engine.method[m].input; lines.push(name(m) + ' ' + Buffer.from(toBinary(S, create(S, q))).toString('hex')); }
writeFileSync(out, lines.join('\n')); const c = {}; for (const l of lines) c[l.split(' ')[0]] = (c[l.split(' ')[0]] ?? 0) + 1; console.log(out, c);
