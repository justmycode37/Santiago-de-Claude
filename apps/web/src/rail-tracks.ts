// Surveyed Swiss railway tracks (rails.bin / z10 SNRT tiles) and known platform-to-track assignments (platform-tracks.bin).
// The tile generator reads the columns at build time. The worker sends compressed files directly to Rust.
import type { Rules } from './rules-door.ts';
import { rulesNow } from './rules.ts';
import type { LngLat } from './geo.ts';

export const RAIL_TILE_Z = 10;
export interface RailPlace {
  line: number;
  point: number;
  t: number;
  away: number;
  towardX: number;
  towardY: number;
}

let workerRules: Rules | undefined;
export function useRailRules(rules: Rules) {
  workerRules = rules;
}
export function railRules(): Rules {
  const ask = workerRules ?? rulesNow();
  if (!ask) throw new Error('Railway rules are not loaded');
  return ask;
}
export const railway = <T>(input: object): T => railRules()<T>('railway', input);

export function railFile(file: Uint8Array): string {
  const chunks: string[] = [];
  for (let i = 0; i < file.length; i += 16384) chunks.push(String.fromCharCode(...file.subarray(i, i + 16384)));
  return btoa(chunks.join(''));
}

type Graph = { id: number; ids: number[]; points: number };
export class RailTracks {
  readonly id: number;
  readonly lineIds: Int32Array;
  readonly pointCount: number;
  private constructor(g: Graph) {
    this.id = g.id;
    this.lineIds = Int32Array.from(g.ids);
    this.pointCount = g.points;
  }
  static decode(file: Uint8Array) {
    return RailTracks.merge([railFile(file)]);
  }
  static merge(files: Iterable<string>): RailTracks | null {
    const g = railway<Graph | null>({ open: { files: [...files] } });
    return g && new RailTracks(g);
  }
  close() {
    railway({ release: this.id });
  }
  get count() {
    return this.lineIds.length;
  }
  lineIdOf(line: number) {
    return this.lineIds[line];
  }
  places(point: LngLat, room: number): RailPlace[] {
    return railway<(Omit<RailPlace, 'towardX' | 'towardY'> & { toward: LngLat })[]>({
      near: { id: this.id, point, room },
    }).map(({ toward, ...p }) => ({ ...p, towardX: toward[0], towardY: toward[1] }));
  }
}

export class PlatformTracks {
  readonly id: number;
  private constructor(id: number) {
    this.id = id;
  }
  static decode(file: Uint8Array, points?: number): PlatformTracks | null {
    const id = railway<number | null>({ platforms: { file: railFile(file), points } });
    return id === null ? null : new PlatformTracks(id);
  }
  get(point: LngLat) {
    return railway<number[]>({ lookup: { id: this.id, point } });
  }
  close() {
    railway({ release: this.id });
  }
}
