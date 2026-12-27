// Exercise the worker against the native planner with no server or network access.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { once } from 'node:events';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { Worker, parentPort, workerData } from 'node:worker_threads';

if (parentPort) {
  // Adapt the Web Worker APIs to a Node worker thread. A second download fails the test.
  const seen = new Set();
  globalThis.fetch = async url => {
    assert.equal(url.protocol, 'file:');
    // The longer run deliberately evicts compressed tiles.
    if (!workerData?.stress || !url.pathname.includes('/walk/')) {
      assert.ok(!seen.has(url.href), 'downloaded twice: ' + url);
    }
    seen.add(url.href);
    const type = url.pathname.endsWith('.wasm') ? 'application/wasm' : 'application/octet-stream';
    return new Response(await readFile(url), { headers: { 'content-type': type } });
  };
  globalThis.self = globalThis;
  globalThis.postMessage = data => parentPort.postMessage(data);
  await import('../../dist/kante-local/worker.mjs');
  parentPort.on('message', data => self.onmessage({ data }));
} else {
  const stress = process.argv.includes('--stress');
  const [native, at, ...moreDates] = process.argv.slice(2).filter(arg => !['--walk', '--stress', '--search'].includes(arg));
  if (!native || !at) throw new Error('Pass the native kante-client binary and an ISO departure in this timetable');
  const snapshot = fileURLToPath(new URL('../../dist/kante-local/transit.bin', import.meta.url));
  const worker = new Worker(new URL(import.meta.url), { workerData: { stress } });
  let id = 0;
  const ask = (from, to, departure = at) => send({ from, to, at: departure });
  async function send(data) {
    worker.postMessage({ id: ++id, ...data });
    const [answer] = await once(worker, 'message', { signal: AbortSignal.timeout(60000) });
    assert.equal(answer.id, id);
    return answer;
  }
  try {
    const bern = 'st:Parentch:1:sloid:7000', zurich = 'st:Parentch:1:sloid:3000', zermatt = 'st:Parentch:1:sloid:1689';
    if (process.argv.includes('--search')) {
      async function find(q, expected, options = {}) {
        const first = await send({ q, ...options });
        assert.ifError(first.error);
        const hit = first.result.results[0];
        assert.equal(hit?.name, expected);
        const warm = await send({ q, ...options });
        assert.deepEqual(warm.result, first.result);
        assert.equal(warm.stats.searchBytes, 0);
        console.log(q, first.stats, 'Warm ms', warm.stats.searchMs);
        return hit;
      }
      const from = await find('Marktgasse 10 Bern', 'Marktgasse 10');
      const to = await find('Bahnhofstrasse 45 Zürich', 'Bahnhofstrasse 45');
      assert.match(from.detail, /Bern/);
      assert.match(to.detail, /Zürich/);
      assert.equal((await find('Zürich HB', 'Zürich HB')).target, zurich);
      assert.equal((await find('Bundeshaus', 'Bundeshaus – Parlamentsgebäude', { near: from.target })).kind, 'Poi');
      const box = { southWest: { lat: 46.93, lon: 7.4 }, northEast: { lat: 46.96, lon: 7.5 } };
      const filtered = await send({ q: 'Zürich HB', within: box });
      assert.ifError(filtered.error);
      assert.ok(filtered.result.results.every(h => h.pos.latE7 >= 469300000 && h.pos.latE7 <= 469600000));
      assert.match((await send({ q: 'Bern', limit: 31 })).error, /limit/);
      assert.deepEqual((await send({ q: '' })).result.results, []);
      if (process.argv.includes('--walk')) {
        const trip = await ask(from.target, to.target);
        assert.ifError(trip.error);
        const legs = trip.result.journeys[0].legs;
        assert.equal(legs[0].kind, 'access');
        assert.equal(legs.at(-1).kind, 'egress');
        assert.ok(legs.some(l => l.kind === 'ride'));
        console.log('Address to address', trip.stats);
      }
    }
    for (const [from, to] of [[bern, zurich], [bern, zermatt], [zurich, bern]]) {
      const reference = JSON.parse(execFileSync(native, ['plan', snapshot, from, to, at], { encoding: 'utf8' }));
      assert.ok(reference.journeys.length, `No reference journey for ${from} → ${to}`);
      const warm = [];
      for (let i = 0; i <= 15; i++) {
        const { error, result, stats } = await ask(from, to);
        assert.ifError(error);
        assert.deepEqual(result, reference);
        if (i === 0) console.log(from, to, stats);
        else warm.push(stats.planMs);
      }
      console.log('Warm median (ms)', warm.sort((a, b) => a - b)[7]);
    }
    for (const time of [at, at.slice(0, 10) + 'T23:57']) {
      const board = await send({ board: bern, at: time, limit: 12 });
      assert.ifError(board.error);
      const rows = board.result.departures;
      assert.ok(rows.length && rows.length <= 12);
      assert.ok(rows.every((r, i) => r.stop.station === bern && (!i || rows[i - 1].dep <= r.dep)));
      for (const row of rows) {
        const { trip, tripIndex, serviceDate } = row;
        const detail = await send({ trip, tripIndex, serviceDate });
        assert.ifError(detail.error);
        const call = detail.result.calls[row.position];
        assert.deepEqual(call.stop, row.stop);
        assert.equal(call.dep, row.dep);
        assert.equal(call.pickup, true);
        assert.deepEqual(detail.result.calls.at(-1).stop, row.terminal);
      }
      assert.match((await send({ ...rows[0], trip: 'wrong' })).error, /does not match/);
      console.log('Checked', rows.length, 'scheduled departures at', time, 'in', board.stats.planMs, 'ms');
    }
    assert.match((await send({ board: bern, at, limit: 0 })).error, /limit/);
    assert.match((await send({ board: 'st:missing', at })).error, /unknown station/);
    if (stress) {
      const points = [[46.948, 7.4474], [47.371, 8.539], [47.556, 7.588], [46.2044, 6.1432],
        [46.0207, 7.7491], [46.5197, 6.6323], [46.0037, 8.9511], [46.9487, 7.4402]]
        .map(([lat, lon]) => ({ lat, lon }));
      for (let i = 0; i < 48; i++) {
        const { error, stats } = await ask(points[i % 8], points[(i * 3 + 1) % 8]);
        assert.ifError(error);
        if (i % 8 === 7) console.log('After', i + 1, 'coordinate searches, WASM bytes', stats.wasmBytes);
      }
    } else if (process.argv.includes('--walk')) {
      const a = { lat: 46.948, lon: 7.4474 }, b = { lat: 47.371, lon: 8.539 };
      const first = await ask(a, b);
      assert.ifError(first.error);
      const legs = first.result.journeys[0].legs;
      assert.equal(legs[0].kind, 'access');
      assert.equal(legs.at(-1).kind, 'egress');
      assert.ok(legs.some(l => l.kind === 'ride'));
      for (const leg of [legs[0], legs.at(-1)]) {
        assert.ok(leg.path.steps.length && leg.path.geometry.length > 1);
        assert.ok(leg.arr - leg.dep <= 900 && leg.path.dist_m > 0);
      }
      if (!process.argv.includes('--search')) assert.ok(first.stats.walkBytes > 0);
      console.log('Bern to Zürich with walking', first.stats);
      const warm = [];
      for (let i = 0; i < 15; i++) {
        const again = await ask(a, b);
        assert.ifError(again.error);
        assert.deepEqual(again.result, first.result);
        assert.equal(again.stats.walkBytes, 0);
        warm.push(again.stats.planMs);
      }
      console.log('Walking and transit warm median (ms)', warm.sort((a, b) => a - b)[7]);
      const reverse = await ask(b, a);
      assert.ifError(reverse.error);
      assert.equal(reverse.stats.walkBytes, 0);
      assert.ok(reverse.result.journeys.length);
      const mixed = await ask(a, zurich);
      assert.ifError(mixed.error);
      assert.equal(mixed.result.journeys[0].legs[0].kind, 'access');
      assert.equal(mixed.result.journeys[0].legs.at(-1).kind, 'ride');
      const nearby = await ask(a, { lat: 46.9487, lon: 7.4402 });
      assert.ifError(nearby.error);
      const walk = nearby.result.journeys.find(j => j.legs[0].kind === 'walk');
      assert.ok(walk && walk.arr > walk.dep && walk.legs[0].path.steps.length);
      assert.match((await ask(a, { lat: 0, lon: 0 })).error, /outside the walking network/);
      assert.match((await ask(a, { lat: NaN, lon: 0 })).error, /Expected a station/);
    }
    for (const date of moreDates) {
      const { error, stats } = await ask(bern, zurich, date);
      assert.ifError(error);
      console.log(date, stats.wasmBytes);
    }
    assert.match((await ask(bern, 'st:missing')).error, /unknown station/);
    assert.match((await ask(bern, zurich, 'bad time')).error, /invalid departure/);
    if (process.argv.includes('--search')) {
      // Run the real app adapter with its remote engine disabled.
      globalThis.location = { search: '?engine=off' };
      globalThis.Worker = class {
        constructor(url) {
          assert.equal(url, 'kante-local/worker.mjs');
          worker.on('message', data => this.onmessage({ data }));
        }
        postMessage(data) { worker.postMessage(data); }
      };
      const { KANTE } = await import('../../src/engine.ts');
      assert.equal(KANTE.available(), false);
      const [station, address] = await Promise.all([
        KANTE.search({ q: 'Zürich HB', limit: 1 }),
        KANTE.search({ q: 'Marktgasse 10 Bern', near: { latE7: 469480000, lonE7: 74474000 } }),
      ]);
      assert.equal(station.results[0].id, zurich);
      assert.ok(station.results[0].modes.includes(1));
      assert.equal(address.results[0].kind, 2);
      assert.ok(address.results[0].distM < 150);
      const pos = address.results[0].pos;
      const cafes = await KANTE.search({ q: '', near: pos, radiusM: 1000, tags: ['amenity:cafe'] });
      assert.ok(cafes.results.length && cafes.results.every(p => p.tag === 'amenity:cafe'));
      assert.ok((await KANTE.reverse(pos)).distM < 10);
      const { fromSwiss } = await import('../../src/swiss-time.ts');
      const time = at.length === 16 ? fromSwiss(at.slice(0, 10), at.slice(11)) / 1000 : Date.parse(at) / 1000;
      const rows = await KANTE.departures({ at: { case: 'station', value: bern }, limit: 200, time });
      assert.equal(rows.departures.length, 200);
      const { KANTE_BOARD } = await import('../../src/engine-departures.ts');
      const board = KANTE_BOARD.toBoard({ name: 'Bern', edges: [] }, rows);
      assert.equal(board.length, 200);
      assert.ok(board.every(d => d.shown.to && d.time >= time * 1000 && !d.live));
      const row = rows.departures[0];
      const quay = await KANTE.departures({ at: { case: 'quay', value: row.quayId }, time });
      assert.ok(quay.departures.length && quay.departures.every(d => d.quayId === row.quayId));
      const trip = await KANTE.trip(row.tripId, row.serviceDate);
      assert.equal(trip.calls[row.seq].dep, row.dep);
      assert.equal(trip.calls[row.seq].quay.id, row.quayId);
      assert.ok(trip.calls[row.seq].quay.pos.latE7 > 460000000);
      const req = { start: { case: 'from', value: { id: bern } }, to: { id: zurich }, time, options: { modes: [1] } };
      const planned = await KANTE.plan(req);
      const ride = planned.journeys[0].legs.find(l => l.kind.case === 'ride').kind.value;
      assert.ok(ride.from.quay.pos.lonE7 && ride.to.quay.pos.lonE7 && ride.geometry);
      assert.equal(ride.line.mode, 1);
      const onboard = await KANTE.plan({ ...req, time: ride.from.dep + 1, start: { case: 'onboard',
        value: { tripId: ride.tripId, serviceDate: ride.serviceDate, nextSeq: ride.from.seq + 1 } } });
      assert.ok(onboard.journeys.some(j => j.legs[0].kind.value.onboard));
      const via = await KANTE.plan({ ...req, via: [{ station: (await KANTE.search({ q: 'Olten' })).results[0].id, stayS: 120 }] });
      assert.ok(via.journeys.length);
      const later = await KANTE.plan({ ...req, page: planned.later });
      assert.ok(later.journeys.some(j => j.dep > planned.journeys.at(-1).dep));
      const earlier = await KANTE.plan({ ...req, page: planned.earlier });
      assert.ok(earlier.journeys.length && earlier.journeys.every(j => j.dep < Math.min(...planned.journeys.map(x => x.dep))));
      const by = await KANTE.plan({ ...req, arriveBy: true });
      assert.ok(by.journeys.length && by.journeys.every(j => j.arr <= time));
      const stepFree = await KANTE.plan({ ...req, options: { stairs: 3 } });
      assert.ok(stepFree.journeys.length);
      await assert.rejects(KANTE.plan({ ...req, time: 1000 }), e => e.code === 11);
      await assert.rejects(KANTE.trip('bad id', row.serviceDate), e => e.code === 5);
      if (process.argv.includes('--walk')) {
        const to = (await KANTE.search({ q: 'Bahnhofstrasse 45 Zürich' })).results[0];
        const door = await KANTE.plan({ ...req, start: { case: 'from', value: { pos } }, to: { pos: to.pos } });
        const legs = door.journeys[0].legs;
        assert.ok(legs[0].kind.value.steps.length && legs.at(-1).kind.value.geometry);
        const through = await KANTE.plan({ ...req, start: { case: 'from', value: { pos } }, options: {},
          via: [{ place: { pos: { latE7: 469487000, lonE7: 74402000 } }, stayS: 120 }] });
        assert.ok(through.journeys.some(j => j.legs.some(l => l.kind.case === 'walk' && l.kind.value.kind === 5)));
        const short = await KANTE.plan({ ...req, start: { case: 'from', value: { pos } },
          to: { id: bern, pos: { latE7: 469487000, lonE7: 74402000 } }, arriveBy: true });
        assert.equal(short.walkOnly.arr, time);
        assert.ok(short.walkOnly.dep < time && short.walkOnly.legs[0].kind.value.steps.length);
        const walk = await KANTE.walk({ from: { pos }, to: { pos: {latE7:469487000,lonE7:74402000} }, time });
        assert.ok(walk.steps.length && walk.distanceM > 0);
        const { routed } = await import('../../src/engine-walk.ts');
        const rendered = routed(walk);
        assert.ok(rendered.net && rendered.dirs.length && rendered.coords.length > 1);
        assert.ok(rendered.coords.every(([x, y]) => x > 7 && x < 8 && y > 46 && y < 47));
      }
      // With a configured remote service, none of the scheduled requests or
      // errors can fall through to its RPC endpoints. Only the metadata probe runs.
      const requests = [];
      globalThis.location.search = '?kante=http://localhost:1';
      globalThis.fetch = async url => { requests.push(String(url)); throw new Error('unreachable'); };
      const { KANTE: enabled } = await import('../../src/engine.ts?configured');
      enabled.load();
      await enabled.ready();
      await Promise.all([enabled.plan(req), enabled.trip(row.tripId, row.serviceDate),
        enabled.search({ q: 'Olten' }), enabled.departures({ at: { case: 'station', value: bern }, time })]);
      await assert.rejects(enabled.plan({ ...req, to: { id: 'st:missing' } }));
      assert.ok(requests.length && requests.every(url => url.endsWith('/GetMeta')));
      console.log('Local UI requests passed with RPC disabled and with an unreachable backend');
    }
  } finally {
    await worker.terminate();
  }
}
