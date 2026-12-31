// The map's engine as the browser loads it: engine/rust/crates/map, made by engine/client/build-map.sh. Only what the page and its worker use.

/** Longitude, latitude, zoom, bearing, pitch. */
export type View = [number, number, number, number, number];
/** What covers the map at its left, top, right and bottom, px. */
export type Edges = [number, number, number, number];
export type Fingers =
  | ['tap', number, number]
  | ['taken', 'drags' | 'zooms' | 'turns' | 'tilts']
  | ['tilted', boolean]
  | ['starts' | 'rests' | 'released', undefined?];
/** `travel`: at once, straight there, in a flight, as suits the way, and that only if it is not seen already. */
export const HOW = { atOnce: 0, glides: 1, flies: 2, suits: 3, reveals: 4 } as const;
/** Where they are in what `now` gives: the view comes first, then the size (engine/rust/crates/map/src/now.rs). */
export const NOW = { covered: 7, elevation: 11, state: 14, flags: 15, due: 16 } as const;
export const [WHOLE, MOVES, HELD] = [2, 1, 2];

export interface TileJob {
  stamp: number;
  z: number;
  x: number;
  y: number;
  /** The ground, a photo, the land's heights, or houses: the worker hands it on. */
  what: number;
  files: (Uint8Array<ArrayBuffer> | null)[];
}

export interface WebMap {
  update(channel: string, json: string): boolean;
  hit(channel: string, x: number, y: number): string | undefined;
  resize(width: number, height: number, ratio: number): void;
  style(json: string): void;
  /**
   * It throws where the graphics chip is gone. While `distances` is called the canvas shows how far away what stands on the map is: the nearest there can
   * be (a fiftieth of the map's height) as a share of it, in three colours. It is not called while that is as it was told last.
   */
  frame(now: number, distances?: (any: boolean) => void): boolean;
  asks(): { id: number; address?: string }[];
  answer(id: number, file: Uint8Array | undefined, failed: boolean): void;
  job(): TileJob | undefined;
  built(
    stamp: number,
    z: number,
    x: number,
    y: number,
    vertices: Uint8Array,
    indices: Uint8Array,
    rest: Uint8Array,
  ): void;
  pointer(kind: 0 | 1 | 2 | 3, id: number, x: number, y: number, now: number, turns: boolean): void;
  wheel(x: number, y: number, dx: number, dy: number, now: number, turns: boolean): void;
  /** The map after the last frame, or as it was put since. */
  now(): Float64Array;
  /** NaN: as it is; as a pitch: as it was chosen to lie at that zoom. - Returns: seconds it takes */
  travel(
    view: Float64Array,
    covered: Float64Array,
    how: number,
    seconds: number,
    /** The place is seen so many px from the middle. */
    x: number,
    y: number,
  ): number;
  follow(lon: number, lat: number, zoom: number, bearing: number, covered: Float64Array, seconds: number): void;
  recentre(covered: Float64Array): void;
  /** What is there is seen so many px further right and down. */
  pan(dx: number, dy: number, takes: number): void;
  /** Where a place is on the screen, on the land; none behind the eye. */
  spot(lon: number, lat: number): Float64Array | undefined;
  place(x: number, y: number): Float64Array | undefined;
  /** West, south, east, north. */
  bounds(): Float64Array;
  fit(
    places: Float64Array,
    free: Float64Array,
    covered: Float64Array,
    nearest: number,
    bearing: number,
  ): Float64Array | undefined;
  tilt(on: boolean): void;
  lies(zoom: number): number;
  calm(on: boolean): void;
  events(): Fingers[];
  numbers(): Uint32Array;
  free(): void;
}

export interface WebTiles {
  build(z: number, x: number, y: number, files: (Uint8Array | null)[], what: number): Uint8Array<ArrayBuffer>[];
  free(): void;
}

export interface Program {
  default(from: { module_or_path: WebAssembly.Module }): Promise<unknown>;
  WebMap: {
    start(
      canvas: HTMLCanvasElement,
      upper: HTMLCanvasElement | undefined,
      style: string,
      view: Float64Array,
      width: number,
      height: number,
      ratio: number,
    ): Promise<WebMap>;
  };
  WebTiles: new (style: string) => WebTiles;
}

/** What the page tells the worker: the program once, each style before its tiles. */
export type WorkerAsk =
  { script: string; module: WebAssembly.Module } | { style: string; stamp: number } | { job: TileJob };
export interface WorkerAnswer {
  job: Pick<TileJob, 'stamp' | 'z' | 'x' | 'y'>;
  /** Missing: it could not be built. */
  parts?: Uint8Array<ArrayBuffer>[];
}
