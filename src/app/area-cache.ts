// ---------- The local area, fetched ahead of a tilt (docs/map-terrain.md) ----------
// Tilted, the map sees much further than flat: towards the horizon it needs tiles of lower zooms it has not loaded,
// and the terrain under all of it. So whenever the map settles somewhere new, the tiles a tilted view of this place
// would need, in every direction, are fetched quietly in the background: those of the base map and of the terrain,
// the 3 × 3 around the middle at the map's zoom and the two below it. The service worker keeps them (src/sw/sw.ts),
// so a tilt draws from the device instead of waiting on the network; MapLibre still reads them, but nothing is fetched.
import { map } from './map.ts';

/** Tiles fetched at once, so the map's own requests come first. */
const PARALLEL = 2;
/** From this zoom (closer, the area is small enough to fetch). */
const FROM_ZOOM = 12;
/** Zoom levels below the map's own, for the base map and (coarser, it is drawn from lower zooms) the terrain. */
const LEVELS = [0, 1, 2], TERRAIN_LEVELS = [1, 2, 3];

const done = new Set<string>(); // fetched (or on their way) in this visit
const queue: string[] = [];
let active = 0;
let lastArea = '';

function pump() {
  while (active < PARALLEL && queue.length) {
    const url = queue.shift()!;
    active++;
    fetch(url, { priority: 'low', credentials: 'omit' } as RequestInit)
      .then((r) => r.arrayBuffer(), () => null)
      .catch(() => null)
      .finally(() => { active--; pump(); });
  }
}

/** The tiles (their addresses) a tilted view round the map's middle would need, of each of the map's tiled sources. */
function areaTiles(): { key: string; urls: string[] } | null {
  const zoom = map.getZoom();
  if (zoom < FROM_ZOOM) return null;
  const { lng, lat } = map.getCenter();
  const urls: string[] = [];
  let key = '';
  for (const [id, src] of Object.entries(map.getStyle().sources)) {
    if ((src.type !== 'vector' && src.type !== 'raster-dem') || !('tiles' in src) || !src.tiles?.length) continue;
    const tileSize = 'tileSize' in src && src.tileSize ? src.tileSize : 512;
    const top = Math.floor(zoom + Math.log2(512 / tileSize));
    for (const down of src.type === 'raster-dem' ? TERRAIN_LEVELS : LEVELS) {
      const z = Math.min(src.maxzoom ?? 22, top - down);
      if (z < (src.minzoom ?? 0)) continue;
      const n = 2 ** z;
      const cx = Math.floor((lng + 180) / 360 * n);
      const cy = Math.floor((1 - Math.log(Math.tan(lat * Math.PI / 180) + 1 / Math.cos(lat * Math.PI / 180)) / Math.PI) / 2 * n);
      if (down === 0) key += `${id}/${z}/${cx}/${cy};`;
      for (let dx = -1; dx <= 1; dx++) for (let dy = -1; dy <= 1; dy++) {
        const x = (cx + dx + n) % n, y = cy + dy;
        if (y < 0 || y >= n) continue;
        const t = src.tiles[(x + y) % src.tiles.length]; // (as MapLibre picks among a source's servers)
        urls.push(t.replace('{z}', String(z)).replace('{x}', String(x)).replace('{y}', String(y)));
      }
    }
  }
  return { key, urls };
}

/** The place and style last looked at: the map is idle after every frame drawn at rest, and listing the area's tiles
 *  reads the whole style. */
let lastPlace = '', styles = 0;

function warmArea() {
  if (map.isMoving()) return;
  const zoom = Math.floor(map.getZoom()), { lng, lat } = map.getCenter(), n = 2 ** zoom;
  const place = `${styles}/${zoom}/${Math.floor((lng + 180) / 360 * n)}/${Math.floor((1 - Math.asinh(Math.tan(lat * Math.PI / 180)) / Math.PI) / 2 * n)}`;
  if (place === lastPlace) return;
  lastPlace = place;
  const area = areaTiles();
  if (!area || area.key === lastArea) return;
  lastArea = area.key;
  // a new place: what still waited for the last one is not needed now (and may be fetched again later)
  for (const url of queue) done.delete(url);
  queue.length = 0;
  for (const url of area.urls) if (!done.has(url)) { done.add(url); queue.push(url); }
  pump();
}

/** Starts fetching the area round wherever the map settles (terrain.ts, once the map is warm). */
export function startAreaCache() {
  map.on('styledata', () => { styles++; }); // (a new style or view may have other sources)
  map.on('idle', warmArea);
  warmArea();
}
