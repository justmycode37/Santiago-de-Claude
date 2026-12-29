/// <reference types="geojson" />
import type * as MapLibre from 'maplibre-gl';
import type * as Three from 'three';

declare global {
  export import maplibregl = MapLibre;
  export import THREE = Three;

  function clearInterval(id: number | null | undefined): void;
  function clearTimeout(id: number | null | undefined): void;

  interface Navigator {
    readonly deviceMemory?: number;
  }
  interface ScanTextDetail {
    text: string;
    tap?: boolean;
    at?: number;
  }
  interface IndoorPressureDetail {
    hPa: number;
    t?: number;
  }
  interface WindowEventMap {
    'scan:text': CustomEvent<ScanTextDetail>;
    'indoorloc:pressure': CustomEvent<IndoorPressureDetail>;
  }
  interface AppConfig {
    kanteUrl?: string;
    kanteInBrowser?: boolean;
    arCaptureUrl?: string;
    appUrl?: string;
    journeyPreviewUrl?: string;
  }
  var APP_CONFIG: AppConfig | undefined;

  interface EarlyGeo {
    fixes: GeolocationPosition[];
    errors: GeolocationPositionError[];
    on: { onFix(position: GeolocationPosition): void; onError(error: GeolocationPositionError): void } | null;
    started?: boolean;
    held?: boolean;
    start(): void;
    restart?(): void;
    attach(onFix: (position: GeolocationPosition) => void, onError: (error: GeolocationPositionError) => void): void;
  }
  var EARLY_GEO: EarlyGeo;
  var scriptFailed: (src: string) => void;
  var startGaveUp: (() => void) | undefined;
  var EARLY_PLATFORMS: Promise<Response> | null | undefined;
  var EARLY_STYLE: Promise<maplibregl.StyleSpecification> | undefined;
  var BUILD: { commit: string; committed: string; repo: string } | undefined;
  interface Window {
    __openAppLink?: (hash: string) => void;
  }

  type StopImagesSource = 'commons' | 'panoramax' | 'mapillary';
  type StopImagesProvenance = 'wd' | 'osm' | 'cat' | 'mly' | 'pnx' | 'geo';
  type StopImagesPhoto = [
    src: StopImagesSource,
    prov: StopImagesProvenance,
    edge: number | null,
    heading: number | null,
    ref: string,
    credit: string,
    licence: string,
    fingerprint: string,
  ];
  type StopImagesLines = [edge: number | null, lines: string, dests: string];
  interface StopImagesTile {
    s?: Record<string, StopImagesPhoto[]>;
    d?: Record<string, StopImagesLines[]>;
  }
  var STOP_IMAGES_TILE: (key: string, data: StopImagesTile) => void;
  interface StopImagesIndex {
    v: number;
    date: string;
    tile: number;
    tiles: Record<string, number>;
    packs: string[];
    model: {
      repo: string;
      rev: string;
      file: string;
      sha256: string;
      input: number;
      mean: number[];
      std: number[];
      desc: string;
    };
    photos: Partial<Record<StopImagesProvenance, number>>;
    stops: number;
    stops_with_lines: number;
    bytes: number;
  }
  var STOP_IMAGES_INDEX: StopImagesIndex | undefined;
  var STOP_IMAGES_PCA: { k: number; n: number; mean: string; w: string; scale: string } | undefined;
  interface OrtTensor {
    data: Float32Array;
  }
  interface OrtSession {
    run(feeds: Record<string, OrtTensor>): Promise<Record<string, OrtTensor>>;
    release(): Promise<void>;
  }
  interface OrtGlobal {
    env: { wasm: { wasmPaths: string; numThreads: number } };
    InferenceSession: {
      create(
        model: Uint8Array,
        options?: { executionProviders?: string[]; graphOptimizationLevel?: string },
      ): Promise<OrtSession>;
    };
    Tensor: new (type: 'float32', data: Float32Array, dims: number[]) => OrtTensor;
  }
  var ort: OrtGlobal | undefined;
}
