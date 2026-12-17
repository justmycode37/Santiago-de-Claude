/// <reference types="geojson" />
import type * as MapLibre from 'maplibre-gl';
import type * as Three from 'three';

declare global {
  export import maplibregl = MapLibre;
  export import THREE = Three;

  function clearInterval(id: number | null | undefined): void;
  function clearTimeout(id: number | null | undefined): void;

  interface Navigator { readonly deviceMemory?: number }
  interface ScanTextDetail { text: string; tap?: boolean; at?: number }
  interface IndoorPressureDetail { hPa: number; t?: number }
  interface WindowEventMap {
    'scan:text': CustomEvent<ScanTextDetail>;
    'indoorloc:pressure': CustomEvent<IndoorPressureDetail>;
  }

  interface AppConfig {
    kanteUrl?: string;
    arCaptureUrl?: string;
    appUrl?: string;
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
  var EARLY_PLATFORMS: Promise<Response> | null | undefined;
  var EARLY_STYLE: Promise<maplibregl.StyleSpecification> | undefined;
  var BUILD: { commit: string; committed: string; repo: string } | undefined;
  interface Window { __openAppLink?: (hash: string) => void }
}
