// Rendering adapters for the railway survey retained in the lines worker's rules instance.
import type { LngLat } from './geo.ts';
import { Mode } from './kante-api.ts';
import { railway, type PlatformTracks, type RailTracks } from './rail-tracks.ts';

export const RAIL_MODES = new Set([Mode.RAIL, Mode.TRAM, Mode.METRO, Mode.RACK, Mode.FUNICULAR]);

export interface LiveLine {
  pts: LngLat[];
  cum: number[];
  tunnel?: Uint8Array | null;
}

export interface LaidBeyond {
  start: LngLat[];
  end: LngLat[];
  before: number | null;
  after: number | null;
}

export interface VehicleTrackInput {
  tripKey: string;
  mode: Mode;
  from: LngLat;
  to: LngLat;
  dep: number;
  arr: number;
  t?: number | null;
  standing: boolean;
  point?: LngLat | null;
  behind?: { text: string; pts?: LngLat[]; start: number; end: number } | null;
  way?: { text: string; pts?: LngLat[]; start: number; end: number } | null;
  onward?: { dep: number; way: { text: string; pts?: LngLat[]; start: number; end: number } | null } | null;
}

export interface LaidWayOutput {
  pts: LngLat[];
  cum: number[];
  tunnel: Uint8Array | null;
  sideFrom: LngLat | null;
  sideTo: LngLat | null;
  beyond: LaidBeyond | null;
}

export interface VehicleTrackOutput {
  behind: LaidWayOutput | null;
  way: LaidWayOutput | null;
  onward: LaidWayOutput | null;
  point: LngLat | null;
}

type Sides = { from: number; to: number };
type WireLine = { pts: LngLat[]; cum: number[]; tunnel?: number[] | null };
type WireWay = Omit<LaidWayOutput, 'tunnel'> & WireLine;
type Result = { behind: WireWay | null; way: WireWay | null; onward: WireWay | null; point: LngLat | null };
const unpack = <T extends WireLine>(w: T) => ({ ...w, tunnel: w.tunnel ? Uint8Array.from(w.tunnel) : null });
const laid = (w: WireWay | null): LaidWayOutput | null => w && unpack(w);
const way = (w: VehicleTrackInput['way']) =>
  w && { text: w.text, start: w.start, end: w.end, line: w.pts && { pts: w.pts } };

/** A number for a line's places, by the centimetre; never 0. */
export function shapeOf(parts: readonly (readonly LngLat[] | null | undefined)[], start = 0x811c9dc5) {
  let h = start;
  for (const pts of parts) {
    h = Math.imul(h ^ (pts?.length ?? 0), 0x01000193);
    for (const p of pts ?? []) for (const v of p) h = Math.imul(h ^ (Math.round(v * 1e7) | 0), 0x01000193) ^ (h >>> 15);
  }
  return h >>> 0 || 1;
}

export class TrackMatched {
  id = railway<number>({ session: {} });
  turn = 0;
  get count() {
    return railway<number>({ count: this.id });
  }
  path(text: string, pts: LngLat[], mode: Mode, net: TrackNet, start: LngLat | null): LiveLine {
    return unpack(
      railway<WireLine>({
        path: {
          id: net.tracks.id,
          session: this.id,
          turn: this.turn,
          mode,
          start,
          way: way({ text, pts, start: 0, end: 1 }),
        },
      }),
    );
  }
  keep(since: number, most?: number) {
    railway({ keep: { id: this.id, since, most } });
  }
  clear() {
    railway({ release: this.id });
    this.id = railway<number>({ session: {} });
  }
}

export class BerthTracker {
  readonly session = railway<number>({ session: {} });
  assign(hops: VehicleTrackInput[], platforms: PlatformTracks | null): Sides[] {
    const input = hops.map((v) => ({
      trip: v.tripKey,
      mode: v.mode,
      from: v.from,
      to: v.to,
      standing: v.standing,
      dep: v.dep,
      arr: v.arr,
      t: v.t,
      next: v.onward?.dep,
    }));
    return railway<{ sides: [number, number] }[]>({
      assign: { session: this.session, platforms: platforms?.id, turn: 0, hops: input },
    }).map(({ sides: [from, to] }) => ({ from, to }));
  }
}

export class TrackNet {
  readonly tracks: RailTracks;
  readonly platforms: PlatformTracks | null;
  constructor(tracks: RailTracks, platforms: PlatformTracks | null = null) {
    this.tracks = tracks;
    this.platforms = platforms;
  }
  match(line: LiveLine, mode: Mode, start?: LngLat | null): LiveLine | null {
    const out = railway<WireLine | null>({
      match: {
        id: this.tracks.id,
        mode,
        start,
        line: { pts: line.pts, cum: line.cum },
      },
    });
    return out && unpack(out);
  }
  /** How fast trains may go along these, each 40 m in steps of 5 km/h; null: not known. */
  limits(lines: LaidWayOutput[]): (Uint8Array | null)[] {
    if (!lines.length) return [];
    return railway<({ limits: number[] } | null)[]>({
      surveys: { id: this.tracks.id, lines: lines.map(({ pts, cum }) => ({ pts, cum })), step: 40 },
    }).map((l) => (l?.limits.some(Boolean) ? Uint8Array.from(l.limits) : null));
  }
  layVehicle(v: VehicleTrackInput, matched: TrackMatched, side: Sides) {
    return this.layVehicles([v], matched, [side])[0];
  }
  layVehicles(vs: VehicleTrackInput[], matched: TrackMatched, sides: Sides[]): VehicleTrackOutput[] {
    const hops = vs.map((v, i) => ({
      mode: v.mode,
      from: v.from,
      to: v.to,
      standing: v.standing,
      point: v.point,
      sides: [sides[i].from, sides[i].to],
      behind: way(v.behind),
      way: way(v.way),
      onward: way(v.onward?.way),
    }));
    return railway<Result[]>({
      vehicles: {
        id: this.tracks.id,
        platforms: this.platforms?.id,
        session: matched.id,
        turn: matched.turn,
        hops,
      },
    }).map((v) => ({
      behind: laid(v.behind),
      way: laid(v.way),
      onward: laid(v.onward),
      point: v.point,
    }));
  }
}
