// node two.mjs A B [n] [seed]: asks both engines the same and says where the answers differ. A and B are URLs, or
// `FILES,WASM[,URL]`: the browser's engine with a release's files, its program, and the server it has live data of.
// DAY, DAYS: what day to ask about, and how many from it on.
import { createClient } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { Engine } from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import { cases, diff, TOWNS } from './cases.mjs';
import { local } from './local.mjs';
const [ua, ub, n = '200', seed = '1'] = process.argv.slice(2);
const [a, b] = await Promise.all(
  [ua, ub].map(async (u) =>
    createClient(
      Engine,
      u.startsWith('http')
        ? createGrpcWebTransport({ baseUrl: u, useBinaryFormat: true })
        : await local(...u.split(',')),
    ),
  ),
);
const stations = (await Promise.all(TOWNS.map((q) => a.search({ q, limit: 1 }))))
  .map((r) => r.results[0])
  .filter((p) => p?.kind === 1);
const base = Math.floor(Date.parse(`${process.env.DAY ?? '2027-01-11'}T00:00:00+01:00`) / 1000);
const list = cases(stations, base, +n, +seed, +(process.env.DAYS ?? 7)),
  took = { a: [], b: [] };
let same = 0,
  bad = 0,
  next = 0,
  legs = null;
const ask = async (c, m, q, t) => {
  const t0 = performance.now();
  try {
    return await c[m](q);
  } catch (e) {
    return { error: e.code, message: e.rawMessage };
  } finally {
    t.push([m, performance.now() - t0]);
  }
};
let left = 0;
const report = (m, q, d, y) => {
  if (y?.error === 12) return void left++;
  if (!d.length) return void same++;
  if (++bad <= 8) console.log(m, JSON.stringify(q).slice(0, 260), '\n   ', d.slice(0, 6).join('\n    '));
};
await Promise.all(
  Array.from({ length: 4 }, async () => {
    while (next < list.length) {
      const [m, q] = list[next++],
        [x, y] = await Promise.all([ask(a, m, q, took.a), ask(b, m, q, took.b)]);
      report(m, q, diff(x, y), y);
      if (m === 'plan' && x.journeys?.length) {
        const ride = x.journeys[0].legs.map((l) => l.kind.value).find((v) => v?.tripId);
        if (ride) {
          const tq = { id: ride.tripId, date: ride.serviceDate, t: ride.from.dep + 120 };
          report(
            'getTrip',
            tq,
            diff(...(await Promise.all([ask(a, 'getTrip', tq, took.a), ask(b, 'getTrip', tq, took.b)]))),
          );
          const oq = {
            start: { case: 'onboard', value: { tripId: ride.tripId, serviceDate: ride.serviceDate } },
            to: q.to,
            time: ride.from.dep + 60,
            options: q.options,
          };
          report('onboard', oq, diff(...(await Promise.all([ask(a, 'plan', oq, took.a), ask(b, 'plan', oq, took.b)]))));
        }
        if (x.later) {
          const pq = { ...q, page: x.later, choose: undefined, via: q.via };
          report('later', pq, diff(...(await Promise.all([ask(a, 'plan', pq, took.a), ask(b, 'plan', pq, took.b)]))));
        }
      }
    }
  }),
);

const mid = (v) => {
  v = v
    .filter((x) => x[0] === 'plan')
    .map((x) => x[1])
    .sort((p, q) => p - q);
  return `plan median ${v[v.length >> 1]?.toFixed(0)} ms, 95% ${v[Math.floor(v.length * 0.95)]?.toFixed(0)} ms`;
};
console.log(
  `${stations.length} stations; ${same} the same, ${bad} differ, ${left} left to the server; A ${mid(took.a)}; B ${mid(took.b)}`,
);
process.exit(bad ? 1 : 0);
