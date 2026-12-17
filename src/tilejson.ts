import { mercX, mercY } from './geo.ts';

type TileJson = Pick<maplibregl.VectorSourceSpecification, 'tiles' | 'minzoom' | 'maxzoom' | 'bounds' | 'scheme' | 'attribution'>;
const json = <T>(u: string): Promise<T> => fetch(u).then((r) => { if (!r.ok) throw new Error(String(r.status)); return r.json() as Promise<T>; });

export function fetchStyleWithTiles(url: string): Promise<maplibregl.StyleSpecification> {
  return json<maplibregl.StyleSpecification>(url).then((style) =>
    Promise.all(Object.values(style.sources).map((src) => (src.type !== 'vector' || !src.url ? null
      : json<TileJson>(src.url).then((tj) => {
        if (!tj.tiles?.length) return;
        src.tiles = [tj.tiles[0].replace(/^https:\/\/vectortiles\d+\./, 'https://vectortiles.')];
        for (const k of ['minzoom', 'maxzoom', 'bounds', 'scheme', 'attribution'] as const) if (tj[k] != null) (src as Record<typeof k, unknown>)[k] = tj[k];
        delete src.url;
      }).catch(() => {})))).then(() => style));
}

export function firstTiles(style: maplibregl.StyleSpecification, center: LngLat, zoom: number, width: number, height: number,
  hidden: (layerId: string) => boolean = () => false): string[] {
  const urls: string[] = [];
  const world = 512 * 2 ** zoom, cx = mercX(center[0]) * world, cy = mercY(center[1]) * world;
  const shown = new Set(style.layers.filter((l) => 'source' in l && l.layout?.visibility !== 'none' && !hidden(l.id)
    && zoom >= (l.minzoom ?? 0) && zoom < (l.maxzoom ?? 24)).map((l) => (l as { source: string }).source));
  for (const [id, src] of Object.entries(style.sources)) {
    if (src.type !== 'vector' || !src.tiles?.length || !shown.has(id)) continue;
    const z = Math.max(src.minzoom ?? 0, Math.min(src.maxzoom ?? 22, Math.round(zoom)));
    const n = 2 ** z, size = world / n;
    const col = (px: number) => Math.min(n - 1, Math.max(0, Math.floor(px / size)));
    for (let x = col(cx - width / 2); x <= col(cx + width / 2); x++) {
      for (let y = col(cy - height / 2); y <= col(cy + height / 2); y++) {
        urls.push(src.tiles[0].replace('{z}', String(z)).replace('{x}', String(x)).replace('{y}', String(src.scheme === 'tms' ? n - 1 - y : y)));
      }
    }
  }
  return urls;
}

const FIRST_GLYPHS = '0-255';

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

export const prefetch = (urls: string[]): Promise<unknown> =>
  Promise.all(urls.map((u) => fetch(u).then((r) => r.arrayBuffer()).catch(() => {})));

function fontStacks(v: unknown, into: Set<string>): void {
  if (!Array.isArray(v)) return;
  if (v[0] === 'literal' && Array.isArray(v[1])) { fontStacks(v[1], into); return; }
  if (v.length && v.every((x) => typeof x === 'string')) {
    if (!/^[a-z-]+$/.test(v[0] as string) || v.length === 1) into.add(v.join(','));
    return;
  }
  for (const x of v) fontStacks(x, into);
}
