// What index.html itself gives the scripts: the things its first <script> starts before anything else has
// loaded, and version.js.

/** Location fixes that came in before the page's script was ready wait here (the first <script> in index.html). */
interface EarlyGeo {
  fixes: GeolocationPosition[];
  errors: GeolocationPositionError[];
  on: { onFix(position: GeolocationPosition): void; onError(error: GeolocationPositionError): void } | null;
  /** Set once the browser has been asked for the location. */
  started?: boolean;
  /** Set by the introduction as it opens on a first visit: it asks for the location when it ends. */
  held?: boolean;
  /** Asks the browser for the location (once). On a first visit the introduction calls it when it ends (onboarding.ts). */
  start(): void;
  /** Clears any stopped geolocation watch and starts watching again (after granting Location in Android Settings). */
  restart?(): void;
  /** Hand over every fix and error so far, and all that follow. */
  attach(onFix: (position: GeolocationPosition) => void, onError: (error: GeolocationPositionError) => void): void;
}
declare var EARLY_GEO: EarlyGeo;
/** The page's script did not load: reloads once if its file is gone because the site was updated (src/inline/updated.ts). */
declare var scriptFailed: (src: string) => void;
/** updated.ts did not reload for a script that did not load: the page says it could not start unless it had
 *  (src/inline/start-guard.ts; not on a page without the guard). */
declare var startGaveUp: (() => void) | undefined;
/** The platforms' data, its download as the <head> started it (src/inline/early.ts): taken by src/app/platforms.ts,
 *  which sets it to null (also when it fetches the data itself first, so the <head> does not start a second one). */
declare var EARLY_PLATFORMS: Promise<Response> | null | undefined;
/** The light base map style, fetched since the <head>. Rejects when it could not be loaded. */
declare var EARLY_STYLE: Promise<maplibregl.StyleSpecification> | undefined;

/** version.js, written when the site is published: the commit it was built from. Not there in local builds. */
declare var BUILD: { commit: string; committed: string; repo: string } | undefined;
/** Warm deep-link entry point called by the Android wrapper's MainActivity.onNewIntent(). */
interface Window { __openAppLink?: (hash: string) => void; }
