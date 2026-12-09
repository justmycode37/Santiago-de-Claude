// The departure board of each platform, as the app builds it (src/engine-departures.ts KANTE_BOARD.load()), the two
// ways it can ask a Kante engine: one call per board, the quays' own next departures in the same answer (the meta
// feature "departures-top-up"), and the old way, the board and then each sparse quay by itself. Both boards must be
// the same, byte for byte, for every edge of every stop asked. Real platform data (dist/platforms-*.bin: run
// `npm run build` first) and a real engine; the time is fixed, and the page's clock with it. Exit code 1 on a
// difference.
//
//   node --experimental-test-module-mocks tools/perf/kante-boards.mts <engine url> [sample stops, default 40]
import { mock } from 'node:test';
import { readdirSync, readFileSync } from 'node:fs';
import { gunzipSync } from 'node:zlib';
import { Code, ConnectError } from '@connectrpc/connect';
import { kanteClient } from '../kante-client.mts';
import { unpackPlatforms } from '../../src/platform-pack.ts';
import { PlatformIndex, type PlatformStop } from '../../src/platform-index.ts';

const [url = 'http://127.0.0.1:8080', sample = '40'] = process.argv.slice(2);
const k = kanteClient(url);
const TIMES = ['2026-12-14T08:00:00+01:00', '2026-12-14T22:30:00+01:00', '2026-12-15T01:30:00+01:00'];

let at = 0, oneCall = false, calls = 0, quayCalls = 0;
const KANTE = {
  // (as src/engine.ts has them)
  stationIdOf: (uic: string | number) => { const n = Number(uic); return n > 8500000 && n < 8600000 ? 'st:Parentch:1:sloid:' + (n - 8500000) : null; },
  failure: (e: unknown) => (ConnectError.from(e).code === Code.InvalidArgument ? 'refused' : 'down'),
  has: (f: string) => oneCall && f === 'departures-top-up',
  departures: (req: Parameters<typeof k.departures>[0]) => {
    calls++;
    if (req.at?.case === 'quay') quayCalls++;
    return k.departures({ ...req, time: at });
  },
};
mock.module(new URL('../../src/engine.ts', import.meta.url).href, { exports: { KANTE } });
mock.module(new URL('../../src/now.ts', import.meta.url).href, { exports: { nowS: () => at, nowMs: () => at * 1000 } });
// (by its URL: it is the page's, typed against the DOM, which the tools' type check has not got)
const { KANTE_BOARD }: { KANTE_BOARD: { load(uic: string, stop: PlatformStop, edge?: number | null): Promise<unknown[]> } } =
  await import(new URL('../../src/engine-departures.ts', import.meta.url).href);

const file = readdirSync('dist').find((f) => /^platforms-.*\.bin$/.test(f));
if (!file) throw new Error('no dist/platforms-*.bin: run npm run build');
const pack = unpackPlatforms(new Uint8Array(gunzipSync(readFileSync(`dist/${file}`)))); // (gzipped, as the page gets it)
if (!pack) throw new Error(`cannot read dist/${file}`);
const PLATFORMS = new PlatformIndex();
PLATFORMS.load(pack);

// the stops asked: big stations, a small one, tram stops, and a sample of the rest with more than one edge
const named = ['Bern', 'Bern Wankdorf', 'Zürich HB', 'Gümligen', 'Bern, Zytglogge', 'Zürich, Central'];
const all = [...PLATFORMS].filter(([id]) => KANTE.stationIdOf(id));
const stops: [string, PlatformStop][] = named.map((n) => all.find(([, s]) => s.name === n)).filter((x): x is [string, PlatformStop] => !!x);
const rest = all.filter(([, s]) => s.edges.length > 1 && !named.includes(s.name));
for (let i = 0; i < Number(sample); i++) stops.push(rest[Math.floor((i * 7919) % rest.length)]);

let boards = 0, differ = 0, topped = 0;
const per = { one: { calls: 0, quays: 0 }, two: { calls: 0, quays: 0 } };
for (const t of TIMES) {
  at = Math.floor(Date.parse(t) / 1000);
  for (const [id, st] of stops) {
    for (const edge of [null, ...st.edges.map((_, i) => i)]) {
      const board = async (one: boolean) => {
        oneCall = one; calls = 0; quayCalls = 0;
        const b = JSON.stringify(await KANTE_BOARD.load(id, st, edge));
        const p = per[one ? 'one' : 'two']; p.calls += calls; p.quays += quayCalls;
        return [b, quayCalls] as const;
      };
      const [two, asked] = await board(false);
      const [one] = await board(true);
      boards++;
      if (asked) topped++;
      if (one !== two) {
        differ++;
        console.log(`DIFFERENT: ${st.name} (${id}) edge ${edge ?? 'whole'} at ${t}`);
      }
    }
  }
}
console.log(`${stops.length} stops (${stops.slice(0, named.length).map(([, s]) => s.name).join(', ')} and ${stops.length - named.length} more), ${TIMES.length} times: ${boards} boards, ${topped} with quays asked by themselves the old way`);
console.log(`calls: old way ${per.two.calls} (${per.two.quays} for quays), one call ${per.one.calls} (${per.one.quays} for quays)`);
console.log(differ ? `${differ} boards differ` : 'every board the same, byte for byte');
process.exit(differ ? 1 : 0);
