// node two.mjs A B [n] [seed] compares two local releases. A and B are FILES[,WASM[,LIVE]].
import { cases, diff, TOWNS } from './cases.mjs';
import { client } from './local.mjs';
const [ua, ub, n = '200', seed = '1'] = process.argv.slice(2);
const a = client(ua),
  b = client(ub);
const stations = (await Promise.all(TOWNS.map((q) => a.search({ q, limit: 1 }))))
  .map((r) => r.results[0])
  .filter((p) => p?.kind === 1);
const base = Math.floor(Date.parse(`${process.env.DAY ?? '2027-01-11'}T00:00:00+01:00`) / 1000);
const list = cases(stations, base, +n, +seed, +(process.env.DAYS ?? 7)),
  took = { a: [], b: [] };
let same = 0,
  bad = 0,
  next = 0;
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
/** Asks both; what A says. */
const both = async (c, q, m = c) => {
  const [x, y] = await Promise.all([ask(a, c, q, took.a), ask(b, c, q, took.b)]),
    d = diff(x, y);
  if (!d.length) same++;
  else if (++bad <= 8) console.log(m, JSON.stringify(q).slice(0, 260), '\n   ', d.slice(0, 6).join('\n    '));
  return x;
};
await Promise.all(
  Array.from({ length: 4 }, async () => {
    while (next < list.length) {
      const [m, q] = list[next++],
        x = await both(m, q);
      if (m === 'plan' && x.journeys?.length) {
        const ride = x.journeys[0].legs.map((l) => l.kind.value).find((v) => v?.tripId);
        if (ride) {
          const tq = { id: ride.tripId, date: ride.serviceDate, t: ride.from.dep + 120 };
          await both('getTrip', tq);
          const oq = {
            start: { case: 'onboard', value: { tripId: ride.tripId, serviceDate: ride.serviceDate } },
            to: q.to,
            time: ride.from.dep + 60,
            options: q.options,
          };
          await both('plan', oq, 'onboard');
        }
        if (x.later) {
          const pq = { ...q, page: x.later, choose: undefined, via: q.via };
          await both('plan', pq, 'later');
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
console.log(`${stations.length} stations; ${same} the same, ${bad} differ; A ${mid(took.a)}; B ${mid(took.b)}`);
a.close();
b.close();
process.exitCode = bad ? 1 : 0;
