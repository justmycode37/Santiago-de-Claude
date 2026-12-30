// The map's engine as the browser loads it: engine/rust/crates/map, made by engine/client/build-map.sh. Only what the page and its worker use.

/** Longitude, latitude, zoom, bearing, pitch. */
export type View = [number, number, number, number, number];
export type Fingers = ['tap', number, number] | ['taken'] | ['tilted', boolean];

export interface TileJob {
  stamp: number;
  z: number;
  x: number;
  y: number;
  /** The ground, a photo, or the land's heights: the worker hands it on. */
  what: number;
  files: (Uint8Array<ArrayBuffer> | null)[];
}

export interface WebMap {
  update(channel: string, json: string): boolean;
  hit(channel: string, x: number, y: number): string | undefined;
  resize(width: number, height: number, ratio: number): void;
  style(json: string): void;
  frame(now: number): boolean;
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
  camera(): Float64Array;
  /** Metres above the sea of the ground the camera turns about; 0 while the map is flat. */
  elevation(): number;
  go(view: Float64Array, takes: number): void;
  tilt(on: boolean): void;
  lies(zoom: number): number;
  calm(on: boolean): void;
  events(): Fingers[];
  whole(): boolean;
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
