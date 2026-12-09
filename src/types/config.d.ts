// config.js: the site's own settings (optional and not committed; config.example.js says what goes in it).

interface AppConfig {
  /** Address of the Kante engine (engine.ts, live.ts). Left out: the hosted engine. '': no engine. */
  kanteUrl?: string;
  /** Where the AR camera's "Save last 10 s" sends its capture (tools/ar-test.mts sets it); left out: shared or downloaded. */
  arCaptureUrl?: string;
  /** The address this copy of the app is published at, for the links it shares (shared-journey.ts linkPage()): for a
   *  copy whose own address no one else can open, such as an app package that serves it at https://localhost.
   *  Left out: the page's own address. */
  appUrl?: string;
}

/** Undefined when the site has no config.js. */
declare var APP_CONFIG: AppConfig | undefined;
