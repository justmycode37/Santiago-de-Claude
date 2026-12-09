// What Scan (src/stopvision.ts) reads besides the page: the photo database (stop-images/, written by
// tools/build_stop_images.py) and onnxruntime-web, which it loads from the site (ortDist(), src/util.ts; published by
// scripts/build.mts).

// ---- stop-images/ (tools/build_stop_images.py): photo fingerprints and timetable lines of stops ----

/** Where a photo was found. */
type StopImagesSource = 'commons' | 'panoramax' | 'mapillary';
/** What ties a photo to the stop: Wikidata, OpenStreetMap, a Commons category (identity), or
 *  only the place it was taken at: Mapillary, Panoramax, Commons by coordinates. */
type StopImagesProvenance = 'wd' | 'osm' | 'cat' | 'mly' | 'pnx' | 'geo';
/** One reference photo. edge: index into the stop's edges; heading: compass degrees; ref: 'c:…' Commons,
 *  'p:…' Panoramax, 'm:…' Mapillary, 'u:…' another address, or 't:<hash>:' before one of these: the site's own copy,
 *  stop-images/thumbs/<hash>.webp (tools/stop_thumbs.py); fingerprint: base64 of 128 int8 values. */
type StopImagesPhoto = [src: StopImagesSource, prov: StopImagesProvenance, edge: number | null, heading: number | null,
  ref: string, credit: string, licence: string, fingerprint: string];
/** The timetable of one edge (null = the stop as a whole): line numbers separated by spaces, destinations by '|'. */
type StopImagesLines = [edge: number | null, lines: string, dests: string];
/** A tile (one line of a pack file, stop-images/p/<pack>.js): photos (s) and lines (d) by UIC number. */
interface StopImagesTile {
  s?: Record<string, StopImagesPhoto[]>;
  d?: Record<string, StopImagesLines[]>;
}
/** Every tile of a pack file is one call of this; src/stopvision.ts defines it. */
declare var STOP_IMAGES_TILE: (key: string, data: StopImagesTile) => void;

/** stop-images/index.js. */
interface StopImagesIndex {
  /** Database format. */
  v: number;
  /** The day it was built, "2026-11-21". */
  date: string;
  /** Tile size in degrees. */
  tile: number;
  /** Tile "<lat / tile>_<lon / tile>" (rounded down) → number of stops with photos in it (0: timetable lines only). */
  tiles: Record<string, number>;
  /** The pack files, "<level>_<lat key >> level>_<lon key >> level>": each holds the tiles of its 2^level × 2^level block. */
  packs: string[];
  /** The image model the fingerprints were made with, Hugging Face's at a fixed revision (the site publishes it:
   *  scripts/models.mts downloads it from the repository's release "models"), and its SHA-256. */
  model: { repo: string; rev: string; file: string; sha256: string; input: number; mean: number[]; std: number[]; desc: string };
  /** 768 model values → k fingerprint values. Base64: mean = 768 float32, w = 768 × k int8, scale = k float32. */
  pca?: { k: number; n: number; mean: string; w: string; scale: string } | null;
  /** Photos per provenance. */
  photos: Partial<Record<StopImagesProvenance, number>>;
  stops: number;
  stops_with_lines: number;
  bytes: number;
}
/** Loaded on demand by src/stopvision.ts. */
declare var STOP_IMAGES_INDEX: StopImagesIndex | undefined;

// ---- onnxruntime-web 1.20 (the photo model; the sign reader's runtime is typed in src/ppocr.ts): the parts Scan uses ----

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
