// Which tiles of the two base maps are fetched (docs/dach/basemap-check.md): swisstopo's inside Switzerland and
// Liechtenstein, the outside source's (src/map-outside.ts) beyond, both only where a tile crosses the border
// (src/map-border.ts tells which). A tile the other base map covers whole is answered empty at once, without a
// request; the others are fetched from their real addresses: the browser's cache, the service worker (src/sw/sw.ts)
// and the <head>'s first tiles (src/inline/early.ts) are the same as without any of this.
//
// swisstopo's tiles keep their own addresses in the style, whatever the app covers. A tile of its that lies whole
// inside Switzerland is fetched by MapLibre in its worker, as it always was: the page's thread has no part in it.
// Only a tile on the border or beyond it is sent through the app (baseRequests(): MapLibre's transformRequest gives
// it the app's scheme, and the handler here answers). The outside source's tiles all come through the app (its
// address is read from its TileJSON, and a tile on the border is cut): that source is in the style only once the
// view has come within reach of the border (src/app/map-view.ts), so a view inside Switzerland asks for none.
// The satellite view's photos likewise (photoTile()): swisstopo's, in the tiles its data is in.
//
// What reads the base map's tiles itself asks here too: the lines of a tile of either base map, or of both on the
// border (baseLines(): the live vehicles' roads and rails), and whether a place is in swisstopo's data
// (inSwissData(): what the outside source has there is not drawn, so not read either). Nothing of the page: the
// lines' worker runs it as the page does.
//
// A tile of the outside source that crosses the border has names, icons and buildings inside Switzerland, where
// swisstopo's lie: they are taken out (src/vector-lines.ts withoutInside()), by the polygons of Switzerland and
// Liechtenstein that swisstopo's tile of the same address carries. Its roads, water and land stay: the style lays a
// fill in Switzerland's shape over them (`swiss_ground`).
import { tileSide } from './map-border.ts';
import { OUTSIDE, OUTSIDE_SCHEME, PHOTO_SCHEME, SWISS_SCHEME } from './map-outside-source.ts';
import { inRings, tileLines, tileRings, withoutInside, type TileLine } from './vector-lines.ts';
import { BORDER_ZOOM } from './map-border-data.ts';
import { tileOf } from './geo.ts';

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
/** How long the outside source's host is given to begin its answer: to a tile (its bytes may then take as long as
 *  the connection needs), and to the TileJSON as a whole. A host that takes a request and never answers would
 *  otherwise keep the map from ever being done with its view, and the page waits for that (src/app/map-view.ts). */
export const OUTSIDE_WAIT_MS = 10000, OUTSIDE_ADDRESS_WAIT_MS = 6000;
/**
 * A signal that is `signal`'s, and gives up by itself after `ms` unless `begun()` was called by then. `failure(e)`
 * is what the request then failed with: an error of its own when it was given up here (MapLibre takes an AbortError
 * for a request it gave up itself, and would leave the tile waiting for ever).
 */
function within(ms: number, signal?: AbortSignal): { signal: AbortSignal; begun: () => void; failure: (e: unknown) => unknown } {
  const all = new AbortController(), stop = () => all.abort();
  let late = false;
  const timer = setTimeout(() => { late = true; stop(); }, ms);
  if (signal?.aborted) all.abort(); else signal?.addEventListener('abort', stop, { once: true });
  return { signal: all.signal, begun: () => clearTimeout(timer), failure: (e) => (late ? new Error('outside tiles: no answer in time') : e) };
}

// ---- the border's polygons, by tile: from swisstopo's tile of that address (kept for the last few tiles) ----
const borders = new Map<string, Promise<Rings | null>>();
/** Those of them that have come, for what cannot wait (inSwissData()). */
const bordersNow = new Map<string, Rings>();
function keepBorder(key: string, rings: Promise<Rings | null>): Promise<Rings | null> {
  borders.delete(key);
  borders.set(key, rings);
  if (borders.size > 48) { const old = borders.keys().next().value!; borders.delete(old); bordersNow.delete(old); }
  void rings.then((r) => { if (r && borders.get(key) === rings) bordersNow.set(key, r); });
  return rings;
}
/**
 * Whether a place is in swisstopo's data: there its base map is the one drawn, and what the outside source has is
 * not. Away from the border by the table (src/map-border.ts); in a tile on the border by swisstopo's polygons, when
 * a tile of that place has brought them (the map's own tiles do, as they are drawn); null when none has yet.
 */
export function inSwissData(ll: readonly [number, number]): boolean | null {
  const [x, y] = tileOf(ll as [number, number], BORDER_ZOOM), side = tileSide(BORDER_ZOOM, x, y);
  if (side !== 'edge') return side === 'in';
  const n = 2 ** BORDER_ZOOM, s = Math.sin((ll[1] * Math.PI) / 180);
  const wx = ((ll[0] + 180) / 360) * n, wy = (0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI)) * n;
  // (the tile of the border table's zoom, then the coarser ones it lies in)
  for (let z = BORDER_ZOOM, f = 1; z >= 0; z--, f *= 2) {
    const r = bordersNow.get(`${z}/${x >> (BORDER_ZOOM - z)}/${y >> (BORDER_ZOOM - z)}`);
    if (r) return inRings(r.rings, (wx / f - (x >> (BORDER_ZOOM - z))) * r.extent, (wy / f - (y >> (BORDER_ZOOM - z))) * r.extent);
  }
  return null;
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
/** When the TileJSON last could not be had, and how long it is then left alone: every tile of a view asks for it,
 *  and a host that is down is not asked once for each. */
let outsideFailed = -Infinity;
export const OUTSIDE_RETRY_MS = 15000;
/** The address of the outside source's tiles, with {z}, {x} and {y}. `again`: read anew (a tile was gone). */
export function outsideTiles(again = false): Promise<string> {
  if (again) outside = null;
  if (!outside && Date.now() - outsideFailed < OUTSIDE_RETRY_MS) return Promise.reject(new Error('outside tiles: their host did not answer'));
  // (read anew with a query, and not from the browser's cache: past the copy the service worker keeps of it, src/sw/sw.ts)
  if (outside) return outside;
  const wait = within(OUTSIDE_ADDRESS_WAIT_MS);
  return outside = fetch(OUTSIDE.tilejson + (again ? '?again' : ''), { signal: wait.signal, ...(again ? { cache: 'reload' as const } : {}) }).then((r) => (r.ok ? r.json() as Promise<{ tiles?: unknown[] }> : Promise.reject(new Error(String(r.status))))).then((tj) => {
    wait.begun();
    const t = tj.tiles?.[0];
    if (typeof t !== 'string' || !/^https:\/\/.*\{z\}.*\{x\}.*\{y\}/.test(t)) throw new Error('outside tiles: no address');
    return t;
  }).catch((e: unknown) => { wait.begun(); outside = null; outsideFailed = Date.now(); throw wait.failure(e); });
}

/** The outside source's tile at an address, given up when its host does not begin to answer in time. */
async function outsideGet(url: string, signal?: AbortSignal): Promise<Tile> {
  const wait = within(OUTSIDE_WAIT_MS, signal);
  try {
    const r = await fetch(url, { signal: wait.signal });
    wait.begun();
    if (!r.ok) throw Object.assign(new Error(`${r.status} ${url}`), { status: r.status });
    return { data: await r.arrayBuffer(), cacheControl: r.headers.get('Cache-Control'), expires: r.headers.get('Expires') };
  } catch (e) { throw wait.failure(e); } finally { wait.begun(); }
}
/** The outside source's tile z/x/y as it is. */
async function outsideBytes(z: number, x: number, y: number, signal?: AbortSignal): Promise<Tile> {
  try { return await outsideGet(at(await outsideTiles(), z, x, y), signal); } catch (e) {
    // gone: the tiles have a new address since it was read (a page open over the weekly change)
    if ((e as { status?: number }).status !== 404) throw e;
    return outsideGet(at(await outsideTiles(true), z, x, y), signal);
  }
}

const ADDRESS = /\/(\d+)\/(\d+)\/(\d+)(\.[a-z]+)?$/;
/** A tile of swisstopo's that is not whole inside its data (baseRequests()): empty beyond the border, else fetched. */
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
  const tile = await outsideBytes(z, x, y, signal);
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

// ---- the base maps' lines, for what lays ways onto them (the live vehicles: src/app/lines-worker.ts) ----
/** The parts of a line [lon, lat] that lie outside the rings (of tile z/x/y, in units of `extent` a tile side), cut
 *  where it crosses them. */
export function partsOutside(pts: LngLat[], rings: number[][], extent: number, z: number, x: number, y: number): LngLat[][] {
  const n = 2 ** z;
  const inside = (p: LngLat) => {
    const s = Math.sin((p[1] * Math.PI) / 180);
    return inRings(rings, (((p[0] + 180) / 360) * n - x) * extent, ((0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI)) * n - y) * extent);
  };
  // the point where the line from a (on one side) to b (on the other) crosses, to a few centimetres
  const crossing = (a: LngLat, b: LngLat, aIn: boolean): LngLat => {
    let lo = a, hi = b;
    for (let k = 0; k < 12; k++) {
      const mid: LngLat = [(lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2];
      if (inside(mid) === aIn) lo = mid; else hi = mid;
    }
    return [(lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2];
  };
  const parts: LngLat[][] = [];
  let cur: LngLat[] = [], wasIn = true;
  pts.forEach((p, i) => {
    const isIn = inside(p);
    if (i && isIn !== wasIn) {
      const c = crossing(pts[i - 1], p, wasIn);
      if (isIn) { cur.push(c); if (cur.length > 1) parts.push(cur); cur = []; } else cur = [c];
    }
    if (!isIn) cur.push(p);
    wasIn = isIn;
  });
  if (cur.length > 1) parts.push(cur);
  return parts;
}
/**
 * The lines of the base map in tile x/y of zoom 14 whose class is one of `classes` (its layer `transportation`):
 * swisstopo's inside Switzerland and Liechtenstein, the outside source's beyond, and in a tile on the border
 * swisstopo's with the outside source's beyond its polygons. `swiss`: the address of swisstopo's tiles, as the
 * map's source has it (with the app's scheme or without).
 */
export async function baseLines(x: number, y: number, classes: Set<string>, swiss = swissTiles, signal?: AbortSignal): Promise<TileLine[]> {
  const z = 14, side = tileSide(z, x, y), layer = 'transportation';
  const own = () => get(at(swiss.replace(SWISS_SCHEME + ':', 'https:'), z, x, y), signal).then((t) => new Uint8Array(t.data));
  const theirs = () => outsideBytes(z, x, y, signal).then((t) => new Uint8Array(t.data));
  if (side === 'in') return tileLines(await own(), z, x, y, layer, classes);
  if (side === 'out') return tileLines(await theirs(), z, x, y, layer, classes);
  // (the outside source's host down: swisstopo's side of the tile alone, as when the app covers Switzerland alone)
  const [inside, outside] = await Promise.all([own(), theirs().catch((e: unknown) => { if (signal?.aborted) throw e; return null; })]);
  const { rings, extent } = tileRings(inside, 'administrative_unit', 'iso_a2', SWISS_LANDS);
  const lines = tileLines(inside, z, x, y, layer, classes);
  for (const l of outside ? tileLines(outside, z, x, y, layer, classes) : []) {
    if (!rings.length) lines.push(l);
    else for (const pts of partsOutside(l.pts, rings, extent, z, x, y)) lines.push({ ...l, pts });
  }
  return lines;
}

const SWISS_VECTOR = /^https:\/\/vectortiles\d*\.geo\.admin\.ch\/tiles\/.+\/(\d+)\/(\d+)\/(\d+)\.pbf$/;
const SWISS_PHOTO = /^https:\/\/wmts\d*\.geo\.admin\.ch\/.+\/(\d+)\/(\d+)\/(\d+)\.(?:jpe?g|png)$/;
/**
 * MapLibre's `transformRequest` for the base maps' tiles, while the app covers more than Switzerland (`more`):
 * a tile of swisstopo's that is not whole inside its data goes through the app (swissTile(), photoTile()), every
 * other request as it is (undefined). Asked on the page's thread as a request is made: a look in the border's table.
 */
export function baseRequests(more: () => boolean): (url: string, type?: string) => { url: string } | undefined {
  return (url, type) => {
    if (type !== 'Tile' || !more()) return undefined;
    let m = SWISS_VECTOR.exec(url);
    if (m) return tileSide(+m[1], +m[2], +m[3]) === 'in' ? undefined : { url: SWISS_SCHEME + url.slice(5) };
    m = SWISS_PHOTO.exec(url);
    if (m && (+m[1] < PHOTO_MIN_ZOOM || tileSide(+m[1], +m[2], +m[3]) === 'out')) return { url: PHOTO_SCHEME + url.slice(5) };
    return undefined;
  };
}

type AddProtocol = (scheme: string, load: (request: { url: string }, abort: AbortController) => Promise<Tile>) => void;
/** Tells MapLibre who answers the app's schemes (once, before the map asks for a tile). */
export function answerBaseTiles(addProtocol: AddProtocol): void {
  addProtocol(SWISS_SCHEME, (request, abort) => swissTile(request.url, abort.signal));
  addProtocol(OUTSIDE_SCHEME, (request, abort) => outsideTile(request.url, abort.signal));
  addProtocol(PHOTO_SCHEME, (request, abort) => photoTile(request.url, abort.signal));
}
