type StopImagesSource = 'commons' | 'panoramax' | 'mapillary';
type StopImagesProvenance = 'wd' | 'osm' | 'cat' | 'mly' | 'pnx' | 'geo';
type StopImagesPhoto = [src: StopImagesSource, prov: StopImagesProvenance, edge: number | null, heading: number | null,
  ref: string, credit: string, licence: string, fingerprint: string];
type StopImagesLines = [edge: number | null, lines: string, dests: string];

interface StopImagesTile {
  s?: Record<string, StopImagesPhoto[]>;
  d?: Record<string, StopImagesLines[]>;
}
declare var STOP_IMAGES_TILE: (key: string, data: StopImagesTile) => void;

interface StopImagesIndex {
  v: number;
  date: string;
  tile: number;
  tiles: Record<string, number>;
  packs: string[];
  model: { repo: string; rev: string; file: string; sha256: string; input: number; mean: number[]; std: number[]; desc: string };
  pca?: { k: number; n: number; mean: string; w: string; scale: string } | null;
  photos: Partial<Record<StopImagesProvenance, number>>;
  stops: number;
  stops_with_lines: number;
  bytes: number;
}
declare var STOP_IMAGES_INDEX: StopImagesIndex | undefined;

interface OrtTensor { data: Float32Array }
interface OrtSession {
  run(feeds: Record<string, OrtTensor>): Promise<Record<string, OrtTensor>>;
  release(): Promise<void>;
}
interface OrtGlobal {
  env: { wasm: { wasmPaths: string; numThreads: number } };
  InferenceSession: {
    create(model: Uint8Array, options?: { executionProviders?: string[]; graphOptimizationLevel?: string }): Promise<OrtSession>;
  };
  Tensor: new (type: 'float32', data: Float32Array, dims: number[]) => OrtTensor;
}
declare var ort: OrtGlobal | undefined;
