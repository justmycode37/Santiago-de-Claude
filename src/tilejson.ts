// A swisstopo base map style with its vector tile sets written in: the style's sources name a TileJSON file
// (one more round trip before the first tile) that lists tiles on five numbered hosts (vectortiles0–4).
// Written in, every tile comes from the style's own host instead: one HTTP/2 connection for style, fonts, icons and
// tiles, not six. The normal and the satellite view then also ask for the base map's tiles at the same addresses,
// so the browser's cache and the map's own serve both (src/inline/early.ts, src/app/map-view.ts).
import { mercX, mercY } from './geo.ts';

/** TileJSON: what of it is written into the style's source. */
type TileJson = Pick<maplibregl.VectorSourceSpecification, 'tiles' | 'minzoom' | 'maxzoom' | 'bounds' | 'scheme' | 'attribution'>;

const json = <T>(u: string): Promise<T> => fetch(u).then((r) => { if (!r.ok) throw new Error(String(r.status)); return r.json() as Promise<T>; });

/** Fetches the style at `url` and writes its vector sources' TileJSON into it (a source whose TileJSON fails keeps its url). */
export function fetchStyleWithTiles(url: string): Promise<maplibregl.StyleSpecification> {
  return json<maplibregl.StyleSpecification>(url).then((style) =>
    Promise.all(Object.values(style.sources).map((src) => (src.type !== 'vector' || !src.url ? null
      : json<TileJson>(src.url).then((tj) => {
        if (!tj.tiles || !tj.tiles.length) return;
        src.tiles = [tj.tiles[0].replace(/^https:\/\/vectortiles\d+\./, 'https://vectortiles.')];
        for (const k of ['minzoom', 'maxzoom', 'bounds', 'scheme', 'attribution'] as const) if (tj[k] != null) (src as Record<typeof k, unknown>)[k] = tj[k];
        delete src.url;
      }).catch(() => {})))).then(() => style));
}

/** A vector tile set as its tiles are asked for: their address with {z}, {x}, {y}, and its zooms. */
interface TileSet { tiles: string; minzoom?: number; maxzoom?: number; scheme?: string }
/**
 * The addresses of the tiles of `set` a map of `width` × `height` CSS pixels at `center` and `zoom` asks for first, as
 * MapLibre picks them (512 px tiles, the zoom rounded and kept within the set's zooms). `only`: of these tiles alone
 * (the base maps' tiles on their own side of the border: src/map-border.ts).
 */
export function viewTiles(set: TileSet, center: LngLat, zoom: number, width: number, height: number,
  only: (z: number, x: number, y: number) => boolean = () => true): string[] {
  const urls: string[] = [];
  const world = 512 * 2 ** zoom; // the world's width in pixels at that zoom
  const cx = mercX(center[0]) * world, cy = mercY(center[1]) * world;
  const z = Math.max(set.minzoom ?? 0, Math.min(set.maxzoom ?? 22, Math.round(zoom)));
  const n = 2 ** z, size = world / n;
  const col = (px: number) => Math.min(n - 1, Math.max(0, Math.floor(px / size)));
  for (let x = col(cx - width / 2); x <= col(cx + width / 2); x++) {
    for (let y = col(cy - height / 2); y <= col(cy + height / 2); y++) {
      if (only(z, x, y)) urls.push(set.tiles.replace('{z}', String(z)).replace('{x}', String(x)).replace('{y}', String(set.scheme === 'tms' ? n - 1 - y : y)));
    }
  }
  return urls;
}

/**
 * The addresses of the vector tiles a map of `width` × `height` CSS pixels at `center` and `zoom` asks for first, of
 * each vector source of the style with its tiles written in that a layer shown at that zoom draws (not one `hidden`
 * hides: the dark map's, src/map-style.ts): viewTiles() of each. `only`: of these tiles alone.
 */
export function firstTiles(style: maplibregl.StyleSpecification, center: LngLat, zoom: number, width: number, height: number,
  hidden: (layerId: string) => boolean = () => false, only?: (z: number, x: number, y: number) => boolean): string[] {
  const urls: string[] = [];
  // (as MapLibre loads a source only for a layer that is shown at the map's zoom)
  const shown = new Set(style.layers.filter((l) => 'source' in l && l.layout?.visibility !== 'none' && !hidden(l.id)
    && zoom >= (l.minzoom ?? 0) && zoom < (l.maxzoom ?? 24)).map((l) => (l as { source: string }).source));
  for (const [id, src] of Object.entries(style.sources)) {
    if (src.type !== 'vector' || !src.tiles?.length || !shown.has(id)) continue;
    urls.push(...viewTiles({ tiles: src.tiles[0], minzoom: src.minzoom, maxzoom: src.maxzoom, scheme: src.scheme }, center, zoom, width, height, only));
  }
  return urls;
}

/** The glyph range MapLibre asks for first: Latin letters, which every Swiss name is mostly written in. */
const FIRST_GLYPHS = '0-255';

/**
 * The files MapLibre asks for once it has the style: the icon sheet (sprite, at the map's pixel ratio) and the first
 * glyph range of each font a label of the style uses between zoom `from` and `to`. It asks for the icons only when it
 * gets the style, and for the fonts only once its first tiles are in and laid out: one after the other, each a round
 * trip, some 0.4 MB on a phone's connection.
 */
export function styleFiles(style: maplibregl.StyleSpecification, { from, to, pixelRatio, sprite }: { from: number; to: number; pixelRatio: number; sprite: boolean }): string[] {
  const urls: string[] = [];
  if (sprite && style.sprite) {
    const scale = pixelRatio > 1 ? '@2x' : '';
    for (const s of typeof style.sprite === 'string' ? [style.sprite] : style.sprite) {
      const base = typeof s === 'string' ? s : s.url;
      urls.push(`${base}${scale}.json`, `${base}${scale}.png`);
    }
  }
  if (style.glyphs) {
    const stacks = new Set<string>();
    for (const layer of style.layers) {
      if (layer.type !== 'symbol' || (layer.minzoom ?? 0) > to || (layer.maxzoom ?? 24) <= from) continue;
      fontStacks(layer.layout?.['text-font'], stacks);
    }
    for (const stack of stacks) urls.push(style.glyphs.replace('{fontstack}', stack).replace('{range}', FIRST_GLYPHS));
  }
  return urls;
}

/** Fetches files ahead of MapLibre (styleFiles(), firstTiles()): the same request as its own (fetch(), the same address,
 *  mode and credentials), so its own is answered by the browser's cache, or waits for this one while on its way.
 *  Resolves once all of them are in (or failed). */
export function prefetch(urls: string[]): Promise<unknown> {
  // read to the end, so the browser's cache keeps them; resolves when all are in (or failed)
  return Promise.all(urls.map((u) => fetch(u).then((r) => r.arrayBuffer()).catch(() => {})));
}

/** The font stacks a text-font value can name (as MapLibre asks for them: the fonts joined by commas): a list of
 *  fonts, or an expression with lists of fonts in it (["literal", [...]]). */
function fontStacks(v: unknown, into: Set<string>): void {
  if (!Array.isArray(v)) return;
  if (v[0] === 'literal' && Array.isArray(v[1])) { fontStacks(v[1], into); return; }
  if (v.length && v.every((x) => typeof x === 'string')) {
    if (!/^[a-z-]+$/.test(v[0] as string) || v.length === 1) into.add(v.join(','));
    return;
  }
  for (const x of v) fontStacks(x, into);
}
