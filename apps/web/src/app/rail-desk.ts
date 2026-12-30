// The lines worker's part of laying trains on their own tracks (docs/map-terrain.md): it reads the tracks near by and lays the vehicles it is asked about.
// It fetches only what the page (rail-lay.ts) has just asked for, and never by itself a second time: whether that may be is for the page to say.
import { openRules } from '../rules-door.ts';
import { rulesNow } from '../rules.ts';
import type { LaidWay } from '../live.ts';
import type { Mode } from '../kante-api.ts';
import { railFile, PlatformTracks, RailTracks, useRailRules } from '../rail-tracks.ts';
import { BerthTracker, TrackMatched, TrackNet, type LaidWayOutput, type VehicleTrackInput } from '../track-net.ts';

export type RailWayAsk = { text: string; start: number; end: number };
export type RailVehicleAsk = {
  key: string;
  sig: string;
  /** The shape the page has for it already; 0: none. */
  had: number;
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
};
export type RailWayAnswer = {
  pts: Float64Array;
  cum: Float64Array;
  tunnel: Uint8Array | null;
  sideFrom: LngLat | null;
  sideTo: LngLat | null;
  beyond: { start: Float64Array; end: Float64Array; before: number | null; after: number | null } | null;
  shape: number;
};
export type RailVehicleAnswer = {
  key: string;
  sig: string;
  shape: number;
  /** Nothing where the page has this very shape. */
  laid: Record<'behind' | 'way' | 'onward', RailWayAnswer | null> | null;
  point: LngLat | null;
};
export type RailAsk =
  | { type: 'railMeta'; dirUrl: string; rules: string }
  | { type: 'railTiles'; dirUrl: string; tiles: string[]; keep: string[] }
  | { type: 'layRail'; vehicles: RailVehicleAsk[] };
/** `ver`: which tracks it was laid on, one more each time there are others; 0: none yet. */
export type RailAnswer =
  | { type: 'railMeta'; index: boolean; platforms: boolean; ver: number }
  | { type: 'railTiles'; done: string[]; failed: string[]; ver: number }
  | { type: 'laidRail'; results: RailVehicleAnswer[]; ver: number; last: boolean };
export type DeskHost = {
  post(m: RailAnswer, transfer?: ArrayBuffer[]): void;
  fetch(url: string): Promise<{ ok: boolean; arrayBuffer(): Promise<ArrayBuffer> }>;
  /** Lets other messages through. */
  pause(): Promise<void>;
};
/** Batches a way is kept after its last use, and ways at most. */
const KEEP_TURNS = 40,
  MOST_WAYS = 1500;

const unpack = (a: Float64Array): LngLat[] =>
  Array.from({ length: a.length / 2 }, (_, k): LngLat => [a[2 * k], a[2 * k + 1]]);
export const unpackWay = (w: RailWayAnswer | null, ver: number): LaidWay | null =>
  w && {
    ...{ pts: unpack(w.pts), cum: Array.from(w.cum), tunnel: w.tunnel, sideFrom: w.sideFrom, sideTo: w.sideTo },
    beyond: w.beyond && { ...w.beyond, start: unpack(w.beyond.start), end: unpack(w.beyond.end) },
    ...{ shape: w.shape, ver },
  };
/** A number for a line's places, by the centimetre; never 0. */
function shapeOf(parts: readonly (readonly LngLat[] | null | undefined)[], start = 0x811c9dc5) {
  let h = start;
  for (const pts of parts) {
    h = Math.imul(h ^ (pts?.length ?? 0), 0x01000193);
    for (const p of pts ?? []) for (const v of p) h = Math.imul(h ^ (Math.round(v * 1e7) | 0), 0x01000193) ^ (h >>> 15);
  }
  return h >>> 0 || 1;
}

export class RailDesk {
  private matched?: TrackMatched;
  private berths?: BerthTracker;
  private readonly raw = new Map<string, string>();
  private keep = new Set<string>();
  private index: Set<string> | null = null;
  private platforms: PlatformTracks | null = null;
  private tracks: RailTracks | null = null;
  private net: TrackNet | null = null;
  private ver = 0;
  private readonly host: DeskHost;
  constructor(host: DeskHost) {
    this.host = host;
  }

  take(m: RailAsk): Promise<void> {
    return m.type === 'layRail'
      ? this.lay(m.vehicles)
      : m.type === 'railMeta'
        ? this.meta(m.dirUrl, m.rules)
        : this.tiles(m);
  }
  private read<T>(url: string, as: (b: Uint8Array) => T | null): Promise<T | null> {
    return this.host
      .fetch(url)
      .then((r) => (r.ok ? r.arrayBuffer() : Promise.reject(new Error(url))))
      .then((b) => as(new Uint8Array(b)))
      .catch(() => null);
  }
  /** The list of the tiles, and which platform has which track: each for itself, as often as the page asks. */
  private async meta(dirUrl: string, url: string) {
    if (!this.matched) {
      try {
        useRailRules(rulesNow() ?? (await openRules(url)));
      } catch {
        return this.host.post({ type: 'railMeta', index: false, platforms: false, ver: 0 });
      }
      this.matched = new TrackMatched();
      this.berths = new BerthTracker();
    }
    const [index, platforms] = await Promise.all([
      this.index ??
        this.read(
          `${dirUrl}index.json`,
          (b) => new Set((JSON.parse(new TextDecoder().decode(b)) as { tiles: string[] }).tiles),
        ),
      this.platforms ?? this.read(`${dirUrl}platforms.bin`, (b) => PlatformTracks.decode(b)),
    ]);
    this.index ??= index;
    if (platforms && !this.platforms) {
      this.platforms = platforms;
      if (this.tracks) this.renew(this.tracks);
    }
    this.host.post({ type: 'railMeta', index: !!this.index, platforms: !!this.platforms, ver: this.ver });
  }
  private async tiles({ dirUrl, tiles, keep }: RailAsk & { type: 'railTiles' }) {
    this.keep = new Set(keep);
    // (what has gone stays in the tracks until others come: nothing is laid anew for that)
    for (const t of this.raw.keys()) if (!this.keep.has(t)) this.raw.delete(t);
    const added = new Set<string>();
    const got = await Promise.all(
      tiles.map(async (t) => {
        if (this.raw.has(t) || (this.index && !this.index.has(t))) return true;
        const data = await this.read(`${dirUrl}${t}.bin`, railFile);
        if (data && this.keep.has(t)) {
          this.raw.set(t, data);
          added.add(t);
        }
        return !!data;
      }),
    );
    if (added.size) {
      let tracks = RailTracks.merge(this.raw.values());
      if (!tracks) {
        // One damaged tile should not discard its neighbours or poison the next retry.
        for (const t of added) {
          const checked = RailTracks.merge([this.raw.get(t)!]);
          if (checked) checked.close();
          else {
            this.raw.delete(t);
            got[tiles.indexOf(t)] = false;
          }
        }
        tracks = RailTracks.merge(this.raw.values());
      }
      if (tracks) this.renew(tracks);
    }
    this.host.post({
      type: 'railTiles',
      done: tiles.filter((_, i) => got[i]),
      failed: tiles.filter((_, i) => !got[i]),
      ver: this.ver,
    });
  }
  private renew(tracks: RailTracks | null) {
    if (!tracks) return;
    if (tracks !== this.tracks) this.tracks?.close();
    this.tracks = tracks;
    this.net = new TrackNet(tracks, this.platforms);
    this.matched?.clear();
    this.ver++;
  }
  /** A batch, some milliseconds at a time. It ends early when the tracks are others by then: the page asks again. */
  private async lay(vehicles: RailVehicleAsk[]) {
    const { net, ver, host } = this;
    let results: RailVehicleAnswer[] = [],
      transfer: ArrayBuffer[] = [];
    const send = (last: boolean) => {
      host.post({ type: 'laidRail', results, ver, last }, transfer);
      [results, transfer] = [[], []];
    };
    const { matched, berths } = this;
    if (!net || !matched || !berths) return send(true);
    matched.turn++;
    matched.keep(matched.turn - KEEP_TURNS, MOST_WAYS);
    const inputs: VehicleTrackInput[] = vehicles.map((v) => ({ ...v, tripKey: v.key }));
    const sides = berths.assign(inputs, this.platforms);
    // Yield after each batch, even when matching hits the session cache.
    for (let i = 0; i < inputs.length && this.ver === ver; i += 4) {
      const group = net.layVehicles(inputs.slice(i, i + 4), matched, sides.slice(i, i + 4));
      for (const [j, out] of group.entries()) {
        const { key, sig, had } = vehicles[i + j],
          ways = [out.behind, out.way, out.onward],
          shapes = ways.map((w) =>
            w
              ? shapeOf([w.pts, w.sideFrom && [w.sideFrom], w.sideTo && [w.sideTo], w.beyond?.start, w.beyond?.end])
              : 0,
          ),
          shape = shapeOf([out.point && [out.point]], shapeOf([shapes.map((s): LngLat => [s / 1e7, 0])])),
          [behind, way, onward] = shape === had ? [] : ways.map((w, k) => pack(w, shapes[k], transfer));
        results.push({ key, sig, shape, laid: shape === had ? null : { behind, way, onward }, point: out.point });
      }
      if (i + 4 >= inputs.length) break;
      send(false);
      await host.pause();
    }
    send(true);
  }
}
function pack(w: LaidWayOutput | null, shape: number, transfer: ArrayBuffer[]): RailWayAnswer | null {
  if (!w) return null;
  const sent = <A extends Float64Array | Uint8Array>(a: A) => (transfer.push(a.buffer as ArrayBuffer), a),
    flat = (pts: LngLat[]) => sent(Float64Array.from(pts.flat()));
  return {
    ...{ pts: flat(w.pts), cum: sent(Float64Array.from(w.cum)), shape, sideFrom: w.sideFrom, sideTo: w.sideTo },
    tunnel: w.tunnel && sent(Uint8Array.from(w.tunnel)),
    beyond: w.beyond && { ...w.beyond, start: flat(w.beyond.start), end: flat(w.beyond.end) },
  };
}
