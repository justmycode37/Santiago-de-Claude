// Dual base-map tile routing (docs/map-terrain.md): swisstopo inside CH/LI, outside vector tiles beyond, clipped at border tiles via swisstopo administrative_unit polygons (withoutInside). Pure (shared with lines-worker).
import { tileSide } from './map-border.ts';
import { BORDER_ZOOM } from './map-border-data.ts';
import { OUTSIDE, OUTSIDE_SCHEME, PHOTO_SCHEME, SWISS_SCHEME } from './map-outside-source.ts';
import { inRings, tileLines, tileRings, withoutInside, type TileLine } from './vector-lines.ts';
import { mercX, mercY, tileOf } from './geo.ts';

export const SWISS_TILES = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf';
export const OUTSIDE_WAIT_MS = 10000, OUTSIDE_ADDRESS_WAIT_MS = 6000, OUTSIDE_RETRY_MS = 15000, PHOTO_MIN_ZOOM = 6;

let swissTiles = SWISS_TILES, outside: Promise<string> | null = null, outsideFailed = -Infinity, nothing: Uint8Array | null = null;
const SWISS_LANDS = new Set(['CH', 'LI']), ADDRESS = /\/(\d+)\/(\d+)\/(\d+)(\.[a-z]+)?$/;
const NOTHING = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNgAAIAAAUAAen63NgAAAAASUVORK5CYII=';
const SWISS_VECTOR = /^https:\/\/vectortiles\d*\.geo\.admin\.ch\/tiles\/.+\/(\d+)\/(\d+)\/(\d+)\.pbf$/;
const SWISS_PHOTO = /^https:\/\/wmts\d*\.geo\.admin\.ch\/.+\/(\d+)\/(\d+)\/(\d+)\.(?:jpe?g|png)$/;
type Tile = { data: ArrayBuffer; cacheControl?: string | null; expires?: string | null };
type Rings = { extent: number; rings: number[][] };
const at = (tpl: string, z: number, x: number, y: number) => tpl.replace('{z}', String(z)).replace('{x}', String(x)).replace('{y}', String(y));
const mercXY = (ll: readonly [number, number], z: number): [number, number] => [mercX(ll[0]) * 2 ** z, mercY(ll[1]) * 2 ** z];

/** Abort signal with timeout; returns non-AbortError on timeout so MapLibre does not treat it as self-cancelled. */
function within(ms: number, signal?: AbortSignal) {
  const all = new AbortController(), stop = () => all.abort(); let late = false;
  const timer = setTimeout(() => { late = true; stop(); }, ms);
  if (signal?.aborted) all.abort(); else signal?.addEventListener('abort', stop, { once: true });
  return { signal: all.signal, begun: () => clearTimeout(timer), failure: (e: unknown) => (late ? new Error('outside tiles: no answer in time') : e) };
}
async function get(url: string, signal?: AbortSignal, waitMs?: number): Promise<Tile> {
  const wait = waitMs ? within(waitMs, signal) : null;
  try {
    const r = await fetch(url, { signal: wait ? wait.signal : signal }); wait?.begun();
    if (!r.ok) throw Object.assign(new Error(`${r.status} ${url}`), { status: r.status });
    return { data: await r.arrayBuffer(), cacheControl: r.headers.get('Cache-Control'), expires: r.headers.get('Expires') };
  } catch (e) { throw wait ? wait.failure(e) : e; } finally { wait?.begun(); }
}
const borders = new Map<string, Promise<Rings | null>>(), bordersNow = new Map<string, Rings>();
const ringsOf = (data: ArrayBuffer): Rings => tileRings(new Uint8Array(data), 'administrative_unit', 'iso_a2', SWISS_LANDS);
function keepBorder(key: string, rings: Promise<Rings | null>): Promise<Rings | null> {
  borders.delete(key); borders.set(key, rings);
  if (borders.size > 48) { const old = borders.keys().next().value!; borders.delete(old); bordersNow.delete(old); }
  void rings.then((r) => { if (r && borders.get(key) === rings) bordersNow.set(key, r); });
  return rings;
}
/** Whether `ll` lies in swisstopo's data (table away from border; cached polygons on edge tiles; null if unloaded). */
export function inSwissData(ll: readonly [number, number]): boolean | null {
  const [x, y] = tileOf(ll as [number, number], BORDER_ZOOM), side = tileSide(BORDER_ZOOM, x, y);
  if (side !== 'edge') return side === 'in';
  const [wx, wy] = mercXY(ll, BORDER_ZOOM);
  for (let z = BORDER_ZOOM, f = 1; z >= 0; z--, f *= 2) {
    const r = bordersNow.get(`${z}/${x >> (BORDER_ZOOM - z)}/${y >> (BORDER_ZOOM - z)}`);
    if (r) return inRings(r.rings, (wx / f - (x >> (BORDER_ZOOM - z))) * r.extent, (wy / f - (y >> (BORDER_ZOOM - z))) * r.extent);
  }
  return null;
}
export async function swissBorder(z: number, x: number, y: number): Promise<Rings | null> {
  const key = `${z}/${x}/${y}`;
  return (await borders.get(key)) ?? keepBorder(key, get(at(swissTiles, z, x, y)).then((t) => ringsOf(t.data), () => { borders.delete(key); return null; }));
}
/** Resolve weekly outside tile URL template from TileJSON (`again` bypasses SW/HTTP cache after 404). */
export function outsideTiles(again = false): Promise<string> {
  if (again) outside = null;
  if (!outside && Date.now() - outsideFailed < OUTSIDE_RETRY_MS) return Promise.reject(new Error('outside tiles: their host did not answer'));
  if (outside) return outside;
  const wait = within(OUTSIDE_ADDRESS_WAIT_MS);
  return outside = fetch(OUTSIDE.tilejson + (again ? '?again' : ''), { signal: wait.signal, ...(again ? { cache: 'reload' as const } : {}) })
    .then((r) => (r.ok ? r.json() as Promise<{ tiles?: unknown[] }> : Promise.reject(new Error(String(r.status)))))
    .then((tj) => { wait.begun(); const t = tj.tiles?.[0]; if (typeof t !== 'string' || !/^https:\/\/.*\{z\}.*\{x\}.*\{y\}/.test(t)) throw new Error('outside tiles: no address'); return t; })
    .catch((e: unknown) => { wait.begun(); outside = null; outsideFailed = Date.now(); throw wait.failure(e); });
}
async function outsideBytes(z: number, x: number, y: number, signal?: AbortSignal): Promise<Tile> {
  try { return await get(at(await outsideTiles(), z, x, y), signal, OUTSIDE_WAIT_MS); }
  catch (e) { if ((e as { status?: number }).status !== 404) throw e; return get(at(await outsideTiles(true), z, x, y), signal, OUTSIDE_WAIT_MS); }
}
async function swissTile(url: string, signal?: AbortSignal): Promise<Tile> {
  const real = 'https' + url.slice(SWISS_SCHEME.length), m = ADDRESS.exec(real);
  if (!m) return get(real, signal);
  const z = +m[1], x = +m[2], y = +m[3], side = tileSide(z, x, y), base = /\.base\.vt\//.test(real);
  if (side === 'out') return { data: new ArrayBuffer(0) };
  if (base) swissTiles = real.replace(ADDRESS, '/{z}/{x}/{y}$4');
  if (!base || side !== 'edge') return get(real, signal);
  const key = `${z}/${x}/${y}`, tile = get(real, signal);
  if (!borders.has(key)) void keepBorder(key, tile.then((t) => ringsOf(t.data), () => { borders.delete(key); return null; }));
  return tile;
}
async function outsideTile(url: string, signal?: AbortSignal): Promise<Tile> {
  const m = ADDRESS.exec(url); if (!m) throw new Error('outside tiles: ' + url);
  const z = +m[1], x = +m[2], y = +m[3], side = tileSide(z, x, y);
  if (side === 'in') return { data: new ArrayBuffer(0) };
  const border = side === 'edge' ? swissBorder(z, x, y) : null, tile = await outsideBytes(z, x, y, signal), rings = border && await border;
  if (rings?.rings.length) {
    const cut = withoutInside(new Uint8Array(tile.data), rings.rings, rings.extent);
    tile.data = cut.byteOffset === 0 && cut.byteLength === cut.buffer.byteLength ? cut.buffer as ArrayBuffer : cut.slice().buffer;
  }
  return tile;
}
async function photoTile(url: string, signal?: AbortSignal): Promise<Tile> {
  const real = 'https' + url.slice(PHOTO_SCHEME.length), m = ADDRESS.exec(real);
  if (m && (+m[1] < PHOTO_MIN_ZOOM || tileSide(+m[1], +m[2], +m[3]) === 'out')) { nothing ??= Uint8Array.from(atob(NOTHING), (c) => c.charCodeAt(0)); return { data: nothing.slice().buffer }; }
  return get(real, signal);
}
/** Clip polyline to portions outside CH/LI `rings` by bisecting border crossings. */
export function partsOutside(pts: LngLat[], rings: number[][], extent: number, z: number, x: number, y: number): LngLat[][] {
  const inside = (p: LngLat) => { const [wx, wy] = mercXY(p, z); return inRings(rings, (wx - x) * extent, (wy - y) * extent); };
  const crossing = (a: LngLat, b: LngLat, aIn: boolean): LngLat => {
    let lo = a, hi = b;
    for (let k = 0; k < 12; k++) { const mid: LngLat = [(lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2]; if (inside(mid) === aIn) lo = mid; else hi = mid; }
    return [(lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2];
  };
  const parts: LngLat[][] = []; let cur: LngLat[] = [], wasIn = true;
  pts.forEach((p, i) => {
    const isIn = inside(p);
    if (i && isIn !== wasIn) { const c = crossing(pts[i - 1], p, wasIn); if (isIn) { cur.push(c); if (cur.length > 1) parts.push(cur); cur = []; } else cur = [c]; }
    if (!isIn) cur.push(p); wasIn = isIn;
  });
  if (cur.length > 1) parts.push(cur);
  return parts;
}
export async function baseLines(x: number, y: number, classes: Set<string>, swiss = swissTiles, signal?: AbortSignal): Promise<TileLine[]> {
  const z = 14, side = tileSide(z, x, y), layer = 'transportation';
  const own = () => get(at(swiss.replace(SWISS_SCHEME + ':', 'https:'), z, x, y), signal).then((t) => new Uint8Array(t.data));
  const theirs = () => outsideBytes(z, x, y, signal).then((t) => new Uint8Array(t.data));
  if (side !== 'edge') return tileLines(await (side === 'in' ? own() : theirs()), z, x, y, layer, classes);
  const [inside, out] = await Promise.all([own(), theirs().catch((e: unknown) => { if (signal?.aborted) throw e; return null; })]);
  const { rings, extent } = tileRings(inside, 'administrative_unit', 'iso_a2', SWISS_LANDS), lines = tileLines(inside, z, x, y, layer, classes);
  for (const l of out ? tileLines(out, z, x, y, layer, classes) : [])
    if (!rings.length) lines.push(l); else for (const pts of partsOutside(l.pts, rings, extent, z, x, y)) lines.push({ ...l, pts });
  return lines;
}
/** MapLibre `transformRequest`: route non-interior swisstopo vector/photo tiles through custom protocols when multi-region. */
export const baseRequests = (more: () => boolean) => (url: string, type?: string): { url: string } | undefined => {
  if (type !== 'Tile' || !more()) return undefined;
  const v = SWISS_VECTOR.exec(url), p = !v ? SWISS_PHOTO.exec(url) : null;
  if (v) return tileSide(+v[1], +v[2], +v[3]) === 'in' ? undefined : { url: SWISS_SCHEME + url.slice(5) };
  return p && (+p[1] < PHOTO_MIN_ZOOM || tileSide(+p[1], +p[2], +p[3]) === 'out') ? { url: PHOTO_SCHEME + url.slice(5) } : undefined;
};
type AddProtocol = (scheme: string, load: (request: { url: string }, abort: AbortController) => Promise<Tile>) => void;
export function answerBaseTiles(addProtocol: AddProtocol): void {
  addProtocol(SWISS_SCHEME, (r, a) => swissTile(r.url, a.signal)); addProtocol(OUTSIDE_SCHEME, (r, a) => outsideTile(r.url, a.signal)); addProtocol(PHOTO_SCHEME, (r, a) => photoTile(r.url, a.signal));
}
