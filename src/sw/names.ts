// Names the build gives files by their content that the service worker (sw.ts) must know: one pattern for both, so
// they cannot drift apart (scripts/build.mts checks every name it gives against it).

/** The two index scripts of the stations that index.html loads before main runs (station-index-<hash>.js,
 *  station-layout-index-<hash>.js, the hash's 10 hex digits: NAMED_DATA in scripts/build.mts). Matches a path or an
 *  address's pathname. */
export const STATION_INDEX = /(?:^|\/)station(?:-layout)?-index-[0-9a-f]{10}\.js$/;
