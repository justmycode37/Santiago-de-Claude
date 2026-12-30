// Tests surveyed rail decoding, z10 spatial tiling, platform tracks, and TrackNet snapping/routing/beyond rules
// against the real Bern recorded rides (apps/ios/SantiagoTests/Fixtures/bern-rides.json) and Switzerland ways (track-ways.json).
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';
import { cumKm, distM, kxAt, M_PER_DEG, pointAtKm, type LngLat } from '../src/geo.ts';
import { decodePath, HOP_PRECISION, Mode } from '../src/kante-api.ts';
import { decodeRailData, encodeRailTileRaw, partitionRailLines } from '../scripts/rail-tiles.mts';
import { railFile, PlatformTracks, RailTracks } from '../src/rail-tracks.ts';
import { RAIL_MODES, BerthTracker, TrackMatched, TrackNet, type VehicleTrackInput } from '../src/track-net.ts';
import { loadRules } from '../src/rules.ts';
import { assert, check, eq, finish, group, test, withRules } from './test-util.mts';

withRules();
await loadRules();

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
const RAILS_BIN = path.join(ROOT, 'apps/ios/Santiago/Resources/Data/Map/rails.bin');
const PLATFORMS_BIN = path.join(ROOT, 'apps/ios/Santiago/Resources/Data/Map/platform-tracks.bin');
const BERN_FIXTURE = path.join(ROOT, 'apps/ios/SantiagoTests/Fixtures/bern-rides.json');
const WAYS_FIXTURE = path.join(ROOT, 'apps/ios/SantiagoTests/Fixtures/track-ways.json');

interface BernRide {
  name: string;
  from: [number, number];
  to: [number, number];
  onto?: [number, number];
  behind?: { path: number; start: number; end: number };
  way?: { path: number; start: number; end: number };
  onward?: { path: number; start: number; end: number };
}

const isBern = (c: LngLat) => distM(c, [7.4378, 46.9489]) < 700;

/** Metres of `pts`, from its beginning up to `metres`, that lie on no surveyed track running the same way. */
function offTrackM(pts: LngLat[], metres: number, tracks: RailTracks): number {
  const cum = cumKm(pts);
  const totalM = cum[cum.length - 1] * 1000;
  const step = 5;
  let sum = 0;
  for (let d = 0; d < Math.min(metres, totalM - step); d += step) {
    const a = pointAtKm(pts, cum, d / 1000);
    const b = pointAtKm(pts, cum, (d + step) / 1000);
    const vx = (b[0] - a[0]) * kxAt((a[1] + b[1]) / 2);
    const vy = (b[1] - a[1]) * M_PER_DEG;
    const vl = Math.max(0.01, Math.hypot(vx, vy));
    const ux = vx / vl;
    const uy = vy / vl;
    const hit = tracks.places(a, 1.6).some((p) => Math.abs(p.towardX * ux + p.towardY * uy) > 0.985);
    if (!hit) sum += step;
  }
  return sum;
}

const rawRails = new Uint8Array(fs.readFileSync(RAILS_BIN));
const rawPlatforms = new Uint8Array(fs.readFileSync(PLATFORMS_BIN));
const fullTracks = RailTracks.decode(rawRails)!;
const fullPlatforms = PlatformTracks.decode(rawPlatforms, fullTracks.pointCount)!;
const fullNet = new TrackNet(fullTracks, fullPlatforms);

group('RailTracks & PlatformTracks binary decoding and z10 tiling');

test('decodes rails.bin and platform-tracks.bin cleanly', () => {
  assert(fullTracks !== null && fullTracks.count > 50_000 && fullTracks.pointCount > 300_000);
  assert(fullPlatforms !== null);
  assert(RailTracks.decode(new Uint8Array([1, 2, 3, 4])) === null);
  assert(PlatformTracks.decode(new Uint8Array([1, 2, 3, 4])) === null);
  // Bern station has surveyed tracks right under it
  const nearBern = fullTracks.places([7.4378, 46.9489], 10);
  assert(nearBern.length > 0, 'tracks near Bern HB');
});

test('z10 SNRT spatial tiling round-trips Bern tile identically to rails.bin', () => {
  const raw = decodeRailData(rawRails)!;
  const tiles = partitionRailLines(raw, 10);
  assert(tiles.size >= 60 && tiles.size <= 90, `expected ~72 z10 tiles, got ${tiles.size}`);
  // Bern tile (533-360) and neighbors
  const keys = ['532-360', '533-360', '534-360', '533-359', '533-361'].filter((k) => tiles.has(k));
  const decodedTiles = keys.map((k) => {
    const payload = encodeRailTileRaw(raw, tiles.get(k)!);
    const deflated = zlib.deflateRawSync(payload, { level: 6 });
    const buf = new Uint8Array(12 + deflated.length);
    buf.set([0x53, 0x4e, 0x52, 0x54], 0); // SNRT
    const dv = new DataView(buf.buffer);
    dv.setUint32(4, 1, true);
    dv.setUint32(8, payload.length, true);
    buf.set(deflated, 12);
    const dec = decodeRailData(buf);
    assert(dec !== null, `decode SNRT tile ${k}`);
    return railFile(buf);
  });
  const tiledTracks = RailTracks.merge(decodedTiles)!;
  assert(tiledTracks.count > 1000 && tiledTracks.count < fullTracks.count);
  // Bern tracks in tiled RailTracks match full RailTracks lineIds and positions
  const a = fullTracks.places([7.4378, 46.9489], 12);
  const b = tiledTracks.places([7.4378, 46.9489], 12);
  eq(b.length, a.length);
  for (let i = 0; i < a.length; i++) {
    eq(tiledTracks.lineIdOf(b[i].line), fullTracks.lineIdOf(a[i].line));
    assert(Math.abs(b[i].away - a[i].away) < 1e-6, 'same distance');
  }
});

group('TrackNet: Bern recorded trains & Switzerland rail ways');

const bernFixture = JSON.parse(fs.readFileSync(BERN_FIXTURE, 'utf8')) as {
  rides: BernRide[];
  ways: string[];
};
const bernDecoded = bernFixture.ways.map((w) => decodePath(w, HOP_PRECISION));
const bernInputs: { name: string; hop: VehicleTrackInput }[] = bernFixture.rides.map((r, i) => {
  const mkWay = (w?: { path: number; start: number; end: number }) =>
    w ? { text: bernFixture.ways[w.path], pts: bernDecoded[w.path], start: w.start, end: w.end } : null;
  const from: LngLat = [r.from[1], r.from[0]];
  const to: LngLat = [r.to[1], r.to[0]];
  const standing = from[0] === to[0] && from[1] === to[1];
  return {
    name: r.name,
    hop: {
      tripKey: `bern-${i}`,
      mode: Mode.RAIL,
      from,
      to,
      dep: 0,
      arr: 300,
      standing,
      point: standing ? from : null,
      behind: mkWay(r.behind),
      way: mkWay(r.way),
      onward: r.onto ? { dep: 360, way: mkWay(r.onward) } : null,
    },
  };
});

test('trains through Bern stay on the surveyed tracks through switches onto their platform tracks', () => {
  const plainNet = new TrackNet(fullTracks);
  for (const [label, net, maxStopDist] of [
    ['plain', plainNet, 5],
    ['with platform-tracks.bin', fullNet, 30],
  ] as const) {
    const matched = new TrackMatched();
    const berths = new BerthTracker();
    const sides = berths.assign(
      bernInputs.map((x) => x.hop),
      net.platforms,
    );
    let ledCount = 0;
    let meetCount = 0;
    for (let i = 0; i < bernInputs.length; i++) {
      const { name, hop } = bernInputs[i];
      const out = net.layVehicle(hop, matched, sides[i]);
      const checkLed = (w: typeof out.way, raw: typeof hop.way, stop: LngLat, isEnd: boolean) => {
        if (!w || !raw || !(isEnd ? w.sideTo : w.sideFrom) || !isBern(stop)) return;
        ledCount++;
        const laidPts = isEnd ? [...w.pts].reverse() : w.pts;
        const ownPts = isEnd ? [...raw.pts!].reverse() : raw.pts!;
        const dStop = distM(laidPts[0], stop);
        assert(dStop < maxStopDist, `${label} ${name}: beside its boarding point (${dStop.toFixed(2)}m)`);
        const off550 = offTrackM(laidPts, 550, fullTracks);
        assert(off550 === 0, `${label} ${name}: on tracks over first 550m including switches (off=${off550}m)`);
        const off1000 = offTrackM(laidPts, 1000, fullTracks);
        const own1000 = offTrackM(ownPts, 1000, fullTracks);
        assert(off1000 <= own1000 + 10, `${label} ${name}: joins line smoothly (${off1000} vs ${own1000})`);
        const ownCum = cumKm(raw.pts!);
        assert(
          Math.abs(w.cum[w.cum.length - 1] - ownCum[ownCum.length - 1]) < 0.0003,
          `${label} ${name}: preserves hop length`,
        );
        for (let k = 1; k < w.cum.length; k++) assert(w.cum[k] > w.cum[k - 1], `${label} ${name}: monotonic cum`);
      };
      const to = hop.standing ? hop.from : hop.to;
      checkLed(out.behind, hop.behind, hop.from, true);
      checkLed(out.way, hop.way, hop.from, false);
      checkLed(out.way, hop.way, hop.to, true);
      checkLed(out.onward, hop.onward?.way ?? null, to, false);

      const checkMeet = (a: typeof out.way, aRaw: typeof hop.way, b: typeof out.way, bRaw: typeof hop.way) => {
        if (!a || !b || !aRaw || !bRaw || aRaw.end < 1 || bRaw.start > 0) return;
        meetCount++;
        const d = distM(a.pts[a.pts.length - 1], b.pts[0]);
        assert(d < 0.5, `${label} ${name}: leaves from track it arrived on (gap=${d.toFixed(2)}m)`);
      };
      if (hop.standing) checkMeet(out.behind, hop.behind, out.onward, hop.onward?.way ?? null);
      else {
        checkMeet(out.behind, hop.behind, out.way, hop.way);
        checkMeet(out.way, hop.way, out.onward, hop.onward?.way ?? null);
      }
    }
    assert(ledCount > 70, `${label}: expected >70 led ways in Bern, got ${ledCount}`);
    assert(meetCount > 100, `${label}: expected >100 stop meetings in Bern, got ${meetCount}`);
  }
});

test('beyond() extends standing train ends onto curved surveyed tracks rather than straight over platforms', () => {
  const matched = new TrackMatched();
  let checked = 0;
  for (const { name, hop } of bernInputs) {
    if (!hop.standing || !isBern(hop.from) || !hop.behind || hop.behind.end < 1) continue;
    const out = fullNet.layVehicle(hop, matched, { from: 0, to: 0 });
    const endBeyond = out.behind?.beyond?.end;
    if (!endBeyond || endBeyond.length < 2) continue;
    const off = offTrackM(endBeyond, 180, fullTracks);
    assert(off <= 10, `${name}: beyond end stays on tracks (off=${off}m)`);
    checked++;
  }
  assert(checked > 10, `checked ${checked} standing Bern trains`);
});

test('matches Switzerland-wide rail/tram/metro/funicular ways in track-ways.json', () => {
  const ways = JSON.parse(fs.readFileSync(WAYS_FIXTURE, 'utf8')) as {
    name: string;
    mode: number;
    path: string;
  }[];
  /** Which part of a line lies on no track that runs its way. */
  const beside = (pts: LngLat[]) => {
    const cum = cumKm(pts),
      total = cum.at(-1)! * 1000,
      step = Math.max(5, total / 800);
    let [all, off] = [0, 0];
    for (let d = 0; d < total - 5; d += step) {
      const [a, b] = [d, d + 5].map((m) => pointAtKm(pts, cum, m / 1000)),
        [vx, vy] = [(b[0] - a[0]) * kxAt(a[1]), (b[1] - a[1]) * M_PER_DEG],
        l = Math.max(0.01, Math.hypot(vx, vy));
      all++;
      if (!fullTracks.places(a, 1.6).some((p) => Math.abs(p.towardX * vx + p.towardY * vy) / l > 0.985)) off++;
    }
    return off / all;
  };
  let [laid, better] = [0, 0];
  for (const w of ways) {
    const pts = decodePath(w.path, HOP_PRECISION);
    if (!RAIL_MODES.has(w.mode as Mode) || pts.length < 2) continue;
    const cum = cumKm(pts),
      res = fullNet.match({ pts, cum }, w.mode as Mode);
    assert(res, `${w.name}: found on the tracks`);
    laid++;
    const [was, is] = [beside(pts), beside(res!.pts)];
    assert(is <= 0.02, `${w.name}: on the tracks (${is.toFixed(3)} beside them)`);
    if (was > 0.04) better++;
    assert(Math.abs(res!.cum.at(-1)! - cum.at(-1)!) < 0.01, `${w.name}: keeps total km`);
    for (let i = 1; i < res!.cum.length; i++) assert(res!.cum[i] > res!.cum[i - 1], `${w.name}: monotonic cum`);
    // Each part of the way where it was, and so also the way round
    assert(distM(pts[0], res!.pts[0]) < 7 && distM(pts.at(-1)!, res!.pts.at(-1)!) < 7, `${w.name}: its ends stay`);
    for (let i = 0; i <= 100; i++) {
      const at = (l: LngLat[], c: number[]) => pointAtKm(l, c, (c.at(-1)! * i) / 100),
        away = distM(at(pts, cum), at(res!.pts, res!.cum));
      assert(away < Math.min(60, 12 + cum.at(-1)! * 40), `${w.name}: ${away.toFixed(1)} m from where it was`);
    }
  }
  assert(laid >= 35, `laid ${laid} Swiss ways`);
  assert(better >= 12, `${better} that were beside the tracks are on them now`);
});

test('ways that nobody needs any more are let go, and there is a limit', () => {
  const matched = new TrackMatched(),
    pts = bernDecoded[0];
  for (let i = 0; i < 30; i++) {
    matched.turn = i;
    matched.path(`way ${i}`, pts.slice(0, 3), Mode.RAIL, fullNet, null);
  }
  matched.keep(10);
  eq(matched.count, 20);
  matched.keep(10, 5);
  eq(matched.count, 5);
});

finish();
