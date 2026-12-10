// config.js: the site's own settings (optional and not committed; config.example.js says what goes in it).

interface AppConfig {
  /** Address of the Kante engine (engine.ts, live.ts). Left out: the hosted engine. '': no engine. */
  kanteUrl?: string;
  /** Where the AR camera's "Save last 10 s" sends its capture (tools/ar-test.mts sets it); left out: shared or downloaded. */
  arCaptureUrl?: string;
  /** Cassie's voice server (the Cassie add-on, docs/cassie.md). Left out: the one on this machine
   *  (http://127.0.0.1:8787). '': Cassie switched off. */
  cassieUrl?: string;
}

/** Undefined when the site has no config.js. */
declare var APP_CONFIG: AppConfig | undefined;
