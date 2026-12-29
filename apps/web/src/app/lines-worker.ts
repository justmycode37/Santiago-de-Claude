import { tileLines } from '../live-lines.ts';
import { DrawnLines, layRoad, railTunnels, RAIL_CLASSES, ROAD_CLASSES } from '../live-lines.ts';
import { HOP_PRECISION, Mode, decodePath } from '../kante-api.ts';
import { decodeRailData, PlatformTracks, RailTracks, type RailRawData } from '../rail-tracks.ts';
import { BerthTracker, TrackMatched, TrackNet, type LaidWayOutput, type VehicleTrackInput } from '../track-net.ts';

export interface RailWayAsk {
  text: string;
  start: number;
  end: number;
}
export interface RailVehicleAsk {
  key: string;
  sig: string;
  mode: Mode;
  from: LngLat;
  to: LngLat;
  dep: number;
  arr: number;
  t: number | null;
  standing: boolean;
  point: LngLat | null;
  behind: RailWayAsk | null;
  way: RailWayAsk | null;
  onward: { dep: number; way: RailWayAsk | null } | null;
}
export interface RailWayAnswer {
  pts: Float64Array;
  cum: Float64Array;
  tunnel: Uint8Array | null;
  sideFrom: LngLat | null;
  sideTo: LngLat | null;
  beyond: { start: Float64Array; end: Float64Array; before: number | null; after: number | null } | null;
}
export interface RailVehicleAnswer {
  key: string;
  sig: string;
  behind: RailWayAnswer | null;
  way: RailWayAnswer | null;
  onward: RailWayAnswer | null;
  point: LngLat | null;
}
export type LinesAsk =
  | { type: 'keep'; tiles: string[] }
  | { type: 'tiles'; url: string; tiles: string[]; gen: number }
  | { type: 'lay'; kind: 'road' | 'rail'; path: string; gen: number }
  | { type: 'railTiles'; dirUrl: string; platformsUrl: string; tiles: string[]; keep: string[]; gen: number }
  | { type: 'layRail'; gen: number; tNow: number; vehicles: RailVehicleAsk[] };
export type LinesAnswer =
  | { type: 'tiles'; done: string[]; failed: string[]; gen: number }
  | {
      type: 'laid';
      kind: 'road' | 'rail';
      path: string;
      pts: Float64Array | null;
      cum: Float64Array;
      tunnel: Uint8Array | null;
      complete: boolean;
      gen: number;
    }
  | { type: 'railTiles'; done: string[]; failed: string[]; gen: number; ready: boolean }
  | { type: 'laidRail'; gen: number; results: RailVehicleAnswer[] };

const CLASSES = new Set([...ROAD_CLASSES, ...RAIL_CLASSES]);
let [roads, rails] = [new DrawnLines(), new DrawnLines()];
let railIndex: Set<string> | null = null;
let railIndexP: Promise<Set<string> | null> | null = null;
let railPlatforms: PlatformTracks | null = null;
let railPlatformsP: Promise<PlatformTracks | null> | null = null;
const railRawTiles = new Map<string, RailRawData>();
let railKeep = new Set<string>();
let railNet: TrackNet | null = null;
const railMatched = new TrackMatched();
const railBerths = new BerthTracker();
const decodedWays = new Map<string, LngLat[]>();

const scope = self as unknown as {
  postMessage(m: LinesAnswer, transfer?: Transferable[]): void;
  onmessage: ((e: MessageEvent<LinesAsk>) => void) | null;
};

const decodeWay = (text: string): LngLat[] => {
  const hit = decodedWays.get(text);
  if (hit) return hit;
  if (decodedWays.size > 1200) decodedWays.clear();
  const pts = decodePath(text, HOP_PRECISION);
  decodedWays.set(text, pts);
  return pts;
};
const packPts = (pts: LngLat[], transfer: Transferable[]): Float64Array => {
  const out = new Float64Array(pts.length * 2);
  for (let i = 0; i < pts.length; i++) {
    out[2 * i] = pts[i][0];
    out[2 * i + 1] = pts[i][1];
  }
  transfer.push(out.buffer);
  return out;
};
const packWay = (w: LaidWayOutput | null, transfer: Transferable[]): RailWayAnswer | null => {
  if (!w) return null;
  const pts = packPts(w.pts, transfer);
  const cum = Float64Array.from(w.cum);
  transfer.push(cum.buffer);
  const tunnel = w.tunnel ? Uint8Array.from(w.tunnel) : null;
  if (tunnel) transfer.push(tunnel.buffer);
  const beyond = w.beyond
    ? {
        start: packPts(w.beyond.start, transfer),
        end: packPts(w.beyond.end, transfer),
        before: w.beyond.before,
        after: w.beyond.after,
      }
    : null;
  return { pts, cum, tunnel, sideFrom: w.sideFrom, sideTo: w.sideTo, beyond };
};

scope.onmessage = ({ data: m }) => {
  if (m.type === 'keep') {
    [roads, rails] = [roads.only(m.tiles), rails.only(m.tiles)];
    return;
  }
  if (m.type === 'tiles') {
    void takeTiles(m.url, m.tiles, m.gen);
    return;
  }
  if (m.type === 'railTiles') {
    void takeRailTiles(m.dirUrl, m.platformsUrl, m.tiles, m.keep, m.gen);
    return;
  }
  if (m.type === 'layRail') {
    layRailVehicles(m.vehicles, m.tNow, m.gen);
    return;
  }
  const raw = decodePath(m.path, HOP_PRECISION),
    road = m.kind === 'road';
  const res = raw.length < 2 ? null : road ? layRoad(raw, roads) : railTunnels(raw, rails);
  const pts = res && road ? Float64Array.from((res as ReturnType<typeof layRoad>).pts.flat()) : null;
  const cum = Float64Array.from(res?.cum ?? []),
    tunnel = res?.tunnel ? (road ? Uint8Array.from(res.tunnel) : res.tunnel) : null;
  scope.postMessage(
    { type: 'laid', kind: m.kind, path: m.path, pts, cum, tunnel, complete: res?.complete ?? true, gen: m.gen },
    [pts?.buffer, cum.buffer, tunnel?.buffer].filter((b): b is ArrayBuffer => !!b),
  );
};

function ensureRailMeta(dirUrl: string, platformsUrl: string) {
  if (!railIndex && !railIndexP) {
    railIndexP = fetch(`${dirUrl}index.json`)
      .then((r) => (r.ok ? (r.json() as Promise<string[]>) : null))
      .then((list) => (list ? (railIndex = new Set(list)) : null))
      .catch(() => null)
      .finally(() => {
        railIndexP = null;
      });
  }
  if (!railPlatforms && !railPlatformsP && platformsUrl) {
    railPlatformsP = fetch(platformsUrl)
      .then((r) => (r.ok ? r.arrayBuffer() : null))
      .then((buf) => (buf ? (railPlatforms = PlatformTracks.decode(new Uint8Array(buf))) : null))
      .catch(() => null)
      .finally(() => {
        railPlatformsP = null;
      });
  }
  return Promise.all([railIndexP, railPlatformsP]);
}

async function takeRailTiles(dirUrl: string, platformsUrl: string, tiles: string[], keep: string[], gen: number) {
  railKeep = new Set(keep);
  let changed = false;
  for (const k of railRawTiles.keys()) {
    if (!railKeep.has(k)) {
      railRawTiles.delete(k);
      changed = true;
    }
  }
  const hadPlatforms = railPlatforms !== null;
  await ensureRailMeta(dirUrl, platformsUrl);
  if (!hadPlatforms && railPlatforms !== null) changed = true;

  const done: string[] = [];
  const failed: string[] = [];
  const queue = tiles.slice();
  await Promise.all(
    Array.from({ length: 4 }, async () => {
      for (let t; (t = queue.shift()); ) {
        if (railRawTiles.has(t) || (railIndex && !railIndex.has(t))) {
          done.push(t);
          continue;
        }
        const ok = await fetch(`${dirUrl}${t}.bin`)
          .then((r) => (r.ok ? r.arrayBuffer() : Promise.reject(r.status)))
          .then((buf) => {
            const decoded = decodeRailData(new Uint8Array(buf));
            if (!decoded) return false;
            if (railKeep.has(t)) {
              railRawTiles.set(t, decoded);
              changed = true;
            }
            return true;
          })
          .catch(() => false);
        (ok ? done : failed).push(t);
      }
    }),
  );

  if (changed || (!railNet && railRawTiles.size > 0)) {
    const merged = railRawTiles.size ? RailTracks.merge([...railRawTiles.values()]) : null;
    railNet = merged ? new TrackNet(merged, railPlatforms) : null;
    railMatched.clear();
  }
  scope.postMessage({ type: 'railTiles', done, failed, gen, ready: railNet !== null });
}

function layRailVehicles(vehicles: RailVehicleAsk[], tNow: number, gen: number) {
  if (!railNet || !vehicles.length) {
    scope.postMessage({ type: 'laidRail', gen, results: [] });
    return;
  }
  const toWay = (w: RailWayAsk | null) => (w ? { text: w.text, pts: decodeWay(w.text), start: w.start, end: w.end } : null);
  const inputs: VehicleTrackInput[] = vehicles.map((v) => ({
    tripKey: v.key,
    mode: v.mode,
    from: v.from,
    to: v.to,
    dep: v.dep,
    arr: v.arr,
    t: v.t,
    standing: v.standing,
    point: v.point,
    behind: toWay(v.behind),
    way: toWay(v.way),
    onward: v.onward ? { dep: v.onward.dep, way: toWay(v.onward.way) } : null,
  }));
  const sides = railBerths.assign(inputs, tNow, railNet);
  const transfer: Transferable[] = [];
  const results: RailVehicleAnswer[] = [];
  for (let i = 0; i < inputs.length; i++) {
    const out = railNet.layVehicle(inputs[i], railMatched, sides[i]);
    results.push({
      key: vehicles[i].key,
      sig: vehicles[i].sig,
      behind: packWay(out.behind, transfer),
      way: packWay(out.way, transfer),
      onward: packWay(out.onward, transfer),
      point: out.point,
    });
  }
  scope.postMessage({ type: 'laidRail', gen, results }, transfer);
}

async function takeTiles(url: string, tiles: string[], gen: number) {
  const done: string[] = [],
    failed: string[] = [],
    base = url.replace('{z}', '14'),
    queue = tiles.slice(),
    mine = roads;
  await Promise.all(
    Array.from({ length: 4 }, async () => {
      for (let t; mine === roads && (t = queue.shift()); ) {
        const [x, y] = t.split('/').map(Number);
        const ok =
          roads.tiles.has(t) ||
          (await fetch(base.replace('{x}', String(x)).replace('{y}', String(y)))
            .then((r) => (r.ok ? r.arrayBuffer() : Promise.reject(r.status)))
            .then((b) => {
              if (mine !== roads) return null;
              const all = tileLines(new Uint8Array(b), 14, x, y, 'transportation', CLASSES);
              for (const [d, c] of [
                [roads, ROAD_CLASSES],
                [rails, RAIL_CLASSES],
              ] as const)
                d.add(
                  t,
                  all.filter((l) => c.has(l.cls)),
                );
              return true;
            })
            .catch(() => false));
        if (ok !== null) (ok ? done : failed).push(t);
      }
    }),
  );
  scope.postMessage({ type: 'tiles', done, failed, gen });
}
