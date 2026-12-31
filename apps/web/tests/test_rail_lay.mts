// Trains on their own tracks, the page's part (src/app/rail-lay.ts) and the worker's (src/app/rail-desk.ts) together, with the real tracks and trains of Bern:
// what is asked for and when, what comes too late, what fails first, and what the drawn vehicle makes of it.
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { decodePath, ll, Mode, type Coord } from '../src/kante-api.ts';
import { geometry, type Hop, type Trip } from '../src/own-wire.ts';
import { OwnRails } from '../src/app/own-rails.ts';
import { VehicleFleet, type LayoutVehicle, type Placed } from '../src/live.ts';
import { distM } from '../src/geo.ts';
import { decodeRailData, encodeRailTileRaw, partitionRailLines } from '../scripts/rail-tiles.mts';
import { RailDesk, type RailAnswer, type RailAsk } from '../src/app/rail-desk.ts';
import { RailLay, type RailVehicle } from '../src/app/rail-lay.ts';
import { ROOT, check, eq, finish, group, testAsync, withRules } from './test-util.mts';

import { loadRules, rulesNow } from '../src/rules.ts';
import { RailTracks } from '../src/rail-tracks.ts';

withRules();
await loadRules();

const data = (f: string) => fs.readFileSync(path.join(ROOT, 'apps/ios/Santiago/Resources/Data/Map', f)),
  raw = decodeRailData(new Uint8Array(data('rails.bin')))!,
  parts = partitionRailLines(raw),
  made = new Map<string, Uint8Array>();
function tile(key: string) {
  if (!made.has(key)) {
    const all = encodeRailTileRaw(raw, parts.get(key)!),
      head = Buffer.alloc(12);
    head.write('SNRT');
    head.writeUInt32LE(1, 4);
    head.writeUInt32LE(all.length, 8);
    made.set(key, new Uint8Array(Buffer.concat([head, zlib.deflateRawSync(all, { level: 1 })])));
  }
  return made.get(key)!;
}
type Ride = Record<'from' | 'to', [number, number]> & { onto?: [number, number] } & Partial<
    Record<'behind' | 'way' | 'onward', { path: number; start: number; end: number }>
  >;
const bern = JSON.parse(
    fs.readFileSync(path.join(ROOT, 'apps/ios/SantiagoTests/Fixtures/bern-rides.json'), 'utf8'),
  ) as { rides: Ride[]; ways: string[] },
  coord = ([lat, lon]: [number, number]) => ({ latE7: Math.round(lat * 1e7), lonE7: Math.round(lon * 1e7) }) as Coord,
  HERE = '533-360',
  BESIDE = '532-360';
type V = RailVehicle & { id: string };
const trains = bern.rides.map((r, i) => {
  const way = (w?: Ride['way']) => w && { path: bern.ways[w.path], span: { start: w.start, end: w.end } },
    standing = r.from.join() === r.to.join();
  return {
    ...{ id: `t${i}`, line: { mode: Mode.RAIL }, from: coord(r.from), to: coord(r.to), dep: 0, arr: 300, nextSeq: 3 },
    ...{ point: standing ? coord(r.from) : undefined, behind: way(r.behind), way: way(r.way) },
    onward: r.onto ? { dep: 360, way: way(r.onward) } : undefined,
  } as unknown as V;
});
check(parts.has(HERE) && parts.has(BESIDE), 'the tiles are where the test thinks');

/** A page and its worker, with everything in the test's hands. */
function setup(list = trains.slice(0, 12)) {
  const s = {
    ...{ on: true, mayLoad: true, now: 0, tiles: [HERE], broken: new Set<string>(), pauses: 0 },
    ...{ asks: [] as RailAsk[], fetched: [] as string[], answers: [] as RailAnswer[], held: [] as RailAnswer[] },
    ...{ hold: false, timers: [] as { at: number; fn: () => void }[], list, came: [] as number[] },
  };
  const hears = (m: RailAnswer) => (page.answer(m), rails.answer(m));
  const desk = new RailDesk({
    post: (m) => {
      s.answers.push(m);
      s.hold ? s.held.push(m) : queueMicrotask(() => hears(m));
    },
    fetch: async (url) => {
      const name = url.replace('rails/', '');
      s.fetched.push(name);
      const body =
        name === 'index.json'
          ? Buffer.from(JSON.stringify({ tiles: [...parts.keys()] }))
          : name === 'platforms.bin'
            ? data('platform-tracks.bin')
            : name === 'all.bin'
              ? data('rails.bin')
              : tile(name.replace('.bin', ''));
      return { ok: !s.broken.has(name), arrayBuffer: async () => new Uint8Array(body).buffer as ArrayBuffer };
    },
    pause: async () => void s.pauses++,
  });
  const host = {
    ...{ mayLoad: () => s.mayLoad, dirUrl: () => 'rails/', now: () => s.now },
    post: (m: RailAsk) => {
      s.asks.push(m);
      void desk.take(m);
    },
    later: (ms: number, fn: () => void) => void s.timers.push({ at: s.now + ms, fn }),
  };
  const page = new RailLay<V>({
    ...{ ...host, on: () => s.on, tiles: () => s.tiles, key: (v) => v.id },
    ...{ list: () => s.list, set: (l) => void (s.list = l) },
  });
  const rails = new OwnRails({ ...host, came: (ver) => void s.came.push(ver) });
  /** Time goes on, and what was to happen by then happens. */
  const wait = async (ms = 0) => {
    s.now += ms;
    const due = s.timers.filter((t) => t.at <= s.now);
    s.timers = s.timers.filter((t) => t.at > s.now);
    due.forEach((t) => t.fn());
    for (let i = 0; i < 40; i++) await new Promise((done) => setImmediate(done));
  };
  const laid = () => s.list.filter((v) => v.way?.laid || v.behind?.laid || v.onward?.way?.laid).length,
    lays = () => s.asks.flatMap((a) => (a.type === 'layRail' ? [a.vehicles.length] : []));
  return { s, page, rails, desk, wait, laid, lays };
}

group('What is loaded, and what for');
await testAsync('trains are laid, in slices, and nothing is asked twice', async () => {
  const { s, page, wait, laid, lays } = setup();
  page.look();
  await wait();
  eq(laid(), 12);
  eq(lays().join(), '12', 'one batch');
  check(s.pauses > 1, `${s.pauses} pauses for the streets`);
  const last = s.answers.filter((a) => a.type === 'laidRail');
  eq(last.filter((a) => a.type === 'laidRail' && a.last).length, 1, 'one end');
  page.look();
  await wait();
  eq(lays().length, 1, 'nothing new, nothing asked');
  s.list = page.dress([...trains.slice(0, 12), trains[20]]);
  eq(laid(), 12, 'those known are laid at once');
  page.look();
  await wait();
  eq(lays().join(), '12,1', 'only the new one');
});
await testAsync('while a batch is on its way there is no other; then comes the newest', async () => {
  const { s, page, wait, lays } = setup();
  page.look();
  s.hold = true;
  for (let i = 0; i < 3; i++) {
    await wait();
    const now = s.held.splice(0);
    now.filter((m) => m.type !== 'laidRail').forEach((m) => page.answer(m));
    if (now.some((m) => m.type === 'laidRail')) s.held.push(...now.filter((m) => m.type === 'laidRail'));
  }
  eq(lays().join(), '12');
  for (const n of [20, 30, 40]) {
    s.list = page.dress(trains.slice(0, n));
    page.look();
  }
  eq(lays().join(), '12', 'it waits');
  s.hold = false;
  s.held.splice(0).forEach((m) => page.answer(m));
  await wait();
  eq(lays().join(), '12,28', 'then all that came meanwhile, once');
});
await testAsync('it loads on the public map only, also the second time and after a wait', async () => {
  const { s, page, wait, laid } = setup();
  s.mayLoad = false;
  page.look();
  await wait(1e6);
  eq(s.fetched.length, 0);
  s.mayLoad = true;
  s.broken.add(`${HERE}.bin`);
  page.look();
  await wait();
  const n = s.fetched.length;
  check(s.fetched.includes(`${HERE}.bin`), 'asked for, and it failed');
  s.mayLoad = false;
  s.broken.clear();
  await wait(1e6);
  eq(s.fetched.length, n, 'no second time');
  s.mayLoad = true;
  page.look();
  await wait();
  eq(laid(), 12);
  const other = setup();
  other.page.look();
  other.s.mayLoad = false;
  await other.wait();
  eq(other.s.fetched.sort().join(), 'index.json,platforms.bin', 'the list came late: no tiles any more');
});
await testAsync('the platforms fail and come later: asked for with growing gaps, and laid anew', async () => {
  const { s, page, wait } = setup(trains);
  s.broken.add('platforms.bin');
  page.look();
  await wait();
  const times = () => s.fetched.filter((f) => f === 'platforms.bin').length,
    ends = () => s.list.map((v) => v.behind?.laid?.pts.at(-1)?.join());
  eq(times(), 1);
  const before = ends();
  await wait(5100);
  eq(times(), 2);
  await wait(5100);
  eq(times(), 2, 'not yet');
  await wait(5100);
  eq(times(), 3);
  s.broken.clear();
  await wait(20_100);
  eq(times(), 4);
  const other = ends().filter((e, i) => e !== before[i]).length;
  check(other > 0, `${other} trains stand at another track`);
  await wait(1e6);
  eq(times(), 4, 'it is there');
});

/** Metres from `p` to the line `pts`. */
const fromLine = (p: LngLat, pts: LngLat[]) => {
  const kx = 111320 * Math.cos((p[1] * Math.PI) / 180),
    flat = pts.map(([x, y]) => [(x - p[0]) * kx, (y - p[1]) * 110540]);
  return Math.min(
    ...flat.slice(1).map(([x, y], i) => {
      const [a, b] = flat[i],
        [dx, dy] = [x - a, y - b],
        t = Math.min(1, Math.max(0, -(a * dx + b * dy) / (dx * dx + dy * dy || 1)));
      return Math.hypot(a + t * dx, b + t * dy);
    }),
  );
};

group('Flat, tilted, late, better');
await testAsync('laid, not laid, laid; and an answer that comes when it is flat changes nothing', async () => {
  const { s, page, wait, laid } = setup();
  s.on = false;
  page.look();
  await wait();
  eq(s.asks.length, 0, 'flat, or the old look: nothing is loaded');
  s.on = true;
  s.hold = true;
  page.look();
  for (let i = 0; i < 3; i++) {
    await wait();
    if (!s.held.some((m) => m.type === 'laidRail')) s.held.splice(0).forEach((m) => page.answer(m));
  }
  s.on = false;
  page.look();
  s.held.splice(0).forEach((m) => page.answer(m));
  eq(laid(), 0, 'too late');
  s.on = true;
  page.look();
  eq(laid(), 12, 'known by now');
  s.on = false;
  page.look();
  eq(laid(), 0);
  check(
    s.list.every((v) => !v.laidPoint),
    'nor any point',
  );
});
await testAsync(
  'one tile is missing first: the better way is taken in the middle of the hop, and flat the old one',
  async () => {
    // (a train that comes from the west into Bern: its way begins in the tile beside)
    const long = trains.filter((v) => v.way && distM(ll(v.from), ll(v.to)) > 8000),
      { s, page, wait } = setup(long);
    s.tiles = [HERE, BESIDE];
    s.broken.add(`${HERE}.bin`);
    page.look();
    await wait();
    const fleet = new VehicleFleet<LayoutVehicle>();
    let at = 0,
      shown = new Map<string, Placed<LayoutVehicle>>();
    const step = () => {
      at += 100;
      const list = s.list.map(
          (v): LayoutVehicle => ({ ...v, tripId: v.id, serviceDate: '', line: { mode: Mode.RAIL }, t: 0 }),
        ),
        now = 100 + at / 1000;
      shown = new Map(fleet.frame(list, now, now, { zoom: 14 }).placed.map((P) => [P.v.tripId, P]));
    };
    step();
    const first = s.list.map((v) => v.way?.laid);
    s.broken.clear();
    await wait(5100);
    step();
    const changed = s.list.filter((v, i) => first[i] && v.way?.laid && v.way.laid.shape !== first[i]!.shape);
    check(changed.length > 0, `${changed.length} of ${long.length} have a better way`);
    const way = new Map(changed.map((v) => [v.id, v.way!.laid!.pts])),
      off = () => changed.map((v) => fromLine(shown.get(v.id)!.at, way.get(v.id)!));
    check(Math.max(...off()) < 0.05, 'and are drawn on it at once');
    s.on = false;
    page.look();
    step();
    check(Math.max(...off()) > 0.2, 'flat: as they were sent');
    s.on = true;
    page.look();
    step();
    check(Math.max(...off()) < 0.05, 'tilted: on their tracks again');
  },
);
await testAsync('new tracks that change nothing for a train send nothing back', async () => {
  const { s, page, wait } = setup();
  page.look();
  await wait();
  s.answers.length = 0;
  s.tiles = [HERE, [...parts.keys()].find((t) => Math.abs(+t.split('-')[0] - 533) > 3)!];
  page.look();
  await wait();
  const all = s.answers.flatMap((a) => (a.type === 'laidRail' ? a.results : []));
  check(all.length === 12 && all.every((r) => !r.laid), `${all.filter((r) => r.laid).length} of ${all.length} sent`);
});

group('The vehicle they sit in');
/** As own.ts tells of one. */
const ownHop = (v: V, mode: Hop['mode'] = 'rail'): Trip => {
  const of = (w: V['way']) => ({
      ...{ path: w?.path ?? null, start: w?.span?.start ?? 0, end: w?.span?.end ?? 1 },
      ...{ motion: null, run: null, survey: null },
    }),
    at = (c: Coord) => [c.latE7 / 1e7, c.lonE7 / 1e7],
    { dep, arr, nextSeq } = v;
  return {
    id: v.id,
    hop: {
      ...{ from: at(v.from!), to: at(v.to!), dep, arr, seq: nextSeq, mode, name: null, onRequest: false },
      ...{ way: of(v.way), behind: v.behind ? of(v.behind) : null },
      onward: v.onward?.way?.path
        ? { seq: nextSeq + 1, to: at(v.to!), dep: v.onward.dep, arr: v.onward.dep + 60, way: of(v.onward.way) }
        : null,
    },
  };
};
const goes = trains.filter((v) => v.way).slice(0, 12),
  /** The one they are found to be in. */
  ME = goes[0].id;
await testAsync('all tracks at once while they go in a train, and no file says where that is', async () => {
  const { s, rails, wait } = setup(goes),
    rides = goes.map((v) => ownHop(v));
  // (flat: the map itself needs none)
  s.on = false;
  eq(rails.lay(rides, false, null), null, 'they are in none');
  eq(rails.lay(rides, false, 'car'), null, 'in another vehicle, with trains beside it');
  eq(rails.lay([ownHop(goes[0], 'bus')], false, ME), null, 'a bus has no rails');
  eq(rails.lay([ownHop(goes[0], 'bus'), ownHop(goes[1])], false, ME), null, 'nor with a train beside it');
  s.mayLoad = false;
  eq(rails.lay(rides, false, ME), null, 'data are dear, or there is no network');
  await wait();
  eq([s.fetched.length, s.asks.length], [0, 0]);
  s.mayLoad = true;
  for (let i = 0; i < 3; i++) eq(rails.lay(rides, false, ME), null, 'as they were sent until the tracks are there');
  await wait();
  eq([s.fetched.sort().join(), s.came], ['all.bin,platforms.bin', [1]]);
  const asked = rails.lay(rides, false, ME)!;
  await wait();
  const hops = (await asked)!;
  eq(hops.length, rides.length);
  for (const [i, h] of hops.entries()) eq([h.way.path, h.dep], [rides[i].hop.way.path, rides[i].hop.dep]);
  check(
    hops.every((h) => h.way.survey && decodePath(h.way.survey.points, 7).length > 1),
    'each on its tracks',
  );
  eq(s.fetched.length, 2, 'and nothing more was loaded');
});
await testAsync('on the same tracks as the map has it, for which no tile is loaded any more', async () => {
  const { s, page, rails, wait, laid } = setup(goes);
  rails.lay([ownHop(goes[0])], false, ME);
  await wait();
  page.look();
  await wait();
  eq(laid(), goes.length);
  eq(s.fetched.filter((f) => /^\d/.test(f)).length, 0, 'no tile');
  const asked = rails.lay(
    goes.map((v) => ownHop(v)),
    false,
    ME,
  )!;
  await wait();
  const off = (await asked)!.map((h, i) => {
    const mine = decodePath(h.way.survey!.points, 7),
      map = s.list[i].way!.laid!.pts;
    return mine.length === map.length ? Math.max(...mine.map((p, k) => distM(p, map[k]))) : Infinity;
  });
  check(Math.max(...off) < 0.05, `${off.map((m) => m.toFixed(2))} m`);
});
await testAsync('it goes on the track that was measured, and no more some metres beside it', async () => {
  const all = trains.filter((v) => v.way && distM(ll(v.from), ll(v.to)) > 300),
    { rails, wait } = setup(all),
    rides = all.map((v) => ownHop(v)),
    survey = RailTracks.decode(new Uint8Array(data('rails.bin')))!;
  rails.lay(rides, false, all[0].id);
  await wait();
  const asked = rails.lay(rides, false, all[0].id)!;
  await wait();
  const laid = (await asked)!;
  /** How far the places that the rules have the vehicle at are from the next track (m), all along what is known of its way: of a long hop an answer tells the stretch around the train. */
  let tracker = 70_000;
  const away = (hops: Hop[]) =>
    hops
      .flatMap((h) => {
        const ask = { tracker: ++tracker, mode: h.mode },
          { end } = geometry(rulesNow()!, { ...ask, hops: [{ ...h, behind: null, onward: null }] })!;
        return Array.from({ length: 21 }, (_, k) => {
          const share = h.way.start + ((h.way.end - h.way.start) * k) / 20,
            [lat, lon] = geometry(rulesNow()!, { ...ask, metres: end * share })!.point!;
          return Math.min(60, ...survey.places([lon, lat], 60).map((p) => p.away));
        });
      })
      .sort((a, b) => a - b);
  const [before, after] = [rides.map((r) => r.hop), laid].map(away),
    at = (of: number[], share: number) => of[Math.floor(share * (of.length - 1))],
    say = (of: number[]) => [0.5, 0.9, 1].map((q) => at(of, q).toFixed(2)).join(' / ');
  console.log(
    `  ${all.length} trains, median / 90 % / most: ${say(before)} m as sent, ${say(after)} m on their tracks`,
  );
  check(at(after, 1) < 0.1 && at(after, 0.5) < at(before, 0.5), `${say(before)}, then ${say(after)}`);
  survey.close();
});
await testAsync(
  'tiles that the map has loaded before make room for all, and those under way are too late',
  async () => {
    const { s, page, rails, wait, laid } = setup(goes);
    page.look();
    await wait();
    eq(laid(), goes.length);
    s.tiles = [HERE, BESIDE];
    page.look();
    rails.lay([ownHop(goes[0])], false, ME);
    await wait();
    eq(laid(), goes.length);
    const asked = rails.lay([ownHop(goes[0])], true, ME)!;
    await wait();
    check((await asked)![0].way.survey, 'they are all there');
  },
);
await testAsync('it fails: asked for again with growing gaps, and only when somebody needs it', async () => {
  const { s, rails, wait } = setup(goes),
    ask = () => rails.lay([ownHop(goes[0])], false, ME),
    times = () => s.fetched.filter((f) => f === 'all.bin').length;
  s.broken.add('all.bin');
  ask();
  await wait();
  ask();
  await wait(5100);
  eq([times(), s.came.length], [1, 0]);
  ask();
  await wait();
  ask();
  await wait(5100);
  ask();
  eq(times(), 2, 'not yet');
  await wait(5100);
  s.broken.clear();
  ask();
  await wait();
  eq([times(), s.came.length], [3, 1]);
});
await testAsync('a worker that says nothing, or is gone, holds nothing up', async () => {
  const { s, rails, wait } = setup(goes),
    ask = () => rails.lay([ownHop(goes[0])], false, ME);
  ask();
  await wait();
  s.hold = true;
  const slow = ask()!;
  await wait(3100);
  eq(await slow, null, 'as it was sent');
  s.held.splice(0).forEach((m) => rails.answer(m));
  const lost = ask()!;
  rails.reset();
  eq([await lost, ask()], [null, null]);
});
finish('rail_lay');
