// THE ONE PLACE THAT NAMES THE BASE MAP OUTSIDE SWITZERLAND (src/map-outside.ts draws it, src/map-tiles.ts fetches
// it, src/sw/sw.ts keeps its tiles): OpenFreeMap, a public service run on donations ("may discontinue at any time").
// Any tile set in OpenMapTiles' schema with a TileJSON file can take its place (a self-hosted extract of Germany and
// Austria, say): change the address here, and its host in tools/test_hosts.mts and docs/external-services.md.
// Nothing of the page here: the service worker, the <head>'s script and the lines' worker read it too.
/** The outside source's id in the style, and the addresses the style names for the base maps' tiles: schemes of the
 *  app's own (src/map-tiles.ts answers them), so a tile the other base map covers is never fetched. */
export const OUTSIDE_SOURCE = 'outside';
export const SWISS_SCHEME = 'swissbase', OUTSIDE_SCHEME = 'outbase', PHOTO_SCHEME = 'swissphoto';
export const OUTSIDE = {
  /** Its TileJSON. The tiles' own address has a date in it and changes every week: read from here, never written down. */
  tilejson: 'https://tiles.openfreemap.org/planet',
  /** Its tiles go no further in than this zoom (the map scales them up beyond, as swisstopo's). */
  maxzoom: 14,
  /** The credit it asks for (the page's own credit line names it: src/app/map-view.ts). */
  credit: '<a translate="no" href="https://openfreemap.org" target="_blank" rel="noopener noreferrer">OpenFreeMap</a> · © <a translate="no" href="https://www.openmaptiles.org/" target="_blank" rel="noopener noreferrer">OpenMapTiles</a>',
};
