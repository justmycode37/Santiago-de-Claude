// Trains on their own tracks, the page's part (src/app/rail-lay.ts) and the worker's (src/app/rail-desk.ts) together, with the real tracks and trains of Bern:
// what is asked for and when, what comes too late, what fails first, and what the drawn vehicle makes of it.
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { ll, Mode, type Coord } from '../src/kante-api.ts';
import { VehicleFleet, type LayoutVehicle, type Placed } from '../src/live.ts';
import { distM } from '../src/geo.ts';
import { decodeRailData, encodeRailTileRaw, partitionRailLines } from '../scripts/rail-tiles.mts';
import { RailDesk, type RailAnswer, type RailAsk } from '../src/app/rail-desk.ts';
import { RailLay, type RailVehicle } from '../src/app/rail-lay.ts';
import { ROOT, check, eq, finish, group, testAsync, withRules } from './test-util.mts';

import { loadRules } from '../src/rules.ts';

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
    ...{ hold: false, timers: [] as { at: number; fn: () => void }[], list },
  };
  const desk = new RailDesk({
    post: (m) => {
      s.answers.push(m);
      s.hold ? s.held.push(m) : queueMicrotask(() => page.answer(m));
    },
    fetch: async (url) => {
      const name = url.replace('rails/', '');
      s.fetched.push(name);
      const body =
        name === 'index.json'
          ? Buffer.from(JSON.stringify({ tiles: [...parts.keys()] }))
          : name === 'platforms.bin'
            ? data('platform-tracks.bin')
            : tile(name.replace('.bin', ''));
      return { ok: !s.broken.has(name), arrayBuffer: async () => new Uint8Array(body).buffer as ArrayBuffer };
    },
    pause: async () => void s.pauses++,
  });
  const page = new RailLay<V>({
    ...{ on: () => s.on, mayLoad: () => s.mayLoad, tiles: () => s.tiles, dirUrl: () => 'rails/', key: (v) => v.id },
    ...{ list: () => s.list, set: (l) => void (s.list = l), now: () => s.now },
    post: (m) => {
      s.asks.push(m);
      void desk.take(m);
    },
    later: (ms, fn) => void s.timers.push({ at: s.now + ms, fn }),
  });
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
  return { s, page, desk, wait, laid, lays };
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
finish('rail_lay');
