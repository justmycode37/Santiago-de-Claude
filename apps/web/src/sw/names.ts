// Names the build gives files by their content that the service worker (sw.ts) must know: one pattern for both, so
// they cannot drift apart (scripts/build.mts checks every name it gives against it).

/** The two index scripts of the stations that index.html loads before main runs (station-index-<hash>.js,
 *  station-layout-index-<hash>.js, the hash's 10 hex digits: NAMED_DATA in scripts/build.mts). Matches a path or an
 *  address's pathname. */
export const STATION_INDEX = /(?:^|\/)station(?:-layout)?-index-[0-9a-f]{10}\.js$/;
/** The new look's two stylesheets (src/inline/look-css.ts), kept with the app's scripts: old styles never meet new scripts. */
export const LOOK_STYLES = /(?:^|\/)look-(?:shell|pages)-[0-9a-f]{10}\.css$/;
/** What index.html lists for the worker: files that the page asks for only as it runs, and cannot start without (LOOK_PARTS in scripts/build.mts). */
export const LOOK_FILES = /<script type="application\/json" id="look-files">(\[[^<]*\])<\/script>/;
/** Core app-boot files loaded dynamically by main.ts, required by both looks offline. */
export const BOOT_FILES = /<script type="application\/json" id="boot-files">(\[[^<]*\])<\/script>/;
