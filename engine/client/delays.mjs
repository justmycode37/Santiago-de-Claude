// node delays.mjs URL OUT [hours] [seed]: a SIRI-ET feed of made-up delays, cancellations, skipped stops, changed platforms
// and extra trips for the day the comparisons ask about, from the timetable of the engine at URL. For KANTE_RT_FILE.
import { createClient } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { writeFile } from 'node:fs/promises';
import { Engine } from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import { rng, TOWNS } from './cases.mjs';
const [url, out, hours = '20', seed = '1'] = process.argv.slice(2);
const c = createClient(Engine, createGrpcWebTransport({ baseUrl: url, useBinaryFormat: true }));
const r = rng(+seed),
  base = Date.parse(`${process.env.DAY ?? '2027-01-11'}T00:00:00+01:00`) / 1000;
const pool = async (list, f) => {
  const q = [...list],
    done = [];
  await Promise.all(
    Array.from({ length: 12 }, async () => {
      for (let x; (x = q.pop()) !== undefined; ) done.push(await f(x));
    }),
  );
  return done;
};
const stations = (await pool(TOWNS, (q) => c.search({ q, limit: 1 })))
  .map((x) => x.results[0])
  .filter((p) => p?.kind === 1);
const trips = new Map();
await pool(
  stations.flatMap((s) => Array.from({ length: +hours }, (_, h) => [s, base + (4 + h) * 3600])),
  async ([s, time]) => {
    for (const d of (await c.departures({ at: { case: 'station', value: s.id }, time, limit: 60 })).departures)
      trips.set(d.serviceDate + d.tripId, d);
  },
);
const keys = [...trips.keys()].sort(),
  esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
const iso = (t) => new Date(t * 1000).toISOString().slice(0, 19) + 'Z',
  tag = (n, v) => (v === undefined || v === '' ? '' : `<${n}>${esc(String(v))}</${n}>`);
const kinds = {},
  now = +(process.env.NOW ?? base + 3 * 3600);
const parts = await pool(
  keys.map((k) => [k, r(), r(), r(), Math.floor(r() * 1e9)]),
  async ([k, kind, size, where, sub]) => {
    const d = trips.get(k),
      t = await c.getTrip({ id: d.tripId, date: d.serviceDate, t: d.dep }),
      rr = rng(sub),
      n = t.calls.length;
    if (n < 2) return '';
    const what =
      kind < 0.3
        ? 'on time'
        : kind < 0.72
          ? 'late'
          : kind < 0.78
            ? 'very late'
            : kind < 0.84
              ? 'cancelled'
              : kind < 0.9
                ? 'skips'
                : kind < 0.95
                  ? 'platform'
                  : kind < 0.97
                    ? 'extra'
                    : 'early';
    kinds[what] = (kinds[what] ?? 0) + 1;
    let by =
      what === 'late'
        ? Math.round(size * size * 1500)
        : what === 'very late'
          ? 1800 + Math.round(size * 7200)
          : what === 'early'
            ? -Math.round(size * 90)
            : 0;
    const from = Math.floor(where * n),
      shift = what === 'extra' ? 420 : 0,
      skip = new Set(what === 'skips' ? [from, Math.min(n - 1, from + 1 + Math.floor(size * 3))] : []);
    const calls = t.calls
      .map((x, i) => {
        if (i >= from && what === 'late') by = Math.max(0, by + Math.round((rr() - 0.5) * 120));
        const late = what === 'late' && i < from / 2 ? 0 : by,
          [arr, dep] = [x.aimedArr ?? x.arr, x.aimedDep ?? x.dep];
        const times = (n, v, e) =>
          v ? tag(`Aimed${n}Time`, iso(v + shift)) + tag(`Expected${n}Time`, iso(v + shift + e)) : '';
        return (
          `<EstimatedCall>${tag('StopPointRef', x.quay?.id || x.stationId || '')}${tag('Order', i + 1)}${skip.has(i) ? tag('Cancellation', true) : ''}` +
          `${i ? times('Arrival', arr, late) : ''}${i < n - 1 ? times('Departure', dep, late) : ''}` +
          `${what === 'platform' && i === from ? tag('DeparturePlatformName', 1 + Math.floor(size * 12)) : ''}</EstimatedCall>`
        );
      })
      .join('');
    return (
      `<EstimatedVehicleJourney>${tag('DataFrameRef', d.serviceDate)}${tag('DatedVehicleJourneyRef', `made-up:${sub}`)}${tag('PublishedLineName', t.line?.name ?? '')}${tag('DestinationName', t.headsign)}` +
      `${what === 'cancelled' ? tag('Cancellation', true) : ''}${what === 'extra' ? tag('ExtraJourney', true) + tag('VehicleMode', 'rail') : ''}${size > 0.95 ? tag('PredictionInaccurate', true) : ''}<EstimatedCalls>${calls}</EstimatedCalls></EstimatedVehicleJourney>`
    );
  },
);
await writeFile(
  out,
  `<Siri><ServiceDelivery><ResponseTimestamp>${iso(now)}</ResponseTimestamp>${parts.sort().join('')}</ServiceDelivery></Siri>`,
);
console.log(keys.length, 'trips', JSON.stringify(kinds));
