// Which tiles of the two base maps are fetched (docs/dach/basemap-check.md): swisstopo's inside Switzerland and
// Liechtenstein, the outside source's (src/map-outside.ts) beyond, both only where a tile crosses the border. The
// style names both tile sets by schemes of the app's own; MapLibre asks the handlers here for every tile, and a tile
// the other base map covers whole is answered empty at once, without a request (src/map-border.ts tells which).
// The others are fetched from their real addresses, as MapLibre would: the browser's cache, the service worker
// (src/sw/sw.ts) and the <head>'s first tiles (src/inline/early.ts) are the same as without the handlers.
// The satellite view's photos likewise (photoTile()): swisstopo's, in the tiles its data is in.
//
// A tile of the outside source that crosses the border has names, icons and buildings inside Switzerland, where
// swisstopo's lie: they are taken out (src/vector-lines.ts withoutInside()), by the polygons of Switzerland and
// Liechtenstein that swisstopo's tile of the same address carries. Its roads, water and land stay: the style lays a
// fill in Switzerland's shape over them (`swiss_ground`).
import { tileSide } from './map-border.ts';
import { OUTSIDE, OUTSIDE_SCHEME, PHOTO_SCHEME, SWISS_SCHEME } from './map-outside.ts';
import { tileRings, withoutInside } from './vector-lines.ts';

/** swisstopo's base tiles (its roads, buildings, names: the tile set the border's polygons are in). */
export const SWISS_TILES = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf';
/** swisstopo's base tiles as the style last named them (their version may change with the style). */
let swissTiles = SWISS_TILES;
/** The countries swisstopo's tiles are whole in. */
const SWISS_LANDS = new Set(['CH', 'LI']);

type Tile = { data: ArrayBuffer; cacheControl?: string | null; expires?: string | null };
type Rings = { extent: number; rings: number[][] };
const at = (template: string, z: number, x: number, y: number) => template.replace('{z}', String(z)).replace('{x}', String(x)).replace('{y}', String(y));

/** What the requests of the session came to, for tools/perf and the tests of the page: tiles fetched and tiles
 *  answered empty, per base map. */
export const tileCounts = { swiss: 0, swissEmpty: 0, outside: 0, outsideEmpty: 0, photos: 0, photosEmpty: 0 };

async function get(url: string, signal?: AbortSignal): Promise<Tile> {
  const r = await fetch(url, { signal });
  if (!r.ok) throw Object.assign(new Error(`${r.status} ${url}`), { status: r.status });
  return { data: await r.arrayBuffer(), cacheControl: r.headers.get('Cache-Control'), expires: r.headers.get('Expires') };
}

// ---- the border's polygons, by tile: from swisstopo's tile of that address (kept for the last few tiles) ----
const borders = new Map<string, Promise<Rings | null>>();
function keepBorder(key: string, rings: Promise<Rings | null>): Promise<Rings | null> {
  borders.delete(key);
  borders.set(key, rings);
  if (borders.size > 48) borders.delete(borders.keys().next().value!);
  return rings;
}
const ringsOf = (data: ArrayBuffer): Rings => tileRings(new Uint8Array(data), 'administrative_unit', 'iso_a2', SWISS_LANDS);
/** The polygons of Switzerland and Liechtenstein in tile z/x/y (null: swisstopo's tile could not be had). */
export async function swissBorder(z: number, x: number, y: number): Promise<Rings | null> {
  const key = `${z}/${x}/${y}`;
  // (from the map's own request for that tile when there is one; the map may give that one up, as it moves on: then
  // it is asked for here)
  const had = await borders.get(key);
  return had ?? keepBorder(key, get(at(swissTiles, z, x, y)).then((t) => ringsOf(t.data), () => { borders.delete(key); return null; }));
}

// ---- the outside source's tiles: their address from its TileJSON (it changes weekly), read when first needed ----
let outside: Promise<string> | null = null;
/** The address of the outside source's tiles, with {z}, {x} and {y}. `again`: read anew (a tile was gone). */
export function outsideTiles(again = false): Promise<string> {
  if (again) outside = null;
  // (read anew with a query, and not from the browser's cache: past the copy the service worker keeps of it, src/sw/sw.ts)
  return outside ??= fetch(OUTSIDE.tilejson + (again ? '?again' : ''), again ? { cache: 'reload' } : undefined).then((r) => (r.ok ? r.json() as Promise<{ tiles?: unknown[] }> : Promise.reject(new Error(String(r.status))))).then((tj) => {
    const t = tj.tiles?.[0];
    if (typeof t !== 'string' || !/^https:\/\/.*\{z\}.*\{x\}.*\{y\}/.test(t)) throw new Error('outside tiles: no address');
    return t;
  }).catch((e: unknown) => { outside = null; throw e; });
}

const ADDRESS = /\/(\d+)\/(\d+)\/(\d+)(\.[a-z]+)?$/;
/** A tile of swisstopo's: empty beyond the border, else fetched. */
async function swissTile(url: string, signal?: AbortSignal): Promise<Tile> {
  const real = 'https' + url.slice(SWISS_SCHEME.length), m = ADDRESS.exec(real);
  if (!m) return get(real, signal);
  const z = +m[1], x = +m[2], y = +m[3], side = tileSide(z, x, y);
  if (side === 'out') { tileCounts.swissEmpty++; return { data: new ArrayBuffer(0) }; }
  tileCounts.swiss++;
  const base = /\.base\.vt\//.test(real);
  if (base) swissTiles = real.replace(ADDRESS, '/{z}/{x}/{y}$4');
  if (!base || side !== 'edge') return get(real, signal);
  // on the border: its polygons are read while its bytes are here (MapLibre hands them on to its worker), for the
  // outside source's tile of the same address
  const key = `${z}/${x}/${y}`, tile = get(real, signal);
  if (!borders.has(key)) void keepBorder(key, tile.then((t) => ringsOf(t.data), () => { borders.delete(key); return null; }));
  return tile;
}
/** A tile of the outside source: empty inside Switzerland, fetched beyond, and on the border without its names,
 *  icons and buildings inside. */
async function outsideTile(url: string, signal?: AbortSignal): Promise<Tile> {
  const m = ADDRESS.exec(url);
  if (!m) throw new Error('outside tiles: ' + url);
  const z = +m[1], x = +m[2], y = +m[3], side = tileSide(z, x, y);
  if (side === 'in') { tileCounts.outsideEmpty++; return { data: new ArrayBuffer(0) }; }
  tileCounts.outside++;
  const border = side === 'edge' ? swissBorder(z, x, y) : null;
  let tile: Tile;
  try { tile = await get(at(await outsideTiles(), z, x, y), signal); } catch (e) {
    // gone: the tiles have a new address since it was read (a page open over the weekly change)
    if ((e as { status?: number }).status !== 404) throw e;
    tile = await get(at(await outsideTiles(true), z, x, y), signal);
  }
  const rings = border && await border;
  if (rings?.rings.length) {
    const cut = withoutInside(new Uint8Array(tile.data), rings.rings, rings.extent);
    tile.data = cut.byteOffset === 0 && cut.byteLength === cut.buffer.byteLength ? cut.buffer as ArrayBuffer : cut.slice().buffer;
  }
  return tile;
}

// ---- the satellite view's photos: swisstopo's, in the tiles its data is in ----
/** A picture of one see-through pixel (PNG). */
const NOTHING = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNgAAIAAAUAAen63NgAAAAASUVORK5CYII=';
let nothing: Uint8Array | null = null;
/** The photos' tiles from this zoom on: a coarser one has Switzerland as a small patch on white. */
export const PHOTO_MIN_ZOOM = 6;
/** A tile of the photos: see-through beyond the tiles swisstopo's data is in, else fetched. */
async function photoTile(url: string, signal?: AbortSignal): Promise<Tile> {
  const real = 'https' + url.slice(PHOTO_SCHEME.length), m = ADDRESS.exec(real);
  if (m && (+m[1] < PHOTO_MIN_ZOOM || tileSide(+m[1], +m[2], +m[3]) === 'out')) {
    tileCounts.photosEmpty++;
    nothing ??= Uint8Array.from(atob(NOTHING), (c) => c.charCodeAt(0));
    return { data: nothing.slice().buffer };
  }
  tileCounts.photos++;
  return get(real, signal);
}

type AddProtocol = (scheme: string, load: (request: { url: string }, abort: AbortController) => Promise<Tile>) => void;
/** Tells MapLibre who answers the two schemes (once, before a style that names them is set). */
export function answerBaseTiles(addProtocol: AddProtocol): void {
  addProtocol(SWISS_SCHEME, (request, abort) => swissTile(request.url, abort.signal));
  addProtocol(OUTSIDE_SCHEME, (request, abort) => outsideTile(request.url, abort.signal));
  addProtocol(PHOTO_SCHEME, (request, abort) => photoTile(request.url, abort.signal));
}
