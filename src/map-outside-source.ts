// Single source definition for the OpenMapTiles base map outside CH/LI (swappable; also update tools/test_hosts.mts & docs/external-services.md).
export const OUTSIDE_SOURCE = 'outside';
export const SWISS_SCHEME = 'swissbase', OUTSIDE_SCHEME = 'outbase', PHOTO_SCHEME = 'swissphoto';
export const OUTSIDE = {
  tilejson: 'https://tiles.openfreemap.org/planet',
  maxzoom: 14,
  credit: '<a translate="no" href="https://openfreemap.org" target="_blank" rel="noopener noreferrer">OpenFreeMap</a> · © <a translate="no" href="https://www.openmaptiles.org/" target="_blank" rel="noopener noreferrer">OpenMapTiles</a>',
};
